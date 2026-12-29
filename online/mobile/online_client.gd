extends Node
## 校园在线客户端：账号 / 房间中继（HTTP + WebSocket）。
## 仅负责网络、协议状态与 10Hz 位置上报；地图渲染、移动与碰撞完全留在本机游戏。
## Web：同源 __Host-sid Cookie 由浏览器自动携带（HTTP fetch 默认 same-origin；WS 同源握手），
##      本模块绝不读取或手写 Cookie；native/dev：HTTPRequest 捕获 Set-Cookie，WS 用 handshake_headers。

signal notice(kind: String, text: String)                # kind: info / success / error
signal state_changed()                                    # 任何会影响 UI 的状态变化
signal auth_succeeded()                                   # 登录/注册成功（UI 清空密码框）
signal room_snapshot(self_id: int, members: Array, states: Array)  # 全量替换房间成员及已有状态
signal peer_joined(user_id: int, username: String)
signal peer_left(user_id: int)
signal remote_state(from_id: int, name: String, seq: int, pos: Vector3, yaw: float, anim: String)
signal remote_cleared()                                   # 清除自己视角全部远程 avatar

const STATE_INTERVAL_MS := 100        # 10 Hz
const TELEPORT_DISTANCE_M := 10.0     # 单步位移超过即触发离房重入同步
const BACKOFF_TABLE := [1, 2, 4, 8, 16, 30]
const ROOM_ALPHABET := "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"
const WS_CONNECT_TIMEOUT_MS := 8000
const WS_WELCOME_TIMEOUT_MS := 6000
const MAX_ROOM_MEMBERS := 8
const BANNED_STORE_KEY := "sanya_online_banned_user"
const SERVICE_POLL_INTERVAL_MS := 3000

var base_url: String = ""
var is_web: bool = false

# ---- 账号 ----
var logged_in: bool = false
var auth_busy: bool = false
var user_id: int = 0
var username: String = ""

# ---- P3 联机服务状态 / 强制登录门禁 ----
# 默认 "online" 仅用于直接构造客户端的旧单元/联调测试；正式入口 start() 会先置 checking 并探测 /api/service/status。
var service_state: String = "online"    # checking / online / offline / unavailable
var service_offline_since: String = ""
var service_poll_count: int = 0
var service_last_source: String = ""
var _service_poll_fail_count: int = 0

# ---- 管理处置（kick / ban）：停止自动重连，回到登录视图 ----
var _no_reconnect: bool = false
var _auth_invalid_reason: String = ""    # "" / "kicked" / "banned"
var _banned_username_cache: String = ""  # Web: 另写 localStorage，防刷新后 /api/me 残留恢复
var _auth_username_hint: String = ""     # 本次 HTTP 登录/注册尝试的用户名（非密码）

# ---- WebSocket / 重连 ----
var ws_state: String = "disconnected"   # disconnected / connecting / connected / reconnecting
var reconnect_attempt: int = 0
var reconnect_at_msec: int = 0
var rejoin_active: bool = false          # 已发出重新入房，等待 room_joined
var room_action_pending: bool = false    # create/join 已发出等待结果

# ---- 房间 ----
var in_room: bool = false                # 逻辑上在房中（断线重连期间仍保留原房间意图）
var room_code: String = ""
var members: Dictionary = {}             # userId(int) -> {userId, username}

# ---- 内部 ----
var _http: HTTPRequest
var _status_inflight: bool = false
var _status_purpose: String = ""          # startup / poll / probe
var _service_poll_next_msec: int = 0
var _service_boot_restore_done: bool = false
var _http_kind: String = "none"          # none / me / register / login / logout
var _cookie_header: String = ""          # 仅 native：__Host-sid=...
var _pending_logout_cookie: String = ""  # 仅 native：logout 请求仍须携带旧会话
var _pending_logout_notice: bool = false
var _logout_before: bool = false

var _ws: WebSocketPeer = null
var _ws_open: bool = false
var _welcome: bool = false
var _manual_close: bool = false
var _ws_connect_msec: int = 0
var _ws_open_msec: int = 0

var _next_seq: int = 0
var _last_state_send_msec: int = -1
var _state_paused: bool = false
var _has_last_tick_pos: bool = false
var _last_tick_pos: Vector3 = Vector3.ZERO
var _latest_pos: Vector3 = Vector3.ZERO
var _sync_sent_count: int = 0
var _remote_log_last_msec: Dictionary = {}

var _pending_action: String = ""         # "" / "create" / "join"
var _pending_join_code: String = ""
var _force_leave_retry: bool = false
var _rejoin_reason: String = ""          # "resync" / "reconnect"
var _rejoin_solo: bool = false
var _auto_create_on_room_lost: bool = false


func _ready() -> void:
	is_web = OS.has_feature("web")
	_http = HTTPRequest.new()
	_http.name = "OnlineHttpRequest"
	# Web 首次进入主循环时首帧渲染准备可能阻塞主线程 ~20s；HTTPRequest 的超时从 request() 起算，需留足余量。
	_http.timeout = 45.0
	_http.request_completed.connect(_on_http_completed)
	add_child(_http)


# =====================================================================
# 启动 / 地址解析
# =====================================================================

func start() -> void:
	is_web = OS.has_feature("web")
	base_url = _resolve_base_url()
	_service_boot_restore_done = false
	service_state = "checking"
	service_offline_since = ""
	service_last_source = ""
	_service_poll_fail_count = 0
	print("ONLINE_SERVICE_CHECK_START base=%s" % ("set" if base_url != "" else "empty"))
	state_changed.emit()
	if base_url == "":
		_set_service_unavailable("no_base_url")
		return
	_request_service_status("startup")


func is_play_authorized() -> bool:
	return service_state == "online" and logged_in


func retry_service_check() -> void:
	if base_url == "" or _status_inflight:
		return
	if service_state == "unavailable":
		service_state = "checking"
		print("ONLINE_SERVICE_STATUS_RETRY")
		state_changed.emit()
		_request_service_status("startup")
	elif service_state == "offline":
		_service_poll_next_msec = 0
		_request_service_status("poll")


func _request_service_status(purpose: String) -> bool:
	if _http == null or _status_inflight or _http_kind != "none" or base_url == "":
		return false
	_status_inflight = true
	_status_purpose = purpose
	if purpose == "poll":
		service_poll_count += 1
		print("ONLINE_SERVICE_POLL count=%d" % service_poll_count)
	# 复用同一 HTTPRequest（Web 导出下另一个 HTTPRequest 实例实测会超时 result=13）；GET 使用 3 参数形式不带 body。
	_http_kind = "status"
	var err := _http.request(base_url + "/api/service/status", PackedStringArray(["Accept: application/json"]), HTTPClient.METHOD_GET)
	if err != OK:
		_http_kind = "none"
		_status_inflight = false
		var p := _status_purpose
		_status_purpose = ""
		_handle_status_failure(p, "request_err_%d" % err)
		return false
	return true


