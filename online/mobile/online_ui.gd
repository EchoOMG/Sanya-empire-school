extends CanvasLayer
## 在线面板 UI：账号登录/注册、创建/加入房间、成员列表；以及常驻入口按钮。
## 中文字体沿用 P0 嵌入字体；卡片风格贴合现有深色半透明 HUD。

signal open_requested()
signal close_requested()

const Avatars = preload("res://online_avatars.gd")
const COL_BG := Color(0.050, 0.078, 0.115, 0.93)
const COL_BORDER := Color(1.0, 1.0, 1.0, 0.18)
const COL_TEXT := Color(0.95, 0.97, 1.0)
const COL_MUTED := Color(0.68, 0.78, 0.88)
const COL_ACCENT := Color(0.98, 0.80, 0.55)
const COL_ACCENT_SOFT := Color(0.98, 0.86, 0.66)
const COL_ERR := Color(1.0, 0.64, 0.60)
const COL_OK := Color(0.64, 0.95, 0.74)
const COL_INFO := Color(0.76, 0.89, 1.0)
const CARD_MAX_W := 448.0

var client: Node = null
var font: Font
var font_bold: Font
var panel_open: bool = false

var _root: Control
var _dim: ColorRect
var _card: PanelContainer
var _col: VBoxContainer
var _title_label: Label
var _entry_btn: Button
var _account_label: Label
var _conn_label: Label
var _block_banner: PanelContainer
var _block_label: Label
var _message_label: Label
var _view_auth: VBoxContainer
var _view_lobby: VBoxContainer
var _view_room: VBoxContainer
var _room_caption_label: Label
var _user_edit: LineEdit
var _pass_edit: LineEdit
var _reg_btn: Button
var _login_btn: Button
var _create_btn: Button
var _code_edit: LineEdit
var _join_btn: Button
var _logout_btn: Button
var _auth_hint: Label
var _room_code_edit: LineEdit
var _room_count_label: Label
var _members_box: VBoxContainer
var _members_scroll: ScrollContainer
var _leave_btn: Button
var _close_btn: Button
var _focusables: Array = []
var _members_sig: String = ""
var _was_logged_in: bool = false
var _was_in_room: bool = false
var _notice_kind: String = "info"
var gate_blocked: bool = false
var mobile_mode: bool = false
var _rects_sig: String = ""


func setup(p_client: Node, p_font: Font, p_font_bold: Font) -> void:
	client = p_client
	font = p_font
	font_bold = p_font_bold
	layer = 45
	_build()
	client.state_changed.connect(_on_client_state_changed)
	client.notice.connect(_on_notice)
	client.auth_succeeded.connect(_on_auth_succeeded)
	get_viewport().size_changed.connect(_on_viewport_resized)
	refresh()


# =====================================================================
# 构建
# =====================================================================

func _sb(bg: Color, border: Color, radius: int = 10, bw: int = 1, mh: int = 14, mv: int = 9) -> StyleBoxFlat:
	var s := StyleBoxFlat.new()
	s.bg_color = bg
	s.border_color = border
	s.set_border_width_all(bw)
	s.set_corner_radius_all(radius)
	s.content_margin_left = mh
	s.content_margin_right = mh
	s.content_margin_top = mv
	s.content_margin_bottom = mv
	return s


func _mk_label(text: String, size: int, color: Color, bold: bool = false) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_override("font", font_bold if bold else font)
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_color", color)
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return l


