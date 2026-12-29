package relay

import (
	"encoding/json"
	"log/slog"
	"math"
	"sort"
	"sync"
	"sync/atomic"
	"time"

	"github.com/gorilla/websocket"
)

const (
	wsWriteWait      = 5 * time.Second
	wsPongWait       = 60 * time.Second
	wsPingPeriod     = 25 * time.Second
	wsSendQueue      = 64
	wsNonStateBurst  = 40
	wsNonStateRefill = 20
	wsKickGrace      = 300 * time.Millisecond
	wsCloseKicked    = 4001
	wsCloseBanned    = 4003
)

// moveTracker limits sustained movement to maxSpeed with a burst budget.
// lastPos is the last accepted position; lastTime is the last budget refill
// checkpoint (advanced on rejects too, so time is never credited twice).
type moveTracker struct {
	initialized bool
	lastPos     [3]float64
	lastTime    time.Time
	budget      float64
	maxSpeed    float64
	burst       float64
}

func newMoveTracker(maxSpeed, burst float64) moveTracker {
	return moveTracker{maxSpeed: maxSpeed, burst: burst}
}

func (m *moveTracker) reset() {
	m.initialized = false
	m.lastPos = [3]float64{}
	m.lastTime = time.Time{}
	m.budget = 0
}

func (m *moveTracker) allow(pos [3]float64, now time.Time) bool {
	if !m.initialized {
		m.initialized = true
		m.lastPos = pos
		m.lastTime = now
		m.budget = m.burst
		return true
	}
	if now.Before(m.lastTime) {
		now = m.lastTime
	}
	elapsed := now.Sub(m.lastTime).Seconds()
	m.budget = math.Min(m.burst, m.budget+elapsed*m.maxSpeed)
	m.lastTime = now
	dx := pos[0] - m.lastPos[0]
	dy := pos[1] - m.lastPos[1]
	dz := pos[2] - m.lastPos[2]
	dist := math.Sqrt(dx*dx + dy*dy + dz*dz)
	if dist > m.budget+1e-9 {
		return false
	}
	m.budget -= dist
	if m.budget < 0 {
		m.budget = 0
	}
	m.lastPos = pos
	return true
}

type room struct {
	code    string
	members map[int64]*member
}

type member struct {
	conn  *wsClient
	user  User
	state *wsStateView
}

type wsClient struct {
	hub        *Hub
	conn       *websocket.Conn
	user       User
	ip         string
	send       chan outbound
	done       chan struct{}
	closeOnce  sync.Once
	stateLimit tokenBucket
	cmdLimit   tokenBucket
	move       moveTracker
	lastSeq    int64
	// removed is set (under hub.mu) as soon as a connection is revoked or
	// unregistered. The read pump checks it without hub.mu and drops any
	// frames that arrive before the error/Close handshake finishes.
	removed atomic.Bool

	// room/member are guarded by hub.mu.
	room   *room
	member *member
}

type outbound struct {
	data        []byte
	closeCode   int
	closeReason string
}

func newWSClient(h *Hub, user User, ip string, conn *websocket.Conn, now time.Time) *wsClient {
	return &wsClient{
		hub:        h,
		conn:       conn,
		user:       user,
		ip:         ip,
		send:       make(chan outbound, wsSendQueue),
		done:       make(chan struct{}),
		stateLimit: newTokenBucket(h.cfg.WSStateBurst, h.cfg.WSStateRefill, now),
		cmdLimit:   newTokenBucket(wsNonStateBurst, wsNonStateRefill, now),
		move:       newMoveTracker(h.cfg.MoveMaxSpeed, h.cfg.MoveBurst),
	}
}

func (c *wsClient) abort() {
	c.closeOnce.Do(func() {
		close(c.done)
		if c.conn != nil {
			_ = c.conn.Close()
		}
	})
}

// enqueue never blocks the hub. A full queue means the peer is too slow and
// the connection is aborted; its read loop then unregisters and frees the room.
func (c *wsClient) enqueue(msg []byte) bool {
	return c.enqueueOutbound(outbound{data: msg})
}

func (c *wsClient) enqueueOutbound(out outbound) bool {
	select {
	case <-c.done:
		return false
	default:
	}
	select {
	case c.send <- out:
		return true
	default:
		select {
		case <-c.done:
			return false
		default:
			c.abort()
			return false
		}
	}
}

