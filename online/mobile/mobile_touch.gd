extends CanvasLayer
## 手机浏览器触控层：左下虚拟摇杆 + 右半屏拖动视角 + 工业风方形动作键。
## 全部使用 InputEventScreenTouch / InputEventScreenDrag（按 index 隔离多指），不依赖原生 Control 触摸按钮。
## 桌面鼠标/键盘路径不动：仅在检测为触屏设备（或首次收到真实 ScreenTouch）时激活。

const JOY_BASE_R = 58.0
const JOY_KNOB_R = 26.0
const JOY_MAX_TRAVEL = 42.0
const JOY_HIT_R = 86.0
const JOY_MARGIN_X = 82.0
const JOY_MARGIN_BOTTOM = 86.0
const BTN_W = 66.0
const BTN_H = 52.0
const BTN_GAP = 8.0
const BTN_MARGIN = 12.0
const START_W = 228.0
const START_H = 52.0

var main: Node = null
var active: bool = false
var playing: bool = false
var armed: bool = false

var _surface: TouchSurface
var _touches: Dictionary = {}
var _joy_vec := Vector2.ZERO
var _bold_font: Font
var _regular_font: Font
var _viewport_sig: String = ""
var _viewport_retry: int = 0
var _last_state_log: float = 0.0
var _portrait: bool = false
var _logged_once_active: bool = false
var _perf_logged_for: String = ""


class TouchSurface extends Control:
	var mobile = null

	func _draw() -> void:
		if mobile != null:
			mobile._draw_surface(self)


func setup(game_main: Node) -> void:
	main = game_main


func _ready() -> void:
	layer = 50
	process_mode = Node.PROCESS_MODE_ALWAYS
	_surface = TouchSurface.new()
	_surface.mobile = self
	_surface.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_surface)
	_surface.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	# 在 main 构建 UI 前完成显示/视口适配（DPR>1 时让 2D 逻辑坐标等于 CSS 像素，避免手机字太小）。
	if _detect_touch_device():
		_activate("device_detect")


func _js(expr: String, default_value: Variant = null) -> Variant:
	if not OS.has_feature("web"):
		return default_value
	var v: Variant = JavaScriptBridge.eval(expr, true)
	return default_value if v == null else v


func _detect_touch_device() -> bool:
	if not OS.has_feature("web"):
		return DisplayServer.is_touchscreen_available()
	var forced := str(_js("(window.location.search||'').indexOf('touch=1')>=0", false))
	if forced == "true":
		return true
	var q := "(function(){try{var c=window.matchMedia&&window.matchMedia('(pointer: coarse)').matches;var n=navigator.maxTouchPoints||0;var small=Math.min(window.innerWidth||9999,window.innerHeight||9999)<=1000;return !!(c||(n>0&&small));}catch(e){return false;}})()"
	return bool(_js(q, false))


func _activate(source: String) -> void:
	if active:
		return
	active = true
	_configure_viewport(true)
	if main != null and main.has_method("_on_mobile_touch_mode_changed"):
		main._on_mobile_touch_mode_changed(true)
	print("MOBILE_TOUCH_MODE active=true source=%s" % source)


## 让 Godot 的 2D 逻辑尺寸等于浏览器 CSS 像素；3D 的实际渲染分辨率仍保留且按像素数降采样以适配弱 GPU。
func _configure_viewport(force_log: bool = false) -> void:
	if not OS.has_feature("web"):
		return
	var iw := float(_js("window.innerWidth||0", 0))
	var ih := float(_js("window.innerHeight||0", 0))
	var dpr := float(_js("window.devicePixelRatio||1", 1))
	if iw < 2.0 or ih < 2.0:
		return
	var sig := "%dx%d@%.3f" % [roundi(iw), roundi(ih), dpr]
	if sig == _viewport_sig and not force_log:
		return
	_viewport_sig = sig
	var win := get_window()
	if win != null:
		win.content_scale_mode = Window.CONTENT_SCALE_MODE_CANVAS_ITEMS
		win.content_scale_aspect = Window.CONTENT_SCALE_ASPECT_IGNORE
		var want := Vector2i(roundi(iw), roundi(ih))
		if win.content_scale_size != want:
			win.content_scale_size = want
	var bw := iw * dpr
	var bh := ih * dpr
	var target_px := 900000.0
	var s3 := clampf(sqrt(target_px / maxf(1.0, bw * bh)), 0.5, 1.0)
	# 844x390@1x: 1.0；@2x: ~0.83；@3x: ~0.55。3D 降采样，2D UI 仍为高清矢量。
	get_viewport().scaling_3d_scale = s3
	_viewport_retry = 3
	call_deferred("_log_viewport_state", sig, iw, ih, dpr, s3)


