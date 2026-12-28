package relay

import (
	"bytes"
	"log/slog"
	"net/http"
	"strings"
	"testing"
)

func TestAdminLogsDoNotLeakSecrets(t *testing.T) {
	var logs bytes.Buffer
	logger := slog.New(slog.NewTextHandler(&logs, &slog.HandlerOptions{Level: slog.LevelDebug}))
	env := newTestEnvWithLogger(t, func(c *Config) { enableTestAdmin(t, c) }, logger)

	const wrong = "Wrong_Admin_Secret_7788"
	status, _, _ := adminLoginReq(t, env, testAdminUsername, wrong, map[string]string{"Origin": env.srv.URL})
	if status != http.StatusUnauthorized {
		t.Fatalf("wrong admin login status=%d", status)
	}
	adminCookie, cookie, _ := mustAdminLogin(t, env)
	token := cookie.Value
	_, target, _ := registerUser(t, env, "Log_Target", "12345678")
	status, _, _ = adminJSON(t, env, http.MethodPost, "/api/admin/users/1/kick", adminCookie, map[string]any{"reason": "日志审计测试原因"}, true, env.srv.URL)
	if status != http.StatusOK {
		t.Fatalf("kick target status=%d", status)
	}
	_ = target
	status, _, _ = adminJSON(t, env, http.MethodPost, "/api/admin/users/1/ban", adminCookie, map[string]any{"reason": "日志审计封禁原因"}, true, env.srv.URL)
	if status != http.StatusOK {
		t.Fatalf("ban target status=%d", status)
	}
	status, _, _ = adminGet(t, env, "/api/admin/users", adminCookie)
	if status != http.StatusOK {
		t.Fatalf("admin users status=%d", status)
	}
	status, _, _ = adminJSON(t, env, http.MethodPost, "/api/admin/logout", adminCookie, nil, true, env.srv.URL)
	if status != http.StatusNoContent {
		t.Fatalf("admin logout status=%d", status)
	}

	logged := logs.String()
	if !strings.Contains(logged, "http_request") {
		t.Fatal("expected access logs for admin test, got none")
	}
	for _, secret := range []string{testAdminPassword, wrong, token, adminCookie, "__Host-sidadmin", testAdminUsername + "=", "ADMIN_PASSWORD"} {
		if secret != "" && strings.Contains(logged, secret) {
			t.Fatalf("admin log output leaked secret material (%q)", secret)
		}
	}
}

func TestAdminCookieAlwaysSecureWhenPlayerCookieRelaxed(t *testing.T) {
	env := newAdminTestEnv(t, func(c *Config) { c.CookieSecure = false })
	_, cookie, _ := mustAdminLogin(t, env)
	if cookie == nil || !cookie.Secure || cookie.Path != "/" || !cookie.HttpOnly || cookie.SameSite != http.SameSiteStrictMode || cookie.Domain != "" {
		t.Fatalf("admin cookie must remain Secure/HttpOnly/Strict/Path=/ even when COOKIE_SECURE=false: %+v", cookie)
	}
}
