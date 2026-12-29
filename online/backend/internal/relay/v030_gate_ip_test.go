package relay

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

type v030ServiceSwitchResp struct {
	OK                bool    `json:"ok"`
	Action            string  `json:"action"`
	ServiceOnline     bool    `json:"serviceOnline"`
	OfflineSince      *string `json:"offlineSince"`
	ClosedConnections int     `json:"closedConnections"`
	RevokedSessions   int64   `json:"revokedSessions"`
}

type v030OverviewResp struct {
	TotalUsers        int     `json:"totalUsers"`
	BannedUsers       int     `json:"bannedUsers"`
	OnlineUsers       int     `json:"onlineUsers"`
	OnlineConnections int     `json:"onlineConnections"`
	InRoomUsers       int     `json:"inRoomUsers"`
	RoomCount         int     `json:"roomCount"`
	ServiceOnline     bool    `json:"serviceOnline"`
	OfflineSince      *string `json:"offlineSince"`
}

type v030StatusResp struct {
	Online       bool    `json:"online"`
	OfflineSince *string `json:"offlineSince"`
}

func v030Overview(t *testing.T, env *testEnv, adminCookie string) v030OverviewResp {
	t.Helper()
	status, _, body := adminGet(t, env, "/api/admin/overview", adminCookie)
	if status != http.StatusOK {
		t.Fatalf("overview status=%d body=%s", status, body)
	}
	var o v030OverviewResp
	if err := json.Unmarshal(body, &o); err != nil {
		t.Fatalf("decode overview: %v (%s)", err, body)
	}
	return o
}

func v030Status(t *testing.T, env *testEnv) (v030StatusResp, http.Header, []byte) {
	t.Helper()
	status, h, body := rawRequest(t, http.MethodGet, env.srv.URL+"/api/service/status", nil, nil)
	if status != http.StatusOK {
		t.Fatalf("service status=%d body=%s", status, body)
	}
	var st v030StatusResp
	if err := json.Unmarshal(body, &st); err != nil {
		t.Fatalf("decode service status: %v (%s)", err, body)
	}
	return st, h, body
}

func v030RegisterIP(t *testing.T, env *testEnv, username, password, xff string) (string, publicUser, http.Header) {
	t.Helper()
	body, _ := json.Marshal(credentialsRequest{Username: username, Password: password})
	h := map[string]string{"Content-Type": "application/json", "X-Forwarded-For": xff}
	status, headers, resp := rawRequest(t, http.MethodPost, env.srv.URL+"/api/auth/register", body, h)
	if status != http.StatusCreated {
		t.Fatalf("register %s from %s: status=%d body=%s", username, xff, status, resp)
	}
	var envlp userEnvelope
	if err := json.Unmarshal(resp, &envlp); err != nil {
		t.Fatalf("decode register: %v", err)
	}
	cookie := cookieHeaderFrom(headers)
	if cookie == "" {
		t.Fatalf("register %s missing cookie", username)
	}
	return cookie, envlp.User, headers
}

func v030LoginIP(t *testing.T, env *testEnv, username, password, xff string) (int, http.Header, []byte) {
	t.Helper()
	body, _ := json.Marshal(credentialsRequest{Username: username, Password: password})
	h := map[string]string{"Content-Type": "application/json", "X-Forwarded-For": xff}
	return rawRequest(t, http.MethodPost, env.srv.URL+"/api/auth/login", body, h)
}

func v030MeIP(t *testing.T, env *testEnv, cookie, xff string) (int, []byte) {
	t.Helper()
	h := map[string]string{"X-Forwarded-For": xff}
	if cookie != "" {
		h["Cookie"] = cookie
	}
	status, _, body := rawRequest(t, http.MethodGet, env.srv.URL+"/api/me", nil, h)
	return status, body
}

func v030AllUsers(t *testing.T, env *testEnv, adminCookie string) (map[int64]adminUserView, []byte) {
	t.Helper()
	status, _, body := adminGet(t, env, "/api/admin/users", adminCookie)
	if status != http.StatusOK {
		t.Fatalf("admin users status=%d body=%s", status, body)
	}
	var resp struct {
		Users []adminUserView `json:"users"`
	}
	if err := json.Unmarshal(body, &resp); err != nil {
		t.Fatalf("decode admin users: %v (%s)", err, body)
	}
	out := make(map[int64]adminUserView, len(resp.Users))
	for _, u := range resp.Users {
		out[u.ID] = u
	}
	return out, body
}

func v030AdminAudit(t *testing.T, env *testEnv, adminCookie string, limit int) []adminAuditView {
	t.Helper()
	status, _, body := adminGet(t, env, fmt.Sprintf("/api/admin/audit?limit=%d", limit), adminCookie)
	if status != http.StatusOK {
		t.Fatalf("audit status=%d body=%s", status, body)
	}
	var resp struct {
		Items []adminAuditView `json:"items"`
	}
	if err := json.Unmarshal(body, &resp); err != nil {
		t.Fatalf("decode audit: %v (%s)", err, body)
	}
	return resp.Items
}

func v030DialWS(t *testing.T, env *testEnv, cookie, xff string) (*wsTestClient, map[string]any) {
	t.Helper()
	h := http.Header{}
	if xff != "" {
		h.Set("X-Forwarded-For", xff)
	}
	return mustDialWSHeader(t, env, cookie, h)
}

func v030ExpectOfflineWSClose(t *testing.T, c *wsTestClient) {
	t.Helper()
	var msg map[string]any
	deadline := time.Now().Add(2 * time.Second)
	for {
		ev, ok := c.next(time.Until(deadline))
		if !ok {
			t.Fatalf("timed out waiting for service_offline error frame")
		}
		if ev.msg["type"] == "peer_left" {
			continue // bulk detach emits peer_left to peers still present in the room
		}
		if ev.msg["type"] != "error" {
			t.Fatalf("expected error frame, got %v", ev.msg)
		}
		msg = ev.msg
		break
	}
	if msg["code"] != "service_offline" {
		t.Fatalf("ws error code=%v want=service_offline", msg["code"])
	}
	if msg["message"] != serviceOfflineMessage {
		t.Fatalf("ws error message=%v want=%q", msg["message"], serviceOfflineMessage)
	}
	waitUntil(t, 2*time.Second, func() bool { return c.lastReadErr() != nil })
	err := c.lastReadErr()
	var ce *websocket.CloseError
	if !errors.As(err, &ce) || ce.Code != wsCloseServiceOffline {
		t.Fatalf("ws close err=%v want code %d", err, wsCloseServiceOffline)
	}
}

