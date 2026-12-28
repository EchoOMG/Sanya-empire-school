package relay

import (
	"bytes"
	"crypto/sha256"
	"database/sql"
	"encoding/base64"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"testing"
	"time"
)

func TestBannedUserPersistsAcrossRestart(t *testing.T) {
	cfg := testConfig(t)
	enableTestAdmin(t, &cfg)
	cfg.DBPath = filepath.Join(t.TempDir(), "persist.db")

	start := func() (*testEnv, *httptest.Server) {
		t.Helper()
		app, err := NewApp(cfg, discardLogger())
		if err != nil {
			t.Fatalf("NewApp: %v", err)
		}
		srv := httptest.NewServer(app.Handler())
		env := &testEnv{t: t, app: app, srv: srv, cfg: cfg}
		t.Cleanup(func() {
			srv.Close()
			_ = app.Close()
		})
		return env, srv
	}

	env1, srv1 := start()
	playerCookie, player, _ := registerUser(t, env1, "Persist_User", "12345678")
	admin1, _, _ := mustAdminLogin(t, env1)
	reason := "跨重启封禁测试"
	status, _, body := adminJSON(t, env1, http.MethodPost, "/api/admin/users/1/ban", admin1, map[string]any{"reason": reason}, true, env1.srv.URL)
	if status != http.StatusOK {
		t.Fatalf("ban before restart: status=%d body=%s", status, body)
	}
	srv1.Close()
	if err := env1.app.Close(); err != nil {
		t.Fatalf("close first app: %v", err)
	}

	env2, srv2 := start()
	// Admin sessions are memory-only: an old admin cookie fails after restart.
	status, _, body = adminGet(t, env2, "/api/admin/me", admin1)
	if status != http.StatusUnauthorized || errorCode(t, body) != "admin_unauthorized" {
		t.Fatalf("old admin session survived restart: status=%d body=%s", status, body)
	}
	admin2, _, _ := mustAdminLogin(t, env2)
	o := fetchAdminOverview(t, env2, admin2)
	if o.TotalUsers != 1 || o.BannedUsers != 1 || o.OnlineUsers != 0 {
		t.Fatalf("overview after restart wrong: %+v", o)
	}
	status, _, rawUsers := adminGet(t, env2, "/api/admin/users", admin2)
	if status != http.StatusOK {
		t.Fatalf("users after restart status=%d", status)
	}
	func() {
		u := adminUsersByID(t, rawUsers)[player.ID]
		if !u.Banned || u.BannedReason != reason || u.BannedBy != testAdminUsername || u.BannedAt == nil {
			t.Fatalf("ban state lost after restart: %+v", u)
		}
	}()
	status, h, body := loginUser(t, env2, "Persist_User", "12345678")
	if status != http.StatusForbidden || errorCode(t, body) != "account_banned" || len(h.Values("Set-Cookie")) != 0 {
		t.Fatalf("banned login after restart: status=%d body=%s cookies=%v", status, body, h.Values("Set-Cookie"))
	}
	status, _, _ = rawRequest(t, http.MethodGet, env2.srv.URL+"/api/me", nil, map[string]string{"Cookie": playerCookie})
	if status != http.StatusUnauthorized {
		t.Fatalf("old player cookie valid after restart: %d", status)
	}

	// Unban after restart restores login.
	status, _, body = adminJSON(t, env2, http.MethodPost, "/api/admin/users/1/unban", admin2, map[string]any{"reason": "重启后解封"}, true, env2.srv.URL)
	if status != http.StatusOK {
		t.Fatalf("unban after restart: status=%d body=%s", status, body)
	}
	status, _, body = loginUser(t, env2, "Persist_User", "12345678")
	if status != http.StatusOK {
		t.Fatalf("login after unban: status=%d body=%s", status, body)
	}
	_ = srv2
}