func _style_button(btn: Button, kind: String) -> void:
	btn.add_theme_font_override("font", font_bold)
	btn.add_theme_font_size_override("font_size", 16)
	btn.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	var normal: StyleBoxFlat
	var hover: StyleBoxFlat
	var pressed: StyleBoxFlat
	var disabled: StyleBoxFlat
	var fcol: Color
	var fhover: Color
	var fpress: Color
	var fdis: Color
	match kind:
		"primary":
			normal = _sb(Color(0.94, 0.70, 0.34, 0.97), Color(1.0, 0.86, 0.62, 0.95), 10, 1, 18, 10)
			hover = _sb(Color(1.0, 0.80, 0.46, 1.0), Color(1.0, 0.92, 0.74, 1.0), 10, 1, 18, 10)
			pressed = _sb(Color(0.80, 0.58, 0.25, 1.0), Color(0.90, 0.72, 0.42, 1.0), 10, 1, 18, 10)
			disabled = _sb(Color(0.44, 0.39, 0.31, 0.65), Color(1.0, 1.0, 1.0, 0.12), 10, 1, 18, 10)
			fcol = Color(0.075, 0.06, 0.04); fhover = fcol; fpress = fcol; fdis = Color(0.80, 0.77, 0.70, 0.7)
		"danger":
			normal = _sb(Color(1.0, 1.0, 1.0, 0.06), Color(1.0, 0.62, 0.58, 0.50), 10, 1, 18, 10)
			hover = _sb(Color(0.36, 0.12, 0.12, 0.85), Color(1.0, 0.68, 0.64, 0.85), 10, 1, 18, 10)
			pressed = _sb(Color(0.28, 0.09, 0.09, 0.9), Color(1.0, 0.60, 0.56, 0.9), 10, 1, 18, 10)
			disabled = _sb(Color(1.0, 1.0, 1.0, 0.03), Color(1.0, 1.0, 1.0, 0.10), 10, 1, 18, 10)
			fcol = Color(1.0, 0.80, 0.77); fhover = Color(1.0, 0.90, 0.88); fpress = fcol; fdis = Color(0.7, 0.7, 0.7, 0.6)
		_:
			normal = _sb(Color(1.0, 1.0, 1.0, 0.075), Color(1.0, 1.0, 1.0, 0.24), 10, 1, 18, 10)
			hover = _sb(Color(1.0, 1.0, 1.0, 0.15), Color(1.0, 0.86, 0.62, 0.65), 10, 1, 18, 10)
			pressed = _sb(Color(1.0, 1.0, 1.0, 0.045), Color(0.98, 0.80, 0.55, 0.75), 10, 1, 18, 10)
			disabled = _sb(Color(1.0, 1.0, 1.0, 0.03), Color(1.0, 1.0, 1.0, 0.09), 10, 1, 18, 10)
			fcol = COL_TEXT; fhover = Color(1.0, 0.97, 0.90); fpress = COL_ACCENT_SOFT; fdis = Color(0.65, 0.70, 0.76, 0.55)
	btn.add_theme_stylebox_override("normal", normal)
	btn.add_theme_stylebox_override("hover", hover)
	btn.add_theme_stylebox_override("pressed", pressed)
	btn.add_theme_stylebox_override("disabled", disabled)
	btn.add_theme_stylebox_override("focus", hover)
	btn.add_theme_color_override("font_color", fcol)
	btn.add_theme_color_override("font_hover_color", fhover)
	btn.add_theme_color_override("font_pressed_color", fpress)
	btn.add_theme_color_override("font_focus_color", fhover)
	btn.add_theme_color_override("font_disabled_color", fdis)


func _mk_button(text: String, kind: String = "secondary", min_h: float = 42.0) -> Button:
	var b := Button.new()
	b.text = text
	b.custom_minimum_size = Vector2(0.0, min_h)
	b.focus_mode = Control.FOCUS_NONE
	_style_button(b, kind)
	_focusables.append(b)
	return b


func _style_edit(e: LineEdit, font_size: int = 16, readonly: bool = false) -> void:
	e.virtual_keyboard_enabled = true
	e.add_theme_font_override("font", font if not readonly else font_bold)
	e.add_theme_font_size_override("font_size", font_size)
	e.add_theme_color_override("font_color", COL_TEXT)
	e.add_theme_color_override("font_color_read_only", COL_ACCENT_SOFT)
	e.add_theme_color_override("font_placeholder_color", Color(0.58, 0.67, 0.77, 0.82))
	e.add_theme_color_override("font_selected_color", Color(0.08, 0.07, 0.05))
	e.add_theme_color_override("selection_color", Color(0.98, 0.80, 0.55, 0.9))
	e.add_theme_color_override("caret_color", COL_ACCENT)
	e.add_theme_color_override("clear_button_color", COL_MUTED)
	e.add_theme_stylebox_override("normal", _sb(Color(0.025, 0.040, 0.060, 0.94), Color(1.0, 1.0, 1.0, 0.18), 9, 1, 13, 9))
	e.add_theme_stylebox_override("focus", _sb(Color(0.030, 0.048, 0.072, 0.98), Color(0.98, 0.80, 0.55, 0.95), 9, 2, 13, 9))
	e.add_theme_stylebox_override("read_only", _sb(Color(0.070, 0.100, 0.140, 0.92), Color(0.98, 0.80, 0.55, 0.55), 12, 1, 14, 10))
	e.mouse_default_cursor_shape = Control.CURSOR_IBEAM
	e.context_menu_enabled = true
	_focusables.append(e)


