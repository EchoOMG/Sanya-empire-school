package relay

import (
	"context"
	"crypto/sha256"
	"crypto/subtle"
	"errors"
	"math"
	"net/http"
	"regexp"
	"strings"
	"sync"
	"time"

	"github.com/alexedwards/argon2id"
)

const (
	adminHeaderName  = "X-Requested-With"
	adminHeaderValue = "sanya-admin"
)

var adminUsernameRE = regexp.MustCompile(`^[A-Za-z0-9_.-]{1,64}$`)

func validAdminUsername(s string) bool { return adminUsernameRE.MatchString(s) }

func validateAdminPasswordHash(hash string) error {
	if strings.ContainsAny(hash, "\r\n\x00") {
		return errors.New("hash must be a single line without NUL bytes")
	}
	if !strings.HasPrefix(hash, "$argon2id$") {
		return errors.New("hash must be an Argon2id PHC string")
	}
	params, _, _, err := argon2id.DecodeHash(hash)
	if err != nil {
		return errors.New("hash is not a valid Argon2id PHC string")
	}
	if params.Parallelism == 0 || params.Iterations == 0 ||
		params.Memory < 8*uint32(params.Parallelism) || params.Memory > 256*1024 ||
		params.Iterations > 10 || params.Parallelism > 8 ||
		params.SaltLength < 8 || params.KeyLength < 16 {
		return errors.New("hash parameters outside supported bounds")
	}
	return nil
}

// adminSession is held only in memory, keyed by SHA-256(token). Restarting the
// relay requires administrators to log in again.
type adminSession struct {
	Username          string
	CreatedAt         time.Time
	LastSeen          time.Time
	IdleExpiresAt     time.Time
	AbsoluteExpiresAt time.Time
}

type adminSessionStore struct {
	mu          sync.Mutex
	sessions    map[[32]byte]*adminSession
	idleTTL     time.Duration
	absTTL      time.Duration
	maxSessions int
}

func newAdminSessionStore(idleTTL, absTTL time.Duration) *adminSessionStore {
	return &adminSessionStore{
		sessions:    make(map[[32]byte]*adminSession),
		idleTTL:     idleTTL,
		absTTL:      absTTL,
		maxSessions: 64,
	}
}

func (s *adminSessionStore) pruneLocked(now time.Time) {
	for k, sess := range s.sessions {
		if !now.Before(sess.IdleExpiresAt) || !now.Before(sess.AbsoluteExpiresAt) {
			delete(s.sessions, k)
		}
	}
}

