extends Node3D
## 19 号楼中庭 LED：已获公开展示授权的课件静态页轮播（最终公开 WebP，共 33 页）。
## 授权演示页已导出并压缩为 WebP；运行时逐页解码，只常驻一张 GPU 贴图。
## 不加碰撞体、不接管输入；自动计时不受登录门禁或玩家位置影响。

# ---- 可调参数 ----
const SLIDE_INTERVAL_SEC := 8.0
const PAGE_COUNT := 33
const USE_PAGEUP_PAGEDOWN_NEAR_SCREEN := true

# ---- GLB 内实测 LED 发光底板的局部几何（b19_root 坐标）----
const SCREEN_WIDTH_M := 8.0
const SCREEN_HEIGHT_M := 4.5
const SCREEN_CENTER_LOCAL := Vector3(6.944, 2.75, 0.0)
const SCREEN_YAW_DEG := 90.0
const SLIDE_DIR := "res://assets/slides"
const SLIDE_SUFFIX := ".webp.bin"
const LEGACY_LED_PREFIX := "B19_WestScreen_LED"
const LEGACY_LABEL_PREFIX := "B19_LED_"

var current_page: int = 0
var pages_presented: int = 0

var _ready_ok: bool = false
var _cycle_time: float = 0.0
var _encoded_pages: Array[PackedByteArray] = []
var _texture: ImageTexture = null
var _material: StandardMaterial3D = null
var _quad: MeshInstance3D = null
var _game_main: Node = null
var _legacy_meshes_hidden: int = 0
var _legacy_labels_hidden: int = 0


func _ready() -> void:
	_game_main = _find_game_main()
	if not _load_encoded_pages():
		push_error("B19_PPT_SCREEN_ERROR reason=missing_or_empty_pages")
		set_process(false)
		return
	if not _present_page(0, "startup"):
		push_error("B19_PPT_SCREEN_ERROR reason=first_page_decode_failed")
		set_process(false)
		return
	# 贴图成功就绪后才替换旧宣传内容；Frame/Cabinet/Stand 及原碰撞全部保留。
	_hide_legacy_content()
	_ready_ok = true
	print("B19_PPT_SCREEN_READY pages=%d interval_sec=%.2f texture_size=%dx%d geometry=%.2fx%.2fm local_center=%s yaw_deg=%.1f legacy_meshes_hidden=%d legacy_labels_hidden=%d manual_keys=%s" % [
		PAGE_COUNT, SLIDE_INTERVAL_SEC, _texture.get_width(), _texture.get_height(),
		SCREEN_WIDTH_M, SCREEN_HEIGHT_M, str(SCREEN_CENTER_LOCAL), SCREEN_YAW_DEG,
		_legacy_meshes_hidden, _legacy_labels_hidden, "PAGEUP/PAGEDOWN_NEAR_SCREEN"])


func _find_game_main() -> Node:
	var n: Node = get_parent()
	while n != null:
		if n.has_method("_toggle_b19_visit"):
			return n
		n = n.get_parent()
	return null


func _load_encoded_pages() -> bool:
	_encoded_pages.clear()
	for i in range(PAGE_COUNT):
		var path := "%s/slide-%02d%s" % [SLIDE_DIR, i + 1, SLIDE_SUFFIX]
		if not FileAccess.file_exists(path):
			push_error("B19_PPT_SCREEN_ERROR reason=missing_page path=%s" % path)
			return false
		var bytes := FileAccess.get_file_as_bytes(path)
		if bytes.is_empty():
			push_error("B19_PPT_SCREEN_ERROR reason=empty_page path=%s" % path)
			return false
		_encoded_pages.append(bytes)
	return true


func _decode_page(page_index: int) -> Image:
	var image := Image.new()
	var err := image.load_webp_from_buffer(_encoded_pages[page_index])
	if err != OK:
		push_error("B19_PPT_SCREEN_ERROR reason=webp_decode page=%d err=%d" % [page_index + 1, err])
		return null
	image.convert(Image.FORMAT_RGBA8)
	err = image.generate_mipmaps()
	if err != OK:
		push_error("B19_PPT_SCREEN_ERROR reason=mipmaps page=%d err=%d" % [page_index + 1, err])
		return null
	if image.get_width() * 9 != image.get_height() * 16:
		push_error("B19_PPT_SCREEN_ERROR reason=aspect page=%d size=%dx%d" % [page_index + 1, image.get_width(), image.get_height()])
		return null
	return image