func _log_viewport_state(sig: String, iw: float, ih: float, dpr: float, s3: float) -> void:
	var vs := get_viewport().get_visible_rect().size
	var ws := Vector2.ZERO
	if get_window() != null:
		ws = Vector2(get_window().size)
	print("MOBILE_VIEWPORT css=%dx%d dpr=%.3f logical=%dx%d window_px=%dx%d scale3d=%.3f mode=canvas_items" % [roundi(iw), roundi(ih), dpr, roundi(vs.x), roundi(vs.y), roundi(ws.x), roundi(ws.y), s3])


func _is_portrait() -> bool:
	var vs := get_viewport().get_visible_rect().size
	return vs.y > vs.x * 1.03


func _surface_size() -> Vector2:
	if _surface != null and _surface.size.x > 1.0 and _surface.size.y > 1.0:
		return _surface.size
	return get_viewport().get_visible_rect().size


func _joy_center() -> Vector2:
	var s := _surface_size()
	return Vector2(JOY_MARGIN_X, s.y - JOY_MARGIN_BOTTOM)


func _action_buttons() -> Array:
	var s := _surface_size()
	var x0 := s.x - BTN_MARGIN - BTN_W * 2.0 - BTN_GAP
	var y0 := s.y - BTN_MARGIN - BTN_H * 2.0 - BTN_GAP
	return [
		{"id": "e", "rect": Rect2(x0, y0, BTN_W, BTN_H), "label": "互动", "sub": "E"},
		{"id": "t", "rect": Rect2(x0 + BTN_W + BTN_GAP, y0, BTN_W, BTN_H), "label": "19楼", "sub": "T"},
		{"id": "o", "rect": Rect2(x0, y0 + BTN_H + BTN_GAP, BTN_W, BTN_H), "label": "联机", "sub": "O"},
		{"id": "pause", "rect": Rect2(x0 + BTN_W + BTN_GAP, y0 + BTN_H + BTN_GAP, BTN_W, BTN_H), "label": "暂停", "sub": "||"},
	]


func _start_rect() -> Rect2:
	var s := _surface_size()
	return Rect2(s.x * 0.5 - START_W * 0.5, s.y - 16.0 - START_H, START_W, START_H)


func _look_min_x() -> float:
	return _surface_size().x * 0.34


func _hit_button(pos: Vector2) -> String:
	for b in _action_buttons():
		if (b["rect"] as Rect2).has_point(pos):
			return str(b["id"])
	return ""


func attach_fonts(regular_font: Font, bold_font: Font) -> void:
	_regular_font = regular_font
	_bold_font = bold_font


func _current_ui_state() -> Dictionary:
	if main == null or not bool(main.get("mobile_ui_ready")):
		return {"authorized": false, "blocked": true, "panel_open": false, "transitioning": false, "playing": false, "armed": false}
	var authorized := true
	var panel_open := false
	if main.get("online") != null:
		authorized = not bool(main.online.gate_active())
		panel_open = bool(main.online.panel_open)
	var blocked := bool(main.get("play_locked"))
	var transitioning := bool(main.get("transitioning"))
	var captured := bool(main.get("mouse_captured"))
	var play := authorized and not blocked and captured and not panel_open and not transitioning
	var arm := authorized and not blocked and not captured and not panel_open and not transitioning
	return {"authorized": authorized, "blocked": blocked, "panel_open": panel_open, "transitioning": transitioning, "playing": play, "armed": arm}