func (s *adminSessionStore) create(username string, now time.Time) (string, adminSession, error) {
	token, hash, err := newSessionToken()
	if err != nil {
		return "", adminSession{}, err
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	s.pruneLocked(now)
	if len(s.sessions) >= s.maxSessions {
		var oldestKey [32]byte
		var oldest time.Time
		first := true
		for k, sess := range s.sessions {
			if first || sess.CreatedAt.Before(oldest) {
				oldestKey, oldest, first = k, sess.CreatedAt, false
			}
		}
		if !first {
			delete(s.sessions, oldestKey)
		}
	}
	abs := now.Add(s.absTTL)
	idle := now.Add(s.idleTTL)
	if idle.After(abs) {
		idle = abs
	}
	sess := &adminSession{
		Username:          username,
		CreatedAt:         now,
		LastSeen:          now,
		IdleExpiresAt:     idle,
		AbsoluteExpiresAt: abs,
	}
	s.sessions[hash] = sess
	return token, *sess, nil
}

// authenticate checks idle and absolute deadlines and extends the idle window
// on every valid use, capped by the absolute deadline.
func (s *adminSessionStore) authenticate(token string, now time.Time) (adminSession, bool) {
	if _, ok := tokenHashFromValue(token); !ok {
		return adminSession{}, false
	}
	hash := sha256.Sum256([]byte(token))
	s.mu.Lock()
	defer s.mu.Unlock()
	sess, ok := s.sessions[hash]
	if !ok {
		return adminSession{}, false
	}
	if !now.Before(sess.IdleExpiresAt) || !now.Before(sess.AbsoluteExpiresAt) {
		delete(s.sessions, hash)
		return adminSession{}, false
	}
	if now.After(sess.LastSeen) {
		sess.LastSeen = now
	}
	idle := now.Add(s.idleTTL)
	if idle.After(sess.AbsoluteExpiresAt) {
		idle = sess.AbsoluteExpiresAt
	}
	sess.IdleExpiresAt = idle
	return *sess, true
}

func (s *adminSessionStore) delete(token string) {
	if _, ok := tokenHashFromValue(token); !ok {
		return
	}
	hash := sha256.Sum256([]byte(token))
	s.mu.Lock()
	delete(s.sessions, hash)
	s.mu.Unlock()
}

func (a *App) withAdminHashSlot(ctx context.Context, fn func() error) error {
	timer := time.NewTimer(5 * time.Second)
	defer timer.Stop()
	select {
	case a.adminHashSem <- struct{}{}:
		defer func() { <-a.adminHashSem }()
		return fn()
	case <-timer.C:
		return errHashBusy
	case <-ctx.Done():
		return ctx.Err()
	}
}

func (a *App) verifyAdminPassword(ctx context.Context, password, hash string) (bool, error) {
	var match bool
	err := a.withAdminHashSlot(ctx, func() error {
		var err error
		match, err = argon2id.ComparePasswordAndHash(password, hash)
		return err
	})
	return match, err
}

// setAdminCookie uses __Host-sidadmin, which requires Path=/, Secure and no
// Domain. Secure is always true for the admin cookie (even if COOKIE_SECURE
// was relaxed for local player testing).
func (a *App) setAdminCookie(w http.ResponseWriter, token string, sess adminSession) {
	maxAge := int(a.cfg.AdminSessionTTL / time.Second)
	if maxAge < 1 {
		maxAge = 1
	}
	http.SetCookie(w, &http.Cookie{
		Name:     adminCookieName,
		Value:    token,
		Path:     "/",
		Expires:  sess.AbsoluteExpiresAt.UTC(),
		MaxAge:   maxAge,
		HttpOnly: true,
		Secure:   true,
		SameSite: http.SameSiteStrictMode,
	})
}

func (a *App) clearAdminCookie(w http.ResponseWriter) {
	http.SetCookie(w, &http.Cookie{
		Name:     adminCookieName,
		Value:    "",
		Path:     "/",
		Expires:  time.Unix(0, 0).UTC(),
		MaxAge:   -1,
		HttpOnly: true,
		Secure:   true,
		SameSite: http.SameSiteStrictMode,
	})
}

func (a *App) currentAdmin(r *http.Request) (adminSession, bool) {
	if !a.cfg.AdminEnabled || a.adminSessions == nil {
		return adminSession{}, false
	}
	c, err := r.Cookie(adminCookieName)
	if err != nil || c.Value == "" {
		return adminSession{}, false
	}
	return a.adminSessions.authenticate(c.Value, time.Now())
}

type adminPublic struct {
	Username string `json:"username"`
}

type adminSessionResponse struct {
	Admin         adminPublic `json:"admin"`
	ExpiresAt     string      `json:"expiresAt"`
	IdleExpiresAt string      `json:"idleExpiresAt"`
}

func adminSessionResponseFrom(sess adminSession) adminSessionResponse {
	return adminSessionResponse{
		Admin:         adminPublic{Username: sess.Username},
		ExpiresAt:     sess.AbsoluteExpiresAt.UTC().Format(time.RFC3339),
		IdleExpiresAt: sess.IdleExpiresAt.UTC().Format(time.RFC3339),
	}
}

func (a *App) writeAdminAuth(w http.ResponseWriter) {
	writeAPIError(w, apiError{status: http.StatusUnauthorized, code: "admin_unauthorized", message: "管理员未登录或会话已失效"})
}

func (a *App) respondAdminHashError(w http.ResponseWriter, err error) {
	if errors.Is(err, errHashBusy) || errors.Is(err, context.Canceled) || errors.Is(err, context.DeadlineExceeded) {
		w.Header().Set("Retry-After", "2")
		writeAPIError(w, apiError{status: http.StatusServiceUnavailable, code: "busy", message: "管理员认证繁忙，请稍后重试"})
		return
	}
	a.log.Error("admin argon2id operation failed", "err", err)
	writeAPIError(w, apiError{status: http.StatusInternalServerError, code: "internal_error", message: "服务内部错误"})
}

func (a *App) handleAdminLogin(w http.ResponseWriter, r *http.Request) {
	if !a.originAllowed(r) {
		clearOriginError(w)
		return
	}
	var req credentialsRequest
	if e := decodeJSONBody(w, r, &req); e != nil {
		writeAPIError(w, *e)
		return
	}
	if len(req.Username) == 0 || len(req.Username) > 128 || len(req.Password) == 0 || len(req.Password) > 256 {
		writeAPIError(w, apiError{status: http.StatusBadRequest, code: "invalid_request", message: "请输入管理员用户名和密码"})
		return
	}

	ip := a.clientIP(r)
	if ok, retry := a.adminLoginIP.take(ip, time.Now()); !ok {
		setRetryAfter(w, retry)
		writeAPIError(w, apiError{status: http.StatusTooManyRequests, code: "admin_rate_limited", message: "管理员登录尝试过于频繁，请稍后重试"})
		return
	}
	key := ip + "\x00" + strings.ToLower(req.Username)
	if remaining := a.adminGuard.Locked(key, time.Now()); remaining > 0 {
		setRetryAfter(w, int(math.Ceil(remaining.Seconds())))
		writeAPIError(w, apiError{status: http.StatusTooManyRequests, code: "admin_locked", message: "管理员登录失败次数过多，请稍后重试"})
		return
	}

	nameMatch := subtle.ConstantTimeCompare([]byte(req.Username), []byte(a.cfg.AdminUsername)) == 1
	checkHash := a.adminDummyHash
	if nameMatch {
		checkHash = a.cfg.AdminPasswordHash
	}
	match, herr := a.verifyAdminPassword(r.Context(), req.Password, checkHash)
	if herr != nil {
		a.respondAdminHashError(w, herr)
		return
	}
	if !nameMatch || !match {
		a.adminGuard.Fail(key, time.Now())
		writeAPIError(w, apiError{status: http.StatusUnauthorized, code: "invalid_admin_credentials", message: "管理员用户名或密码错误"})
		return
	}
	a.adminGuard.Reset(key)

	token, sess, err := a.adminSessions.create(a.cfg.AdminUsername, time.Now())
	if err != nil {
		a.log.Error("create admin session failed", "err", err)
		writeAPIError(w, apiError{status: http.StatusInternalServerError, code: "internal_error", message: "服务内部错误"})
		return
	}
	a.setAdminCookie(w, token, sess)
	resp := adminSessionResponseFrom(sess)
	writeJSON(w, http.StatusOK, struct {
		OK            bool        `json:"ok"`
		Admin         adminPublic `json:"admin"`
		ExpiresAt     string      `json:"expiresAt"`
		IdleExpiresAt string      `json:"idleExpiresAt"`
	}{OK: true, Admin: resp.Admin, ExpiresAt: resp.ExpiresAt, IdleExpiresAt: resp.IdleExpiresAt})
}

func (a *App) handleAdminMe(w http.ResponseWriter, sess adminSession) {
	writeJSON(w, http.StatusOK, adminSessionResponseFrom(sess))
}

func (a *App) handleAdminLogout(w http.ResponseWriter, r *http.Request) {
	if c, err := r.Cookie(adminCookieName); err == nil {
		a.adminSessions.delete(c.Value)
	}
	a.clearAdminCookie(w)
	w.WriteHeader(http.StatusNoContent)
}
