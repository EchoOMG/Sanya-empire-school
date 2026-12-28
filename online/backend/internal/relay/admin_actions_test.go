package relay

import (
	"bytes"
	"encoding/json"
	"fmt"
	"net/http"
	"strconv"
	"strings"
	"testing"
	"time"
)

type adminOverviewTest struct {
	TotalUsers        int         `json:"totalUsers"`
	BannedUsers       int         `json:"bannedUsers"`
	OnlineUsers       int         `json:"onlineUsers"`
	OnlineConnections int         `json:"onlineConnections"`
	InRoomUsers       int         `json:"inRoomUsers"`
	RoomCount         int         `json:"roomCount"`
	ServerTime        string      `json:"serverTime"`
	Admin             adminPublic `json:"admin"`
	ExpiresAt         string      `json:"expiresAt"`
	IdleExpiresAt     string      `json:"idleExpiresAt"`
}

type adminActionRespTest struct {
	OK                bool   `json:"ok"`
	Action            string `json:"action"`
	UserID            int64  `json:"userId"`
	Username          string `json:"username"`
	ClosedConnections int    `json:"closedConnections"`
	RevokedSessions   int64  `json:"revokedSessions"`
	Banned            bool   `json:"banned"`
	Reason            string `json:"reason"`
}

func fetchAdminOverview(t *testing.T, env *testEnv, adminCookie string) adminOverviewTest {
	t.Helper()
	status, _, body := adminGet(t, env, "/api/admin/overview", adminCookie)
	if status != http.StatusOK {
		t.Fatalf("overview status=%d body=%s", status, body)
	}
	var o adminOverviewTest
	if err := json.Unmarshal(body, &o); err != nil {
		t.Fatalf("decode overview: %v (%s)", err, body)
	}
	return o
}

func loginCookieValue(t *testing.T, env *testEnv, username, password string) (string, string, http.Header) {
	t.Helper()
	status, h, body := loginUser(t, env, username, password)
	if status != http.StatusOK {
		t.Fatalf("login %s: status=%d body=%s", username, status, body)
	}
	c := cookieHeaderFrom(h)
	parsed := cookieFromHeaders(h)
	if c == "" || parsed == nil {
		t.Fatalf("login %s missing cookie", username)
	}
	return c, parsed.Value, h
}