func _probe_service_status() -> void:
	# 普通 WS 断线时的一次性软探测：online 则什么都不改（继续原退避重连/重入房）；offline/503 则立即进入下线阻断。
	if service_state == "online" and not _status_inflight and base_url != "":
		_request_service_status("probe")


func _set_service_unavailable(reason: String) -> void:
	service_state = "unavailable"
	service_last_source = reason
	if _http_kind != "status":
		_status_inflight = false
		_status_purpose = ""
	print("ONLINE_SERVICE_STATUS_UNAVAILABLE reason=%s blocked=true" % reason)
	notice.emit("error", _error_text("service_unavailable"))
	state_changed.emit()


func _on_status_completed(result: int, code: int, _headers: PackedStringArray, body: PackedByteArray) -> void:
	_status_inflight = false
	var purpose := _status_purpose
	_status_purpose = ""
	if result != HTTPRequest.RESULT_SUCCESS:
		print("ONLINE_SERVICE_STATUS_NETWORK_ERROR purpose=%s result=%d" % [purpose, result])
		_handle_status_failure(purpose, "network_error")
		return
	var dict: Dictionary = {}
	if body.size() > 0:
		var parsed: Variant = JSON.parse_string(body.get_string_from_utf8())
		if typeof(parsed) == TYPE_DICTIONARY:
			dict = parsed
	var err_code := str(dict.get("error", dict.get("code", "")))
	if code == 200 and typeof(dict.get("online", null)) == TYPE_BOOL:
		if bool(dict["online"]):
			_handle_status_online(purpose, dict)
		else:
			_handle_status_offline(purpose, str(dict.get("offlineSince", "")), "status_offline")
		return
	if code == 503 or err_code == "service_offline":
		_handle_status_offline(purpose, "", "status_503")
		return
	_handle_status_failure(purpose, "http_%d" % code)


func _handle_status_online(purpose: String, _dict: Dictionary) -> void:
	service_offline_since = ""
	if purpose == "startup":
		if service_state == "checking" or service_state == "unavailable":
			service_state = "online"
			service_last_source = "status_online"
			_service_poll_fail_count = 0
			print("ONLINE_SERVICE_ONLINE source=status startup=true")
			state_changed.emit()
			if not _service_boot_restore_done:
				_service_boot_restore_done = true
				restore_session()
		return
	if purpose == "poll":
		if service_state == "offline":
			_exit_service_offline_to_login()
		return
	# probe while online: only confirms connectivity; no state change / no reconnect interference.


func _handle_status_offline(purpose: String, since: String, source: String) -> void:
	_service_poll_fail_count = 0
	if since != "":
		service_offline_since = since
	if service_state != "offline":
		_enter_service_offline(source)
	else:
		_service_poll_next_msec = Time.get_ticks_msec() + SERVICE_POLL_INTERVAL_MS


func _handle_status_failure(purpose: String, reason: String) -> void:
	if purpose == "startup":
		_set_service_unavailable(reason)
		return
	if purpose == "poll":
		if service_state == "offline":
			_service_poll_fail_count += 1
			_service_poll_next_msec = Time.get_ticks_msec() + SERVICE_POLL_INTERVAL_MS
			print("ONLINE_SERVICE_POLL_FAILED count=%d reason=%s keep_offline=true" % [_service_poll_fail_count, reason])
			state_changed.emit()
		return
	# probe failure while online: ignore; ordinary reconnect logic continues.


func _enter_service_offline(source: String) -> void:
	if service_state == "offline":
		_service_poll_next_msec = Time.get_ticks_msec() + SERVICE_POLL_INTERVAL_MS
		return
	var old_ws := _ws
	_ws = null
	if old_ws != null and old_ws.get_ready_state() == WebSocketPeer.STATE_OPEN:
		old_ws.close(1000, "client_service_offline")
		old_ws.poll()
	service_state = "offline"
	service_last_source = source
	_no_reconnect = true
	_manual_close = true
	_reset_ws_fields()
	ws_state = "disconnected"
	reconnect_attempt = 0
	reconnect_at_msec = 0
	rejoin_active = false
	_clear_room_local(false)
	logged_in = false
	user_id = 0
	username = ""
	_cookie_header = ""
	_auth_invalid_reason = ""
	auth_busy = false
	_pending_logout_notice = false
	_logout_before = false
	_pending_logout_cookie = ""
	if _http_kind != "status":
		_status_inflight = false
		_status_purpose = ""
	_service_poll_fail_count = 0
	_service_poll_next_msec = Time.get_ticks_msec() + SERVICE_POLL_INTERVAL_MS
	print("ONLINE_SERVICE_OFFLINE source=%s no_reconnect=true player_cleared=true" % source)
	remote_cleared.emit()
	notice.emit("offline", _error_text("service_offline"))
	state_changed.emit()


func _exit_service_offline_to_login() -> void:
	# 仅由 offline 状态下的 /api/service/status 轮询返回 online=true 调用；旧会话不复活，回到登录门要求重新登录。
	service_state = "online"
	service_offline_since = ""
	service_last_source = "status_recovered"
	_service_poll_fail_count = 0
	_no_reconnect = false
	_auth_invalid_reason = ""
	_manual_close = true
	logged_in = false
	user_id = 0
	username = ""
	_cookie_header = ""
	ws_state = "disconnected"
	print("ONLINE_SERVICE_RECOVERED -> login_gate reauth_required=true")
	notice.emit("info", "联机服务已恢复，请重新登录。")
	state_changed.emit()


func _resolve_base_url() -> String:
	if is_web:
		# 同源部署：https 域名或未来自有域名都自动取自当前页面 origin。
		var origin: Variant = JavaScriptBridge.eval("window.location.origin", true)
		var s := str(origin).strip_edges()
		if s.begins_with("https://") or s.begins_with("http://"):
			return _normalize_base(s)
		return ""
	# native / dev fallback：--online-base URL 或环境变量 SANYA_RELAY_BASE_URL
	var args := OS.get_cmdline_user_args()
	for i in range(args.size()):
		var a: String = args[i]
		if a.begins_with("--online-base="):
			return _normalize_base(a.substr("--online-base=".length()))
		if a == "--online-base" and i + 1 < args.size():
			return _normalize_base(args[i + 1])
	var env := OS.get_environment("SANYA_RELAY_BASE_URL").strip_edges()
	if env != "":
		return _normalize_base(env)
	return ""


static func _normalize_base(url: String) -> String:
	return url.strip_edges().trim_suffix("/")


func ws_url() -> String:
	var u := base_url
	if u.begins_with("https://"):
		u = "wss://" + u.substr("https://".length())
	elif u.begins_with("http://"):
		u = "ws://" + u.substr("http://".length())
	return u.trim_suffix("/") + "/ws"


# =====================================================================
# HTTP：恢复会话 / 注册 / 登录 / 退出
# =====================================================================

