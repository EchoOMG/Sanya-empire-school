package relay

import (
	"strings"
	"testing"
	"time"
)

func TestTokenBucketDeterministic(t *testing.T) {
	t0 := time.Unix(1000, 0)
	b := newTokenBucket(2, 0.5, t0)
	if !b.allow(t0) || !b.allow(t0) {
		t.Fatal("initial burst tokens were not available")
	}
	if b.allow(t0) {
		t.Fatal("bucket allowed a third token without refill")
	}
	if got := b.retryAfter(); got != 2 {
		t.Fatalf("retryAfter=%d want 2", got)
	}
	if b.allow(t0.Add(time.Second)) {
		t.Fatal("bucket allowed token after only 0.5 token refill")
	}
	if got := b.retryAfter(); got != 1 {
		t.Fatalf("retryAfter after partial refill=%d want 1", got)
	}
	if !b.allow(t0.Add(2 * time.Second)) {
		t.Fatal("bucket should have refilled one token at t+2s")
	}
	if b.allow(t0.Add(2 * time.Second)) {
		t.Fatal("bucket allowed a token when empty at t+2s")
	}
	// A long idle period caps tokens at burst=2 and does not accumulate more.
	if !b.allow(t0.Add(20*time.Second)) || !b.allow(t0.Add(20*time.Second)) {
		t.Fatal("cap+refill tokens missing after long idle")
	}
	if b.allow(t0.Add(20 * time.Second)) {
		t.Fatal("bucket exceeded burst cap after long idle")
	}
	// Clock rollback must not mint tokens.
	if b.allow(t0.Add(-5 * time.Second)) {
		t.Fatal("clock rollback refilled the bucket")
	}
}

func TestLoginGuardExponentialBackoffAndReset(t *testing.T) {
	g := newLoginGuard(3, 10*time.Millisecond, 50*time.Millisecond)
	t0 := time.Unix(2000, 0)
	const key = "203.0.113.1\x00alice"
	if d := g.Fail(key, t0); d != 0 {
		t.Fatalf("failure 1 lock=%v want 0", d)
	}
	if d := g.Fail(key, t0); d != 0 {
		t.Fatalf("failure 2 lock=%v want 0", d)
	}
	if d := g.Fail(key, t0); d != 10*time.Millisecond {
		t.Fatalf("failure 3 lock=%v want 10ms", d)
	}
	if rem := g.Locked(key, t0.Add(5*time.Millisecond)); rem != 5*time.Millisecond {
		t.Fatalf("remaining lock=%v want 5ms", rem)
	}
	if rem := g.Locked(key, t0.Add(15*time.Millisecond)); rem != 0 {
		t.Fatalf("expired lock still active: %v", rem)
	}
	t1 := t0.Add(15 * time.Millisecond)
	if d := g.Fail(key, t1); d != 20*time.Millisecond {
		t.Fatalf("failure 4 lock=%v want 20ms", d)
	}
	t2 := t1.Add(25 * time.Millisecond) // lock expired
	if d := g.Fail(key, t2); d != 40*time.Millisecond {
		t.Fatalf("failure 5 lock=%v want 40ms", d)
	}
	t3 := t2.Add(50 * time.Millisecond)
	if d := g.Fail(key, t3); d != 50*time.Millisecond {
		t.Fatalf("failure 6 lock=%v want capped 50ms", d)
	}
	if rem := g.Locked(key, t3.Add(30*time.Millisecond)); rem != 20*time.Millisecond {
		t.Fatalf("capped lock remaining=%v want 20ms", rem)
	}
	g.Reset(key)
	if rem := g.Locked(key, t3); rem != 0 {
		t.Fatalf("Reset left a lock: %v", rem)
	}
	if d := g.Fail(key, t3); d != 0 {
		t.Fatalf("Reset did not clear failure count: lock=%v", d)
	}
}

