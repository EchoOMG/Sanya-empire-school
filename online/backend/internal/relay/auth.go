package relay

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"errors"
	"math"
	"net"
	"net/http"
	"net/url"
	"regexp"
	"strings"
	"time"

	"github.com/alexedwards/argon2id"
)

var (
	errHashBusy = errors.New("password hashing capacity exhausted")

	usernameRE = regexp.MustCompile(`^[A-Za-z0-9_]{3,24}$`)
)

func validUsername(s string) bool { return usernameRE.MatchString(s) }

func normalizeUsername(s string) string { return strings.ToLower(s) }

// Passwords are measured in bytes, matching Argon2 input limits and the spec.
func validPassword(s string) bool {
	n := len(s)
	return n >= 8 && n <= 72
}

func newDummyHash(params *argon2id.Params) (string, error) {
	var b [32]byte
	if _, err := rand.Read(b[:]); err != nil {
		return "", err
	}
	return argon2id.CreateHash(base64.RawStdEncoding.EncodeToString(b[:]), params)
}

// newSessionToken returns a 256-bit random token and SHA-256(token) for the DB.
func newSessionToken() (string, [32]byte, error) {
	b := make([]byte, 32)
	var zero [32]byte
	if _, err := rand.Read(b); err != nil {
		return "", zero, err
	}
	token := base64.RawURLEncoding.EncodeToString(b)
	return token, sha256.Sum256([]byte(token)), nil
}

func tokenHashFromValue(value string) ([]byte, bool) {
	b, err := base64.RawURLEncoding.DecodeString(value)
	if err != nil || len(b) != 32 {
		return nil, false
	}
	sum := sha256.Sum256([]byte(value))
	return sum[:], true
}

// withHashSlot bounds concurrent Argon2 allocations. Waiters time out after 5s
// instead of queuing indefinitely.
func (a *App) withHashSlot(ctx context.Context, fn func() error) error {
	timer := time.NewTimer(5 * time.Second)
	defer timer.Stop()
	select {
	case a.hashSem <- struct{}{}:
		defer func() { <-a.hashSem }()
		return fn()
	case <-timer.C:
		return errHashBusy
	case <-ctx.Done():
		return ctx.Err()
	}
}

func (a *App) createPasswordHash(ctx context.Context, password string) (string, error) {
	var hash string
	err := a.withHashSlot(ctx, func() error {
		var err error
		hash, err = argon2id.CreateHash(password, a.argon)
		return err
	})
	return hash, err
}

// HashPassword creates an Argon2id PHC hash with explicit costs. It is exported
// for cmd/adminhash so admin hashes use the exact production parameter shape.
func HashPassword(password string, p ArgonParams) (string, error) {
	return argon2id.CreateHash(password, &argon2id.Params{
		Memory:      p.Memory,
		Iterations:  p.Iterations,
		Parallelism: p.Parallelism,
		SaltLength:  p.SaltLength,
		KeyLength:   p.KeyLength,
	})
}

func (a *App) verifyPassword(ctx context.Context, password, hash string) (bool, error) {
	var match bool
	err := a.withHashSlot(ctx, func() error {
		var err error
		match, err = argon2id.ComparePasswordAndHash(password, hash)
		return err
	})
	return match, err
}

// originAllowed permits requests with no Origin (native Godot/curl clients),
// same-host browser Origins, and explicitly allow-listed Origins. Cross-site
// cookies are additionally blocked by SameSite=Strict and __Host- scoping.
func (a *App) originAllowed(r *http.Request) bool {
	vals := r.Header.Values("Origin")
	if len(vals) == 0 {
		return true
	}
	if len(vals) != 1 {
		return false
	}
	origin, err := normalizeOrigin(vals[0])
	if err != nil {
		return false
	}
	u, err := url.Parse(origin)
	if err != nil {
		return false
	}
	if sameOriginHost(u, r.Host) {
		return true
	}
	for _, allowed := range a.cfg.AllowedOrigins {
		norm, err := normalizeOrigin(allowed)
		if err == nil && origin == norm {
			return true
		}
	}
	return false
}

