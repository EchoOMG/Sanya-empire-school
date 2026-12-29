// Command adminfixture seeds fictional demo accounts into a local relay and
// keeps a few WebSocket sessions online for the admin UI browser test and
// screenshots. All usernames are fake demo_* fixtures and passwords are random,
// never logged or written to disk. Development tool only.
package main

import (
	"bufio"
	"bytes"
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"flag"
	"fmt"
	"io"
	"net/http"
	"os"
	"strings"
	"time"

	"github.com/gorilla/websocket"
)

var demoUsers = []string{"demo_linxia", "demo_chenyu", "demo_zhouan", "demo_suqing", "demo_hechuan", "demo_songwei", "demo_tangning", "demo_guyan"}

// Documentation-only addresses (RFC 5737 IPv4 ranges and RFC 3849 2001:db8::/32)
// used as X-Forwarded-For on loopback fixture requests. They are fictional, not
// production or real user addresses, and make the admin UI IP history visible.
var fixtureRegisterIP = map[string]string{
	"demo_linxia": "203.0.113.10", "demo_chenyu": "203.0.113.11", "demo_zhouan": "203.0.113.12", "demo_suqing": "203.0.113.13",
	"demo_hechuan": "203.0.113.15", "demo_songwei": "203.0.113.16", "demo_tangning": "203.0.113.17", "demo_guyan": "203.0.113.18",
}
var fixtureLoginIP = map[string]string{
	"demo_linxia": "198.51.100.21", "demo_chenyu": "198.51.100.22", "demo_zhouan": "198.51.100.23", "demo_suqing": "203.0.113.13",
	"demo_hechuan": "198.51.100.25", "demo_songwei": "203.0.113.16", "demo_tangning": "198.51.100.27", "demo_guyan": "203.0.113.18",
}
var fixtureWSIP = map[string]string{
	"demo_linxia": "2001:db8:10::21", "demo_chenyu": "2001:db8:10::22", "demo_zhouan": "2001:db8:10::23", "demo_songwei": "2001:db8:10::26",
}

type apiResult struct {
	status  int
	body    []byte
	cookies []*http.Cookie
}

type fixtureUser struct {
	id     int64
	cookie string
}

func httpCall(base, method, path, cookie string, payload any, extra map[string]string) (apiResult, error) {
	var body io.Reader
	if payload != nil {
		b, err := json.Marshal(payload)
		if err != nil {
			return apiResult{}, err
		}
		body = bytes.NewReader(b)
	}
	req, err := http.NewRequest(method, base+path, body)
	if err != nil {
		return apiResult{}, err
	}
	req.Header.Set("Origin", base)
	if payload != nil || method == http.MethodPost {
		req.Header.Set("Content-Type", "application/json")
	}
	if cookie != "" {
		req.Header.Set("Cookie", cookie)
	}
	for k, v := range extra {
		req.Header.Set(k, v)
	}
	resp, err := (&http.Client{Timeout: 10 * time.Second}).Do(req)
	if err != nil {
		return apiResult{}, err
	}
	defer resp.Body.Close()
	data, err := io.ReadAll(resp.Body)
	if err != nil {
		return apiResult{}, err
	}
	return apiResult{status: resp.StatusCode, body: data, cookies: resp.Cookies()}, nil
}

func sessionCookie(cookies []*http.Cookie, name string) string {
	for _, c := range cookies {
		if c.Name == name {
			return c.Name + "=" + c.Value
		}
	}
	return ""
}

func randomPassword() (string, error) {
	b := make([]byte, 18)
	if _, err := rand.Read(b); err != nil {
		return "", err
	}
	return base64.RawURLEncoding.EncodeToString(b), nil
}

func decodeError(body []byte) string {
	var e struct {
		Error   string `json:"error"`
		Message string `json:"message"`
	}
	_ = json.Unmarshal(body, &e)
	if e.Message != "" {
		return e.Error + ": " + e.Message
	}
	return string(body)
}

func wsURL(base string) string {
	u := strings.TrimSuffix(base, "/") + "/ws"
	u = strings.Replace(u, "https://", "wss://", 1)
	u = strings.Replace(u, "http://", "ws://", 1)
	return u
}