func TestV030ClientIPTrustProxyRules(t *testing.T) {
	mk := func(remote, xff string) *http.Request {
		r := httptest.NewRequest(http.MethodGet, "/api/x", nil)
		r.RemoteAddr = remote
		if xff != "" {
			r.Header.Set("X-Forwarded-For", xff)
		}
		return r
	}
	cases := []struct {
		name, remote, xff, want string
	}{
		{"direct non-loopback ignores spoofed XFF", "203.0.113.50:4321", "198.51.100.12", "203.0.113.50"},
		{"loopback trusted uses rightmost XFF", "127.0.0.1:4321", "198.51.100.12", "198.51.100.12"},
		{"left spoof ignored when rightmost real client", "127.0.0.1:4321", "1.2.3.4, 198.51.100.12", "198.51.100.12"},
		{"skip trusted proxy hops right to left", "127.0.0.1:4321", "203.0.113.7, ::1, 127.0.0.2", "203.0.113.7"},
		{"IPv6 loopback peer and IPv6 client", "[::1]:9999", "2001:db8::5", "2001:db8::5"},
		{"IPv4-mapped IPv6 unmap", "127.0.0.1:1", "::ffff:203.0.113.9", "203.0.113.9"},
		{"mapped loopback peer trusted and bracketed host:port", "[::ffff:127.0.0.1]:1234", "[2001:db8::1]:443", "2001:db8::1"},
		{"invalid XFF falls back to loopback peer", "127.0.0.1:4321", "not-an-ip", "127.0.0.1"},
		{"no XFF uses peer", "127.0.0.1:4321", "", "127.0.0.1"},
		{"overlong XFF ignored", "127.0.0.1:4321", strings.Repeat("1.1.1.1,", 300), "127.0.0.1"},
		{"too many XFF entries ignored", "127.0.0.1:4321", strings.Repeat("203.0.113.5,", 40) + "203.0.113.5", "127.0.0.1"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if got := clientIP(mk(tc.remote, tc.xff)); got != tc.want {
				t.Fatalf("clientIP(%q, xff=%q)=%q want=%q", tc.remote, tc.xff, got, tc.want)
			}
		})
	}

	custom, err := parseTrustedProxies([]string{"10.0.0.0/8", "2001:db8:ffff::/48"})
	if err != nil {
		t.Fatalf("parseTrustedProxies: %v", err)
	}
	if got := clientIPWithTrust(mk("10.9.8.7:5555", "203.0.113.5"), custom); got != "203.0.113.5" {
		t.Fatalf("custom trusted proxy peer did not honor XFF: got %q", got)
	}
	if got := clientIPWithTrust(mk("127.0.0.1:5555", "203.0.113.5"), custom); got != "127.0.0.1" {
		t.Fatalf("loopback should not be trusted when TRUST_PROXY_CIDRS excludes it: got %q", got)
	}
	if p, err := parseTrustedProxyCIDR("10.1.2.3"); err != nil || p.Bits() != 32 || p.Addr().String() != "10.1.2.3" {
		t.Fatalf("plain IP CIDR parse got %v err=%v", p, err)
	}
	for _, bad := range []string{"", "not-a-cidr", "10.0.0.0/33", "fe80::1%eth0/64"} {
		if _, err := parseTrustedProxyCIDR(bad); err == nil {
			t.Fatalf("expected invalid proxy CIDR error for %q", bad)
		}
	}
	t.Setenv("TRUST_PROXY_CIDRS", "10.0.0.0/8, 198.51.100.0/24")
	cfg, err := LoadConfig()
	if err != nil {
		t.Fatalf("LoadConfig custom proxy CIDRs: %v", err)
	}
	if err := cfg.Validate(); err != nil {
		t.Fatalf("custom proxy CIDRs should validate: %v", err)
	}
	if len(cfg.TrustedProxyCIDRs) != 2 {
		t.Fatalf("TRUST_PROXY_CIDRS parsed %d entries", len(cfg.TrustedProxyCIDRs))
	}
	t.Setenv("TRUST_PROXY_CIDRS", "10.0.0.0/8,not-a-cidr")
	badCfg, err := LoadConfig()
	if err == nil {
		err = badCfg.Validate()
	}
	if err == nil {
		t.Fatalf("invalid TRUST_PROXY_CIDRS must fail validation")
	}
	_ = netip.MustParseAddr("203.0.113.1")
}

func TestV030ClientIPDefaultIsLoopbackOnly(t *testing.T) {
	cfg := testConfig(t)
	if len(cfg.TrustedProxyCIDRs) != 2 || cfg.TrustedProxyCIDRs[0] != "127.0.0.0/8" || cfg.TrustedProxyCIDRs[1] != "::1/128" {
		t.Fatalf("default TRUST_PROXY_CIDRS=%v", cfg.TrustedProxyCIDRs)
	}
	env := newTestEnv(t, nil)
	if got := env.app.clientIP(httptest.NewRequest(http.MethodGet, "/", nil)); got != "192.0.2.1" {
		// httptest.NewRequest default RemoteAddr is 192.0.2.1:1234; default is not trusted.
		t.Fatalf("default test RemoteAddr clientIP=%q", got)
	}
}

