package relay

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

type testEnv struct {
	t   *testing.T
	app *App
	srv *httptest.Server
	cfg Config
}

// testConfig keeps Argon2id cheap for unit tests while production defaults
// remain at 64 MiB / t=2 / p=1. Rate limits are raised unless a test overrides.
func testConfig(t *testing.T) Config {
	t.Helper()
	cfg := DefaultConfig()
	cfg.DBPath = filepath.Join(t.TempDir(), "app.db")
	cfg.CookieSecure = true
	cfg.Argon = ArgonParams{
		Memory:      1024,
		Iterations:  1,
		Parallelism: 1,
		SaltLength:  16,
		KeyLength:   32,
		Concurrency: 4,
	}
	cfg.LoginIPBurst = 1000
	cfg.LoginIPRefill = 1000
	cfg.RegisterIPBurst = 1000
	cfg.RegisterIPRefill = 1000
	cfg.WSMaxPerIP = 32
	cfg.WSMaxTotal = 64
	cfg.LoginLockBase = 30 * time.Millisecond
	cfg.LoginLockMax = 120 * time.Millisecond
	return cfg
}

func discardLogger() *slog.Logger {
	return slog.New(slog.NewTextHandler(io.Discard, &slog.HandlerOptions{Level: slog.LevelError}))
}

func newTestEnv(t *testing.T, mutate func(*Config)) *testEnv {
	t.Helper()
	return newTestEnvWithLogger(t, mutate, discardLogger())
}

func newTestEnvWithLogger(t *testing.T, mutate func(*Config), logger *slog.Logger) *testEnv {
	t.Helper()
	cfg := testConfig(t)
	if mutate != nil {
		mutate(&cfg)
	}
	app, err := NewApp(cfg, logger)
	if err != nil {
		t.Fatalf("NewApp: %v", err)
	}
	env := &testEnv{t: t, app: app, srv: httptest.NewServer(app.Handler()), cfg: cfg}
	t.Cleanup(func() {
		if err := app.Close(); err != nil {
			t.Errorf("app.Close: %v", err)
		}
		env.srv.Close()
	})
	return env
}

func rawRequest(t *testing.T, method, url string, body []byte, headers map[string]string) (int, http.Header, []byte) {
	t.Helper()
	var reader io.Reader
	if body != nil {
		reader = bytes.NewReader(body)
	}
	req, err := http.NewRequest(method, url, reader)
	if err != nil {
		t.Fatalf("NewRequest: %v", err)
	}
	for k, v := range headers {
		req.Header.Set(k, v)
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatalf("%s %s: %v", method, url, err)
	}
	defer resp.Body.Close()
	data, err := io.ReadAll(resp.Body)
	if err != nil {
		t.Fatalf("read response: %v", err)
	}
	return resp.StatusCode, resp.Header.Clone(), data
}

func jsonHeaders(cookie string) map[string]string {
	h := map[string]string{"Content-Type": "application/json"}
	if cookie != "" {
		h["Cookie"] = cookie
	}
	return h
}

func postJSON(t *testing.T, url string, payload any, cookie string, extra map[string]string) (int, http.Header, []byte) {
	t.Helper()
	body, err := json.Marshal(payload)
	if err != nil {
		t.Fatalf("marshal payload: %v", err)
	}
	h := jsonHeaders(cookie)
	for k, v := range extra {
		h[k] = v
	}
	return rawRequest(t, http.MethodPost, url, body, h)
}

func cookieFromHeaders(headers http.Header) *http.Cookie {
	resp := &http.Response{Header: headers}
	for _, c := range resp.Cookies() {
		if c.Name == cookieName {
			return c
		}
	}
	return nil
}

func cookieHeaderFrom(headers http.Header) string {
	c := cookieFromHeaders(headers)
	if c == nil {
		return ""
	}
	return c.Name + "=" + c.Value
}

func registerUser(t *testing.T, env *testEnv, username, password string) (cookie string, user publicUser, headers http.Header) {
	t.Helper()
	status, h, body := postJSON(t, env.srv.URL+"/api/auth/register", credentialsRequest{Username: username, Password: password}, "", nil)
	if status != http.StatusCreated {
		t.Fatalf("register %s: status=%d body=%s", username, status, body)
	}
	var envlp userEnvelope
	if err := json.Unmarshal(body, &envlp); err != nil {
		t.Fatalf("decode register response: %v (%s)", err, body)
	}
	cookie = cookieHeaderFrom(h)
	if cookie == "" {
		t.Fatalf("register %s: missing %s cookie", username, cookieName)
	}
	return cookie, envlp.User, h
}

func errorCode(t *testing.T, body []byte) string {
	t.Helper()
	var e struct {
		Error string `json:"error"`
	}
	if err := json.Unmarshal(body, &e); err != nil {
		t.Fatalf("decode error body: %v (%s)", err, body)
	}
	return e.Error
}

func loginUser(t *testing.T, env *testEnv, username, password string) (int, http.Header, []byte) {
	t.Helper()
	return postJSON(t, env.srv.URL+"/api/auth/login", credentialsRequest{Username: username, Password: password}, "", nil)
}

func asMap(t *testing.T, v any) map[string]any {
	t.Helper()
	m, ok := v.(map[string]any)
	if !ok {
		t.Fatalf("expected object, got %T (%v)", v, v)
	}
	return m
}

func asSlice(t *testing.T, v any) []any {
	t.Helper()
	s, ok := v.([]any)
	if !ok {
		t.Fatalf("expected array, got %T (%v)", v, v)
	}
	return s
}