func TestAdminOverviewListKickBanUnbanAndAudit(t *testing.T) {
	env := newAdminTestEnv(t, nil)
	cookieA0, alice, _ := registerUser(t, env, "Flow_Alice", "12345678")
	cookieB0, bob, _ := registerUser(t, env, "Flow_Bob", "12345678")
	cookieC0, carol, _ := registerUser(t, env, "Flow_Carol", "12345678")
	cookieA, tokenA, _ := loginCookieValue(t, env, "Flow_Alice", "12345678")
	cookieB, tokenB, _ := loginCookieValue(t, env, "Flow_Bob", "12345678")
	tokenA0 := strings.TrimPrefix(cookieA0, cookieName+"=")
	tokenB0 := strings.TrimPrefix(cookieB0, cookieName+"=")
	tokenC0 := strings.TrimPrefix(cookieC0, cookieName+"=")

	// Two players online, both in one room; Carol only has an offline session.
	a, _ := mustDialWS(t, env, cookieA, env.srv.URL)
	b, _ := mustDialWS(t, env, cookieB, env.srv.URL)
	a.send(map[string]any{"type": "create_room"})
	code := a.expectType("room_created", 2*time.Second)["roomCode"].(string)
	b.send(map[string]any{"type": "join_room", "roomCode": code})
	b.expectType("room_joined", 2*time.Second)
	a.expectType("peer_joined", 2*time.Second)

	adminCookie, _, _ := mustAdminLogin(t, env)

	o := fetchAdminOverview(t, env, adminCookie)
	if o.TotalUsers != 3 || o.BannedUsers != 0 || o.OnlineUsers != 2 || o.OnlineConnections != 2 || o.InRoomUsers != 2 || o.RoomCount != 1 {
		t.Fatalf("initial overview wrong: %+v", o)
	}
	if o.Admin.Username != testAdminUsername || o.ServerTime == "" || o.ExpiresAt == "" || o.IdleExpiresAt == "" {
		t.Fatalf("overview metadata wrong: %+v", o)
	}
	mustParseRFC3339(t, o.ServerTime)
	mustParseRFC3339(t, o.ExpiresAt)
	mustParseRFC3339(t, o.IdleExpiresAt)

	status, _, rawUsers := adminGet(t, env, "/api/admin/users", adminCookie)
	if status != http.StatusOK {
		t.Fatalf("users status=%d body=%s", status, rawUsers)
	}
	noForbiddenUserFields(t, rawUsers, tokenA, tokenB, tokenC0, tokenA0, tokenB0)
	if bytes.Contains(rawUsers, []byte("password")) {
		t.Fatalf("admin users response contains a password marker")
	}
	users := adminUsersByID(t, rawUsers)
	if len(users) != 3 {
		t.Fatalf("users len=%d want 3", len(users))
	}
	ua := users[alice.ID]
	if ua.Username != "Flow_Alice" || !ua.Online || ua.WSConnections != 1 || !ua.InRoom || ua.RoomCode != code || ua.Banned || ua.BannedAt != nil || ua.BannedReason != "" || ua.BannedBy != "" {
		t.Fatalf("alice view wrong: %+v", ua)
	}
	if ua.LastLoginAt == nil || ua.CreatedAt == "" {
		t.Fatalf("alice timestamps missing: %+v", ua)
	}
	mustParseRFC3339(t, ua.CreatedAt)
	if tm := mustParseRFC3339(t, *ua.LastLoginAt); time.Since(tm) > time.Minute || time.Until(tm) > time.Minute {
		t.Fatalf("alice lastLoginAt not recent: %v", tm)
	}
	ub := users[bob.ID]
	if ub.Username != "Flow_Bob" || !ub.Online || ub.WSConnections != 1 || !ub.InRoom || ub.RoomCode != code || ub.Banned || ub.LastLoginAt == nil {
		t.Fatalf("bob view wrong: %+v", ub)
	}
	uc := users[carol.ID]
	if uc.Username != "Flow_Carol" || uc.Online || uc.WSConnections != 0 || uc.InRoom || uc.RoomCode != "" || uc.Banned || uc.LastLoginAt != nil {
		t.Fatalf("carol view wrong: %+v", uc)
	}

	// Server-side filters.
	filterCases := []struct {
		query string
		want  int
	}{
		{"?status=online", 2},
		{"?status=offline", 1},
		{"?status=banned", 0},
		{"?q=ali", 1},
		{"?q=" + strconv.FormatInt(bob.ID, 10), 1},
		{"?q=no-such-user", 0},
	}
	for _, tc := range filterCases {
		status, _, raw := adminGet(t, env, "/api/admin/users"+tc.query, adminCookie)
		if status != http.StatusOK {
			t.Fatalf("users%s status=%d body=%s", tc.query, status, raw)
		}
		var resp struct {
			Users      []adminUserView `json:"users"`
			Total      int             `json:"total"`
			TotalUsers int             `json:"totalUsers"`
		}
		if err := json.Unmarshal(raw, &resp); err != nil {
			t.Fatalf("decode users%s: %v", tc.query, err)
		}
		if resp.Total != tc.want || len(resp.Users) != tc.want || resp.TotalUsers != 3 {
			t.Fatalf("users%s total=%d len=%d totalUsers=%d want=%d", tc.query, resp.Total, len(resp.Users), resp.TotalUsers, tc.want)
		}
	}

	// CSRF/origin guards: no state change and no WS error on rejected requests.
	kickPath := fmt.Sprintf("/api/admin/users/%d/kick", alice.ID)
	status, _, body := adminJSON(t, env, http.MethodPost, kickPath, adminCookie, map[string]any{"reason": "x"}, false, env.srv.URL)
	if status != http.StatusForbidden || errorCode(t, body) != "csrf_header_required" {
		t.Fatalf("kick without CSRF header: status=%d body=%s", status, body)
	}
	status, _, body = rawRequest(t, http.MethodPost, env.srv.URL+kickPath, []byte(`{"reason":"x"}`), map[string]string{
		"Content-Type": "application/json", "Cookie": adminCookie, "Origin": env.srv.URL, "X-Requested-With": "wrong",
	})
	if status != http.StatusForbidden || errorCode(t, body) != "csrf_header_required" {
		t.Fatalf("kick with wrong CSRF header: status=%d body=%s", status, body)
	}
	status, _, body = adminJSON(t, env, http.MethodPost, kickPath, adminCookie, map[string]any{"reason": "x"}, true, "https://evil.example")
	if status != http.StatusForbidden || errorCode(t, body) != "origin_forbidden" {
		t.Fatalf("cross-origin kick: status=%d body=%s", status, body)
	}
	if o := fetchAdminOverview(t, env, adminCookie); o.OnlineUsers != 2 || o.OnlineConnections != 2 {
		t.Fatalf("rejected kick changed presence: %+v", o)
	}
	a.expectNone(100 * time.Millisecond)

	// Kick Alice: error+kicked then close 4001; Bob sees peer_left; sessions gone.
	reasonKickAlice := "  测试踢出\n<script>alert(1)</script>  "
	wantKickAlice := "测试踢出<script>alert(1)</script>"
	status, _, body = adminJSON(t, env, http.MethodPost, kickPath, adminCookie, adminActionPayload(&reasonKickAlice), true, env.srv.URL)
	if status != http.StatusOK {
		t.Fatalf("kick alice status=%d body=%s", status, body)
	}
	var ar adminActionRespTest
	if err := json.Unmarshal(body, &ar); err != nil {
		t.Fatalf("decode kick response: %v (%s)", err, body)
	}
	if !ar.OK || ar.Action != "kick" || ar.UserID != alice.ID || ar.Username != "Flow_Alice" || ar.ClosedConnections != 1 || ar.RevokedSessions != 2 || ar.Banned || ar.Reason != wantKickAlice {
		t.Fatalf("kick response wrong: %+v", ar)
	}
	expectWSAdminClose(t, a, "kicked", wsCloseKicked)
	left := b.expectType("peer_left", 2*time.Second)
	numberEq(t, left["userId"], float64(alice.ID))
	o = fetchAdminOverview(t, env, adminCookie)
	if o.TotalUsers != 3 || o.OnlineUsers != 1 || o.OnlineConnections != 1 || o.InRoomUsers != 1 || o.RoomCount != 1 || o.BannedUsers != 0 {
		t.Fatalf("overview after kick alice wrong: %+v", o)
	}
	for _, old := range []string{cookieA0, cookieA} {
		status, _, body = rawRequest(t, http.MethodGet, env.srv.URL+"/api/me", nil, map[string]string{"Cookie": old})
		if status != http.StatusUnauthorized {
			t.Fatalf("old alice cookie valid after kick: status=%d body=%s", status, body)
		}
	}
	// Kick does not ban: Alice can log in again immediately.
	_, _, _ = loginCookieValue(t, env, "Flow_Alice", "12345678")

	// Kick offline Carol: no WS closed, her one session is revoked, audit records empty reason.
	status, _, body = adminRequest(t, env, http.MethodPost, fmt.Sprintf("/api/admin/users/%d/kick", carol.ID), adminCookie, nil, "application/json", true, env.srv.URL)
	if status != http.StatusOK {
		t.Fatalf("kick carol status=%d body=%s", status, body)
	}
	ar = adminActionRespTest{}
	if err := json.Unmarshal(body, &ar); err != nil {
		t.Fatal(err)
	}
	if !ar.OK || ar.Action != "kick" || ar.ClosedConnections != 0 || ar.RevokedSessions != 1 || ar.Banned || ar.Reason != "" {
		t.Fatalf("offline kick response wrong: %+v", ar)
	}
	status, _, _ = rawRequest(t, http.MethodGet, env.srv.URL+"/api/me", nil, map[string]string{"Cookie": cookieC0})
	if status != http.StatusUnauthorized {
		t.Fatalf("carol old cookie valid after kick")
	}
	_, _, _ = loginCookieValue(t, env, "Flow_Carol", "12345678")

	// Ban Bob: banned error+close 4003, sessions revoked, room empties, ban persisted.
	reasonBanBob := "  <script>alert(1)</script>\n演示封禁  "
	wantBanBob := "<script>alert(1)</script>演示封禁"
	status, _, body = adminJSON(t, env, http.MethodPost, fmt.Sprintf("/api/admin/users/%d/ban", bob.ID), adminCookie, adminActionPayload(&reasonBanBob), true, env.srv.URL)
	if status != http.StatusOK {
		t.Fatalf("ban bob status=%d body=%s", status, body)
	}
	ar = adminActionRespTest{}
	_ = json.Unmarshal(body, &ar)
	if !ar.OK || ar.Action != "ban" || ar.UserID != bob.ID || ar.ClosedConnections != 1 || ar.RevokedSessions != 2 || !ar.Banned || ar.Reason != wantBanBob {
		t.Fatalf("ban response wrong: %+v", ar)
	}
	expectWSAdminClose(t, b, "banned", wsCloseBanned)
	o = fetchAdminOverview(t, env, adminCookie)
	if o.TotalUsers != 3 || o.BannedUsers != 1 || o.OnlineUsers != 0 || o.OnlineConnections != 0 || o.InRoomUsers != 0 || o.RoomCount != 0 {
		t.Fatalf("overview after ban bob wrong: %+v", o)
	}
	status, _, _ = rawRequest(t, http.MethodGet, env.srv.URL+"/api/me", nil, map[string]string{"Cookie": cookieB0})
	if status != http.StatusUnauthorized {
		t.Fatalf("bob old cookie valid after ban")
	}
	status, _, _ = rawRequest(t, http.MethodGet, env.srv.URL+"/api/me", nil, map[string]string{"Cookie": cookieB})
	if status != http.StatusUnauthorized {
		t.Fatalf("bob login cookie valid after ban")
	}
	_, wsStatus, wsBody, wsErr := dialWSHeader(env, cookieB, nil)
	if wsErr == nil || wsStatus != http.StatusUnauthorized {
		t.Fatalf("banned player WS handshake not rejected: err=%v status=%d body=%s", wsErr, wsStatus, wsBody)
	}
	status, h, body := loginUser(t, env, "Flow_Bob", "12345678")
	if status != http.StatusForbidden || errorCode(t, body) != "account_banned" {
		t.Fatalf("banned login: status=%d body=%s", status, body)
	}
	if !bytes.Contains(body, []byte(`"message":"该账号已被封禁"`)) || len(h.Values("Set-Cookie")) != 0 {
		t.Fatalf("banned login leaked reason or set cookie: headers=%v body=%s", h.Values("Set-Cookie"), body)
	}
	// Wrong password for a banned user still gets generic 401, not ban disclosure.
	status, _, body = loginUser(t, env, "Flow_Bob", "wrong-password")
	if status != http.StatusUnauthorized || errorCode(t, body) != "invalid_credentials" {
		t.Fatalf("banned wrong password: status=%d body=%s", status, body)
	}
	if _, err := env.app.store.UserByUsername(t.Context(), "flow_bob"); err != nil {
		t.Fatal(err)
	}
	status, _, rawUsers = adminGet(t, env, "/api/admin/users", adminCookie)
	if status != http.StatusOK {
		t.Fatalf("users after ban status=%d", status)
	}
	ub = adminUsersByID(t, rawUsers)[bob.ID]
	if !ub.Banned || ub.BannedAt == nil || ub.BannedReason != wantBanBob || ub.BannedBy != testAdminUsername || ub.Online || ub.WSConnections != 0 || ub.InRoom || ub.RoomCode != "" {
		t.Fatalf("banned bob view wrong: %+v", ub)
	}
	mustParseRFC3339(t, *ub.BannedAt)
	var dbBannedAt *int64
	var dbReason, dbBy *string
	if err := env.app.store.db.QueryRow(`SELECT banned_at, ban_reason, banned_by FROM users WHERE id = ?`, bob.ID).Scan(&dbBannedAt, &dbReason, &dbBy); err != nil {
		t.Fatalf("read ban row: %v", err)
	}
	if dbBannedAt == nil || dbReason == nil || *dbReason != wantBanBob || dbBy == nil || *dbBy != testAdminUsername {
		t.Fatalf("ban DB row wrong: at=%v reason=%v by=%v", dbBannedAt, dbReason, dbBy)
	}
	// Repeating ban is a 409 and does not add an audit row.
	status, _, body = adminJSON(t, env, http.MethodPost, fmt.Sprintf("/api/admin/users/%d/ban", bob.ID), adminCookie, map[string]any{"reason": "again"}, true, env.srv.URL)
	if status != http.StatusConflict || errorCode(t, body) != "already_banned" {
		t.Fatalf("repeat ban: status=%d body=%s", status, body)
	}

	// Unban: clears metadata, no auto-login, old sessions stay revoked.
	reasonUnban := "  误封\n复核  "
	wantUnban := "误封复核"
	status, _, body = adminJSON(t, env, http.MethodPost, fmt.Sprintf("/api/admin/users/%d/unban", bob.ID), adminCookie, adminActionPayload(&reasonUnban), true, env.srv.URL)
	if status != http.StatusOK {
		t.Fatalf("unban bob status=%d body=%s", status, body)
	}
	ar = adminActionRespTest{}
	_ = json.Unmarshal(body, &ar)
	if !ar.OK || ar.Action != "unban" || ar.UserID != bob.ID || ar.ClosedConnections != 0 || ar.RevokedSessions != 0 || ar.Banned || ar.Reason != wantUnban {
		t.Fatalf("unban response wrong: %+v", ar)
	}
	status, _, _ = rawRequest(t, http.MethodGet, env.srv.URL+"/api/me", nil, map[string]string{"Cookie": cookieB})
	if status != http.StatusUnauthorized {
		t.Fatalf("old bob session restored by unban")
	}
	o = fetchAdminOverview(t, env, adminCookie)
	if o.BannedUsers != 0 {
		t.Fatalf("overview after unban banned=%d", o.BannedUsers)
	}
	status, _, rawUsers = adminGet(t, env, "/api/admin/users", adminCookie)
	if status != http.StatusOK {
		t.Fatalf("users after unban status=%d", status)
	}
	ub = adminUsersByID(t, rawUsers)[bob.ID]
	if ub.Banned || ub.BannedAt != nil || ub.BannedReason != "" || ub.BannedBy != "" {
		t.Fatalf("unbanned bob view still has ban metadata: %+v", ub)
	}
	status, _, body = adminJSON(t, env, http.MethodPost, fmt.Sprintf("/api/admin/users/%d/unban", bob.ID), adminCookie, map[string]any{}, true, env.srv.URL)
	if status != http.StatusConflict || errorCode(t, body) != "not_banned" {
		t.Fatalf("repeat unban: status=%d body=%s", status, body)
	}
	_, _, _ = loginCookieValue(t, env, "Flow_Bob", "12345678")

	// Audit: newest first, four successful actions, rejected repeats not recorded.
	status, _, body = adminGet(t, env, "/api/admin/audit?limit=50", adminCookie)
	if status != http.StatusOK {
		t.Fatalf("audit status=%d body=%s", status, body)
	}
	if bytes.Contains(body, []byte(tokenA)) || bytes.Contains(body, []byte(tokenB)) || bytes.Contains(body, []byte("12345678")) {
		t.Fatalf("audit output leaked token or password")
	}
	var auditResp struct {
		Items      []adminAuditView `json:"items"`
		Count      int              `json:"count"`
		ServerTime string           `json:"serverTime"`
	}
	if err := json.Unmarshal(body, &auditResp); err != nil {
		t.Fatalf("decode audit: %v (%s)", err, body)
	}
	if auditResp.Count != 4 || len(auditResp.Items) != 4 {
		t.Fatalf("audit count=%d items=%d want 4: %s", auditResp.Count, len(auditResp.Items), body)
	}
	wantAudit := []struct {
		action, target, reason string
	}{
		{"unban", "Flow_Bob", wantUnban},
		{"ban", "Flow_Bob", wantBanBob},
		{"kick", "Flow_Carol", ""},
		{"kick", "Flow_Alice", wantKickAlice},
	}
	for i, want := range wantAudit {
		got := auditResp.Items[i]
		if got.Action != want.action || got.TargetUsername != want.target || got.Reason != want.reason || got.AdminName != testAdminUsername || got.ID <= 0 {
			t.Fatalf("audit[%d]=%+v want action=%s target=%s reason=%q", i, got, want.action, want.target, want.reason)
		}
		mustParseRFC3339(t, got.CreatedAt)
	}
	if auditResp.Items[0].ID <= auditResp.Items[1].ID || auditResp.Items[1].ID <= auditResp.Items[2].ID || auditResp.Items[2].ID <= auditResp.Items[3].ID {
		t.Fatalf("audit not ordered newest-first: %+v", auditResp.Items)
	}
	var auditCount int
	if err := env.app.store.db.QueryRow(`SELECT COUNT(*) FROM admin_audit`).Scan(&auditCount); err != nil || auditCount != 4 {
		t.Fatalf("admin_audit rows=%d err=%v", auditCount, err)
	}
	status, _, body = adminGet(t, env, "/api/admin/audit?limit=2", adminCookie)
	if status != http.StatusOK {
		t.Fatalf("audit limit=2 status=%d", status)
	}
	auditResp = struct {
		Items      []adminAuditView `json:"items"`
		Count      int              `json:"count"`
		ServerTime string           `json:"serverTime"`
	}{}
	_ = json.Unmarshal(body, &auditResp)
	if auditResp.Count != 2 || len(auditResp.Items) != 2 || auditResp.Items[0].Action != "unban" {
		t.Fatalf("audit limit=2 wrong: %+v", auditResp)
	}
}