func _http_headers(has_json_body: bool) -> PackedStringArray:
	var headers := PackedStringArray(["Accept: application/json"])
	if has_json_body:
		headers.append("Content-Type: application/json")
	if not is_web:
		# 原生端：手动携带会话；浏览器端由浏览器自动附加 HttpOnly Cookie，禁止手写。
		if _cookie_header != "":
			headers.append("Cookie: " + _cookie_header)
	# 原生端不发 Origin：后端对无 Origin 的 Godot/原生客户端放行。
	return headers


func restore_session() -> void:
	if base_url == "":
		state_changed.emit()
		return
	if service_state == "offline":
		notice.emit("offline", _error_text("service_offline"))
		state_changed.emit()
		return
	if service_state != "online":
		return
	if _http_kind != "none":
		return
	auth_busy = true
	_http_kind = "me"
	state_changed.emit()
	var err := _http.request(base_url + "/api/me", _http_headers(false), HTTPClient.METHOD_GET)
	if err != OK:
		_http_kind = "none"
		auth_busy = false
		notice.emit("error", _error_text("network_error"))
		state_changed.emit()


func register(uname: String, pwd: String) -> void:
	uname = uname.strip_edges()
	if not valid_username(uname):
		notice.emit("error", _error_text("invalid_username"))
		return
	if not valid_password(pwd):
		notice.emit("error", _error_text("invalid_password"))
		return
	_request_auth("register", "/api/auth/register", uname, pwd)


func login(uname: String, pwd: String) -> void:
	uname = uname.strip_edges()
	if not valid_username(uname):
		notice.emit("error", _error_text("invalid_username"))
		return
	if pwd.length() == 0 or pwd.to_utf8_buffer().size() > 72:
		notice.emit("error", _error_text("invalid_password_login"))
		return
	_request_auth("login", "/api/auth/login", uname, pwd)


func _request_auth(kind: String, path: String, uname: String, pwd: String) -> void:
	if base_url == "":
		notice.emit("error", _error_text("no_relay"))
		return
	if service_state == "offline":
		notice.emit("offline", _error_text("service_offline"))
		return
	if service_state != "online":
		notice.emit("error", _error_text("service_unavailable"))
		return
	if auth_busy or _http_kind != "none" or _pending_logout_post():
		return
	auth_busy = true
	_http_kind = kind
	_auth_username_hint = uname
	state_changed.emit()
	var body := JSON.stringify({"username": uname, "password": pwd})
	var err := _http.request(base_url + path, _http_headers(true), HTTPClient.METHOD_POST, body)
	if err != OK:
		_http_kind = "none"
		auth_busy = false
		notice.emit("error", _error_text("network_error"))
		state_changed.emit()


func _pending_logout_post() -> bool:
	return _logout_before


func _capture_cookie_native(headers: PackedStringArray) -> void:
	if is_web:
		return
	for h in headers:
		var low := h.to_lower()
		if low.begins_with("set-cookie:"):
			var first := h.substr(11).strip_edges().get_slice(";", 0).strip_edges()
			if first.begins_with("__Host-sid=") and first.length() > "__Host-sid=".length():
				_cookie_header = first
				return


func _apply_user(user: Dictionary) -> void:
	user_id = int(user.get("id", 0))
	username = str(user.get("username", ""))


func _remember_banned(uname: String) -> void:
	if uname == "":
		return
	_banned_username_cache = uname
	if is_web:
		# 仅浏览器本地标记（非凭据）：后端撤销会话的补充防线，避免刷新后 /api/me 残留把封禁账号恢复进游戏。
		JavaScriptBridge.eval("try{localStorage.setItem('%s', %s);}catch(e){}" % [BANNED_STORE_KEY, JSON.stringify(uname)], true)


func _read_banned_marker() -> String:
	if _banned_username_cache != "":
		return _banned_username_cache
	if is_web:
		var r: Variant = JavaScriptBridge.eval("(function(){try{return localStorage.getItem('%s')||'';}catch(e){return '';}})()" % BANNED_STORE_KEY, true)
		if r != null:
			_banned_username_cache = str(r)
	return _banned_username_cache


func _is_locally_banned(uname: String) -> bool:
	if uname == "":
		return false
	return _read_banned_marker().to_lower() == uname.to_lower()


func _clear_auth_block() -> void:
	_no_reconnect = false
	_auth_invalid_reason = ""
	_banned_username_cache = ""
	if is_web:
		JavaScriptBridge.eval("try{localStorage.removeItem('%s');}catch(e){}" % BANNED_STORE_KEY, true)


func _on_http_completed(result: int, code: int, headers: PackedStringArray, body: PackedByteArray) -> void:
	var kind := _http_kind
	_http_kind = "none"
	var pre_dict: Dictionary = {}
	if body.size() > 0:
		var pre_parsed: Variant = JSON.parse_string(body.get_string_from_utf8())
		if typeof(pre_parsed) == TYPE_DICTIONARY:
			pre_dict = pre_parsed
	var pre_err := str(pre_dict.get("error", pre_dict.get("code", "")))
	if (result == HTTPRequest.RESULT_SUCCESS and code == 503) or pre_err == "service_offline":
		if kind == "logout":
			auth_busy = false
			_pending_logout_notice = false
			_pending_logout_cookie = ""
			_logout_before = false
		_enter_service_offline("http_%s_%s" % [kind, "503" if code == 503 else pre_err])
		return
	if kind == "status":
		_on_status_completed(result, code, headers, body)
		return
	if kind == "logout":
		auth_busy = false
		_pending_logout_cookie = ""
		var ok: bool = result == HTTPRequest.RESULT_SUCCESS and code == 204
		if ok:
			if _pending_logout_notice:
				notice.emit("success", "已退出登录。")
		else:
			notice.emit("error", "已退出本地登录，但服务器注销请求未完成；若刷新后仍显示已登录，请再点一次退出登录。")
		_pending_logout_notice = false
		_logout_before = false
		state_changed.emit()
		return
	if _logout_before:
		# 用户在上一 HTTP 请求在途时点了退出：丢弃上一请求的结果（成功也不得再置为已登录/重连 WS），立即补发 logout。
		_logout_before = false
		_pending_logout_notice = true
		_clear_room_local(false)
		logged_in = false
		user_id = 0
		username = ""
		_cookie_header = ""
		remote_cleared.emit()
		state_changed.emit()
		_send_logout_post()
		return
	if result != HTTPRequest.RESULT_SUCCESS:
		if kind == "me":
			auth_busy = false
			state_changed.emit()
		else:
			auth_busy = false
			notice.emit("error", _error_text("network_error"))
			state_changed.emit()
		return
	var dict: Dictionary = pre_dict
	if kind == "me":
		auth_busy = false
		if code == 200 and typeof(dict.get("user", null)) == TYPE_DICTIONARY:
			var restored_name := str((dict["user"] as Dictionary).get("username", ""))
			if _is_locally_banned(restored_name):
				# 本机记得该账号已被封禁：即使浏览器残留 Cookie 让 /api/me 仍返回 200，也不恢复登录/不连 WS。
				logged_in = false
				user_id = 0
				username = ""
				_no_reconnect = true
				_auth_invalid_reason = "banned"
				print("ONLINE_ME_RESTORE_IGNORED_BANNED user=%s" % restored_name)
				notice.emit("banned", _error_text("banned"))
				state_changed.emit()
				return
			_capture_cookie_native(headers)
			_clear_auth_block()
			_apply_user(dict["user"])
			logged_in = true
			print("ONLINE_ME_RESTORED user=%s id=%d" % [username, user_id])
			state_changed.emit()
			_connect_ws_initial()
		elif code == 401:
			# 浏览器首次打开通常是未登录：静默进入未登录态。
			logged_in = false
			user_id = 0
			username = ""
			state_changed.emit()
		elif code == 403 and str(dict.get("error", "")) in ["account_banned", "banned"]:
			logged_in = false
			user_id = 0
			username = ""
			_no_reconnect = true
			_auth_invalid_reason = "banned"
			print("ONLINE_ME_BLOCKED_ACCOUNT_BANNED")
			notice.emit("banned", _error_text("banned"))
			state_changed.emit()
		else:
			notice.emit("error", _error_text(str(dict.get("error", "")), code))
			state_changed.emit()
		return
	# register / login
	auth_busy = false
	if (code == 200 or code == 201) and typeof(dict.get("user", null)) == TYPE_DICTIONARY:
		_clear_auth_block()
		_capture_cookie_native(headers)
		_apply_user(dict["user"])
		logged_in = true
		_manual_close = false
		if kind == "register":
			print("ONLINE_AUTH_REGISTERED user=%s id=%d" % [username, user_id])
			notice.emit("success", "注册成功，已登录；正在连接联机服务…")
		else:
			print("ONLINE_AUTH_LOGGED_IN user=%s id=%d" % [username, user_id])
			notice.emit("success", "登录成功；正在连接联机服务…")
		auth_succeeded.emit()
		state_changed.emit()
		_connect_ws_initial()
	else:
		var err_code := str(dict.get("error", ""))
		print("ONLINE_AUTH_FAILED kind=%s code=%s" % [kind, err_code if err_code != "" else "http_%d" % code])
		if err_code == "account_banned" or err_code == "banned":
			_no_reconnect = true
			_auth_invalid_reason = "banned"
			_remember_banned(_auth_username_hint)
			notice.emit("banned", _error_text("account_banned"))
			state_changed.emit()
			return
		notice.emit("error", _error_text(err_code, code))
		state_changed.emit()