func TestMoveTrackerSpeedBurstAndRejection(t *testing.T) {
	t0 := time.Unix(3000, 0)
	m := newMoveTracker(10, 20) // 10 m/s, 20 m burst
	p := func(x float64) [3]float64 { return [3]float64{x, 0, 0} }
	if !m.allow(p(0), t0) {
		t.Fatal("first state baseline rejected")
	}
	if !m.allow(p(20), t0) { // consumes the entire 20 m grace burst at zero elapsed time
		t.Fatal("within-burst jump rejected")
	}
	if m.allow(p(21), t0) {
		t.Fatal("movement with zero budget accepted")
	}
	if m.allow(p(30.1), t0.Add(time.Second)) {
		t.Fatal("movement above 10 m/s after 1s accepted")
	}
	if !m.allow(p(30), t0.Add(time.Second)) { // 10 m in 1 s with budget 10
		t.Fatal("valid 10 m/s move rejected")
	}
	if m.allow(p(40), t0.Add(time.Second+10*time.Millisecond)) {
		t.Fatal("move faster than refill rate accepted")
	}
	if m.allow(p(20), t0.Add(time.Second)) { // backward teleport within same time
		t.Fatal("teleport after rejection accepted")
	}
	// Rejected states did not move the baseline; 10 m at t+2s is from x=30.
	if !m.allow(p(40), t0.Add(2*time.Second)) {
		t.Fatal("valid move after full refill rejected")
	}
	// Reset (on join/leave) allows a fresh spawn baseline anywhere in bounds.
	m.reset()
	if !m.allow([3]float64{-900, 500, 900}, t0.Add(2*time.Second)) {
		t.Fatal("fresh baseline after reset rejected")
	}
}

