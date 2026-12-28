package relay

import (
	"encoding/json"
	"errors"
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

const (
	testAdminUsername = "admin_test"
	testAdminPassword = "Admin_Test_Secret_9x"
)

func enableTestAdmin(t *testing.T, c *Config) {
	t.Helper()
	hash, err := HashPassword(testAdminPassword, c.Argon)
	if err != nil {
		t.Fatalf("HashPassword(admin): %v", err)
	}
	c.AdminEnabled = true
	c.AdminUsername = testAdminUsername
	c.AdminPasswordHash = hash
	c.AdminSessionTTL = 8 * time.Hour
	c.AdminIdleTimeout = 30 * time.Minute
	c.AdminIPBurst = 1000
	c.AdminIPRefill = 1000
	c.AdminMaxFailures = 5
	c.AdminLockBase = 200 * time.Millisecond
	c.AdminLockMax = time.Second
}

func newAdminTestEnv(t *testing.T, mutate func(*Config)) *testEnv {
	t.Helper()
	return newTestEnv(t, func(c *Config) {
		enableTestAdmin(t, c)
		if mutate != nil {
			mutate(c)
		}
	})
}

func adminCookieFromHeaders(h http.Header) *http.Cookie {
	resp := &http.Response{Header: h}
	for _, c := range resp.Cookies() {
		if c.Name == adminCookieName {
			return c
		}
	}
	return nil
}

func adminLoginReq(t *testing.T, env *testEnv, username, password string, extra map[string]string) (int, http.Header, []byte) {
	t.Helper()
	return postJSON(t, env.srv.URL+"/api/admin/login", credentialsRequest{Username: username, Password: password}, "", extra)
}

func mustAdminLogin(t *testing.T, env *testEnv) (cookieHeader string, cookie *http.Cookie, body []byte) {
	t.Helper()
	status, h, body := adminLoginReq(t, env, testAdminUsername, testAdminPassword, map[string]string{"Origin": env.srv.URL})
	if status != http.StatusOK {
		t.Fatalf("admin login status=%d body=%s", status, body)
	}
	c := adminCookieFromHeaders(h)
	if c == nil {
		t.Fatalf("admin login missing %s cookie", adminCookieName)
	}
	return c.Name + "=" + c.Value, c, body
}

func adminGet(t *testing.T, env *testEnv, path, adminCookie string) (int, http.Header, []byte) {
	t.Helper()
	headers := map[string]string{}
	if adminCookie != "" {
		headers["Cookie"] = adminCookie
	}
	return rawRequest(t, http.MethodGet, env.srv.URL+path, nil, headers)
}

// adminRequest is the low-level admin API helper. It lets tests remove or alter
// Content-Type, Origin and X-Requested-With deliberately.
func adminRequest(t *testing.T, env *testEnv, method, path, adminCookie string, body []byte, contentType string, withCSRF bool, origin string) (int, http.Header, []byte) {
	t.Helper()
	headers := map[string]string{}
	if contentType != "" {
		headers["Content-Type"] = contentType
	}
	if adminCookie != "" {
		headers["Cookie"] = adminCookie
	}
	if withCSRF {
		headers["X-Requested-With"] = adminHeaderValue
	}
	if origin != "" {
		headers["Origin"] = origin
	}
	var rbody []byte
	if body != nil {
		rbody = body
	}
	return rawRequest(t, method, env.srv.URL+path, rbody, headers)
}

// adminJSON posts a JSON body with the full browser-equivalent mutation guard.
func adminJSON(t *testing.T, env *testEnv, method, path, adminCookie string, payload any, withCSRF bool, origin string) (int, http.Header, []byte) {
	t.Helper()
	var body []byte
	if payload != nil {
		var err error
		body, err = json.Marshal(payload)
		if err != nil {
			t.Fatalf("marshal admin payload: %v", err)
		}
	}
	return adminRequest(t, env, method, path, adminCookie, body, "application/json", withCSRF, origin)
}

func adminActionPayload(reason *string) map[string]any {
	m := map[string]any{}
	if reason != nil {
		m["reason"] = *reason
	}
	return m
}

func expectWSAdminClose(t *testing.T, c *wsTestClient, wantCode string, wantCloseCode int) {
	t.Helper()
	msg := c.expectType("error", 2*time.Second)
	if msg["code"] != wantCode {
		t.Fatalf("websocket error code=%v want=%q (msg=%v)", msg["code"], wantCode, msg)
	}
	waitUntil(t, 2*time.Second, func() bool { return c.lastReadErr() != nil })
	err := c.lastReadErr()
	var ce *websocket.CloseError
	if !errors.As(err, &ce) || ce.Code != wantCloseCode {
		t.Fatalf("websocket close error=%v want close code %d", err, wantCloseCode)
	}
}

func adminUsersByID(t *testing.T, body []byte) map[int64]adminUserView {
	t.Helper()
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
	return out
}

func mustParseRFC3339(t *testing.T, s string) time.Time {
	t.Helper()
	v, err := time.Parse(time.RFC3339, s)
	if err != nil {
		t.Fatalf("not RFC3339: %q (%v)", s, err)
	}
	return v
}

func noForbiddenUserFields(t *testing.T, raw []byte, tokens ...string) {
	t.Helper()
	s := string(raw)
	for _, forbidden := range []string{"password_hash", "passwordHash", "$argon2id$", "token_hash", "tokenHash", "__Host-sid", "__Host-sidadmin"} {
		if strings.Contains(s, forbidden) {
			t.Fatalf("admin users response contains forbidden marker %q", forbidden)
		}
	}
	for _, token := range tokens {
		if token != "" && strings.Contains(s, token) {
			t.Fatalf("admin users response leaked a session token")
		}
	}
}