func readType(conn *websocket.Conn, want string) (map[string]any, error) {
	_ = conn.SetReadDeadline(time.Now().Add(5 * time.Second))
	mt, data, err := conn.ReadMessage()
	if err != nil {
		return nil, err
	}
	if mt != websocket.TextMessage {
		return nil, fmt.Errorf("unexpected frame type %d", mt)
	}
	var m map[string]any
	if err := json.Unmarshal(data, &m); err != nil {
		return nil, err
	}
	if m["type"] != want {
		return nil, fmt.Errorf("expected %q, got %v", want, m)
	}
	return m, nil
}

func sendJSON(conn *websocket.Conn, v any) error {
	b, err := json.Marshal(v)
	if err != nil {
		return err
	}
	_ = conn.SetWriteDeadline(time.Now().Add(3 * time.Second))
	return conn.WriteMessage(websocket.TextMessage, b)
}

func dialWS(base, cookie, xff string) (*websocket.Conn, error) {
	h := http.Header{"Cookie": {cookie}, "Origin": {base}, "X-Forwarded-For": {xff}}
	conn, resp, err := websocket.DefaultDialer.Dial(wsURL(base), h)
	if err != nil {
		if resp != nil {
			defer resp.Body.Close()
			b, _ := io.ReadAll(resp.Body)
			return nil, fmt.Errorf("ws handshake status=%d body=%s err=%w", resp.StatusCode, b, err)
		}
		return nil, err
	}
	return conn, nil
}

