package relay

import (
	"context"
	"errors"
	"net"
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

func waitUntil(t *testing.T, timeout time.Duration, cond func() bool) {
	t.Helper()
	deadline := time.Now().Add(timeout)
	for time.Now().Before(deadline) {
		if cond() {
			return
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatalf("condition not met within %v", timeout)
}

func memberByID(t *testing.T, members []any, id int64) map[string]any {
	t.Helper()
	for _, raw := range members {
		m := asMap(t, raw)
		if uid, ok := m["userId"].(float64); ok && int64(uid) == id {
			return m
		}
	}
	t.Fatalf("member %d not found in %v", id, members)
	return nil
}

func assertPos(t *testing.T, msg map[string]any, want [3]float64) {
	t.Helper()
	pos := asSlice(t, msg["pos"])
	if len(pos) != 3 {
		t.Fatalf("pos length=%d (%v)", len(pos), msg)
	}
	for i := range want {
		numberEq(t, pos[i], want[i])
	}
}

func TestWSHandshakeAuthOriginAndPing(t *testing.T) {
	env := newTestEnv(t, nil)

	// Plain HTTP and Upgrade requests without a session are rejected with 401.
	status, _, body := rawRequest(t, http.MethodGet, env.srv.URL+"/ws", nil, nil)
	if status != http.StatusUnauthorized || errorCode(t, body) != "unauthorized" {
		t.Fatalf("plain GET /ws: status=%d body=%s", status, body)
	}
	_, status, body, err := dialWSHeader(env, "", nil)
	if err == nil || status != http.StatusUnauthorized || errorCode(t, body) != "unauthorized" {
		t.Fatalf("unauthenticated upgrade: err=%v status=%d body=%s", err, status, body)
	}
	_, status, body, err = dialWSHeader(env, "__Host-sid="+strings.Repeat("A", 43), nil)
	if err == nil || status != http.StatusUnauthorized || errorCode(t, body) != "unauthorized" {
		t.Fatalf("invalid session upgrade: err=%v status=%d body=%s", err, status, body)
	}

	cookie, user, _ := registerUser(t, env, "Ws_Origin_User", "12345678")
	for _, origin := range []string{"https://evil.example", "null", "http://127.0.0.1:1"} {
		_, status, body, err = dialWSHeader(env, cookie, http.Header{"Origin": {origin}})
		if err == nil || status != http.StatusForbidden || errorCode(t, body) != "origin_forbidden" {
			t.Fatalf("WS cross-origin %q: err=%v status=%d body=%s", origin, err, status, body)
		}
	}

	// Same-host Origin (browser page on Caddy) and no Origin (native Godot) pass.
	ws, welcome := mustDialWS(t, env, cookie, env.srv.URL)
	if welcome["protocol"] != float64(ProtocolVersion) {
		t.Fatalf("welcome protocol=%v", welcome["protocol"])
	}
	numberEq(t, welcome["userId"], float64(user.ID))
	if welcome["username"] != "Ws_Origin_User" {
		t.Fatalf("welcome username=%v", welcome["username"])
	}
	ws.send(map[string]any{"type": "ping"})
	ws.expectType("pong", 2*time.Second)
	ws.expectNone(100 * time.Millisecond)

	native, _ := mustDialWS(t, env, cookie, "")
	native.send(map[string]any{"type": "ping"})
	native.expectType("pong", 2*time.Second)

	// ALLOWED_ORIGINS extends the default same-host allow-list.
	env2 := newTestEnv(t, func(c *Config) { c.AllowedOrigins = []string{"https://allowed.example"} })
	cookie2, _, _ := registerUser(t, env2, "Ws_Allowed_User", "12345678")
	_, _ = mustDialWS(t, env2, cookie2, "https://allowed.example")
	_, status, body, err = dialWSHeader(env2, cookie2, http.Header{"Origin": {"https://other.example"}})
	if err == nil || status != http.StatusForbidden || errorCode(t, body) != "origin_forbidden" {
		t.Fatalf("non-allow-listed origin accepted: err=%v status=%d", err, status)
	}
}

func TestWSRoomRelayLifecycleAndIsolation(t *testing.T) {
	env := newTestEnv(t, nil)
	aliceCookie, alice, _ := registerUser(t, env, "Alice_Ws", "12345678")
	bobCookie, bob, _ := registerUser(t, env, "Bob_Ws", "12345678")
	carolCookie, carol, _ := registerUser(t, env, "Carol_Ws", "12345678")

	a, _ := mustDialWS(t, env, aliceCookie, env.srv.URL)
	b, _ := mustDialWS(t, env, bobCookie, env.srv.URL)
	c, _ := mustDialWS(t, env, carolCookie, env.srv.URL)

	a.send(map[string]any{"type": "create_room"})
	created := a.expectType("room_created", 2*time.Second)
	code, _ := created["roomCode"].(string)
	if len(code) != roomCodeLen {
		t.Fatalf("room code %q length=%d", code, len(code))
	}
	for i := 0; i < len(code); i++ {
		if strings.IndexByte(roomAlphabet, code[i]) < 0 {
			t.Fatalf("room code %q contains char outside alphabet at %d", code, i)
		}
	}

	// Bob joins: he sees both members, Alice gets peer_joined, Carol sees nothing.
	b.send(map[string]any{"type": "join_room", "roomCode": code})
	joinedB := b.expectType("room_joined", 2*time.Second)
	if joinedB["roomCode"] != code {
		t.Fatalf("bob room_joined code=%v", joinedB["roomCode"])
	}
	membersB := asSlice(t, joinedB["members"])
	if len(membersB) != 2 {
		t.Fatalf("bob room_joined members=%v", membersB)
	}
	if _, has := memberByID(t, membersB, bob.ID)["state"]; has {
		t.Fatalf("new member should not carry a state yet")
	}
	_ = memberByID(t, membersB, alice.ID)
	peerA := a.expectType("peer_joined", 2*time.Second)
	peerMember := asMap(t, peerA["member"])
	numberEq(t, peerMember["userId"], float64(bob.ID))
	if peerMember["username"] != "Bob_Ws" {
		t.Fatalf("peer_joined member=%v", peerMember)
	}
	if _, has := peerMember["state"]; has {
		t.Fatalf("peer_joined must not leak state: %v", peerMember)
	}

	// Alice's state goes only to Bob: sender is not echoed, Carol is isolated.
	a.send(map[string]any{"type": "state", "seq": 1, "pos": []float64{1, 2.5, -3}, "yaw": 90.5, "anim": "walk"})
	stB := b.expectType("state", 2*time.Second)
	numberEq(t, stB["from"], float64(alice.ID))
	if stB["name"] != "Alice_Ws" {
		t.Fatalf("relayed name=%v", stB["name"])
	}
	numberEq(t, stB["seq"], 1)
	assertPos(t, stB, [3]float64{1, 2.5, -3})
	numberEq(t, stB["yaw"], 90.5)
	if stB["anim"] != "walk" {
		t.Fatalf("relayed anim=%v", stB["anim"])
	}
	a.expectNone(150 * time.Millisecond)
	c.expectNone(120 * time.Millisecond)

	// Defaults: omitted yaw/anim become 0/"idle".
	b.send(map[string]any{"type": "state", "seq": 1, "pos": []float64{-4, 0.5, 6}})
	stA := a.expectType("state", 2*time.Second)
	numberEq(t, stA["from"], float64(bob.ID))
	if stA["name"] != "Bob_Ws" {
		t.Fatalf("relayed name=%v", stA["name"])
	}
	assertPos(t, stA, [3]float64{-4, 0.5, 6})
	numberEq(t, stA["yaw"], 0)
	if stA["anim"] != "idle" {
		t.Fatalf("default anim=%v", stA["anim"])
	}
	b.expectNone(150 * time.Millisecond)

	// A client outside a room cannot inject state.
	c.send(map[string]any{"type": "state", "seq": 1, "pos": []float64{0, 0, 0}})
	errMsg := c.expectType("error", 2*time.Second)
	if errMsg["code"] != "not_in_room" {
		t.Fatalf("state outside room error=%v", errMsg)
	}
	a.expectNone(80 * time.Millisecond)

	// Carol joins with lowercase code: server canonicalizes and sends last states.
	c.send(map[string]any{"type": "join_room", "roomCode": strings.ToLower(code)})
	joinedC := c.expectType("room_joined", 2*time.Second)
	membersC := asSlice(t, joinedC["members"])
	if len(membersC) != 3 {
		t.Fatalf("carol members=%v", membersC)
	}
	aliceView := memberByID(t, membersC, alice.ID)
	aliceState := asMap(t, aliceView["state"])
	numberEq(t, aliceState["seq"], 1)
	assertPos(t, aliceState, [3]float64{1, 2.5, -3})
	if aliceState["anim"] != "walk" {
		t.Fatalf("carol alice state=%v", aliceView)
	}
	bobView := memberByID(t, membersC, bob.ID)
	bobState := asMap(t, bobView["state"])
	assertPos(t, bobState, [3]float64{-4, 0.5, 6})
	if _, has := memberByID(t, membersC, carol.ID)["state"]; has {
		t.Fatalf("carol should not have state on join")
	}
	for _, existing := range []*wsTestClient{a, b} {
		pj := existing.expectType("peer_joined", 2*time.Second)
		numberEq(t, asMap(t, pj["member"])["userId"], float64(carol.ID))
	}

	// Carol's out-of-room seq=1 already counted per connection, so her next
	// state uses seq=2 now that she is in the room.
	c.send(map[string]any{"type": "state", "seq": 2, "pos": []float64{9, 1, 9}, "yaw": 180, "anim": "idle"})
	stA2 := a.expectType("state", 2*time.Second)
	stB2 := b.expectType("state", 2*time.Second)
	numberEq(t, stA2["from"], float64(carol.ID))
	numberEq(t, stB2["from"], float64(carol.ID))
	numberEq(t, stA2["seq"], 2)
	assertPos(t, stA2, [3]float64{9, 1, 9})
	assertPos(t, stB2, [3]float64{9, 1, 9})
	c.expectNone(120 * time.Millisecond)

	// One account holds at most one room; create/join while in a room fail.
	c.send(map[string]any{"type": "create_room"})
	if e := c.expectType("error", 2*time.Second); e["code"] != "already_in_room" {
		t.Fatalf("create while in room: %v", e)
	}
	b.send(map[string]any{"type": "join_room", "roomCode": code})
	if e := b.expectType("error", 2*time.Second); e["code"] != "already_in_room" {
		t.Fatalf("join while in room: %v", e)
	}

	// Explicit leave: no ack to leaver, peer_left to the rest, state now rejected.
	b.send(map[string]any{"type": "leave_room"})
	for _, remaining := range []*wsTestClient{a, c} {
		left := remaining.expectType("peer_left", 2*time.Second)
		numberEq(t, left["userId"], float64(bob.ID))
	}
	b.expectNone(100 * time.Millisecond)
	b.send(map[string]any{"type": "state", "seq": 2, "pos": []float64{0, 0, 0}})
	if e := b.expectType("error", 2*time.Second); e["code"] != "not_in_room" {
		t.Fatalf("state after leave: %v", e)
	}
	a.expectNone(100 * time.Millisecond)
	c.expectNone(100 * time.Millisecond)

	// Disconnects broadcast peer_left; removing the last member destroys the room.
	c.close()
	leftC := a.expectType("peer_left", 2*time.Second)
	numberEq(t, leftC["userId"], float64(carol.ID))
	a.close()
	waitUntil(t, 2*time.Second, func() bool {
		env.app.hub.mu.Lock()
		defer env.app.hub.mu.Unlock()
		return len(env.app.hub.rooms) == 0 && len(env.app.hub.clients) == 1
	})
	b.send(map[string]any{"type": "join_room", "roomCode": code})
	if e := b.expectType("error", 2*time.Second); e["code"] != "room_not_found" {
		t.Fatalf("join destroyed room: %v", e)
	}
	b.send(map[string]any{"type": "ping"})
	b.expectType("pong", 2*time.Second)
}

func TestWSStrictValidationSequenceSpeedAndOversize(t *testing.T) {
	env := newTestEnv(t, nil)
	aliceCookie, alice, _ := registerUser(t, env, "Strict_Alice", "12345678")
	bobCookie, bob, _ := registerUser(t, env, "Strict_Bob", "12345678")
	a, _ := mustDialWS(t, env, aliceCookie, env.srv.URL)
	b, _ := mustDialWS(t, env, bobCookie, env.srv.URL)
	a.send(map[string]any{"type": "create_room"})
	code := a.expectType("room_created", 2*time.Second)["roomCode"].(string)
	b.send(map[string]any{"type": "join_room", "roomCode": code})
	b.expectType("room_joined", 2*time.Second)
	a.expectType("peer_joined", 2*time.Second)

	bad := []struct{ raw, code string }{
		{`{`, "invalid_json"},
		{`[]`, "invalid_json"},
		{`{"type":"ping"} {}`, "invalid_json"},
		{`{"type":"state","type":"state","seq":1,"pos":[0,0,0]}`, "invalid_json"},
		{`{"type":123}`, "invalid_message"},
		{`{"type":"nope"}`, "invalid_message"},
		{`{"type":"ping","extra":1}`, "invalid_message"},
		{`{"type":"join_room"}`, "invalid_message"},
		{`{"type":"join_room","roomCode":123}`, "invalid_message"},
		{`{"type":"state","seq":1,"pos":[0,0]}`, "invalid_message"},
		{`{"type":"state","seq":1,"pos":[0,0,0,0]}`, "invalid_message"},
		{`{"type":"state","seq":1,"pos":"0,0,0"}`, "invalid_message"},
		{`{"type":"state","seq":1,"pos":null}`, "invalid_message"},
		{`{"type":"state","seq":1,"pos":[0,true,0]}`, "invalid_message"},
		{`{"type":"state","seq":1,"pos":[1e999,0,0]}`, "invalid_message"},
		{`{"type":"state","seq":"1","pos":[0,0,0]}`, "invalid_message"},
		{`{"type":"state","seq":1.0,"pos":[0,0,0]}`, "invalid_message"},
		{`{"type":"state","seq":1e2,"pos":[0,0,0]}`, "invalid_message"},
		{`{"type":"state","seq":0,"pos":[0,0,0]}`, "invalid_message"},
		{`{"type":"state","seq":1,"pos":[0,0,0],"yaw":"90"}`, "invalid_message"},
		{`{"type":"state","seq":1,"pos":[0,0,0],"yaw":1e999}`, "invalid_message"},
		{`{"type":"state","seq":1,"pos":[0,0,0],"anim":"run"}`, "invalid_message"},
		{`{"type":"state","seq":1,"pos":[0,0,0],"anim":null}`, "invalid_message"},
		{`{"type":"state","seq":1,"pos":[1000.01,0,0]}`, "invalid_message"},
		{`{"type":"state","seq":1,"pos":[0,-100.01,0]}`, "invalid_message"},
		{`{"type":"state","seq":1,"pos":[0,0,1000.01]}`, "invalid_message"},
		{`{"type":"state","seq":1,"pos":[0,0,0],"extra":false}`, "invalid_message"},
	}
	for _, tc := range bad {
		a.sendRaw([]byte(tc.raw))
		msg := a.expectType("error", 2*time.Second)
		if msg["code"] != tc.code {
			t.Fatalf("payload %s: got error %v, want code %s", tc.raw, msg, tc.code)
		}
	}
	// Binary frames are rejected, and malformed input did not close the socket.
	_ = a.conn.SetWriteDeadline(time.Now().Add(2 * time.Second))
	if err := a.conn.WriteMessage(websocket.BinaryMessage, []byte{1, 2, 3}); err != nil {
		t.Fatalf("write binary frame: %v", err)
	}
	if e := a.expectType("error", 2*time.Second); e["code"] != "invalid_message" {
		t.Fatalf("binary frame error=%v", e)
	}
	a.send(map[string]any{"type": "ping"})
	a.expectType("pong", 2*time.Second)
	b.expectNone(120 * time.Millisecond)

	// First accepted state initializes the movement baseline.
	a.send(map[string]any{"type": "state", "seq": 1, "pos": []float64{0, 0, 0}, "yaw": 45, "anim": "walk"})
	st := b.expectType("state", 2*time.Second)
	numberEq(t, st["from"], float64(alice.ID))
	numberEq(t, st["seq"], 1)
	assertPos(t, st, [3]float64{0, 0, 0})
	a.expectNone(120 * time.Millisecond)

	// Teleport 500 m in one step exceeds the 12 m/s + 24 m burst budget.
	a.send(map[string]any{"type": "state", "seq": 2, "pos": []float64{500, 0, 0}})
	if e := a.expectType("error", 2*time.Second); e["code"] != "speed_exceeded" {
		t.Fatalf("teleport error=%v", e)
	}
	b.expectNone(120 * time.Millisecond)

	// Rejected teleport did not move the baseline; a 1 m step from 0 is accepted.
	a.send(map[string]any{"type": "state", "seq": 3, "pos": []float64{1, 0, 0}})
	st = b.expectType("state", 2*time.Second)
	numberEq(t, st["seq"], 3)
	numberEq(t, st["yaw"], 0)
	if st["anim"] != "idle" {
		t.Fatalf("default anim=%v", st["anim"])
	}
	assertPos(t, st, [3]float64{1, 0, 0})

	// seq is strictly increasing per connection, including rate/speed rejects.
	for _, seq := range []int{3, 2} {
		a.send(map[string]any{"type": "state", "seq": seq, "pos": []float64{1.1, 0, 0}})
		if e := a.expectType("error", 2*time.Second); e["code"] != "bad_seq" {
			t.Fatalf("seq %d error=%v", seq, e)
		}
	}
	b.expectNone(100 * time.Millisecond)
	// seq=2 was rejected for speed, but seq=3 still marks it consumed; seq=4 works.
	a.send(map[string]any{"type": "state", "seq": 4, "pos": []float64{2, 0, 0}})
	st = b.expectType("state", 2*time.Second)
	numberEq(t, st["seq"], 4)
	assertPos(t, st, [3]float64{2, 0, 0})

	// A single frame larger than 8 KiB closes with 1009 and removes the member.
	oversize := `{"type":"ping","pad":"` + strings.Repeat("a", 9000) + `"}`
	a.sendRaw([]byte(oversize))
	waitUntil(t, 2*time.Second, func() bool { return a.lastReadErr() != nil })
	var ce *websocket.CloseError
	if err := a.lastReadErr(); !errors.As(err, &ce) || ce.Code != websocket.CloseMessageTooBig {
		t.Fatalf("oversize close error=%v, want CloseMessageTooBig(1009)", err)
	}
	left := b.expectType("peer_left", 2*time.Second)
	numberEq(t, left["userId"], float64(alice.ID))
	waitUntil(t, 2*time.Second, func() bool {
		env.app.hub.mu.Lock()
		defer env.app.hub.mu.Unlock()
		if len(env.app.hub.rooms) != 1 {
			return false
		}
		for _, rm := range env.app.hub.rooms {
			// Bob is still in the room; only Alice was removed by the oversize close.
			return len(rm.members) == 1 && rm.members[bob.ID] != nil
		}
		return false
	})
}

func TestWSStateRateLimitAndPerUserMembership(t *testing.T) {
	env := newTestEnv(t, func(c *Config) {
		c.WSStateBurst = 2
		c.WSStateRefill = 0.0001
	})
	aliceCookie, alice, _ := registerUser(t, env, "Rate_Alice", "12345678")
	bobCookie, bob, _ := registerUser(t, env, "Rate_Bob", "12345678")
	carolCookie, carol, _ := registerUser(t, env, "Rate_Carol", "12345678")
	a, _ := mustDialWS(t, env, aliceCookie, env.srv.URL)
	b, _ := mustDialWS(t, env, bobCookie, env.srv.URL)
	c, _ := mustDialWS(t, env, carolCookie, env.srv.URL)

	a.send(map[string]any{"type": "create_room"})
	code := a.expectType("room_created", 2*time.Second)["roomCode"].(string)
	b.send(map[string]any{"type": "join_room", "roomCode": code})
	b.expectType("room_joined", 2*time.Second)
	a.expectType("peer_joined", 2*time.Second)
	c.send(map[string]any{"type": "join_room", "roomCode": code})
	c.expectType("room_joined", 2*time.Second)
	a.expectType("peer_joined", 2*time.Second)
	b.expectType("peer_joined", 2*time.Second)

	// Same account on a second socket is connected but cannot hold a second room.
	a2, _ := mustDialWS(t, env, aliceCookie, env.srv.URL)
	a2.send(map[string]any{"type": "join_room", "roomCode": code})
	if e := a2.expectType("error", 2*time.Second); e["code"] != "already_in_room" {
		t.Fatalf("second socket join while same account in room: %v", e)
	}
	a2.send(map[string]any{"type": "create_room"})
	if e := a2.expectType("error", 2*time.Second); e["code"] != "already_in_room" {
		t.Fatalf("second socket create while same account in room: %v", e)
	}
	a2.send(map[string]any{"type": "ping"})
	a2.expectType("pong", 2*time.Second)

	// Burst=2: seq 1,2 relayed; seq 3,4 rejected with rate_limited. Rejected seqs
	// still advance per-connection seq.
	for _, seq := range []int{1, 2, 3, 4} {
		a.send(map[string]any{"type": "state", "seq": seq, "pos": []float64{0, 0, 0}})
	}
	for _, seq := range []int{1, 2} {
		for _, peer := range []*wsTestClient{b, c} {
			msg := peer.expectType("state", 2*time.Second)
			numberEq(t, msg["from"], float64(alice.ID))
			numberEq(t, msg["seq"], float64(seq))
		}
	}
	for i := 0; i < 2; i++ {
		if e := a.expectType("error", 2*time.Second); e["code"] != "rate_limited" {
			t.Fatalf("state rate limit error=%v", e)
		}
	}
	a.expectNone(100 * time.Millisecond)
	b.expectNone(150 * time.Millisecond)
	c.expectNone(120 * time.Millisecond)

	// Closing the joined socket removes the account's room membership; the
	// second socket for the same account can then join the still-live room.
	a.close()
	for _, peer := range []*wsTestClient{b, c} {
		left := peer.expectType("peer_left", 2*time.Second)
		numberEq(t, left["userId"], float64(alice.ID))
	}
	a2.send(map[string]any{"type": "join_room", "roomCode": code})
	joined := a2.expectType("room_joined", 2*time.Second)
	members := asSlice(t, joined["members"])
	// room_joined includes the joiner itself. Alice's first socket was removed;
	// the remaining members are Bob, Carol and the second socket (same account).
	if len(members) != 3 {
		t.Fatalf("after first socket left, members=%v", members)
	}
	_ = memberByID(t, members, alice.ID)
	_ = memberByID(t, members, bob.ID)
	_ = memberByID(t, members, carol.ID)
	for _, peer := range []*wsTestClient{b, c} {
		joinedMsg := peer.expectType("peer_joined", 2*time.Second)
		numberEq(t, asMap(t, joinedMsg["member"])["userId"], float64(alice.ID))
	}
}

func TestWSConnectionLimitsPerIPAndTotal(t *testing.T) {
	env := newTestEnv(t, func(c *Config) {
		c.WSMaxPerIP = 2
		c.WSMaxTotal = 4
	})
	cookie, _, _ := registerUser(t, env, "Limit_User", "12345678")
	const ipA, ipB, ipC, ipD, ipE = "203.0.113.10", "203.0.113.11", "203.0.113.12", "203.0.113.13", "203.0.113.14"
	dialFrom := func(ip string) (*websocket.Conn, int, []byte, error) {
		return dialWSHeader(env, cookie, http.Header{"X-Forwarded-For": {ip}})
	}
	open := func(ip string) *wsTestClient {
		t.Helper()
		conn, status, body, err := dialFrom(ip)
		if err != nil {
			t.Fatalf("dial from %s: err=%v status=%d body=%s", ip, err, status, body)
		}
		c := newWSHelper(t, conn)
		c.expectType("welcome", 2*time.Second)
		return c
	}

	a1 := open(ipA)
	_ = open(ipA) // two sockets from IP A are allowed
	_, status, body, err := dialFrom(ipA)
	if err == nil || status != http.StatusTooManyRequests || errorCode(t, body) != "too_many_connections" {
		t.Fatalf("third socket from IP A: err=%v status=%d body=%s", err, status, body)
	}
	_ = open(ipB) // total=3

	// A failed upgrade (no Upgrade headers) reserves and must release a slot.
	status, _, _ = rawRequest(t, http.MethodGet, env.srv.URL+"/ws", nil, map[string]string{
		"Cookie": cookie, "X-Forwarded-For": ipD,
	})
	if status != http.StatusBadRequest {
		t.Fatalf("plain GET with valid cookie: status=%d want 400 from failed upgrade", status)
	}
	_ = open(ipC) // uses released slot, total=4
	_, status, body, err = dialFrom(ipE)
	if err == nil || status != http.StatusServiceUnavailable || errorCode(t, body) != "server_busy" {
		t.Fatalf("over total limit: err=%v status=%d body=%s", err, status, body)
	}
	waitUntil(t, 2*time.Second, func() bool {
		env.app.hub.mu.Lock()
		defer env.app.hub.mu.Unlock()
		return env.app.hub.total == 4 && env.app.hub.ipCounts[ipA] == 2
	})

	// Disconnect frees both the per-IP and total slot.
	a1.close()
	waitUntil(t, 2*time.Second, func() bool {
		env.app.hub.mu.Lock()
		defer env.app.hub.mu.Unlock()
		return env.app.hub.total == 3 && env.app.hub.ipCounts[ipA] == 1
	})
	_ = open(ipA)
	_, status, body, err = dialFrom(ipE)
	if err == nil || status != http.StatusServiceUnavailable || errorCode(t, body) != "server_busy" {
		t.Fatalf("after reconnect total should be full again: err=%v status=%d body=%s", err, status, body)
	}
}

func TestWSRoomCapacityEightAndRejoinAfterSlotFrees(t *testing.T) {
	env := newTestEnv(t, nil)
	const n = 9
	cookies := make([]string, n)
	users := make([]publicUser, n)
	clients := make([]*wsTestClient, n)
	for i := 0; i < n; i++ {
		name := "RoomUser_" + string(rune('0'+i))
		cookies[i], users[i], _ = registerUser(t, env, name, "12345678")
		clients[i], _ = mustDialWS(t, env, cookies[i], env.srv.URL)
	}
	clients[0].send(map[string]any{"type": "create_room"})
	code := clients[0].expectType("room_created", 2*time.Second)["roomCode"].(string)
	for i := 1; i <= 7; i++ {
		clients[i].send(map[string]any{"type": "join_room", "roomCode": code})
		joined := clients[i].waitForType("room_joined", 2*time.Second)
		if got := len(asSlice(t, joined["members"])); got != i+1 {
			t.Fatalf("joiner %d sees %d members, want %d", i, got, i+1)
		}
	}
	// Ninth authenticated client is rejected while the room has 8 members.
	clients[8].send(map[string]any{"type": "join_room", "roomCode": code})
	if e := clients[8].expectType("error", 2*time.Second); e["code"] != "room_full" {
		t.Fatalf("ninth member error=%v", e)
	}
	// Free one slot and wait for the peer_left broadcast (also proves detach happened).
	clients[7].close()
	left := clients[0].waitForType("peer_left", 2*time.Second)
	numberEq(t, left["userId"], float64(users[7].ID))
	clients[8].send(map[string]any{"type": "join_room", "roomCode": code})
	joined := clients[8].waitForType("room_joined", 2*time.Second)
	members := asSlice(t, joined["members"])
	if len(members) != 8 {
		t.Fatalf("after rejoin members=%d want 8", len(members))
	}
	_ = memberByID(t, members, users[8].ID)
}

func TestGracefulCloseUnblocksActiveWebSocketAndClosesDB(t *testing.T) {
	cfg := testConfig(t)
	app, err := NewApp(cfg, discardLogger())
	if err != nil {
		t.Fatalf("NewApp: %v", err)
	}
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		_ = app.Close()
		t.Fatalf("listen: %v", err)
	}
	hs := &http.Server{Handler: app.Handler()}
	go func() { _ = hs.Serve(ln) }()
	base := "http://" + ln.Addr().String()
	t.Cleanup(func() {
		_ = hs.Close()
		_ = app.Close()
	})

	status, h, body := postJSON(t, base+"/api/auth/register", credentialsRequest{Username: "Grace_User", Password: "12345678"}, "", nil)
	if status != http.StatusCreated {
		t.Fatalf("register status=%d body=%s", status, body)
	}
	cookie := cookieHeaderFrom(h)
	conn, _, err := websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(base, "http")+"/ws", http.Header{"Cookie": {cookie}})
	if err != nil {
		t.Fatalf("dial ws: %v", err)
	}
	ws := newWSHelper(t, conn)
	ws.expectType("welcome", 2*time.Second)

	// http.Server.Shutdown does not own hijacked WebSockets; it should return
	// quickly while app.Close aborts the sockets without hanging.
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	if err := hs.Shutdown(ctx); err != nil {
		t.Fatalf("http.Server.Shutdown with active WS: %v", err)
	}
	done := make(chan error, 1)
	start := time.Now()
	go func() { done <- app.Close() }()
	select {
	case err := <-done:
		if err != nil {
			t.Fatalf("app.Close: %v", err)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("app.Close hung with active WebSocket")
	}
	if elapsed := time.Since(start); elapsed > time.Second {
		t.Fatalf("app.Close took too long: %v", elapsed)
	}
	waitUntil(t, 2*time.Second, func() bool { return ws.lastReadErr() != nil })

	// Listener is closed and SQLite rejects new work after Close.
	if _, err := http.Get(base + "/api/healthz"); err == nil {
		t.Fatalf("HTTP still accepting after Shutdown")
	}
	if err := app.store.db.PingContext(context.Background()); err == nil {
		t.Fatalf("SQLite still open after app.Close")
	}
	if err := app.Close(); err != nil {
		t.Fatalf("second app.Close: %v", err)
	}
}