func sameOriginHost(u *url.URL, requestHost string) bool {
	reqHost, reqPort, err := net.SplitHostPort(requestHost)
	if err != nil {
		reqHost = strings.Trim(requestHost, "[]")
		reqPort = ""
	}
	originHost := strings.ToLower(u.Hostname())
	if originHost == "" || !strings.EqualFold(originHost, reqHost) {
		return false
	}
	originPort := u.Port()
	if originPort == "" {
		if u.Scheme == "https" {
			originPort = "443"
		} else {
			originPort = "80"
		}
	}
	if reqPort == "" {
		if u.Scheme == "https" {
			reqPort = "443"
		} else {
			reqPort = "80"
		}
	}
	return originPort == reqPort
}

func clearOriginError(w http.ResponseWriter) {
	writeAPIError(w, apiError{status: http.StatusForbidden, code: "origin_forbidden", message: "跨源请求被拒绝"})
}

type publicUser struct {
	ID       int64  `json:"id"`
	Username string `json:"username"`
}

type userEnvelope struct {
	User publicUser `json:"user"`
}

func publicUserFrom(u User) publicUser {
	return publicUser{ID: u.ID, Username: u.Username}
}

func (a *App) setSessionCookie(w http.ResponseWriter, token string, expires time.Time) {
	http.SetCookie(w, &http.Cookie{
		Name:     cookieName,
		Value:    token,
		Path:     "/",
		Expires:  expires.UTC(),
		MaxAge:   int(a.cfg.SessionTTL / time.Second),
		HttpOnly: true,
		Secure:   a.cfg.CookieSecure,
		SameSite: http.SameSiteStrictMode,
	})
}

func (a *App) clearSessionCookie(w http.ResponseWriter) {
	http.SetCookie(w, &http.Cookie{
		Name:     cookieName,
		Value:    "",
		Path:     "/",
		Expires:  time.Unix(0, 0).UTC(),
		MaxAge:   -1,
		HttpOnly: true,
		Secure:   a.cfg.CookieSecure,
		SameSite: http.SameSiteStrictMode,
	})
}

func (a *App) authenticate(ctx context.Context, r *http.Request) (User, error) {
	c, err := r.Cookie(cookieName)
	if err != nil {
		return User{}, ErrNoSession
	}
	hash, ok := tokenHashFromValue(c.Value)
	if !ok {
		return User{}, ErrNoSession
	}
	return a.store.SessionUser(ctx, hash, time.Now())
}

type credentialsRequest struct {
	Username string `json:"username"`
	Password string `json:"password"`
}

func (a *App) respondHashError(w http.ResponseWriter, err error) {
	if errors.Is(err, errHashBusy) || errors.Is(err, context.Canceled) || errors.Is(err, context.DeadlineExceeded) {
		w.Header().Set("Retry-After", "2")
		writeAPIError(w, apiError{status: http.StatusServiceUnavailable, code: "busy", message: "密码处理繁忙，请稍后重试"})
		return
	}
	// Never include the password or hash in logs or response bodies.
	a.log.Error("argon2id operation failed", "err", err)
	writeAPIError(w, apiError{status: http.StatusInternalServerError, code: "internal_error", message: "服务内部错误"})
}