func logout() -> void:
	if auth_busy and _http_kind == "logout":
		return
	_logout_before = false
	_pending_logout_notice = logged_in
	_pending_logout_cookie = _cookie_header
	# 1) 离房（尽力而为）+ 关闭 WS，先清掉远程 avatar / 本地房间与登录态
	if _ws != null and _ws_open and _welcome and (in_room or rejoin_active):
		_ws_send({"type": "leave_room"})
	_manual_close = true
	_close_ws()
	_reset_ws_fields()
	ws_state = "disconnected"
	reconnect_attempt = 0
	reconnect_at_msec = 0
	_clear_room_local(false)
	logged_in = false
	user_id = 0
	username = ""
	_cookie_header = ""
	remote_cleared.emit()
	print("ONLINE_LOGOUT_LOCAL_CLEARED")
	state_changed.emit()
	# 2) POST logout（清服务器会话与浏览器/原生 Cookie）
	if base_url == "":
		auth_busy = false
		_pending_logout_notice = false
		_pending_logout_cookie = ""
		return
	if _http_kind != "none":
		_logout_before = true
		auth_busy = true
		return
	_send_logout_post()


func _send_logout_post() -> void:
	auth_busy = true
	_http_kind = "logout"
	# 原生端本地会话已清空，但注销请求必须携带旧 Cookie 才能删除服务器会话；Web 由浏览器自动携带 HttpOnly Cookie。
	var headers := PackedStringArray(["Accept: application/json", "Content-Type: application/json"])
	if not is_web and _pending_logout_cookie != "":
		headers.append("Cookie: " + _pending_logout_cookie)
	var err := _http.request(base_url + "/api/auth/logout", headers, HTTPClient.METHOD_POST, "")
	if err != OK:
		_http_kind = "none"
		auth_busy = false
		_pending_logout_notice = false
		_pending_logout_cookie = ""
		notice.emit("error", "已退出本地登录，但服务器注销请求未能启动；若刷新后仍显示已登录，请重试退出。")
		state_changed.emit()


# =====================================================================
# WebSocket：连接 / 重连 / 接收
# =====================================================================

func _reset_ws_fields() -> void:
	_ws = null
	_ws_open = false
	_welcome = false
	_ws_connect_msec = 0
	_ws_open_msec = 0
	_next_seq = 0
	_last_state_send_msec = -1
	_has_last_tick_pos = false
	_sync_sent_count = 0
	_remote_log_last_msec.clear()


func _close_ws() -> void:
	if _ws != null:
		var st := _ws.get_ready_state()
		if st != WebSocketPeer.STATE_CLOSED:
			_ws.close(1000, "client close")
			_ws.poll()
	_ws_open = false
	_welcome = false
	_ws_open_msec = 0


func _connect_ws_initial() -> void:
	_manual_close = false
	reconnect_attempt = 0
	reconnect_at_msec = 0
	rejoin_active = false
	_rejoin_reason = ""
	_state_paused = false
	_ws = null
	_start_ws_attempt()


func _start_ws_attempt() -> void:
	if not logged_in or base_url == "" or _manual_close or _no_reconnect or service_state != "online":
		return
	_ws = null
	_close_ws()
	_reset_ws_fields()
	_ws = WebSocketPeer.new()
	if not is_web and _cookie_header != "":
		# 仅原生：浏览器端同源 WS 自动带 HttpOnly Cookie，绝不设置 Cookie 头。
		_ws.handshake_headers = PackedStringArray(["Cookie: " + _cookie_header])
	_ws_connect_msec = Time.get_ticks_msec()
	var err := _ws.connect_to_url(ws_url())
	if err != OK:
		_ws = null
		_on_ws_unexpected_closed("connect_to_url_%d" % err)
		return
	ws_state = "connecting" if reconnect_attempt == 0 else "reconnecting"
	state_changed.emit()


