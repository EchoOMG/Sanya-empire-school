package relay

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"net/http"
	"strings"
	"testing"
	"time"
)

func TestAdminDisabledByDefaultAndConfigValidation(t *testing.T) {
	env := newTestEnv(t, nil)
	for _, tc := range []struct {
		method, path, body string
	}{
		{http.MethodGet, "/api/admin/overview", ""},
		{http.MethodPost, "/api/admin/login", `{"username":"admin","password":"whatever123"}`},
		{http.MethodGet, "/api/admin/me", ""},
		{http.MethodGet, "/api/admin/users", ""},
		{http.MethodGet, "/admin/", ""},
	} {
		h := map[string]string{}
		if tc.body != "" {
			h["Content-Type"] = "application/json"
		}
		status, respH, body := rawRequest(t, tc.method, env.srv.URL+tc.path, []byte(tc.body), h)
		if status != http.StatusNotFound || errorCode(t, body) != "not_found" {
			t.Fatalf("disabled %s %s: status=%d body=%s", tc.method, tc.path, status, body)
		}
		if len(respH.Values("Set-Cookie")) != 0 {
			t.Fatalf("disabled admin route set cookie")
		}
	}
	if env.app.adminSessions != nil || env.app.adminLoginIP != nil || env.app.adminGuard != nil {
		t.Fatal("admin runtime state initialized while disabled")
	}

	cfg := testConfig(t)
	hash, err := HashPassword("Admin_Test_Secret_9x", cfg.Argon)
	if err != nil {
		t.Fatal(err)
	}
	cfg.AdminEnabled = true
	cfg.AdminPasswordHash = hash
	cfg.AdminUsername = ""
	if err := cfg.Validate(); err == nil {
		t.Fatal("admin enabled without username accepted")
	}
	cfg.AdminUsername = "bad admin name"
	if err := cfg.Validate(); err == nil {
		t.Fatal("admin username with space accepted")
	}
	cfg.AdminUsername = "admin_test"
	for _, badHash := range []string{"", "plaintext", "$2a$10$notargon2", "$argon2id$v=19$m=1,t=1,p=1$bad$bad"} {
		cfg.AdminPasswordHash = badHash
		if err := cfg.Validate(); err == nil {
			t.Fatalf("bad admin hash %q accepted", badHash)
		}
	}
	cfg.AdminPasswordHash = hash
	if err := cfg.Validate(); err != nil {
		t.Fatalf("valid admin config rejected: %v", err)
	}

	b64 := base64.StdEncoding.EncodeToString([]byte(hash))
	t.Setenv("ADMIN_USERNAME", "root_admin")
	t.Setenv("ADMIN_PASSWORD_HASH", "")
	t.Setenv("ADMIN_PASSWORD_HASH_B64", b64)
	t.Setenv("ADMIN_SESSION_TTL_MIN", "15")
	t.Setenv("ADMIN_IDLE_TIMEOUT_MIN", "5")
	loaded, err := LoadConfig()
	if err != nil {
		t.Fatalf("LoadConfig admin b64: %v", err)
	}
	if !loaded.AdminEnabled || loaded.AdminUsername != "root_admin" || loaded.AdminPasswordHash != hash ||
		loaded.AdminSessionTTL != 15*time.Minute || loaded.AdminIdleTimeout != 5*time.Minute {
		t.Fatalf("admin config loaded wrong: enabled=%v user=%q ttl=%v idle=%v", loaded.AdminEnabled, loaded.AdminUsername, loaded.AdminSessionTTL, loaded.AdminIdleTimeout)
	}
	t.Setenv("ADMIN_PASSWORD_HASH", hash)
	if _, err := LoadConfig(); err == nil {
		t.Fatal("both raw and b64 admin hashes accepted")
	}
	t.Setenv("ADMIN_PASSWORD_HASH", "")
	t.Setenv("ADMIN_PASSWORD_HASH_B64", "")
	if _, err := LoadConfig(); err == nil {
		t.Fatal("username without admin hash accepted")
	}
	t.Setenv("ADMIN_PASSWORD_HASH_B64", "!!!not-base64!!!")
	if _, err := LoadConfig(); err == nil {
		t.Fatal("invalid base64 admin hash accepted")
	}
	t.Setenv("ADMIN_USERNAME", "")
	t.Setenv("ADMIN_PASSWORD_HASH_B64", "")
	loaded, err = LoadConfig()
	if err != nil || loaded.AdminEnabled {
		t.Fatalf("empty admin env should be disabled: enabled=%v err=%v", loaded.AdminEnabled, err)
	}
}