type wsEvent struct {
	msg map[string]any
}

type wsTestClient struct {
	t       *testing.T
	conn    *websocket.Conn
	events  chan wsEvent
	errMu   sync.Mutex
	readErr error
}

func dialWSHeader(env *testEnv, cookie string, headers http.Header) (*websocket.Conn, int, []byte, error) {
	wsURL := "ws" + strings.TrimPrefix(env.srv.URL, "http") + "/ws"
	h := http.Header{}
	for k, vals := range headers {
		for _, v := range vals {
			h.Add(k, v)
		}
	}
	if cookie != "" {
		h.Set("Cookie", cookie)
	}
	dialer := websocket.Dialer{HandshakeTimeout: 3 * time.Second}
	conn, resp, err := dialer.Dial(wsURL, h)
	if err != nil {
		if resp != nil {
			defer resp.Body.Close()
			data, _ := io.ReadAll(resp.Body)
			return nil, resp.StatusCode, data, err
		}
		return nil, 0, nil, err
	}
	return conn, http.StatusSwitchingProtocols, nil, nil
}

func newWSHelper(t *testing.T, conn *websocket.Conn) *wsTestClient {
	t.Helper()
	c := &wsTestClient{t: t, conn: conn, events: make(chan wsEvent, 512)}
	t.Cleanup(func() { _ = conn.Close() })
	go func() {
		defer close(c.events)
		for {
			mt, data, err := conn.ReadMessage()
			if err != nil {
				c.errMu.Lock()
				c.readErr = err
				c.errMu.Unlock()
				return
			}
			if mt != websocket.TextMessage {
				c.errMu.Lock()
				c.readErr = fmt.Errorf("unexpected frame type %d", mt)
				c.errMu.Unlock()
				return
			}
			var msg map[string]any
			if err := json.Unmarshal(data, &msg); err != nil {
				c.errMu.Lock()
				c.readErr = fmt.Errorf("server sent non-JSON data: %w", err)
				c.errMu.Unlock()
				return
			}
			c.events <- wsEvent{msg: msg}
		}
	}()
	return c
}

func mustDialWSHeader(t *testing.T, env *testEnv, cookie string, headers http.Header) (*wsTestClient, map[string]any) {
	t.Helper()
	conn, status, body, err := dialWSHeader(env, cookie, headers)
	if err != nil {
		t.Fatalf("websocket dial failed: status=%d body=%s err=%v", status, body, err)
	}
	c := newWSHelper(t, conn)
	welcome := c.expectType("welcome", 2*time.Second)
	return c, welcome
}

func mustDialWS(t *testing.T, env *testEnv, cookie, origin string) (*wsTestClient, map[string]any) {
	t.Helper()
	h := http.Header{}
	if origin != "" {
		h.Set("Origin", origin)
	}
	return mustDialWSHeader(t, env, cookie, h)
}

func (c *wsTestClient) next(timeout time.Duration) (wsEvent, bool) {
	select {
	case ev, ok := <-c.events:
		return ev, ok
	case <-time.After(timeout):
		return wsEvent{}, false
	}
}

func (c *wsTestClient) expectType(typ string, timeout time.Duration) map[string]any {
	c.t.Helper()
	ev, ok := c.next(timeout)
	if !ok {
		c.t.Fatalf("timed out waiting for message type %q", typ)
	}
	got, _ := ev.msg["type"].(string)
	if got != typ {
		c.t.Fatalf("expected message type %q, got %v", typ, ev.msg)
	}
	return ev.msg
}

func (c *wsTestClient) waitForType(typ string, timeout time.Duration) map[string]any {
	c.t.Helper()
	deadline := time.Now().Add(timeout)
	for {
		rem := time.Until(deadline)
		if rem <= 0 {
			c.t.Fatalf("timed out waiting for message type %q", typ)
		}
		ev, ok := c.next(rem)
		if !ok {
			c.t.Fatalf("timed out waiting for message type %q", typ)
		}
		if got, _ := ev.msg["type"].(string); got == typ {
			return ev.msg
		}
	}
}

func (c *wsTestClient) expectNone(d time.Duration) {
	c.t.Helper()
	select {
	case ev, ok := <-c.events:
		if !ok {
			c.t.Fatalf("connection closed while expecting no message (readErr=%v)", c.lastReadErr())
		}
		c.t.Fatalf("unexpected message received: %v", ev.msg)
	case <-time.After(d):
	}
}

func (c *wsTestClient) lastReadErr() error {
	c.errMu.Lock()
	defer c.errMu.Unlock()
	return c.readErr
}

func (c *wsTestClient) sendRaw(payload []byte) {
	c.t.Helper()
	_ = c.conn.SetWriteDeadline(time.Now().Add(2 * time.Second))
	if err := c.conn.WriteMessage(websocket.TextMessage, payload); err != nil {
		c.t.Fatalf("websocket write: %v", err)
	}
}

func (c *wsTestClient) send(v any) {
	c.t.Helper()
	b, err := json.Marshal(v)
	if err != nil {
		c.t.Fatalf("marshal websocket message: %v", err)
	}
	c.sendRaw(b)
}

func (c *wsTestClient) close() {
	_ = c.conn.Close()
}

func numberEq(t *testing.T, got any, want float64) {
	t.Helper()
	n, ok := got.(float64)
	if !ok || n != want {
		t.Fatalf("number mismatch: got %v (%T), want %v", got, got, want)
	}
}
