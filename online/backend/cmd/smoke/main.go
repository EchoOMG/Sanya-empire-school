// Command smoke launches the built Windows relay binary on a random loopback
// port and drives a real HTTP + WebSocket session against the child process.
// It is a development verification tool, not part of the deployed binary.
package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/gorilla/websocket"
)

const smokeAlphabet = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"

type httpResult struct {
	status  int
	cookies []*http.Cookie
	body    []byte
}

func freePort() (int, error) {
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		return 0, err
	}
	defer ln.Close()
	return ln.Addr().(*net.TCPAddr).Port, nil
}

func errorCode(body []byte) string {
	var e struct {
		Error string `json:"error"`
	}
	_ = json.Unmarshal(body, &e)
	return e.Error
}

func cookieMap(cookies []*http.Cookie) map[string]*http.Cookie {
	out := make(map[string]*http.Cookie, len(cookies))
	for _, c := range cookies {
		out[c.Name] = c
	}
	return out
}

func call(base, method, path string, payload any, cookie string) (httpResult, error) {
	var body io.Reader
	if payload != nil {
		b, err := json.Marshal(payload)
		if err != nil {
			return httpResult{}, err
		}
		body = bytes.NewReader(b)
	}
	req, err := http.NewRequest(method, base+path, body)
	if err != nil {
		return httpResult{}, err
	}
	req.Header.Set("Origin", base)
	if payload != nil || method == http.MethodPost {
		req.Header.Set("Content-Type", "application/json")
	}
	if cookie != "" {
		req.Header.Set("Cookie", cookie)
	}
	client := &http.Client{Timeout: 15 * time.Second}
	resp, err := client.Do(req)
	if err != nil {
		return httpResult{}, err
	}
	defer resp.Body.Close()
	data, err := io.ReadAll(resp.Body)
	if err != nil {
		return httpResult{}, err
	}
	return httpResult{status: resp.StatusCode, cookies: resp.Cookies(), body: data}, nil
}

func userFrom(body []byte) string {
	var env struct {
		User struct {
			Username string `json:"username"`
		} `json:"user"`
	}
	_ = json.Unmarshal(body, &env)
	return env.User.Username
}

type wsStream struct {
	conn *websocket.Conn
	msgs chan map[string]any
	errc chan error
}

func newWSStream(conn *websocket.Conn) *wsStream {
	s := &wsStream{conn: conn, msgs: make(chan map[string]any, 64), errc: make(chan error, 1)}
	go func() {
		for {
			mt, data, err := conn.ReadMessage()
			if err != nil {
				s.errc <- err
				close(s.msgs)
				return
			}
			if mt != websocket.TextMessage {
				s.errc <- fmt.Errorf("unexpected websocket frame type %d", mt)
				close(s.msgs)
				return
			}
			var m map[string]any
			if err := json.Unmarshal(data, &m); err != nil {
				s.errc <- err
				close(s.msgs)
				return
			}
			s.msgs <- m
		}
	}()
	return s
}

func (s *wsStream) send(v any) error {
	b, err := json.Marshal(v)
	if err != nil {
		return err
	}
	_ = s.conn.SetWriteDeadline(time.Now().Add(3 * time.Second))
	return s.conn.WriteMessage(websocket.TextMessage, b)
}

func (s *wsStream) expect(typ string, timeout time.Duration) (map[string]any, error) {
	select {
	case m, ok := <-s.msgs:
		if !ok {
			return nil, fmt.Errorf("websocket closed while waiting for %q: %v", typ, <-s.errc)
		}
		if m["type"] != typ {
			return nil, fmt.Errorf("expected %q, got %v", typ, m)
		}
		return m, nil
	case <-time.After(timeout):
		return nil, fmt.Errorf("timeout waiting for websocket %q", typ)
	}
}

func (s *wsStream) expectNone(d time.Duration) error {
	select {
	case m, ok := <-s.msgs:
		if !ok {
			return errors.New("websocket closed while expecting no message")
		}
		return fmt.Errorf("unexpected websocket message: %v", m)
	case <-time.After(d):
		return nil
	}
}

func (s *wsStream) close() { _ = s.conn.Close() }

func dialWS(base, cookie string) (*wsStream, map[string]any, error) {
	url := "ws" + strings.TrimPrefix(base, "http") + "/ws"
	h := http.Header{"Cookie": {cookie}, "Origin": {base}}
	conn, resp, err := websocket.DefaultDialer.Dial(url, h)
	if err != nil {
		if resp != nil {
			defer resp.Body.Close()
			data, _ := io.ReadAll(resp.Body)
			return nil, nil, fmt.Errorf("ws handshake status=%d body=%s err=%w", resp.StatusCode, data, err)
		}
		return nil, nil, err
	}
	s := newWSStream(conn)
	welcome, err := s.expect("welcome", 3*time.Second)
	if err != nil {
		s.close()
		return nil, nil, err
	}
	return s, welcome, nil
}

