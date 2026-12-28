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
	ErrNoUser        = errors.New("user not found")
	ErrUsernameTaken = errors.New("username already exists")
	ErrNoSession     = errors.New("session not found or expired")
	ErrAccountBanned = errors.New("account is banned")
	ErrAlreadyBanned = errors.New("account is already banned")
	ErrNotBanned     = errors.New("account is not banned")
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

// AuditRecord is one admin action stored in admin_audit.
type AuditRecord struct {
	ID             int64
	AdminName      string
	Action         string
	TargetUserID   int64
	TargetUsername string
	Reason         string
	CreatedAt      int64
}

const userColumns = `id, username, username_norm, password_hash, created_at, banned_at, ban_reason, banned_by, last_login_at`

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

	// Fresh databases get the full v0.2 schema. Existing v0.1 databases already
	// have the original users table, so ensureUserColumns adds new columns below.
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
		`CREATE TABLE IF NOT EXISTS admin_audit (
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			admin_name TEXT NOT NULL,
			action TEXT NOT NULL CHECK (action IN ('kick', 'ban', 'unban')),
			target_user_id INTEGER NOT NULL,
			target_username TEXT NOT NULL,
			reason TEXT NOT NULL DEFAULT '',
			created_at INTEGER NOT NULL
		)`,
		`CREATE INDEX IF NOT EXISTS idx_admin_audit_created ON admin_audit(created_at DESC, id DESC)`,
	}
	for _, stmt := range statements {
		if _, err := db.Exec(stmt); err != nil {
			return closeOnError(fmt.Errorf("initialize sqlite schema: %w", err))
		}
	}
	if err := ensureUserColumns(db); err != nil {
		return closeOnError(err)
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

func (s *Store) CreateUser(ctx context.Context, username, norm, passwordHash string, now time.Time) (User, error) {
	res, err := s.db.ExecContext(ctx,
		`INSERT INTO users (username, username_norm, password_hash, created_at) VALUES (?, ?, ?, ?)`,
		username, norm, passwordHash, now.Unix())
	if err != nil {
		// Re-query rather than relying on driver-specific error strings/codes.
		var one int
		if qerr := s.db.QueryRowContext(ctx, `SELECT 1 FROM users WHERE username_norm = ?`, norm).Scan(&one); qerr == nil {
			return User{}, ErrUsernameTaken
		}
		return User{}, err
	}
	id, err := res.LastInsertId()
	if err != nil {
		return User{}, err
	}
	return User{ID: id, Username: username, UsernameNorm: norm, PasswordHash: passwordHash, CreatedAt: now.Unix()}, nil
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

// CreateSession is used for freshly registered users. The transaction re-checks
// the ban flag so a concurrent admin ban cannot leave a usable session behind.
func (s *Store) CreateSession(ctx context.Context, tokenHash []byte, userID int64, now, expiresAt time.Time) error {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback() }()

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
	if _, err := tx.ExecContext(ctx, `DELETE FROM sessions WHERE expires_at <= ?`, now.Unix()); err != nil {
		return err
	}
	if _, err := tx.ExecContext(ctx,
		`INSERT INTO sessions (token_hash, user_id, expires_at, created_at) VALUES (?, ?, ?, ?)`,
		tokenHash, userID, expiresAt.Unix(), now.Unix()); err != nil {
		return err
	}
	return tx.Commit()
}

// CreateLoginSession atomically verifies the user is not banned, updates
// last_login_at and inserts the new session. A concurrent ban is serialized by
// SQLite: either the ban wins (this returns ErrAccountBanned) or this commits
// first and the following ban transaction deletes the new session.
func (s *Store) CreateLoginSession(ctx context.Context, tokenHash []byte, userID int64, now, expiresAt time.Time) error {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback() }()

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