func TestAdminAuthCookiesIsolationAndLogout(t *testing.T) {
	env := newAdminTestEnv(t, nil)

	status, h, wrongBody := adminLoginReq(t, env, testAdminUsername, "wrong-admin-password", map[string]string{"Origin": env.srv.URL})
	if status != http.StatusUnauthorized || errorCode(t, wrongBody) != "invalid_admin_credentials" {
		t.Fatalf("wrong admin password: status=%d body=%s", status, wrongBody)
	}
	if len(h.Values("Set-Cookie")) != 0 {
		t.Fatal("failed admin login set cookie")
	}
	status, _, unknownBody := adminLoginReq(t, env, "other_admin", "wrong-admin-password", map[string]string{"Origin": env.srv.URL})
	if status != http.StatusUnauthorized || !bytes.Equal(wrongBody, unknownBody) {
		t.Fatalf("unknown admin response differs: status=%d body=%s vs %s", status, unknownBody, wrongBody)
	}

	adminCookie, c, body := mustAdminLogin(t, env)
	if c.Name != "__Host-sidadmin" || c.Path != "/" || !c.Secure || !c.HttpOnly || c.SameSite != http.SameSiteStrictMode || c.Domain != "" {
		t.Fatalf("admin cookie attributes not hardened: %+v", c)
	}
	if c.MaxAge != int(env.cfg.AdminSessionTTL/time.Second) || c.MaxAge != 28800 {
		t.Fatalf("admin cookie MaxAge=%d", c.MaxAge)
	}
	rawToken, err := base64.RawURLEncoding.DecodeString(c.Value)
	if err != nil || len(rawToken) != 32 {
		t.Fatalf("admin token is not 256-bit base64url: len=%d err=%v", len(rawToken), err)
	}
	var loginResp struct {
		OK    bool `json:"ok"`
		Admin struct {
			Username string `json:"username"`
		} `json:"admin"`
		ExpiresAt     string `json:"expiresAt"`
		IdleExpiresAt string `json:"idleExpiresAt"`
	}
	if err := json.Unmarshal(body, &loginResp); err != nil {
		t.Fatalf("decode admin login: %v (%s)", err, body)
	}
	if !loginResp.OK || loginResp.Admin.Username != testAdminUsername {
		t.Fatalf("admin login response=%s", body)
	}
	abs := mustParseRFC3339(t, loginResp.ExpiresAt)
	idle := mustParseRFC3339(t, loginResp.IdleExpiresAt)
	if abs.Before(time.Now().Add(7*time.Hour)) || idle.After(abs) {
		t.Fatalf("admin session expiry suspicious: abs=%v idle=%v", abs, idle)
	}
	var dbSessions int
	if err := env.app.store.db.QueryRow(`SELECT COUNT(*) FROM sessions`).Scan(&dbSessions); err != nil || dbSessions != 0 {
		t.Fatalf("admin session leaked into player sessions table: count=%d err=%v", dbSessions, err)
	}
	env.app.adminSessions.mu.Lock()
	adminSessionCount := len(env.app.adminSessions.sessions)
	env.app.adminSessions.mu.Unlock()
	if adminSessionCount != 1 {
		t.Fatalf("admin session store count=%d want 1", adminSessionCount)
	}

	status, _, body = adminGet(t, env, "/api/admin/me", adminCookie)
	if status != http.StatusOK || !bytes.Contains(body, []byte(`"username":"`+testAdminUsername+`"`)) {
		t.Fatalf("admin me: status=%d body=%s", status, body)
	}

	// A player session and an admin session are strictly separate credentials.
	playerCookie, player, _ := registerUser(t, env, "Player_One", "12345678")
	for _, path := range []string{"/api/admin/me", "/api/admin/overview", "/api/admin/users"} {
		status, _, body = adminGet(t, env, path, playerCookie)
		if status != http.StatusUnauthorized || errorCode(t, body) != "admin_unauthorized" {
			t.Fatalf("player cookie on %s: status=%d body=%s", path, status, body)
		}
	}
	status, _, body = adminJSON(t, env, http.MethodPost, "/api/admin/users/1/kick", playerCookie, map[string]any{}, true, env.srv.URL)
	if status != http.StatusUnauthorized || errorCode(t, body) != "admin_unauthorized" {
		t.Fatalf("player cookie kick: status=%d body=%s", status, body)
	}
	status, _, body = rawRequest(t, http.MethodGet, env.srv.URL+"/api/me", nil, map[string]string{"Cookie": adminCookie})
	if status != http.StatusUnauthorized || errorCode(t, body) != "unauthorized" {
		t.Fatalf("admin cookie used as player: status=%d body=%s", status, body)
	}
	_, wsStatus, wsBody, wsErr := dialWSHeader(env, adminCookie, nil)
	if wsErr == nil || wsStatus != http.StatusUnauthorized || errorCode(t, wsBody) != "unauthorized" {
		t.Fatalf("admin cookie upgraded player WS: err=%v status=%d body=%s", wsErr, wsStatus, wsBody)
	}
	// Sanity: the player session itself still works and admin cookie did not delete it.
	status, _, _ = rawRequest(t, http.MethodGet, env.srv.URL+"/api/me", nil, map[string]string{"Cookie": playerCookie})
	if status != http.StatusOK {
		t.Fatalf("player session broken: %d", status)
	}

	// Logout requires admin session + CSRF header + same-origin, then invalidates.
	status, _, body = adminRequest(t, env, http.MethodPost, "/api/admin/logout", adminCookie, nil, "application/json", false, env.srv.URL)
	if status != http.StatusForbidden || errorCode(t, body) != "csrf_header_required" {
		t.Fatalf("logout without CSRF header: status=%d body=%s", status, body)
	}
	status, _, body = adminRequest(t, env, http.MethodPost, "/api/admin/logout", adminCookie, nil, "application/json", true, "https://evil.example")
	if status != http.StatusForbidden || errorCode(t, body) != "origin_forbidden" {
		t.Fatalf("logout cross-origin: status=%d body=%s", status, body)
	}
	status, _, body = adminRequest(t, env, http.MethodPost, "/api/admin/logout", adminCookie, nil, "text/plain", true, env.srv.URL)
	if status != http.StatusUnsupportedMediaType || errorCode(t, body) != "unsupported_media_type" {
		t.Fatalf("logout wrong content type: status=%d body=%s", status, body)
	}
	status, h, body = adminRequest(t, env, http.MethodPost, "/api/admin/logout", adminCookie, nil, "application/json", true, env.srv.URL)
	if status != http.StatusNoContent || len(body) != 0 {
		t.Fatalf("admin logout: status=%d body=%q", status, body)
	}
	cleared := adminCookieFromHeaders(h)
	if cleared == nil || cleared.MaxAge >= 0 || cleared.Path != "/" || !cleared.Secure || !cleared.HttpOnly || cleared.SameSite != http.SameSiteStrictMode {
		t.Fatalf("admin logout cookie not cleared correctly: %+v", cleared)
	}
	status, _, body = adminGet(t, env, "/api/admin/me", adminCookie)
	if status != http.StatusUnauthorized || errorCode(t, body) != "admin_unauthorized" {
		t.Fatalf("old admin cookie valid after logout: status=%d body=%s", status, body)
	}
	status, _, _ = rawRequest(t, http.MethodGet, env.srv.URL+"/api/me", nil, map[string]string{"Cookie": playerCookie})
	if status != http.StatusOK {
		t.Fatalf("player session affected by admin logout: %d", status)
	}
	_ = player

	// Basic login request guards.
	status, _, body = postJSON(t, env.srv.URL+"/api/admin/login", credentialsRequest{Username: testAdminUsername, Password: testAdminPassword}, "", map[string]string{"Origin": "https://evil.example"})
	if status != http.StatusForbidden || errorCode(t, body) != "origin_forbidden" {
		t.Fatalf("cross-origin admin login: status=%d body=%s", status, body)
	}
	status, _, body = rawRequest(t, http.MethodPost, env.srv.URL+"/api/admin/login",
		[]byte(`{"username":"`+testAdminUsername+`","password":"`+testAdminPassword+`"}`), map[string]string{"Content-Type": "text/plain"})
	if status != http.StatusUnsupportedMediaType {
		t.Fatalf("admin login wrong content type: status=%d body=%s", status, body)
	}
	status, _, body = rawRequest(t, http.MethodPost, env.srv.URL+"/api/admin/login",
		[]byte(`{"username":"`+testAdminUsername+`","password":"`+testAdminPassword+`","extra":1}`), jsonHeaders(""))
	if status != http.StatusBadRequest || errorCode(t, body) != "invalid_request" {
		t.Fatalf("admin login unknown field: status=%d body=%s", status, body)
	}
}