func (a *App) handleRegister(w http.ResponseWriter, r *http.Request) {
	if !a.originAllowed(r) {
		clearOriginError(w)
		return
	}
	var req credentialsRequest
	if e := decodeJSONBody(w, r, &req); e != nil {
		writeAPIError(w, *e)
		return
	}
	if !validUsername(req.Username) {
		writeAPIError(w, apiError{status: http.StatusBadRequest, code: "invalid_username", message: "用户名须为 3–24 位字母、数字或下划线"})
		return
	}
	if !validPassword(req.Password) {
		writeAPIError(w, apiError{status: http.StatusBadRequest, code: "invalid_password", message: "密码长度须为 8–72 字节"})
		return
	}

	ip := a.clientIP(r)
	statusCtx, cancelStatus := context.WithTimeout(r.Context(), 2*time.Second)
	st, stErr := a.store.ServiceState(statusCtx)
	cancelStatus()
	if stErr != nil {
		a.log.Error("register service state lookup failed", "err", stErr)
		writeAPIError(w, apiError{status: http.StatusInternalServerError, code: "internal_error", message: "服务内部错误"})
		return
	}
	if !st.Online {
		writeServiceOffline(w)
		return
	}
	if ok, retry := a.registerIP.take(ip, time.Now()); !ok {
		setRetryAfter(w, retry)
		writeAPIError(w, apiError{status: http.StatusTooManyRequests, code: "rate_limited", message: "操作过于频繁，请稍后重试"})
		return
	}

	hash, err := a.createPasswordHash(r.Context(), req.Password)
	if err != nil {
		a.respondHashError(w, err)
		return
	}
	token, tokenHash, err := newSessionToken()
	if err != nil {
		a.log.Error("generate session token failed", "err", err)
		writeAPIError(w, apiError{status: http.StatusInternalServerError, code: "internal_error", message: "服务内部错误"})
		return
	}
	ctx, cancel := context.WithTimeout(r.Context(), 3*time.Second)
	defer cancel()
	now := time.Now()
	expires := now.Add(a.cfg.SessionTTL)
	user, err := a.store.CreateUserAndSession(ctx, req.Username, normalizeUsername(req.Username), hash, tokenHash[:], now, expires, ip)
	switch {
	case errors.Is(err, ErrServiceOffline):
		writeServiceOffline(w)
		return
	case errors.Is(err, ErrUsernameTaken):
		writeAPIError(w, apiError{status: http.StatusConflict, code: "username_taken", message: "用户名已存在"})
		return
	case err != nil:
		a.log.Error("create user session failed", "err", err)
		writeAPIError(w, apiError{status: http.StatusInternalServerError, code: "internal_error", message: "服务内部错误"})
		return
	}
	a.setSessionCookie(w, token, expires)
	writeJSON(w, http.StatusCreated, userEnvelope{User: publicUserFrom(user)})
}

func (a *App) handleLogin(w http.ResponseWriter, r *http.Request) {
	if !a.originAllowed(r) {
		clearOriginError(w)
		return
	}
	var req credentialsRequest
	if e := decodeJSONBody(w, r, &req); e != nil {
		writeAPIError(w, *e)
		return
	}
	if !validUsername(req.Username) || len(req.Password) < 1 || len(req.Password) > 72 {
		writeAPIError(w, apiError{status: http.StatusBadRequest, code: "invalid_request", message: "用户名或密码格式不正确"})
		return
	}
	statusCtx, cancelStatus := context.WithTimeout(r.Context(), 2*time.Second)
	st, stErr := a.store.ServiceState(statusCtx)
	cancelStatus()
	if stErr != nil {
		a.log.Error("login service state lookup failed", "err", stErr)
		writeAPIError(w, apiError{status: http.StatusInternalServerError, code: "internal_error", message: "服务内部错误"})
		return
	}
	if !st.Online {
		writeServiceOffline(w)
		return
	}
	norm := normalizeUsername(req.Username)
	ip := a.clientIP(r)
	if ok, retry := a.loginIP.take(ip, time.Now()); !ok {
		setRetryAfter(w, retry)
		writeAPIError(w, apiError{status: http.StatusTooManyRequests, code: "rate_limited", message: "操作过于频繁，请稍后重试"})
		return
	}
	key := ip + "\x00" + norm
	if remaining := a.loginGuard.Locked(key, time.Now()); remaining > 0 {
		setRetryAfter(w, int(math.Ceil(remaining.Seconds())))
		writeAPIError(w, apiError{status: http.StatusTooManyRequests, code: "login_locked", message: "登录失败次数过多，请稍后重试"})
		return
	}

	readCtx, cancelRead := context.WithTimeout(r.Context(), 3*time.Second)
	user, err := a.store.UserByUsername(readCtx, norm)
	cancelRead()
	found := true
	checkHash := a.dummyHash
	if errors.Is(err, ErrNoUser) {
		found = false
	} else if err != nil {
		a.log.Error("lookup user failed", "err", err)
		writeAPIError(w, apiError{status: http.StatusInternalServerError, code: "internal_error", message: "服务内部错误"})
		return
	} else {
		checkHash = user.PasswordHash
	}

	// Unknown accounts still run Argon2id against a dummy hash so response
	// timing and failure handling do not reveal whether the username exists.
	match, herr := a.verifyPassword(r.Context(), req.Password, checkHash)
	if herr != nil {
		a.respondHashError(w, herr)
		return
	}
	if !found || !match {
		a.loginGuard.Fail(key, time.Now())
		writeAPIError(w, apiError{status: http.StatusUnauthorized, code: "invalid_credentials", message: "用户名或密码错误"})
		return
	}
	if user.BannedAt.Valid {
		// Banned status is only disclosed after the password has been verified,
		// so it cannot be used to enumerate accounts with wrong credentials.
		writeAPIError(w, apiError{status: http.StatusForbidden, code: "account_banned", message: "该账号已被封禁"})
		return
	}
	a.loginGuard.Reset(key)

	token, tokenHash, err := newSessionToken()
	if err != nil {
		a.log.Error("generate session token failed", "err", err)
		writeAPIError(w, apiError{status: http.StatusInternalServerError, code: "internal_error", message: "服务内部错误"})
		return
	}
	dbCtx, cancelDB := context.WithTimeout(r.Context(), 3*time.Second)
	defer cancelDB()
	now := time.Now()
	expires := now.Add(a.cfg.SessionTTL)
	if err := a.store.CreateLoginSession(dbCtx, tokenHash[:], user.ID, now, expires, ip); err != nil {
		if errors.Is(err, ErrServiceOffline) {
			writeServiceOffline(w)
			return
		}
		if errors.Is(err, ErrAccountBanned) {
			writeAPIError(w, apiError{status: http.StatusForbidden, code: "account_banned", message: "该账号已被封禁"})
			return
		}
		a.log.Error("create session failed", "err", err)
		writeAPIError(w, apiError{status: http.StatusInternalServerError, code: "internal_error", message: "服务内部错误"})
		return
	}
	a.setSessionCookie(w, token, expires)
	writeJSON(w, http.StatusOK, userEnvelope{User: publicUserFrom(user)})
}