func userID(welcome map[string]any) int64 {
	n, _ := welcome["userId"].(float64)
	return int64(n)
}

func verify(checks *int, ok bool, format string, args ...any) error {
	if !ok {
		return fmt.Errorf(format, args...)
	}
	*checks++
	return nil
}

func run(base string) (int, error) {
	checks := 0
	passwordA := "SmokePass_Alice_123"
	passwordB := "SmokePass_Bob_456"

	var r httpResult
	var err error

	r, err = call(base, http.MethodGet, "/api/healthz", nil, "")
	if err != nil {
		return checks, err
	}
	if err := verify(&checks, r.status == 200 && bytes.Contains(r.body, []byte(`"status":"ok"`)), "healthz status=%d body=%s", r.status, r.body); err != nil {
		return checks, err
	}
	fmt.Printf("[ok] healthz 200 ok\n")

	// Account lifecycle: register, duplicate, /me, logout, wrong login, login.
	r, err = call(base, http.MethodPost, "/api/auth/register", map[string]string{"username": "Smoke_Alice", "password": passwordA}, "")
	if err != nil {
		return checks, err
	}
	var aliceCookie string
	var cookieOK bool
	if c := cookieMap(r.cookies)["__Host-sid"]; c != nil {
		cookieOK = c.Secure && c.HttpOnly && c.SameSite == http.SameSiteStrictMode && c.Path == "/" && c.Domain == "" && c.MaxAge == 604800 && len(c.Value) == 43
		aliceCookie = "__Host-sid=" + c.Value
	}
	if err := verify(&checks, r.status == 201 && userFrom(r.body) == "Smoke_Alice" && cookieOK, "register alice: status=%d body=%s", r.status, r.body); err != nil {
		return checks, err
	}
	fmt.Printf("[ok] register 201 + __Host-sid Secure/HttpOnly/Strict cookie\n")

	r, err = call(base, http.MethodPost, "/api/auth/register", map[string]string{"username": "smoke_alice", "password": "AnotherPass_123"}, "")
	if err != nil {
		return checks, err
	}
	if err := verify(&checks, r.status == 409 && errorCode(r.body) == "username_taken", "duplicate register: status=%d body=%s", r.status, r.body); err != nil {
		return checks, err
	}
	fmt.Printf("[ok] duplicate username (case-insensitive) 409\n")

	r, err = call(base, http.MethodGet, "/api/me", nil, "")
	if err != nil {
		return checks, err
	}
	if err := verify(&checks, r.status == 401 && errorCode(r.body) == "unauthorized", "me anonymous: status=%d body=%s", r.status, r.body); err != nil {
		return checks, err
	}
	r, err = call(base, http.MethodGet, "/api/me", nil, aliceCookie)
	if err != nil {
		return checks, err
	}
	if err := verify(&checks, r.status == 200 && userFrom(r.body) == "Smoke_Alice", "me alice: status=%d body=%s", r.status, r.body); err != nil {
		return checks, err
	}
	fmt.Printf("[ok] /api/me anonymous 401, authenticated 200\n")

	r, err = call(base, http.MethodPost, "/api/auth/logout", nil, aliceCookie)
	if err != nil {
		return checks, err
	}
	cleared := cookieMap(r.cookies)["__Host-sid"]
	if err := verify(&checks, r.status == 204 && cleared != nil && cleared.MaxAge < 0, "logout: status=%d cookies=%v", r.status, r.cookies); err != nil {
		return checks, err
	}
	r, err = call(base, http.MethodGet, "/api/me", nil, aliceCookie)
	if err != nil {
		return checks, err
	}
	if err := verify(&checks, r.status == 401, "old session after logout: status=%d", r.status); err != nil {
		return checks, err
	}
	fmt.Printf("[ok] logout 204 + cookie cleared, old session rejected\n")

	r, err = call(base, http.MethodPost, "/api/auth/login", map[string]string{"username": "smoke_alice", "password": "definitely-wrong"}, "")
	if err != nil {
		return checks, err
	}
	if err := verify(&checks, r.status == 401 && errorCode(r.body) == "invalid_credentials", "wrong login: status=%d body=%s", r.status, r.body); err != nil {
		return checks, err
	}
	r, err = call(base, http.MethodPost, "/api/auth/login", map[string]string{"username": "smoke_alice", "password": passwordA}, "")
	if err != nil {
		return checks, err
	}
	c := cookieMap(r.cookies)["__Host-sid"]
	if c != nil {
		aliceCookie = "__Host-sid=" + c.Value
	}
	if err := verify(&checks, r.status == 200 && c != nil && userFrom(r.body) == "Smoke_Alice", "login: status=%d body=%s", r.status, r.body); err != nil {
		return checks, err
	}
	fmt.Printf("[ok] wrong password 401, case-insensitive login 200\n")

	r, err = call(base, http.MethodPost, "/api/auth/register", map[string]string{"username": "Smoke_Bob", "password": passwordB}, "")
	if err != nil {
		return checks, err
	}
	cb := cookieMap(r.cookies)["__Host-sid"]
	if cb == nil {
		return checks, fmt.Errorf("register bob missing cookie: %s", r.body)
	}
	bobCookie := "__Host-sid=" + cb.Value
	if err := verify(&checks, r.status == 201 && userFrom(r.body) == "Smoke_Bob", "register bob: status=%d body=%s", r.status, r.body); err != nil {
		return checks, err
	}

	// WebSocket room flow with two real clients.
	a, welcomeA, err := dialWS(base, aliceCookie)
	if err != nil {
		return checks, err
	}
	defer a.close()
	b, welcomeB, err := dialWS(base, bobCookie)
	if err != nil {
		return checks, err
	}
	defer b.close()
	if err := verify(&checks, welcomeA["protocol"] == float64(1) && welcomeA["username"] == "Smoke_Alice" && welcomeB["protocol"] == float64(1) && welcomeB["username"] == "Smoke_Bob", "welcome payloads: %v / %v", welcomeA, welcomeB); err != nil {
		return checks, err
	}
	fmt.Printf("[ok] WebSocket welcome (protocol 1) for both clients\n")

	if err := a.send(map[string]any{"type": "create_room"}); err != nil {
		return checks, err
	}
	created, err := a.expect("room_created", 3*time.Second)
	if err != nil {
		return checks, err
	}
	code, _ := created["roomCode"].(string)
	validCode := len(code) == 6
	for i := 0; i < len(code); i++ {
		if strings.IndexByte(smokeAlphabet, code[i]) < 0 {
			validCode = false
		}
	}
	if err := verify(&checks, validCode, "invalid room code: %q", code); err != nil {
		return checks, err
	}
	fmt.Printf("[ok] create_room -> %s\n", code)

	if err := b.send(map[string]any{"type": "join_room", "roomCode": code}); err != nil {
		return checks, err
	}
	joinedB, err := b.expect("room_joined", 3*time.Second)
	if err != nil {
		return checks, err
	}
	membersB, _ := joinedB["members"].([]any)
	pj, err := a.expect("peer_joined", 3*time.Second)
	if err != nil {
		return checks, err
	}
	peerMember, _ := pj["member"].(map[string]any)
	if err := verify(&checks, joinedB["roomCode"] == code && len(membersB) == 2 && peerMember["username"] == "Smoke_Bob" && peerMember["userId"] == welcomeB["userId"], "join/peer_joined: joined=%v peer=%v", joinedB, pj); err != nil {
		return checks, err
	}
	fmt.Printf("[ok] join_room -> room_joined(2 members) + peer_joined\n")

	if err := a.send(map[string]any{"type": "state", "seq": 1, "pos": []float64{1, 2, 3}, "yaw": 90, "anim": "walk"}); err != nil {
		return checks, err
	}
	st, err := b.expect("state", 3*time.Second)
	if err != nil {
		return checks, err
	}
	pos, _ := st["pos"].([]any)
	stateOK := st["from"] == welcomeA["userId"] && st["name"] == "Smoke_Alice" && st["seq"] == float64(1) &&
		len(pos) == 3 && pos[0] == float64(1) && pos[1] == float64(2) && pos[2] == float64(3) &&
		st["yaw"] == float64(90) && st["anim"] == "walk"
	if err := verify(&checks, stateOK, "relayed state mismatch: %v", st); err != nil {
		return checks, err
	}
	if err := a.expectNone(180 * time.Millisecond); err != nil {
		return checks, fmt.Errorf("sender echo check: %w", err)
	}
	fmt.Printf("[ok] state relay to peer (from/name/seq/pos/yaw/anim), no sender echo\n")

	if err := b.send(map[string]any{"type": "leave_room"}); err != nil {
		return checks, err
	}
	left, err := a.expect("peer_left", 3*time.Second)
	if err != nil {
		return checks, err
	}
	if err := verify(&checks, left["userId"] == welcomeB["userId"], "peer_left mismatch: %v", left); err != nil {
		return checks, err
	}
	if err := b.send(map[string]any{"type": "ping"}); err != nil {
		return checks, err
	}
	pong, err := b.expect("pong", 3*time.Second)
	if err != nil {
		return checks, err
	}
	if err := verify(&checks, pong["type"] == "pong", "pong mismatch: %v", pong); err != nil {
		return checks, err
	}
	fmt.Printf("[ok] leave_room -> peer_left, application ping -> pong\n")

	// Close both; the empty room must be destroyed. Reconnect Bob and probe.
	b.close()
	a.close()
	time.Sleep(350 * time.Millisecond)
	b2, _, err := dialWS(base, bobCookie)
	if err != nil {
		return checks, err
	}
	defer b2.close()
	if err := b2.send(map[string]any{"type": "join_room", "roomCode": code}); err != nil {
		return checks, err
	}
	gone, err := b2.expect("error", 3*time.Second)
	if err != nil {
		return checks, err
	}
	if err := verify(&checks, gone["code"] == "room_not_found", "empty-room cleanup error=%v", gone); err != nil {
		return checks, err
	}
	fmt.Printf("[ok] disconnect -> empty room destroyed (reconnect join => room_not_found)\n")
	return checks, nil
}

