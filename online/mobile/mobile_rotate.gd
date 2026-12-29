extends CanvasLayer
## 手机竖屏阻断提示：横屏为主；竖屏时显示明确旋转指引并拦截触摸，不出现半可用界面。

var active: bool = false
var _surface: RotateSurface
var _regular_font: Font
var _bold_font: Font


class RotateSurface extends Control:
	var layer_ref = null

	func _draw() -> void:
		if layer_ref != null:
			layer_ref._draw_surface(self)


func _ready() -> void:
	layer = 110
	process_mode = Node.PROCESS_MODE_ALWAYS
	_surface = RotateSurface.new()
	_surface.layer_ref = self
	_surface.mouse_filter = Control.MOUSE_FILTER_STOP
	_surface.visible = false
	add_child(_surface)
	_surface.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)


func attach_fonts(regular_font: Font, bold_font: Font) -> void:
	_regular_font = regular_font
	_bold_font = bold_font
	if _surface != null:
		_surface.queue_redraw()


func set_active(enabled: bool) -> void:
	active = enabled
	_update_visibility()


func _update_visibility() -> void:
	if _surface == null:
		return
	var vs := get_viewport().get_visible_rect().size
	var portrait := vs.y > vs.x * 1.03
	var show := active and portrait
	if _surface.visible != show:
		_surface.visible = show
		print("MOBILE_ROTATE_OVERLAY visible=%s logical=%dx%d" % [str(show), roundi(vs.x), roundi(vs.y)])
	if show:
		_surface.queue_redraw()


func _process(_delta: float) -> void:
	_update_visibility()


func _font(bold: bool = false) -> Font:
	if bold and _bold_font != null:
		return _bold_font
	if _regular_font != null:
		return _regular_font
	return ThemeDB.fallback_font


func _draw_surface(s: RotateSurface) -> void:
	var size := s.size
	var w := size.x
	var h := size.y
	# 全屏不透明深色（只盖住手机竖屏，不影响桌面横屏路径）。
	s.draw_rect(Rect2(0.0, 0.0, w, h), Color(0.020, 0.032, 0.050, 1.0), true)
	# 细网格工业底纹
	var grid := Color(0.55, 0.76, 0.92, 0.055)
	var gx := 0.0
	while gx < w:
		s.draw_line(Vector2(gx, 0.0), Vector2(gx, h), grid, 1.0)
		gx += 28.0
	var gy := 0.0
	while gy < h:
		s.draw_line(Vector2(0.0, gy), Vector2(w, gy), grid, 1.0)
		gy += 28.0
	var cx := w * 0.5
	var cy := h * 0.32
	# 竖置手机轮廓 + 旋转箭头
	s.draw_set_transform(Vector2(cx, cy), 0.0, Vector2.ONE)
	var pw := 104.0
	var ph := 190.0
	s.draw_rect(Rect2(-pw * 0.5, -ph * 0.5, pw, ph), Color(0.07, 0.11, 0.16, 0.95), true)
	s.draw_rect(Rect2(-pw * 0.5, -ph * 0.5, pw, ph), Color(0.98, 0.80, 0.55, 0.95), false, 3.0)
	s.draw_rect(Rect2(-pw * 0.5 + 7.0, -ph * 0.5 + 14.0, pw - 14.0, ph - 34.0), Color(0.42, 0.72, 0.88, 0.20), true)
	s.draw_rect(Rect2(-14.0, ph * 0.5 - 16.0, 28.0, 6.0), Color(0.82, 0.92, 1.0, 0.80), true)
	s.draw_rect(Rect2(-16.0, -ph * 0.5 + 5.0, 32.0, 4.0), Color(0.82, 0.92, 1.0, 0.55), true)
	s.draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)
	# 旋转方向弧线（围绕手机）
	var arc_c := Vector2(cx, cy)
	s.draw_arc(arc_c, 142.0, deg_to_rad(-150.0), deg_to_rad(-30.0), 32, Color(0.98, 0.80, 0.55, 0.92), 4.0, true)
	s.draw_arc(arc_c, 142.0, deg_to_rad(30.0), deg_to_rad(150.0), 32, Color(0.98, 0.80, 0.55, 0.92), 4.0, true)
	# 箭头三角
	var p1 := arc_c + Vector2(cos(deg_to_rad(-150.0)), sin(deg_to_rad(-150.0))) * 142.0
	var p2 := arc_c + Vector2(cos(deg_to_rad(150.0)), sin(deg_to_rad(150.0))) * 142.0
	s.draw_colored_polygon(PackedVector2Array([p1, p1 + Vector2(-16.0, -10.0), p1 + Vector2(-16.0, 10.0)]), Color(0.98, 0.80, 0.55, 0.95))
	s.draw_colored_polygon(PackedVector2Array([p2, p2 + Vector2(16.0, -10.0), p2 + Vector2(16.0, 10.0)]), Color(0.98, 0.80, 0.55, 0.95))
	# 文案
	var text_y := cy + 192.0
	s.draw_string(_font(true), Vector2(0.0, text_y), "请旋转横屏", HORIZONTAL_ALIGNMENT_CENTER, w, 34, Color(0.97, 0.98, 1.0, 1.0))
	s.draw_string(_font(false), Vector2(0.0, text_y + 42.0), "校园触控版以横屏游玩", HORIZONTAL_ALIGNMENT_CENTER, w, 18, Color(0.98, 0.82, 0.58, 0.96))
	s.draw_string(_font(false), Vector2(0.0, text_y + 72.0), "旋转设备后即可继续登录、行走与参观", HORIZONTAL_ALIGNMENT_CENTER, w, 14, Color(0.72, 0.82, 0.92, 0.92))
	var bw := minf(300.0, w - 48.0)
	var br := Rect2(cx - bw * 0.5, text_y + 98.0, bw, 36.0)
	s.draw_rect(br, Color(0.055, 0.090, 0.125, 0.84), true)
	s.draw_rect(br, Color(0.55, 0.78, 0.92, 0.38), false, 1.0)
	s.draw_string(_font(true), Vector2(br.position.x, br.position.y + 23.0), "SANYA CAMPUS  //  LANDSCAPE MODE", HORIZONTAL_ALIGNMENT_CENTER, br.size.x, 11, Color(0.84, 0.92, 0.98, 0.86))