func (a *App) handleLogout(w http.ResponseWriter, r *http.Request) {
	if !a.originAllowed(r) {
		clearOriginError(w)
		return
	}
	if e := requireJSONContentType(r); e != nil {
		writeAPIError(w, *e)
		return
	}
	if c, err := r.Cookie(cookieName); err == nil {
		if hash, ok := tokenHashFromValue(c.Value); ok {
			ctx, cancel := context.WithTimeout(r.Context(), 3*time.Second)
			err := a.store.DeleteSession(ctx, hash)
			cancel()
			if err != nil {
				a.log.Error("delete session failed", "err", err)
				writeAPIError(w, apiError{status: http.StatusInternalServerError, code: "internal_error", message: "服务内部错误"})
				return
			}
		}
	}
	a.clearSessionCookie(w)
	w.WriteHeader(http.StatusNoContent)
}

func (a *App) handleMe(w http.ResponseWriter, r *http.Request) {
	ctx, cancel := context.WithTimeout(r.Context(), 3*time.Second)
	defer cancel()
	st, err := a.store.ServiceState(ctx)
	if err != nil {
		a.log.Error("me service state lookup failed", "err", err)
		writeAPIError(w, apiError{status: http.StatusInternalServerError, code: "internal_error", message: "服务内部错误"})
		return
	}
	if !st.Online {
		writeServiceOffline(w)
		return
	}
	user, err := a.authenticate(ctx, r)
	if errors.Is(err, ErrNoSession) {
		// If offline happened between the state read and session lookup, report
		// the precise offline 503 rather than a generic 401.
		checkCtx, cancelCheck := context.WithTimeout(r.Context(), 2*time.Second)
		if st2, sErr := a.store.ServiceState(checkCtx); sErr == nil && !st2.Online {
			cancelCheck()
			writeServiceOffline(w)
			return
		}
		cancelCheck()
		writeAPIError(w, apiError{status: http.StatusUnauthorized, code: "unauthorized", message: "未登录或会话已失效"})
		return
	}
	if err != nil {
		a.log.Error("load session failed", "err", err)
		writeAPIError(w, apiError{status: http.StatusInternalServerError, code: "internal_error", message: "服务内部错误"})
		return
	}
	if err := a.store.RecordUserIPIfOnline(ctx, user.ID, a.clientIP(r), IPSourceMe, time.Now()); err != nil {
		if errors.Is(err, ErrServiceOffline) {
			writeServiceOffline(w)
			return
		}
		a.log.Error("record me IP failed", "err", err)
		writeAPIError(w, apiError{status: http.StatusInternalServerError, code: "internal_error", message: "服务内部错误"})
		return
	}
	writeJSON(w, http.StatusOK, userEnvelope{User: publicUserFrom(user)})
}