func TestAdminLoginIPRateLimitAndLockout(t *testing.T) {
	env := newAdminTestEnv(t, func(c *Config) {
		c.AdminIPBurst = 2
		c.AdminIPRefill = 0.001
		c.AdminMaxFailures = 100
	})
	for i := 0; i < 2; i++ {
		status, _, body := adminLoginReq(t, env, testAdminUsername, "wrong-password", map[string]string{"Origin": env.srv.URL})
		if status != http.StatusUnauthorized || errorCode(t, body) != "invalid_admin_credentials" {
			t.Fatalf("admin wrong attempt %d: status=%d body=%s", i, status, body)
		}
	}
	status, h, body := adminLoginReq(t, env, testAdminUsername, testAdminPassword, map[string]string{"Origin": env.srv.URL})
	if status != http.StatusTooManyRequests || errorCode(t, body) != "admin_rate_limited" || h.Get("Retry-After") == "" {
		t.Fatalf("admin rate limit: status=%d retry=%q body=%s", status, h.Get("Retry-After"), body)
	}
	// A different trusted forwarded IP has an independent admin bucket.
	status, _, body = adminLoginReq(t, env, testAdminUsername, testAdminPassword, map[string]string{"Origin": env.srv.URL, "X-Forwarded-For": "203.0.113.50"})
	if status != http.StatusOK {
		t.Fatalf("admin login from different IP: status=%d body=%s", status, body)
	}

	env2 := newAdminTestEnv(t, func(c *Config) {
		c.AdminIPBurst = 1000
		c.AdminIPRefill = 1000
		c.AdminMaxFailures = 3
		c.AdminLockBase = 200 * time.Millisecond
		c.AdminLockMax = time.Second
	})
	for i := 0; i < 3; i++ {
		status, _, body := adminLoginReq(t, env2, testAdminUsername, "wrong-password", map[string]string{"Origin": env2.srv.URL})
		if status != http.StatusUnauthorized || errorCode(t, body) != "invalid_admin_credentials" {
			t.Fatalf("lockout wrong attempt %d: status=%d body=%s", i, status, body)
		}
	}
	status, h, body = adminLoginReq(t, env2, testAdminUsername, testAdminPassword, map[string]string{"Origin": env2.srv.URL})
	if status != http.StatusTooManyRequests || errorCode(t, body) != "admin_locked" || h.Get("Retry-After") == "" {
		t.Fatalf("admin lockout: status=%d retry=%q body=%s", status, h.Get("Retry-After"), body)
	}
	// Unknown admin names follow the same failure path and lock independently.
	for i := 0; i < 3; i++ {
		status, _, body := adminLoginReq(t, env2, "ghost_admin", "wrong-password", nil)
		if status != http.StatusUnauthorized {
			t.Fatalf("unknown admin failure %d: status=%d body=%s", i, status, body)
		}
	}
	status, _, body = adminLoginReq(t, env2, "ghost_admin", "wrong-password", nil)
	if status != http.StatusTooManyRequests || errorCode(t, body) != "admin_locked" {
		t.Fatalf("unknown admin lock: status=%d body=%s", status, body)
	}
	time.Sleep(320 * time.Millisecond)
	status, _, body = adminLoginReq(t, env2, testAdminUsername, testAdminPassword, nil)
	if status != http.StatusOK {
		t.Fatalf("login after admin lock expiry: status=%d body=%s", status, body)
	}
	status, _, _ = adminLoginReq(t, env2, testAdminUsername, "wrong-password", nil)
	if status != http.StatusUnauthorized {
		t.Fatalf("expected single failure to be unlocked, status=%d", status)
	}
	status, _, _ = adminLoginReq(t, env2, testAdminUsername, testAdminPassword, nil)
	if status != http.StatusOK {
		t.Fatalf("failure count not reset after successful admin login: status=%d", status)
	}
}