func _build() -> void:
	_root = Control.new()
	_root.name = "OnlineUiRoot"
	_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(_root)

	_dim = ColorRect.new()
	_dim.name = "OnlineDim"
	_dim.color = Color(0.015, 0.028, 0.045, 0.30)
	_dim.mouse_filter = Control.MOUSE_FILTER_STOP
	_dim.visible = false
	_dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_root.add_child(_dim)

	_entry_btn = Button.new()
	_entry_btn.name = "OnlineEntryButton"
	_entry_btn.text = "○ 账号 / 联机  [O]"
	_entry_btn.focus_mode = Control.FOCUS_NONE
	_entry_btn.mouse_filter = Control.MOUSE_FILTER_STOP
	_entry_btn.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	_entry_btn.add_theme_font_override("font", font_bold)
	_entry_btn.add_theme_font_size_override("font_size", 15)
	_entry_btn.add_theme_stylebox_override("normal", _sb(Color(0.045, 0.072, 0.105, 0.80), Color(1.0, 1.0, 1.0, 0.24), 22, 1, 18, 10))
	_entry_btn.add_theme_stylebox_override("hover", _sb(Color(0.070, 0.105, 0.150, 0.94), Color(0.98, 0.80, 0.55, 0.75), 22, 1, 18, 10))
	_entry_btn.add_theme_stylebox_override("pressed", _sb(Color(0.035, 0.055, 0.085, 0.96), Color(0.98, 0.80, 0.55, 0.95), 22, 1, 18, 10))
	_entry_btn.add_theme_color_override("font_color", Color(0.90, 0.94, 0.99))
	_entry_btn.add_theme_color_override("font_hover_color", Color(1.0, 0.94, 0.82))
	_entry_btn.add_theme_color_override("font_pressed_color", COL_ACCENT_SOFT)
	_entry_btn.pressed.connect(_on_entry_pressed)
	_root.add_child(_entry_btn)

	_card = PanelContainer.new()
	_card.name = "OnlineCard"
	_card.visible = false
	_card.mouse_filter = Control.MOUSE_FILTER_STOP
	_card.add_theme_stylebox_override("panel", _sb(COL_BG, COL_BORDER, 16, 1, 22, 20))
	_root.add_child(_card)

	var col := VBoxContainer.new()
	_col = col
	col.add_theme_constant_override("separation", 9)
	_card.add_child(col)

	# 标题行
	var header := HBoxContainer.new()
	header.add_theme_constant_override("separation", 8)
	col.add_child(header)
	_title_label = _mk_label("账号 / 联机", 23, COL_TEXT, true)
	_title_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header.add_child(_title_label)
	_close_btn = _mk_button("×", "secondary", 32.0)
	_close_btn.custom_minimum_size = Vector2(36.0, 32.0)
	_close_btn.focus_mode = Control.FOCUS_NONE
	_close_btn.tooltip_text = "关闭面板（O）"
	_close_btn.pressed.connect(_on_close_pressed)
	header.add_child(_close_btn)

	# 账号 / 连接状态
	_account_label = _mk_label("未登录", 16, COL_TEXT, true)
	col.add_child(_account_label)
	_conn_label = _mk_label("未登录", 13, COL_MUTED)
	col.add_child(_conn_label)

	var line := ColorRect.new()
	line.custom_minimum_size = Vector2(0.0, 1.0)
	line.color = Color(1.0, 1.0, 1.0, 0.12)
	line.mouse_filter = Control.MOUSE_FILTER_IGNORE
	col.add_child(line)

	# 管理员处置提示（kicked / banned）：醒目红色横幅，位于登录表单上方
	_block_banner = PanelContainer.new()
	_block_banner.name = "OnlineBlockBanner"
	_block_banner.visible = false
	_block_banner.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_block_banner.add_theme_stylebox_override("panel", _sb(Color(0.32, 0.075, 0.085, 0.95), Color(1.0, 0.56, 0.52, 0.88), 11, 1, 13, 10))
	col.add_child(_block_banner)
	_block_label = _mk_label("", 16, Color(1.0, 0.90, 0.88), true)
	# 固定单行：避免 Container 在未定宽时按逐字换行计算最小高度，把整张卡片撑高/顶到屏幕上方。
	_block_label.autowrap_mode = TextServer.AUTOWRAP_OFF
	_block_label.custom_minimum_size = Vector2(0.0, 0.0)
	_block_banner.add_child(_block_label)

	# ---- 未登录视图 ----
	_view_auth = VBoxContainer.new()
	_view_auth.add_theme_constant_override("separation", 6)
	col.add_child(_view_auth)
	_view_auth.add_child(_mk_label("用户名", 13, COL_MUTED))
	_user_edit = LineEdit.new()
	_user_edit.name = "OnlineUsername"
	_user_edit.placeholder_text = "3–24 位字母、数字或下划线"
	_user_edit.max_length = 24
	_user_edit.context_menu_enabled = false
	_user_edit.virtual_keyboard_type = LineEdit.KEYBOARD_TYPE_DEFAULT
	_style_edit(_user_edit, 16)
	_user_edit.text_submitted.connect(func(_t): _pass_edit.grab_focus())
	_view_auth.add_child(_user_edit)
	_view_auth.add_child(_mk_label("密码", 13, COL_MUTED))
	_pass_edit = LineEdit.new()
	_pass_edit.name = "OnlinePassword"
	_pass_edit.placeholder_text = "8–72 字节（至少 8 位）"
	_pass_edit.max_length = 72
	_pass_edit.secret = true
	_pass_edit.secret_character = "•"
	_pass_edit.context_menu_enabled = false
	_pass_edit.virtual_keyboard_type = LineEdit.KEYBOARD_TYPE_PASSWORD
	_style_edit(_pass_edit, 16)
	_pass_edit.text_submitted.connect(func(_t): _on_login_pressed())
	_view_auth.add_child(_pass_edit)
	var auth_btns := HBoxContainer.new()
	auth_btns.add_theme_constant_override("separation", 10)
	_view_auth.add_child(auth_btns)
	_reg_btn = _mk_button("注册并登录", "primary")
	_reg_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_reg_btn.pressed.connect(_on_register_pressed)
	auth_btns.add_child(_reg_btn)
	_login_btn = _mk_button("登录", "secondary")
	_login_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_login_btn.pressed.connect(_on_login_pressed)
	auth_btns.add_child(_login_btn)
	_auth_hint = _mk_label("账号只用于联机房间；密码仅发送给服务器校验，不会保存在本地或写入日志。", 11, Color(0.60, 0.70, 0.80))
	_auth_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_auth_hint.custom_minimum_size = Vector2(0.0, 0.0)
	_view_auth.add_child(_auth_hint)

	# ---- 已登录（大厅）视图 ----
	_view_lobby = VBoxContainer.new()
	_view_lobby.add_theme_constant_override("separation", 8)
	col.add_child(_view_lobby)
	_create_btn = _mk_button("创建房间", "primary")
	_create_btn.pressed.connect(_on_create_pressed)
	_view_lobby.add_child(_create_btn)
	var sep_label := _mk_label("—— 或输入同学给的房间码 ——", 12, COL_MUTED)
	sep_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_view_lobby.add_child(sep_label)
	var join_row := HBoxContainer.new()
	join_row.add_theme_constant_override("separation", 8)
	_view_lobby.add_child(join_row)
	_code_edit = LineEdit.new()
	_code_edit.name = "OnlineRoomCode"
	_code_edit.placeholder_text = "6 位房间码，自动大写"
	_code_edit.max_length = 6
	_code_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_code_edit.context_menu_enabled = false
	_code_edit.virtual_keyboard_type = LineEdit.KEYBOARD_TYPE_DEFAULT
	_style_edit(_code_edit, 16)
	_code_edit.text_changed.connect(_on_code_changed)
	_code_edit.text_submitted.connect(func(_t): _on_join_pressed())
	join_row.add_child(_code_edit)
	_join_btn = _mk_button("加入房间", "secondary")
	_join_btn.custom_minimum_size = Vector2(112.0, 42.0)
	_join_btn.pressed.connect(_on_join_pressed)
	join_row.add_child(_join_btn)
	var lobby_footer := HBoxContainer.new()
	_view_lobby.add_child(lobby_footer)
	_logout_btn = _mk_button("退出登录", "danger", 38.0)
	_logout_btn.add_theme_font_size_override("font_size", 14)
	_logout_btn.pressed.connect(_on_logout_pressed)
	lobby_footer.add_child(_logout_btn)

	# ---- 房间中视图 ----
	_view_room = VBoxContainer.new()
	_view_room.add_theme_constant_override("separation", 7)
	col.add_child(_view_room)
	_room_caption_label = _mk_label("房间码（6 位大写，可抄给同学）", 12, COL_MUTED)
	_room_caption_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_view_room.add_child(_room_caption_label)
	_room_code_edit = LineEdit.new()
	_room_code_edit.name = "OnlineRoomCodeDisplay"
	_room_code_edit.editable = false
	_room_code_edit.alignment = HORIZONTAL_ALIGNMENT_CENTER
	_room_code_edit.custom_minimum_size = Vector2(0.0, 62.0)
	_room_code_edit.context_menu_enabled = true
	_style_edit(_room_code_edit, 36, true)
	_view_room.add_child(_room_code_edit)
	_room_count_label = _mk_label("人数 0/8", 16, COL_ACCENT_SOFT, true)
	_view_room.add_child(_room_count_label)
	_view_room.add_child(_mk_label("房间成员", 12, COL_MUTED))
	_members_scroll = ScrollContainer.new()
	_members_scroll.custom_minimum_size = Vector2(0.0, 132.0)
	_members_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_members_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	_members_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_view_room.add_child(_members_scroll)
	_members_box = VBoxContainer.new()
	_members_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_members_box.add_theme_constant_override("separation", 4)
	_members_scroll.add_child(_members_box)
	_leave_btn = _mk_button("离开房间", "danger")
	_leave_btn.pressed.connect(_on_leave_pressed)
	_view_room.add_child(_leave_btn)

	_message_label = _mk_label("", 13, COL_INFO)
	_message_label.name = "OnlineMessage"
	_message_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_message_label.custom_minimum_size = Vector2(0.0, 20.0)
	_message_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	col.add_child(_message_label)

	_dim.visible = false
	_card.visible = false
	_entry_btn.visible = true


