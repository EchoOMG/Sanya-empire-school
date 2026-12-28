package relay

import (
	"bytes"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func TestAuthLifecycleAndCookieSecurity(t *testing.T) {
	env := newTestEnv(t, nil)

	// Health endpoint: ok, no sensitive fields, security headers on API.
	status, h, body := rawRequest(t, http.MethodGet, env.srv.URL+"/api/healthz", nil, nil)
	if status != http.StatusOK {
		t.Fatalf("healthz status=%d body=%s", status, body)
	}
	if !bytes.Contains(body, []byte(`"status":"ok"`)) {
		t.Fatalf("healthz body=%s", body)
	}
	if got := h.Get("X-Content-Type-Options"); got != "nosniff" {
		t.Fatalf("nosniff header=%q", got)
	}
	if got := h.Get("Referrer-Policy"); got != "no-referrer" {
		t.Fatalf("referrer policy=%q", got)
	}
	if got := h.Get("Cache-Control"); got != "no-store" {
		t.Fatalf("cache-control=%q", got)
	}

	// Register: 201, user envelope, hardened __Host- cookie.
	password := "correct horse battery"
	status, h, body = postJSON(t, env.srv.URL+"/api/auth/register",
		credentialsRequest{Username: "Alice_01", Password: password}, "", nil)
	if status != http.StatusCreated {
		t.Fatalf("register status=%d body=%s", status, body)
	}
	rawSetCookie := h.Get("Set-Cookie")
	c := cookieFromHeaders(h)
	if c == nil {
		t.Fatalf("missing %s cookie; Set-Cookie=%q", cookieName, rawSetCookie)
	}
	if c.Name != "__Host-sid" || c.Path != "/" || !c.Secure || !c.HttpOnly || c.SameSite != http.SameSiteStrictMode || c.Domain != "" {
		t.Fatalf("cookie attributes not hardened: %+v raw=%q", c, rawSetCookie)
	}
	if c.MaxAge != int(env.cfg.SessionTTL/time.Second) {
		t.Fatalf("cookie MaxAge=%d want=%d", c.MaxAge, int(env.cfg.SessionTTL/time.Second))
	}
	if c.Expires.Before(time.Now().Add(6*24*time.Hour)) || c.Expires.After(time.Now().Add(8*24*time.Hour)) {
		t.Fatalf("cookie Expires out of expected 7d window: %v", c.Expires)
	}
	for _, attr := range []string{"Path=/", "Secure", "HttpOnly", "SameSite=Strict", "Max-Age=604800"} {
		if !strings.Contains(rawSetCookie, attr) {
			t.Fatalf("Set-Cookie missing %q: %s", attr, rawSetCookie)
		}
	}
	if strings.Contains(rawSetCookie, "Domain=") {
		t.Fatalf("cookie must not set Domain: %s", rawSetCookie)
	}
	rawToken, err := base64.RawURLEncoding.DecodeString(c.Value)
	if err != nil || len(rawToken) != 32 {
		t.Fatalf("session token is not 256-bit base64url: len=%d err=%v", len(rawToken), err)
	}
	var reg userEnvelope
	if err := json.Unmarshal(body, &reg); err != nil {
		t.Fatalf("decode register body: %v", err)
	}
	if reg.User.ID <= 0 || reg.User.Username != "Alice_01" {
		t.Fatalf("unexpected register user: %+v", reg.User)
	}
	cookie := cookieHeaderFrom(h)

	// Storage: Argon2id PHC string only, session hash only (never raw token).
	var storedHash string
	if err := env.app.store.db.QueryRow(`SELECT password_hash FROM users WHERE id = ?`, reg.User.ID).Scan(&storedHash); err != nil {
		t.Fatalf("read stored hash: %v", err)
	}
	if !strings.HasPrefix(storedHash, "$argon2id$v=19$m=1024,t=1,p=1$") {
		t.Fatalf("unexpected stored hash format: %s", storedHash)
	}
	if strings.Contains(storedHash, password) {
		t.Fatalf("stored hash contains plaintext password")
	}
	var storedTokenHash []byte
	if err := env.app.store.db.QueryRow(`SELECT token_hash FROM sessions WHERE user_id = ?`, reg.User.ID).Scan(&storedTokenHash); err != nil {
		t.Fatalf("read stored token hash: %v", err)
	}
	wantHash := sha256.Sum256([]byte(c.Value))
	if !bytes.Equal(storedTokenHash, wantHash[:]) {
		t.Fatalf("sessions.token_hash is not SHA-256(token)")
	}
	if bytes.Contains(storedTokenHash, []byte(c.Value)) {
		t.Fatalf("session row appears to contain raw token")
	}

	// /api/me: authenticated 200, absent/invalid 401.
	status, _, body = rawRequest(t, http.MethodGet, env.srv.URL+"/api/me", nil, map[string]string{"Cookie": cookie})
	if status != http.StatusOK || !bytes.Contains(body, []byte(`"username":"Alice_01"`)) {
		t.Fatalf("me status=%d body=%s", status, body)
	}
	for _, hdr := range []map[string]string{nil, {"Cookie": "__Host-sid=not-a-token"}, {"Cookie": "__Host-sid=" + strings.Repeat("A", 43)}} {
		status, _, body = rawRequest(t, http.MethodGet, env.srv.URL+"/api/me", nil, hdr)
		if status != http.StatusUnauthorized || errorCode(t, body) != "unauthorized" {
			t.Fatalf("me without valid session: status=%d body=%s", status, body)
		}
	}

	// Duplicate username is case-insensitive and must not set a cookie.
	status, h, body = postJSON(t, env.srv.URL+"/api/auth/register",
		credentialsRequest{Username: "alice_01", Password: "another password"}, "", nil)
	if status != http.StatusConflict || errorCode(t, body) != "username_taken" {
		t.Fatalf("duplicate register: status=%d body=%s", status, body)
	}
	if len(h.Values("Set-Cookie")) != 0 {
		t.Fatalf("duplicate register set a cookie: %v", h.Values("Set-Cookie"))
	}

	// Logout: JSON content-type required for state-changing POST, 204, cookie cleared.
	status, _, _ = rawRequest(t, http.MethodPost, env.srv.URL+"/api/auth/logout", nil, map[string]string{"Cookie": cookie})
	if status != http.StatusUnsupportedMediaType {
		t.Fatalf("logout without JSON content-type: status=%d", status)
	}
	status, h, body = rawRequest(t, http.MethodPost, env.srv.URL+"/api/auth/logout", nil,
		map[string]string{"Cookie": cookie, "Content-Type": "application/json"})
	if status != http.StatusNoContent || len(body) != 0 {
		t.Fatalf("logout status=%d body=%q", status, body)
	}
	cleared := cookieFromHeaders(h)
	if cleared == nil || cleared.MaxAge >= 0 || cleared.Path != "/" || !cleared.Secure || !cleared.HttpOnly || cleared.SameSite != http.SameSiteStrictMode {
		t.Fatalf("logout did not clear hardened cookie: %+v raw=%q", cleared, h.Get("Set-Cookie"))
	}
	status, _, body = rawRequest(t, http.MethodGet, env.srv.URL+"/api/me", nil, map[string]string{"Cookie": cookie})
	if status != http.StatusUnauthorized || errorCode(t, body) != "unauthorized" {
		t.Fatalf("old cookie still valid after logout: status=%d body=%s", status, body)
	}
	var sessions int
	if err := env.app.store.db.QueryRow(`SELECT COUNT(*) FROM sessions`).Scan(&sessions); err != nil || sessions != 0 {
		t.Fatalf("sessions after logout=%d err=%v", sessions, err)
	}
	// Logout is idempotent for clients that already lost the cookie.
	status, _, _ = rawRequest(t, http.MethodPost, env.srv.URL+"/api/auth/logout", nil, map[string]string{"Content-Type": "application/json"})
	if status != http.StatusNoContent {
		t.Fatalf("cookie-less logout status=%d", status)
	}

	// Login is case-insensitive on username; response preserves stored casing.
	status, h, body = loginUser(t, env, "alice_01", password)
	if status != http.StatusOK {
		t.Fatalf("login status=%d body=%s", status, body)
	}
	var logged userEnvelope
	_ = json.Unmarshal(body, &logged)
	if logged.User.Username != "Alice_01" || logged.User.ID != reg.User.ID {
		t.Fatalf("login user=%+v", logged.User)
	}
	cookie2 := cookieHeaderFrom(h)
	if cookie2 == "" || cookie2 == cookie {
		t.Fatalf("login did not issue a fresh session cookie")
	}
	status, _, _ = rawRequest(t, http.MethodGet, env.srv.URL+"/api/me", nil, map[string]string{"Cookie": cookie2})
	if status != http.StatusOK {
		t.Fatalf("me with new cookie status=%d", status)
	}

	// Wrong existing password and unknown valid username return identical body.
	status1, _, body1 := loginUser(t, env, "Alice_01", "wrong password")
	status2, _, body2 := loginUser(t, env, "Ghost_99", "wrong password")
	if status1 != http.StatusUnauthorized || status2 != http.StatusUnauthorized {
		t.Fatalf("bad login statuses=%d,%d", status1, status2)
	}
	if errorCode(t, body1) != "invalid_credentials" || !bytes.Equal(body1, body2) {
		t.Fatalf("login failures differ: %s vs %s", body1, body2)
	}

	// Per-password random salts: equal passwords must not share a hash.
	registerUser(t, env, "Bob_02", password)
	var hashAlice, hashBob string
	_ = env.app.store.db.QueryRow(`SELECT password_hash FROM users WHERE username_norm='alice_01'`).Scan(&hashAlice)
	_ = env.app.store.db.QueryRow(`SELECT password_hash FROM users WHERE username_norm='bob_02'`).Scan(&hashBob)
	if hashAlice == hashBob {
		t.Fatalf("two users with the same password share a hash (missing random salt)")
	}
}

func TestRegisterValidationHTTPBoundariesAndCSRF(t *testing.T) {
	env := newTestEnv(t, nil)
	url := env.srv.URL + "/api/auth/register"

	postRaw := func(body string, headers map[string]string) (int, http.Header, []byte) {
		return rawRequest(t, http.MethodPost, url, []byte(body), headers)
	}

	// Content-Type, method and JSON strictness.
	status, _, body := postRaw(`{"username":"Valid_Name","password":"12345678"}`, map[string]string{"Content-Type": "text/plain"})
	if status != http.StatusUnsupportedMediaType || errorCode(t, body) != "unsupported_media_type" {
		t.Fatalf("text/plain register: status=%d body=%s", status, body)
	}
	status, _, body = postRaw(`{"username":"Valid_Name","password":"12345678"}`, nil)
	if status != http.StatusUnsupportedMediaType {
		t.Fatalf("missing content-type register: status=%d body=%s", status, body)
	}
	status, _, _ = rawRequest(t, http.MethodGet, url, nil, nil)
	if status != http.StatusMethodNotAllowed {
		t.Fatalf("GET register status=%d", status)
	}
	status, _, _ = rawRequest(t, http.MethodGet, env.srv.URL+"/api/auth/login", nil, nil)
	if status != http.StatusMethodNotAllowed {
		t.Fatalf("GET login status=%d", status)
	}
	status, _, _ = rawRequest(t, http.MethodPost, env.srv.URL+"/api/me", []byte(`{}`), jsonHeaders(""))
	if status != http.StatusMethodNotAllowed {
		t.Fatalf("POST me status=%d", status)
	}
	status, _, _ = rawRequest(t, http.MethodGet, env.srv.URL+"/api/auth/logout", nil, nil)
	if status != http.StatusMethodNotAllowed {
		t.Fatalf("GET logout status=%d", status)
	}

	badBodies := []string{
		`{`,
		`[]`,
		`null`,
		`{"username":"Valid_Name","password":"12345678","extra":1}`,
		`{"username":"Valid_Name","password":"12345678"} {"x":1}`,
		`{"username":123,"password":"12345678"}`,
		`{"username":"Valid_Name","password":true}`,
	}
	for _, b := range badBodies {
		status, _, respBody := postRaw(b, jsonHeaders(""))
		if status != http.StatusBadRequest || errorCode(t, respBody) != "invalid_request" {
			t.Fatalf("malformed body %s: status=%d body=%s", b, status, respBody)
		}
	}

	// Username/password boundaries.
	invalidUsers := []string{"ab", strings.Repeat("a", 25), "bad-name", "abc def", "中文名字", "abc!"}
	for _, u := range invalidUsers {
		status, _, body = postJSON(t, url, credentialsRequest{Username: u, Password: "12345678"}, "", nil)
		if status != http.StatusBadRequest || errorCode(t, body) != "invalid_username" {
			t.Fatalf("invalid username %q: status=%d body=%s", u, status, body)
		}
	}
	for _, pw := range []string{"", "1234567", strings.Repeat("x", 73)} {
		status, _, body = postJSON(t, url, credentialsRequest{Username: "Valid_Name", Password: pw}, "", nil)
		if status != http.StatusBadRequest || errorCode(t, body) != "invalid_password" {
			t.Fatalf("invalid password len=%d: status=%d body=%s", len(pw), status, body)
		}
	}
	// Valid boundaries, including UTF-8 password bytes (8 bytes / 72 bytes).
	for _, tc := range []struct{ user, pass string }{
		{"abc", "12345678"},
		{strings.Repeat("A", 24), strings.Repeat("p", 72)},
		{"Utf8_Pass", "密码密码密码密码"}, // 24 bytes
	} {
		status, _, body = postJSON(t, url, credentialsRequest{Username: tc.user, Password: tc.pass}, "", nil)
		if status != http.StatusCreated {
			t.Fatalf("valid boundary user=%q passlen=%d: status=%d body=%s", tc.user, len(tc.pass), status, body)
		}
	}

	// 1 MiB body cap (body is deliberately > 1 MiB).
	huge := `{"username":"Big_User","password":"` + strings.Repeat("a", 1<<20) + `"}`
	status, _, body = postRaw(huge, jsonHeaders(""))
	if status != http.StatusRequestEntityTooLarge || errorCode(t, body) != "payload_too_large" {
		t.Fatalf("oversized register: status=%d code=%s", status, errorCode(t, body))
	}

	// Content-Type parameters are accepted.
	status, _, body = postRaw(`{"username":"Charset_User","password":"12345678"}`, map[string]string{"Content-Type": "application/json; charset=utf-8"})
	if status != http.StatusCreated {
		t.Fatalf("charset parameter rejected: status=%d body=%s", status, body)
	}

	// Origin checks on state-changing endpoints.
	for _, origin := range []string{"https://evil.example", "null", "http://127.0.0.1:1"} {
		status, _, body = postJSON(t, url, credentialsRequest{Username: "Csrf_User", Password: "12345678"}, "", map[string]string{"Origin": origin})
		if status != http.StatusForbidden || errorCode(t, body) != "origin_forbidden" {
			t.Fatalf("cross-origin register origin=%q: status=%d body=%s", origin, status, body)
		}
	}
	status, _, body = postJSON(t, url, credentialsRequest{Username: "Same_Origin", Password: "12345678"}, "", map[string]string{"Origin": env.srv.URL})
	if status != http.StatusCreated {
		t.Fatalf("same-host origin rejected: status=%d body=%s", status, body)
	}
	if _, err := env.app.store.UserByUsername(t.Context(), "csrf_user"); err != ErrNoUser {
		t.Fatalf("cross-origin registration reached DB (err=%v)", err)
	}

	// Explicit allow-list is additive to same-host.
	env2 := newTestEnv(t, func(c *Config) { c.AllowedOrigins = []string{"https://allowed.example"} })
	status, _, body = postJSON(t, env2.srv.URL+"/api/auth/register", credentialsRequest{Username: "Allowed_User", Password: "12345678"}, "", map[string]string{"Origin": "https://allowed.example"})
	if status != http.StatusCreated {
		t.Fatalf("allow-listed origin rejected: status=%d body=%s", status, body)
	}

	// Cross-origin logout must fail and leave the session usable; same-host succeeds.
	cookie, _, _ := registerUser(t, env, "Logout_User", "12345678")
	status, _, body = rawRequest(t, http.MethodPost, env.srv.URL+"/api/auth/logout", nil,
		map[string]string{"Cookie": cookie, "Content-Type": "application/json", "Origin": "https://evil.example"})
	if status != http.StatusForbidden || errorCode(t, body) != "origin_forbidden" {
		t.Fatalf("cross-origin logout: status=%d body=%s", status, body)
	}
	status, _, _ = rawRequest(t, http.MethodGet, env.srv.URL+"/api/me", nil, map[string]string{"Cookie": cookie})
	if status != http.StatusOK {
		t.Fatalf("cross-origin logout invalidated session: me status=%d", status)
	}
	status, _, _ = rawRequest(t, http.MethodPost, env.srv.URL+"/api/auth/logout", nil,
		map[string]string{"Cookie": cookie, "Content-Type": "application/json", "Origin": env.srv.URL})
	if status != http.StatusNoContent {
		t.Fatalf("same-origin logout status=%d", status)
	}
	status, _, _ = rawRequest(t, http.MethodGet, env.srv.URL+"/api/me", nil, map[string]string{"Cookie": cookie})
	if status != http.StatusUnauthorized {
		t.Fatalf("session valid after same-origin logout: status=%d", status)
	}
}

func TestLoginFailureLockoutAndReset(t *testing.T) {
	env := newTestEnv(t, func(c *Config) {
		c.LoginLockBase = 200 * time.Millisecond
		c.LoginLockMax = time.Second
	})
	registerUser(t, env, "Lock_User", "goodpass123")

	// Each failure body must remain the same; the 5th failure arms the lock.
	var firstFailure []byte
	for i := 0; i < env.cfg.LoginMaxFailures; i++ {
		status, _, body := loginUser(t, env, "Lock_User", "wrongpass")
		if status != http.StatusUnauthorized || errorCode(t, body) != "invalid_credentials" {
			t.Fatalf("failure %d: status=%d body=%s", i, status, body)
		}
		if i == 0 {
			firstFailure = append([]byte(nil), body...)
		} else if !bytes.Equal(body, firstFailure) {
			t.Fatalf("failure bodies differ: %s vs %s", firstFailure, body)
		}
	}
	status, h, body := loginUser(t, env, "Lock_User", "goodpass123")
	if status != http.StatusTooManyRequests || errorCode(t, body) != "login_locked" {
		t.Fatalf("locked login: status=%d body=%s", status, body)
	}
	if h.Get("Retry-After") == "" || h.Get("Retry-After") == "0" {
		t.Fatalf("locked response missing positive Retry-After: %q", h.Get("Retry-After"))
	}

	// Unknown valid username gets the same 401s and the same lock after 5 tries.
	for i := 0; i < env.cfg.LoginMaxFailures; i++ {
		status, _, body := loginUser(t, env, "Ghost_99", "wrongpass")
		if status != http.StatusUnauthorized || errorCode(t, body) != "invalid_credentials" {
			t.Fatalf("ghost failure %d: status=%d body=%s", i, status, body)
		}
	}
	status, _, body = loginUser(t, env, "Ghost_99", "wrongpass")
	if status != http.StatusTooManyRequests || errorCode(t, body) != "login_locked" {
		t.Fatalf("ghost lock: status=%d body=%s", status, body)
	}

	// After the short lock elapses, the correct password succeeds and resets failures.
	time.Sleep(300 * time.Millisecond)
	status, _, body = loginUser(t, env, "Lock_User", "goodpass123")
	if status != http.StatusOK {
		t.Fatalf("login after lock expiry: status=%d body=%s", status, body)
	}
	status, _, _ = loginUser(t, env, "Lock_User", "wrongpass")
	if status != http.StatusUnauthorized {
		t.Fatalf("failure count was not reset after success: status=%d", status)
	}
	status, _, _ = loginUser(t, env, "Lock_User", "goodpass123")
	if status != http.StatusOK {
		t.Fatalf("one failure after reset should not lock; status=%d", status)
	}
}

func TestAuthIPRateLimitsAndForwardedIP(t *testing.T) {
	env := newTestEnv(t, func(c *Config) {
		c.LoginIPBurst = 2
		c.LoginIPRefill = 0.001
		c.RegisterIPBurst = 1
		c.RegisterIPRefill = 0.001
		c.LoginMaxFailures = 100
	})
	cookie, _, _ := registerUser(t, env, "Rate_User", "goodpass123")
	if cookie == "" {
		t.Fatal("missing cookie")
	}

	// Register bucket: 1 burst token consumed by the first registration.
	status, h, body := postJSON(t, env.srv.URL+"/api/auth/register",
		credentialsRequest{Username: "Second_User", Password: "goodpass123"}, "", nil)
	if status != http.StatusTooManyRequests || errorCode(t, body) != "rate_limited" || h.Get("Retry-After") == "" {
		t.Fatalf("register rate limit: status=%d retry=%q body=%s", status, h.Get("Retry-After"), body)
	}
	// A different trusted XFF source IP has its own bucket.
	status, _, body = postJSON(t, env.srv.URL+"/api/auth/register",
		credentialsRequest{Username: "Second_User", Password: "goodpass123"}, "", map[string]string{"X-Forwarded-For": "198.51.100.8"})
	if status != http.StatusCreated {
		t.Fatalf("register from second IP: status=%d body=%s", status, body)
	}

	// Login bucket for 127.0.0.1: burst=2 then 429 (even with correct password).
	for i := 0; i < 2; i++ {
		status, _, body = loginUser(t, env, "Rate_User", "wrongpass")
		if status != http.StatusUnauthorized {
			t.Fatalf("login attempt %d: status=%d body=%s", i, status, body)
		}
	}
	status, h, body = loginUser(t, env, "Rate_User", "goodpass123")
	if status != http.StatusTooManyRequests || errorCode(t, body) != "rate_limited" || h.Get("Retry-After") == "" {
		t.Fatalf("login IP bucket: status=%d retry=%q body=%s", status, h.Get("Retry-After"), body)
	}
	status, _, body = postJSON(t, env.srv.URL+"/api/auth/login",
		credentialsRequest{Username: "Rate_User", Password: "goodpass123"}, "", map[string]string{"X-Forwarded-For": "198.51.100.7"})
	if status != http.StatusOK {
		t.Fatalf("login from different XFF IP shares bucket: status=%d body=%s", status, body)
	}
}

func TestClientIPExtraction(t *testing.T) {
	cases := []struct {
		name       string
		remoteAddr string
		xffValues  []string
		want       string
	}{
		{"direct loopback", "127.0.0.1:1234", nil, "127.0.0.1"},
		{"trusted proxy single", "127.0.0.1:1234", []string{"203.0.113.5"}, "203.0.113.5"},
		{"trusted proxy chain rightmost", "127.0.0.1:1234", []string{"1.1.1.1, 203.0.113.5"}, "203.0.113.5"},
		{"untrusted remote ignores xff", "192.0.2.10:1234", []string{"203.0.113.5"}, "192.0.2.10"},
		{"garbage xff falls back", "127.0.0.1:1234", []string{"not-an-ip"}, "127.0.0.1"},
		{"ipv6 proxy and client", "[::1]:1234", []string{"2001:db8::1"}, "2001:db8::1"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			r := httptest.NewRequest(http.MethodGet, "http://relay.test/", nil)
			r.RemoteAddr = tc.remoteAddr
			for _, v := range tc.xffValues {
				r.Header.Add("X-Forwarded-For", v)
			}
			if got := clientIP(r); got != tc.want {
				t.Fatalf("clientIP=%q want=%q", got, tc.want)
			}
		})
	}
}