func TestAdminSessionStoreDeterministic(t *testing.T) {
	s := newAdminSessionStore(10*time.Second, 25*time.Second)
	t0 := time.Unix(20000, 0)

	token, sess, err := s.create("admin", t0)
	if err != nil {
		t.Fatalf("create: %v", err)
	}
	if len(token) != 43 || !sess.IdleExpiresAt.Equal(t0.Add(10*time.Second)) || !sess.AbsoluteExpiresAt.Equal(t0.Add(25*time.Second)) {
		t.Fatalf("new admin session wrong: %+v", sess)
	}
	// Token must be exactly the raw base64url value; a different token fails.
	other := token[:len(token)-1] + "x"
	if other == token {
		other = token[:len(token)-1] + "y"
	}
	if _, ok := s.authenticate(other, t0); ok {
		t.Fatal("authenticate accepted a modified admin token")
	}
	auth, ok := s.authenticate(token, t0.Add(9*time.Second))
	if !ok || !auth.IdleExpiresAt.Equal(t0.Add(19*time.Second)) {
		t.Fatalf("idle sliding failed: ok=%v sess=%+v", ok, auth)
	}
	auth, ok = s.authenticate(token, t0.Add(18*time.Second)) // would be t0+28, capped at abs t0+25
	if !ok || !auth.IdleExpiresAt.Equal(t0.Add(25*time.Second)) {
		t.Fatalf("idle not capped by absolute expiry: ok=%v sess=%+v", ok, auth)
	}
	if _, ok := s.authenticate(token, t0.Add(25*time.Second)); ok {
		t.Fatal("admin session accepted at exact absolute expiry")
	}

	token2, _, err := s.create("admin", t0)
	if err != nil {
		t.Fatal(err)
	}
	if _, ok := s.authenticate(token2, t0.Add(10*time.Second)); ok {
		t.Fatal("admin session accepted at exact idle expiry")
	}

	token3, _, err := s.create("admin", t0)
	if err != nil {
		t.Fatal(err)
	}
	if _, ok := s.authenticate(token3, t0.Add(5*time.Second)); !ok {
		t.Fatal("fresh admin session rejected")
	}
	s.delete(token3)
	if _, ok := s.authenticate(token3, t0.Add(5*time.Second)); ok {
		t.Fatal("deleted admin session accepted")
	}

	// Idle longer than absolute TTL is effectively capped at absolute TTL.
	s2 := newAdminSessionStore(time.Hour, 2*time.Minute)
	_, sess2, err := s2.create("admin", t0)
	if err != nil {
		t.Fatal(err)
	}
	if !sess2.IdleExpiresAt.Equal(t0.Add(2*time.Minute)) || !sess2.AbsoluteExpiresAt.Equal(t0.Add(2*time.Minute)) {
		t.Fatalf("idle TTL not capped in new session: %+v", sess2)
	}
}