func TestMigrationFromV01PreservesUsersSessionsAndEnablesAdmin(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "old-v01.db")
	cfg := testConfig(t)
	enableTestAdmin(t, &cfg)
	cfg.DBPath = path

	oldHash, err := HashPassword("OldPass_123", cfg.Argon)
	if err != nil {
		t.Fatal(err)
	}
	now := time.Now()
	oldToken := base64.RawURLEncoding.EncodeToString(bytes.Repeat([]byte{7}, 32))
	oldTokenHash := sha256.Sum256([]byte(oldToken))

	// Build a faithful v0.1 database: original users/sessions columns only,
	// with no admin_audit table and no v0.2 columns.
	rawDB, err := sql.Open("sqlite", path)
	if err != nil {
		t.Fatal(err)
	}
	var mode string
	if err := rawDB.QueryRow(`PRAGMA journal_mode=WAL`).Scan(&mode); err != nil {
		t.Fatal(err)
	}
	for _, stmt := range []string{
		`CREATE TABLE users (
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			username TEXT NOT NULL,
			username_norm TEXT NOT NULL UNIQUE,
			password_hash TEXT NOT NULL,
			created_at INTEGER NOT NULL
		)`,
		`CREATE TABLE sessions (
			token_hash BLOB PRIMARY KEY,
			user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
			expires_at INTEGER NOT NULL,
			created_at INTEGER NOT NULL
		)`,
		`CREATE INDEX idx_sessions_expires ON sessions(expires_at)`,
		`CREATE INDEX idx_sessions_user ON sessions(user_id)`,
	} {
		if _, err := rawDB.Exec(stmt); err != nil {
			t.Fatalf("create v0.1 schema: %v", err)
		}
	}
	res, err := rawDB.Exec(`INSERT INTO users (username, username_norm, password_hash, created_at) VALUES (?, ?, ?, ?)`,
		"Old_User", "old_user", oldHash, now.Add(-time.Hour).Unix())
	if err != nil {
		t.Fatal(err)
	}
	oldID, _ := res.LastInsertId()
	if _, err := rawDB.Exec(`INSERT INTO sessions (token_hash, user_id, expires_at, created_at) VALUES (?, ?, ?, ?)`,
		oldTokenHash[:], oldID, now.Add(time.Hour).Unix(), now.Add(-time.Hour).Unix()); err != nil {
		t.Fatal(err)
	}
	if err := rawDB.Close(); err != nil {
		t.Fatal(err)
	}

	start := func() (*testEnv, *httptest.Server) {
		t.Helper()
		app, err := NewApp(cfg, discardLogger())
		if err != nil {
			t.Fatalf("NewApp on v0.1 DB: %v", err)
		}
		srv := httptest.NewServer(app.Handler())
		env := &testEnv{t: t, app: app, srv: srv, cfg: cfg}
		t.Cleanup(func() {
			srv.Close()
			_ = app.Close()
		})
		return env, srv
	}

	env, _ := start()
	// All four additive columns must exist after the idempotent migration.
	rows, err := env.app.store.db.Query(`PRAGMA table_info(users)`)
	if err != nil {
		t.Fatal(err)
	}
	cols := map[string]bool{}
	for rows.Next() {
		var cid, notNull, pk int
		var name, typ string
		var dflt sql.NullString
		if err := rows.Scan(&cid, &name, &typ, &notNull, &dflt, &pk); err != nil {
			t.Fatal(err)
		}
		cols[name] = true
	}
	rows.Close()
	for _, col := range []string{"banned_at", "ban_reason", "banned_by", "last_login_at", "password_hash", "username_norm"} {
		if !cols[col] {
			t.Fatalf("migrated users table missing column %q (have %v)", col, cols)
		}
	}
	var auditTable int
	if err := env.app.store.db.QueryRow(`SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name='admin_audit'`).Scan(&auditTable); err != nil || auditTable != 1 {
		t.Fatalf("admin_audit table missing: n=%d err=%v", auditTable, err)
	}

	// Old password hash, row and pre-existing session all survive migration.
	oldUser, err := env.app.store.UserByUsername(t.Context(), "old_user")
	if err != nil {
		t.Fatalf("old user missing after migration: %v", err)
	}
	if oldUser.ID != oldID || oldUser.PasswordHash != oldHash || oldUser.BannedAt.Valid || oldUser.LastLoginAt.Valid {
		t.Fatalf("old user changed by migration: %+v", oldUser)
	}
	status, _, body := rawRequest(t, http.MethodGet, env.srv.URL+"/api/me", nil, map[string]string{"Cookie": cookieName + "=" + oldToken})
	if status != http.StatusOK || !bytes.Contains(body, []byte(`"username":"Old_User"`)) {
		t.Fatalf("pre-existing v0.1 session lost: status=%d body=%s", status, body)
	}

	// Old password still logs in and now records last_login_at.
	status, _, body = loginUser(t, env, "Old_User", "OldPass_123")
	if status != http.StatusOK {
		t.Fatalf("old user cannot login after migration: status=%d body=%s", status, body)
	}
	var lastLogin sql.NullInt64
	if err := env.app.store.db.QueryRow(`SELECT last_login_at FROM users WHERE id = ?`, oldID).Scan(&lastLogin); err != nil || !lastLogin.Valid || time.Since(time.Unix(lastLogin.Int64, 0)) > time.Minute {
		t.Fatalf("last_login_at not set on migrated user: %+v err=%v", lastLogin, err)
	}

	adminCookie, _, _ := mustAdminLogin(t, env)
	o := fetchAdminOverview(t, env, adminCookie)
	if o.TotalUsers != 1 || o.BannedUsers != 0 || o.OnlineUsers != 0 {
		t.Fatalf("overview on migrated DB wrong: %+v", o)
	}
	status, _, rawUsers := adminGet(t, env, "/api/admin/users", adminCookie)
	if status != http.StatusOK {
		t.Fatalf("users on migrated DB status=%d", status)
	}
	u := adminUsersByID(t, rawUsers)[oldID]
	if u.Username != "Old_User" || u.LastLoginAt == nil || u.Banned {
		t.Fatalf("migrated user view wrong: %+v", u)
	}
	status, _, body = adminJSON(t, env, http.MethodPost, "/api/admin/users/1/ban", adminCookie, map[string]any{"reason": "迁移后封禁"}, true, env.srv.URL)
	if status != http.StatusOK {
		t.Fatalf("ban on migrated DB: status=%d body=%s", status, body)
	}

	// Closing and reopening the migrated DB is idempotent and keeps the ban.
	if err := env.app.Close(); err != nil {
		t.Fatalf("close migrated app: %v", err)
	}
	env2, _ := start()
	admin2, _, _ := mustAdminLogin(t, env2)
	o = fetchAdminOverview(t, env2, admin2)
	if o.TotalUsers != 1 || o.BannedUsers != 1 {
		t.Fatalf("second migration/restart lost ban: %+v", o)
	}
	status, _, body = loginUser(t, env2, "Old_User", "OldPass_123")
	if status != http.StatusForbidden || errorCode(t, body) != "account_banned" {
		t.Fatalf("migrated user login after ban: status=%d body=%s", status, body)
	}
	// Audit records migrated/created after the v0.2 table was introduced.
	status, _, body = adminGet(t, env2, "/api/admin/audit?limit=10", admin2)
	if status != http.StatusOK {
		t.Fatalf("audit on migrated DB status=%d body=%s", status, body)
	}
	var ar struct {
		Items []adminAuditView `json:"items"`
		Count int              `json:"count"`
	}
	if err := json.Unmarshal(body, &ar); err != nil || ar.Count != 1 || ar.Items[0].Action != "ban" || ar.Items[0].TargetUsername != "Old_User" {
		t.Fatalf("audit on migrated DB wrong: %v %s", err, body)
	}
}
