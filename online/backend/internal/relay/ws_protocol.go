package relay

import (
	"bytes"
	"crypto/rand"
	"encoding/json"
	"errors"
	"io"
	"math"
	"strings"
)

const (
	roomAlphabet = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789" // 32 chars, no I/O/0/1
	roomCodeLen  = 6
	maxRoomSize  = 8
	protocolVer  = ProtocolVersion
)

type clientMessage struct {
	typ      string
	roomCode string
	seq      int64
	pos      [3]float64
	yaw      float64
	anim     string
}

type protoError struct {
	code    string
	message string
}

func (e *protoError) Error() string { return e.code }

func invalidMessage(message string) *protoError {
	return &protoError{code: "invalid_message", message: message}
}

// parseClientMessage enforces a flat JSON object, exact key set for each type,
// duplicate-key rejection and strict JSON types (no strings for numbers, no
// nulls, no trailing data).
func parseClientMessage(raw []byte) (clientMessage, *protoError) {
	fields, err := decodeStrictObject(raw)
	if err != nil {
		return clientMessage{}, &protoError{code: "invalid_json", message: "消息必须是合法、无重复字段的 JSON 对象"}
	}
	typ, ok := stringField(fields, "type")
	if !ok {
		return clientMessage{}, invalidMessage("缺少字符串字段 type")
	}
	m := clientMessage{typ: typ}
	switch typ {
	case "ping", "create_room", "leave_room":
		if len(fields) != 1 {
			return clientMessage{}, invalidMessage("该消息不接受额外字段")
		}
	case "join_room":
		if len(fields) != 2 {
			return clientMessage{}, invalidMessage("join_room 只允许 type 与 roomCode")
		}
		code, ok := stringField(fields, "roomCode")
		if !ok {
			return clientMessage{}, invalidMessage("缺少字符串字段 roomCode")
		}
		m.roomCode = code
	case "state":
		for k := range fields {
			switch k {
			case "type", "seq", "pos", "yaw", "anim":
			default:
				return clientMessage{}, invalidMessage("state 含未知字段")
			}
		}
		seqRaw, ok := fields["seq"]
		if !ok {
			return clientMessage{}, invalidMessage("缺少整数字段 seq")
		}
		seq, ok := strictInt(seqRaw)
		if !ok || seq < 1 {
			return clientMessage{}, invalidMessage("seq 必须是从 1 开始的整数")
		}
		posRaw, ok := fields["pos"]
		if !ok {
			return clientMessage{}, invalidMessage("缺少字段 pos")
		}
		pos, ok := strictPos(posRaw)
		if !ok {
			return clientMessage{}, invalidMessage("pos 必须是 [x,y,z] 三个有限数值，x/z∈[-1000,1000]，y∈[-100,1000]")
		}
		if yawRaw, exists := fields["yaw"]; exists {
			yaw, ok := strictFiniteNumber(yawRaw)
			if !ok {
				return clientMessage{}, invalidMessage("yaw 必须是有限数值")
			}
			m.yaw = yaw
		}
		m.anim = "idle"
		if _, exists := fields["anim"]; exists {
			anim, ok := stringField(fields, "anim")
			if !ok || (anim != "idle" && anim != "walk") {
				return clientMessage{}, invalidMessage("anim 只能是 idle 或 walk")
			}
			m.anim = anim
		}
		m.seq = seq
		m.pos = pos
	default:
		return clientMessage{}, invalidMessage("未知消息类型")
	}
	return m, nil
}

// decodeStrictObject keeps only top-level values and rejects duplicate keys,
// non-objects and trailing tokens. json.Unmarshal into a map would silently
// accept duplicates and trailing data.
func decodeStrictObject(raw []byte) (map[string]json.RawMessage, error) {
	dec := json.NewDecoder(bytes.NewReader(raw))
	tok, err := dec.Token()
	if err != nil {
		return nil, err
	}
	if d, ok := tok.(json.Delim); !ok || d != '{' {
		return nil, errors.New("not a JSON object")
	}
	fields := make(map[string]json.RawMessage, 5)
	for dec.More() {
		tok, err := dec.Token()
		if err != nil {
			return nil, err
		}
		key, ok := tok.(string)
		if !ok {
			return nil, errors.New("object key is not a string")
		}
		if _, dup := fields[key]; dup {
			return nil, errors.New("duplicate object key")
		}
		var val json.RawMessage
		if err := dec.Decode(&val); err != nil {
			return nil, err
		}
		fields[key] = val
	}
	tok, err = dec.Token()
	if err != nil {
		return nil, err
	}
	if d, ok := tok.(json.Delim); !ok || d != '}' {
		return nil, errors.New("unterminated object")
	}
	if _, err := dec.Token(); err != io.EOF {
		if err == nil {
			return nil, errors.New("trailing JSON value")
		}
		return nil, err
	}
	return fields, nil
}

