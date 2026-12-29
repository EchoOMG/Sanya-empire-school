extends CanvasLayer
## P3 强制账号验证门禁（阻断式）：未验证账号/联机服务下线时覆盖全部游玩入口与游戏输入。
## 仅负责呈现与提交表单；认证、服务状态、离线轮询全部由 OnlineClient 完成，主循环锁由 OnlineRoot 协调。

signal retry_requested()

const COL_BG := Color(0.045, 0.070, 0.105, 0.97)
const COL_BORDER := Color(0.56, 0.78, 0.92, 0.30)
const COL_TEXT := Color(0.95, 0.97, 1.0)
const COL_MUTED := Color(0.68, 0.78, 0.88)
const COL_ACCENT := Color(0.98, 0.80, 0.55)
const COL_TEAL := Color(0.42, 0.86, 0.92)
const COL_ERR := Color(1.0, 0.66, 0.62)
const COL_OK := Color(0.64, 0.95, 0.74)
const COL_WARN := Color(1.0, 0.72, 0.38)
const COL_INFO := Color(0.76, 0.89, 1.0)
const PW_UPPER := "ABCDEFGHJKLMNPQRSTUVWXYZ"
const PW_LOWER := "abcdefghijkmnopqrstuvwxyz"
const PW_DIGIT := "23456789"
const PW_SYMBOL := "!@#%_-+"

var client: Node = null
var font: Font
var font_bold: Font

var _root: Control
var _scroll: ScrollContainer
var _center: CenterContainer
var _card: PanelContainer
var _col: VBoxContainer
var _kicker: Label
var _title: Label
var _subtitle: Label
var _msg_slot: VBoxContainer
var _banner: PanelContainer
var _banner_label: Label
var _notice_label: Label
var _status_view: VBoxContainer
var _status_desc: Label
var _retry_btn: Button
var _offline_view: VBoxContainer
var _offline_warn_panel: PanelContainer
var _offline_head: Label
var _offline_sub: Label
var _offline_note1: Label
var _offline_note2: Label
var _offline_diag: Label
var _offline_since_label: Label
var _offline_poll_label: Label
var _auth_view: VBoxContainer
var _auth_lock_label: Label
var _user_label: Label
var _pass_label: Label
var _user_edit: LineEdit
var _pass_edit: LineEdit
var _tools_row: HBoxContainer
var _tools_hint: Label
var _show_btn: Button
var _rand_btn: Button
var _reg_btn: Button
var _login_btn: Button
var _auth_foot: Label

var _notice_text: String = ""
var _notice_kind: String = "info"
var _was_blocked: bool = false
var _last_attempt_kind: String = ""
var mobile_mode: bool = false
var _rects_sig: String = ""


func setup(p_client: Node, p_font: Font, p_font_bold: Font) -> void:
	client = p_client
	font = p_font
	font_bold = p_font_bold
	layer = 90
	process_mode = Node.PROCESS_MODE_ALWAYS
	_build()
	client.state_changed.connect(_on_client_state_changed)
	client.notice.connect(_on_notice)
	client.auth_succeeded.connect(_on_auth_succeeded)
	get_viewport().size_changed.connect(_on_viewport_resized)
	refresh()


# =====================================================================
# 构建
# =====================================================================

func _sb(bg: Color, border: Color, radius: int = 12, bw: int = 1, mh: int = 16, mv: int = 11) -> StyleBoxFlat:
	var s := StyleBoxFlat.new()
	s.bg_color = bg
	s.border_color = border
	s.set_border_width_all(bw)
	s.set_corner_radius_all(radius)
	s.content_margin_left = float(mh)
	s.content_margin_right = float(mh)
	s.content_margin_top = float(mv)
	s.content_margin_bottom = float(mv)
	return s


func _mk_label(text: String, size: int, color: Color, bold: bool = false) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_override("font", font_bold if bold else font)
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_color", color)
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return l


