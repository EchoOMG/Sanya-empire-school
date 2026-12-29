package relay

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"time"

	_ "modernc.org/sqlite"
)

var (
	ErrNoUser         = errors.New("user not found")
	ErrUsernameTaken  = errors.New("username already exists")
	ErrNoSession      = errors.New("session not found or expired")
	ErrAccountBanned  = errors.New("account is banned")
	ErrAlreadyBanned  = errors.New("account is already banned")
	ErrNotBanned      = errors.New("account is not banned")
	ErrServiceOffline = errors.New("service is offline")
	ErrAlreadyOffline = errors.New("service is already offline")
	ErrAlreadyOnline  = errors.New("service is already online")
)

const (
	IPSourceRegister = "register"
	IPSourceLogin    = "login"
	IPSourceWS       = "ws"
	IPSourceMe       = "me"

	serviceAuditTarget = "全站"
)

// Store wraps the single SQLite connection. MaxOpenConns(1) keeps connection
// scoped PRAGMAs deterministic and serializes writes on this small relay.
type Store struct {
	db *sql.DB
}

// User is the database row; PasswordHash must never be serialized to clients.
type User struct {
	ID           int64
	Username     string
	UsernameNorm string
	PasswordHash string
	CreatedAt    int64
	BannedAt     sql.NullInt64
	BanReason    sql.NullString
	BannedBy     sql.NullString
	LastLoginAt  sql.NullInt64
}

// AuditRecord is one admin action stored in admin_audit. TargetUserID is NULL
// for service-wide actions (service_offline/service_online).
type AuditRecord struct {
	ID             int64
	AdminName      string
	Action         string
	TargetUserID   sql.NullInt64
	TargetUsername string
	Reason         string
	CreatedAt      int64
}

// ServiceState is the persisted global kill-switch row (singleton id=1).
type ServiceState struct {
	Online       bool
	OfflineSince sql.NullInt64
	UpdatedAt    int64
}

// UserIPRecord is one observed (user, canonical IP) pair. Timestamps are Unix
// milliseconds; LastSeenAt is monotonic per user so latest-IP ordering is
// deterministic even for back-to-back observations.
type UserIPRecord struct {
	UserID      int64
	IP          string
	FirstSeenAt int64
	LastSeenAt  int64
	LastSource  string
	SeenCount   int64
}

const userColumns = `id, username, username_norm, password_hash, created_at, banned_at, ban_reason, banned_by, last_login_at`

const adminAuditTableSQL = `CREATE TABLE admin_audit (
	id INTEGER PRIMARY KEY AUTOINCREMENT,
	admin_name TEXT NOT NULL,
	action TEXT NOT NULL CHECK (action IN ('kick', 'ban', 'unban', 'service_offline', 'service_online')),
	target_user_id INTEGER,
	target_username TEXT NOT NULL DEFAULT '',
	reason TEXT NOT NULL DEFAULT '',
	created_at INTEGER NOT NULL
)`

type rowScanner interface {
	Scan(dest ...any) error
}

func scanUser(sc rowScanner) (User, error) {
	var u User
	err := sc.Scan(&u.ID, &u.Username, &u.UsernameNorm, &u.PasswordHash, &u.CreatedAt,
		&u.BannedAt, &u.BanReason, &u.BannedBy, &u.LastLoginAt)
	return u, err
}