func isJSONNull(raw []byte) bool {
	return bytes.Equal(bytes.TrimSpace(raw), []byte("null"))
}

func stringField(fields map[string]json.RawMessage, key string) (string, bool) {
	raw, ok := fields[key]
	if !ok || isJSONNull(raw) {
		return "", false
	}
	var s string
	if err := json.Unmarshal(raw, &s); err != nil {
		return "", false
	}
	return s, true
}

func strictInt(raw json.RawMessage) (int64, bool) {
	if len(raw) == 0 || isJSONNull(raw) {
		return 0, false
	}
	var n int64
	if err := json.Unmarshal(raw, &n); err != nil {
		return 0, false
	}
	return n, true
}

func strictFiniteNumber(raw json.RawMessage) (float64, bool) {
	if len(raw) == 0 || isJSONNull(raw) {
		return 0, false
	}
	var n float64
	if err := json.Unmarshal(raw, &n); err != nil || math.IsNaN(n) || math.IsInf(n, 0) {
		return 0, false
	}
	return n, true
}

func strictPos(raw json.RawMessage) ([3]float64, bool) {
	var out [3]float64
	if len(raw) == 0 || isJSONNull(raw) {
		return out, false
	}
	var vals []float64
	if err := json.Unmarshal(raw, &vals); err != nil || len(vals) != 3 {
		return out, false
	}
	for _, v := range vals {
		if math.IsNaN(v) || math.IsInf(v, 0) {
			return out, false
		}
	}
	if vals[0] < -1000 || vals[0] > 1000 || vals[1] < -100 || vals[1] > 1000 || vals[2] < -1000 || vals[2] > 1000 {
		return out, false
	}
	out = [3]float64{vals[0], vals[1], vals[2]}
	return out, true
}

func normalizeRoomCode(raw string) (string, bool) {
	if len(raw) != roomCodeLen {
		return "", false
	}
	out := make([]byte, roomCodeLen)
	for i := 0; i < roomCodeLen; i++ {
		c := raw[i]
		if c >= 'a' && c <= 'z' {
			c -= 'a' - 'A'
		}
		if strings.IndexByte(roomAlphabet, c) < 0 {
			return "", false
		}
		out[i] = c
	}
	return string(out), true
}

// generateRoomCode uses crypto/rand. roomAlphabet has exactly 32 symbols, so
// masking with 31 is uniform (256 is divisible by 32).
func generateRoomCode() (string, error) {
	var buf [roomCodeLen]byte
	if _, err := rand.Read(buf[:]); err != nil {
		return "", err
	}
	for i := range buf {
		buf[i] = roomAlphabet[int(buf[i])&31]
	}
	return string(buf[:]), nil
}

type wsWelcome struct {
	Type     string `json:"type"`
	Protocol int    `json:"protocol"`
	UserID   int64  `json:"userId"`
	Username string `json:"username"`
}

type wsRoomCreated struct {
	Type     string `json:"type"`
	RoomCode string `json:"roomCode"`
}

type wsStateView struct {
	Seq  int64      `json:"seq"`
	Pos  [3]float64 `json:"pos"`
	Yaw  float64    `json:"yaw"`
	Anim string     `json:"anim"`
}

type wsMember struct {
	UserID   int64        `json:"userId"`
	Username string       `json:"username"`
	State    *wsStateView `json:"state,omitempty"`
}

type wsRoomJoined struct {
	Type     string     `json:"type"`
	RoomCode string     `json:"roomCode"`
	Members  []wsMember `json:"members"`
}

type wsPeerJoined struct {
	Type   string   `json:"type"`
	Member wsMember `json:"member"`
}

type wsPeerLeft struct {
	Type   string `json:"type"`
	UserID int64  `json:"userId"`
}

type wsStateMsg struct {
	Type string     `json:"type"`
	From int64      `json:"from"`
	Name string     `json:"name"`
	Seq  int64      `json:"seq"`
	Pos  [3]float64 `json:"pos"`
	Yaw  float64    `json:"yaw"`
	Anim string     `json:"anim"`
}

type wsPong struct {
	Type string `json:"type"`
}

type wsErrorMsg struct {
	Type    string `json:"type"`
	Code    string `json:"code"`
	Message string `json:"message"`
}
