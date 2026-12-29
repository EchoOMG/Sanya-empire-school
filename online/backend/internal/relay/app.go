package relay

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"mime"
	"net"
	"net/http"
	"net/netip"
	"strings"
	"sync"
	"time"

	"github.com/alexedwards/argon2id"
	"github.com/gorilla/websocket"
)

// App owns all relay dependencies and implements http.Handler.
type App struct {
	cfg            Config
	log            *slog.Logger
	store          *Store
	hub            *Hub
	mux            *http.ServeMux
	upgrader       websocket.Upgrader
	trustedProxies []netip.Prefix

	loginIP    *IPLimiter
	registerIP *IPLimiter
	loginGuard *LoginGuard

	hashSem   chan struct{}
	dummyHash string
	argon     *argon2id.Params

	adminLoginIP   *IPLimiter
	adminGuard     *LoginGuard
	adminSessions  *adminSessionStore
	adminHashSem   chan struct{}
	adminDummyHash string

	closeOnce sync.Once
	closeErr  error
}

func NewApp(cfg Config, log *slog.Logger) (*App, error) {
	if err := cfg.Validate(); err != nil {
		return nil, fmt.Errorf("invalid config: %w", err)
	}
	if log == nil {
		log = slog.Default()
	}
	params := &argon2id.Params{
		Memory:      cfg.Argon.Memory,
		Iterations:  cfg.Argon.Iterations,
		Parallelism: cfg.Argon.Parallelism,
		SaltLength:  cfg.Argon.SaltLength,
		KeyLength:   cfg.Argon.KeyLength,
	}
	dummy, err := newDummyHash(params)
	if err != nil {
		return nil, fmt.Errorf("prepare dummy password hash: %w", err)
	}
	adminDummy := ""
	if cfg.AdminEnabled {
		adminParams, _, _, err := argon2id.DecodeHash(cfg.AdminPasswordHash)
		if err != nil {
			return nil, fmt.Errorf("decode admin password hash: %w", err)
		}
		adminDummy, err = newDummyHash(adminParams)
		if err != nil {
			return nil, fmt.Errorf("prepare admin dummy password hash: %w", err)
		}
	}
	store, err := OpenStore(cfg.DBPath)
	if err != nil {
		return nil, err
	}
	trustedProxies, err := parseTrustedProxies(cfg.TrustedProxyCIDRs)
	if err != nil {
		_ = store.Close()
		return nil, fmt.Errorf("invalid trusted proxy configuration: %w", err)
	}

	a := &App{
		cfg:            cfg,
		log:            log,
		store:          store,
		loginIP:        newIPLimiter(cfg.LoginIPBurst, cfg.LoginIPRefill),
		registerIP:     newIPLimiter(cfg.RegisterIPBurst, cfg.RegisterIPRefill),
		loginGuard:     newLoginGuard(cfg.LoginMaxFailures, cfg.LoginLockBase, cfg.LoginLockMax),
		hashSem:        make(chan struct{}, cfg.Argon.Concurrency),
		dummyHash:      dummy,
		argon:          params,
		trustedProxies: trustedProxies,
	}
	if cfg.AdminEnabled {
		a.adminLoginIP = newIPLimiter(cfg.AdminIPBurst, cfg.AdminIPRefill)
		a.adminGuard = newLoginGuard(cfg.AdminMaxFailures, cfg.AdminLockBase, cfg.AdminLockMax)
		a.adminSessions = newAdminSessionStore(cfg.AdminIdleTimeout, cfg.AdminSessionTTL)
		a.adminHashSem = make(chan struct{}, 1)
		a.adminDummyHash = adminDummy
	}
	a.hub = newHub(cfg, log)
	a.upgrader = websocket.Upgrader{
		ReadBufferSize:    4096,
		WriteBufferSize:   4096,
		HandshakeTimeout:  5 * time.Second,
		EnableCompression: false,
		CheckOrigin:       func(r *http.Request) bool { return a.originAllowed(r) },
	}

	a.mux = http.NewServeMux()
	a.mux.HandleFunc("GET /api/healthz", a.handleHealthz)
	a.mux.HandleFunc("GET /healthz", a.handleHealthzPlain)
	a.mux.HandleFunc("GET /api/service/status", a.handleServiceStatus)
	a.mux.HandleFunc("POST /api/auth/register", a.handleRegister)
	a.mux.HandleFunc("POST /api/auth/login", a.handleLogin)
	a.mux.HandleFunc("POST /api/auth/logout", a.handleLogout)
	a.mux.HandleFunc("GET /api/me", a.handleMe)
	a.mux.HandleFunc("GET /ws", a.handleWS)
	a.mux.HandleFunc("/api/admin", a.handleAdmin)
	a.mux.HandleFunc("/api/admin/", a.handleAdmin)
	a.mux.HandleFunc("GET /admin", a.handleAdminUI)
	a.mux.HandleFunc("GET /admin/", a.handleAdminUI)
	return a, nil
}

// Handler returns the root HTTP handler, including security headers and access
// logging middleware.
func (a *App) Handler() http.Handler { return a }

// Close stops all WebSockets, waits for their pumps, then closes SQLite.
func (a *App) Close() error {
	a.closeOnce.Do(func() {
		a.hub.Close()
		a.closeErr = a.store.Close()
	})
	return a.closeErr
}