func TestAdminSessionIdleAndAbsoluteExpiryHTTP(t *testing.T) {
	env := newAdminTestEnv(t, func(c *Config) {
		c.AdminSessionTTL = 900 * time.Millisecond
		c.AdminIdleTimeout = 300 * time.Millisecond
	})
	cookie, _, _ := mustAdminLogin(t, env)
	status, _, _ := adminGet(t, env, "/api/admin/me", cookie)
	if status != http.StatusOK {
		t.Fatalf("fresh admin session rejected: %d", status)
	}
	time.Sleep(430 * time.Millisecond) // > idle TTL
	status, _, body := adminGet(t, env, "/api/admin/me", cookie)
	if status != http.StatusUnauthorized || errorCode(t, body) != "admin_unauthorized" {
		t.Fatalf("idle admin session still valid: status=%d body=%s", status, body)
	}

	cookie, _, _ = mustAdminLogin(t, env)
	time.Sleep(200 * time.Millisecond)
	status, _, _ = adminGet(t, env, "/api/admin/me", cookie) // slides idle window, < 900ms absolute
	if status != http.StatusOK {
		t.Fatalf("admin session idle refresh failed at 200ms: %d", status)
	}
	time.Sleep(200 * time.Millisecond)
	status, _, _ = adminGet(t, env, "/api/admin/me", cookie) // still within the refreshed idle window
	if status != http.StatusOK {
		t.Fatalf("admin session second idle refresh failed at 400ms: %d", status)
	}
	time.Sleep(560 * time.Millisecond) // total > 900ms absolute despite activity
	status, _, body = adminGet(t, env, "/api/admin/me", cookie)
	if status != http.StatusUnauthorized || errorCode(t, body) != "admin_unauthorized" {
		t.Fatalf("admin session outlived absolute TTL: status=%d body=%s", status, body)
	}
}