func TestStrictParserAndRoomCodes(t *testing.T) {
	valid := []struct {
		name string
		raw  string
		typ  string
	}{
		{"ping", `{"type":"ping"}`, "ping"},
		{"create", `{"type":"create_room"}`, "create_room"},
		{"leave", `{"type":"leave_room"}`, "leave_room"},
		{"join", `{"type":"join_room","roomCode":"ab23cd"}`, "join_room"},
		{"state boundary low", `{"type":"state","seq":1,"pos":[-1000,-100,1000],"yaw":-720,"anim":"idle"}`, "state"},
		{"state boundary high", `{"type":"state","seq":9223372036854775807,"pos":[1000,1000,-1000],"yaw":1e6,"anim":"walk"}`, "state"},
		{"whitespace tolerated", " \n\t{\"type\":\"ping\"} \r\n", "ping"},
	}
	for _, tc := range valid {
		t.Run(tc.name, func(t *testing.T) {
			m, perr := parseClientMessage([]byte(tc.raw))
			if perr != nil {
				t.Fatalf("valid message rejected: %v (%s)", perr, tc.raw)
			}
			if m.typ != tc.typ {
				t.Fatalf("type=%q want %q", m.typ, tc.typ)
			}
		})
	}

	m, perr := parseClientMessage([]byte(`{"type":"state","seq":7,"pos":[1,2,3]}`))
	if perr != nil || m.seq != 7 || m.pos != [3]float64{1, 2, 3} || m.yaw != 0 || m.anim != "idle" {
		t.Fatalf("state defaults wrong: m=%+v perr=%v", m, perr)
	}
	m, perr = parseClientMessage([]byte(`{"type":"state","seq":7,"pos":[1,2,3],"yaw":-45.5,"anim":"walk"}`))
	if perr != nil || m.yaw != -45.5 || m.anim != "walk" {
		t.Fatalf("state explicit fields wrong: m=%+v perr=%v", m, perr)
	}

	invalid := []struct {
		name string
		raw  string
		code string
	}{
		{"empty", ``, "invalid_json"},
		{"not object", `[]`, "invalid_json"},
		{"trailing", `{"type":"ping"} 1`, "invalid_json"},
		{"duplicate", `{"type":"ping","type":"ping"}`, "invalid_json"},
		{"duplicate state", `{"type":"state","seq":1,"seq":2,"pos":[0,0,0]}`, "invalid_json"},
		{"missing type", `{}`, "invalid_message"},
		{"type wrong", `{"type":1}`, "invalid_message"},
		{"unknown type", `{"type":"chat"}`, "invalid_message"},
		{"ping extra", `{"type":"ping","x":1}`, "invalid_message"},
		{"join length", `{"type":"join_room"}`, "invalid_message"},
		{"join extra", `{"type":"join_room","roomCode":"ABC234","x":1}`, "invalid_message"},
		{"state missing seq", `{"type":"state","pos":[0,0,0]}`, "invalid_message"},
		{"state seq zero", `{"type":"state","seq":0,"pos":[0,0,0]}`, "invalid_message"},
		{"state seq negative", `{"type":"state","seq":-1,"pos":[0,0,0]}`, "invalid_message"},
		{"state seq float", `{"type":"state","seq":1.0,"pos":[0,0,0]}`, "invalid_message"},
		{"state seq exponent", `{"type":"state","seq":1e2,"pos":[0,0,0]}`, "invalid_message"},
		{"state seq string", `{"type":"state","seq":"1","pos":[0,0,0]}`, "invalid_message"},
		{"state seq null", `{"type":"state","seq":null,"pos":[0,0,0]}`, "invalid_message"},
		{"state pos missing", `{"type":"state","seq":1}`, "invalid_message"},
		{"state pos null", `{"type":"state","seq":1,"pos":null}`, "invalid_message"},
		{"state pos short", `{"type":"state","seq":1,"pos":[0,0]}`, "invalid_message"},
		{"state pos long", `{"type":"state","seq":1,"pos":[0,0,0,0]}`, "invalid_message"},
		{"state pos string", `{"type":"state","seq":1,"pos":"0,0,0"}`, "invalid_message"},
		{"state pos bool", `{"type":"state","seq":1,"pos":[0,true,0]}`, "invalid_message"},
		{"state pos overflow", `{"type":"state","seq":1,"pos":[1e999,0,0]}`, "invalid_message"},
		{"state x low", `{"type":"state","seq":1,"pos":[-1000.001,0,0]}`, "invalid_message"},
		{"state x high", `{"type":"state","seq":1,"pos":[1000.001,0,0]}`, "invalid_message"},
		{"state y low", `{"type":"state","seq":1,"pos":[0,-100.001,0]}`, "invalid_message"},
		{"state y high", `{"type":"state","seq":1,"pos":[0,1000.001,0]}`, "invalid_message"},
		{"state z low", `{"type":"state","seq":1,"pos":[0,0,-1000.001]}`, "invalid_message"},
		{"state z high", `{"type":"state","seq":1,"pos":[0,0,1000.001]}`, "invalid_message"},
		{"state yaw string", `{"type":"state","seq":1,"pos":[0,0,0],"yaw":"90"}`, "invalid_message"},
		{"state yaw null", `{"type":"state","seq":1,"pos":[0,0,0],"yaw":null}`, "invalid_message"},
		{"state yaw overflow", `{"type":"state","seq":1,"pos":[0,0,0],"yaw":1e999}`, "invalid_message"},
		{"state anim bad", `{"type":"state","seq":1,"pos":[0,0,0],"anim":"run"}`, "invalid_message"},
		{"state anim null", `{"type":"state","seq":1,"pos":[0,0,0],"anim":null}`, "invalid_message"},
		{"state anim type", `{"type":"state","seq":1,"pos":[0,0,0],"anim":1}`, "invalid_message"},
		{"state extra", `{"type":"state","seq":1,"pos":[0,0,0],"peer":2}`, "invalid_message"},
	}
	for _, tc := range invalid {
		t.Run(tc.name, func(t *testing.T) {
			_, perr := parseClientMessage([]byte(tc.raw))
			if perr == nil {
				t.Fatalf("invalid payload accepted: %s", tc.raw)
			}
			if perr.code != tc.code {
				t.Fatalf("code=%q want %q (%s)", perr.code, tc.code, perr.message)
			}
		})
	}

	// Room code alphabet has 32 symbols, excluding ambiguous I/O/0/1.
	if len(roomAlphabet) != 32 || strings.ContainsAny(roomAlphabet, "IO01") {
		t.Fatalf("bad room alphabet: %q len=%d", roomAlphabet, len(roomAlphabet))
	}
	normCases := []struct {
		in   string
		want string
		ok   bool
	}{
		{"abc234", "ABC234", true},
		{"ABC234", "ABC234", true},
		{"ABC23I", "", false},
		{"ABC23O", "", false},
		{"ABC230", "", false},
		{"ABC231", "", false},
		{"ABC23", "", false},
		{"ABC2345", "", false},
		{" ABC23", "", false},
		{"abc23!", "", false},
		{"中文AB2", "", false},
	}
	for _, tc := range normCases {
		got, ok := normalizeRoomCode(tc.in)
		if got != tc.want || ok != tc.ok {
			t.Fatalf("normalizeRoomCode(%q)=(%q,%v) want (%q,%v)", tc.in, got, ok, tc.want, tc.ok)
		}
	}
	seen := make(map[string]struct{}, 200)
	for i := 0; i < 200; i++ {
		code, err := generateRoomCode()
		if err != nil {
			t.Fatalf("generateRoomCode: %v", err)
		}
		if len(code) != roomCodeLen {
			t.Fatalf("generated code %q length=%d", code, len(code))
		}
		for j := 0; j < len(code); j++ {
			if strings.IndexByte(roomAlphabet, code[j]) < 0 {
				t.Fatalf("generated code %q has invalid symbol %q", code, code[j])
			}
		}
		seen[code] = struct{}{}
	}
	if len(seen) < 195 {
		t.Fatalf("room code generator has suspiciously low variety: %d/200 unique", len(seen))
	}
}