func (a *App) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	start := time.Now()
	sw := &statusWriter{ResponseWriter: w}
	h := sw.Header()
	h.Set("X-Content-Type-Options", "nosniff")
	h.Set("Referrer-Policy", "no-referrer")
	if strings.HasPrefix(r.URL.Path, "/api/") || r.URL.Path == "/ws" ||
		r.URL.Path == "/admin" || strings.HasPrefix(r.URL.Path, "/admin/") {
		h.Set("Cache-Control", "no-store")
	}
	a.mux.ServeHTTP(sw, r)
	status := sw.status
	if status == 0 {
		status = http.StatusOK
	}
	a.log.Info("http_request",
		"method", r.Method,
		"path", r.URL.Path,
		"status", status,
		"ip", a.clientIP(r),
		"duration_ms", time.Since(start).Milliseconds(),
	)
}

// statusWriter records status codes and preserves http.Hijacker, which
// gorilla/websocket needs for the upgrade. It never logs request bodies.
type statusWriter struct {
	http.ResponseWriter
	status int
	wrote  bool
}

func (w *statusWriter) WriteHeader(code int) {
	if w.wrote {
		return
	}
	w.status = code
	w.wrote = true
	w.ResponseWriter.WriteHeader(code)
}

func (w *statusWriter) Write(p []byte) (int, error) {
	if !w.wrote {
		w.WriteHeader(http.StatusOK)
	}
	return w.ResponseWriter.Write(p)
}

func (w *statusWriter) Hijack() (net.Conn, *bufio.ReadWriter, error) {
	h, ok := w.ResponseWriter.(http.Hijacker)
	if !ok {
		return nil, nil, errors.New("hijacking not supported")
	}
	conn, rw, err := h.Hijack()
	if err == nil {
		w.status = http.StatusSwitchingProtocols
		w.wrote = true
	}
	return conn, rw, err
}

func (w *statusWriter) Unwrap() http.ResponseWriter { return w.ResponseWriter }

type apiError struct {
	status  int
	code    string
	message string
}

func writeAPIError(w http.ResponseWriter, e apiError) {
	writeJSON(w, e.status, struct {
		Error   string `json:"error"`
		Message string `json:"message"`
	}{Error: e.code, Message: e.message})
}

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(v)
}

func errInvalidRequest() *apiError {
	return &apiError{status: http.StatusBadRequest, code: "invalid_request", message: "请求体必须是严格的 JSON 对象"}
}

func requireJSONContentType(r *http.Request) *apiError {
	ct := r.Header.Get("Content-Type")
	mediaType, _, err := mime.ParseMediaType(ct)
	if err != nil || mediaType != "application/json" {
		return &apiError{status: http.StatusUnsupportedMediaType, code: "unsupported_media_type", message: "Content-Type 必须是 application/json"}
	}
	return nil
}

// decodeJSONBody enforces Content-Type, a 1 MiB body cap, known fields only,
// a single JSON value, and strict field types.
func decodeJSONBody(w http.ResponseWriter, r *http.Request, dst any) *apiError {
	if e := requireJSONContentType(r); e != nil {
		return e
	}
	r.Body = http.MaxBytesReader(w, r.Body, maxBodyBytes)
	body, err := io.ReadAll(r.Body)
	if err != nil {
		return decodeError(err)
	}
	trimmed := bytes.TrimSpace(body)
	if len(trimmed) == 0 || trimmed[0] != '{' {
		return errInvalidRequest()
	}
	dec := json.NewDecoder(bytes.NewReader(trimmed))
	dec.DisallowUnknownFields()
	if err := dec.Decode(dst); err != nil {
		return decodeError(err)
	}
	var extra any
	if err := dec.Decode(&extra); err != io.EOF {
		return decodeError(err)
	}
	return nil
}

func decodeError(err error) *apiError {
	var mbe *http.MaxBytesError
	if errors.As(err, &mbe) {
		return &apiError{status: http.StatusRequestEntityTooLarge, code: "payload_too_large", message: "请求体超过 1 MiB 限制"}
	}
	return errInvalidRequest()
}

func (a *App) handleHealthz(w http.ResponseWriter, r *http.Request) {
	ctx, cancel := context.WithTimeout(r.Context(), 2*time.Second)
	defer cancel()
	if err := a.store.Ping(ctx); err != nil {
		a.log.Error("health check failed", "err", err)
		writeJSON(w, http.StatusServiceUnavailable, map[string]string{"status": "unavailable"})
		return
	}
	writeJSON(w, http.StatusOK, map[string]string{"status": "ok"})
}

// handleHealthzPlain mirrors Caddy's lightweight /healthz response and stays
// 200 even while the player-facing kill switch is offline. Caddy serves this
// directly in production; the backend route supports direct/local probes.
func (a *App) handleHealthzPlain(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "text/plain; charset=utf-8")
	w.WriteHeader(http.StatusOK)
	_, _ = io.WriteString(w, "ok")
}

func setRetryAfter(w http.ResponseWriter, seconds int) {
	w.Header().Set("Retry-After", fmt.Sprintf("%d", clampRetry(seconds)))
}