func _process(delta: float) -> void:
	if main == null or not bool(main.get("mobile_ui_ready")):
		return
	_viewport_retry -= 1
	if _viewport_retry == 0:
		_configure_viewport(false)
	if not active:
		return
	var now := Time.get_ticks_msec()
	# 浏览器地址栏收放 / 横竖屏切换通过 JS innerWidth/innerHeight 捕获。
	if OS.has_feature("web") and Engine.get_process_frames() % 20 == 0:
		_configure_viewport(false)
	var portrait := _is_portrait()
	if portrait != _portrait:
		_portrait = portrait
		_reset_touches()
		if _surface != null:
			_surface.visible = false
		print("MOBILE_PORTRAIT value=%s logical=%dx%d" % [str(portrait), roundi(get_viewport().get_visible_rect().size.x), roundi(get_viewport().get_visible_rect().size.y)])
	if _portrait:
		_set_move_vector(Vector2.ZERO)
		return
	var st := _current_ui_state()
	var was_playing: bool = playing
	var was_armed: bool = armed
	playing = bool(st["playing"])
	armed = bool(st["armed"])
	if was_playing and not playing:
		_reset_touches()
		_set_move_vector(Vector2.ZERO)
	if not authorized_or_visible(st):
		_set_move_vector(Vector2.ZERO)
	if _surface != null:
		_surface.visible = playing or armed
		if playing != was_playing or armed != was_armed:
			_surface.queue_redraw()
	# 推进模拟时间：每 ~0.4s 记录真实位置/视角/触控，供本地回归与截图取证。
	if playing:
		_last_state_log += delta
		if _last_state_log >= 0.4:
			_last_state_log = 0.0
			_log_state()
	else:
		_last_state_log = 0.4


func authorized_or_visible(st: Dictionary) -> bool:
	return bool(st["playing"]) or bool(st["armed"])


func _log_state() -> void:
	if main == null:
		return
	var roles: Array = []
	for k in _touches.keys():
		var t: Dictionary = _touches[k]
		var s := str(t.get("role", "?"))
		if s == "btn":
			s += ":" + str(t.get("id", "?"))
		roles.append(s)
	roles.sort()
	var p: Vector3 = main.get("player_pos")
	print("MOBILE_TOUCH_STATE pos=(%.2f,%.2f,%.2f) yaw_deg=%.2f pitch_deg=%.2f joy=(%.2f,%.2f) touches=%s count=%d mode=%s play_locked=%s captured=%s transition=%s" % [
		p.x, p.y, p.z, rad_to_deg(float(main.get("yaw"))), rad_to_deg(float(main.get("pitch"))),
		_joy_vec.x, _joy_vec.y, ",".join(roles) if not roles.is_empty() else "-", _touches.size(),
		str(main.get("mode")), str(main.get("play_locked")), str(main.get("mouse_captured")), str(main.get("transitioning"))])


func _set_move_vector(v: Vector2) -> void:
	if _joy_vec.distance_to(v) > 0.0001 or (v == Vector2.ZERO and not _joy_vec.is_zero_approx()):
		_joy_vec = v
		if _surface != null:
			_surface.queue_redraw()
	if main != null and main.get("touch_move") != null:
		main.touch_move = _joy_vec


func _reset_touches() -> void:
	_touches.clear()
	_joy_vec = Vector2.ZERO
	if main != null and main.get("touch_move") != null:
		main.touch_move = Vector2.ZERO
	if _surface != null:
		_surface.queue_redraw()


func _recalc_joy() -> void:
	for k in _touches.keys():
		var t: Dictionary = _touches[k]
		if str(t.get("role", "")) == "joy":
			var origin: Vector2 = t.get("origin", _joy_center())
			var pos: Vector2 = t.get("last_pos", origin)
			var off := pos - origin
			if off.length() > JOY_MAX_TRAVEL:
				off = off.normalized() * JOY_MAX_TRAVEL
			var v := off / JOY_MAX_TRAVEL
			if v.length() < 0.12:
				v = Vector2.ZERO
			t["off"] = off
			_set_move_vector(v)
			return
	_set_move_vector(Vector2.ZERO)


func _activate_from_touch() -> void:
	if active:
		return
	_activate("InputEventScreenTouch")


func _input(event: InputEvent) -> void:
	if main == null or not bool(main.get("mobile_ui_ready")):
		return
	if not active:
		if event is InputEventScreenTouch or event is InputEventScreenDrag:
			_activate_from_touch()
			if main != null and main.has_method("_on_mobile_touch_mode_changed"):
				main._on_mobile_touch_mode_changed(true)
		else:
			return
	if _is_portrait():
		return
	if event is InputEventScreenTouch:
		_handle_touch(event as InputEventScreenTouch)
	elif event is InputEventScreenDrag:
		_handle_drag(event as InputEventScreenDrag)