func _mk_button(text: String, kind: String = "secondary", min_h: float = 46.0, small: bool = false) -> Button:
	var b := Button.new()
	b.text = text
	b.custom_minimum_size = Vector2(0.0, min_h)
	b.focus_mode = Control.FOCUS_NONE
	b.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	b.add_theme_font_override("font", font_bold)
	b.add_theme_font_size_override("font_size", 13 if small else 16)
	var pad_h := 12 if small else 20
	var pad_v := 5 if small else 11
	if kind == "primary":
		b.add_theme_stylebox_override("normal", _sb(Color(0.94, 0.70, 0.34, 0.97), Color(1.0, 0.86, 0.62, 0.95), 10, 1, pad_h, pad_v))
		b.add_theme_stylebox_override("hover", _sb(Color(1.0, 0.80, 0.46, 1.0), Color(1.0, 0.92, 0.74, 1.0), 10, 1, pad_h, pad_v))
		b.add_theme_stylebox_override("pressed", _sb(Color(0.80, 0.58, 0.25, 1.0), Color(0.90, 0.72, 0.42, 1.0), 10, 1, pad_h, pad_v))
		b.add_theme_stylebox_override("disabled", _sb(Color(0.36, 0.32, 0.25, 0.72), Color(1.0, 1.0, 1.0, 0.12), 10, 1, pad_h, pad_v))
		b.add_theme_color_override("font_color", Color(0.09, 0.06, 0.035))
		b.add_theme_color_override("font_hover_color", Color(0.06, 0.04, 0.02))
		b.add_theme_color_override("font_pressed_color", Color(0.06, 0.04, 0.02))
		b.add_theme_color_override("font_disabled_color", Color(0.72, 0.69, 0.62, 0.70))
	elif kind == "warn":
		b.add_theme_stylebox_override("normal", _sb(Color(0.30, 0.17, 0.06, 0.95), Color(1.0, 0.72, 0.38, 0.85), 10, 1, pad_h, pad_v))
		b.add_theme_stylebox_override("hover", _sb(Color(0.42, 0.24, 0.08, 0.98), Color(1.0, 0.86, 0.58, 0.98), 10, 1, pad_h, pad_v))
		b.add_theme_stylebox_override("pressed", _sb(Color(0.24, 0.12, 0.04, 0.98), Color(0.94, 0.72, 0.40, 0.98), 10, 1, pad_h, pad_v))
		b.add_theme_stylebox_override("disabled", _sb(Color(0.20, 0.16, 0.12, 0.6), Color(1.0, 1.0, 1.0, 0.10), 10, 1, pad_h, pad_v))
		b.add_theme_color_override("font_color", Color(1.0, 0.90, 0.76))
		b.add_theme_color_override("font_hover_color", Color(1.0, 0.97, 0.90))
		b.add_theme_color_override("font_pressed_color", Color(1.0, 0.88, 0.70))
		b.add_theme_color_override("font_disabled_color", Color(0.78, 0.70, 0.60, 0.65))
	else:
		b.add_theme_stylebox_override("normal", _sb(Color(1.0, 1.0, 1.0, 0.075), Color(1.0, 1.0, 1.0, 0.24), 10, 1, pad_h, pad_v))
		b.add_theme_stylebox_override("hover", _sb(Color(1.0, 1.0, 1.0, 0.15), Color(1.0, 0.86, 0.62, 0.65), 10, 1, pad_h, pad_v))
		b.add_theme_stylebox_override("pressed", _sb(Color(1.0, 1.0, 1.0, 0.045), Color(0.98, 0.80, 0.55, 0.75), 10, 1, pad_h, pad_v))
		b.add_theme_stylebox_override("disabled", _sb(Color(1.0, 1.0, 1.0, 0.03), Color(1.0, 1.0, 1.0, 0.09), 10, 1, pad_h, pad_v))
		b.add_theme_color_override("font_color", Color(0.90, 0.94, 0.99))
		b.add_theme_color_override("font_hover_color", Color(1.0, 0.95, 0.84))
		b.add_theme_color_override("font_pressed_color", Color(1.0, 0.88, 0.64))
		b.add_theme_color_override("font_disabled_color", Color(0.62, 0.68, 0.74, 0.55))
	return b


func _mk_edit(placeholder: String, max_len: int, secret: bool = false) -> LineEdit:
	var e := LineEdit.new()
	e.placeholder_text = placeholder
	e.max_length = max_len
	e.secret = secret
	e.secret_character = "•"
	e.caret_blink = true
	e.virtual_keyboard_enabled = true
	e.custom_minimum_size = Vector2(0.0, 46.0)
	e.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	e.add_theme_font_override("font", font)
	e.add_theme_font_size_override("font_size", 17)
	e.add_theme_color_override("font_color", Color(0.96, 0.98, 1.0))
	e.add_theme_color_override("font_placeholder_color", Color(0.52, 0.63, 0.74))
	e.add_theme_color_override("caret_color", COL_ACCENT)
	e.add_theme_stylebox_override("normal", _sb(Color(0.025, 0.040, 0.060, 0.95), Color(1.0, 1.0, 1.0, 0.20), 9, 1, 13, 9))
	e.add_theme_stylebox_override("focus", _sb(Color(0.030, 0.048, 0.072, 0.98), Color(0.98, 0.80, 0.55, 0.95), 9, 2, 13, 9))
	e.add_theme_stylebox_override("read_only", _sb(Color(0.070, 0.100, 0.140, 0.92), Color(0.98, 0.80, 0.55, 0.55), 9, 1, 13, 9))
	return e