func _process_ws() -> void:
	if _ws == null:
		return
	_ws.poll()
	if _ws == null:
		return
	# 先消费已到达的文本包：即使连接刚进入 CLOSING/CLOSED，管理员 error JSON 也可能已在队列中。
	while _ws != null and _ws.get_available_packet_count() > 0:
		var pkt := _ws.get_packet()
		_dispatch_packet(pkt)
	if _ws == null:
		return
	var st := _ws.get_ready_state()
	var now := Time.get_ticks_msec()
	if st == WebSocketPeer.STATE_OPEN:
		if not _ws_open:
			_ws_open = true
			_ws_open_msec = now
		if _ws != null and _ws_open and not _welcome and _ws_open_msec > 0 and now - _ws_open_msec > WS_WELCOME_TIMEOUT_MS:
			print("ONLINE_WS_NO_WELCOME_TIMEOUT")
			_ws = null
			_on_ws_unexpected_closed("welcome_timeout")
	elif st == WebSocketPeer.STATE_CONNECTING:
		if _ws_connect_msec > 0 and now - _ws_connect_msec > WS_CONNECT_TIMEOUT_MS:
			print("ONLINE_WS_CONNECT_TIMEOUT")
			_ws = null
			_on_ws_unexpected_closed("connect_timeout")
	elif st == WebSocketPeer.STATE_CLOSED:
		var cc := 0
		if _ws != null:
			cc = _ws.get_close_code()
		_ws = null
		if cc == 4004:
			_enter_service_offline("close_code_4004")
			return
		if _no_reconnect or _auth_invalid_reason != "" or service_state != "online":
			return
		var admin_kind := _admin_code_from_close(cc)
		if admin_kind != "":
			_handle_admin_disconnect(admin_kind, "close_code_%d" % cc)
		else:
			_on_ws_unexpected_closed("peer_closed code=%d" % cc)


func _process_reconnect_timer() -> void:
	if not logged_in or _manual_close or _no_reconnect or service_state != "online":
		return
	if _ws == null and ws_state == "reconnecting" and Time.get_ticks_msec() >= reconnect_at_msec:
		print("ONLINE_WS_RECONNECT_TRY attempt=%d" % reconnect_attempt)
		_start_ws_attempt()


func _on_ws_unexpected_closed(reason: String) -> void:
	if _manual_close or not logged_in or _no_reconnect or _auth_invalid_reason != "" or service_state != "online":
		return
	var was_connected: bool = ws_state == "connected" and _welcome
	_welcome = false
	_ws_open = false
	_ws_open_msec = 0
	_state_paused = true
	_has_last_tick_pos = false
	if was_connected:
		print("ONLINE_WS_DISCONNECTED reason=%s room=%s" % [reason, room_code])
		if in_room or room_code != "":
			_rejoin_reason = "reconnect"
			_force_room_self_only()
			remote_cleared.emit()
			notice.emit("info", "联机连接断开，正在自动重连…")
	reconnect_attempt += 1
	var delay := backoff_seconds(reconnect_attempt)
	reconnect_at_msec = Time.get_ticks_msec() + delay * 1000
	ws_state = "reconnecting"
	print("ONLINE_WS_RECONNECT_SCHEDULED attempt=%d delay=%ds" % [reconnect_attempt, delay])
	state_changed.emit()
	# 软探测服务状态：online 则保持原自动重连/重入房；offline/503 则立即进入下线阻断。
	_probe_service_status()


static func _admin_code_from_close(close_code: int) -> String:
	# 仅 4001/4003 映射为管理处置；普通 1000/1001/1006/0 一律按普通断线处理。
	if close_code == 4001:
		return "kicked"
	if close_code == 4003:
		return "banned"
	return ""


func _handle_admin_disconnect(kind: String, source: String) -> void:
	if kind != "kicked" and kind != "banned":
		return
	if _no_reconnect and _auth_invalid_reason == kind and not logged_in:
		return
	var uname := username
	_no_reconnect = true
	_auth_invalid_reason = kind
	_manual_close = true
	# 丢弃当前 WS（如仍打开则主动关闭；服务端随后也会关闭）
	var old_ws := _ws
	_ws = null
	if old_ws != null and old_ws.get_ready_state() == WebSocketPeer.STATE_OPEN:
		old_ws.close(1000, "client_dispose")
		old_ws.poll()
	_reset_ws_fields()
	ws_state = "disconnected"
	reconnect_attempt = 0
	reconnect_at_msec = 0
	rejoin_active = false
	_clear_room_local(false)  # 清房/成员表/待处理操作，并 emit remote_cleared（所有远程 avatar 销毁）
	logged_in = false
	user_id = 0
	username = ""
	_cookie_header = ""       # 仅 native 内存会话；Web HttpOnly Cookie 不手写，由后端撤销/下次登录覆盖
	_pending_logout_notice = false
	_logout_before = false
	_pending_logout_cookie = ""
	if kind == "banned":
		_remember_banned(uname)
	print("ONLINE_ADMIN_DISCONNECT code=%s source=%s user=%s no_reconnect=%s" % [kind, source, uname, str(_no_reconnect)])
	remote_cleared.emit()
	notice.emit(kind, _error_text(kind))
	state_changed.emit()


static func backoff_seconds(attempt: int) -> int:
	var idx := clampi(attempt - 1, 0, BACKOFF_TABLE.size() - 1)
	return int(BACKOFF_TABLE[idx])


func _dispatch_packet(pkt: PackedByteArray) -> void:
	_dispatch(pkt.get_string_from_utf8())


func _dispatch(text: String) -> void:
	var parsed: Variant = JSON.parse_string(text)
	if typeof(parsed) != TYPE_DICTIONARY:
		print("ONLINE_PROTOCOL_WARN non_object_json")
		return
	var msg: Dictionary = parsed
	var t := str(msg.get("type", ""))
	match t:
		"welcome": _on_welcome(msg)
		"room_created": _on_room_created(msg)
		"room_joined": _on_room_joined_msg(msg)
		"peer_joined": _on_peer_joined(msg)
		"peer_left": _on_peer_left(msg)
		"state": _on_state(msg)
		"pong": pass
		"error": _on_server_error(str(msg.get("code", "")), str(msg.get("message", "")))
		_: print("ONLINE_PROTOCOL_UNKNOWN type=%s" % t)


func _on_welcome(msg: Dictionary) -> void:
	user_id = int(msg.get("userId", user_id))
	username = str(msg.get("username", username))
	_welcome = true
	_ws_open = true
	ws_state = "connected"
	reconnect_attempt = 0
	reconnect_at_msec = 0
	_next_seq = 0
	_last_state_send_msec = -1
	_has_last_tick_pos = false
	_sync_sent_count = 0
	_remote_log_last_msec.clear()
	print("ONLINE_WS_WELCOME user=%s id=%d protocol=%s" % [username, user_id, str(msg.get("protocol", "?"))])
	state_changed.emit()
	if in_room and room_code != "":
		# 断线重连后恢复原房间意图：自动重新 join 同一 roomCode。
		rejoin_active = true
		_state_paused = true
		if _rejoin_reason == "":
			_rejoin_reason = "reconnect"
		_rejoin_solo = false
		_force_room_self_only()
		remote_cleared.emit()
		var ok := _ws_send({"type": "join_room", "roomCode": room_code})
		print("ONLINE_REJOIN_SEND room=%s reason=%s ok=%s" % [room_code, _rejoin_reason, str(ok)])
		notice.emit("info", "已重新连接，正在恢复房间 %s …" % room_code)
		state_changed.emit()
	else:
		notice.emit("success", "已连接到联机服务。")


func _force_room_self_only() -> void:
	if user_id > 0:
		members = {user_id: {"userId": user_id, "username": username}}
	else:
		members = {}


func _sorted_members() -> Array:
	var ids: Array = members.keys()
	ids.sort_custom(func(a, b): return int(a) < int(b))
	var out: Array = []
	for id in ids:
		out.append((members[id] as Dictionary).duplicate())
	return out