func _handle_touch(ev: InputEventScreenTouch) -> void:
	var idx := ev.index
	if ev.pressed:
		if _touches.has(idx):
			_drop_touch(idx, false)
		var st := _current_ui_state()
		# 强制门/下线/检查中：不消费事件，让原生登录门 ScrollContainer / LineEdit / Button 正常收到触摸。
		if not bool(st["authorized"]) or bool(st["blocked"]):
			print("MOBILE_INPUT_BLOCKED source=touch index=%d reason=gate" % idx)
			return
		if bool(st["panel_open"]) or bool(st["transitioning"]):
			return
		if not bool(st["playing"]):
			if bool(st["armed"]) and _start_rect().has_point(ev.position):
				_touches[idx] = {"role": "start", "last_pos": ev.position}
				if _surface != null:
					_surface.queue_redraw()
				get_viewport().set_input_as_handled()
			return
		var bid := _hit_button(ev.position)
		if bid != "":
			_touches[idx] = {"role": "btn", "id": bid, "last_pos": ev.position}
			print("MOBILE_TOUCH_DOWN index=%d role=btn:%s touches=%d" % [idx, bid, _touches.size()])
			if _surface != null:
				_surface.queue_redraw()
			get_viewport().set_input_as_handled()
			return
		var jc := _joy_center()
		if ev.position.distance_to(jc) <= JOY_HIT_R:
			_touches[idx] = {"role": "joy", "origin": jc, "last_pos": ev.position, "off": Vector2.ZERO}
			_recalc_joy()
			print("MOBILE_TOUCH_JOY_START index=%d pos=(%d,%d) touches=%d" % [idx, roundi(ev.position.x), roundi(ev.position.y), _touches.size()])
			get_viewport().set_input_as_handled()
			return
		if ev.position.x >= _look_min_x():
			_touches[idx] = {"role": "look", "last_pos": ev.position, "moved": 0.0}
			print("MOBILE_TOUCH_LOOK_START index=%d pos=(%d,%d) touches=%d" % [idx, roundi(ev.position.x), roundi(ev.position.y), _touches.size()])
			get_viewport().set_input_as_handled()
			return
		# 游玩中其他空白触摸也吃掉，避免穿透触发原生 UI / 模拟鼠标。
		_touches[idx] = {"role": "none", "last_pos": ev.position}
		get_viewport().set_input_as_handled()
		return
	# 抬起
	if not _touches.has(idx):
		return
	var t: Dictionary = _touches[idx]
	var role := str(t.get("role", ""))
	_touches.erase(idx)
	match role:
		"joy":
			_recalc_joy()
			print("MOBILE_TOUCH_JOY_END index=%d" % idx)
		"look":
			print("MOBILE_TOUCH_LOOK_END index=%d moved_px=%.0f" % [idx, float(t.get("moved", 0.0))])
		"btn":
			var bid := str(t.get("id", ""))
			var still := _hit_button(ev.position)
			if still == bid:
				print("MOBILE_BUTTON index=%d id=%s" % [idx, bid])
				_trigger_button(bid)
		"start":
			if _start_rect().has_point(ev.position) and bool(_current_ui_state().get("armed", false)):
				print("MOBILE_START_TAP index=%d" % idx)
				_trigger_start()
		_:
			pass
	if _surface != null:
		_surface.queue_redraw()
	get_viewport().set_input_as_handled()


func _drop_touch(idx: int, recalc: bool = true) -> void:
	if not _touches.has(idx):
		return
	_touches.erase(idx)
	if recalc:
		_recalc_joy()


func _handle_drag(ev: InputEventScreenDrag) -> void:
	var idx := ev.index
	if not _touches.has(idx):
		return
	var t: Dictionary = _touches[idx]
	var role := str(t.get("role", ""))
	if role == "joy":
		t["last_pos"] = ev.position
		t["off"] = (ev.position - (t.get("origin", _joy_center()) as Vector2)).limit_length(JOY_MAX_TRAVEL)
		_recalc_joy()
		get_viewport().set_input_as_handled()
	elif role == "look":
		var prev_pos: Vector2 = t.get("last_pos", ev.position)
		var delta_pos := ev.position - prev_pos
		t["last_pos"] = ev.position
		t["moved"] = float(t.get("moved", 0.0)) + delta_pos.length()
		if delta_pos.length_squared() > 0.0 and main != null and main.has_method("_apply_touch_look"):
			main._apply_touch_look(delta_pos.x, delta_pos.y)
		get_viewport().set_input_as_handled()
	elif role == "btn":
		get_viewport().set_input_as_handled()


func _trigger_start() -> void:
	if main != null and main.has_method("_mobile_touch_start"):
		main._mobile_touch_start()