func _build() -> void:
	_root = Control.new()
	_root.name = "PlayGateRoot"
	_root.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(_root)
	_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	var bg := ColorRect.new()
	bg.name = "PlayGateBackdrop"
	bg.color = Color(0.010, 0.018, 0.030, 0.955)
	bg.mouse_filter = Control.MOUSE_FILTER_STOP
	_root.add_child(bg)
	bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	# 可滚动容器：桌面居中显示；手机横屏/软键盘弹起/小高度时仍可上下滚动到全部表单与按钮。
	_scroll = ScrollContainer.new()
	_scroll.name = "PlayGateScroll"
	_scroll.mouse_filter = Control.MOUSE_FILTER_STOP
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	_scroll.follow_focus = true
	_root.add_child(_scroll)
	_scroll.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	_center = CenterContainer.new()
	_center.name = "PlayGateCenter"
	_center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_center.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_center.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_scroll.add_child(_center)

	_card = PanelContainer.new()
	_card.name = "PlayGateCard"
	_card.custom_minimum_size = Vector2(600.0, 0.0)
	_card.mouse_filter = Control.MOUSE_FILTER_STOP
	_center.add_child(_card)

	_col = VBoxContainer.new()
	_col.add_theme_constant_override("separation", 12)
	_col.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_card.add_child(_col)
	var col := _col

	_kicker = _mk_label("SANYA RELAY CONTROL  //  ACCESS GATE", 12, COL_TEAL, true)
	col.add_child(_kicker)
	_title = _mk_label("账号验证门禁", 34, COL_TEXT, true)
	col.add_child(_title)
	_subtitle = _mk_label("需登录后开始游玩", 18, COL_ACCENT, true)
	col.add_child(_subtitle)

	var line := ColorRect.new()
	line.custom_minimum_size = Vector2(0.0, 1.0)
	line.color = Color(1.0, 1.0, 1.0, 0.14)
	line.mouse_filter = Control.MOUSE_FILTER_IGNORE
	col.add_child(line)

	# 固定高度的消息槽：横幅/提示出现或消失时卡片不位移，登录输入框/按钮坐标保持稳定。
	_msg_slot = VBoxContainer.new()
	_msg_slot.custom_minimum_size = Vector2(0.0, 88.0)
	_msg_slot.add_theme_constant_override("separation", 6)
	_msg_slot.mouse_filter = Control.MOUSE_FILTER_IGNORE
	col.add_child(_msg_slot)
	_banner = PanelContainer.new()
	_banner.visible = false
	_banner.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_banner.add_theme_stylebox_override("panel", _sb(Color(0.32, 0.075, 0.085, 0.96), Color(1.0, 0.56, 0.52, 0.88), 11, 1, 14, 10))
	_msg_slot.add_child(_banner)
	_banner_label = _mk_label("", 17, Color(1.0, 0.90, 0.88), true)
	_banner_label.autowrap_mode = TextServer.AUTOWRAP_OFF
	_banner.add_child(_banner_label)

	_notice_label = _mk_label("", 15, COL_INFO, false)
	_notice_label.autowrap_mode = TextServer.AUTOWRAP_OFF
	_msg_slot.add_child(_notice_label)

	# ---- 状态检测中 / 状态未知可重试 ----
	_status_view = VBoxContainer.new()
	_status_view.visible = false
	_status_view.add_theme_constant_override("separation", 14)
	col.add_child(_status_view)
	_status_desc = _mk_label("正在向本站联机服务确认运行状态与账号会话，请稍候…", 16, COL_MUTED)
	_status_desc.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_status_view.add_child(_status_desc)
	var status_row := HBoxContainer.new()
	status_row.alignment = BoxContainer.ALIGNMENT_BEGIN
	_status_view.add_child(status_row)
	_retry_btn = _mk_button("重试服务检测", "warn", 44.0)
	_retry_btn.custom_minimum_size = Vector2(190.0, 44.0)
	_retry_btn.pressed.connect(_on_retry_pressed)
	status_row.add_child(_retry_btn)

	# ---- 联机服务下线阻断（工业警示） ----
	_offline_view = VBoxContainer.new()
	_offline_view.visible = false
	_offline_view.add_theme_constant_override("separation", 14)
	col.add_child(_offline_view)
	var warn_panel := PanelContainer.new()
	_offline_warn_panel = PanelContainer.new()
	_offline_warn_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_offline_warn_panel.add_theme_stylebox_override("panel", _sb(Color(0.22, 0.105, 0.030, 0.92), Color(1.0, 0.64, 0.28, 0.85), 12, 1, 18, 16))
	_offline_view.add_child(_offline_warn_panel)
	var warn_col := VBoxContainer.new()
	warn_col.add_theme_constant_override("separation", 8)
	_offline_warn_panel.add_child(warn_col)
	_offline_head = _mk_label("SERVICE OFFLINE", 48, COL_WARN, true)
	warn_col.add_child(_offline_head)
	_offline_sub = _mk_label("联机服务已下线，暂停游玩，请稍后再试。", 20, Color(1.0, 0.92, 0.84), true)
	warn_col.add_child(_offline_sub)
	_offline_note1 = _mk_label("玩家游玩入口已阻断 · 在线连接已断开并暂停重连", 14, Color(1.0, 0.80, 0.66))
	warn_col.add_child(_offline_note1)
	_offline_since_label = _mk_label("", 13, Color(0.92, 0.78, 0.68))
	_offline_since_label.visible = false
	_offline_view.add_child(_offline_since_label)
	_offline_note2 = _mk_label("此状态无法关闭或绕过；本地移动、视角、互动与游戏按键均已停用。恢复后将自动变为登录门：旧会话不会复活，请重新输入账号密码登录后再开始游玩。", 15, COL_TEXT)
	_offline_note2.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_offline_note2.custom_minimum_size = Vector2(0.0, 0.0)
	_offline_view.add_child(_offline_note2)
	_offline_poll_label = _mk_label("AUTO RECOVERY PROBE  ·  每约 3 秒检测一次联机服务状态", 13, COL_TEAL, true)
	_offline_view.add_child(_offline_poll_label)

	# ---- 账号验证门（强制登录 / 注册） ----
	_auth_view = VBoxContainer.new()
	_auth_view.visible = false
	_auth_view.add_theme_constant_override("separation", 10)
	col.add_child(_auth_view)
	_auth_lock_label = _mk_label("已锁定游玩 · 验证账号后才能进入校园", 15, COL_INFO, true)
	_auth_view.add_child(_auth_lock_label)
	_user_label = _mk_label("用户名", 14, COL_MUTED, true)
	_auth_view.add_child(_user_label)
	_user_edit = _mk_edit("3–24 位字母、数字或下划线", 24, false)
	_user_edit.name = "GateUsernameEdit"
	_user_edit.virtual_keyboard_type = LineEdit.KEYBOARD_TYPE_DEFAULT
	_auth_view.add_child(_user_edit)
	_pass_label = _mk_label("密码", 14, COL_MUTED, true)
	_auth_view.add_child(_pass_label)
	_pass_edit = _mk_edit("8–72 字节（至少 8 位）", 72, true)
	_pass_edit.name = "GatePasswordEdit"
	_pass_edit.virtual_keyboard_type = LineEdit.KEYBOARD_TYPE_PASSWORD
	_auth_view.add_child(_pass_edit)

	_tools_row = HBoxContainer.new()
	_tools_row.add_theme_constant_override("separation", 10)
	_auth_view.add_child(_tools_row)
	_show_btn = _mk_button("显示密码", "secondary", 32.0, true)
	_show_btn.custom_minimum_size = Vector2(110.0, 32.0)
	_show_btn.pressed.connect(_on_show_pressed)
	_tools_row.add_child(_show_btn)
	_rand_btn = _mk_button("随机强密码", "secondary", 32.0, true)
	_rand_btn.custom_minimum_size = Vector2(130.0, 32.0)
	_rand_btn.tooltip_text = "生成 24 位随机强密码并填入密码框（注册用；可点显示密码查看）"
	_rand_btn.pressed.connect(_on_rand_pressed)
	_tools_row.add_child(_rand_btn)
	_tools_hint = _mk_label("注册可点「随机强密码」，再用「显示密码」查看记录", 12, COL_MUTED)
	_tools_row.add_child(_tools_hint)

	var btn_row := HBoxContainer.new()
	btn_row.add_theme_constant_override("separation", 12)
	_auth_view.add_child(btn_row)
	_reg_btn = _mk_button("注册并登录", "primary", 50.0)
	_reg_btn.name = "GateRegisterButton"
	_reg_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_reg_btn.pressed.connect(_on_register_pressed)
	btn_row.add_child(_reg_btn)
	_login_btn = _mk_button("登录", "secondary", 50.0)
	_login_btn.name = "GateLoginButton"
	_login_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_login_btn.pressed.connect(_on_login_pressed)
	btn_row.add_child(_login_btn)

	_auth_foot = _mk_label("登录是游玩前置，不代表必须进房：验证通过后可单机走校园，也可按 O 建房 / 加入房间。\n已有会话会自动验证并恢复；本页面没有默认账号，也不提供免登录或游客入口。", 13, COL_MUTED)
	_auth_foot.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_auth_foot.custom_minimum_size = Vector2(0.0, 0.0)
	_auth_view.add_child(_auth_foot)

	_user_edit.text_submitted.connect(_on_user_submitted)
	_pass_edit.text_submitted.connect(_on_pass_submitted)