# =====================================================================
# 交互回调
# =====================================================================

func _on_entry_pressed() -> void:
	if gate_blocked:
		return
	if not panel_open:
		open_requested.emit()


func _on_close_pressed() -> void:
	if panel_open:
		close_requested.emit()


func _on_client_state_changed() -> void:
	refresh()


func _on_notice(kind: String, text: String) -> void:
	if gate_blocked:
		return
	_notice_kind = kind
	if kind == "kicked" or kind == "banned":
		# 管理处置：不占用普通消息行（由上方醒目横幅展示），并自动展开面板回到登录视图。
		_message_label.text = ""
		refresh()
		if not panel_open:
			open_requested.emit()
		call_deferred("_layout")
		return
	var c := COL_INFO
	if kind == "error":
		c = COL_ERR
	elif kind == "success":
		c = COL_OK
	_message_label.add_theme_color_override("font_color", c)
	_message_label.text = text
	call_deferred("_layout")


func _on_auth_succeeded() -> void:
	_pass_edit.text = ""
	_user_edit.release_focus()
	_pass_edit.release_focus()


func _on_register_pressed() -> void:
	if client == null or client.auth_busy:
		return
	_message_label.text = ""
	client.register(_user_edit.text, _pass_edit.text)


func _on_login_pressed() -> void:
	if client == null or client.auth_busy:
		return
	_message_label.text = ""
	client.login(_user_edit.text, _pass_edit.text)