func TestV030IPObservationAndAdminUsersPrivacy(t *testing.T) {
	env := newAdminTestEnv(t, nil)
	adminCookie, _, _ := mustAdminLogin(t, env)

	cookie, u, _ := v030RegisterIP(t, env, "ip_user", "Ip_User_Pass_123", "203.0.113.10")
	status, h, body := v030LoginIP(t, env, "ip_user", "Ip_User_Pass_123", "198.51.100.20")
	if status != http.StatusOK {
		t.Fatalf("login from second IP status=%d body=%s", status, body)
	}
	cookie2 := cookieHeaderFrom(h)
	if cookie2 == "" {
		t.Fatalf("login missing cookie")
	}
	if status, body := v030MeIP(t, env, cookie2, "2001:db8:1::7"); status != http.StatusOK {
		t.Fatalf("/api/me status=%d body=%s", status, body)
	} else if strings.Contains(string(body), "203.0.113.10") || strings.Contains(string(body), "lastIp") || strings.Contains(string(body), `"ips"`) {
		t.Fatalf("player /api/me leaked IP fields: %s", body)
	}
	ws, _ := v030DialWS(t, env, cookie2, "2001:db8:1::8")
	defer ws.close()

	users, rawUsers := v030AllUsers(t, env, adminCookie)
	got := users[u.ID]
	if got.LastIP != "2001:db8:1::8" || len(got.IPs) != 4 {
		t.Fatalf("ips=%+v lastIp=%q want 4 entries with ws latest", got.IPs, got.LastIP)
	}
	wantIPs := []string{"2001:db8:1::8", "2001:db8:1::7", "198.51.100.20", "203.0.113.10"}
	wantSources := []string{"ws", "me", "login", "register"}
	var prevLast time.Time
	for i := range wantIPs {
		rec := got.IPs[i]
		if rec.IP != wantIPs[i] || rec.LastSource != wantSources[i] || rec.SeenCount != 1 {
			t.Fatalf("ips[%d]=%+v want ip=%s source=%s count=1", i, rec, wantIPs[i], wantSources[i])
		}
		first, err1 := time.Parse(time.RFC3339Nano, rec.FirstSeenAt)
		last, err2 := time.Parse(time.RFC3339Nano, rec.LastSeenAt)
		if err1 != nil || err2 != nil || last.Before(first) {
			t.Fatalf("bad ISO timestamps first=%q last=%q errs=%v/%v", rec.FirstSeenAt, rec.LastSeenAt, err1, err2)
		}
		if i > 0 && !last.Before(prevLast) {
			t.Fatalf("ips not ordered by lastSeen desc: ip=%s last=%s prev=%s", rec.IP, last, prevLast)
		}
		prevLast = last
	}
	noForbiddenUserFields(t, rawUsers, strings.TrimPrefix(cookie2, cookieName+"="))

	// Same IP again via login: count increments, lastSource changes, stays one row.
	status, _, body = v030LoginIP(t, env, "ip_user", "Ip_User_Pass_123", "198.51.100.20")
	if status != http.StatusOK {
		t.Fatalf("second login same IP status=%d body=%s", status, body)
	}
	cookie3 := cookieHeaderFrom(h)
	_ = cookie3
	users, _ = v030AllUsers(t, env, adminCookie)
	got = users[u.ID]
	if got.LastIP != "198.51.100.20" || len(got.IPs) != 4 || got.IPs[0].LastSource != "login" || got.IPs[0].SeenCount != 2 {
		t.Fatalf("repeat login not upserted correctly: lastIp=%q ips=%+v", got.LastIP, got.IPs)
	}
	// Grab a fresh valid cookie from the repeat login (cookie3 variable above is from the previous response header `h`? re-read via login return).
	status, h, body = v030LoginIP(t, env, "ip_user", "Ip_User_Pass_123", "198.51.100.20")
	if status != http.StatusOK {
		t.Fatalf("third login same IP status=%d body=%s", status, body)
	}
	validCookie := cookieHeaderFrom(h)
	// IPv4-mapped IPv6 from /api/me must merge into the existing IPv4 row.
	if status, body := v030MeIP(t, env, validCookie, "::ffff:203.0.113.10"); status != http.StatusOK {
		t.Fatalf("/api/me mapped IP status=%d body=%s", status, body)
	}
	users, _ = v030AllUsers(t, env, adminCookie)
	got = users[u.ID]
	if got.LastIP != "203.0.113.10" || len(got.IPs) != 4 || got.IPs[0].IP != "203.0.113.10" || got.IPs[0].LastSource != "me" || got.IPs[0].SeenCount != 2 {
		t.Fatalf("mapped IPv6 not normalized/merged: lastIp=%q ips=%+v", got.LastIP, got.IPs)
	}

	// Failed login from a new IP records nothing.
	status, _, _ = v030LoginIP(t, env, "ip_user", "Wrong_Password_999", "198.51.100.99")
	if status != http.StatusUnauthorized {
		t.Fatalf("wrong password status=%d", status)
	}
	users, _ = v030AllUsers(t, env, adminCookie)
	if len(users[u.ID].IPs) != 4 {
		t.Fatalf("failed login changed IP rows: %+v", users[u.ID].IPs)
	}

	// Banned user's correct-password login fails and must not record a new IP.
	_, bannedUser, _ := v030RegisterIP(t, env, "ip_banned", "Ip_Banned_Pass_123", "203.0.113.30")
	reason := "IP 测试封禁"
	status, _, body = adminJSON(t, env, http.MethodPost, fmt.Sprintf("/api/admin/users/%d/ban", bannedUser.ID), adminCookie, map[string]any{"reason": reason}, true, env.srv.URL)
	if status != http.StatusOK {
		t.Fatalf("ban status=%d body=%s", status, body)
	}
	status, _, _ = v030LoginIP(t, env, "ip_banned", "Ip_Banned_Pass_123", "203.0.113.31")
	if status != http.StatusForbidden {
		t.Fatalf("banned login status=%d", status)
	}
	users, _ = v030AllUsers(t, env, adminCookie)
	bannedView := users[bannedUser.ID]
	if len(bannedView.IPs) != 1 || bannedView.IPs[0].IP != "203.0.113.30" || bannedView.IPs[0].LastSource != "register" || bannedView.LastLoginAt != nil {
		t.Fatalf("banned failed login changed IP/lastLogin: %+v lastLogin=%v", bannedView.IPs, bannedView.LastLoginAt)
	}

	// Pre-upgrade legacy account with no observations: empty list, lastIp "", no fabricated IP.
	legacyHash, err := HashPassword("Legacy_V02_Pass_1", env.cfg.Argon)
	if err != nil {
		t.Fatalf("HashPassword legacy: %v", err)
	}
	res, err := env.app.store.db.Exec(`INSERT INTO users (username, username_norm, password_hash, created_at, last_login_at) VALUES (?, ?, ?, ?, ?)`,
		"legacy_v02", "legacy_v02", legacyHash, time.Now().Add(-24*time.Hour).Unix(), nil)
	if err != nil {
		t.Fatalf("insert legacy user: %v", err)
	}
	legacyID, _ := res.LastInsertId()
	users, rawUsers = v030AllUsers(t, env, adminCookie)
	legacy := users[legacyID]
	if legacy.LastIP != "" || legacy.IPs == nil || len(legacy.IPs) != 0 {
		t.Fatalf("legacy user IP fields should be lastIp=\"\" ips=[]; got %+v", legacy)
	}
	if !strings.Contains(string(rawUsers), `"lastIp":"","ips":[]`) {
		t.Fatalf("legacy user JSON should contain empty lastIp/ips array: %s", rawUsers)
	}
	// After upgrade, the first login records the IP automatically.
	status, h, body = v030LoginIP(t, env, "legacy_v02", "Legacy_V02_Pass_1", "203.0.113.55")
	if status != http.StatusOK {
		t.Fatalf("legacy login status=%d body=%s", status, body)
	}
	_ = cookieHeaderFrom(h)
	users, _ = v030AllUsers(t, env, adminCookie)
	legacy = users[legacyID]
	if legacy.LastIP != "203.0.113.55" || len(legacy.IPs) != 1 || legacy.IPs[0].LastSource != "login" {
		t.Fatalf("legacy login not recorded: %+v", legacy)
	}
	_ = cookie // register cookie was not used after this point
	_ = cookie2
}