func _on_viewport_resized() -> void:
	if _card != null:
		call_deferred("_layout")


func _layout() -> void:
	if _card == null:
		return
	var vs := get_viewport().get_visible_rect().size
	var w: float = 680.0 if (client != null and client.service_state == "offline") else 600.0
	if mobile_mode:
		w = 680.0 if (client != null and client.service_state == "offline") else 620.0
	w = minf(w, maxf(300.0, vs.x - (20.0 if mobile_mode else 32.0)))
	_card.custom_minimum_size.x = w
	_card.size.x = w


func _card_sb(bg: Color, border: Color, radius: int = 18, bw: int = 1) -> StyleBoxFlat:
	if mobile_mode:
		return _sb(bg, border, 12, bw, 14, 10)
	return _sb(bg, border, radius, bw, 30, 26)


## 触控/小屏布局：压缩纵向高度，让 844×390 横屏一屏完成登录；超高内容仍由 ScrollContainer 滚动。
func set_mobile_mode(enabled: bool) -> void:
	if mobile_mode == enabled and _card != null:
		return
	mobile_mode = enabled
	if _card == null:
		return
	_col.add_theme_constant_override("separation", 5 if enabled else 12)
	_kicker.visible = not enabled
	_title.add_theme_font_size_override("font_size", 25 if enabled else 34)
	_subtitle.add_theme_font_size_override("font_size", 13 if enabled else 18)
	_msg_slot.custom_minimum_size = Vector2(0.0, 26.0 if enabled else 88.0)
	_msg_slot.add_theme_constant_override("separation", 3 if enabled else 6)
	_auth_view.add_theme_constant_override("separation", 5 if enabled else 10)
	_auth_lock_label.add_theme_font_size_override("font_size", 12 if enabled else 15)
	_user_label.visible = not enabled
	_pass_label.visible = not enabled
	_auth_foot.visible = not enabled
	_tools_hint.visible = not enabled
	_tools_row.add_theme_constant_override("separation", 8 if enabled else 10)
	_show_btn.custom_minimum_size = Vector2(104.0 if enabled else 110.0, 34.0 if enabled else 32.0)
	_rand_btn.custom_minimum_size = Vector2(122.0 if enabled else 130.0, 34.0 if enabled else 32.0)
	_show_btn.add_theme_font_size_override("font_size", 13 if enabled else 13)
	_rand_btn.add_theme_font_size_override("font_size", 13 if enabled else 13)
	_user_edit.custom_minimum_size = Vector2(0.0, 42.0 if enabled else 46.0)
	_pass_edit.custom_minimum_size = Vector2(0.0, 42.0 if enabled else 46.0)
	_user_edit.add_theme_font_size_override("font_size", 16 if enabled else 17)
	_pass_edit.add_theme_font_size_override("font_size", 16 if enabled else 17)
	_reg_btn.custom_minimum_size = Vector2(0.0, 46.0 if enabled else 50.0)
	_login_btn.custom_minimum_size = Vector2(0.0, 46.0 if enabled else 50.0)
	_reg_btn.add_theme_font_size_override("font_size", 15 if enabled else 16)
	_login_btn.add_theme_font_size_override("font_size", 15 if enabled else 16)
	_status_desc.add_theme_font_size_override("font_size", 14 if enabled else 16)
	_offline_view.add_theme_constant_override("separation", 7 if enabled else 14)
	_offline_warn_panel.add_theme_stylebox_override("panel", _sb(Color(0.22, 0.105, 0.030, 0.92), Color(1.0, 0.64, 0.28, 0.85), 10, 1, 12 if enabled else 18, 8 if enabled else 16))
	_offline_head.add_theme_font_size_override("font_size", 27 if enabled else 48)
	_offline_sub.add_theme_font_size_override("font_size", 14 if enabled else 20)
	_offline_note1.add_theme_font_size_override("font_size", 12 if enabled else 14)
	_offline_note2.add_theme_font_size_override("font_size", 12 if enabled else 15)
	_offline_note2.text = ("无法关闭或绕过，移动/视角/互动均已停用；恢复后回登录门，旧会话不复活，请重新登录。" if enabled else "此状态无法关闭或绕过；本地移动、视角、互动与游戏按键均已停用。恢复后将自动变为登录门：旧会话不会复活，请重新输入账号密码登录后再开始游玩。")
	_offline_poll_label.add_theme_font_size_override("font_size", 11 if enabled else 13)
	refresh()
	call_deferred("_layout")