func OpenStore(path string) (*Store, error) {
	dir := filepath.Dir(path)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return nil, fmt.Errorf("create database directory: %w", err)
	}
	db, err := sql.Open("sqlite", path)
	if err != nil {
		return nil, fmt.Errorf("open sqlite: %w", err)
	}
	db.SetMaxOpenConns(1)
	db.SetMaxIdleConns(1)

	closeOnError := func(err error) (*Store, error) {
		_ = db.Close()
		return nil, err
	}

	var mode string
	if err := db.QueryRow(`PRAGMA journal_mode=WAL`).Scan(&mode); err != nil {
		return closeOnError(fmt.Errorf("enable sqlite WAL: %w", err))
	}
	if !strings.EqualFold(mode, "wal") {
		return closeOnError(fmt.Errorf("sqlite refused WAL mode (got %q)", mode))
	}
	for _, pragma := range []string{
		`PRAGMA foreign_keys=ON`,
		`PRAGMA busy_timeout=5000`,
		`PRAGMA synchronous=NORMAL`,
	} {
		if _, err := db.Exec(pragma); err != nil {
			return closeOnError(fmt.Errorf("apply sqlite pragma: %w", err))
		}
	}

	// Fresh databases get the full v0.3 schema. Older v0.1/v0.2 databases keep
	// their existing tables; ensureUserColumns / ensureAdminAuditSchema perform
	// the additive or in-place-compatible migrations below.
	statements := []string{
		`CREATE TABLE IF NOT EXISTS users (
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
		`CREATE TABLE IF NOT EXISTS sessions (
			token_hash BLOB PRIMARY KEY,
			user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
			expires_at INTEGER NOT NULL,
			created_at INTEGER NOT NULL
		)`,
		`CREATE INDEX IF NOT EXISTS idx_sessions_expires ON sessions(expires_at)`,
		`CREATE INDEX IF NOT EXISTS idx_sessions_user ON sessions(user_id)`,
		`CREATE TABLE IF NOT EXISTS service_state (
			id INTEGER PRIMARY KEY CHECK (id = 1),
			online INTEGER NOT NULL CHECK (online IN (0, 1)),
			offline_since INTEGER,
			updated_at INTEGER NOT NULL
		)`,
		`CREATE TABLE IF NOT EXISTS user_ips (
			user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
			ip TEXT NOT NULL,
			first_seen_at INTEGER NOT NULL,
			last_seen_at INTEGER NOT NULL,
			last_source TEXT NOT NULL CHECK (last_source IN ('register', 'login', 'ws', 'me')),
			seen_count INTEGER NOT NULL DEFAULT 1,
			PRIMARY KEY (user_id, ip)
		)`,
		`CREATE INDEX IF NOT EXISTS idx_user_ips_user_last ON user_ips(user_id, last_seen_at DESC)`,
		strings.Replace(adminAuditTableSQL, "CREATE TABLE admin_audit", "CREATE TABLE IF NOT EXISTS admin_audit", 1),
	}
	for _, stmt := range statements {
		if _, err := db.Exec(stmt); err != nil {
			return closeOnError(fmt.Errorf("initialize sqlite schema: %w", err))
		}
	}
	if _, err := db.Exec(`INSERT OR IGNORE INTO service_state (id, online, offline_since, updated_at) VALUES (1, 1, NULL, ?)`, time.Now().UTC().Unix()); err != nil {
		return closeOnError(fmt.Errorf("initialize service_state: %w", err))
	}
	if err := ensureUserColumns(db); err != nil {
		return closeOnError(err)
	}
	if err := ensureAdminAuditSchema(db); err != nil {
		return closeOnError(err)
	}
	if _, err := db.Exec(`CREATE INDEX IF NOT EXISTS idx_admin_audit_created ON admin_audit(created_at DESC, id DESC)`); err != nil {
		return closeOnError(fmt.Errorf("initialize admin_audit index: %w", err))
	}
	return &Store{db: db}, nil
}

// ensureUserColumns is an idempotent, additive migration from v0.1's users
// table. It preserves every existing user, password hash and session row.
func ensureUserColumns(db *sql.DB) error {
	rows, err := db.Query(`PRAGMA table_info(users)`)
	if err != nil {
		return fmt.Errorf("inspect users table: %w", err)
	}
	existing := make(map[string]bool)
	for rows.Next() {
		var cid int
		var name, typ string
		var notNull, pk int
		var dflt sql.NullString
		if err := rows.Scan(&cid, &name, &typ, &notNull, &dflt, &pk); err != nil {
			_ = rows.Close()
			return fmt.Errorf("inspect users table row: %w", err)
		}
		existing[name] = true
	}
	if err := rows.Err(); err != nil {
		_ = rows.Close()
		return fmt.Errorf("inspect users table: %w", err)
	}
	if err := rows.Close(); err != nil {
		return fmt.Errorf("close users table inspection: %w", err)
	}

	columns := []struct{ name, ddl string }{
		{"banned_at", `ALTER TABLE users ADD COLUMN banned_at INTEGER`},
		{"ban_reason", `ALTER TABLE users ADD COLUMN ban_reason TEXT`},
		{"banned_by", `ALTER TABLE users ADD COLUMN banned_by TEXT`},
		{"last_login_at", `ALTER TABLE users ADD COLUMN last_login_at INTEGER`},
	}
	for _, col := range columns {
		if existing[col.name] {
			continue
		}
		if _, err := db.Exec(col.ddl); err != nil {
			return fmt.Errorf("migrate users.%s: %w", col.name, err)
		}
	}
	return nil
}

// ensureAdminAuditSchema upgrades a v0.2 admin_audit table (CHECK limited to
// kick/ban/unban and target_user_id NOT NULL) in place while preserving every
// existing audit row and its id. New service actions need NULL targets and two
// extra action values. It is idempotent.
func ensureAdminAuditSchema(db *sql.DB) error {
	var createSQL sql.NullString
	if err := db.QueryRow(`SELECT sql FROM sqlite_master WHERE type = 'table' AND name = 'admin_audit'`).Scan(&createSQL); err != nil {
		return fmt.Errorf("inspect admin_audit schema: %w", err)
	}
	rows, err := db.Query(`PRAGMA table_info(admin_audit)`)
	if err != nil {
		return fmt.Errorf("inspect admin_audit columns: %w", err)
	}
	targetNotNull := false
	for rows.Next() {
		var cid, notNull, pk int
		var name, typ string
		var dflt sql.NullString
		if err := rows.Scan(&cid, &name, &typ, &notNull, &dflt, &pk); err != nil {
			_ = rows.Close()
			return fmt.Errorf("inspect admin_audit column: %w", err)
		}
		if name == "target_user_id" && notNull == 1 {
			targetNotNull = true
		}
	}
	if err := rows.Err(); err != nil {
		_ = rows.Close()
		return fmt.Errorf("inspect admin_audit columns: %w", err)
	}
	if err := rows.Close(); err != nil {
		return fmt.Errorf("close admin_audit inspection: %w", err)
	}
	needsRebuild := !strings.Contains(createSQL.String, "service_offline") ||
		!strings.Contains(createSQL.String, "service_online") || targetNotNull
	if !needsRebuild {
		return nil
	}

	tx, err := db.BeginTx(context.Background(), nil)
	if err != nil {
		return fmt.Errorf("begin admin_audit migration: %w", err)
	}
	defer func() { _ = tx.Rollback() }()
	migrationStatements := []string{
		`DROP INDEX IF EXISTS idx_admin_audit_created`,
		`DROP TABLE IF EXISTS admin_audit_v02_old`,
		`ALTER TABLE admin_audit RENAME TO admin_audit_v02_old`,
		adminAuditTableSQL,
		`INSERT INTO admin_audit (id, admin_name, action, target_user_id, target_username, reason, created_at)
		 SELECT id, admin_name, action, target_user_id, target_username, reason, created_at FROM admin_audit_v02_old`,
		`DROP TABLE admin_audit_v02_old`,
	}
	for _, stmt := range migrationStatements {
		if _, err := tx.ExecContext(context.Background(), stmt); err != nil {
			return fmt.Errorf("migrate admin_audit: %w", err)
		}
	}
	if err := tx.Commit(); err != nil {
		return fmt.Errorf("commit admin_audit migration: %w", err)
	}
	return nil
}

func (s *Store) UserByUsername(ctx context.Context, norm string) (User, error) {
	u, err := scanUser(s.db.QueryRowContext(ctx, `SELECT `+userColumns+` FROM users WHERE username_norm = ?`, norm))
	if errors.Is(err, sql.ErrNoRows) {
		return User{}, ErrNoUser
	}
	if err != nil {
		return User{}, err
	}
	return u, nil
}

func (s *Store) UserByID(ctx context.Context, id int64) (User, error) {
	u, err := scanUser(s.db.QueryRowContext(ctx, `SELECT `+userColumns+` FROM users WHERE id = ?`, id))
	if errors.Is(err, sql.ErrNoRows) {
		return User{}, ErrNoUser
	}
	if err != nil {
		return User{}, err
	}
	return u, nil
}

func (s *Store) ListUsers(ctx context.Context) ([]User, error) {
	rows, err := s.db.QueryContext(ctx, `SELECT `+userColumns+` FROM users ORDER BY id ASC`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var users []User
	for rows.Next() {
		u, err := scanUser(rows)
		if err != nil {
			return nil, err
		}
		users = append(users, u)
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	return users, nil
}

func (s *Store) CountUsers(ctx context.Context) (total, banned int, err error) {
	err = s.db.QueryRowContext(ctx,
		`SELECT COUNT(*), COALESCE(SUM(CASE WHEN banned_at IS NOT NULL THEN 1 ELSE 0 END), 0) FROM users`).
		Scan(&total, &banned)
	return total, banned, err
}

func serviceStateScanner(sc rowScanner) (ServiceState, error) {
	var st ServiceState
	var online int
	err := sc.Scan(&online, &st.OfflineSince, &st.UpdatedAt)
	if err != nil {
		return ServiceState{}, err
	}
	st.Online = online == 1
	return st, nil
}

func serviceStateTx(ctx context.Context, tx *sql.Tx) (ServiceState, error) {
	return serviceStateScanner(tx.QueryRowContext(ctx, `SELECT online, offline_since, updated_at FROM service_state WHERE id = 1`))
}

// ServiceState returns the persisted global service state.
func (s *Store) ServiceState(ctx context.Context) (ServiceState, error) {
	return serviceStateScanner(s.db.QueryRowContext(ctx, `SELECT online, offline_since, updated_at FROM service_state WHERE id = 1`))
}

func validateIPSource(source string) error {
	switch source {
	case IPSourceRegister, IPSourceLogin, IPSourceWS, IPSourceMe:
		return nil
	default:
		return fmt.Errorf("invalid IP observation source %q", source)
	}
}

// recordUserIPTx upserts one canonical IP observation. last_seen_at uses Unix
// milliseconds and is advanced to be strictly greater than the user's previous
// maximum (if needed) so ORDER BY last_seen_at DESC is a deterministic latest
// ordering even when several requests arrive in the same millisecond.
func recordUserIPTx(ctx context.Context, tx *sql.Tx, userID int64, ip, source string, now time.Time) error {
	if ip == "" {
		return errors.New("empty IP observation")
	}
	if err := validateIPSource(source); err != nil {
		return err
	}
	seenMs := now.UnixMilli()
	var maxLast sql.NullInt64
	if err := tx.QueryRowContext(ctx, `SELECT MAX(last_seen_at) FROM user_ips WHERE user_id = ?`, userID).Scan(&maxLast); err != nil {
		return err
	}
	if maxLast.Valid && seenMs <= maxLast.Int64 {
		seenMs = maxLast.Int64 + 1
	}
	_, err := tx.ExecContext(ctx,
		`INSERT INTO user_ips (user_id, ip, first_seen_at, last_seen_at, last_source, seen_count)
		 VALUES (?, ?, ?, ?, ?, 1)
		 ON CONFLICT(user_id, ip) DO UPDATE SET
		   last_seen_at = excluded.last_seen_at,
		   last_source = excluded.last_source,
		   seen_count = user_ips.seen_count + 1`,
		userID, ip, seenMs, seenMs, source)
	return err
}

// RecordUserIP upserts an IP observation outside a larger transaction (me/ws).
func (s *Store) RecordUserIP(ctx context.Context, userID int64, ip, source string, now time.Time) error {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback() }()
	if err := recordUserIPTx(ctx, tx, userID, ip, source, now); err != nil {
		return err
	}
	return tx.Commit()
}

// RecordUserIPIfOnline records an IP only when the kill-switch is still online,
// checked in the same transaction. It is used by /api/me and WS establishment
// so an offline transition cannot race them into reporting success.
func (s *Store) RecordUserIPIfOnline(ctx context.Context, userID int64, ip, source string, now time.Time) error {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback() }()
	state, err := serviceStateTx(ctx, tx)
	if err != nil {
		return err
	}
	if !state.Online {
		return ErrServiceOffline
	}
	if err := recordUserIPTx(ctx, tx, userID, ip, source, now); err != nil {
		return err
	}
	return tx.Commit()
}

func (s *Store) listUserIPsQuery(ctx context.Context, where string, args ...any) ([]UserIPRecord, error) {
	rows, err := s.db.QueryContext(ctx,
		`SELECT user_id, ip, first_seen_at, last_seen_at, last_source, seen_count FROM user_ips `+where+` ORDER BY last_seen_at DESC, ip ASC`, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []UserIPRecord
	for rows.Next() {
		var r UserIPRecord
		if err := rows.Scan(&r.UserID, &r.IP, &r.FirstSeenAt, &r.LastSeenAt, &r.LastSource, &r.SeenCount); err != nil {
			return nil, err
		}
		out = append(out, r)
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	return out, nil
}

func (s *Store) ListUserIPs(ctx context.Context, userID int64) ([]UserIPRecord, error) {
	return s.listUserIPsQuery(ctx, `WHERE user_id = ?`, userID)
}

// ListAllUserIPs returns all observed IP records grouped by user, each group
// ordered by lastSeenAt descending (latest first).
func (s *Store) ListAllUserIPs(ctx context.Context) (map[int64][]UserIPRecord, error) {
	rows, err := s.db.QueryContext(ctx,
		`SELECT user_id, ip, first_seen_at, last_seen_at, last_source, seen_count
		 FROM user_ips ORDER BY user_id ASC, last_seen_at DESC, ip ASC`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := make(map[int64][]UserIPRecord)
	for rows.Next() {
		var r UserIPRecord
		if err := rows.Scan(&r.UserID, &r.IP, &r.FirstSeenAt, &r.LastSeenAt, &r.LastSource, &r.SeenCount); err != nil {
			return nil, err
		}
		out[r.UserID] = append(out[r.UserID], r)
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	return out, nil
}

// CreateUserAndSession atomically creates a player account + first session and
// records the registration IP. It refuses with ErrServiceOffline when the
// kill-switch is off, so register cannot race an offline transition into
// leaving a new session behind.
func (s *Store) CreateUserAndSession(ctx context.Context, username, norm, passwordHash string, tokenHash []byte, now, expiresAt time.Time, ip string) (User, error) {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return User{}, err
	}
	defer func() { _ = tx.Rollback() }()

	state, err := serviceStateTx(ctx, tx)
	if err != nil {
		return User{}, err
	}
	if !state.Online {
		return User{}, ErrServiceOffline
	}
	var one int
	err = tx.QueryRowContext(ctx, `SELECT 1 FROM users WHERE username_norm = ?`, norm).Scan(&one)
	if err == nil {
		return User{}, ErrUsernameTaken
	}
	if !errors.Is(err, sql.ErrNoRows) {
		return User{}, err
	}
	res, err := tx.ExecContext(ctx,
		`INSERT INTO users (username, username_norm, password_hash, created_at) VALUES (?, ?, ?, ?)`,
		username, norm, passwordHash, now.Unix())
	if err != nil {
		return User{}, err
	}
	id, err := res.LastInsertId()
	if err != nil {
		return User{}, err
	}
	if _, err := tx.ExecContext(ctx, `DELETE FROM sessions WHERE expires_at <= ?`, now.Unix()); err != nil {
		return User{}, err
	}
	if _, err := tx.ExecContext(ctx,
		`INSERT INTO sessions (token_hash, user_id, expires_at, created_at) VALUES (?, ?, ?, ?)`,
		tokenHash, id, expiresAt.Unix(), now.Unix()); err != nil {
		return User{}, err
	}
	if err := recordUserIPTx(ctx, tx, id, ip, IPSourceRegister, now); err != nil {
		return User{}, err
	}
	if err := tx.Commit(); err != nil {
		return User{}, err
	}
	return User{ID: id, Username: username, UsernameNorm: norm, PasswordHash: passwordHash, CreatedAt: now.Unix()}, nil
}

// CreateLoginSession atomically verifies the service is online and the user is
// not banned, records last_login_at, inserts a new session and records the
// login IP. SQLite serializes this transaction against service-offline/ban
// transactions: if offline commits first this returns ErrServiceOffline; if
// this commits first the following offline transaction deletes the new session.
func (s *Store) CreateLoginSession(ctx context.Context, tokenHash []byte, userID int64, now, expiresAt time.Time, ip string) error {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback() }()

	state, err := serviceStateTx(ctx, tx)
	if err != nil {
		return err
	}
	if !state.Online {
		return ErrServiceOffline
	}
	var banned sql.NullInt64
	if err := tx.QueryRowContext(ctx, `SELECT banned_at FROM users WHERE id = ?`, userID).Scan(&banned); err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return ErrNoUser
		}
		return err
	}
	if banned.Valid {
		return ErrAccountBanned
	}
	res, err := tx.ExecContext(ctx, `UPDATE users SET last_login_at = ? WHERE id = ? AND banned_at IS NULL`, now.Unix(), userID)
	if err != nil {
		return err
	}
	if n, err := res.RowsAffected(); err != nil {
		return err
	} else if n != 1 {
		return ErrAccountBanned
	}
	if _, err := tx.ExecContext(ctx, `DELETE FROM sessions WHERE expires_at <= ?`, now.Unix()); err != nil {
		return err
	}
	if _, err := tx.ExecContext(ctx,
		`INSERT INTO sessions (token_hash, user_id, expires_at, created_at) VALUES (?, ?, ?, ?)`,
		tokenHash, userID, expiresAt.Unix(), now.Unix()); err != nil {
		return err
	}
	if err := recordUserIPTx(ctx, tx, userID, ip, IPSourceLogin, now); err != nil {
		return err
	}
	return tx.Commit()
}

func (s *Store) SessionUser(ctx context.Context, tokenHash []byte, now time.Time) (User, error) {
	var u User
	var expiresAt int64
	err := s.db.QueryRowContext(ctx,
		`SELECT u.id, u.username, u.username_norm, u.password_hash, u.created_at,
		        u.banned_at, u.ban_reason, u.banned_by, u.last_login_at, s.expires_at
		 FROM sessions s JOIN users u ON u.id = s.user_id WHERE s.token_hash = ?`, tokenHash).
		Scan(&u.ID, &u.Username, &u.UsernameNorm, &u.PasswordHash, &u.CreatedAt,
			&u.BannedAt, &u.BanReason, &u.BannedBy, &u.LastLoginAt, &expiresAt)
	if errors.Is(err, sql.ErrNoRows) {
		return User{}, ErrNoSession
	}
	if err != nil {
		return User{}, err
	}
	if expiresAt <= now.Unix() || u.BannedAt.Valid {
		_, _ = s.db.ExecContext(ctx, `DELETE FROM sessions WHERE token_hash = ?`, tokenHash)
		return User{}, ErrNoSession
	}
	return u, nil
}

func (s *Store) DeleteSession(ctx context.Context, tokenHash []byte) error {
	_, err := s.db.ExecContext(ctx, `DELETE FROM sessions WHERE token_hash = ?`, tokenHash)
	return err
}

func insertAuditTx(ctx context.Context, tx *sql.Tx, adminName, action string, target User, reason string, now time.Time) error {
	_, err := tx.ExecContext(ctx,
		`INSERT INTO admin_audit (admin_name, action, target_user_id, target_username, reason, created_at)
		 VALUES (?, ?, ?, ?, ?, ?)`,
		adminName, action, target.ID, target.Username, reason, now.Unix())
	return err
}

func insertServiceAuditTx(ctx context.Context, tx *sql.Tx, adminName, action, reason string, now time.Time) error {
	_, err := tx.ExecContext(ctx,
		`INSERT INTO admin_audit (admin_name, action, target_user_id, target_username, reason, created_at)
		 VALUES (?, ?, NULL, ?, ?, ?)`,
		adminName, action, serviceAuditTarget, reason, now.Unix())
	return err
}

func userByIDTx(ctx context.Context, tx *sql.Tx, id int64) (User, error) {
	u, err := scanUser(tx.QueryRowContext(ctx, `SELECT `+userColumns+` FROM users WHERE id = ?`, id))
	if errors.Is(err, sql.ErrNoRows) {
		return User{}, ErrNoUser
	}
	return u, err
}

// AdminKickUser revokes every session and records an audit row atomically.
// The caller disconnects live WebSockets via Hub.DisconnectUser afterwards.
func (s *Store) AdminKickUser(ctx context.Context, targetID int64, adminName, reason string, now time.Time) (User, int64, error) {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return User{}, 0, err
	}
	defer func() { _ = tx.Rollback() }()
	target, err := userByIDTx(ctx, tx, targetID)
	if err != nil {
		return User{}, 0, err
	}
	res, err := tx.ExecContext(ctx, `DELETE FROM sessions WHERE user_id = ?`, targetID)
	if err != nil {
		return User{}, 0, err
	}
	revoked, err := res.RowsAffected()
	if err != nil {
		return User{}, 0, err
	}
	if err := insertAuditTx(ctx, tx, adminName, "kick", target, reason, now); err != nil {
		return User{}, 0, err
	}
	if err := tx.Commit(); err != nil {
		return User{}, 0, err
	}
	return target, revoked, nil
}

// AdminBanUser sets ban metadata, revokes all sessions and appends an audit row
// in one transaction. Returns ErrAlreadyBanned without writing an audit row.
func (s *Store) AdminBanUser(ctx context.Context, targetID int64, adminName, reason string, now time.Time) (User, int64, error) {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return User{}, 0, err
	}
	defer func() { _ = tx.Rollback() }()
	target, err := userByIDTx(ctx, tx, targetID)
	if err != nil {
		return User{}, 0, err
	}
	if target.BannedAt.Valid {
		return User{}, 0, ErrAlreadyBanned
	}
	res, err := tx.ExecContext(ctx,
		`UPDATE users SET banned_at = ?, ban_reason = ?, banned_by = ? WHERE id = ? AND banned_at IS NULL`,
		now.Unix(), reason, adminName, targetID)
	if err != nil {
		return User{}, 0, err
	}
	if n, err := res.RowsAffected(); err != nil {
		return User{}, 0, err
	} else if n != 1 {
		return User{}, 0, ErrAlreadyBanned
	}
	del, err := tx.ExecContext(ctx, `DELETE FROM sessions WHERE user_id = ?`, targetID)
	if err != nil {
		return User{}, 0, err
	}
	revoked, err := del.RowsAffected()
	if err != nil {
		return User{}, 0, err
	}
	if err := insertAuditTx(ctx, tx, adminName, "ban", target, reason, now); err != nil {
		return User{}, 0, err
	}
	if err := tx.Commit(); err != nil {
		return User{}, 0, err
	}
	target.BannedAt = sql.NullInt64{Int64: now.Unix(), Valid: true}
	target.BanReason = sql.NullString{String: reason, Valid: true}
	target.BannedBy = sql.NullString{String: adminName, Valid: true}
	return target, revoked, nil
}

// AdminUnbanUser clears ban metadata and appends an audit row. It never creates
// a session and never logs the user in.
func (s *Store) AdminUnbanUser(ctx context.Context, targetID int64, adminName, reason string, now time.Time) (User, error) {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return User{}, err
	}
	defer func() { _ = tx.Rollback() }()
	target, err := userByIDTx(ctx, tx, targetID)
	if err != nil {
		return User{}, err
	}
	if !target.BannedAt.Valid {
		return User{}, ErrNotBanned
	}
	if _, err := tx.ExecContext(ctx,
		`UPDATE users SET banned_at = NULL, ban_reason = NULL, banned_by = NULL WHERE id = ?`, targetID); err != nil {
		return User{}, err
	}
	if err := insertAuditTx(ctx, tx, adminName, "unban", target, reason, now); err != nil {
		return User{}, err
	}
	if err := tx.Commit(); err != nil {
		return User{}, err
	}
	target.BannedAt = sql.NullInt64{}
	target.BanReason = sql.NullString{}
	target.BannedBy = sql.NullString{}
	return target, nil
}

// SetServiceOffline atomically flips the persisted kill-switch to offline,
// deletes every player session, and appends a service-wide audit row. Admin
// sessions are memory-only and intentionally unaffected.
func (s *Store) SetServiceOffline(ctx context.Context, adminName, reason string, now time.Time) (ServiceState, int64, error) {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return ServiceState{}, 0, err
	}
	defer func() { _ = tx.Rollback() }()
	state, err := serviceStateTx(ctx, tx)
	if err != nil {
		return ServiceState{}, 0, err
	}
	if !state.Online {
		return state, 0, ErrAlreadyOffline
	}
	res, err := tx.ExecContext(ctx,
		`UPDATE service_state SET online = 0, offline_since = ?, updated_at = ? WHERE id = 1 AND online = 1`,
		now.Unix(), now.Unix())
	if err != nil {
		return ServiceState{}, 0, err
	}
	if n, err := res.RowsAffected(); err != nil {
		return ServiceState{}, 0, err
	} else if n != 1 {
		return ServiceState{}, 0, ErrAlreadyOffline
	}
	del, err := tx.ExecContext(ctx, `DELETE FROM sessions`)
	if err != nil {
		return ServiceState{}, 0, err
	}
	revoked, err := del.RowsAffected()
	if err != nil {
		return ServiceState{}, 0, err
	}
	if err := insertServiceAuditTx(ctx, tx, adminName, "service_offline", reason, now); err != nil {
		return ServiceState{}, 0, err
	}
	if err := tx.Commit(); err != nil {
		return ServiceState{}, 0, err
	}
	state.Online = false
	state.OfflineSince = sql.NullInt64{Int64: now.Unix(), Valid: true}
	state.UpdatedAt = now.Unix()
	return state, revoked, nil
}

// SetServiceOnline flips the persisted kill-switch back online and appends an
// audit row. It never creates sessions or revives old connections.
func (s *Store) SetServiceOnline(ctx context.Context, adminName, reason string, now time.Time) (ServiceState, error) {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return ServiceState{}, err
	}
	defer func() { _ = tx.Rollback() }()
	state, err := serviceStateTx(ctx, tx)
	if err != nil {
		return ServiceState{}, err
	}
	if state.Online {
		return state, ErrAlreadyOnline
	}
	res, err := tx.ExecContext(ctx,
		`UPDATE service_state SET online = 1, offline_since = NULL, updated_at = ? WHERE id = 1 AND online = 0`, now.Unix())
	if err != nil {
		return ServiceState{}, err
	}
	if n, err := res.RowsAffected(); err != nil {
		return ServiceState{}, err
	} else if n != 1 {
		return ServiceState{}, ErrAlreadyOnline
	}
	if err := insertServiceAuditTx(ctx, tx, adminName, "service_online", reason, now); err != nil {
		return ServiceState{}, err
	}
	if err := tx.Commit(); err != nil {
		return ServiceState{}, err
	}
	state.Online = true
	state.OfflineSince = sql.NullInt64{}
	state.UpdatedAt = now.Unix()
	return state, nil
}

func (s *Store) AdminAudit(ctx context.Context, limit int) ([]AuditRecord, error) {
	rows, err := s.db.QueryContext(ctx,
		`SELECT id, admin_name, action, target_user_id, target_username, reason, created_at
		 FROM admin_audit ORDER BY created_at DESC, id DESC LIMIT ?`, limit)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []AuditRecord
	for rows.Next() {
		var a AuditRecord
		if err := rows.Scan(&a.ID, &a.AdminName, &a.Action, &a.TargetUserID, &a.TargetUsername, &a.Reason, &a.CreatedAt); err != nil {
			return nil, err
		}
		out = append(out, a)
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	return out, nil
}

func (s *Store) Ping(ctx context.Context) error {
	return s.db.PingContext(ctx)
}

func (s *Store) Close() error {
	return s.db.Close()
}