func TestSessionExpiryRemovesServerRow(t *testing.T) {
	env := newTestEnv(t, nil)
	cookie, user, headers := registerUser(t, env, "Expire_User", "12345678")
	c := cookieFromHeaders(headers)
	hash, ok := tokenHashFromValue(c.Value)
	if !ok {
		t.Fatal("invalid token hash")
	}
	// Force expiry in the DB directly, then verify /api/me rejects and deletes.
	if _, err := env.app.store.db.Exec(`UPDATE sessions SET expires_at = ? WHERE user_id = ?`, time.Now().Add(-time.Minute).Unix(), user.ID); err != nil {
		t.Fatalf("expire session: %v", err)
	}
	status, _, body := rawRequest(t, http.MethodGet, env.srv.URL+"/api/me", nil, map[string]string{"Cookie": cookie})
	if status != http.StatusUnauthorized || errorCode(t, body) != "unauthorized" {
		t.Fatalf("expired session accepted: status=%d body=%s", status, body)
	}
	var n int
	if err := env.app.store.db.QueryRow(`SELECT COUNT(*) FROM sessions WHERE token_hash = ?`, hash).Scan(&n); err != nil || n != 0 {
		t.Fatalf("expired row not deleted: count=%d err=%v", n, err)
	}
}

func TestDefaultConfigAndUnsafeOverrides(t *testing.T) {
	d := DefaultConfig()
	if d.Addr != "127.0.0.1:8080" || !d.CookieSecure {
		t.Fatalf("unsafe defaults: addr=%q secure=%v", d.Addr, d.CookieSecure)
	}
	if d.Argon.Memory != 64*1024 || d.Argon.Iterations != 2 || d.Argon.Parallelism != 1 || d.Argon.Concurrency != 2 {
		t.Fatalf("unexpected Argon defaults: %+v", d.Argon)
	}
	if d.SessionTTL != 7*24*time.Hour || d.WSStateBurst != 20 || d.WSStateRefill != 20 {
		t.Fatalf("unexpected TTL/state limits: ttl=%v burst=%v refill=%v", d.SessionTTL, d.WSStateBurst, d.WSStateRefill)
	}
	if d.MoveMaxSpeed != 12 || d.MoveBurst != 24 || maxRoomSize != 8 || len(roomAlphabet) != 32 || cookieName != "__Host-sid" {
		t.Fatalf("unexpected movement/room/cookie constants")
	}

	cases := []struct{ key, value string }{
		{"LISTEN_ADDR", "0.0.0.0:8080"},
		{"COOKIE_SECURE", "sometimes"},
		{"ALLOWED_ORIGINS", "javascript:alert(1)"},
		{"SESSION_TTL_HOURS", "0"},
		{"WS_MAX_CONNS_TOTAL", "0"},
		{"LOGIN_IP_REFILL_PER_SEC", "-1"},
		{"REGISTER_IP_BURST", "NaN"},
	}
	for _, tc := range cases {
		t.Run(tc.key, func(t *testing.T) {
			t.Setenv(tc.key, tc.value)
			if _, err := LoadConfig(); err == nil {
				t.Fatalf("LoadConfig accepted %s=%q", tc.key, tc.value)
			}
		})
	}
}