func _on_room_created(msg: Dictionary) -> void:
	var code := str(msg.get("roomCode", "")).to_upper()
	if not valid_room_code(code):
		print("ONLINE_PROTOCOL_WARN room_created_bad_code")
		return
	var auto_recreated := _auto_create_on_room_lost
	_auto_create_on_room_lost = false
	rejoin_active = false
	_state_paused = false
	_rejoin_reason = ""
	room_action_pending = false
	_pending_action = ""
	_pending_join_code = ""
	_force_leave_retry = false
	room_code = code
	in_room = true
	_force_room_self_only()
	remote_cleared.emit()
	room_snapshot.emit(user_id, _sorted_members(), [])
	_last_state_send_msec = -1
	_has_last_tick_pos = false
	print("ONLINE_ROOM_CREATED code=%s auto_recreated=%s" % [code, str(auto_recreated)])
	if auto_recreated:
		notice.emit("info", "原房间无人保留已解散；已重建并进入新房间：%s" % code)
	else:
		notice.emit("success", "房间已创建：%s，把房间码告诉同学吧。" % code)
	state_changed.emit()


func _on_room_joined_msg(msg: Dictionary) -> void:
	var code := str(msg.get("roomCode", "")).to_upper()
	var arr: Array = []
	if typeof(msg.get("members", null)) == TYPE_ARRAY:
		arr = msg["members"]
	_on_room_joined(code, arr)


func _on_room_joined(code: String, arr: Array) -> void:
	var was_rejoin := rejoin_active
	var why := _rejoin_reason
	var new_members: Dictionary = {}
	var states: Array = []
	for m in arr:
		if typeof(m) != TYPE_DICTIONARY:
			continue
		var id := int(m.get("userId", 0))
		if id <= 0:
			continue
		var uname := str(m.get("username", ""))
		new_members[id] = {"userId": id, "username": uname}
		if id != user_id and typeof(m.get("state", null)) == TYPE_DICTIONARY:
			states.append({"id": id, "name": uname, "state": m["state"]})
	rejoin_active = false
	_state_paused = false
	_rejoin_reason = ""
	_auto_create_on_room_lost = false
	room_action_pending = false
	_pending_action = ""
	_pending_join_code = ""
	_force_leave_retry = false
	room_code = code
	in_room = true
	members = new_members
	if user_id > 0 and not members.has(user_id):
		members[user_id] = {"userId": user_id, "username": username}
	_last_state_send_msec = -1
	_has_last_tick_pos = false
	remote_cleared.emit()
	room_snapshot.emit(user_id, _sorted_members(), states)
	print("ONLINE_ROOM_JOINED code=%s self_id=%d members=%d with_state=%d rejoin=%s reason=%s" % [code, user_id, members.size(), states.size(), str(was_rejoin), why if why != "" else "join"])
	if was_rejoin:
		notice.emit("success", "已重新同步到房间 %s。" % code)
	else:
		notice.emit("success", "已加入房间：%s（共 %d 人）。" % [code, members.size()])
	state_changed.emit()


func _on_peer_joined(msg: Dictionary) -> void:
	var m: Variant = msg.get("member", null)
	if typeof(m) != TYPE_DICTIONARY:
		return
	var id := int(m.get("userId", 0))
	if id <= 0 or id == user_id:
		return
	var uname := str(m.get("username", ""))
	members[id] = {"userId": id, "username": uname}
	peer_joined.emit(id, uname)
	print("ONLINE_PEER_JOINED user=%s id=%d count=%d" % [uname, id, members.size()])
	notice.emit("info", "%s 加入了房间。" % uname)
	state_changed.emit()


func _on_peer_left(msg: Dictionary) -> void:
	var id := int(msg.get("userId", 0))
	if id <= 0 or id == user_id:
		return
	var uname := str((members.get(id, {}) as Dictionary).get("username", ""))
	members.erase(id)
	peer_left.emit(id)
	print("ONLINE_PEER_LEFT user=%s id=%d count=%d" % [uname, id, members.size()])
	if uname != "":
		notice.emit("info", "%s 离开了房间。" % uname)
	state_changed.emit()


func _on_state(msg: Dictionary) -> void:
	var from_id := int(msg.get("from", 0))
	if from_id <= 0 or from_id == user_id:
		return
	var raw_pos: Variant = msg.get("pos", null)
	if typeof(raw_pos) != TYPE_ARRAY or (raw_pos as Array).size() != 3:
		return
	var arr: Array = raw_pos
	for v in arr:
		if typeof(v) != TYPE_FLOAT and typeof(v) != TYPE_INT:
			return
	var pos := Vector3(float(arr[0]), float(arr[1]), float(arr[2]))
	if not pos.is_finite():
		return
	if absf(pos.x) > 1000.0 or absf(pos.z) > 1000.0 or pos.y < -100.0 or pos.y > 1000.0:
		return
	var name := str(msg.get("name", ""))
	if not members.has(from_id):
		members[from_id] = {"userId": from_id, "username": name}
		peer_joined.emit(from_id, name)
		state_changed.emit()
	elif name == "":
		name = str((members[from_id] as Dictionary).get("username", ""))
	var yaw := float(msg.get("yaw", 0.0))
	if not is_finite(yaw):
		yaw = 0.0
	var anim := str(msg.get("anim", "idle"))
	if anim != "walk" and anim != "idle":
		anim = "idle"
	var seq := int(msg.get("seq", 0))
	remote_state.emit(from_id, name, seq, pos, yaw, anim)
	var now := Time.get_ticks_msec()
	if now - int(_remote_log_last_msec.get(from_id, -100000)) >= 1000:
		_remote_log_last_msec[from_id] = now
		print("ONLINE_REMOTE user=%s id=%d seq=%d pos=(%.2f,%.2f,%.2f) yaw=%.1f anim=%s" % [name, from_id, seq, pos.x, pos.y, pos.z, yaw, anim])