func TestV030ServiceOfflineRecoveryLifecycle(t *testing.T) {
	env := newAdminTestEnv(t, nil)
	adminCookie, _, _ := mustAdminLogin(t, env)

	cookieA, userA, _ := v030RegisterIP(t, env, "gate_a", "Gate_A_Pass_123", "203.0.113.10")
	cookieB, userB, _ := v030RegisterIP(t, env, "gate_b", "Gate_B_Pass_123", "203.0.113.11")
	wsA, _ := v030DialWS(t, env, cookieA, "203.0.113.10")
	wsB, _ := v030DialWS(t, env, cookieB, "203.0.113.11")
	defer wsA.close()
	defer wsB.close()

	wsA.send(map[string]any{"type": "create_room"})
	created := wsA.expectType("room_created", 2*time.Second)
	code := created["roomCode"].(string)
	wsB.send(map[string]any{"type": "join_room", "roomCode": code})
	wsB.expectType("room_joined", 2*time.Second)
	wsA.expectType("peer_joined", 2*time.Second)

	ov := v030Overview(t, env, adminCookie)
	if !ov.ServiceOnline || ov.OfflineSince != nil || ov.OnlineUsers != 2 || ov.OnlineConnections != 2 || ov.InRoomUsers != 2 || ov.RoomCount != 1 {
		t.Fatalf("initial overview=%+v", ov)
	}
	st, h, rawStatus := v030Status(t, env)
	if !st.Online || st.OfflineSince != nil {
		t.Fatalf("initial status=%+v", st)
	}
	if !strings.Contains(strings.ToLower(h.Get("Cache-Control")), "no-store") {
		t.Fatalf("service status Cache-Control=%q", h.Get("Cache-Control"))
	}
	var statusMap map[string]any
	_ = json.Unmarshal(rawStatus, &statusMap)
	if len(statusMap) != 2 {
		t.Fatalf("service status exposed extra fields: %s", rawStatus)
	}

	status, _, body := adminJSON(t, env, http.MethodPost, "/api/admin/service/offline", adminCookie, map[string]any{}, true, env.srv.URL)
	if status != http.StatusOK {
		t.Fatalf("offline status=%d body=%s", status, body)
	}
	var off v030ServiceSwitchResp
	if err := json.Unmarshal(body, &off); err != nil {
		t.Fatalf("decode offline response: %v", err)
	}
	if !off.OK || off.Action != "service_offline" || off.ServiceOnline || off.OfflineSince == nil || off.ClosedConnections != 2 || off.RevokedSessions != 2 {
		t.Fatalf("offline response=%+v raw=%s", off, body)
	}
	offlineSince := *off.OfflineSince
	if _, err := time.Parse(time.RFC3339, offlineSince); err != nil {
		t.Fatalf("offlineSince not RFC3339: %q", offlineSince)
	}
	v030ExpectOfflineWSClose(t, wsA)
	v030ExpectOfflineWSClose(t, wsB)

	ov = v030Overview(t, env, adminCookie)
	if ov.ServiceOnline || ov.OfflineSince == nil || *ov.OfflineSince != offlineSince || ov.OnlineUsers != 0 || ov.OnlineConnections != 0 || ov.InRoomUsers != 0 || ov.RoomCount != 0 || ov.TotalUsers != 2 {
		t.Fatalf("offline overview=%+v", ov)
	}
	st, _, _ = v030Status(t, env)
	if st.Online || st.OfflineSince == nil || *st.OfflineSince != offlineSince {
		t.Fatalf("offline status=%+v want offlineSince=%s", st, offlineSince)
	}

	// Admin read surfaces stay usable offline.
	users, _ := v030AllUsers(t, env, adminCookie)
	if users[userA.ID].Online || users[userB.ID].Online {
		t.Fatalf("offline users should be offline in admin list")
	}
	audit := v030AdminAudit(t, env, adminCookie, 20)
	if len(audit) != 1 || audit[0].Action != "service_offline" || audit[0].AdminName != testAdminUsername || audit[0].TargetUserID != nil ||
		audit[0].TargetUsername != "全站" || audit[0].Reason != "管理员一键下线" || audit[0].CreatedAt == "" {
		t.Fatalf("service_offline audit=%+v", audit)
	}
	// Admin mutation (kick) still works while offline and is idempotent for already-revoked sessions.
	status, _, body = adminJSON(t, env, http.MethodPost, fmt.Sprintf("/api/admin/users/%d/kick", userA.ID), adminCookie, map[string]any{"reason": "离线期间踢出"}, true, env.srv.URL)
	if status != http.StatusOK {
		t.Fatalf("offline admin kick status=%d body=%s", status, body)
	}

	// Player-facing endpoints are rejected with the exact 503 contract.
	regBody, _ := json.Marshal(credentialsRequest{Username: "gate_new", Password: "Gate_New_Pass_123"})
	status, h, body = rawRequest(t, http.MethodPost, env.srv.URL+"/api/auth/register", regBody, map[string]string{"Content-Type": "application/json", "X-Forwarded-For": "203.0.113.99"})
	if status != http.StatusServiceUnavailable || h.Get("Set-Cookie") != "" {
		t.Fatalf("offline register status=%d set-cookie=%q", status, h.Get("Set-Cookie"))
	}
	var offErr struct {
		Error   string `json:"error"`
		Code    string `json:"code"`
		Message string `json:"message"`
	}
	if err := json.Unmarshal(body, &offErr); err != nil || offErr.Error != "service_offline" || offErr.Code != "service_offline" || offErr.Message != serviceOfflineMessage {
		t.Fatalf("offline register body=%s err=%v", body, err)
	}
	status, h, body = v030LoginIP(t, env, "gate_a", "Gate_A_Pass_123", "198.51.100.20")
	if status != http.StatusServiceUnavailable || h.Get("Set-Cookie") != "" || !strings.Contains(string(body), `"code":"service_offline"`) {
		t.Fatalf("offline login status=%d set-cookie=%q body=%s", status, h.Get("Set-Cookie"), body)
	}
	if status, body = v030MeIP(t, env, cookieB, "198.51.100.21"); status != http.StatusServiceUnavailable || !strings.Contains(string(body), `"code":"service_offline"`) {
		t.Fatalf("offline /api/me with cookie status=%d body=%s", status, body)
	}
	if status, body = v030MeIP(t, env, "", "198.51.100.21"); status != http.StatusServiceUnavailable {
		t.Fatalf("offline /api/me without cookie status=%d body=%s", status, body)
	}
	// WebSocket upgrade is rejected before upgrade with 503 JSON (with and without a cookie).
	for _, ck := range []string{cookieB, ""} {
		hws := http.Header{"X-Forwarded-For": []string{"198.51.100.22"}}
		conn, wsStatus, wsBody, err := dialWSHeader(env, ck, hws)
		if conn != nil {
			_ = conn.Close()
		}
		if err == nil || wsStatus != http.StatusServiceUnavailable || !strings.Contains(string(wsBody), `"code":"service_offline"`) {
			t.Fatalf("offline ws dial cookie=%t status=%d body=%s err=%v", ck != "", wsStatus, wsBody, err)
		}
	}
	// Logout still returns 204 and clears the cookie while offline.
	status, h, _ = rawRequest(t, http.MethodPost, env.srv.URL+"/api/auth/logout", []byte("{}"), map[string]string{"Content-Type": "application/json", "Cookie": cookieA, "Origin": env.srv.URL})
	if status != http.StatusNoContent {
		t.Fatalf("offline logout status=%d", status)
	}
	if setCookies := h.Values("Set-Cookie"); len(setCookies) == 0 || !strings.Contains(strings.Join(setCookies, ";"), "Max-Age=0") {
		t.Fatalf("offline logout did not clear cookie: %v", setCookies)
	}
	// Health endpoints remain 200.
	if status, _, body = rawRequest(t, http.MethodGet, env.srv.URL+"/api/healthz", nil, nil); status != http.StatusOK || !strings.Contains(string(body), `"status":"ok"`) {
		t.Fatalf("/api/healthz offline status=%d body=%s", status, body)
	}
	if status, _, body = rawRequest(t, http.MethodGet, env.srv.URL+"/healthz", nil, nil); status != http.StatusOK || string(body) != "ok" {
		t.Fatalf("/healthz offline status=%d body=%q", status, body)
	}
	// Offline register did not create a new user.
	users, _ = v030AllUsers(t, env, adminCookie)
	if len(users) != 2 {
		t.Fatalf("offline register created a user: %d users", len(users))
	}

	// Repeated offline is 409 already_offline and writes no extra audit.
	auditBefore := len(v030AdminAudit(t, env, adminCookie, 200))
	status, _, body = adminJSON(t, env, http.MethodPost, "/api/admin/service/offline", adminCookie, map[string]any{}, true, env.srv.URL)
	if status != http.StatusConflict || errorCode(t, body) != "already_offline" {
		t.Fatalf("repeat offline status=%d body=%s", status, body)
	}
	if len(v030AdminAudit(t, env, adminCookie, 200)) != auditBefore {
		t.Fatalf("409 already_offline appended audit")
	}

	// Online recovery: old sessions/connections stay dead, stats restart from 0.
	status, _, body = adminJSON(t, env, http.MethodPost, "/api/admin/service/online", adminCookie, map[string]any{}, true, env.srv.URL)
	if status != http.StatusOK {
		t.Fatalf("online status=%d body=%s", status, body)
	}
	var on v030ServiceSwitchResp
	if err := json.Unmarshal(body, &on); err != nil {
		t.Fatalf("decode online: %v", err)
	}
	if !on.OK || on.Action != "service_online" || !on.ServiceOnline || on.OfflineSince != nil || on.ClosedConnections != 0 || on.RevokedSessions != 0 {
		t.Fatalf("online response=%+v", on)
	}
	audit = v030AdminAudit(t, env, adminCookie, 20)
	if audit[0].Action != "service_online" || audit[0].TargetUserID != nil || audit[0].TargetUsername != "全站" || audit[0].Reason != "管理员一键恢复联机" {
		t.Fatalf("service_online audit=%+v", audit[0])
	}
	auditBefore = len(v030AdminAudit(t, env, adminCookie, 200))
	status, _, body = adminJSON(t, env, http.MethodPost, "/api/admin/service/online", adminCookie, map[string]any{}, true, env.srv.URL)
	if status != http.StatusConflict || errorCode(t, body) != "already_online" {
		t.Fatalf("repeat online status=%d body=%s", status, body)
	}
	if len(v030AdminAudit(t, env, adminCookie, 200)) != auditBefore {
		t.Fatalf("409 already_online appended audit")
	}
	st, _, _ = v030Status(t, env)
	if !st.Online || st.OfflineSince != nil {
		t.Fatalf("online status=%+v", st)
	}
	ov = v030Overview(t, env, adminCookie)
	if !ov.ServiceOnline || ov.OfflineSince != nil || ov.OnlineUsers != 0 || ov.OnlineConnections != 0 || ov.InRoomUsers != 0 || ov.RoomCount != 0 || ov.TotalUsers != 2 {
		t.Fatalf("post-recovery overview before login=%+v", ov)
	}
	if status, _ = v030MeIP(t, env, cookieB, "198.51.100.23"); status != http.StatusUnauthorized {
		t.Fatalf("old session after online status=%d want 401", status)
	}
	if conn, wsStatus, wsBody, err := dialWSHeader(env, cookieB, nil); err == nil || conn != nil || wsStatus != http.StatusUnauthorized {
		if conn != nil {
			_ = conn.Close()
		}
		t.Fatalf("old session ws after online status=%d body=%s err=%v", wsStatus, wsBody, err)
	}
	// Player re-login works and WS connects again; old session cannot be revived.
	status, h, body = v030LoginIP(t, env, "gate_a", "Gate_A_Pass_123", "198.51.100.24")
	if status != http.StatusOK {
		t.Fatalf("post-online login status=%d body=%s", status, body)
	}
	newCookie := cookieHeaderFrom(h)
	if newCookie == "" {
		t.Fatalf("post-online login missing cookie")
	}
	wsNew, _ := v030DialWS(t, env, newCookie, "198.51.100.24")
	defer wsNew.close()
	ov = v030Overview(t, env, adminCookie)
	if !ov.ServiceOnline || ov.OnlineUsers != 1 || ov.OnlineConnections != 1 {
		t.Fatalf("post-online overview after re-login=%+v", ov)
	}
	_ = cookieB
}