func _trigger_button(id: String) -> void:
	if main != null and main.has_method("_mobile_touch_action"):
		main._mobile_touch_action(id)


# =====================================================================
# 绘制：全部为工业风方形/少圆角半透明控件（逻辑像素单位）
# =====================================================================

func _font(bold: bool = false) -> Font:
	if bold and _bold_font != null:
		return _bold_font
	if _regular_font != null:
		return _regular_font
	return ThemeDB.fallback_font


func _draw_corner_brackets(s: TouchSurface, r: Rect2, color: Color, length: float = 7.0, width: float = 2.0) -> void:
	# 四角工业定位角标
	var x0 := r.position.x
	var y0 := r.position.y
	var x1 := r.end.x
	var y1 := r.end.y
	s.draw_line(Vector2(x0, y0 + length), Vector2(x0, y0), color, width)
	s.draw_line(Vector2(x0, y0), Vector2(x0 + length, y0), color, width)
	s.draw_line(Vector2(x1 - length, y0), Vector2(x1, y0), color, width)
	s.draw_line(Vector2(x1, y0), Vector2(x1, y0 + length), color, width)
	s.draw_line(Vector2(x0, y1 - length), Vector2(x0, y1), color, width)
	s.draw_line(Vector2(x0, y1), Vector2(x0 + length, y1), color, width)
	s.draw_line(Vector2(x1 - length, y1), Vector2(x1, y1), color, width)
	s.draw_line(Vector2(x1, y1), Vector2(x1, y1 - length), color, width)