func _on_server_error(code: String, _server_message: String) -> void:
	match code:
		"service_offline":
			_enter_service_offline("ws_error")
		"kicked", "banned":
			_handle_admin_disconnect(code, "ws_error")
		"speed_exceeded":
			if in_room and not rejoin_active and _ws_open and _welcome:
				_begin_resync("speed_exceeded", 0.0)
			elif in_room:
				notice.emit("info", "移动校验未通过，正在重新同步位置…")
			else:
				notice.emit("error", _error_text(code))
		"already_in_room":
			if rejoin_active and not _force_leave_retry:
				# 重入过程中服务器仍认为在房：先离房再重试一次同一房间码。
				_force_leave_retry = true
				_ws_send({"type": "leave_room"})
				var ok_again := _ws_send({"type": "join_room", "roomCode": room_code})
				print("ONLINE_RECOVER_ALREADY_IN_ROOM action=rejoin ok=%s" % str(ok_again))
			elif rejoin_active:
				_clear_room_local(true)
				notice.emit("error", _error_text(code))
			elif in_room:
				notice.emit("info", "你已经在房间中。")
			elif not _force_leave_retry and (_pending_join_code != "" or _pending_action == "create"):
				# 服务器仍记着旧房间（极少见的竞态）：先离房再重试一次原操作。
				_force_leave_retry = true
				_ws_send({"type": "leave_room"})
				if _pending_action == "create":
					_ws_send({"type": "create_room"})
				else:
					_ws_send({"type": "join_room", "roomCode": _pending_join_code})
				print("ONLINE_RECOVER_ALREADY_IN_ROOM action=%s" % _pending_action)
			else:
				room_action_pending = false
				_pending_action = ""
				_force_leave_retry = false
				notice.emit("error", _error_text(code))
				state_changed.emit()
		"room_not_found", "room_full", "invalid_room_code":
			if rejoin_active:
				if code == "room_not_found" and _rejoin_reason == "resync" and _rejoin_solo:
					# 同步离房时自己是唯一成员，空房被服务端销毁：自动重建新房间，避免房主丢房。
					_auto_create_on_room_lost = true
					_force_leave_retry = false
					var ok := _ws_send({"type": "create_room"})
					print("ONLINE_RESYNC_ROOM_LOST_AUTO_CREATE ok=%s" % str(ok))
				else:
					_clear_room_local(true)
					notice.emit("error", "重新进入原房间失败：" + _error_text(code))
					print("ONLINE_REJOIN_FAILED code=%s" % code)
					state_changed.emit()
			else:
				room_action_pending = false
				_pending_action = ""
				_pending_join_code = ""
				_force_leave_retry = false
				notice.emit("error", _error_text(code))
				state_changed.emit()
		"not_in_room":
			if not in_room:
				pass  # 主动离房后迟到的错误，忽略
			elif not rejoin_active:
				notice.emit("error", _error_text(code))
			state_changed.emit()
		"rate_limited":
			notice.emit("error", _error_text(code))
			state_changed.emit()
		"invalid_message", "invalid_json", "bad_seq":
			print("ONLINE_SERVER_ERROR code=%s" % code)
			notice.emit("error", _error_text(code))
			state_changed.emit()
		"unauthorized":
			notice.emit("error", _error_text(code))
			state_changed.emit()
		_:
			print("ONLINE_SERVER_ERROR code=%s" % (code if code != "" else "unknown"))
			notice.emit("error", _error_text(code))
			state_changed.emit()


# =====================================================================
# 客户端 → 服务器：房间操作 / 状态发送
# =====================================================================

func _ws_send(payload: Dictionary) -> bool:
	if _ws == null or not _ws_open or _ws.get_ready_state() != WebSocketPeer.STATE_OPEN:
		return false
	var err := _ws.send_text(JSON.stringify(payload))
	if err != OK:
		print("ONLINE_WS_SEND_FAIL err=%d" % err)
		return false
	return true


func create_room() -> void:
	if not logged_in:
		notice.emit("error", _error_text("unauthorized"))
		return
	if ws_state != "connected" or not _welcome or not _ws_open:
		notice.emit("error", "尚未连接到联机服务，请稍候再试。")
		return
	if in_room or rejoin_active or room_action_pending:
		notice.emit("info", "你已经在房间中。")
		return
	_pending_action = "create"
	_pending_join_code = ""
	_force_leave_retry = false
	room_action_pending = true
	state_changed.emit()
	if not _ws_send({"type": "create_room"}):
		room_action_pending = false
		_pending_action = ""
		notice.emit("error", "发送失败，请检查网络后重试。")
		state_changed.emit()


func join_room(raw_code: String) -> void:
	if not logged_in:
		notice.emit("error", _error_text("unauthorized"))
		return
	var code := normalize_room_code(raw_code)
	if not valid_room_code(code):
		notice.emit("error", _error_text("invalid_room_code"))
		return
	if ws_state != "connected" or not _welcome or not _ws_open:
		notice.emit("error", "尚未连接到联机服务，请稍候再试。")
		return
	if in_room or rejoin_active or room_action_pending:
		notice.emit("info", "你已经在房间中。")
		return
	_pending_action = "join"
	_pending_join_code = code
	_force_leave_retry = false
	room_action_pending = true
	state_changed.emit()
	if not _ws_send({"type": "join_room", "roomCode": code}):
		room_action_pending = false
		_pending_action = ""
		_pending_join_code = ""
		notice.emit("error", "发送失败，请检查网络后重试。")
		state_changed.emit()


func leave_room_manual() -> void:
	if not in_room and not rejoin_active and room_code == "":
		return
	var had := room_code
	# 若正在重连/重同步，停止重入意图
	var was_joined: bool = in_room and not rejoin_active
	if _ws != null and _ws_open and _welcome and was_joined:
		_ws_send({"type": "leave_room"})
	_auto_create_on_room_lost = false
	_clear_room_local(false)
	notice.emit("info", "已离开房间。")
	print("ONLINE_ROOM_LEFT code=%s" % had)
	state_changed.emit()


func _clear_room_local(show_state: bool) -> void:
	rejoin_active = false
	_state_paused = false
	_rejoin_reason = ""
	_auto_create_on_room_lost = false
	room_action_pending = false
	_pending_action = ""
	_pending_join_code = ""
	_force_leave_retry = false
	in_room = false
	room_code = ""
	members.clear()
	_has_last_tick_pos = false
	_last_state_send_msec = -1
	remote_cleared.emit()
	if show_state:
		state_changed.emit()


func _begin_resync(reason: String, dist: float) -> void:
	if not in_room or room_code == "" or rejoin_active:
		return
	if not (_ws_open and _welcome):
		return
	var code := room_code
	rejoin_active = true
	_state_paused = true
	_rejoin_reason = "resync"
	_rejoin_solo = members.size() <= 1
	_auto_create_on_room_lost = false
	_force_leave_retry = false
	_force_room_self_only()
	remote_cleared.emit()
	state_changed.emit()
	var ok_leave := _ws_send({"type": "leave_room"})
	var ok_join := _ws_send({"type": "join_room", "roomCode": code})
	print("ONLINE_RESYNC reason=%s dist=%.2f room=%s solo=%s leave_sent=%s join_sent=%s" % [reason, dist, code, str(_rejoin_solo), str(ok_leave), str(ok_join)])