func _on_create_pressed() -> void:
	if client == null or client.room_action_pending:
		return
	_message_label.text = ""
	client.create_room()


func _on_join_pressed() -> void:
	if client == null or client.room_action_pending:
		return
	_message_label.text = ""
	var code := _code_edit.text.strip_edges().to_upper()
	client.join_room(code)


func _on_logout_pressed() -> void:
	if client == null:
		return
	release_text_focus()
	client.logout()


func _on_leave_pressed() -> void:
	if client == null:
		return
	release_text_focus()
	client.leave_room_manual()


func _on_code_changed(new_text: String) -> void:
	var up := new_text.to_upper()
	if up != new_text:
		_code_edit.set_block_signals(true)
		_code_edit.text = up
		_code_edit.set_block_signals(false)
		_code_edit.caret_column = up.length()


# =====================================================================
# 状态刷新 / 布局
# =====================================================================

func _on_viewport_resized() -> void:
	call_deferred("_layout")


func refresh() -> void:
	if client == null or _card == null:
		return
	var logged: bool = client.logged_in
	var in_room: bool = logged and client.room_code != "" and (client.in_room or client.rejoin_active)
	var busy: bool = client.auth_busy
	var ws_ok: bool = client.ws_state == "connected" and not client.rejoin_active

	if _was_logged_in and not logged:
		_pass_edit.text = ""
		_code_edit.text = ""
		_was_in_room = false
	_was_logged_in = logged
	if _was_in_room and not in_room and client.in_room == false:
		_code_edit.text = ""
	_was_in_room = in_room

	_view_auth.visible = not logged
	_view_lobby.visible = logged and not in_room
	_view_room.visible = logged and in_room

	if logged:
		_account_label.text = "已登录：%s" % client.username
	else:
		_account_label.text = "未登录"
	var blocked_reason := str(client.auth_blocked_reason())
	if blocked_reason == "kicked":
		_block_label.text = "你已被管理员移出，请重新登录。"
		_block_banner.visible = true
	elif blocked_reason == "banned":
		_block_label.text = "该账号已被封禁，无法登录。"
		_block_banner.visible = true
	else:
		_block_banner.visible = false
		_block_label.text = ""
	_conn_label.text = client.connection_text()
	var cc := COL_MUTED
	if logged:
		if client.ws_state == "connected" and not client.rejoin_active:
			cc = COL_OK
		elif client.ws_state == "reconnecting" or client.rejoin_active:
			cc = COL_ACCENT_SOFT
		elif client.ws_state == "connecting":
			cc = COL_INFO
	_conn_label.add_theme_color_override("font_color", cc)

	_reg_btn.disabled = busy
	_login_btn.disabled = busy
	_user_edit.editable = not busy
	_pass_edit.editable = not busy
	_create_btn.disabled = client.room_action_pending or not ws_ok
	_join_btn.disabled = client.room_action_pending or not ws_ok
	_code_edit.editable = not client.room_action_pending
	_logout_btn.disabled = busy

	if in_room:
		_room_code_edit.text = client.room_code
		var count: int = client.members.size()
		_room_count_label.text = "人数 %d/%d" % [count, 8]
		_rebuild_members()
		_leave_btn.disabled = false
	_refresh_entry()
	call_deferred("_layout")