func TestV030AdminServiceSecurityAndBodyValidation(t *testing.T) {
	env := newAdminTestEnv(t, nil)
	adminCookie, _, _ := mustAdminLogin(t, env)
	playerCookie, _, _ := v030RegisterIP(t, env, "sec_player", "Sec_Player_Pass_1", "203.0.113.70")

	// Player cookie and anonymous callers get 401, never reaching the switch.
	for _, ck := range []string{"", playerCookie} {
		status, _, _ := adminJSON(t, env, http.MethodPost, "/api/admin/service/offline", ck, map[string]any{}, true, env.srv.URL)
		if status != http.StatusUnauthorized {
			t.Fatalf("service switch with cookie=%t status=%d want 401", ck != "", status)
		}
	}
	// Missing/wrong CSRF header, bad origin, wrong content type/body fields are rejected.
	cases := []struct {
		name string
		body []byte
		ct   string
		csrf bool
		orig string
	}{
		{"missing CSRF header", []byte("{}"), "application/json", false, env.srv.URL},
		{"bad origin", []byte("{}"), "application/json", true, "https://evil.example"},
		{"non-JSON content type", []byte("{}"), "text/plain", true, env.srv.URL},
		{"non-empty unexpected field", []byte(`{"reason":"hack"}`), "application/json", true, env.srv.URL},
		{"array body", []byte("[]"), "application/json", true, env.srv.URL},
		{"trailing JSON", []byte("{} {}"), "application/json", true, env.srv.URL},
	}
	for _, tc := range cases {
		status, _, body := adminRequest(t, env, http.MethodPost, "/api/admin/service/offline", adminCookie, tc.body, tc.ct, tc.csrf, tc.orig)
		if status < 400 || status >= 500 {
			t.Fatalf("%s: status=%d body=%s want 4xx", tc.name, status, body)
		}
	}
	// GET is not allowed once authenticated.
	status, _, body := adminRequest(t, env, http.MethodGet, "/api/admin/service/offline", adminCookie, nil, "", false, "")
	if status != http.StatusMethodNotAllowed || errorCode(t, body) != "method_not_allowed" {
		t.Fatalf("GET service/offline status=%d body=%s", status, body)
	}
	st, _, _ := v030Status(t, env)
	if !st.Online {
		t.Fatalf("rejected requests changed service state to offline")
	}
	if audit := v030AdminAudit(t, env, adminCookie, 50); len(audit) != 0 {
		t.Fatalf("rejected requests wrote audit: %+v", audit)
	}
	// Empty body with JSON Content-Type is accepted for a correctly guarded switch.
	status, _, body = adminRequest(t, env, http.MethodPost, "/api/admin/service/offline", adminCookie, nil, "application/json", true, env.srv.URL)
	if status != http.StatusOK {
		t.Fatalf("empty-body offline status=%d body=%s", status, body)
	}
	status, _, body = adminJSON(t, env, http.MethodPost, "/api/admin/service/online", adminCookie, nil, true, env.srv.URL)
	if status != http.StatusOK {
		t.Fatalf("nil-body online status=%d body=%s", status, body)
	}
}