# =====================================================================
# 状态刷新
# =====================================================================

func is_blocking() -> bool:
	return _root != null and _root.visible


func _clear_password_field() -> void:
	if _pass_edit != null:
		_pass_edit.text = ""
		_pass_edit.secret = true
		_show_btn.text = "显示密码"


func refresh() -> void:
	if client == null or _root == null:
		return
	var st: String = str(client.service_state)
	var authorized: bool = bool(client.is_play_authorized())
	_root.visible = not authorized
	if authorized:
		release_text_focus()
		_was_blocked = false
		_notice_text = ""
		_notice_kind = "info"
		return
	_was_blocked = true
	var is_offline: bool = st == "offline"
	var is_status: bool = st == "checking" or st == "unavailable"
	var is_auth: bool = st == "online"
	_offline_view.visible = is_offline
	_status_view.visible = is_status
	_auth_view.visible = is_auth

	if is_offline:
		_retry_btn.visible = false
		_msg_slot.visible = false
		_kicker.text = "SYS ALERT  //  RELAY CONTROL  ·  PLAYER ACCESS BLOCKED"
		_title.text = "SERVICE OFFLINE"
		_title.add_theme_color_override("font_color", COL_WARN)
		_subtitle.text = "玩家游玩入口已阻断 · 暂停游玩"
		_subtitle.add_theme_color_override("font_color", COL_WARN)
		_banner.visible = false
		_notice_label.visible = false
		_notice_label.text = ""
		_card.add_theme_stylebox_override("panel", _card_sb(Color(0.055, 0.045, 0.040, 0.985), Color(1.0, 0.64, 0.28, 0.72), 18, 2))
		if str(client.service_offline_since) != "":
			_offline_since_label.visible = true
			_offline_since_label.text = "OFFLINE SINCE  " + str(client.service_offline_since)
		else:
			_offline_since_label.visible = false
		_offline_poll_label.text = "AUTO RECOVERY PROBE  ·  每约 3 秒检测联机服务状态  ·  已探测 %d 次" % int(client.service_poll_count)
	elif is_status:
		_msg_slot.visible = false
		_kicker.text = "SANYA RELAY CONTROL  //  ACCESS GATE  ·  SERVICE CHECK"
		_title.text = "正在验证账号状态…" if st == "checking" else "无法确认联机服务状态"
		_title.add_theme_color_override("font_color", COL_TEXT if st == "checking" else COL_WARN)
		_subtitle.text = "需登录后开始游玩 · 验证通过前保持锁定"
		_subtitle.add_theme_color_override("font_color", COL_ACCENT)
		_banner.visible = false
		_notice_label.visible = false
		_notice_label.text = ""
		_retry_btn.visible = st == "unavailable"
		_status_desc.text = "正在向本站联机服务确认运行状态与账号会话，请稍候…" if st == "checking" else "联机服务状态接口不可用或网络异常。请检查网络后重试；在确认服务可用且账号验证通过前，游戏保持锁定，不会放行游玩。"
		_card.add_theme_stylebox_override("panel", _card_sb(COL_BG, Color(1.0, 0.72, 0.38, 0.45) if st == "unavailable" else COL_BORDER, 18, 1))
	else:
		_retry_btn.visible = false
		_msg_slot.visible = true
		_kicker.text = "SANYA RELAY CONTROL  //  ACCESS GATE  ·  ACCOUNT REQUIRED"
		_title.text = "账号验证门禁"
		_title.add_theme_color_override("font_color", COL_TEXT)
		_subtitle.text = "需登录后开始游玩"
		_subtitle.add_theme_color_override("font_color", COL_ACCENT)
		_card.add_theme_stylebox_override("panel", _card_sb(COL_BG, COL_BORDER, 18, 1))
		var reason := str(client.auth_blocked_reason())
		if reason == "kicked":
			_banner_label.text = "你已被管理员移出，请重新登录。"
			_banner.visible = true
		elif reason == "banned":
			_banner_label.text = "该账号已被封禁，无法登录。"
			_banner.visible = true
		else:
			_banner.visible = false
			_banner_label.text = ""
		_notice_label.visible = _notice_text != ""
		_notice_label.text = _notice_text
		var nc := COL_INFO
		if _notice_kind == "error":
			nc = COL_ERR
		elif _notice_kind == "success":
			nc = COL_OK
		elif _notice_kind == "info":
			nc = COL_INFO
		_notice_label.add_theme_color_override("font_color", nc)
		var busy: bool = bool(client.auth_busy)
		var active_kind: String = str(client.get("_http_kind")) if client.get("_http_kind") != null else ""
		_reg_btn.disabled = busy
		_login_btn.disabled = busy
		_show_btn.disabled = busy
		_rand_btn.disabled = busy
		_user_edit.editable = not busy
		_pass_edit.editable = not busy
		_reg_btn.text = "注册中…" if (busy and active_kind == "register") else "注册并登录"
		_login_btn.text = "登录中…" if (busy and active_kind == "login") else "登录"
		_auth_lock_label.text = "正在验证账号，请稍候…" if busy else "已锁定游玩 · 验证账号后才能进入校园"
	call_deferred("_layout")