// gracefulKick queues the final error JSON followed by a WebSocket Close frame.
// The write pump handles it in order. If the queue is full, or the peer is too
// slow to flush within wsKickGrace, the TCP connection is aborted forcibly.
func (c *wsClient) gracefulKick(errJSON []byte, closeCode int, closeReason string) {
	select {
	case <-c.done:
		return
	default:
	}
	timer := time.AfterFunc(wsKickGrace, c.abort)
	out := outbound{data: errJSON, closeCode: closeCode, closeReason: closeReason}
	select {
	case c.send <- out:
		return
	default:
		timer.Stop()
		if c.conn != nil {
			_ = c.conn.WriteControl(websocket.CloseMessage,
				websocket.FormatCloseMessage(closeCode, closeReason), time.Now().Add(50*time.Millisecond))
		}
		c.abort()
	}
}

func (c *wsClient) sendError(code, message string) {
	c.enqueue(encodeMessage(wsErrorMsg{Type: "error", Code: code, Message: message}))
}

func encodeMessage(v any) []byte {
	b, err := json.Marshal(v)
	if err != nil {
		return []byte(`{"type":"error","code":"internal_error","message":"服务内部错误"}`)
	}
	return b
}

type reserveResult int

const (
	reserveOK reserveResult = iota
	reserveClosed
	reservePerIP
	reserveTotal
)

// Hub owns rooms, connection counts and last-known room state. It is the only
// component that mutates room membership, always under mu.
type Hub struct {
	cfg  Config
	log  *slog.Logger
	mu   sync.Mutex
	wg   sync.WaitGroup
	once sync.Once

	closed    bool
	clients   map[*wsClient]struct{}
	rooms     map[string]*room
	userRooms map[int64]*room // at most one room membership per account
	ipCounts  map[string]int
	total     int
}

func newHub(cfg Config, log *slog.Logger) *Hub {
	return &Hub{
		cfg:       cfg,
		log:       log,
		clients:   make(map[*wsClient]struct{}),
		rooms:     make(map[string]*room),
		userRooms: make(map[int64]*room),
		ipCounts:  make(map[string]int),
	}
}

// reserve atomically checks both connection limits and reserves one slot
// before the WebSocket upgrade, so concurrent handshakes cannot overshoot.
func (h *Hub) reserve(ip string) reserveResult {
	h.mu.Lock()
	defer h.mu.Unlock()
	if h.closed {
		return reserveClosed
	}
	if h.ipCounts[ip] >= h.cfg.WSMaxPerIP {
		return reservePerIP
	}
	if h.total >= h.cfg.WSMaxTotal {
		return reserveTotal
	}
	h.ipCounts[ip]++
	h.total++
	return reserveOK
}

func (h *Hub) releaseLocked(ip string) {
	if h.total > 0 {
		h.total--
	}
	if n := h.ipCounts[ip] - 1; n > 0 {
		h.ipCounts[ip] = n
	} else {
		delete(h.ipCounts, ip)
	}
}

func (h *Hub) releaseReservation(ip string) {
	h.mu.Lock()
	h.releaseLocked(ip)
	h.mu.Unlock()
}

func (h *Hub) addReserved(c *wsClient) bool {
	h.mu.Lock()
	defer h.mu.Unlock()
	if h.closed {
		h.releaseLocked(c.ip)
		return false
	}
	c.removed.Store(false)
	h.clients[c] = struct{}{}
	h.wg.Add(2) // read pump (run inline) + write pump goroutine
	return true
}

// activeLocked reports whether c may still mutate hub/room state. Caller must
// hold h.mu. A connection is inactive as soon as it is unlinked or the hub is
// closing, even though its read pump may still see buffered frames until the
// write pump flushes error+Close or the kick grace timer aborts the socket.
func (h *Hub) activeLocked(c *wsClient) bool {
	if h.closed || c.removed.Load() {
		return false
	}
	_, ok := h.clients[c]
	return ok
}