func TestV030V02MigrationAndServicePersistence(t *testing.T) {
	dir := t.TempDir()
	dbPath := filepath.Join(dir, "app.db")
	cfg := testConfig(t)
	legacyHash, err := HashPassword("Legacy_V02_Pass_1", cfg.Argon)
	if err != nil {
		t.Fatalf("HashPassword: %v", err)
	}
	db, err := sql.Open("sqlite", dbPath)
	if err != nil {
		t.Fatalf("open legacy db: %v", err)
	}
	oldSchema := []string{
		`PRAGMA journal_mode=WAL`,
		`CREATE TABLE users (
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			username TEXT NOT NULL,
			username_norm TEXT NOT NULL UNIQUE,
			password_hash TEXT NOT NULL,
			created_at INTEGER NOT NULL,
			banned_at INTEGER,
			ban_reason TEXT,
			banned_by TEXT,
			last_login_at INTEGER
		)`,
		`CREATE TABLE sessions (
			token_hash BLOB PRIMARY KEY,
			user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
			expires_at INTEGER NOT NULL,
			created_at INTEGER NOT NULL
		)`,
		`CREATE TABLE admin_audit (
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			admin_name TEXT NOT NULL,
			action TEXT NOT NULL CHECK (action IN ('kick','ban','unban')),
			target_user_id INTEGER NOT NULL,
			target_username TEXT NOT NULL,
			reason TEXT NOT NULL DEFAULT '',
			created_at INTEGER NOT NULL
		)`,
		`CREATE INDEX idx_admin_audit_created ON admin_audit(created_at DESC, id DESC)`,
	}
	for _, q := range oldSchema {
		if _, err := db.Exec(q); err != nil {
			t.Fatalf("create old schema: %v (%s)", err, q)
		}
	}
	now := time.Now().UTC()
	res, err := db.Exec(`INSERT INTO users (username, username_norm, password_hash, created_at) VALUES (?, ?, ?, ?)`, "legacy_v02", "legacy_v02", legacyHash, now.Add(-3600).Unix())
	if err != nil {
		t.Fatalf("insert legacy user: %v", err)
	}
	legacyID, _ := res.LastInsertId()
	if _, err := db.Exec(`INSERT INTO sessions (token_hash, user_id, expires_at, created_at) VALUES (?, ?, ?, ?)`, bytes.Repeat([]byte{7}, 32), legacyID, now.Add(48*time.Hour).Unix(), now.Add(-3600).Unix()); err != nil {
		t.Fatalf("insert legacy session: %v", err)
	}
	if _, err := db.Exec(`INSERT INTO admin_audit (admin_name, action, target_user_id, target_username, reason, created_at) VALUES (?, ?, ?, ?, ?, ?)`, "old_admin", "kick", legacyID, "legacy_v02", "旧版审计保留", now.Add(-1800).Unix()); err != nil {
		t.Fatalf("insert old audit: %v", err)
	}
	_ = db.Close()

	st, err := OpenStore(dbPath)
	if err != nil {
		t.Fatalf("OpenStore migration: %v", err)
	}
	ctx := context.Background()
	state, err := st.ServiceState(ctx)
	if err != nil || !state.Online || state.OfflineSince.Valid {
		t.Fatalf("migrated default service state=%+v err=%v", state, err)
	}
	users, _ := st.ListUsers(ctx)
	if len(users) != 1 || users[0].Username != "legacy_v02" || users[0].PasswordHash != legacyHash {
		t.Fatalf("migration lost/changed users: %+v", users)
	}
	var sessionCount int
	if err := st.db.QueryRow(`SELECT COUNT(*) FROM sessions`).Scan(&sessionCount); err != nil || sessionCount != 1 {
		t.Fatalf("migration lost session: count=%d err=%v", sessionCount, err)
	}
	audit, err := st.AdminAudit(ctx, 10)
	if err != nil || len(audit) != 1 {
		t.Fatalf("migration lost audit: %+v err=%v", audit, err)
	}
	oldAudit := audit[0]
	if oldAudit.Action != "kick" || !oldAudit.TargetUserID.Valid || oldAudit.TargetUserID.Int64 != legacyID || oldAudit.TargetUsername != "legacy_v02" || oldAudit.Reason != "旧版审计保留" {
		t.Fatalf("old audit row changed: %+v", oldAudit)
	}
	if ips, err := st.ListUserIPs(ctx, legacyID); err != nil || len(ips) != 0 {
		t.Fatalf("migrated user should have no fabricated IP rows: %+v err=%v", ips, err)
	}

	// Service-wide action must succeed on the rebuilt admin_audit table with NULL target.
	offlineAt := now.Add(1 * time.Minute).Truncate(time.Second)
	offState, revoked, err := st.SetServiceOffline(ctx, "admin_test", serviceOfflineAuditReason, offlineAt)
	if err != nil || offState.Online || !offState.OfflineSince.Valid || offState.OfflineSince.Int64 != offlineAt.Unix() || revoked != 1 {
		t.Fatalf("SetServiceOffline migrated: state=%+v revoked=%d err=%v", offState, revoked, err)
	}
	if _, _, err := st.SetServiceOffline(ctx, "admin_test", serviceOfflineAuditReason, offlineAt.Add(time.Second)); !errors.Is(err, ErrAlreadyOffline) {
		t.Fatalf("repeat offline err=%v", err)
	}
	audit, _ = st.AdminAudit(ctx, 10)
	if len(audit) != 2 {
		t.Fatalf("audit after service offline len=%d: %+v", len(audit), audit)
	}
	newAudit := audit[0]
	if newAudit.ID <= oldAudit.ID || newAudit.Action != "service_offline" || newAudit.TargetUserID.Valid || newAudit.TargetUsername != "全站" || newAudit.Reason != serviceOfflineAuditReason {
		t.Fatalf("new service audit=%+v oldID=%d", newAudit, oldAudit.ID)
	}
	if audit[1].ID != oldAudit.ID || audit[1].Action != "kick" || audit[1].TargetUserID.Int64 != legacyID {
		t.Fatalf("old audit not preserved after rebuild: %+v", audit[1])
	}
	if err := st.Close(); err != nil {
		t.Fatalf("close store: %v", err)
	}

	// Reopen: migration is idempotent, offline state/time persists, old data remains.
	st2, err := OpenStore(dbPath)
	if err != nil {
		t.Fatalf("reopen migrated store: %v", err)
	}
	state, err = st2.ServiceState(ctx)
	if err != nil || state.Online || !state.OfflineSince.Valid || state.OfflineSince.Int64 != offlineAt.Unix() {
		t.Fatalf("state after restart=%+v err=%v", state, err)
	}
	users, _ = st2.ListUsers(ctx)
	if len(users) != 1 || users[0].PasswordHash != legacyHash {
		t.Fatalf("users after restart=%+v", users)
	}
	if err := st2.db.QueryRow(`SELECT COUNT(*) FROM sessions`).Scan(&sessionCount); err != nil || sessionCount != 0 {
		t.Fatalf("sessions after offline restart=%d err=%v", sessionCount, err)
	}
	audit, _ = st2.AdminAudit(ctx, 10)
	if len(audit) != 2 || audit[0].Action != "service_offline" || audit[1].ID != oldAudit.ID {
		t.Fatalf("audit after restart=%+v", audit)
	}
	// Go back online, restart, verify online persists.
	onAt := offlineAt.Add(2 * time.Minute)
	onState, err := st2.SetServiceOnline(ctx, "admin_test", serviceOnlineAuditReason, onAt)
	if err != nil || !onState.Online || onState.OfflineSince.Valid {
		t.Fatalf("SetServiceOnline state=%+v err=%v", onState, err)
	}
	if _, err := st2.SetServiceOnline(ctx, "admin_test", serviceOnlineAuditReason, onAt.Add(time.Second)); !errors.Is(err, ErrAlreadyOnline) {
		t.Fatalf("repeat online err=%v", err)
	}
	_ = st2.Close()
	st3, err := OpenStore(dbPath)
	if err != nil {
		t.Fatalf("reopen online store: %v", err)
	}
	defer st3.Close()
	state, _ = st3.ServiceState(ctx)
	if !state.Online || state.OfflineSince.Valid {
		t.Fatalf("online state not persisted: %+v", state)
	}
	audit, _ = st3.AdminAudit(ctx, 10)
	if len(audit) != 3 || audit[0].Action != "service_online" || audit[0].TargetUserID.Valid {
		t.Fatalf("audit after online restart=%+v", audit)
	}
}

