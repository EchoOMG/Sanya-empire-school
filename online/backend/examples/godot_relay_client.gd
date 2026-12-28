# Sanya Campus Online - Godot 4.3+ WebSocket relay client reference.
#
# NOT EXECUTED in the backend build environment (no Godot editor there); treat it
# as an integration example and test it in your Godot project before shipping.
#
# Native/editor desktop builds: HTTPRequest reads Set-Cookie (including
# __Host-sid) and WebSocketPeer.handshake_headers sends it on the upgrade.
# Web export: browsers own the HttpOnly cookie and attach it to same-origin
# HTTP + WebSocket automatically; do NOT set Cookie manually in that build.
#
# The relay only relays account/room state. ALL map, rendering, animation and
# physics/gameplay authority stays in the Godot client.
extends Node
class_name RelayClient

signal authenticated(user_id: int, username: String)
signal welcome(user_id: int, username: String)
signal room_created(room_code: String)
signal room_joined(room_code: String, members: Array)
signal peer_joined(member: Dictionary)
signal peer_left(user_id: int)
signal state_received(from_id: int, from_name: String, seq: int, pos: Vector3, yaw_degrees: float, anim: String)
signal server_error(code: String, message_text: String)
signal pong
signal disconnected

const SEND_INTERVAL_SEC := 0.05 # 20 Hz max; server allows burst 20 + 20/s

var base_url: String = ""
var _http: HTTPRequest
var _ws: WebSocketPeer
var _cookie_header: String = ""   # native only: "__Host-sid=<token>"
var _next_seq: int = 0
var _last_state_at: float = -1.0
var _was_open: bool = false
var _pending_path: String = ""


func _ready() -> void:
	_http = HTTPRequest.new()
	add_child(_http)
	_http.request_completed.connect(_on_http_completed)


func set_base_url(url: String) -> void:
	base_url = url.trim_suffix("/")


func register(username: String, password: String) -> void:
	_request_auth("/api/auth/register", username, password)


func login(username: String, password: String) -> void:
	_request_auth("/api/auth/login", username, password)


func logout() -> void:
	if base_url == "":
		server_error.emit("no_base_url", "Call set_base_url first")
		return
	_pending_path = "/api/auth/logout"
	var headers := PackedStringArray(["Content-Type: application/json"])
	if _cookie_header != "" and not OS.has_feature("web"):
		headers.append("Cookie: " + _cookie_header)
	headers.append("Origin: " + base_url)
	var err := _http.request(base_url + "/api/auth/logout", headers, HTTPClient.METHOD_POST, "{}")
	if err != OK:
		server_error.emit("http_request", "HTTPRequest.request failed: %d" % err)


func _request_auth(path: String, username: String, password: String) -> void:
	if base_url == "":
		server_error.emit("no_base_url", "Call set_base_url first")
		return
	_pending_path = path
	var body := JSON.stringify({"username": username, "password": password})
	var headers := PackedStringArray(["Content-Type: application/json", "Origin: " + base_url])
	var err := _http.request(base_url + path, headers, HTTPClient.METHOD_POST, body)
	if err != OK:
		server_error.emit("http_request", "HTTPRequest.request failed: %d" % err)


func _on_http_completed(result: int, response_code: int, headers: PackedStringArray, body: PackedByteArray) -> void:
	if result != HTTPRequest.RESULT_SUCCESS:
		server_error.emit("http_transport", "HTTP result %d" % result)
		return
	var data: Variant = JSON.parse_string(body.get_string_from_utf8())
	var dict: Dictionary = {}
	if typeof(data) == TYPE_DICTIONARY:
		dict = data
	if _pending_path == "/api/auth/logout":
		if response_code == 204:
			_cookie_header = ""
			_close_ws()
		else:
			server_error.emit(str(dict.get("error", "logout_failed")), str(dict.get("message", "logout failed")))
		_pending_path = ""
		return
	if response_code == 200 or response_code == 201:
		# Native: capture the cookie. Web: browser already stored it HttpOnly;
		# Set-Cookie is not readable from JS, so _cookie_header stays empty.
		if not OS.has_feature("web"):
			for h in headers:
				if h.to_lower().begins_with("set-cookie:"):
					var first := h.substr(11).strip_edges().get_slice(";", 0).strip_edges()
					if first.begins_with("__Host-sid="):
						_cookie_header = first
		var user: Dictionary = dict.get("user", {})
		authenticated.emit(int(user.get("id", 0)), str(user.get("username", "")))
		_pending_path = ""
		connect_ws()
	else:
		server_error.emit(str(dict.get("error", "auth_failed")), str(dict.get("message", "authentication failed")))
	_pending_path = ""