## 每帧由 OnlineRoot 调用（在 main 更新完玩家与相机之后）：
## pos 为玩家真实世界坐标，yaw_deg 为玩家朝向（度），与 avatar 朝向一致。
func tick(delta: float, pos: Vector3, yaw_deg: float) -> void:
	_latest_pos = pos
	if service_state == "offline" and not _status_inflight and Time.get_ticks_msec() >= _service_poll_next_msec:
		_request_service_status("poll")
	_process_reconnect_timer()
	_process_ws()
	# 传送检测：无论是否已在发送 state，都跟踪真实位置跳变。
	var used_pos := pos
	var speed := 0.0
	if _has_last_tick_pos and delta > 0.0:
		var step := used_pos.distance_to(_last_tick_pos)
		speed = step / delta
		if in_room and step > TELEPORT_DISTANCE_M and not _manual_close:
			if _ws_open and _welcome and not rejoin_active:
				_begin_resync("position_jump", step)
	_last_tick_pos = used_pos
	_has_last_tick_pos = true
	if not logged_in or not in_room or rejoin_active or _state_paused:
		return
	if not (_ws_open and _welcome) or _ws.get_ready_state() != WebSocketPeer.STATE_OPEN:
		return
	# anim 由实际位移速度判断（walk >= 0.35 m/s），停着也按 10Hz 发 idle 心跳。
	var anim := "walk" if speed >= 0.35 else "idle"
	var now := Time.get_ticks_msec()
	if _last_state_send_msec >= 0 and now - _last_state_send_msec < STATE_INTERVAL_MS:
		return
	_last_state_send_msec = now
	# seq 每个连接严格递增：无论发送是否成功/服务器是否拒绝，都不回退。
	_next_seq += 1
	var payload := {
		"type": "state",
		"seq": _next_seq,
		"pos": [used_pos.x, used_pos.y, used_pos.z],
		"yaw": wrapf(yaw_deg, -180.0, 180.0),
		"anim": anim,
	}
	var ok := _ws_send(payload)
	_sync_sent_count += 1
	if _sync_sent_count % 50 == 0:
		print("ONLINE_SYNC seq=%d pos=(%.2f,%.2f,%.2f) yaw=%.1f anim=%s peers=%d ok=%s" % [_next_seq, used_pos.x, used_pos.y, used_pos.z, wrapf(yaw_deg, -180.0, 180.0), anim, max(0, members.size() - 1), str(ok)])


# =====================================================================
# 展示辅助 / 校验 / 错误文案
# =====================================================================

func connection_text() -> String:
	if service_state == "offline":
		return "联机服务已下线"
	if service_state == "checking":
		return "正在验证联机服务…"
	if service_state == "unavailable":
		return "联机服务状态未知"
	if not logged_in:
		if _auth_invalid_reason == "kicked":
			return "未登录 · 已被管理员移出"
		if _auth_invalid_reason == "banned":
			return "未登录 · 账号受限"
		if auth_busy and _http_kind == "me":
			return "正在检查登录状态…"
		if auth_busy and (_http_kind == "register" or _http_kind == "login"):
			return "正在提交，请稍候…"
		if auth_busy and _http_kind == "logout":
			return "正在退出登录…"
		return "未登录"
	if ws_state == "connected":
		if rejoin_active:
			return "已连接 · 正在重新加入房间…"
		return "已连接"
	if ws_state == "connecting":
		return "连接中…"
	if ws_state == "reconnecting":
		var remain_ms := maxi(0, reconnect_at_msec - Time.get_ticks_msec())
		var remain_s := int(ceil(float(remain_ms) / 1000.0))
		if _ws != null:
			return "重连中…（第 %d 次）" % maxi(1, reconnect_attempt)
		return "已断开 · %d 秒后重连（第 %d 次）" % [remain_s, maxi(1, reconnect_attempt)]
	return "未连接"


func auth_blocked_reason() -> String:
	return _auth_invalid_reason


func entry_state() -> String:
	if not logged_in:
		return "auth"
	if in_room and not rejoin_active and ws_state == "connected":
		return "room"
	if logged_in and (ws_state == "connected" or rejoin_active):
		return "lobby"
	if ws_state == "reconnecting" or ws_state == "connecting":
		return "reconnecting"
	return "lobby"


static func valid_username(uname: String) -> bool:
	if uname.length() < 3 or uname.length() > 24:
		return false
	for i in range(uname.length()):
		var c := uname.unicode_at(i)
		var ok := (c >= 65 and c <= 90) or (c >= 97 and c <= 122) or (c >= 48 and c <= 57) or c == 95
		if not ok:
			return false
	return true


static func valid_password(pwd: String) -> bool:
	var n := pwd.to_utf8_buffer().size()
	return n >= 8 and n <= 72


static func normalize_room_code(raw: String) -> String:
	return raw.strip_edges().to_upper()


static func valid_room_code(code: String) -> bool:
	if code.length() != 6:
		return false
	for i in range(code.length()):
		if ROOM_ALPHABET.find(code[i]) < 0:
			return false
	return true


static func _error_text(code: String, http_code: int = 0) -> String:
	match code:
		"service_offline":
			return "联机服务已下线，暂停游玩，请稍后再试。"
		"service_unavailable":
			return "无法确认联机服务状态，请检查网络后重试。"
		"kicked":
			return "你已被管理员移出，请重新登录。"
		"banned", "account_banned":
			return "该账号已被封禁，无法登录。"
		"invalid_username":
			return "用户名需为 3–24 位字母、数字或下划线。"
		"invalid_password":
			return "密码长度需为 8–72 个字节（建议使用字母、数字和符号）。"
		"invalid_password_login":
			return "请输入密码（不超过 72 个字节）。"
		"username_taken":
			return "该用户名已被注册，请换一个，或直接用原用户名登录。"
		"invalid_credentials":
			return "用户名或密码错误，请重试。"
		"rate_limited":
			return "操作过于频繁，请稍候再试。"
		"login_locked":
			return "尝试次数过多，请稍后再试。"
		"invalid_request":
			return "输入格式不正确，请检查用户名和密码。"
		"unsupported_media_type":
			return "请求格式异常，请刷新页面后重试。"
		"payload_too_large":
			return "输入内容过长。"
		"busy", "server_busy":
			return "服务器正忙，请稍后再试。"
		"unavailable":
			return "服务暂时不可用，请稍后再试。"
		"internal_error":
			return "服务出现内部错误，请稍后再试。"
		"origin_forbidden":
			return "当前网页来源未被允许访问联机服务，请从正式站点进入。"
		"unauthorized":
			return "登录已失效，请重新登录。"
		"too_many_connections":
			return "当前网络的联机连接数过多，请稍后再试。"
		"invalid_room_code":
			return "房间码应为 6 位大写字母或数字（不含 I、O、0、1）。"
		"room_not_found":
			return "房间不存在或已解散，请核对房间码。"
		"room_full":
			return "房间已满（最多 8 人）。"
		"already_in_room":
			return "你已在一个房间中，请先离开当前房间。"
		"not_in_room":
			return "当前不在房间中。"
		"speed_exceeded":
			return "移动速度校验未通过，正在重新同步位置。"
		"invalid_message", "invalid_json", "bad_seq":
			return "同步数据出现异常，请稍候重试。"
		"http_error", "network_error", "ws_connect", "ws_send", "not_connected":
			return "网络连接失败，请检查网络后重试。"
		"no_relay":
			return "当前无法确定联机服务地址：网页版请通过正式同源网址打开；桌面端请配置 SANYA_RELAY_BASE_URL 或 --online-base。"
		_:
			if http_code == 0 or http_code >= 500:
				return "联机服务暂时不可用，请稍后再试。"
			return "操作未成功，请稍后重试。"