func _on_client_state_changed() -> void:
	refresh()


func _on_notice(kind: String, text: String) -> void:
	if mobile_mode:
		print("MOBILE_GATE_NOTICE kind=%s text=%s" % [kind, text])
	if kind == "offline" or kind == "kicked" or kind == "banned":
		_notice_text = ""
		_notice_kind = kind
		if client != null and not client.logged_in:
			_clear_password_field()
	elif kind == "success" and text == "已退出登录。":
		_notice_text = text
		_notice_kind = kind
		_clear_password_field()
	elif kind == "info" and text.contains("服务已恢复"):
		_notice_text = text
		_notice_kind = kind
		_clear_password_field()
	else:
		_notice_text = text
		_notice_kind = kind
	refresh()


func _on_auth_succeeded() -> void:
	_clear_password_field()
	_notice_text = ""
	_last_attempt_kind = ""
	release_text_focus()


func release_text_focus() -> void:
	var fo := get_viewport().gui_get_focus_owner()
	if fo == _user_edit or fo == _pass_edit:
		fo.release_focus()


func has_text_focus() -> bool:
	var fo := get_viewport().gui_get_focus_owner()
	return fo == _user_edit or fo == _pass_edit


# =====================================================================
# 表单动作
# =====================================================================

func _on_user_submitted(_text: String) -> void:
	if _pass_edit != null and _pass_edit.editable:
		_pass_edit.grab_focus()