func _rebuild_members() -> void:
	var ids: Array = client.members.keys()
	ids.sort_custom(func(a, b): return int(a) < int(b))
	var sig_parts: Array = []
	for id in ids:
		var m: Dictionary = client.members[id]
		sig_parts.append("%d:%s" % [int(id), str(m.get("username", ""))])
	var sig := "|".join(sig_parts)
	if sig == _members_sig:
		return
	_members_sig = sig
	for ch in _members_box.get_children():
		_members_box.remove_child(ch)
		ch.queue_free()
	for id in ids:
		var m: Dictionary = client.members[id]
		var uname := str(m.get("username", ""))
		var is_self := int(id) == int(client.user_id)
		var row := PanelContainer.new()
		row.mouse_filter = Control.MOUSE_FILTER_IGNORE
		row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row.add_theme_stylebox_override("panel", _sb(Color(1.0, 1.0, 1.0, 0.05 if not is_self else 0.09), Color(1.0, 1.0, 1.0, 0.08 if not is_self else 0.24), 8, 1, 10, 5))
		_members_box.add_child(row)
		var hb := HBoxContainer.new()
		hb.mouse_filter = Control.MOUSE_FILTER_IGNORE
		hb.add_theme_constant_override("separation", 8)
		row.add_child(hb)
		var dot := _mk_label("●", 14, Avatars.color_for(uname))
		hb.add_child(dot)
		var name_l := _mk_label(uname, 15, COL_TEXT, is_self)
		name_l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		name_l.clip_text = true
		hb.add_child(name_l)
		if is_self:
			hb.add_child(_mk_label("我", 12, COL_ACCENT_SOFT, true))
	call_deferred("_layout")


func _refresh_entry() -> void:
	if client == null or _entry_btn == null:
		return
	var st: String = client.entry_state()
	var col := Color(0.90, 0.94, 0.99)
	if st == "room":
		_entry_btn.text = "● 房间 %s · 联机   [O]" % client.room_code
		col = Color(1.0, 0.88, 0.64)
	elif st == "reconnecting":
		_entry_btn.text = "● 联机 · 重连中   [O]"
		col = Color(1.0, 0.82, 0.56)
	elif st == "lobby":
		if client.ws_state == "connected":
			_entry_btn.text = "● 联机 · 已在线   [O]"
			col = Color(0.72, 0.96, 0.80)
		else:
			_entry_btn.text = "● 账号 · 连接中   [O]"
			col = Color(0.80, 0.90, 1.0)
	else:
		_entry_btn.text = "○ 账号 / 联机   [O]"
		col = Color(0.90, 0.94, 0.99)
	_entry_btn.add_theme_color_override("font_color", col)
	_entry_btn.add_theme_color_override("font_hover_color", Color(1.0, 0.95, 0.84))


func _layout() -> void:
	if _root == null or _card == null:
		return
	var vs := get_viewport().get_visible_rect().size
	var w := clampf(vs.x * 0.285, 348.0, CARD_MAX_W)
	if mobile_mode:
		w = clampf(vs.x * 0.48, 330.0, 430.0)
	if vs.x - (16.0 if mobile_mode else 32.0) < w:
		w = maxf(300.0, vs.x - 16.0)
	_card.custom_minimum_size = Vector2(w, 0.0)
	var mh := _card.get_combined_minimum_size()
	_card.size = Vector2(w, maxf(mh.y, 120.0))
	if mobile_mode:
		var my := 8.0
		_card.position = Vector2(vs.x - w - 8.0, my)
		_entry_btn.visible = false
		_entry_btn.size = Vector2.ZERO
		return
	var top := 206.0
	var y := minf(top, maxf(12.0, vs.y - _card.size.y - 14.0))
	_card.position = Vector2(vs.x - w - 24.0, y)
	# 入口按钮：右上 HUD 状态卡下方
	var es := _entry_btn.get_combined_minimum_size()
	_entry_btn.size = Vector2(maxf(es.x, 216.0), maxf(es.y, 40.0))
	_entry_btn.position = Vector2(vs.x - _entry_btn.size.x - 28.0, 204.0)