func TestAdminActionValidationCSRFAndMethods(t *testing.T) {
	env := newAdminTestEnv(t, nil)
	_, target, _ := registerUser(t, env, "Valid_Target", "12345678")
	adminCookie, _, _ := mustAdminLogin(t, env)

	actionBase := fmt.Sprintf("/api/admin/users/%d", target.ID)

	// HTTP methods return JSON 405 with Allow (with valid admin session).
	methodCases := []struct {
		method, path, allow string
	}{
		{http.MethodGet, "/api/admin/users/" + strconv.FormatInt(target.ID, 10) + "/kick", "POST"},
		{http.MethodPost, "/api/admin/me", "GET"},
		{http.MethodPost, "/api/admin/overview", "GET"},
		{http.MethodPost, "/api/admin/users", "GET"},
		{http.MethodPost, "/api/admin/audit", "GET"},
		{http.MethodGet, "/api/admin/logout", "POST"},
	}
	for _, tc := range methodCases {
		status, h, body := adminJSON(t, env, tc.method, tc.path, adminCookie, map[string]any{}, false, "")
		if status != http.StatusMethodNotAllowed || errorCode(t, body) != "method_not_allowed" || h.Get("Allow") != tc.allow {
			t.Fatalf("%s %s: status=%d allow=%q body=%s", tc.method, tc.path, status, h.Get("Allow"), body)
		}
	}

	// Unknown admin routes: 401 without admin session, 404 with admin session.
	status, _, body := adminGet(t, env, "/api/admin/does-not-exist", "")
	if status != http.StatusUnauthorized || errorCode(t, body) != "admin_unauthorized" {
		t.Fatalf("unknown admin route anonymous: status=%d body=%s", status, body)
	}
	status, _, body = adminGet(t, env, "/api/admin/does-not-exist", adminCookie)
	if status != http.StatusNotFound || errorCode(t, body) != "not_found" {
		t.Fatalf("unknown admin route with session: status=%d body=%s", status, body)
	}
	status, _, body = adminJSON(t, env, http.MethodPost, "/api/admin/users/1/explode", adminCookie, map[string]any{}, true, env.srv.URL)
	if status != http.StatusNotFound || errorCode(t, body) != "not_found" {
		t.Fatalf("unknown action: status=%d body=%s", status, body)
	}

	// Body strictness, Content-Type and reason validation.
	status, _, body = adminRequest(t, env, http.MethodPost, actionBase+"/kick", adminCookie, []byte(`{"reason":"x","extra":1}`), "application/json", true, env.srv.URL)
	if status != http.StatusBadRequest || errorCode(t, body) != "invalid_request" {
		t.Fatalf("kick unknown field: status=%d body=%s", status, body)
	}
	status, _, body = adminRequest(t, env, http.MethodPost, actionBase+"/kick", adminCookie, []byte(`{"reason":123}`), "application/json", true, env.srv.URL)
	if status != http.StatusBadRequest || errorCode(t, body) != "invalid_request" {
		t.Fatalf("kick non-string reason: status=%d body=%s", status, body)
	}
	status, _, body = adminRequest(t, env, http.MethodPost, actionBase+"/kick", adminCookie, []byte(`[]`), "application/json", true, env.srv.URL)
	if status != http.StatusBadRequest || errorCode(t, body) != "invalid_request" {
		t.Fatalf("kick array body: status=%d body=%s", status, body)
	}
	status, _, body = adminRequest(t, env, http.MethodPost, actionBase+"/kick", adminCookie, []byte(`{"reason":"x"}`), "text/plain", true, env.srv.URL)
	if status != http.StatusUnsupportedMediaType || errorCode(t, body) != "unsupported_media_type" {
		t.Fatalf("kick wrong content type: status=%d body=%s", status, body)
	}
	huge := []byte(`{"reason":"` + strings.Repeat("a", 1<<20) + `"}`)
	status, _, body = adminRequest(t, env, http.MethodPost, actionBase+"/kick", adminCookie, huge, "application/json", true, env.srv.URL)
	if status != http.StatusRequestEntityTooLarge || errorCode(t, body) != "payload_too_large" {
		t.Fatalf("kick oversized body: status=%d body=%s", status, body)
	}
	for _, raw := range []string{`{}`, `{"reason":"   "}`, `{"reason":"\n\t\r"}`} {
		status, _, body = adminRequest(t, env, http.MethodPost, actionBase+"/ban", adminCookie, []byte(raw), "application/json", true, env.srv.URL)
		if status != http.StatusBadRequest || errorCode(t, body) != "reason_required" {
			t.Fatalf("ban missing reason %s: status=%d body=%s", raw, status, body)
		}
	}
	tooLong := strings.Repeat("长", 201)
	status, _, body = adminJSON(t, env, http.MethodPost, actionBase+"/ban", adminCookie, map[string]any{"reason": tooLong}, true, env.srv.URL)
	if status != http.StatusBadRequest || errorCode(t, body) != "reason_too_long" {
		t.Fatalf("ban reason 201 runes: status=%d body=%s", status, body)
	}
	exact200 := strings.Repeat("好", 200) + "\n"
	status, _, body = adminJSON(t, env, http.MethodPost, actionBase+"/ban", adminCookie, map[string]any{"reason": exact200}, true, env.srv.URL)
	if status != http.StatusOK {
		t.Fatalf("ban reason 200 runes + control accepted after strip: status=%d body=%s", status, body)
	}
	// Empty unban body is allowed; 200 repeated unban would be 409, so use valid.
	status, _, body = adminRequest(t, env, http.MethodPost, actionBase+"/unban", adminCookie, nil, "application/json", true, env.srv.URL)
	if status != http.StatusOK {
		t.Fatalf("unban with empty body: status=%d body=%s", status, body)
	}

	// Path/user ID validation and not-found.
	for _, badPath := range []string{
		"/api/admin/users/abc/kick",
		"/api/admin/users/0/kick",
		"/api/admin/users/-1/kick",
		"/api/admin/users/999999999999999999999999/kick",
		"/api/admin/users/+1/kick",
	} {
		status, _, body = adminJSON(t, env, http.MethodPost, badPath, adminCookie, map[string]any{}, true, env.srv.URL)
		if status != http.StatusBadRequest || errorCode(t, body) != "invalid_user_id" {
			t.Fatalf("bad path %s: status=%d body=%s", badPath, status, body)
		}
	}
	for _, path := range []string{"/api/admin/users/987654321/kick", "/api/admin/users/987654321/ban", "/api/admin/users/987654321/unban"} {
		payload := map[string]any{}
		if strings.HasSuffix(path, "/ban") {
			payload["reason"] = "x"
		}
		status, _, body = adminJSON(t, env, http.MethodPost, path, adminCookie, payload, true, env.srv.URL)
		if status != http.StatusNotFound || errorCode(t, body) != "user_not_found" {
			t.Fatalf("missing user %s: status=%d body=%s", path, status, body)
		}
	}

	// Query validation.
	for _, path := range []string{"/api/admin/users?status=deleted", "/api/admin/users?q=" + strings.Repeat("x", 65), "/api/admin/audit?limit=0", "/api/admin/audit?limit=201", "/api/admin/audit?limit=abc"} {
		status, _, body = adminGet(t, env, path, adminCookie)
		if status != http.StatusBadRequest {
			t.Fatalf("invalid query %s: status=%d body=%s", path, status, body)
		}
	}

	// Admin login body limits (1 MiB).
	loginHuge := []byte(`{"username":"admin","password":"` + strings.Repeat("a", 1<<20) + `"}`)
	status, _, body = adminRequest(t, env, http.MethodPost, "/api/admin/login", "", loginHuge, "application/json", false, "")
	if status != http.StatusRequestEntityTooLarge || errorCode(t, body) != "payload_too_large" {
		t.Fatalf("oversized admin login: status=%d body=%s", status, body)
	}

	// Successful audit count should be exactly ban + unban from this test.
	status, _, body = adminGet(t, env, "/api/admin/audit?limit=50", adminCookie)
	if status != http.StatusOK {
		t.Fatalf("audit status=%d", status)
	}
	if !bytes.Contains(body, []byte(`"count":2`)) {
		t.Fatalf("unexpected audit count after validation actions: %s", body)
	}
}
