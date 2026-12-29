extends Node
## 在线功能总装：OnlineClient（网络/协议）+ OnlineUI（面板）+ OnlineAvatars（远程同学化身）。
## 由 main.gd 在启动时创建一次；通过 main.player.global_position / main.yaw 读取本机玩家真实状态。

const ClientScript = preload("res://online_client.gd")
const AvatarsScript = preload("res://online_avatars.gd")
const UIScript = preload("res://online_ui.gd")
const GateScript = preload("res://online_gate.gd")

var main: Node = null
var client: Node = null
var avatars: Node3D = null
var ui: CanvasLayer = null
var gate: CanvasLayer = null
var panel_open: bool = false
var _client_boot_pending: bool = true


func setup(game_main: Node) -> void:
	main = game_main
	avatars = AvatarsScript.new()
	avatars.name = "OnlineAvatars"
	add_child(avatars)
	var bold_font: Font = main.ui_font_bold if main.ui_font_bold != null else main.ui_font
	avatars.setup(bold_font)

	client = ClientScript.new()
	client.name = "OnlineClient"
	add_child(client)

	ui = UIScript.new()
	ui.name = "OnlineUI"
	add_child(ui)
	ui.setup(client, main.ui_font, bold_font)

	gate = GateScript.new()
	gate.name = "OnlineGate"
	add_child(gate)
	gate.setup(client, main.ui_font, bold_font)

	client.room_snapshot.connect(_on_room_snapshot)
	client.remote_state.connect(_on_remote_state)
	client.peer_left.connect(_on_peer_left)
	client.remote_cleared.connect(_on_remote_cleared)
	client.notice.connect(_on_notice)
	client.state_changed.connect(_on_client_state_changed)
	ui.open_requested.connect(open_panel)
	ui.close_requested.connect(close_panel)

	# Web 首帧要编译着色器，主线程可能阻塞十几秒；若在 _ready 里立刻发 HTTP，HTTPRequest 的 timeout 会先到。
	# 延后到 OnlineRoot 第一次 _process（首帧渲染准备完成、主线程可响应）再探测服务状态与恢复会话。
	client.service_state = "checking"
	_sync_gate()


func gate_active() -> bool:
	return client == null or not bool(client.is_play_authorized())


func _sync_gate() -> void:
	if client == null or main == null:
		return
	var blocked: bool = not bool(client.is_play_authorized())
	if ui != null:
		ui.set_gate_blocked(blocked)
	if blocked and panel_open:
		close_panel()
	if main.has_method("_set_play_locked"):
		if blocked and not bool(main.play_locked):
			main._set_play_locked(true)
		elif not blocked and bool(main.play_locked):
			main._set_play_locked(false)


func _process(delta: float) -> void:
	if client == null or main == null:
		return
	if _client_boot_pending:
		_client_boot_pending = false
		client.start()
	var pos := Vector3.ZERO
	if main.player != null:
		pos = main.player.global_position
	elif main.get("player_pos") != null:
		pos = main.player_pos
	var yaw_deg: float = rad_to_deg(float(main.yaw))
	client.tick(delta, pos, yaw_deg)


func _unhandled_key_input(event: InputEvent) -> void:
	if ui == null:
		return
	if gate_active():
		return
	if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_O:
		if ui.has_text_focus():
			return
		toggle_panel()
		get_viewport().set_input_as_handled()


# =====================================================================
# 面板开关：打开时释放鼠标捕获并屏蔽游戏操作；关闭后由玩家重新点击捕获。
# =====================================================================

func toggle_panel() -> void:
	if gate_active():
		return
	if panel_open:
		close_panel()
	else:
		open_panel()


func open_panel() -> void:
	if gate_active() or panel_open or ui == null:
		return
	panel_open = true
	if main.mouse_captured:
		main._set_mouse_captured(false)
	if main.notes_open:
		main.notes_open = false
		main._apply_ui_state()
	ui.show_panel(true)
	main._update_ui_visibility()
	print("ONLINE_PANEL open=true")


func close_panel() -> void:
	if not panel_open or ui == null:
		return
	panel_open = false
	ui.show_panel(false)
	main._update_ui_visibility()
	print("ONLINE_PANEL open=false")


## main._input 最先调用：面板打开时拦截全部输入；面板关闭但光标可见时，不抢入口按钮的点击。
func intercept_input(event: InputEvent) -> bool:
	if ui == null or main == null:
		return false
	if gate_active():
		# 不消费事件本身（不然门禁输入框收不到键鼠）；只让 main._input 跳过全部游戏操作。
		# 仅在门禁没有文本焦点时记录被拦截的游戏按键/鼠标（绝不记录正在输入的用户名/密码按键）。
		if gate != null and not gate.has_text_focus():
			if event is InputEventKey and event.pressed and not event.echo:
				print("PLAY_INPUT_BLOCKED source=key keycode=%d" % (event as InputEventKey).keycode)
			elif event is InputEventMouseButton and event.pressed:
				print("PLAY_INPUT_BLOCKED source=mouse")
		return true
	if panel_open:
		return true
	if event is InputEventMouseButton and event.pressed and not main.mouse_captured:
		var mb := event as InputEventMouseButton
		if ui.point_over_entry(mb.position):
			return true
	return false


func _on_notice(kind: String, text: String) -> void:
	if gate_active():
		return
	if kind == "error" and not panel_open and main != null and main.has_method("_show_toast"):
		main._show_toast(text, true)


func _on_client_state_changed() -> void:
	if avatars != null and client != null:
		avatars.set_self_id(int(client.user_id))
	_sync_gate()


func _on_room_snapshot(self_id: int, members: Array, states: Array) -> void:
	if avatars != null:
		avatars.apply_room_snapshot(self_id, members, states)


func _on_remote_state(from_id: int, name: String, seq: int, pos: Vector3, yaw: float, anim: String) -> void:
	if avatars != null:
		avatars.apply_state(from_id, name, seq, pos, yaw, anim)


func _on_peer_left(user_id: int) -> void:
	if avatars != null:
		avatars.remove_peer(user_id)


func _on_remote_cleared() -> void:
	if avatars != null:
		avatars.clear_all()