// unlinkLocked idempotently removes c from presence and room state and marks
// it removed. Caller must hold h.mu. It returns true only if c was present in
// h.clients (so connection counters were decremented exactly once).
func (h *Hub) unlinkLocked(c *wsClient) bool {
	c.removed.Store(true)
	wasActive := false
	if _, ok := h.clients[c]; ok {
		delete(h.clients, c)
		h.releaseLocked(c.ip)
		wasActive = true
	}
	// Always call detach: it is idempotent and guarantees no room membership
	// can survive even if a future path removed the client from h.clients first.
	h.detachLocked(c)
	return wasActive
}

// kickClient removes only this connection from hub state and closes it. It is
// used for post-upgrade revalidation rejection; h.run must still be called so
// the two addReserved wait-group entries are released.
func (h *Hub) kickClient(c *wsClient, errCode, errMessage, closeReason string, closeCode int) {
	h.mu.Lock()
	h.unlinkLocked(c)
	h.mu.Unlock()
	c.gracefulKick(encodeMessage(wsErrorMsg{Type: "error", Code: errCode, Message: errMessage}), closeCode, closeReason)
}

// DisconnectUser atomically removes all live connections of one account from
// presence and room state (so admin snapshots drop immediately), broadcasts
// peer_left through detachLocked, then queues error + Close to each socket.
// Returns the number of connections closed. Lock order: only hub.mu, never DB.
func (h *Hub) DisconnectUser(userID int64, errCode, errMessage, closeReason string, closeCode int) int {
	errJSON := encodeMessage(wsErrorMsg{Type: "error", Code: errCode, Message: errMessage})
	h.mu.Lock()
	var targets []*wsClient
	for c := range h.clients {
		if c.user.ID != userID {
			continue
		}
		if h.unlinkLocked(c) {
			targets = append(targets, c)
		}
	}
	h.mu.Unlock()
	for _, c := range targets {
		c.gracefulKick(errJSON, closeCode, closeReason)
	}
	return len(targets)
}

// DisconnectAllPlayers atomically unlinks every live player WebSocket from the
// Hub (presence counters drop to zero, rooms are detached with peer_left) and
// then queues error + Close to every connection. It is used by the global
// service-offline kill switch. As with DisconnectUser, removed connections drop
// any buffered frames and cannot re-enter rooms while the Close is in flight.
func (h *Hub) DisconnectAllPlayers(errCode, errMessage, closeReason string, closeCode int) int {
	errJSON := encodeMessage(wsErrorMsg{Type: "error", Code: errCode, Message: errMessage})
	h.mu.Lock()
	var targets []*wsClient
	for c := range h.clients {
		if h.unlinkLocked(c) {
			targets = append(targets, c)
		}
	}
	h.mu.Unlock()
	for _, c := range targets {
		c.gracefulKick(errJSON, closeCode, closeReason)
	}
	return len(targets)
}

// UserPresence is the online footprint of one account in Hub snapshots.
type UserPresence struct {
	Connections int
	InRoom      bool
	RoomCode    string
}

// PresenceSnapshot returns a consistent copy of online counts and per-user
// presence. onlineUsers = distinct authenticated accounts with >=1 WS.
func (h *Hub) PresenceSnapshot() (connected map[int64]UserPresence, onlineConnections, inRoomUsers, roomCount int) {
	h.mu.Lock()
	defer h.mu.Unlock()
	connected = make(map[int64]UserPresence)
	for c := range h.clients {
		p := connected[c.user.ID]
		p.Connections++
		if c.room != nil && c.member != nil && c.room.members[c.user.ID] == c.member {
			p.InRoom = true
			p.RoomCode = c.room.code
		}
		connected[c.user.ID] = p
	}
	return connected, len(h.clients), len(h.userRooms), len(h.rooms)
}

// run blocks until c's read loop exits, then removes it from all hub state.
func (h *Hub) run(c *wsClient) {
	go func() {
		defer h.wg.Done()
		c.writePump()
	}()
	defer h.wg.Done()
	h.readPump(c)
}