func TestSlowClientQueueAbortsConnection(t *testing.T) {
	c := &wsClient{
		send: make(chan outbound, 1),
		done: make(chan struct{}),
	}
	if !c.enqueue([]byte("first")) {
		t.Fatal("first queued message rejected")
	}
	if c.enqueue([]byte("second")) {
		t.Fatal("enqueue accepted when bounded queue was full")
	}
	select {
	case <-c.done:
	default:
		t.Fatal("full queue did not abort the slow client")
	}
	if c.enqueue([]byte("third")) {
		t.Fatal("aborted client accepted a message")
	}
}

// Regression for the independent security review finding: a connection that
// was unlinked by kick/ban must not be able to create or join a room from a
// buffered read-pump frame before its error+Close is flushed. Such a ghost
// membership would survive readPump's deferred removeClient and permanently
// occupy a room slot / block the account's future joins.
func TestRemovedClientCannotReenterRoomBeforeClose(t *testing.T) {
	cfg := DefaultConfig()
	h := newHub(cfg, discardLogger())
	now := time.Now()
	ghost := newWSClient(h, User{ID: 1, Username: "Ghost_One"}, "203.0.113.1", nil, now)
	stayer := newWSClient(h, User{ID: 2, Username: "Stayer_Two"}, "203.0.113.2", nil, now)
	if h.reserve(ghost.ip) != reserveOK || h.reserve(stayer.ip) != reserveOK {
		t.Fatal("reserve failed")
	}
	if !h.addReserved(ghost) || !h.addReserved(stayer) {
		t.Fatal("addReserved failed")
	}
	h.createRoom(ghost)
	h.mu.Lock()
	if len(h.rooms) != 1 {
		h.mu.Unlock()
		t.Fatalf("rooms after create=%d want 1", len(h.rooms))
	}
	code := ""
	for k := range h.rooms {
		code = k
	}
	h.mu.Unlock()
	h.joinRoom(stayer, code)

	if closed := h.DisconnectUser(1, "kicked", "你已被管理员移出", "kicked", wsCloseKicked); closed != 1 {
		t.Fatalf("DisconnectUser closed=%d want 1", closed)
	}
	// Simulate frames the read pump could still process after DisconnectUser
	// removed ghost from h.clients but before the write pump closes the socket.
	h.createRoom(ghost)
	h.joinRoom(ghost, code)
	h.leaveRoom(ghost)
	h.applyState(ghost, clientMessage{typ: "state", seq: 1, pos: [3]float64{9, 9, 9}, anim: "idle"}, now.Add(time.Millisecond))
	// Simulate readPump's deferred removal: must be idempotent and still clean.
	h.removeClient(ghost)

	h.mu.Lock()
	defer h.mu.Unlock()
	if !ghost.removed.Load() {
		t.Fatal("ghost client was not marked removed")
	}
	if len(h.clients) != 1 {
		t.Fatalf("clients=%d want 1 (only stayer)", len(h.clients))
	}
	if _, ok := h.clients[stayer]; !ok {
		t.Fatal("stayer was removed by ghost cleanup")
	}
	if h.total != 1 {
		t.Fatalf("total connections=%d want 1", h.total)
	}
	rm := h.rooms[code]
	if rm == nil || len(rm.members) != 1 || rm.members[2] == nil || rm.members[1] != nil {
		t.Fatalf("ghost room membership survived: %+v rooms=%d", rm, len(h.rooms))
	}
	if len(h.rooms) != 1 || len(h.userRooms) != 1 {
		t.Fatalf("ghost room/account mapping survived: rooms=%d userRooms=%d", len(h.rooms), len(h.userRooms))
	}
	if _, exists := h.userRooms[1]; exists {
		t.Fatal("removed account still mapped to a room")
	}
	if h.userRooms[2] != rm {
		t.Fatal("stayer's room mapping was damaged")
	}
	if stayer.room != rm || stayer.member == nil || rm.members[2] != stayer.member {
		t.Fatal("stayer membership inconsistent after ghost cleanup")
	}
}