func TestAdminUIEmbeddedRouteAndHeaders(t *testing.T) {
	env := newAdminTestEnv(t, nil)
	for _, path := range []string{"/admin/", "/admin"} {
		status, h, body := rawRequest(t, http.MethodGet, env.srv.URL+path, nil, nil)
		if status != http.StatusOK {
			t.Fatalf("GET %s status=%d body=%s", path, status, body)
		}
		if ct := h.Get("Content-Type"); !strings.HasPrefix(ct, "text/html") {
			t.Fatalf("admin UI content-type=%q", ct)
		}
		if h.Get("Cache-Control") != "no-store" || h.Get("X-Frame-Options") != "DENY" || h.Get("X-Content-Type-Options") != "nosniff" {
			t.Fatalf("admin UI security headers missing: %v", h)
		}
		if !strings.Contains(h.Get("Content-Security-Policy"), "default-src 'self'") || !strings.Contains(h.Get("Content-Security-Policy"), "frame-ancestors 'none'") {
			t.Fatalf("admin UI CSP=%q", h.Get("Content-Security-Policy"))
		}
		if !bytes.Contains(body, []byte("三亚中学校园在线 · 管理后台")) {
			t.Fatalf("admin UI missing title: %s", body[:minInt(len(body), 200)])
		}
		if bytes.Contains(body, []byte("http://")) || bytes.Contains(body, []byte("https://")) {
			t.Fatalf("admin UI references external URLs")
		}
	}
}

func minInt(a, b int) int {
	if a < b {
		return a
	}
	return b
}