func TestV030ServiceStatePersistsAcrossAppRestart(t *testing.T) {
	dir := t.TempDir()
	dbPath := filepath.Join(dir, "persist.db")
	opened := []*testEnv{}
	open := func() *testEnv {
		t.Helper()
		cfg := testConfig(t)
		cfg.DBPath = dbPath
		enableTestAdmin(t, &cfg)
		app, err := NewApp(cfg, discardLogger())
		if err != nil {
			t.Fatalf("NewApp(restart): %v", err)
		}
		env := &testEnv{t: t, app: app, srv: httptest.NewServer(app.Handler()), cfg: cfg}
		opened = append(opened, env)
		return env
	}
	t.Cleanup(func() {
		for _, env := range opened {
			_ = env.app.Close()
			env.srv.Close()
		}
	})
	env1 := open()
	adminCookie1, _, _ := mustAdminLogin(t, env1)
	_, _, _ = v030RegisterIP(t, env1, "persist_user", "Persist_User_Pass_1", "203.0.113.80")
	status, _, body := adminJSON(t, env1, http.MethodPost, "/api/admin/service/offline", adminCookie1, map[string]any{}, true, env1.srv.URL)
	if status != http.StatusOK {
		t.Fatalf("offline env1 status=%d body=%s", status, body)
	}
	ov1 := v030Overview(t, env1, adminCookie1)
	if ov1.OfflineSince == nil {
		t.Fatalf("env1 offlineSince nil")
	}
	offlineAt := *ov1.OfflineSince
	_ = env1.app.Close()
	env1.srv.Close()

	// New process (new admin memory sessions) opens the same SQLite file.
	env2 := open()
	adminCookie2, _, _ := mustAdminLogin(t, env2)
	st, _, _ := v030Status(t, env2)
	if st.Online || st.OfflineSince == nil || *st.OfflineSince != offlineAt {
		t.Fatalf("offline state not persistent across restart: %+v", st)
	}
	ov2 := v030Overview(t, env2, adminCookie2)
	if ov2.ServiceOnline || ov2.OfflineSince == nil || *ov2.OfflineSince != offlineAt || ov2.OnlineUsers != 0 {
		t.Fatalf("restart overview=%+v", ov2)
	}
	if status, _ := v030MeIP(t, env2, "", "203.0.113.80"); status != http.StatusServiceUnavailable {
		t.Fatalf("offline after restart /api/me status=%d", status)
	}
	if status, _, _ = v030LoginIP(t, env2, "persist_user", "Persist_User_Pass_1", "203.0.113.80"); status != http.StatusServiceUnavailable {
		t.Fatalf("offline after restart login status=%d", status)
	}
	status, _, body = adminJSON(t, env2, http.MethodPost, "/api/admin/service/online", adminCookie2, map[string]any{}, true, env2.srv.URL)
	if status != http.StatusOK {
		t.Fatalf("online env2 status=%d body=%s", status, body)
	}
	_ = env2.app.Close()
	env2.srv.Close()

	env3 := open()
	st, _, _ = v030Status(t, env3)
	if !st.Online || st.OfflineSince != nil {
		t.Fatalf("online state not persistent across restart: %+v", st)
	}
	status, _, body = v030LoginIP(t, env3, "persist_user", "Persist_User_Pass_1", "203.0.113.81")
	if status != http.StatusOK {
		t.Fatalf("login after online restart status=%d body=%s", status, body)
	}
}

func v030RawJSON(client *http.Client, method, url string, payload any, headers map[string]string) (int, http.Header, []byte, error) {
	var body io.Reader
	if payload != nil {
		b, err := json.Marshal(payload)
		if err != nil {
			return 0, nil, nil, err
		}
		body = bytes.NewReader(b)
	}
	req, err := http.NewRequest(method, url, body)
	if err != nil {
		return 0, nil, nil, err
	}
	for k, v := range headers {
		req.Header.Set(k, v)
	}
	resp, err := client.Do(req)
	if err != nil {
		return 0, nil, nil, err
	}
	defer resp.Body.Close()
	data, err := io.ReadAll(resp.Body)
	if err != nil {
		return resp.StatusCode, resp.Header.Clone(), data, err
	}
	return resp.StatusCode, resp.Header.Clone(), data, nil
}