func _draw_surface(s: TouchSurface) -> void:
	if not active or _portrait or main == null:
		return
	var size := s.size
	var w := size.x
	var h := size.y
	if playing:
		# 左上轻量触控提示条（桌面标题卡在移动端隐藏，把左上留给操作说明）
		var hint_rect := Rect2(10.0, 10.0, 300.0, 26.0)
		s.draw_rect(hint_rect, Color(0.035, 0.060, 0.09, 0.64), true)
		s.draw_rect(hint_rect, Color(0.50, 0.76, 0.90, 0.32), false, 1.0)
		s.draw_rect(Rect2(10.0, 10.0, 3.0, 26.0), Color(0.98, 0.80, 0.55, 0.9), true)
		s.draw_string(_font(true), Vector2(21.0, 28.0), "TOUCH  //  左摇杆移动 · 右半屏拖动环视", HORIZONTAL_ALIGNMENT_LEFT, -1.0, 12, Color(0.92, 0.96, 1.0, 0.92))

		# ---- 左下虚拟摇杆 ----
		var jc := _joy_center()
		var joy_live := false
		for k in _touches.keys():
			if str((_touches[k] as Dictionary).get("role", "")) == "joy":
				joy_live = true
				break
		var base := Color(0.035, 0.060, 0.085, 0.58)
		var border := Color(0.82, 0.91, 0.98, 0.62 if joy_live else 0.40)
		var accent := Color(0.98, 0.80, 0.55, 0.96 if joy_live else 0.62)
		# 方形工业底座 + 圆形摇杆环（少圆角）
		var plate := Rect2(jc.x - 68.0, jc.y - 68.0, 136.0, 136.0)
		s.draw_rect(plate, base, true)
		s.draw_rect(plate, Color(1.0, 1.0, 1.0, 0.16), false, 1.0)
		_draw_corner_brackets(s, plate.grow(-3.0), border, 9.0, 2.0)
		s.draw_arc(jc, JOY_BASE_R, 0.0, TAU, 40, border, 2.0, true)
		s.draw_arc(jc, JOY_BASE_R * 0.58, 0.0, TAU, 32, Color(0.82, 0.91, 0.98, 0.22), 1.0, true)
		# 方向刻线（上右下左）
		for ang in [0.0, PI * 0.5, PI, PI * 1.5]:
			var dir := Vector2(cos(ang), sin(ang))
			s.draw_line(jc + dir * (JOY_BASE_R + 3.0), jc + dir * (JOY_BASE_R + 11.0), accent, 2.0)
		s.draw_string(_font(true), Vector2(jc.x - 36.0, jc.y + 78.0), "MOVE 移动", HORIZONTAL_ALIGNMENT_CENTER, 72.0, 10, Color(0.86, 0.92, 0.98, 0.68))
		var koff := _joy_vec * JOY_MAX_TRAVEL
		var kc := jc + koff
		var knob_rect := Rect2(kc.x - JOY_KNOB_R, kc.y - JOY_KNOB_R, JOY_KNOB_R * 2.0, JOY_KNOB_R * 2.0)
		s.draw_rect(knob_rect, Color(0.07, 0.105, 0.14, 0.92), true)
		s.draw_rect(knob_rect, accent, false, 2.0)
		s.draw_line(kc - Vector2(10.0, 0.0), kc + Vector2(10.0, 0.0), Color(0.95, 0.97, 1.0, 0.85), 2.0)
		s.draw_line(kc - Vector2(0.0, 10.0), kc + Vector2(0.0, 10.0), Color(0.95, 0.97, 1.0, 0.85), 2.0)
		s.draw_rect(Rect2(kc.x - 5.0, kc.y - 5.0, 10.0, 10.0), accent, false, 1.0)

		# ---- 右下动作键 ----
		var pressed_ids: Array = []
		for k in _touches.keys():
			var tt: Dictionary = _touches[k]
			if str(tt.get("role", "")) == "btn":
				pressed_ids.append(str(tt.get("id", "")))
		for b in _action_buttons():
			var r: Rect2 = b["rect"]
			var bid := str(b["id"])
			var down := pressed_ids.has(bid)
			var fill := Color(0.98, 0.80, 0.55, 0.88) if down else Color(0.045, 0.075, 0.105, 0.72)
			var edge := Color(1.0, 0.92, 0.78, 0.98) if down else Color(0.72, 0.86, 0.96, 0.52)
			var tcol := Color(0.08, 0.06, 0.035, 1.0) if down else Color(0.95, 0.97, 1.0, 0.96)
			var sc := Color(0.10, 0.08, 0.05, 0.82) if down else Color(0.98, 0.82, 0.58, 0.88)
			s.draw_rect(r, fill, true)
			s.draw_rect(r, edge, false, 1.5)
			_draw_corner_brackets(s, r.grow(-3.0), edge, 6.0, 2.0)
			# 顶部 3px 色条
			s.draw_rect(Rect2(r.position.x + 3.0, r.position.y + 3.0, r.size.x - 6.0, 3.0), sc, true)
			s.draw_string(_font(true), Vector2(r.position.x, r.position.y + 30.0), str(b["label"]), HORIZONTAL_ALIGNMENT_CENTER, r.size.x, 17, tcol)
			s.draw_string(_font(false), Vector2(r.position.x + r.size.x - 25.0, r.position.y + 16.0), str(b["sub"]), HORIZONTAL_ALIGNMENT_CENTER, 22.0, 9, sc)
		var ssize := _surface_size()
		var x0 := ssize.x - BTN_MARGIN - BTN_W * 2.0 - BTN_GAP
		var y0 := ssize.y - BTN_MARGIN - BTN_H * 2.0 - BTN_GAP
		s.draw_string(_font(false), Vector2(x0 - 4.0, y0 - 7.0), "右半屏拖动 · 看视角", HORIZONTAL_ALIGNMENT_LEFT, 170.0, 10, Color(0.88, 0.94, 1.0, 0.62))

	if armed and not playing:
		# 强制登录通过后的开始/继续：触屏大按钮放在最上层（高于开始遮罩，低于门禁/黑屏过渡）。
		var r := _start_rect()
		var is_down := false
		for k in _touches.keys():
			if str((_touches[k] as Dictionary).get("role", "")) == "start":
				is_down = true
		var fill := Color(0.82, 0.62, 0.30, 0.98) if is_down else Color(0.94, 0.70, 0.34, 0.97)
		s.draw_rect(r, fill, true)
		s.draw_rect(r, Color(1.0, 0.90, 0.72, 0.98), false, 2.0)
		_draw_corner_brackets(s, r.grow(-4.0), Color(0.13, 0.09, 0.04, 0.9), 8.0, 2.0)
		s.draw_string(_font(true), Vector2(r.position.x, r.position.y + 27.0), "▶  开始 / 继续", HORIZONTAL_ALIGNMENT_CENTER, r.size.x, 19, Color(0.09, 0.06, 0.035, 1.0))
		s.draw_string(_font(false), Vector2(r.position.x, r.position.y + 44.0), "触控模式 · 点按进入校园", HORIZONTAL_ALIGNMENT_CENTER, r.size.x, 10, Color(0.14, 0.09, 0.04, 0.88))