func main() {
	base := flag.String("base", "http://127.0.0.1:18080", "relay base URL")
	flag.Parse()
	*base = strings.TrimSuffix(*base, "/")
	adminUser := os.Getenv("FIXTURE_ADMIN_USERNAME")
	adminPass := os.Getenv("FIXTURE_ADMIN_PASSWORD")
	if adminUser == "" || adminPass == "" {
		fmt.Fprintln(os.Stderr, "fixture: FIXTURE_ADMIN_USERNAME/FIXTURE_ADMIN_PASSWORD required")
		os.Exit(1)
	}

	users := make(map[string]fixtureUser)
	var conns []*websocket.Conn
	wsByName := make(map[string]*websocket.Conn)
	cleanup := func() {
		for _, c := range conns {
			_ = c.Close()
		}
	}
	fail := func(format string, args ...any) {
		cleanup()
		fmt.Fprintf(os.Stderr, "fixture: "+format+"\n", args...)
		os.Exit(1)
	}

	for _, name := range demoUsers {
		pw, err := randomPassword()
		if err != nil {
			fail("random password: %v", err)
		}
		r, err := httpCall(*base, http.MethodPost, "/api/auth/register", "", map[string]string{"username": name, "password": pw},
			map[string]string{"X-Forwarded-For": fixtureRegisterIP[name]})
		if err != nil || r.status != http.StatusCreated {
			fail("register %s: err=%v status=%d body=%s", name, err, r.status, r.body)
		}
		var env struct {
			User struct {
				ID int64 `json:"id"`
			} `json:"user"`
		}
		if err := json.Unmarshal(r.body, &env); err != nil {
			fail("decode register %s: %v", name, err)
		}
		// Login once so last_login_at is populated and the demo shows recent activity.
		lr, err := httpCall(*base, http.MethodPost, "/api/auth/login", "", map[string]string{"username": name, "password": pw},
			map[string]string{"X-Forwarded-For": fixtureLoginIP[name]})
		if err != nil || lr.status != http.StatusOK {
			fail("login %s: err=%v status=%d body=%s", name, err, lr.status, lr.body)
		}
		cookie := sessionCookie(lr.cookies, "__Host-sid")
		if cookie == "" {
			fail("login %s missing session cookie", name)
		}
		users[name] = fixtureUser{id: env.User.ID, cookie: cookie}
	}

	// Online fixture 1: room creator; online fixture 2: joins their room.
	connA, err := dialWS(*base, users["demo_linxia"].cookie, fixtureWSIP["demo_linxia"])
	if err != nil {
		fail("ws demo_linxia: %v", err)
	}
	conns = append(conns, connA)
	if _, err := readType(connA, "welcome"); err != nil {
		fail("welcome demo_linxia: %v", err)
	}
	connB, err := dialWS(*base, users["demo_chenyu"].cookie, fixtureWSIP["demo_chenyu"])
	if err != nil {
		fail("ws demo_chenyu: %v", err)
	}
	conns = append(conns, connB)
	if _, err := readType(connB, "welcome"); err != nil {
		fail("welcome demo_chenyu: %v", err)
	}
	if err := sendJSON(connA, map[string]any{"type": "create_room"}); err != nil {
		fail("create_room: %v", err)
	}
	created, err := readType(connA, "room_created")
	if err != nil {
		fail("room_created: %v", err)
	}
	code, _ := created["roomCode"].(string)
	if err := sendJSON(connB, map[string]any{"type": "join_room", "roomCode": code}); err != nil {
		fail("join_room: %v", err)
	}
	if _, err := readType(connB, "room_joined"); err != nil {
		fail("room_joined: %v", err)
	}
	if _, err := readType(connA, "peer_joined"); err != nil {
		fail("peer_joined: %v", err)
	}

	// Online fixture 3: authenticated WS, deliberately not in a room.
	connC, err := dialWS(*base, users["demo_zhouan"].cookie, fixtureWSIP["demo_zhouan"])
	if err != nil {
		fail("ws demo_zhouan: %v", err)
	}
	conns = append(conns, connC)
	if _, err := readType(connC, "welcome"); err != nil {
		fail("welcome demo_zhouan: %v", err)
	}
	wsByName["demo_linxia"] = connA
	wsByName["demo_chenyu"] = connB
	wsByName["demo_zhouan"] = connC

	// Online fixture 4: a second idle WS used by the browser test to verify that
	// a server-side disconnect lowers the UI counters through 2s polling alone.
	connD, err := dialWS(*base, users["demo_songwei"].cookie, fixtureWSIP["demo_songwei"])
	if err != nil {
		fail("ws demo_songwei: %v", err)
	}
	conns = append(conns, connD)
	if _, err := readType(connD, "welcome"); err != nil {
		fail("welcome demo_songwei: %v", err)
	}
	wsByName["demo_songwei"] = connD

	for _, c := range conns {
		_ = c.SetReadDeadline(time.Time{})
		go func(conn *websocket.Conn) {
			for {
				if _, _, err := conn.ReadMessage(); err != nil {
					return
				}
			}
		}(c)
	}

	// Admin login and pre-seed one banned account with an HTML/script-looking
	// reason. The UI must display it as literal text (textContent), never execute it.
	adminLogin, err := httpCall(*base, http.MethodPost, "/api/admin/login", "", map[string]string{"username": adminUser, "password": adminPass}, nil)
	if err != nil || adminLogin.status != http.StatusOK {
		fail("admin login: err=%v status=%d body=%s", err, adminLogin.status, adminLogin.body)
	}
	adminCookie := sessionCookie(adminLogin.cookies, "__Host-sidadmin")
	if adminCookie == "" {
		fail("admin login missing cookie")
	}
	banResp, err := httpCall(*base, http.MethodPost, fmt.Sprintf("/api/admin/users/%d/ban", users["demo_hechuan"].id), adminCookie,
		map[string]string{"reason": "<script>window.__xss=1</script> 演示：多次违规"}, map[string]string{"X-Requested-With": "sanya-admin"})
	if err != nil || banResp.status != http.StatusOK {
		fail("seed ban: err=%v status=%d body=%s", err, banResp.status, banResp.body)
	}

	fmt.Printf("FIXTURE_READY users=%d online=4 connections=4 in_room=2 rooms=1 banned=1 room=%s\n", len(demoUsers), code)
	// Keep the process (and its WebSocket sessions) alive until stdin closes or
	// the parent terminates it. "close <username>" drops one fixture socket.
	reader := bufio.NewReader(os.Stdin)
	for {
		line, err := reader.ReadString('\n')
		if err != nil {
			break
		}
		fields := strings.Fields(strings.TrimSpace(line))
		if len(fields) == 2 && fields[0] == "close" {
			if c, ok := wsByName[fields[1]]; ok {
				_ = c.Close()
				fmt.Printf("FIXTURE_CLOSED %s\n", fields[1])
			} else {
				fmt.Printf("FIXTURE_UNKNOWN %s\n", fields[1])
			}
		}
	}
	cleanup()
}