func TestV030OfflineRaceNoSessionsOrWebSockets(t *testing.T) {
	env := newAdminTestEnv(t, func(c *Config) {
		c.WSMaxTotal = 256
		c.WSMaxPerIP = 256
		c.RegisterIPBurst = 10000
		c.RegisterIPRefill = 10000
		c.LoginIPBurst = 10000
		c.LoginIPRefill = 10000
	})
	adminCookie, _, _ := mustAdminLogin(t, env)
	baseCookie, baseUser, _ := v030RegisterIP(t, env, "race_base", "Race_Base_Pass_123", "203.0.113.100")
	_ = baseCookie

	client := &http.Client{Timeout: 5 * time.Second}
	stop := make(chan struct{})
	var wg sync.WaitGroup
	var mu sync.Mutex
	var cookies []string
	var wsEntries []struct {
		conn  *websocket.Conn
		errCh chan error
	}
	var registered, logged, wsOpened atomic.Int64

	// Registrars.
	for i := 0; i < 3; i++ {
		wg.Add(1)
		go func(i int) {
			defer wg.Done()
			for j := 0; j < 30; j++ {
				select {
				case <-stop:
					return
				default:
				}
				user := fmt.Sprintf("race_r%d_%d", i, j)
				status, h, _, err := v030RawJSON(client, http.MethodPost, env.srv.URL+"/api/auth/register",
					credentialsRequest{Username: user, Password: "Race_User_Pass_123"},
					map[string]string{"Content-Type": "application/json", "X-Forwarded-For": fmt.Sprintf("198.51.100.%d", 10+i*10+j%10)})
				if err != nil {
					continue
				}
				if status == http.StatusCreated {
					registered.Add(1)
					if ck := cookieHeaderFrom(h); ck != "" {
						mu.Lock()
						cookies = append(cookies, ck)
						mu.Unlock()
					}
				}
			}
		}(i)
	}
	// Login workers against an existing user.
	for i := 0; i < 3; i++ {
		wg.Add(1)
		go func(i int) {
			defer wg.Done()
			for j := 0; j < 20; j++ {
				select {
				case <-stop:
					return
				default:
				}
				status, h, _, err := v030RawJSON(client, http.MethodPost, env.srv.URL+"/api/auth/login",
					credentialsRequest{Username: "race_base", Password: "Race_Base_Pass_123"},
					map[string]string{"Content-Type": "application/json", "X-Forwarded-For": fmt.Sprintf("203.0.113.%d", 110+i*10+j%10)})
				if err != nil {
					continue
				}
				if status == http.StatusOK {
					logged.Add(1)
					if ck := cookieHeaderFrom(h); ck != "" {
						mu.Lock()
						cookies = append(cookies, ck)
						mu.Unlock()
					}
				}
			}
		}(i)
	}
	// WebSocket dialers racing the kill switch; each successful dial gets a
	// reader that records the eventual close error.
	for i := 0; i < 3; i++ {
		wg.Add(1)
		go func(i int) {
			defer wg.Done()
			for j := 0; j < 40; j++ {
				select {
				case <-stop:
					return
				default:
				}
				h := http.Header{"X-Forwarded-For": []string{fmt.Sprintf("2001:db8:2::%x", 100+i*16+j%16)}}
				conn, _, _, err := dialWSHeader(env, baseCookie, h)
				if err != nil || conn == nil {
					time.Sleep(time.Millisecond)
					continue
				}
				wsOpened.Add(1)
				entry := struct {
					conn  *websocket.Conn
					errCh chan error
				}{conn: conn, errCh: make(chan error, 1)}
				mu.Lock()
				wsEntries = append(wsEntries, entry)
				mu.Unlock()
				go func(c *websocket.Conn, ch chan error) {
					for {
						if _, _, err := c.ReadMessage(); err != nil {
							ch <- err
							return
						}
					}
				}(conn, entry.errCh)
			}
		}(i)
	}

	// Let some traffic overlap, then flip offline while all workers are active.
	time.Sleep(25 * time.Millisecond)
	status, _, body := adminJSON(t, env, http.MethodPost, "/api/admin/service/offline", adminCookie, map[string]any{}, true, env.srv.URL)
	if status != http.StatusOK {
		t.Fatalf("race offline status=%d body=%s", status, body)
	}
	close(stop)
	wg.Wait()

	// Give racing post-upgrade revalidation/kick grace timers a bounded moment to settle.
	waitUntil(t, 3*time.Second, func() bool {
		_, conns, _, _ := env.app.hub.PresenceSnapshot()
		return conns == 0
	})
	ov := v030Overview(t, env, adminCookie)
	if ov.ServiceOnline || ov.OnlineUsers != 0 || ov.OnlineConnections != 0 || ov.RoomCount != 0 || ov.InRoomUsers != 0 {
		t.Fatalf("overview after race offline=%+v", ov)
	}
	var sessionCount int
	if err := env.app.store.db.QueryRow(`SELECT COUNT(*) FROM sessions`).Scan(&sessionCount); err != nil || sessionCount != 0 {
		t.Fatalf("sessions remain after race offline: count=%d err=%v", sessionCount, err)
	}
	// Every WebSocket that was born during the race must be closed, and closed as
	// service_offline/4004 (including those that passed addReserved after offline
	// scanned the Hub and were kicked by post-add revalidation).
	mu.Lock()
	entries := append([]struct {
		conn  *websocket.Conn
		errCh chan error
	}{}, wsEntries...)
	cookieSnapshot := append([]string{}, cookies...)
	mu.Unlock()
	for idx, entry := range entries {
		select {
		case err := <-entry.errCh:
			var ce *websocket.CloseError
			if !errors.As(err, &ce) || ce.Code != wsCloseServiceOffline {
				t.Errorf("race ws[%d] close err=%v want CloseError %d", idx, err, wsCloseServiceOffline)
			}
		case <-time.After(3 * time.Second):
			t.Errorf("race ws[%d] was not closed after offline", idx)
			_ = entry.conn.Close()
		}
	}
	if registered.Load()+logged.Load() == 0 && wsOpened.Load() == 0 {
		t.Logf("race interleaving happened to be quiet: registered=%d logged=%d ws=%d", registered.Load(), logged.Load(), wsOpened.Load())
	}
	// No cookie obtained during the race may authenticate after offline succeeded.
	for idx, ck := range cookieSnapshot {
		status, _, _, err := v030RawJSON(client, http.MethodGet, env.srv.URL+"/api/me", nil, map[string]string{"Cookie": ck})
		if err != nil {
			t.Fatalf("race cookie %d /api/me err=%v", idx, err)
		}
		if status != http.StatusServiceUnavailable {
			t.Fatalf("race cookie %d /api/me status=%d want 503 while offline", idx, status)
		}
	}
	// New WS dial attempts during offline are rejected before upgrade.
	if conn, wsStatus, wsBody, err := dialWSHeader(env, baseCookie, nil); err == nil || wsStatus != http.StatusServiceUnavailable || !strings.Contains(string(wsBody), "service_offline") {
		if conn != nil {
			_ = conn.Close()
		}
		t.Fatalf("offline ws dial after race status=%d body=%s err=%v", wsStatus, wsBody, err)
	}

	// Restore online: old cookies remain dead; fresh login/WS works; counts restart from zero.
	status, _, body = adminJSON(t, env, http.MethodPost, "/api/admin/service/online", adminCookie, map[string]any{}, true, env.srv.URL)
	if status != http.StatusOK {
		t.Fatalf("race online status=%d body=%s", status, body)
	}
	for idx, ck := range cookieSnapshot {
		if len(cookieSnapshot) > 12 && idx >= 12 {
			break
		}
		status, _, _, err := v030RawJSON(client, http.MethodGet, env.srv.URL+"/api/me", nil, map[string]string{"Cookie": ck})
		if err != nil || status == http.StatusOK {
			t.Fatalf("old race cookie %d still works after online: status=%d err=%v", idx, status, err)
		}
	}
	status, _, body = v030LoginIP(t, env, "race_base", "Race_Base_Pass_123", "203.0.113.101")
	if status != http.StatusOK {
		t.Fatalf("fresh login after race online status=%d body=%s", status, body)
	}
	// The new login cookie comes from a fresh helper call; reuse the response headers.
	status, h, body := v030LoginIP(t, env, "race_base", "Race_Base_Pass_123", "203.0.113.102")
	if status != http.StatusOK {
		t.Fatalf("second fresh login status=%d body=%s", status, body)
	}
	freshCookie := cookieHeaderFrom(h)
	wsFresh, _ := v030DialWS(t, env, freshCookie, "203.0.113.102")
	defer wsFresh.close()
	ov = v030Overview(t, env, adminCookie)
	if !ov.ServiceOnline || ov.OnlineUsers != 1 || ov.OnlineConnections != 1 {
		t.Fatalf("overview after race online=%+v", ov)
	}
	_ = baseUser
}