# =====================================================================
# OnlineRoot 调用
# =====================================================================

func show_panel(open: bool) -> void:
	if open and gate_blocked:
		return
	panel_open = open
	_card.visible = open
	_dim.visible = open
	_entry_btn.visible = (not open) and (not mobile_mode)
	if open:
		call_deferred("_layout")
	else:
		release_text_focus()


## 触控模式：隐藏原生侧栏入口（改由触控 O 按钮打开），收紧卡片高度，避免 844×390 底部截断。
func set_mobile_mode(enabled: bool) -> void:
	if mobile_mode == enabled:
		return
	mobile_mode = enabled
	if _card == null:
		return
	if enabled:
		_card.add_theme_stylebox_override("panel", _sb(COL_BG, COL_BORDER, 10, 1, 12, 9))
		_col.add_theme_constant_override("separation", 5)
		_title_label.add_theme_font_size_override("font_size", 20)
		_account_label.add_theme_font_size_override("font_size", 14)
		_conn_label.add_theme_font_size_override("font_size", 12)
		_view_auth.add_theme_constant_override("separation", 5)
		_view_lobby.add_theme_constant_override("separation", 6)
		_view_room.add_theme_constant_override("separation", 5)
		_room_caption_label.add_theme_font_size_override("font_size", 11)
		_room_count_label.add_theme_font_size_override("font_size", 14)
		_message_label.custom_minimum_size = Vector2(0.0, 16.0)
		_auth_hint.visible = false
		_members_scroll.custom_minimum_size = Vector2(0.0, 48.0)
		_members_box.add_theme_constant_override("separation", 3)
		_room_code_edit.custom_minimum_size = Vector2(0.0, 38.0)
		_room_code_edit.add_theme_font_size_override("font_size", 23)
		_room_code_edit.add_theme_stylebox_override("read_only", _sb(Color(0.070, 0.100, 0.140, 0.92), Color(0.98, 0.80, 0.55, 0.55), 7, 1, 10, 2))
		_close_btn.custom_minimum_size = Vector2(46.0, 44.0)
		_close_btn.add_theme_font_size_override("font_size", 16)
		for sn in ["normal", "hover", "pressed", "disabled"]:
			_close_btn.add_theme_stylebox_override(sn, _sb(Color(1.0, 1.0, 1.0, 0.075), Color(1.0, 1.0, 1.0, 0.24), 7, 1, 8, 4))
		_close_btn.add_theme_stylebox_override("focus", _sb(Color(1.0, 1.0, 1.0, 0.15), Color(1.0, 0.86, 0.62, 0.65), 7, 1, 8, 4))
		_create_btn.custom_minimum_size = Vector2(0.0, 40.0)
		_reg_btn.custom_minimum_size = Vector2(0.0, 40.0)
		_login_btn.custom_minimum_size = Vector2(0.0, 40.0)
		_join_btn.custom_minimum_size = Vector2(108.0, 40.0)
		_logout_btn.custom_minimum_size = Vector2(0.0, 36.0)
		_leave_btn.custom_minimum_size = Vector2(0.0, 38.0)
		_user_edit.custom_minimum_size = Vector2(0.0, 38.0)
		_pass_edit.custom_minimum_size = Vector2(0.0, 38.0)
		_code_edit.custom_minimum_size = Vector2(0.0, 38.0)
		_entry_btn.visible = false
	else:
		_card.add_theme_stylebox_override("panel", _sb(COL_BG, COL_BORDER, 16, 1, 22, 20))
		_col.add_theme_constant_override("separation", 9)
		_title_label.add_theme_font_size_override("font_size", 23)
		_account_label.add_theme_font_size_override("font_size", 16)
		_conn_label.add_theme_font_size_override("font_size", 13)
		_view_auth.add_theme_constant_override("separation", 6)
		_view_lobby.add_theme_constant_override("separation", 8)
		_view_room.add_theme_constant_override("separation", 7)
		_room_caption_label.add_theme_font_size_override("font_size", 12)
		_room_count_label.add_theme_font_size_override("font_size", 16)
		_message_label.custom_minimum_size = Vector2(0.0, 20.0)
		_auth_hint.visible = true
		_members_scroll.custom_minimum_size = Vector2(0.0, 132.0)
		_members_box.add_theme_constant_override("separation", 4)
		_room_code_edit.custom_minimum_size = Vector2(0.0, 62.0)
		_room_code_edit.add_theme_font_size_override("font_size", 36)
		_room_code_edit.add_theme_stylebox_override("read_only", _sb(Color(0.070, 0.100, 0.140, 0.92), Color(0.98, 0.80, 0.55, 0.55), 12, 1, 14, 10))
		_style_button(_close_btn, "secondary")
		_close_btn.custom_minimum_size = Vector2(36.0, 32.0)
		_close_btn.add_theme_font_size_override("font_size", 14)
		_create_btn.custom_minimum_size = Vector2(0.0, 42.0)
		_reg_btn.custom_minimum_size = Vector2(0.0, 42.0)
		_login_btn.custom_minimum_size = Vector2(0.0, 42.0)
		_join_btn.custom_minimum_size = Vector2(112.0, 42.0)
		_logout_btn.custom_minimum_size = Vector2(0.0, 38.0)
		_leave_btn.custom_minimum_size = Vector2(0.0, 42.0)
		_user_edit.custom_minimum_size = Vector2.ZERO
		_pass_edit.custom_minimum_size = Vector2.ZERO
		_code_edit.custom_minimum_size = Vector2.ZERO
		_entry_btn.visible = not panel_open
	_refresh_entry()
	call_deferred("_layout")