func (h *Hub) readPump(c *wsClient) {
	defer h.removeClient(c)
	conn := c.conn
	conn.SetReadLimit(h.cfg.WSMaxMessage)
	_ = conn.SetReadDeadline(time.Now().Add(wsPongWait))
	conn.SetPongHandler(func(string) error {
		return conn.SetReadDeadline(time.Now().Add(wsPongWait))
	})

	for {
		mt, raw, err := conn.ReadMessage()
		if err != nil {
			return
		}
		// A revoked client may still have frames buffered before the queued
		// error+Close is flushed (or the kick grace timer fires). Drop them
		// without touching room/state; the hub methods also re-check under h.mu.
		if c.removed.Load() {
			continue
		}
		now := time.Now()
		if mt != websocket.TextMessage {
			c.sendError("invalid_message", "只接受文本 JSON 消息")
			continue
		}
		msg, perr := parseClientMessage(raw)
		if perr != nil {
			c.sendError(perr.code, perr.message)
			continue
		}
		if msg.typ == "state" {
			if msg.seq <= c.lastSeq {
				c.sendError("bad_seq", "seq 必须在本连接内严格递增")
				continue
			}
			c.lastSeq = msg.seq
			if !c.stateLimit.allow(now) {
				c.sendError("rate_limited", "state 发送频率超过限制")
				continue
			}
			h.applyState(c, msg, now)
			continue
		}
		if !c.cmdLimit.allow(now) {
			c.sendError("rate_limited", "消息发送频率超过限制")
			continue
		}
		switch msg.typ {
		case "ping":
			c.enqueue([]byte(`{"type":"pong"}`))
		case "create_room":
			h.createRoom(c)
		case "join_room":
			h.joinRoom(c, msg.roomCode)
		case "leave_room":
			h.leaveRoom(c)
		}
	}
}

func (h *Hub) removeClient(c *wsClient) {
	h.mu.Lock()
	// Idempotent: always ensure no room membership survives, even if another
	// path already unlinked this client from h.clients (kick/ban/revalidation).
	h.unlinkLocked(c)
	h.mu.Unlock()
	c.abort()
}

// detachLocked removes a client's room membership and announces peer_left.
// Caller must hold h.mu.
func (h *Hub) detachLocked(c *wsClient) {
	rm := c.room
	c.room = nil
	c.member = nil
	if rm == nil {
		return
	}
	if mb := rm.members[c.user.ID]; mb != nil && mb.conn == c {
		delete(rm.members, c.user.ID)
	}
	if h.userRooms[c.user.ID] == rm {
		delete(h.userRooms, c.user.ID)
	}
	raw := encodeMessage(wsPeerLeft{Type: "peer_left", UserID: c.user.ID})
	for _, mb := range rm.members {
		mb.conn.enqueue(raw)
	}
	if len(rm.members) == 0 && h.rooms[rm.code] == rm {
		delete(h.rooms, rm.code)
	}
}

func (h *Hub) createRoom(c *wsClient) {
	h.mu.Lock()
	if !h.activeLocked(c) {
		h.mu.Unlock()
		return
	}
	if c.room != nil || h.userRooms[c.user.ID] != nil {
		h.mu.Unlock()
		c.sendError("already_in_room", "请先离开当前房间")
		return
	}
	code := ""
	for i := 0; i < 8; i++ {
		candidate, err := generateRoomCode()
		if err != nil {
			h.mu.Unlock()
			h.log.Error("room code generation failed", "err", err)
			c.sendError("internal_error", "服务内部错误")
			return
		}
		if h.rooms[candidate] == nil {
			code = candidate
			break
		}
	}
	if code == "" {
		h.mu.Unlock()
		h.log.Error("room code collision retries exhausted")
		c.sendError("internal_error", "服务内部错误")
		return
	}
	rm := &room{code: code, members: make(map[int64]*member)}
	mb := &member{conn: c, user: c.user}
	rm.members[c.user.ID] = mb
	h.rooms[code] = rm
	h.userRooms[c.user.ID] = rm
	c.room = rm
	c.member = mb
	c.move.reset()
	c.enqueue(encodeMessage(wsRoomCreated{Type: "room_created", RoomCode: code}))
	h.mu.Unlock()
}