func _on_pass_submitted(_text: String) -> void:
	if client != null and not client.auth_busy and _reg_btn != null and not _reg_btn.disabled:
		_on_login_pressed()


func _on_show_pressed() -> void:
	if _pass_edit == null:
		return
	_pass_edit.secret = not _pass_edit.secret
	_show_btn.text = "隐藏密码" if not _pass_edit.secret else "显示密码"
	if _pass_edit.visible and _pass_edit.editable:
		_pass_edit.grab_focus()


func _make_random_password() -> String:
	var crypto := Crypto.new()
	var raw := crypto.generate_random_bytes(24)
	var all := PW_UPPER + PW_LOWER + PW_DIGIT + PW_SYMBOL
	var picks: Array = [PW_UPPER[raw[0] % PW_UPPER.length()], PW_LOWER[raw[1] % PW_LOWER.length()], PW_DIGIT[raw[2] % PW_DIGIT.length()], PW_SYMBOL[raw[3] % PW_SYMBOL.length()]]
	for i in range(4, 24):
		picks.append(all[raw[i] % all.length()])
	for i in range(picks.size() - 1, 0, -1):
		var j: int = int(raw[(i * 7 + 3) % raw.size()]) % (i + 1)
		var tmp: Variant = picks[i]
		picks[i] = picks[j]
		picks[j] = tmp
	var out := ""
	for ch in picks:
		out += str(ch)
	return out


func _on_rand_pressed() -> void:
	if client == null or client.auth_busy or client.service_state != "online":
		return
	if _pass_edit == null:
		return
	_pass_edit.text = _make_random_password()
	_pass_edit.secret = true
	if _show_btn != null:
		_show_btn.text = "显示密码"
	if _pass_edit.visible and _pass_edit.editable:
		_pass_edit.grab_focus()
	refresh()


func _on_register_pressed() -> void:
	if client == null or client.auth_busy or client.service_state != "online":
		return
	if _user_edit == null or _pass_edit == null:
		return
	_last_attempt_kind = "register"
	release_text_focus()
	client.register(_user_edit.text, _pass_edit.text)
	refresh()


func _on_login_pressed() -> void:
	if client == null or client.auth_busy or client.service_state != "online":
		return
	if _user_edit == null or _pass_edit == null:
		return
	_last_attempt_kind = "login"
	release_text_focus()
	client.login(_user_edit.text, _pass_edit.text)
	refresh()