func connect_ws() -> void:
	if base_url == "":
		server_error.emit("no_base_url", "Call set_base_url first")
		return
	_close_ws()
	_ws = WebSocketPeer.new()
	# Web export: browser supplies Origin + HttpOnly cookie; cannot set Cookie here.
	if not OS.has_feature("web") and _cookie_header != "":
		_ws.handshake_headers = PackedStringArray(["Cookie: " + _cookie_header])
	var ws_url := base_url.replace("https://", "wss://").replace("http://", "ws://") + "/ws"
	var err := _ws.connect_to_url(ws_url)
	if err != OK:
		server_error.emit("ws_connect", "connect_to_url failed: %d" % err)
		return
	_next_seq = 0
	_last_state_at = -1.0
	_was_open = false


func _close_ws() -> void:
	if _ws != null and _ws.get_ready_state() != WebSocketPeer.STATE_CLOSED:
		_ws.close(1000, "client close")
		_ws.poll()


func _process(_delta: float) -> void:
	if _ws == null:
		return
	_ws.poll()
	var ready_state := _ws.get_ready_state()
	if ready_state == WebSocketPeer.STATE_OPEN:
		_was_open = true
		while _ws.get_available_packet_count() > 0:
			_dispatch(_ws.get_packet().get_string_from_utf8())
	elif ready_state == WebSocketPeer.STATE_CLOSED and _was_open:
		_was_open = false
		disconnected.emit()


func _send_dict(message: Dictionary) -> bool:
	if _ws == null or _ws.get_ready_state() != WebSocketPeer.STATE_OPEN:
		server_error.emit("not_connected", "WebSocket is not open")
		return false
	var err := _ws.send_text(JSON.stringify(message))
	if err != OK:
		server_error.emit("ws_send", "send_text failed: %d" % err)
		return false
	return true


func create_room() -> void:
	_send_dict({"type": "create_room"})


func join_room(room_code: String) -> void:
	_send_dict({"type": "join_room", "roomCode": room_code})


func leave_room() -> void:
	_send_dict({"type": "leave_room"})


func send_ping() -> void:
	_send_dict({"type": "ping"})


# Call every physics/process tick while in a room; this helper throttles to 20 Hz.
# seq increments for EVERY sent state, even if the server rejects that state.
func send_state_if_due(pos: Vector3, yaw_degrees: float, anim: String = "idle") -> bool:
	var now := Time.get_ticks_msec() / 1000.0
	if _last_state_at >= 0.0 and now - _last_state_at < SEND_INTERVAL_SEC:
		return false
	_last_state_at = now
	_next_seq += 1
	_send_dict({
		"type": "state",
		"seq": _next_seq,
		"pos": [pos.x, pos.y, pos.z],
		"yaw": yaw_degrees,
		"anim": anim,
	})
	return true


func _dispatch(text: String) -> void:
	var parsed: Variant = JSON.parse_string(text)
	if typeof(parsed) != TYPE_DICTIONARY:
		server_error.emit("bad_server_message", "non-object JSON from server")
		return
	var msg: Dictionary = parsed
	match str(msg.get("type", "")):
		"welcome":
			_next_seq = 0
			welcome.emit(int(msg.get("userId", 0)), str(msg.get("username", "")))
		"room_created":
			room_created.emit(str(msg.get("roomCode", "")))
		"room_joined":
			room_joined.emit(str(msg.get("roomCode", "")), msg.get("members", []))
		"peer_joined":
			peer_joined.emit(msg.get("member", {}))
		"peer_left":
			peer_left.emit(int(msg.get("userId", 0)))
		"state":
			var raw_pos: Array = msg.get("pos", [0, 0, 0])
			if raw_pos.size() == 3:
				var p := Vector3(float(raw_pos[0]), float(raw_pos[1]), float(raw_pos[2]))
				state_received.emit(int(msg.get("from", 0)), str(msg.get("name", "")), int(msg.get("seq", 0)), p, float(msg.get("yaw", 0.0)), str(msg.get("anim", "idle")))
		"pong":
			pong.emit()
		"error":
			server_error.emit(str(msg.get("code", "error")), str(msg.get("message", "")))
		_:
			server_error.emit("unknown_server_type", "unhandled message type: " + str(msg.get("type", "")))