func TestLogsDoNotLeakCredentialsOrTokens(t *testing.T) {
	var logs bytes.Buffer
	logger := slog.New(slog.NewTextHandler(&logs, &slog.HandlerOptions{Level: slog.LevelDebug}))
	env := newTestEnvWithLogger(t, nil, logger)
	password := "UltraSecretPass_918273"
	cookie, _, headers := registerUser(t, env, "Log_User", password)
	token := cookieFromHeaders(headers).Value
	status, _, _ := loginUser(t, env, "Log_User", password)
	if status != http.StatusOK {
		t.Fatalf("login status=%d", status)
	}
	status, _, _ = loginUser(t, env, "Log_User", "WrongSecret_445566")
	if status != http.StatusUnauthorized {
		t.Fatalf("wrong login status=%d", status)
	}
	status, _, _ = rawRequest(t, http.MethodGet, env.srv.URL+"/api/me", nil, map[string]string{"Cookie": cookie})
	if status != http.StatusOK {
		t.Fatalf("me status=%d", status)
	}

	logged := logs.String()
	if logged == "" {
		t.Fatal("expected access logs, got none")
	}
	for _, secret := range []string{password, "WrongSecret_445566", token, cookie, "__Host-sid"} {
		if strings.Contains(logged, secret) {
			t.Fatalf("log output leaked a credential or token (%q)", secret)
		}
	}
}