func _on_retry_pressed() -> void:
	if client == null or client.auth_busy:
		return
	release_text_focus()
	_notice_text = ""
	retry_requested.emit()
	client.retry_service_check()
	refresh()


# =====================================================================
# 移动端布局取证：只记录控件坐标/可见性，不记录任何输入内容或密码长度
# =====================================================================

func _rect_str(c: Control) -> String:
	if c == null or not c.is_visible_in_tree():
		return "hidden"
	var r := c.get_global_rect()
	return "%d,%d,%d,%d" % [roundi(r.position.x), roundi(r.position.y), roundi(r.size.x), roundi(r.size.y)]


func _process(_delta: float) -> void:
	if not mobile_mode or _root == null or not _root.visible or client == null:
		_rects_sig = ""
		return
	var st := str(client.service_state)
	var sig := "mode=%s st=%s card=%s scroll=%s" % [("offline" if st == "offline" else ("auth" if st == "online" else "status")), st, _rect_str(_card), ("hidden" if _scroll == null else str(_scroll.scroll_vertical))]
	if _auth_view.visible:
		sig += " user=%s pass=%s show=%s rand=%s reg=%s login=%s" % [_rect_str(_user_edit), _rect_str(_pass_edit), _rect_str(_show_btn), _rect_str(_rand_btn), _rect_str(_reg_btn), _rect_str(_login_btn)]
	if _offline_view.visible:
		sig += " offline=%s" % _rect_str(_offline_poll_label)
	if _status_view.visible:
		sig += " retry=%s" % _rect_str(_retry_btn)
	sig += " focus=%s busy=%s" % [str(has_text_focus()), str(client.auth_busy)]
	if sig != _rects_sig:
		_rects_sig = sig
		print("MOBILE_GATE_RECTS " + sig)


# =====================================================================
# 测试 / 调试辅助（不包含密码值）
# =====================================================================

func debug_snapshot() -> Dictionary:
	if client == null or _root == null:
		return {"blocked": false, "mode": "uninitialized"}
	var st: String = str(client.service_state)
	var mode := "authorized"
	if _root.visible:
		if st == "offline":
			mode = "offline"
		elif st == "checking":
			mode = "status_checking"
		elif st == "unavailable":
			mode = "status_unavailable"
		elif st == "online":
			mode = "auth"
		else:
			mode = "blocked_" + st
	var user_focus := has_text_focus()
	return {
		"blocked": _root.visible,
		"mode": mode,
		"service_state": st,
		"offline_since": str(client.service_offline_since),
		"title": _title.text if _title != null else "",
		"subtitle": _subtitle.text if _subtitle != null else "",
		"banner_visible": _banner != null and _banner.visible,
		"banner_text": _banner_label.text if _banner_label != null else "",
		"notice_visible": _notice_label != null and _notice_label.visible,
		"notice_text": _notice_label.text if _notice_label != null else "",
		"notice_kind": _notice_kind,
		"offline_view_visible": _offline_view != null and _offline_view.visible,
		"offline_tag": "SERVICE OFFLINE",
		"offline_cn": "联机服务已下线，暂停游玩，请稍后再试。",
		"offline_poll_text": _offline_poll_label.text if _offline_poll_label != null else "",
		"status_view_visible": _status_view != null and _status_view.visible,
		"retry_visible": _retry_btn != null and _retry_btn.visible,
		"retry_disabled": _retry_btn.disabled if _retry_btn != null else true,
		"auth_visible": _auth_view != null and _auth_view.visible,
		"auth_lock_text": _auth_lock_label.text if _auth_lock_label != null else "",
		"user_len": _user_edit.text.length() if _user_edit != null else 0,
		"pass_len": _pass_edit.text.length() if _pass_edit != null else 0,
		"pass_secret": _pass_edit.secret if _pass_edit != null else true,
		"show_text": _show_btn.text if _show_btn != null else "",
		"reg_disabled": _reg_btn.disabled if _reg_btn != null else true,
		"login_disabled": _login_btn.disabled if _login_btn != null else true,
		"reg_text": _reg_btn.text if _reg_btn != null else "",
		"login_text": _login_btn.text if _login_btn != null else "",
		"pass_editable": _pass_edit.editable if _pass_edit != null else false,
		"user_editable": _user_edit.editable if _user_edit != null else false,
		"poll_count": int(client.service_poll_count),
		"auth_busy": bool(client.auth_busy),
		"focus_in_form": user_focus,
		"root_visible": _root.visible,
		"root_mouse_filter": int(_root.mouse_filter),
	}