func _ensure_quad() -> bool:
	if _quad != null:
		return true
	if _material == null or _texture == null:
		return false
	var mesh := QuadMesh.new()
	mesh.size = Vector2(SCREEN_WIDTH_M, SCREEN_HEIGHT_M)
	mesh.material = _material
	_quad = MeshInstance3D.new()
	_quad.name = "B19PptSlideQuad"
	_quad.mesh = mesh
	_quad.position = SCREEN_CENTER_LOCAL
	_quad.rotation_degrees = Vector3(0.0, SCREEN_YAW_DEG, 0.0)
	_quad.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_quad.extra_cull_margin = 0.25
	add_child(_quad)
	return true


func _present_page(page_index: int, reason: String) -> bool:
	if page_index < 0 or page_index >= _encoded_pages.size():
		return false
	var image := _decode_page(page_index)
	if image == null:
		return false
	if _texture == null:
		_texture = ImageTexture.create_from_image(image)
		_material = StandardMaterial3D.new()
		_material.resource_name = "B19_Ppt_Unshaded_Public"
		_material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		_material.albedo_color = Color.WHITE
		_material.albedo_texture = _texture
		_material.transparency = BaseMaterial3D.TRANSPARENCY_DISABLED
		_material.cull_mode = BaseMaterial3D.CULL_DISABLED
		_material.depth_draw_mode = BaseMaterial3D.DEPTH_DRAW_OPAQUE_ONLY
		_material.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
		_material.disable_ambient_light = true
		_material.disable_receive_shadows = true
		_material.disable_fog = true
		if not _ensure_quad():
			return false
	else:
		_texture.update(image)
	current_page = page_index
	pages_presented += 1
	_cycle_time = 0.0
	print("B19_PPT_PAGE page=%d total=%d interval_sec=%.2f reason=%s presented=%d" % [
		current_page + 1, PAGE_COUNT, SLIDE_INTERVAL_SEC, reason, pages_presented])
	return true


func _hide_legacy_content() -> void:
	var root := get_parent()
	if root == null:
		return
	for child in root.get_children():
		if child is Label3D and String(child.name).begins_with(LEGACY_LABEL_PREFIX):
			(child as Label3D).visible = false
			_legacy_labels_hidden += 1
	var model := root.get_node_or_null("B19_Teaching_Building_v0_6_Event")
	if model == null:
		return
	for child in model.find_children(LEGACY_LED_PREFIX + "*", "MeshInstance3D", true, false):
		(child as MeshInstance3D).visible = false
		_legacy_meshes_hidden += 1


func _process(delta: float) -> void:
	if not _ready_ok:
		return
	_cycle_time += delta
	if _cycle_time < SLIDE_INTERVAL_SEC:
		return
	# tab 失焦后恢复时用整周期取模，保证最终停在正确页而不是连续快闪所有欠下的页。
	var steps := int(floor(_cycle_time / SLIDE_INTERVAL_SEC))
	_cycle_time -= float(steps) * SLIDE_INTERVAL_SEC
	var target := (current_page + steps) % PAGE_COUNT
	if not _present_page(target, "timer"):
		push_warning("B19_PPT_PAGE_ADVANCE_DEFERRED page=%d total=%d" % [target + 1, PAGE_COUNT])


func _unhandled_key_input(event: InputEvent) -> void:
	if not _ready_ok or not USE_PAGEUP_PAGEDOWN_NEAR_SCREEN:
		return
	if not (event is InputEventKey):
		return
	var key := event as InputEventKey
	if not key.pressed or key.echo:
		return
	# 人工翻页只在已登录、正常游玩、位于 19 号楼现场时生效；不占用已有按键。
	if _game_main == null or not bool(_game_main.get("mouse_captured")) or bool(_game_main.get("play_locked")):
		return
	if String(_game_main.get("mode")) != "exterior" or not bool(_game_main.get("_b19_ui_active")):
		return
	var direction := 0
	if key.keycode == KEY_PAGEUP:
		direction = -1
	elif key.keycode == KEY_PAGEDOWN:
		direction = 1
	if direction == 0:
		return
	var target := posmod(current_page + direction, PAGE_COUNT)
	if _present_page(target, "manual_next" if direction > 0 else "manual_prev"):
		get_viewport().set_input_as_handled()