func release_text_focus() -> void:
	for n in _focusables:
		if is_instance_valid(n) and n.has_method("release_focus") and n.has_focus():
			n.release_focus()


func set_gate_blocked(blocked: bool) -> void:
	# P3 强制账号门禁：被阻断时隐藏旧侧栏入口与面板，避免与门禁重叠或从下方操作。
	gate_blocked = blocked
	if _root != null:
		_root.visible = not blocked
	if blocked:
		release_text_focus()


func has_text_focus() -> bool:
	var fo := get_viewport().gui_get_focus_owner()
	return fo == _user_edit or fo == _pass_edit or fo == _code_edit or fo == _room_code_edit


func point_over_entry(point: Vector2) -> bool:
	return _entry_btn.visible and _entry_btn.get_global_rect().has_point(point)


func _rect_str(c: Control) -> String:
	if c == null or not c.is_visible_in_tree():
		return "hidden"
	var r := c.get_global_rect()
	return "%d,%d,%d,%d" % [roundi(r.position.x), roundi(r.position.y), roundi(r.size.x), roundi(r.size.y)]


## 移动端面板坐标取证（只含控件几何/状态，不含账号、房间码以外的秘密；不记录密码）。
func _process(_delta: float) -> void:
	if not mobile_mode or _root == null or gate_blocked or not panel_open:
		_rects_sig = ""
		return
	var view := "room" if _view_room.visible else ("lobby" if _view_lobby.visible else "auth")
	var sig := "view=%s card=%s close=%s msg=%s block=%s" % [view, _rect_str(_card), _rect_str(_close_btn), _rect_str(_message_label), _rect_str(_block_banner)]
	if view == "auth":
		sig += " user=%s pass=%s reg=%s login=%s" % [_rect_str(_user_edit), _rect_str(_pass_edit), _rect_str(_reg_btn), _rect_str(_login_btn)]
	elif view == "lobby":
		sig += " create=%s code=%s join=%s logout=%s" % [_rect_str(_create_btn), _rect_str(_code_edit), _rect_str(_join_btn), _rect_str(_logout_btn)]
	else:
		sig += " roomcode=%s members=%s leave=%s" % [_rect_str(_room_code_edit), _rect_str(_members_scroll), _rect_str(_leave_btn)]
	if sig != _rects_sig:
		_rects_sig = sig
		print("MOBILE_PANEL_RECTS " + sig)


# 测试 / 调试辅助（不涉及任何密码值）
func debug_snapshot() -> Dictionary:
	return {
		"panel_open": panel_open,
		"entry_visible": _entry_btn.visible,
		"entry_text": _entry_btn.text,
		"account_text": _account_label.text,
		"conn_text": _conn_label.text,
		"block_banner_visible": _block_banner.visible,
		"block_text": _block_label.text,
		"message_text": _message_label.text,
		"auth_visible": _view_auth.visible,
		"lobby_visible": _view_lobby.visible,
		"room_visible": _view_room.visible,
		"room_code": _room_code_edit.text,
		"room_count_text": _room_count_label.text,
		"member_rows": _members_box.get_child_count(),
		"reg_disabled": _reg_btn.disabled,
		"login_disabled": _login_btn.disabled,
		"create_disabled": _create_btn.disabled,
		"join_disabled": _join_btn.disabled,
		"logout_disabled": _logout_btn.disabled,
		"code_edit_text": _code_edit.text,
		"password_len": _pass_edit.text.length(),
	}