func main() {
	os.Exit(smokeMain())
}

func smokeMain() int {
	binary := flag.String("binary", "dist/sanya-relay-windows-amd64.exe", "relay binary to launch")
	flag.Parse()
	absBinary, err := filepath.Abs(*binary)
	if err != nil {
		fmt.Fprintln(os.Stderr, "smoke:", err)
		return 1
	}
	port, err := freePort()
	if err != nil {
		fmt.Fprintln(os.Stderr, "smoke: free port:", err)
		return 1
	}
	tmp, err := os.MkdirTemp("", "sanya-relay-smoke-*")
	if err != nil {
		fmt.Fprintln(os.Stderr, "smoke: temp dir:", err)
		return 1
	}
	defer os.RemoveAll(tmp)

	cmd := exec.Command(absBinary)
	cmd.Env = append(os.Environ(),
		"LISTEN_ADDR=127.0.0.1:"+strconv.Itoa(port),
		"DB_PATH="+filepath.Join(tmp, "app.db"),
		"COOKIE_SECURE=true",
	)
	var output bytes.Buffer
	cmd.Stdout = &output
	cmd.Stderr = &output
	if err := cmd.Start(); err != nil {
		fmt.Fprintln(os.Stderr, "smoke: start server:", err)
		return 1
	}
	waitCh := make(chan error, 1)
	go func() { waitCh <- cmd.Wait() }()
	waited := false
	var waitErr error
	stop := func() error {
		if waited {
			return waitErr
		}
		if runtime.GOOS == "windows" {
			_ = cmd.Process.Kill()
		} else {
			_ = cmd.Process.Signal(syscall.SIGTERM)
		}
		select {
		case waitErr = <-waitCh:
			waited = true
		case <-time.After(8 * time.Second):
			_ = cmd.Process.Kill()
			waitErr = <-waitCh
			waited = true
			waitErr = fmt.Errorf("server did not stop within 8s: %w", waitErr)
		}
		return waitErr
	}
	defer func() {
		if !waited {
			_ = stop()
		}
	}()

	base := "http://127.0.0.1:" + strconv.Itoa(port)
	ready := false
	deadline := time.Now().Add(15 * time.Second)
	for time.Now().Before(deadline) {
		select {
		case err := <-waitCh:
			waited = true
			waitErr = err
			fmt.Fprintf(os.Stderr, "smoke: server exited early: %v\n%s\n", err, output.String())
			return 1
		default:
		}
		resp, err := (&http.Client{Timeout: 2 * time.Second}).Get(base + "/api/healthz")
		if err == nil {
			_, _ = io.Copy(io.Discard, resp.Body)
			resp.Body.Close()
			if resp.StatusCode == http.StatusOK {
				ready = true
				break
			}
		}
		time.Sleep(150 * time.Millisecond)
	}
	if !ready {
		fmt.Fprintf(os.Stderr, "smoke: server not healthy in time\n%s\n", output.String())
		return 1
	}

	checks, err := run(base)
	if err != nil {
		fmt.Fprintf(os.Stderr, "SMOKE FAIL after %d checks: %v\n--- server log ---\n%s\n", checks, err, output.String())
		return 1
	}
	if runtime.GOOS != "windows" {
		if err := stop(); err != nil {
			fmt.Fprintf(os.Stderr, "SMOKE FAIL: SIGTERM shutdown returned %v\n--- server log ---\n%s\n", err, output.String())
			return 1
		}
		if !strings.Contains(output.String(), `"msg":"shutdown_complete"`) {
			fmt.Fprintf(os.Stderr, "SMOKE FAIL: graceful shutdown log marker missing\n--- server log ---\n%s\n", output.String())
			return 1
		}
		checks++
		fmt.Printf("[ok] SIGTERM -> graceful shutdown (exit 0, shutdown_complete logged)\n")
	} else {
		fmt.Printf("[info] Windows child terminated after smoke; run the Linux binary to verify SIGTERM shutdown\n")
	}
	fmt.Printf("SMOKE PASS: %d checks, random loopback port %d, COOKIE_SECURE=true, production Argon2id defaults\n", checks, port)
	return 0
}