func (h *Hub) joinRoom(c *wsClient, rawCode string) {
	code, valid := normalizeRoomCode(rawCode)
	if !valid {
		c.sendError("invalid_room_code", "房间码必须是 6 位字母数字（不含 I/O/0/1）")
		return
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	if !h.activeLocked(c) {
		return
	}
	if c.room != nil || h.userRooms[c.user.ID] != nil {
		c.sendError("already_in_room", "请先离开当前房间")
		return
	}
	rm := h.rooms[code]
	if rm == nil {
		c.sendError("room_not_found", "房间不存在或已销毁")
		return
	}
	if len(rm.members) >= maxRoomSize {
		c.sendError("room_full", "房间已满（最多 8 人）")
		return
	}
	mb := &member{conn: c, user: c.user}
	rm.members[c.user.ID] = mb
	h.userRooms[c.user.ID] = rm
	c.room = rm
	c.member = mb
	c.move.reset()

	members := make([]wsMember, 0, len(rm.members))
	for _, m := range rm.members {
		members = append(members, wsMember{UserID: m.user.ID, Username: m.user.Username, State: m.state})
	}
	sort.Slice(members, func(i, j int) bool { return members[i].UserID < members[j].UserID })
	c.enqueue(encodeMessage(wsRoomJoined{Type: "room_joined", RoomCode: code, Members: members}))

	peerRaw := encodeMessage(wsPeerJoined{
		Type:   "peer_joined",
		Member: wsMember{UserID: c.user.ID, Username: c.user.Username},
	})
	for uid, m := range rm.members {
		if uid == c.user.ID {
			continue
		}
		m.conn.enqueue(peerRaw)
	}
}

func (h *Hub) leaveRoom(c *wsClient) {
	h.mu.Lock()
	if !h.activeLocked(c) {
		h.mu.Unlock()
		return
	}
	if c.room == nil {
		h.mu.Unlock()
		c.sendError("not_in_room", "当前不在房间中")
		return
	}
	h.detachLocked(c)
	h.mu.Unlock()
}

func (h *Hub) applyState(c *wsClient, msg clientMessage, now time.Time) {
	h.mu.Lock()
	defer h.mu.Unlock()
	if !h.activeLocked(c) {
		return
	}
	rm := c.room
	if rm == nil {
		c.sendError("not_in_room", "当前不在房间中")
		return
	}
	mb := rm.members[c.user.ID]
	if mb == nil || mb.conn != c {
		c.sendError("not_in_room", "当前不在房间中")
		return
	}
	if !c.move.allow(msg.pos, now) {
		c.sendError("speed_exceeded", "移动速度超过限制，状态未转发")
		return
	}
	mb.state = &wsStateView{Seq: msg.seq, Pos: msg.pos, Yaw: msg.yaw, Anim: msg.anim}
	raw := encodeMessage(wsStateMsg{
		Type: "state",
		From: c.user.ID,
		Name: c.user.Username,
		Seq:  msg.seq,
		Pos:  msg.pos,
		Yaw:  msg.yaw,
		Anim: msg.anim,
	})
	for uid, other := range rm.members {
		if uid == c.user.ID {
			continue
		}
		other.conn.enqueue(raw)
	}
}

func (c *wsClient) writePump() {
	ticker := time.NewTicker(wsPingPeriod)
	defer ticker.Stop()
	for {
		select {
		case <-c.done:
			return
		case out := <-c.send:
			_ = c.conn.SetWriteDeadline(time.Now().Add(wsWriteWait))
			if len(out.data) > 0 {
				if err := c.conn.WriteMessage(websocket.TextMessage, out.data); err != nil {
					c.abort()
					return
				}
			}
			if out.closeCode != 0 {
				_ = c.conn.WriteControl(websocket.CloseMessage,
					websocket.FormatCloseMessage(out.closeCode, out.closeReason), time.Now().Add(wsWriteWait))
				c.abort()
				return
			}
		case <-ticker.C:
			if err := c.conn.WriteControl(websocket.PingMessage, nil, time.Now().Add(wsWriteWait)); err != nil {
				c.abort()
				return
			}
		}
	}
}

// Close aborts every WebSocket connection, waits for its pumps to exit, and
// makes all later addReserved calls fail. It is idempotent.
func (h *Hub) Close() {
	h.once.Do(func() {
		h.mu.Lock()
		h.closed = true
		clients := make([]*wsClient, 0, len(h.clients))
		for c := range h.clients {
			c.removed.Store(true)
			clients = append(clients, c)
		}
		h.mu.Unlock()
		for _, c := range clients {
			c.abort()
		}
	})
	h.wg.Wait()
}
