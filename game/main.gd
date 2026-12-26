extends Node3D
## 三亚中学 · 体育馆互动原型 v0.1-dev
## 单脚本运行时：程序化操场 + 体育馆外观/内馆 GLB + 第一人称控制 + live_tuning.json 热加载 + F12 截图。
## 模型来源：prototype/gym_v0.4_complete（外观比例按实拍照片推定，不是实测/施工模型）。

const Tuning = preload("res://tuning_schema.gd")

const LIVE_INTERVAL_SEC := 0.25
const LIVE_TOAST_SEC := 2.4
const SCREENSHOT_PATH := "res://debug_capture/current.png"

# ---- 体育馆 / 操场布局（世界坐标：+X 东，-Z 北，单位米）----
const GYM_DOOR_LOCAL := Vector3(19.47, 0.0, -2.52)
const DEFAULT_GYM_X := -94.4
const DEFAULT_GYM_Z := 13.5
const DEFAULT_GYM_YAW_DEG := -6.4
const GYM_COLLISION_A := 21.85
const GYM_COLLISION_B := 28.45
# 卫星实测重排（世界原点 = 田径场/操场中心；+X 东，-Z 北，+Z 南）：
#   跑道外轮廓约 117.7m(东西) × 167m(南北)，长轴南北；内圈 6 道、半径 52.37m，直道半长 24.65m。
#   草皮 78.4m(东西) × 105m(南北)，中心 (+4.3, +0.7)（比跑道中心略偏东、偏南）。
#   体育馆中心 (-94.4, +13.5)：在操场西侧外、略偏南；其北端向东偏 6.4°（Godot yaw=-6.4°）。
#   蓝色室外篮球场 3 列×2 排共 6 片，位于体育馆北侧/东北侧（x≈-116…-74, z≈-72.5…-17）。
const TRACK_R_IN := 52.37
const TRACK_R_OUT := 58.85
const TRACK_LANE_W := 1.08
const TRACK_LANES := 6
const TRACK_HALF_STRAIGHT := 24.65
const TURF_CENTER_X := 4.3
const TURF_CENTER_Z := 0.7
const TURF_WIDTH_X := 78.4
const TURF_LENGTH_Z := 105.0
const PITCH_CENTER_X := 4.3
const PITCH_CENTER_Z := 0.7
const PITCH_HALF_W := 34.0
const PITCH_HALF_L := 50.0
const BLUE_COURT_COLS := [-109.6, -95.0, -80.4]
const BLUE_COURT_ROWS := [-30.0, -59.5]
const BLUE_COURT_W := 13.2
const BLUE_COURT_L := 26.0
const WORLD_X_MIN := -135.0
const WORLD_X_MAX := 75.0
const WORLD_Z_MIN := -100.0
const WORLD_Z_MAX := 100.0
const EXTERIOR_START_POS := Vector3(18.0, 0.0, 5.0)
const EXTERIOR_START_PITCH_DEG := 4.0
const EXTERIOR_START_YAW_OFFSET_DEG := -7.0
const INTERIOR_START_POS := Vector3(7.85, 0.0, -2.5)
const INTERIOR_START_YAW_DEG := 138.0
const INTERIOR_START_PITCH_DEG := 7.5
const INTERIOR_BOUND_X := 8.65
const INTERIOR_BOUND_Z := 13.85
const INTERIOR_CAPTURE_POS := Vector3(8.9, 0.0, 15.2)
const INTERIOR_CAPTURE_TARGET := Vector3(-3.0, 7.0, -6.5)
const INTERIOR_CAPTURE_EYE := 1.95
const INTERIOR_CAPTURE_FOV := 52.0
const ENTER_RADIUS := 5.4

# ---- 运行状态 ----
var tuning: Dictionary = {}
var defaults_tuning: Dictionary = {}
var base_tuning: Dictionary = {}
var tuning_watch_path := ""
var tuning_last_text := ""
var tuning_reload_count := 0
var tuning_error_count := 0
var live_error := ""
var live_toast_until := 0
var live_loaded_once := false
var startup_tuning_error := ""

# ---- CLI ----
var capture_kind := ""
var capture_path_arg := ""
var capture_abs := ""
var tuning_override_arg := ""
var status_out_arg := ""
var status_out_abs := ""
var exit_after := 0.0
var qa_cam_args: Array = []
var selftest := false
var selftest_checks := 0
var selftest_failures := 0
var auto_mode := false
var _quitting := false
var _elapsed := 0.0
var _perf_time := 0.0
var _perf_frames := 0

# ---- 场景节点 ----
var env_root: Node3D
var world_env: WorldEnvironment
var env: Environment
var sky: Sky
var sky_mat: ProceduralSkyMaterial
var sun: DirectionalLight3D
var exterior_root: Node3D
var site_root: Node3D
var gym_root: Node3D
var gym_model: Node3D
var interior_root: Node3D
var interior_model: Node3D
var interior_lights_root: Node3D
var interior_fill_lights: Array = []
var interior_lamp_lights: Array = []
var stripes_root: Node3D
var stripe_nodes: Array = []
var field_marks_root: Node3D
var mats: Dictionary = {}
var static_colliders: Array = []
var unit_sphere_mesh: SphereMesh
var round_trunk_mesh: CylinderMesh
var palm_trunk_mesh: CylinderMesh
var goal_root: Node3D

# ---- 玩家 ----
var player: Node3D
var camera: Camera3D
var player_pos := Vector3.ZERO
var yaw := 0.0
var pitch := 0.0
var velocity := Vector3.ZERO
var bob_phase := 0.0
var bob_strength := 0.0
var capture_eye_override := -1.0
var capture_fov_override := -1.0
var free_cam_active := false
var free_cam_pos := Vector3(25.0, 65.0, 95.0)
var free_cam_fov := 55.0
var overview_args: Array = []
var mode := "exterior"
var transitioning := false
var mouse_captured := false
var notes_open := false
var hud_manual_hidden := false
var near_entrance := false
var _screenshot_busy := false

# ---- 字体 / UI ----
var ui_font: SystemFont
var ui_font_bold: SystemFont
var hud_canvas: CanvasLayer
var hud_root: Control
var title_label: Label
var subtitle_label: Label
var mode_label: Label
var fps_label: Label
var live_status_label: Label
var live_toast_panel: PanelContainer
var live_toast_label: Label
var memory_panel: PanelContainer
var memory_title_label: Label
var memory_note_label: Label
var prompt_panel: PanelContainer
var prompt_label: Label
var toast_panel: PanelContainer
var toast_label: Label
var toast_until := 0
var crosshair: Panel
var start_overlay: Control
var start_card: PanelContainer
var fade_rect: ColorRect
var poll_timer: Timer


func _ready() -> void:
	_parse_args()
	auto_mode = capture_kind != ""
	process_mode = Node.PROCESS_MODE_ALWAYS
	_make_fonts()
	_build_environment()
	_build_world()
	_build_ui()
	_init_tuning()
	_setup_player()
	_apply_tuning(["*"])
	_set_mode_immediate("exterior")
	_set_start_pose("exterior")
	_setup_timers()
	_start_log()
	call_deferred("_after_ready")


func _after_ready() -> void:
	_update_ui_visibility()
	if capture_kind != "":
		_run_auto_capture.call_deferred()
	elif selftest:
		_run_selftest.call_deferred()


func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT and mouse_captured and not auto_mode and not transitioning:
		_set_mouse_captured(false)


# =====================================================================
# CLI / 启动
# =====================================================================

func _parse_args() -> void:
	var args := OS.get_cmdline_user_args()
	var i := 0
	while i < args.size():
		var a: String = args[i]
		match a:
			"--capture-exterior":
				if i + 1 < args.size():
					capture_kind = "exterior"
					capture_path_arg = args[i + 1]
					i += 1
			"--capture-interior":
				if i + 1 < args.size():
					capture_kind = "interior"
					capture_path_arg = args[i + 1]
					i += 1
			"--capture-overview":
				# QA 用高空总览取景：便于核对操场长轴、体育馆与蓝场的真实相对布局
				if i + 1 < args.size():
					capture_kind = "overview"
					capture_path_arg = args[i + 1]
					i += 1
			"--overview-cam":
				# --overview-cam cx cy cz tx ty tz fov
				if i + 7 < args.size():
					overview_args = []
					for j in range(7):
						overview_args.append(float(args[i + 1 + j]))
					i += 7
			"--tuning":
				if i + 1 < args.size():
					tuning_override_arg = args[i + 1]
					i += 1
			"--status-out":
				if i + 1 < args.size():
					status_out_arg = args[i + 1]
					i += 1
			"--exit-after":
				if i + 1 < args.size():
					exit_after = float(args[i + 1])
					i += 1
			"--qa-cam":
				# QA/取景：--qa-cam x z pitch_deg [yaw_deg]；省略 yaw 时自动朝向体育馆入口
				if i + 3 < args.size():
					qa_cam_args = [float(args[i + 1]), float(args[i + 2]), float(args[i + 3])]
					i += 3
					if i + 1 < args.size():
						var maybe_yaw: String = args[i + 1]
						if maybe_yaw.is_valid_float() and not maybe_yaw.begins_with("--"):
							qa_cam_args.append(float(maybe_yaw))
							i += 1
			"--selftest":
				selftest = true
		i += 1
	if capture_path_arg != "":
		capture_abs = _resolve_path(capture_path_arg)
	if status_out_arg != "":
		status_out_abs = _resolve_path(status_out_arg)


func _resolve_path(p: String) -> String:
	var path: String = p.strip_edges()
	if path.begins_with("res://") or path.begins_with("user://"):
		return ProjectSettings.globalize_path(path)
	if path.begins_with("/") or (path.length() > 2 and path[1] == ":"):
		return path.replace("\\", "/")
	return ProjectSettings.globalize_path("res://" + path)


func _start_log() -> void:
	var win_size := Vector2i(0, 0)
	if DisplayServer.get_name() != "headless":
		win_size = get_window().size
	print("SANYA_GAME_START name=%s version=%s engine=%s renderer=%s window=%dx%d display=%s pid=%d" % [
		"三亚中学·体育馆互动原型", "0.1-dev", str(Engine.get_version_info().get("string", "?")),
		ProjectSettings.get_setting("rendering/renderer/rendering_method", "?"), win_size.x, win_size.y,
		DisplayServer.get_name(), OS.get_process_id()])
	print("LIVE_RELOAD READY path=%s watch=%s interval=%.2fs keys=%d" % [
		ProjectSettings.globalize_path("res://live_tuning.json"), tuning_watch_path, LIVE_INTERVAL_SEC,
		Tuning.to_flat(tuning).size()])
	if startup_tuning_error != "":
		print("LIVE_RELOAD STARTUP_ERROR reason=%s kept_previous=defaults" % startup_tuning_error)
	print("GAME_READY mode=exterior player=(%.2f,%.2f,%.2f) eye=%.2f fov=%.1f" % [
		player_pos.x, player_pos.y, player_pos.z, float(tuning.player.eye_height), float(tuning.player.fov)])


func _setup_timers() -> void:
	poll_timer = Timer.new()
	poll_timer.name = "LiveTuningPollTimer"
	poll_timer.wait_time = LIVE_INTERVAL_SEC
	poll_timer.one_shot = false
	poll_timer.autostart = true
	poll_timer.ignore_time_scale = true
	add_child(poll_timer)
	poll_timer.timeout.connect(_on_poll_timer)


func _making_time_hms() -> String:
	var t := Time.get_time_dict_from_system()
	return "%02d:%02d:%02d" % [int(t.hour), int(t.minute), int(t.second)]


# =====================================================================
# 字体 / 环境 / 灯光
# =====================================================================

func _make_fonts() -> void:
	ui_font = SystemFont.new()
	ui_font.font_names = PackedStringArray(["Microsoft YaHei UI", "Microsoft YaHei", "PingFang SC", "Noto Sans CJK SC", "SimHei"])
	ui_font.font_weight = 500
	ui_font_bold = SystemFont.new()
	ui_font_bold.font_names = PackedStringArray(["Microsoft YaHei UI", "Microsoft YaHei", "PingFang SC", "Noto Sans CJK SC", "SimHei"])
	ui_font_bold.font_weight = 700


func _build_environment() -> void:
	env_root = Node3D.new()
	env_root.name = "EnvironmentRoot"
	add_child(env_root)

	sky_mat = ProceduralSkyMaterial.new()
	sky = Sky.new()
	sky.sky_material = sky_mat
	sky.radiance_size = Sky.RADIANCE_SIZE_256
	sky.process_mode = Sky.PROCESS_MODE_REALTIME

	env = Environment.new()
	env.background_mode = Environment.BG_SKY
	env.sky = sky
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_sky_contribution = 0.0
	env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	env.tonemap_white = 1.0
	env.ssao_enabled = true
	env.ssao_radius = 1.6
	env.ssao_intensity = 1.5
	env.ssao_power = 1.4
	env.ssao_detail = 0.5
	env.ssao_light_affect = 0.12
	env.glow_enabled = true
	env.glow_intensity = 0.25
	env.glow_strength = 1.0
	env.glow_bloom = 0.03
	env.glow_hdr_threshold = 1.08
	env.fog_enabled = true
	env.fog_light_color = Color(0.78, 0.88, 0.96)
	env.fog_light_energy = 0.8
	env.fog_sun_scatter = 0.12
	env.fog_density = 0.0008
	env.fog_aerial_perspective = 0.3
	env.fog_sky_affect = 0.05

	world_env = WorldEnvironment.new()
	world_env.name = "WorldEnvironment"
	world_env.environment = env
	env_root.add_child(world_env)

	sun = DirectionalLight3D.new()
	sun.name = "SunLight"
	sun.shadow_enabled = true
	sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS
	sun.directional_shadow_max_distance = 180.0
	sun.directional_shadow_blend_splits = true
	sun.directional_shadow_fade_start = 0.88
	sun.shadow_bias = 0.05
	sun.shadow_normal_bias = 1.4
	sun.shadow_blur = 1.4
	sun.light_angular_distance = 0.85
	sun.light_specular = 0.45
	env_root.add_child(sun)


func _build_interior_lights() -> void:
	interior_fill_lights.clear()
	interior_lamp_lights.clear()
	# 顶部大面积柔光：弥补 GLB 无灯光/相机，让白墙、木地板、桁架都清楚可见。
	var fill_positions := [
		Vector3(-6.2, 9.5, -11.4), Vector3(6.2, 9.5, -11.4),
		Vector3(-7.2, 9.9, 0.0), Vector3(7.2, 9.9, 0.0),
		Vector3(-6.2, 9.5, 11.4), Vector3(6.2, 9.5, 11.4),
		Vector3(0.0, 10.2, 0.0),
	]
	for p in fill_positions:
		var l := OmniLight3D.new()
		l.name = "InteriorFill"
		l.position = p
		l.omni_range = 30.0
		l.omni_attenuation = 1.0
		l.light_specular = 0.35
		l.shadow_enabled = false
		l.light_energy = 2.6
		l.light_color = Color.html("#ffe9c9")
		interior_lights_root.add_child(l)
		interior_fill_lights.append(l)

	# 暖色下照灯：对应 30 盏吊灯的光池，增强球场层次。
	var lamp_positions := [
		Vector3(-4.75, 11.2, -9.0), Vector3(4.75, 11.2, -9.0),
		Vector3(-4.75, 11.2, 0.0), Vector3(4.75, 11.2, 0.0),
		Vector3(-4.75, 11.2, 9.0), Vector3(4.75, 11.2, 9.0),
	]
	for p in lamp_positions:
		var s := SpotLight3D.new()
		s.name = "InteriorLampSpot"
		s.position = p
		s.rotation_degrees = Vector3(-90.0, 0.0, 0.0)
		s.spot_range = 19.0
		s.spot_angle = 52.0
		s.spot_attenuation = 1.1
		s.spot_angle_attenuation = 0.9
		s.light_specular = 0.25
		s.shadow_enabled = false
		s.light_energy = 1.8
		s.light_color = Color.html("#ffe9c9")
		interior_lights_root.add_child(s)
		interior_lamp_lights.append(s)


func _refresh_environment() -> void:
	if env == null:
		return
	if mode == "exterior":
		env.background_mode = Environment.BG_SKY
		env.sky = sky
		env.background_color = Color(0.55, 0.75, 0.92)
		env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
		env.ambient_light_color = Color(0.72, 0.83, 1.0)
		env.ambient_light_energy = float(tuning.lighting.ambient_energy)
		env.reflected_light_source = Environment.REFLECTION_SOURCE_SKY
		env.tonemap_exposure = float(tuning.lighting.exposure)
		env.fog_enabled = true
		env.fog_density = float(tuning.lighting.fog_density)
		env.fog_light_color = Color.html(tuning.lighting.sky_horizon_color).lerp(Color.WHITE, 0.12)
		env.fog_sky_affect = 0.05
		env.glow_intensity = 0.25
		env.glow_bloom = 0.03
	else:
		env.background_mode = Environment.BG_COLOR
		env.sky = null
		env.background_color = Color(0.035, 0.04, 0.05)
		env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
		env.ambient_light_color = Color.html(tuning.interior_lighting.fill_color)
		env.ambient_light_energy = float(tuning.interior_lighting.ambient_energy)
		env.reflected_light_source = Environment.REFLECTION_SOURCE_DISABLED
		env.tonemap_exposure = float(tuning.interior_lighting.tone_exposure)
		env.fog_enabled = false
		env.fog_density = 0.0
		env.glow_intensity = 0.45
		env.glow_bloom = 0.08


func _refresh_interior_lights() -> void:
	var scale_factor: float = float(tuning.interior.light_scale)
	var fill_energy: float = float(tuning.interior_lighting.fill_energy) * scale_factor
	var lamp_energy: float = float(tuning.interior_lighting.lamp_energy) * scale_factor
	var col := Color.html(tuning.interior.light_color)
	for l in interior_fill_lights:
		(l as OmniLight3D).light_energy = fill_energy
		(l as OmniLight3D).light_color = col
	for l in interior_lamp_lights:
		(l as SpotLight3D).light_energy = lamp_energy
		(l as SpotLight3D).light_color = col


# =====================================================================
# 世界搭建
# =====================================================================

func _build_world() -> void:
	_build_materials()
	unit_sphere_mesh = SphereMesh.new()
	unit_sphere_mesh.radius = 1.0
	unit_sphere_mesh.height = 2.0
	unit_sphere_mesh.radial_segments = 16
	unit_sphere_mesh.rings = 8
	round_trunk_mesh = CylinderMesh.new()
	round_trunk_mesh.top_radius = 0.19
	round_trunk_mesh.bottom_radius = 0.29
	round_trunk_mesh.height = 3.1
	round_trunk_mesh.radial_segments = 10
	round_trunk_mesh.rings = 2
	palm_trunk_mesh = CylinderMesh.new()
	palm_trunk_mesh.top_radius = 0.12
	palm_trunk_mesh.bottom_radius = 0.24
	palm_trunk_mesh.height = 5.8
	palm_trunk_mesh.radial_segments = 10
	palm_trunk_mesh.rings = 3

	exterior_root = Node3D.new()
	exterior_root.name = "ExteriorRoot"
	add_child(exterior_root)

	gym_root = Node3D.new()
	gym_root.name = "GymRoot"
	exterior_root.add_child(gym_root)
	var ext_scene: PackedScene = load("res://assets/gym_exterior.glb")
	gym_model = ext_scene.instantiate() as Node3D
	gym_model.name = "GymExteriorGLB"
	gym_root.add_child(gym_model)
	gym_root.transform = _gym_transform_for(DEFAULT_GYM_X, DEFAULT_GYM_Z, DEFAULT_GYM_YAW_DEG, 1.0)

	# 入口上方校名/馆名（随 gym_root 一起移动、旋转、缩放）
	var sign_label := Label3D.new()
	sign_label.name = "GymNameSign"
	sign_label.text = "三亚中学 · 体育馆"
	sign_label.font = ui_font_bold
	sign_label.font_size = 72
	sign_label.pixel_size = 0.0072
	sign_label.modulate = Color.html("#3a2f27")
	sign_label.outline_size = 0
	sign_label.shaded = false
	sign_label.double_sided = false
	sign_label.position = Vector3(19.78, 4.6, -2.52)
	sign_label.rotation_degrees = Vector3(0.0, 90.0, 0.0)
	gym_root.add_child(sign_label)

	site_root = Node3D.new()
	site_root.name = "SiteRoot"
	exterior_root.add_child(site_root)
	_build_site()

	interior_root = Node3D.new()
	interior_root.name = "InteriorRoot"
	add_child(interior_root)
	var int_scene: PackedScene = load("res://assets/gym_interior.glb")
	interior_model = int_scene.instantiate() as Node3D
	interior_model.name = "GymInteriorGLB"
	interior_root.add_child(interior_model)
	interior_lights_root = Node3D.new()
	interior_lights_root.name = "InteriorLights"
	interior_root.add_child(interior_lights_root)
	_build_interior_lights()
	interior_root.visible = false


func _make_material(mat_name: String, hex: String, roughness: float, metallic: float = 0.0, double_sided: bool = false) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.resource_name = mat_name
	m.albedo_color = Color.html(hex)
	m.roughness = roughness
	m.metallic = metallic
	if double_sided:
		m.cull_mode = BaseMaterial3D.CULL_DISABLED
	return m


func _build_materials() -> void:
	mats.clear()
	mats["field_a"] = _make_material("草皮_亮条纹", "#5aa251", 0.94)
	mats["field_b"] = _make_material("草皮_暗条纹", "#448a45", 0.94)
	mats["track_red"] = _make_material("塑胶跑道_砖红", "#bd5845", 0.86, 0.0, true)
	mats["line_white"] = _make_material("场地白线", "#f6f3e8", 0.78, 0.0, true)
	mats["court_blue"] = _make_material("室外篮球场_蓝", "#3f80b0", 0.82)
	mats["paving"] = _make_material("广场铺装_暖灰", "#cbc5b8", 0.9)
	mats["paving_seam"] = _make_material("广场分缝", "#b7b0a3", 0.92)
	mats["ground"] = _make_material("校园草地", "#6ea45c", 0.96)
	mats["trunk"] = _make_material("树干", "#7a5a3d", 0.9)
	mats["leaf_a"] = _make_material("树叶_深绿", "#3f8f56", 0.92)
	mats["leaf_b"] = _make_material("树叶_亮绿", "#4fa667", 0.9)
	mats["palm_a"] = _make_material("棕榈叶_深绿", "#348650", 0.86, 0.0, true)
	mats["palm_b"] = _make_material("棕榈叶_亮绿", "#49a060", 0.84, 0.0, true)
	mats["roof"] = _make_material("背景楼屋面", "#b8b1a4", 0.9)
	mats["bldg_window"] = _make_material("背景楼窗", "#5a7e95", 0.28, 0.15)
	mats["bldg_trim"] = _make_material("背景楼阳台线", "#f2eee5", 0.86)
	mats["bldg_0"] = _make_material("背景楼_米白", "#e9e4da", 0.9)
	mats["bldg_1"] = _make_material("背景楼_暖白", "#f0e8d9", 0.9)
	mats["bldg_2"] = _make_material("背景楼_浅杏", "#ead9c7", 0.9)
	mats["bldg_3"] = _make_material("背景楼_浅灰蓝", "#dbe3e4", 0.9)


func _build_site() -> void:
	static_colliders.clear()
	# 1) 校园草地基底（卫星布局世界范围 x∈[-135,75], z∈[-100,100]，基底向外留出远景）
	var ground := MeshInstance3D.new()
	var plane := PlaneMesh.new()
	plane.size = Vector2(460.0, 420.0)
	ground.mesh = plane
	ground.material_override = mats["ground"]
	ground.position = Vector3(-30.0, -0.02, 0.0)
	ground.name = "CampusGround"
	ground.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	site_root.add_child(ground)

	# 2) 体育馆前广场/集散铺装：环绕体育馆并延伸到跑道西侧外（东缘 -61.5，不压跑道外沿 -58.85）
	#    z 从 -16 到 47：北缘让开北侧蓝色篮球场（最南排到 z=-17），避免共面/打架。
	_add_box(site_root, Vector3(66.5, 0.10, 63.0), Vector3(-94.75, -0.05, 15.5), mats["paving"], "Plaza", false)
	for z in [-8.0, 0.0, 8.0, 16.0, 24.0, 32.0, 40.0]:
		_add_box(site_root, Vector3(66.5, 0.014, 0.12), Vector3(-94.75, 0.012, z), mats["paving_seam"], "PlazaSeamZ", false)
	for x in [-122.0, -114.0, -106.0, -98.0, -90.0, -82.0, -74.0, -66.0]:
		_add_box(site_root, Vector3(0.12, 0.014, 63.0), Vector3(x, 0.012, 15.5), mats["paving_seam"], "PlazaSeamX", false)

	# 3) 南北向田径跑道主体 + 分道线
	_build_track()

	# 4) 草皮条纹容器（由 apply_tuning 按 field_stripe_count 原地重建）
	stripes_root = Node3D.new()
	stripes_root.name = "FieldStripes"
	site_root.add_child(stripes_root)

	# 5) 足球场白线（南北长轴）
	_build_field_markings()

	# 6) 体育馆北侧/东北侧室外蓝色篮球场（3 列 × 2 排）
	_build_blue_courts()

	# 7) 球门 + 树 + 远景楼群
	_build_goals()
	_build_trees()
	_build_buildings()


func _build_track() -> void:
	# 长轴沿 Z（南北）：东、西两条直道 + 北端/南端半圆弯道。
	var s := TRACK_HALF_STRAIGHT
	var r_in := TRACK_R_IN
	var r_out := TRACK_R_OUT
	var y := 0.038
	var tris: Array = []
	# 东直道 (x: r_in→r_out)
	_quad(tris, Vector2(r_in, -s), Vector2(r_out, -s), Vector2(r_out, s), Vector2(r_in, s), y)
	# 西直道 (x: -r_out→-r_in)
	_quad(tris, Vector2(-r_out, -s), Vector2(-r_in, -s), Vector2(-r_in, s), Vector2(-r_out, s), y)
	# 北端半圆（圆心 (0,-s)，西→北→东）
	_add_arc_quads(tris, 0.0, -s, r_in, r_out, PI, TAU, y, 96)
	# 南端半圆（圆心 (0,+s)，东→南→西）
	_add_arc_quads(tris, 0.0, s, r_in, r_out, 0.0, PI, y, 96)
	_add_tris_mesh(site_root, tris, mats["track_red"], "RunningTrack")

	# 白色分道线：6 道画 5 条较粗边界线（内沿/3 条分界/外沿），远景更干净
	var lane_tris: Array = []
	var ly := 0.068
	for i in range(5):
		var r: float = r_in + float(i) * (r_out - r_in) / 4.0
		var ri := r - 0.065
		var ro := r + 0.065
		_quad(lane_tris, Vector2(ri, -s), Vector2(ro, -s), Vector2(ro, s), Vector2(ri, s), ly)
		_quad(lane_tris, Vector2(-ro, -s), Vector2(-ri, -s), Vector2(-ri, s), Vector2(-ro, s), ly)
		_add_arc_quads(lane_tris, 0.0, -s, ri, ro, PI, TAU, ly, 88)
		_add_arc_quads(lane_tris, 0.0, s, ri, ro, 0.0, PI, ly, 88)
	_add_tris_mesh(site_root, lane_tris, mats["line_white"], "TrackLaneLines")


func _build_field_markings() -> void:
	field_marks_root = Node3D.new()
	field_marks_root.name = "FieldMarkings"
	site_root.add_child(field_marks_root)
	# 足球场（68m 东西宽 × 100m 南北长）中心 (4.3, 0.7)；白线全部在 78.4×105m 草皮内，留出边线缓冲区。
	var cx := PITCH_CENTER_X
	var cz := PITCH_CENTER_Z
	var x0 := cx - PITCH_HALF_W
	var x1 := cx + PITCH_HALF_W
	var z0 := cz - PITCH_HALF_L
	var z1 := cz + PITCH_HALF_L
	# 四条边线
	_field_line(cx, z0, 2.0 * PITCH_HALF_W + 0.14, 0.16)
	_field_line(cx, z1, 2.0 * PITCH_HALF_W + 0.14, 0.16)
	_field_line(x0, cz, 0.16, 2.0 * PITCH_HALF_L)
	_field_line(x1, cz, 0.16, 2.0 * PITCH_HALF_L)
	# 中线（沿 X 横穿草皮）
	_field_line(cx, cz, 2.0 * PITCH_HALF_W, 0.16)
	# 北/南两端禁区 16.5m 深、40.3m 宽 + 小禁区
	for end_s in [-1.0, 1.0]:
		var goal_z: float = z0 if end_s < 0.0 else z1
		var pen_line_z: float = goal_z - end_s * 16.5
		var pen_side_z: float = goal_z - end_s * 8.25
		_field_line(cx, pen_line_z, 40.3, 0.16)
		_field_line(cx - 20.15, pen_side_z, 0.16, 16.5)
		_field_line(cx + 20.15, pen_side_z, 0.16, 16.5)
		var goal_area_z: float = goal_z - end_s * 5.5
		var goal_side_z: float = goal_z - end_s * 2.75
		_field_line(cx, goal_area_z, 18.32, 0.16)
		_field_line(cx - 9.16, goal_side_z, 0.16, 5.5)
		_field_line(cx + 9.16, goal_side_z, 0.16, 5.5)
	# 中圈、中心点、两端点球点
	var tris: Array = []
	var y := 0.068
	_add_ring_tris(tris, cx, cz, 4.28, 4.46, y, 80)
	_add_ring_tris(tris, cx, cz, 0.01, 0.26, y, 24)
	_add_ring_tris(tris, cx, z0 + 11.0, 0.01, 0.18, y, 20)
	_add_ring_tris(tris, cx, z1 - 11.0, 0.01, 0.18, y, 20)
	_add_tris_mesh(field_marks_root, tris, mats["line_white"], "FieldCirclesAndSpots")


func _field_line(cx: float, cz: float, sx: float, sz: float) -> void:
	_add_box(field_marks_root, Vector3(sx, 0.022, sz), Vector3(cx, 0.057, cz), mats["line_white"], "FieldLine", false)


func _build_blue_courts() -> void:
	# 卫星 P14：馆北侧/东北侧的蓝色室外篮球场群。3 列 × 2 排 = 6 片，每片 13.2m(东西) × 26.0m(南北)。
	var court_root := Node3D.new()
	court_root.name = "OutdoorBasketballCourts"
	site_root.add_child(court_root)
	var w := BLUE_COURT_W
	var l := BLUE_COURT_L
	var hw := w * 0.5
	var hl := l * 0.5
	var ly := 0.058
	for cxv in BLUE_COURT_COLS:
		for czv in BLUE_COURT_ROWS:
			var cx: float = float(cxv)
			var cz: float = float(czv)
			_add_box(court_root, Vector3(w, 0.06, l), Vector3(cx, -0.005, cz), mats["court_blue"], "BlueCourtSlab", false)
			# 边界线（南北长、东西短）
			_add_box(court_root, Vector3(w - 0.06, 0.022, 0.14), Vector3(cx, ly, cz - hl + 0.08), mats["line_white"], "BlueCourtLine", false)
			_add_box(court_root, Vector3(w - 0.06, 0.022, 0.14), Vector3(cx, ly, cz + hl - 0.08), mats["line_white"], "BlueCourtLine", false)
			_add_box(court_root, Vector3(0.14, 0.022, l - 0.20), Vector3(cx - hw + 0.08, ly, cz), mats["line_white"], "BlueCourtLine", false)
			_add_box(court_root, Vector3(0.14, 0.022, l - 0.20), Vector3(cx + hw - 0.08, ly, cz), mats["line_white"], "BlueCourtLine", false)
			# 中线（沿 X）+ 中圈
			_add_box(court_root, Vector3(w - 0.2, 0.022, 0.14), Vector3(cx, ly, cz), mats["line_white"], "BlueCourtLine", false)
			# 南北两端的罚球区/禁区线
			for s in [-1.0, 1.0]:
				var key_line_z: float = cz + s * (hl - 5.8)
				_add_box(court_root, Vector3(5.0, 0.022, 0.14), Vector3(cx, ly, key_line_z), mats["line_white"], "BlueCourtKey", false)
				_add_box(court_root, Vector3(0.14, 0.022, 5.8), Vector3(cx - 2.5, ly, key_line_z + s * 2.9), mats["line_white"], "BlueCourtKey", false)
				_add_box(court_root, Vector3(0.14, 0.022, 5.8), Vector3(cx + 2.5, ly, key_line_z + s * 2.9), mats["line_white"], "BlueCourtKey", false)
			var tris: Array = []
			_add_ring_tris(tris, cx, cz, 1.72, 1.88, 0.071, 56)
			_add_tris_mesh(court_root, tris, mats["line_white"], "BlueCourtCenterRing")


func _build_goals() -> void:
	goal_root = Node3D.new()
	goal_root.name = "FootballGoals"
	site_root.add_child(goal_root)
	var post_mat: StandardMaterial3D = mats["line_white"]
	for g in [[PITCH_CENTER_Z - PITCH_HALF_L, -1.0], [PITCH_CENTER_Z + PITCH_HALF_L, 1.0]]:
		var gz: float = float(g[0])
		var d: float = float(g[1])
		for sx in [-3.73, 3.73]:
			var px: float = PITCH_CENTER_X + float(sx)
			_add_box(goal_root, Vector3(0.14, 2.46, 0.14), Vector3(px, 1.25, gz), post_mat, "GoalPost", true)
			_add_box(goal_root, Vector3(0.10, 1.62, 0.10), Vector3(px, 0.84, gz + d * 1.45), post_mat, "GoalBackPost", true)
			_add_box(goal_root, Vector3(0.10, 0.08, 1.52), Vector3(px, 0.05, gz + d * 0.725), post_mat, "GoalSideBar", true)
			_add_box(goal_root, Vector3(0.08, 0.08, 1.55), Vector3(px, 1.66, gz + d * 0.725), post_mat, "GoalTopBar", true)
			static_colliders.append(Vector3(px, gz, 0.24))
		_add_box(goal_root, Vector3(7.62, 0.14, 0.14), Vector3(PITCH_CENTER_X, 2.51, gz), post_mat, "GoalCrossbar", true)
		_add_box(goal_root, Vector3(7.56, 0.10, 0.10), Vector3(PITCH_CENTER_X, 1.66, gz + d * 1.45), post_mat, "GoalBackCrossbar", true)


func _build_trees() -> void:
	var tree_root := Node3D.new()
	tree_root.name = "CampusTrees"
	site_root.add_child(tree_root)
	# 可走区内的点景树（全部加入圆形碰撞）：入口两侧、广场角、跑道与蓝场之间的步道边
	_add_round_tree(tree_root, -72.9, -10.6, 1.02, true, 0)
	_add_round_tree(tree_root, -67.8, 37.8, 1.02, true, 1)
	_add_palm_tree(tree_root, -65.2, -14.4, 0.95, true)
	_add_palm_tree(tree_root, -65.0, 44.0, 0.96, true)
	_add_palm_tree(tree_root, -66.5, -34.0, 1.0, true)
	_add_palm_tree(tree_root, -67.0, -63.5, 1.0, true)
	_add_palm_tree(tree_root, 66.5, -55.0, 1.0, true)
	_add_palm_tree(tree_root, 67.0, 54.5, 1.0, true)
	_add_round_tree(tree_root, -125.0, -28.0, 1.05, true, 2)

	# 北侧/南侧校外树带（在可走边界之外，只做远景与遮挡；均不压在跑道/蓝场上）
	var k := 0
	for x in range(-132, 104, 15):
		var jx := float((k * 7) % 9 - 4)
		var jz := float((k * 5) % 7 - 3)
		if k % 3 == 2:
			_add_palm_tree(tree_root, float(x) + jx, -104.5 + jz, 1.08 + 0.04 * float(k % 3), false)
		else:
			_add_round_tree(tree_root, float(x) + jx, -104.5 + jz, 1.08 + 0.1 * float(k % 3), false, k)
		k += 1
	for x in range(-130, 104, 15):
		var jx2 := float((k * 5) % 9 - 4)
		var jz2 := float((k * 3) % 7 - 3)
		if k % 3 == 0:
			_add_palm_tree(tree_root, float(x) + jx2, 104.5 + jz2, 1.1 + 0.04 * float(k % 2), false)
		else:
			_add_round_tree(tree_root, float(x) + jx2, 104.5 + jz2, 1.05 + 0.1 * float(k % 3), false, k)
		k += 1
	# 东侧树带（x 82.5 左右，在边界 x=75 之外）
	for z in range(-92, 94, 13):
		var jx3 := float((k * 3) % 5 - 2)
		var jz3 := float((k * 5) % 5 - 2)
		if k % 3 == 0:
			_add_palm_tree(tree_root, 82.5 + jx3, float(z) + jz3, 1.1, false)
		else:
			_add_round_tree(tree_root, 82.5 + jx3, float(z) + jz3, 1.18 + 0.08 * float(k % 3), false, k)
		k += 1
	# 西侧树带（体育馆背后，x≈-143，在边界 x=-135 之外）
	for z in range(-92, 96, 13):
		var jx4 := float((k * 5) % 5 - 2)
		var jz4 := float((k * 3) % 7 - 3)
		_add_round_tree(tree_root, -143.0 + jx4, float(z) + jz4, 1.15 + 0.08 * float(k % 3), false, k)
		k += 1


func _add_round_tree(parent: Node3D, x: float, z: float, s: float, collidable: bool, variant: int) -> void:
	var root := Node3D.new()
	root.name = "RoundTree"
	root.position = Vector3(x, 0.0, z)
	root.scale = Vector3(s, s, s)
	parent.add_child(root)
	var trunk := MeshInstance3D.new()
	trunk.mesh = round_trunk_mesh
	trunk.material_override = mats["trunk"]
	trunk.position = Vector3(0.0, 1.55, 0.0)
	root.add_child(trunk)
	var blob_data := [
		[Vector3(0.0, 4.25, 0.0), Vector3(2.15, 1.85, 2.15), 0],
		[Vector3(1.25, 3.65, 0.45), Vector3(1.5, 1.3, 1.5), 1],
		[Vector3(-1.15, 3.75, -0.4), Vector3(1.55, 1.3, 1.55), 0],
		[Vector3(0.1, 5.15, 0.1), Vector3(1.42, 1.2, 1.42), 1],
	]
	for b in blob_data:
		var mi := MeshInstance3D.new()
		mi.mesh = unit_sphere_mesh
		var pick: int = int(b[2]) if variant % 2 == 0 else 1 - int(b[2])
		mi.material_override = mats["leaf_b"] if pick == 1 else mats["leaf_a"]
		mi.position = b[0]
		mi.scale = b[1]
		root.add_child(mi)
	if collidable:
		static_colliders.append(Vector3(x, z, 0.62 * s))


func _add_palm_tree(parent: Node3D, x: float, z: float, s: float, collidable: bool) -> void:
	var root := Node3D.new()
	root.name = "PalmTree"
	root.position = Vector3(x, 0.0, z)
	root.scale = Vector3(s, s, s)
	parent.add_child(root)
	var trunk := MeshInstance3D.new()
	trunk.mesh = palm_trunk_mesh
	trunk.material_override = mats["trunk"]
	trunk.position = Vector3(0.0, 2.9, 0.0)
	root.add_child(trunk)
	var crown := Node3D.new()
	crown.position = Vector3(0.0, 5.72, 0.0)
	root.add_child(crown)
	var top := MeshInstance3D.new()
	top.mesh = unit_sphere_mesh
	top.material_override = mats["palm_b"]
	top.position = Vector3(0.0, 0.06, 0.0)
	top.scale = Vector3(0.42, 0.32, 0.42)
	crown.add_child(top)
	for layer in 2:
		var count := 8 if layer == 0 else 5
		for i in range(count):
			var pivot := Node3D.new()
			pivot.rotation.y = TAU * float(i) / float(count) + (0.0 if layer == 0 else 0.42)
			crown.add_child(pivot)
			var frond := MeshInstance3D.new()
			frond.mesh = unit_sphere_mesh
			frond.material_override = mats["palm_a"] if (i + layer) % 2 == 0 else mats["palm_b"]
			if layer == 0:
				frond.position = Vector3(2.05, -0.3, 0.0)
				frond.scale = Vector3(2.25, 0.085, 0.44)
				frond.rotation.z = deg_to_rad(-21.0)
			else:
				frond.position = Vector3(1.65, 0.1, 0.0)
				frond.scale = Vector3(1.85, 0.07, 0.36)
				frond.rotation.z = deg_to_rad(-4.0)
			pivot.add_child(frond)
	if collidable:
		static_colliders.append(Vector3(x, z, 0.62 * s))


func _build_buildings() -> void:
	var broot := Node3D.new()
	broot.name = "BackgroundBuildings"
	site_root.add_child(broot)
	# 远景楼群只是校园氛围示意，全部放在可走边界/树带之外且远离主馆（西侧楼群在体育馆背后约 60m）。
	# [cx, cz, span_x, span_z, height, palette, face]
	var specs := [
		# 北侧（面南 +Z），在 z≈-104 树带之外
		[-128.0, -128.0, 30.0, 14.0, 18.0, 0, "+Z"], [-90.0, -127.0, 30.0, 14.0, 23.0, 1, "+Z"],
		[-52.0, -131.0, 28.0, 14.0, 16.0, 2, "+Z"], [-15.0, -127.0, 30.0, 14.0, 21.0, 3, "+Z"],
		[23.0, -129.0, 30.0, 14.0, 17.0, 0, "+Z"], [60.0, -128.0, 28.0, 14.0, 25.0, 1, "+Z"],
		[97.0, -127.0, 30.0, 14.0, 19.0, 2, "+Z"],
		# 南侧（面北 -Z），在 z≈+104 树带之外
		[-128.0, 129.0, 30.0, 14.0, 17.0, 1, "-Z"], [-90.0, 130.0, 30.0, 14.0, 22.0, 2, "-Z"],
		[-52.0, 128.0, 28.0, 14.0, 19.0, 0, "-Z"], [-15.0, 130.0, 30.0, 14.0, 24.0, 3, "-Z"],
		[23.0, 129.0, 30.0, 14.0, 18.0, 1, "-Z"], [60.0, 130.0, 28.0, 14.0, 21.0, 2, "-Z"],
		[97.0, 128.0, 30.0, 14.0, 17.0, 0, "-Z"],
		# 东侧（面西 -X），在 x≈+82.5 树带之外
		[116.0, -82.0, 14.0, 28.0, 19.0, 0, "-X"], [116.0, -48.0, 14.0, 30.0, 23.0, 2, "-X"],
		[116.0, -14.0, 14.0, 30.0, 17.0, 1, "-X"], [116.0, 20.0, 14.0, 30.0, 22.0, 3, "-X"],
		[116.0, 54.0, 14.0, 28.0, 20.0, 0, "-X"], [116.0, 86.0, 14.0, 28.0, 18.0, 1, "-X"],
		# 西侧（体育馆背后远处，面东 +X），在 x≈-143 树带与主馆之后
		[-182.0, -82.0, 14.0, 28.0, 20.0, 1, "+X"], [-185.0, -52.0, 14.0, 30.0, 17.0, 0, "+X"],
		[-182.0, -20.0, 14.0, 30.0, 23.0, 1, "+X"], [-185.0, 12.0, 14.0, 30.0, 19.0, 2, "+X"],
		[-182.0, 44.0, 14.0, 28.0, 24.0, 0, "+X"], [-183.0, 76.0, 14.0, 28.0, 18.0, 1, "+X"],
	]
	for spec in specs:
		_add_background_building(broot, float(spec[0]), float(spec[1]), float(spec[2]), float(spec[3]), float(spec[4]), int(spec[5]), str(spec[6]))


func _add_background_building(parent: Node3D, cx: float, cz: float, sx: float, sz: float, h: float, palette: int, face: String) -> void:
	var body_mat: StandardMaterial3D = mats["bldg_%d" % palette]
	var body := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = Vector3(sx, h, sz)
	body.mesh = bm
	body.material_override = body_mat
	body.position = Vector3(cx, h * 0.5, cz)
	body.name = "CampusBuilding"
	parent.add_child(body)
	_add_box(parent, Vector3(sx + 1.6, 0.5, sz + 1.6), Vector3(cx, h + 0.25, cz), mats["roof"], "Roof", true)
	# 屋顶楼梯间小块，增加轮廓变化
	_add_box(parent, Vector3(minf(5.0, sx * 0.3), 2.0, minf(4.0, sz * 0.3)), Vector3(cx - sx * 0.2, h + 1.5, cz + sz * 0.1), mats["bldg_trim"], "RoofRoom", true)
	var floors := maxi(2, int((h - 3.0) / 3.8))
	var is_z_face := face == "+Z" or face == "-Z"
	var cols := maxi(2, int((sx if is_z_face else sz) / 4.2))
	var sign_z := 1.0 if face == "+Z" else -1.0
	var sign_x := 1.0 if face == "+X" else -1.0
	for f in range(floors):
		var wy := 2.3 + float(f) * 3.8
		for c in range(cols):
			var u := (float(c) + 0.5) / float(cols) - 0.5
			if is_z_face:
				var wx := cx + u * (sx - 3.2)
				_add_box(parent, Vector3(1.55, 1.55, 0.10), Vector3(wx, wy, cz + sign_z * (sz * 0.5 + 0.06)), mats["bldg_window"], "Window", false)
			else:
				var wz := cz + u * (sz - 3.2)
				_add_box(parent, Vector3(0.10, 1.55, 1.55), Vector3(cx + sign_x * (sx * 0.5 + 0.06), wy, wz), mats["bldg_window"], "Window", false)
		# 每层阳台/走廊横线
		var by := 1.25 + float(f) * 3.8
		if is_z_face:
			_add_box(parent, Vector3(sx + 0.3, 0.22, 0.42), Vector3(cx, by, cz + sign_z * (sz * 0.5 + 0.2)), mats["bldg_trim"], "BalconyBand", false)
		else:
			_add_box(parent, Vector3(0.42, 0.22, sz + 0.3), Vector3(cx + sign_x * (sx * 0.5 + 0.2), by, cz), mats["bldg_trim"], "BalconyBand", false)


# ---- 几何小工具 ----

func _add_box(parent: Node3D, size: Vector3, pos: Vector3, mat: Material, node_name: String = "Box", shadows: bool = true) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = size
	mi.mesh = bm
	mi.material_override = mat
	mi.position = pos
	mi.name = node_name
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if shadows else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(mi)
	return mi


func _add_tris_mesh(parent: Node3D, tris: Array, mat: Material, node_name: String) -> MeshInstance3D:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	for tri in tris:
		for v in tri:
			var p: Vector3 = v
			st.set_normal(Vector3.UP)
			st.set_uv(Vector2(p.x * 0.25, p.z * 0.25))
			st.add_vertex(p)
	var mesh := st.commit()
	var mi := MeshInstance3D.new()
	mi.name = node_name
	mi.mesh = mesh
	mi.material_override = mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(mi)
	return mi


func _quad(tris: Array, a: Vector2, b: Vector2, c: Vector2, d: Vector2, y: float) -> void:
	# 俯视顺时针绕序（a→b→c→d），法线朝上。
	tris.append([Vector3(a.x, y, a.y), Vector3(b.x, y, b.y), Vector3(c.x, y, c.y)])
	tris.append([Vector3(a.x, y, a.y), Vector3(c.x, y, c.y), Vector3(d.x, y, d.y)])


func _polar_quad(tris: Array, cx: float, cz: float, r_in: float, r_out: float, th0: float, th1: float, y: float) -> void:
	var a := Vector2(cx + cos(th0) * r_in, cz + sin(th0) * r_in)
	var b := Vector2(cx + cos(th0) * r_out, cz + sin(th0) * r_out)
	var c := Vector2(cx + cos(th1) * r_out, cz + sin(th1) * r_out)
	var d := Vector2(cx + cos(th1) * r_in, cz + sin(th1) * r_in)
	_quad(tris, a, b, c, d, y)


func _add_arc_quads(tris: Array, cx: float, cz: float, r_in: float, r_out: float, a0: float, a1: float, y: float, steps: int) -> void:
	for i in range(steps):
		var t0: float = lerpf(a0, a1, float(i) / float(steps))
		var t1: float = lerpf(a0, a1, float(i + 1) / float(steps))
		_polar_quad(tris, cx, cz, r_in, r_out, t0, t1, y)


func _add_ring_tris(tris: Array, cx: float, cz: float, r_in: float, r_out: float, y: float, steps: int) -> void:
	for i in range(steps):
		var t0: float = TAU * float(i) / float(steps)
		var t1: float = TAU * float(i + 1) / float(steps)
		_polar_quad(tris, cx, cz, r_in, r_out, t0, t1, y)


func _rebuild_field_stripes(count: int) -> void:
	if stripes_root == null:
		return
	for c in stripes_root.get_children():
		c.queue_free()
	stripe_nodes.clear()
	var n: int = clampi(count, 2, 30)
	# 草皮 78.4m(东西) × 105m(南北)，条纹沿东西方向交替：每条都是南北通长的细长条。
	var stripe_w: float = TURF_WIDTH_X / float(n) + 0.008
	for i in range(n):
		var x_center: float = (TURF_CENTER_X - TURF_WIDTH_X * 0.5) + (float(i) + 0.5) * (TURF_WIDTH_X / float(n))
		var mi := MeshInstance3D.new()
		var bm := BoxMesh.new()
		bm.size = Vector3(stripe_w, 0.06, TURF_LENGTH_Z)
		mi.mesh = bm
		mi.material_override = mats["field_a"] if i % 2 == 0 else mats["field_b"]
		mi.position = Vector3(x_center, 0.0, TURF_CENTER_Z)
		mi.name = "FieldStripe_%02d" % i
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		stripes_root.add_child(mi)
		stripe_nodes.append(mi)


func _gym_transform_for(gx: float, gz: float, yaw_deg: float, scale_u: float) -> Transform3D:
	var b := Basis(Vector3.UP, deg_to_rad(yaw_deg))
	b = b.scaled(Vector3.ONE * scale_u)
	return Transform3D(b, Vector3(gx, 0.0, gz))


# =====================================================================
# 玩家 / 模式 / 输入
# =====================================================================

func _setup_player() -> void:
	player = Node3D.new()
	player.name = "FirstPersonPlayer"
	add_child(player)
	camera = Camera3D.new()
	camera.name = "PlayerCamera"
	camera.near = 0.06
	camera.far = 650.0
	camera.fov = 62.0
	camera.current = true
	player.add_child(camera)
	player_pos = EXTERIOR_START_POS
	yaw = 0.0
	pitch = 0.0
	_update_camera_transform(0.0)


func _set_player_pose(pos: Vector3, yaw_deg: float, pitch_deg: float) -> void:
	player_pos = Vector3(pos.x, 0.0, pos.z)
	yaw = deg_to_rad(yaw_deg)
	pitch = deg_to_rad(pitch_deg)
	velocity = Vector3.ZERO
	bob_phase = 0.0
	bob_strength = 0.0
	capture_eye_override = -1.0
	capture_fov_override = -1.0
	free_cam_active = false
	_update_camera_transform(0.0)


func _set_overview_pose() -> void:
	# 默认从操场东南上空俯瞰：操场长轴南北、体育馆在操场西侧偏南、蓝场在馆北侧。
	var cx := 52.0
	var cy := 98.0
	var cz := 140.0
	var tx := -34.0
	var ty := 0.0
	var tz := 4.0
	var fov := 55.0
	if overview_args.size() >= 7:
		cx = float(overview_args[0])
		cy = float(overview_args[1])
		cz = float(overview_args[2])
		tx = float(overview_args[3])
		ty = float(overview_args[4])
		tz = float(overview_args[5])
		fov = float(overview_args[6])
	free_cam_pos = Vector3(cx, cy, cz)
	var d := Vector3(tx, ty, tz) - free_cam_pos
	yaw = atan2(-d.x, -d.z)
	pitch = atan2(d.y, Vector2(d.x, d.z).length())
	free_cam_active = true
	free_cam_fov = fov
	capture_eye_override = -1.0
	capture_fov_override = -1.0
	player_pos = Vector3(cx, 0.0, cz)
	velocity = Vector3.ZERO
	_update_camera_transform(0.0)


func _yaw_deg_to_target(from: Vector3, target: Vector3) -> float:
	var d := target - from
	return rad_to_deg(atan2(-d.x, -d.z))


func _set_start_pose(which_mode: String) -> void:
	if which_mode == "interior":
		_set_player_pose(INTERIOR_START_POS, INTERIOR_START_YAW_DEG, INTERIOR_START_PITCH_DEG)
	else:
		var anchor: Vector3 = gym_root.transform * GYM_DOOR_LOCAL
		var yaw_deg := _yaw_deg_to_target(EXTERIOR_START_POS, anchor) + EXTERIOR_START_YAW_OFFSET_DEG
		_set_player_pose(EXTERIOR_START_POS, yaw_deg, EXTERIOR_START_PITCH_DEG)


func _set_capture_pose_interior() -> void:
	var yaw_deg := _yaw_deg_to_target(INTERIOR_CAPTURE_POS, INTERIOR_CAPTURE_TARGET)
	var d := INTERIOR_CAPTURE_TARGET - INTERIOR_CAPTURE_POS
	var horiz := Vector2(d.x, d.z).length()
	var pitch_deg := rad_to_deg(atan2(d.y - INTERIOR_CAPTURE_EYE, horiz))
	_set_player_pose(INTERIOR_CAPTURE_POS, yaw_deg, pitch_deg)
	capture_eye_override = INTERIOR_CAPTURE_EYE
	capture_fov_override = INTERIOR_CAPTURE_FOV
	_update_camera_transform(0.0)


func _set_mode_immediate(new_mode: String) -> void:
	mode = new_mode
	exterior_root.visible = mode == "exterior"
	interior_root.visible = mode == "interior"
	env_root.visible = mode == "exterior"
	_refresh_environment()
	_refresh_interior_lights()
	_refresh_mode_ui()
	_update_ui_visibility()


func _refresh_mode_ui() -> void:
	if mode_label == null:
		return
	if mode == "exterior":
		mode_label.text = "● 外景 · 操场"
		mode_label.add_theme_color_override("font_color", Color(0.76, 0.93, 0.96))
	else:
		mode_label.text = "● 内馆 · 篮球馆"
		mode_label.add_theme_color_override("font_color", Color(1.0, 0.86, 0.65))
	_refresh_memory_card()


func _set_mouse_captured(captured: bool) -> void:
	if DisplayServer.get_name() == "headless" or auto_mode:
		mouse_captured = false
		return
	mouse_captured = captured
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED if captured else Input.MOUSE_MODE_VISIBLE
	if start_overlay != null:
		start_overlay.visible = not captured
	_update_crosshair_visibility()


func _input(event: InputEvent) -> void:
	if auto_mode:
		return
	if event is InputEventMouseMotion and mouse_captured and not transitioning:
		var mm := event as InputEventMouseMotion
		yaw -= deg_to_rad(mm.relative.x * float(tuning.player.mouse_sensitivity))
		pitch -= deg_to_rad(mm.relative.y * float(tuning.player.mouse_sensitivity))
		pitch = clampf(pitch, deg_to_rad(-82.0), deg_to_rad(82.0))
		get_viewport().set_input_as_handled()
		return
	if event is InputEventMouseButton and event.pressed and (event as InputEventMouseButton).button_index == MOUSE_BUTTON_LEFT:
		if not mouse_captured and not transitioning:
			_set_mouse_captured(true)
			get_viewport().set_input_as_handled()
		return
	if event is InputEventKey and event.pressed and not event.echo:
		var key_event := event as InputEventKey
		match key_event.keycode:
			KEY_ESCAPE:
				if mouse_captured:
					_set_mouse_captured(false)
				get_viewport().set_input_as_handled()
			KEY_F12:
				_on_f12_pressed()
				get_viewport().set_input_as_handled()
			KEY_F5:
				_poll_tuning(true)
				get_viewport().set_input_as_handled()
			KEY_F9:
				hud_manual_hidden = not hud_manual_hidden
				_apply_ui_state()
				print("HUD_TOGGLE hidden=%s" % str(hud_manual_hidden))
				get_viewport().set_input_as_handled()
			KEY_TAB:
				notes_open = not notes_open
				_apply_ui_state()
				print("MEMORY_CARD open=%s mode=%s" % [str(notes_open), mode])
				get_viewport().set_input_as_handled()
			KEY_E:
				_try_interact()
				get_viewport().set_input_as_handled()
			KEY_1:
				_request_mode("exterior")
				get_viewport().set_input_as_handled()
			KEY_2:
				_request_mode("interior")
				get_viewport().set_input_as_handled()


func _try_interact() -> void:
	if transitioning:
		return
	if mode == "exterior":
		if near_entrance:
			_switch_mode("interior", true)
		else:
			_show_toast("再靠近主入口一点，门就在赭红格栅下面", false)
	else:
		_switch_mode("exterior", true)


func _request_mode(target: String) -> void:
	if transitioning or target == mode:
		return
	_switch_mode(target, false)


func _switch_mode(target: String, via_e: bool) -> void:
	if transitioning:
		return
	transitioning = true
	velocity = Vector3.ZERO
	# 切换时保持鼠标捕获状态不中断（E 进入/返回后可以继续走动）；遮罩由黑屏淡入淡出承担。
	_update_crosshair_visibility()
	if start_overlay != null:
		start_overlay.visible = false
	fade_rect.visible = true
	fade_rect.modulate.a = 0.0
	var tw := create_tween()
	tw.tween_property(fade_rect, "modulate:a", 1.0, 0.18)
	await tw.finished
	var previous := mode
	_set_mode_immediate(target)
	if target == "interior":
		_set_start_pose("interior")
	elif via_e:
		_set_pose_outside_door()
	else:
		_set_start_pose("exterior")
	var tw2 := create_tween()
	tw2.tween_property(fade_rect, "modulate:a", 0.0, 0.24)
	await tw2.finished
	fade_rect.visible = false
	fade_rect.modulate.a = 0.0
	transitioning = false
	_update_ui_visibility()
	_update_interaction_ui()
	print("MODE_SWITCH from=%s to=%s via_e=%s player=(%.2f,%.2f,%.2f)" % [previous, target, str(via_e), player_pos.x, player_pos.y, player_pos.z])


func _set_pose_outside_door() -> void:
	var xf := gym_root.transform
	var anchor: Vector3 = xf * GYM_DOOR_LOCAL
	var outward := Vector3(xf.basis.x.x, 0.0, xf.basis.x.z)
	if outward.length() < 0.0001:
		outward = Vector3.RIGHT
	outward = outward.normalized()
	var scale_u: float = maxf(0.01, float(tuning.exterior.gym_scale_uniform))
	var spawn: Vector3 = anchor + outward * (3.35 * scale_u)
	var yaw_deg := rad_to_deg(atan2(-outward.x, -outward.z))
	_set_player_pose(spawn, yaw_deg, 2.0)


func _is_near_entrance() -> bool:
	if mode != "exterior" or exterior_root == null or not exterior_root.visible:
		return false
	var xf := gym_root.transform
	var anchor: Vector3 = xf * GYM_DOOR_LOCAL
	var scale_u: float = float(tuning.exterior.gym_scale_uniform)
	var radius: float = ENTER_RADIUS * maxf(0.5, scale_u)
	var dist := Vector2(player_pos.x - anchor.x, player_pos.z - anchor.z).length()
	if dist > radius:
		return false
	var local: Vector3 = xf.affine_inverse() * player_pos
	return local.x > 0.0 and local.z > -9.5 and local.z < 4.5


func _process(delta: float) -> void:
	_elapsed += delta
	if delta > 0.0:
		_perf_time += delta
		_perf_frames += 1
	if _perf_time >= 5.0:
		print("PERF fps=%.1f avg_frame_ms=%.2f frames=%d mode=%s" % [float(_perf_frames) / _perf_time, _perf_time * 1000.0 / float(_perf_frames), _perf_frames, mode])
		_perf_time = 0.0
		_perf_frames = 0

	if not auto_mode and not transitioning:
		_update_movement(delta)
	_update_camera_transform(delta)

	if mode == "exterior":
		near_entrance = _is_near_entrance()
	else:
		near_entrance = false
	_update_interaction_ui()
	_update_fps_label()

	# 自动退出（测试/命令行）
	if exit_after > 0.0 and _elapsed >= exit_after and not _quitting:
		_quitting = true
		print("AUTO_EXIT seconds=%.2f frames=%d pid=%d" % [_elapsed, Engine.get_process_frames(), OS.get_process_id()])
		get_tree().quit(0)


func _key_down(kc: int) -> bool:
	return Input.is_key_pressed(kc) or Input.is_physical_key_pressed(kc)


func _update_movement(delta: float) -> void:
	if not mouse_captured:
		# 鼠标未捕获（开始遮罩/点击继续）时原地停住，不带着玩家走。
		velocity = Vector3.ZERO
		bob_strength = move_toward(bob_strength, 0.0, delta * 8.0)
		return
	var f: float = 0.0
	var r: float = 0.0
	if _key_down(KEY_W) or _key_down(KEY_UP):
		f += 1.0
	if _key_down(KEY_S) or _key_down(KEY_DOWN):
		f -= 1.0
	if _key_down(KEY_D) or _key_down(KEY_RIGHT):
		r += 1.0
	if _key_down(KEY_A) or _key_down(KEY_LEFT):
		r -= 1.0
	var forward := Vector3(-sin(yaw), 0.0, -cos(yaw))
	var right := Vector3(cos(yaw), 0.0, -sin(yaw))
	var wish := forward * f + right * r
	if wish.length() > 0.001:
		wish = wish.normalized()
	var sprinting: bool = _key_down(KEY_SHIFT)
	var base_speed: float = float(tuning.player.move_speed)
	var target_speed: float = base_speed * (float(tuning.player.sprint_multiplier) if sprinting else 1.0)
	var target_vel: Vector3 = wish * target_speed
	var accel: float = 42.0 if wish.length() > 0.01 else 30.0
	velocity = velocity.move_toward(target_vel, accel * delta)
	var candidate := player_pos + velocity * delta
	player_pos = _constrain_position(candidate)
	# 轻微头部起伏（head_bob 为 0 时完全关闭）
	var hs := Vector2(velocity.x, velocity.z).length()
	if hs > 0.25 and wish.length() > 0.01:
		bob_phase += delta * (5.6 + hs * 1.25)
		bob_strength = move_toward(bob_strength, clampf(hs / maxf(base_speed, 0.1), 0.0, 1.6), delta * 5.0)
	else:
		bob_strength = move_toward(bob_strength, 0.0, delta * 7.0)


func _constrain_position(pos: Vector3) -> Vector3:
	var p := Vector3(pos.x, 0.0, pos.z)
	if mode == "interior":
		p.x = clampf(p.x, -INTERIOR_BOUND_X, INTERIOR_BOUND_X)
		p.z = clampf(p.z, -INTERIOR_BOUND_Z, INTERIOR_BOUND_Z)
		return p
	# 外景：矩形校园边界
	p.x = clampf(p.x, WORLD_X_MIN, WORLD_X_MAX)
	p.z = clampf(p.z, WORLD_Z_MIN, WORLD_Z_MAX)
	# 树/球门柱的圆形碰撞
	for col in static_colliders:
		var c: Vector3 = col
		var dx: float = p.x - c.x
		var dz: float = p.z - c.y
		var d2: float = dx * dx + dz * dz
		if d2 < c.z * c.z:
			var d: float = sqrt(d2)
			if d < 0.001:
				dx = 1.0
				dz = 0.0
				d = 1.0
			p.x = c.x + dx / d * c.z
			p.z = c.y + dz / d * c.z

	# 体育馆外壳：按实时变换后的本地椭圆把玩家沿径向推出
	var xf := gym_root.transform
	var inv := xf.affine_inverse()
	var local := inv * p
	var scale_u: float = maxf(0.05, float(tuning.exterior.gym_scale_uniform))
	var a: float = GYM_COLLISION_A * scale_u
	var b: float = GYM_COLLISION_B * scale_u
	var q: float = (local.x * local.x) / (a * a) + (local.z * local.z) / (b * b)
	if q < 1.0:
		if q < 0.0001:
			local.x = a
			local.z = 0.0
		else:
			var factor: float = 1.0 / maxf(sqrt(q), 0.0001)
			local.x *= factor
			local.z *= factor
		p = xf * Vector3(local.x, 0.0, local.z)
	# 最后再夹一次边界，避免被体育馆推到校园边界外
	p.x = clampf(p.x, WORLD_X_MIN, WORLD_X_MAX)
	p.z = clampf(p.z, WORLD_Z_MIN, WORLD_Z_MAX)
	p.y = 0.0
	return p


func _update_camera_transform(delta: float) -> void:
	if player == null or camera == null or tuning.is_empty():
		return
	if auto_mode and free_cam_active:
		player.position = free_cam_pos
		player.rotation = Vector3(0.0, yaw, 0.0)
		camera.position = Vector3.ZERO
		camera.rotation = Vector3(pitch, 0.0, 0.0)
		camera.fov = free_cam_fov
		return
	var eye: float = float(tuning.player.eye_height)
	if capture_eye_override > 0.0:
		eye = capture_eye_override
	var bob_amp: float = float(tuning.player.head_bob) * bob_strength
	var bob_y: float = sin(bob_phase) * 0.034 * bob_amp
	var bob_x: float = cos(bob_phase * 0.5) * 0.022 * bob_amp
	player.position = player_pos
	player.rotation = Vector3(0.0, yaw, 0.0)
	camera.position = Vector3(bob_x, eye + bob_y + 0.025, 0.0)
	camera.rotation = Vector3(pitch, 0.0, 0.0)
	camera.fov = clampf(float(tuning.player.fov), 40.0, 110.0)
	if auto_mode and capture_fov_override > 0.0:
		camera.fov = capture_fov_override


# =====================================================================
# 调参加载 / 热更新
# =====================================================================

func _init_tuning() -> void:
	defaults_tuning = Tuning.defaults()
	var res_abs := ProjectSettings.globalize_path("res://live_tuning.json").replace("\\", "/")
	var res_text := _read_text_abs(res_abs)
	var base_ok := true
	base_tuning = defaults_tuning.duplicate(true)
	if res_text != "":
		var res := _validate_tuning_text(res_text, defaults_tuning)
		if res.ok:
			base_tuning = res.value
		else:
			base_ok = false
			print("TUNING_STARTUP_WARN source=live_tuning.json reason=%s fallback=defaults" % res.error)
	else:
		base_ok = false
		print("TUNING_STARTUP_WARN source=live_tuning.json reason=missing fallback=defaults")

	tuning_watch_path = res_abs
	if tuning_override_arg != "":
		tuning_watch_path = _resolve_path(tuning_override_arg)
	tuning = base_tuning.duplicate(true)
	tuning_last_text = ""
	live_error = ""
	startup_tuning_error = ""

	var text := _read_text_abs(tuning_watch_path)
	if text == "":
		startup_tuning_error = "文件不存在或为空: " + tuning_watch_path
	else:
		tuning_last_text = text
		var res2 := _validate_tuning_text(text, base_tuning)
		if res2.ok:
			tuning = res2.value
			print("TUNING_LOADED path=%s bytes=%d" % [tuning_watch_path, text.to_utf8_buffer().size()])
		else:
			startup_tuning_error = res2.error
			tuning = base_tuning.duplicate(true)
			if base_ok and tuning_override_arg != "":
				# 覆盖配置无效时保留基础有效值（res://live_tuning.json）
				pass
	if startup_tuning_error != "":
		live_error = startup_tuning_error
		tuning_error_count += 1
		tuning_last_text = text if text != "" else ""
	# 初始写入状态文件（不计入 reload_count）
	_write_status("startup", startup_tuning_error, [])


func _on_poll_timer() -> void:
	_poll_tuning(false)


func _poll_tuning(force: bool) -> void:
	if not live_loaded_once:
		# 第一次 Timer 回调前，初始状态已在 _init_tuning 中载入。
		live_loaded_once = true
	var text := _read_text_abs(tuning_watch_path)
	if not force and text == tuning_last_text:
		return
	if text == "":
		tuning_last_text = ""
		_report_tuning_error("文件不存在或为空: " + tuning_watch_path)
		return
	tuning_last_text = text
	var res := _validate_tuning_text(text, base_tuning)
	if not res.ok:
		_report_tuning_error(res.error)
		return
	var old_tuning := tuning
	var new_tuning: Dictionary = res.value
	var changed := Tuning.diff_keys(old_tuning, new_tuning)
	tuning = new_tuning
	tuning_reload_count += 1
	live_error = ""
	_apply_tuning(changed)
	var hms := _making_time_hms()
	var now := Time.get_ticks_msec()
	live_toast_until = now + int(LIVE_TOAST_SEC * 1000.0)
	_show_live_toast("LIVE RELOAD ✓ %s" % hms, "success")
	var fields := "sun_energy=%.3f sun_azimuth=%.1f sun_elevation=%.1f field_a=%s field_b=%s track=%s gym_x=%.2f gym_z=%.2f gym_yaw=%.1f gym_scale=%.2f fov=%.1f speed=%.2f pct=%d color=%s" % [
		float(tuning.lighting.sun_energy), float(tuning.lighting.sun_azimuth_deg), float(tuning.lighting.sun_elevation_deg),
		str(tuning.exterior.field_green_a), str(tuning.exterior.field_green_b), str(tuning.exterior.track_red),
		float(tuning.exterior.gym_x), float(tuning.exterior.gym_z), float(tuning.exterior.gym_yaw_deg), float(tuning.exterior.gym_scale_uniform),
		float(tuning.player.fov), float(tuning.player.move_speed), int(tuning.exterior.field_stripe_count), str(tuning.interior.light_color)]
	print("LIVE_RELOAD_OK time=%s changed=%s %s" % [hms, str(changed), fields])
	_write_status("ok", "", changed)


func _report_tuning_error(reason: String) -> void:
	tuning_error_count += 1
	live_error = reason
	_show_live_toast("Live JSON error · 保留上一份有效参数\n" + reason, "error")
	print("LIVE_RELOAD_ERR time=%s reason=%s kept_previous=true previous_sun_energy=%.3f previous_field_a=%s" % [
		_making_time_hms(), reason, float(tuning.lighting.sun_energy), str(tuning.exterior.field_green_a)])
	_write_status("error", reason, [])


func _validate_tuning_text(text: String, base: Dictionary) -> Dictionary:
	var parser := JSON.new()
	var err := parser.parse(text)
	if err != OK:
		return {"ok": false, "value": {}, "error": "JSON 解析失败：%s (第 %d 行)" % [parser.get_error_message(), parser.get_error_line()]}
	if typeof(parser.data) != TYPE_DICTIONARY:
		return {"ok": false, "value": {}, "error": "JSON 根节点必须是对象 {...}"}
	return Tuning.overlay(parser.data, base)


func _read_text_abs(abs_path: String) -> String:
	if not FileAccess.file_exists(abs_path):
		return ""
	var f := FileAccess.open(abs_path, FileAccess.READ)
	if f == null:
		return ""
	var text := f.get_as_text()
	f.close()
	if text.begins_with("\uFEFF"):
		text = text.substr(1)
	return text


func _write_status(status: String, message: String, changed: Array) -> void:
	if status_out_abs == "":
		return
	var data := {
		"timestamp": Time.get_datetime_string_from_system(false, true),
		"process_id": OS.get_process_id(),
		"runtime_seconds": snappedf(_elapsed, 0.01),
		"mode": mode,
		"status": status,
		"message": message,
		"watch_path": tuning_watch_path,
		"changed": changed,
		"reload_count": tuning_reload_count,
		"error_count": tuning_error_count,
		"applied": tuning,
	}
	DirAccess.make_dir_recursive_absolute(status_out_abs.get_base_dir())
	var f := FileAccess.open(status_out_abs, FileAccess.WRITE)
	if f != null:
		f.store_string(JSON.stringify(data, "\t"))
		f.close()


func _apply_tuning(changed: Array) -> void:
	if tuning.is_empty():
		return
	# 标题、副标题
	if title_label != null:
		title_label.text = str(tuning.title)
		subtitle_label.text = str(tuning.subtitle)
	if DisplayServer.get_name() != "headless":
		get_window().title = str(tuning.title)

	# 模型根变换（入口触发与外壳碰撞每帧由 gym_root 重新推导）
	gym_root.transform = _gym_transform_for(float(tuning.exterior.gym_x), float(tuning.exterior.gym_z), float(tuning.exterior.gym_yaw_deg), float(tuning.exterior.gym_scale_uniform))

	# 草皮条纹数量（只有数量变化才重建细条）
	var want_count: int = int(tuning.exterior.field_stripe_count)
	if changed.has("*") or changed.has("exterior.field_stripe_count") or stripe_nodes.size() != want_count:
		_rebuild_field_stripes(want_count)

	# 地面/标线颜色
	_set_mat_color("field_a", str(tuning.exterior.field_green_a))
	_set_mat_color("field_b", str(tuning.exterior.field_green_b))
	_set_mat_color("track_red", str(tuning.exterior.track_red))
	_set_mat_color("line_white", str(tuning.exterior.line_white))
	_set_mat_color("court_blue", str(tuning.exterior.court_blue))
	_set_mat_color("paving", str(tuning.exterior.paving_color))
	_set_mat_color("ground", str(tuning.exterior.ground_green))

	# 外景灯光/天空/太阳/雾
	_apply_exterior_lighting()

	# 玩家相机 / UI
	_update_camera_transform(0.0)
	_apply_ui_state()
	_refresh_memory_card()
	if live_error != "":
		_show_live_toast("Live JSON error · 保留上一份有效参数\n" + live_error, "error")
	# 若玩家因模型/边界改动卡入碰撞体，下一帧 _constrain_position 自动推出


func _set_mat_color(key: String, hex: String) -> void:
	if mats.has(key):
		var m: StandardMaterial3D = mats[key]
		m.albedo_color = Color.html(hex)


func _apply_exterior_lighting() -> void:
	var lt: Dictionary = tuning.lighting
	var top := Color.html(lt.sky_top_color)
	var horizon := Color.html(lt.sky_horizon_color)
	sky_mat.sky_top_color = top
	sky_mat.sky_horizon_color = horizon
	sky_mat.sky_curve = 0.11
	sky_mat.sky_energy_multiplier = 1.0
	sky_mat.ground_horizon_color = horizon
	sky_mat.ground_bottom_color = Color.html(tuning.exterior.ground_green).lerp(horizon, 0.28)
	sky_mat.ground_curve = 0.08
	sky_mat.ground_energy_multiplier = 1.0
	sky_mat.sun_angle_max = 16.0
	sky_mat.sun_curve = 0.1

	var az: float = deg_to_rad(float(lt.sun_azimuth_deg))
	var el: float = deg_to_rad(float(lt.sun_elevation_deg))
	var to_sun := Vector3(cos(el) * cos(az), sin(el), cos(el) * sin(az)).normalized()
	sun.look_at_from_position(to_sun * 100.0, Vector3.ZERO, Vector3.UP)
	sun.light_energy = float(lt.sun_energy)
	sun.light_color = Color.html(lt.sun_color)
	_refresh_environment()
	_refresh_interior_lights()


# =====================================================================
# UI
# =====================================================================

func _stylebox(bg: Color, radius: int, border: Color, border_w: int = 1, mh: int = 16, mv: int = 12) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = bg
	sb.corner_radius_top_left = radius
	sb.corner_radius_top_right = radius
	sb.corner_radius_bottom_left = radius
	sb.corner_radius_bottom_right = radius
	sb.border_color = border
	sb.border_width_left = border_w
	sb.border_width_right = border_w
	sb.border_width_top = border_w
	sb.border_width_bottom = border_w
	sb.content_margin_left = float(mh)
	sb.content_margin_right = float(mh)
	sb.content_margin_top = float(mv)
	sb.content_margin_bottom = float(mv)
	sb.shadow_color = Color(0.0, 0.0, 0.0, 0.22)
	sb.shadow_size = 10
	sb.shadow_offset = Vector2(0.0, 4.0)
	sb.anti_aliasing = true
	return sb


func _panel(bg: Color, border: Color, radius: int = 14, mh: int = 16, mv: int = 12) -> PanelContainer:
	var p := PanelContainer.new()
	p.add_theme_stylebox_override("panel", _stylebox(bg, radius, border, 1, mh, mv))
	p.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return p


func _restyle_panel(p: PanelContainer, bg: Color, border: Color, radius: int = 12, mh: int = 14, mv: int = 9, border_w: int = 1) -> void:
	p.add_theme_stylebox_override("panel", _stylebox(bg, radius, border, border_w, mh, mv))


func _label(text: String, size: int, color: Color, bold: bool = false) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_override("font", ui_font_bold if bold else ui_font)
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_color", color)
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return l


func _spacer(expand_h: bool = true, expand_v: bool = false, min_size: Vector2 = Vector2.ZERO) -> Control:
	var c := Control.new()
	c.mouse_filter = Control.MOUSE_FILTER_IGNORE
	c.size_flags_horizontal = Control.SIZE_EXPAND_FILL if expand_h else Control.SIZE_SHRINK_BEGIN
	c.size_flags_vertical = Control.SIZE_EXPAND_FILL if expand_v else Control.SIZE_SHRINK_BEGIN
	c.custom_minimum_size = min_size
	return c


func _build_ui() -> void:
	# ---- HUD 层 ----
	hud_canvas = CanvasLayer.new()
	hud_canvas.layer = 10
	add_child(hud_canvas)
	hud_root = Control.new()
	hud_root.name = "HudRoot"
	hud_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hud_canvas.add_child(hud_root)
	hud_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	var margin := MarginContainer.new()
	margin.mouse_filter = Control.MOUSE_FILTER_IGNORE
	margin.add_theme_constant_override("margin_left", 28)
	margin.add_theme_constant_override("margin_right", 28)
	margin.add_theme_constant_override("margin_top", 24)
	margin.add_theme_constant_override("margin_bottom", 22)
	hud_root.add_child(margin)
	margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	var main_col := VBoxContainer.new()
	main_col.mouse_filter = Control.MOUSE_FILTER_IGNORE
	main_col.add_theme_constant_override("separation", 10)
	margin.add_child(main_col)

	# 顶部：左标题卡 + 右状态列
	var top_row := HBoxContainer.new()
	top_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	top_row.add_theme_constant_override("separation", 18)
	main_col.add_child(top_row)

	var title_panel := _panel(Color(0.055, 0.085, 0.125, 0.70), Color(1.0, 1.0, 1.0, 0.16), 16, 22, 16)
	title_panel.custom_minimum_size = Vector2(640.0, 0.0)
	title_panel.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	title_panel.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	top_row.add_child(title_panel)
	var title_col := VBoxContainer.new()
	title_col.mouse_filter = Control.MOUSE_FILTER_IGNORE
	title_col.add_theme_constant_override("separation", 6)
	title_panel.add_child(title_col)
	var kicker := _label("SANYA ZHONGXUE  ·  GYMNASIUM  /  校园记忆原型", 12, Color(0.98, 0.80, 0.55), true)
	kicker.add_theme_constant_override("outline_size", 0)
	title_col.add_child(kicker)
	title_label = _label(str(tuning.get("title", "")), 28, Color(0.97, 0.98, 1.0), true)
	title_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	title_label.custom_minimum_size = Vector2(596.0, 0.0)
	title_col.add_child(title_label)
	subtitle_label = _label("", 15, Color(0.80, 0.88, 0.95))
	subtitle_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	subtitle_label.custom_minimum_size = Vector2(596.0, 0.0)
	title_col.add_child(subtitle_label)

	var hspacer := _spacer(true, false)
	top_row.add_child(hspacer)

	var right_col := VBoxContainer.new()
	right_col.mouse_filter = Control.MOUSE_FILTER_IGNORE
	right_col.custom_minimum_size = Vector2(430.0, 0.0)
	right_col.size_flags_horizontal = Control.SIZE_SHRINK_END
	right_col.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	right_col.add_theme_constant_override("separation", 10)
	top_row.add_child(right_col)

	var status_panel := _panel(Color(0.045, 0.07, 0.10, 0.64), Color(1.0, 1.0, 1.0, 0.14), 13, 16, 11)
	right_col.add_child(status_panel)
	var status_col := VBoxContainer.new()
	status_col.mouse_filter = Control.MOUSE_FILTER_IGNORE
	status_col.add_theme_constant_override("separation", 4)
	status_panel.add_child(status_col)
	var status_top := HBoxContainer.new()
	status_top.mouse_filter = Control.MOUSE_FILTER_IGNORE
	status_col.add_child(status_top)
	mode_label = _label("● 外景 · 操场", 17, Color(0.76, 0.93, 0.96), true)
	status_top.add_child(mode_label)
	status_top.add_child(_spacer(true, false))
	fps_label = _label("-- FPS", 13, Color(0.82, 0.9, 0.97))
	status_top.add_child(fps_label)
	live_status_label = _label("实时参数 · 每 250 ms 自动检测", 12, Color(0.67, 0.80, 0.9))
	status_col.add_child(live_status_label)

	live_toast_panel = _panel(Color(0.09, 0.27, 0.18, 0.92), Color(0.45, 0.86, 0.62, 0.85), 12, 14, 9)
	right_col.add_child(live_toast_panel)
	live_toast_label = _label("", 14, Color(0.9, 1.0, 0.93), true)
	live_toast_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	live_toast_panel.add_child(live_toast_label)
	live_toast_panel.visible = false

	# 回忆卡（Tab）
	memory_panel = _panel(Color(0.055, 0.075, 0.105, 0.88), Color(0.98, 0.80, 0.55, 0.48), 16, 22, 18)
	right_col.add_child(memory_panel)
	var mem_col := VBoxContainer.new()
	mem_col.mouse_filter = Control.MOUSE_FILTER_IGNORE
	mem_col.add_theme_constant_override("separation", 9)
	memory_panel.add_child(mem_col)
	mem_col.add_child(_label("回忆卡  ·  MEMORY CARD", 12, Color(0.98, 0.80, 0.55), true))
	memory_title_label = _label("体育馆 · 外景", 22, Color(0.98, 0.98, 1.0), true)
	mem_col.add_child(memory_title_label)
	var accent := ColorRect.new()
	accent.color = Color(0.98, 0.80, 0.55, 0.45)
	accent.custom_minimum_size = Vector2(0.0, 2.0)
	accent.mouse_filter = Control.MOUSE_FILTER_IGNORE
	mem_col.add_child(accent)
	var photo := _panel(Color(1.0, 1.0, 1.0, 0.055), Color(0.98, 0.80, 0.55, 0.30), 12, 12, 12)
	photo.custom_minimum_size = Vector2(0.0, 128.0)
	mem_col.add_child(photo)
	var photo_center := CenterContainer.new()
	photo_center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	photo.add_child(photo_center)
	var photo_col := VBoxContainer.new()
	photo_col.mouse_filter = Control.MOUSE_FILTER_IGNORE
	photo_col.alignment = BoxContainer.ALIGNMENT_CENTER
	photo_col.add_theme_constant_override("separation", 2)
	photo_center.add_child(photo_col)
	var plus_lbl := _label("＋", 28, Color(0.98, 0.80, 0.55), true)
	plus_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	photo_col.add_child(plus_lbl)
	var ph1 := _label("回忆影像位", 13, Color(0.90, 0.92, 0.96), true)
	ph1.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	photo_col.add_child(ph1)
	var ph2 := _label("以后放一张你在这里拍的照片", 12, Color(0.65, 0.74, 0.83))
	ph2.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	photo_col.add_child(ph2)
	memory_note_label = _label("", 15, Color(0.90, 0.93, 0.97))
	memory_note_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	memory_note_label.custom_minimum_size = Vector2(386.0, 0.0)
	memory_note_label.add_theme_constant_override("line_spacing", 6)
	memory_note_label.max_lines_visible = 10
	mem_col.add_child(memory_note_label)
	var mem_foot := _label("Tab 收起 · 文案可在 live_tuning.json → notes 实时修改", 11, Color(0.62, 0.72, 0.82))
	mem_foot.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	mem_col.add_child(mem_foot)
	memory_panel.visible = false

	# 中间弹性空白（把提示压到底部）
	main_col.add_child(_spacer(false, true))

	# 底部区：截图 toast → 互动提示 → 控制条
	var bottom_col := VBoxContainer.new()
	bottom_col.mouse_filter = Control.MOUSE_FILTER_IGNORE
	bottom_col.add_theme_constant_override("separation", 9)
	main_col.add_child(bottom_col)

	var toast_center := CenterContainer.new()
	toast_center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	bottom_col.add_child(toast_center)
	toast_panel = _panel(Color(0.055, 0.09, 0.13, 0.90), Color(0.55, 0.85, 0.78, 0.75), 20, 20, 9)
	toast_center.add_child(toast_panel)
	toast_label = _label("", 15, Color(0.92, 1.0, 0.97), true)
	toast_panel.add_child(toast_label)
	toast_panel.visible = false

	var prompt_center := CenterContainer.new()
	prompt_center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	bottom_col.add_child(prompt_center)
	prompt_panel = _panel(Color(0.06, 0.09, 0.13, 0.82), Color(0.98, 0.80, 0.55, 0.85), 24, 24, 10)
	prompt_panel.add_theme_stylebox_override("panel", _stylebox(Color(0.06, 0.09, 0.13, 0.82), 24, Color(0.98, 0.80, 0.55, 0.85), 1, 24, 10))
	prompt_center.add_child(prompt_panel)
	prompt_label = _label("[E] 进入体育馆", 20, Color(1.0, 0.98, 0.94), true)
	prompt_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	prompt_panel.add_child(prompt_label)
	prompt_panel.visible = false

	var controls_row := HBoxContainer.new()
	controls_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	bottom_col.add_child(controls_row)
	var controls_panel := _panel(Color(0.045, 0.07, 0.10, 0.66), Color(1.0, 1.0, 1.0, 0.10), 12, 16, 8)
	controls_row.add_child(controls_panel)
	var controls_text := "WASD 移动  ·  鼠标 环视  ·  Shift 奔跑  ·  E 互动  ·  Tab 回忆卡  ·  F12 截图  ·  F5 重载  ·  1/2 场景  ·  F9 隐藏HUD  ·  Esc 释放鼠标"
	controls_panel.add_child(_label(controls_text, 13, Color(0.86, 0.91, 0.96)))
	controls_row.add_child(_spacer(true, false))

	# 准星
	crosshair = Panel.new()
	crosshair.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var ch_style := StyleBoxFlat.new()
	ch_style.bg_color = Color(1.0, 1.0, 1.0, 0.82)
	ch_style.border_color = Color(0.0, 0.0, 0.0, 0.42)
	ch_style.border_width_left = 1
	ch_style.border_width_right = 1
	ch_style.border_width_top = 1
	ch_style.border_width_bottom = 1
	ch_style.corner_radius_top_left = 5
	ch_style.corner_radius_top_right = 5
	ch_style.corner_radius_bottom_left = 5
	ch_style.corner_radius_bottom_right = 5
	crosshair.add_theme_stylebox_override("panel", ch_style)
	hud_root.add_child(crosshair)
	crosshair.anchor_left = 0.5
	crosshair.anchor_right = 0.5
	crosshair.anchor_top = 0.5
	crosshair.anchor_bottom = 0.5
	crosshair.offset_left = -4.0
	crosshair.offset_right = 4.0
	crosshair.offset_top = -4.0
	crosshair.offset_bottom = 4.0

	# ---- 开始遮罩层 ----
	var overlay_layer := CanvasLayer.new()
	overlay_layer.layer = 30
	overlay_layer.name = "StartOverlayLayer"
	add_child(overlay_layer)
	start_overlay = Control.new()
	start_overlay.name = "StartOverlay"
	start_overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
	overlay_layer.add_child(start_overlay)
	start_overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var dim := ColorRect.new()
	dim.color = Color(0.02, 0.035, 0.06, 0.34)
	dim.mouse_filter = Control.MOUSE_FILTER_IGNORE
	start_overlay.add_child(dim)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var center := CenterContainer.new()
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	start_overlay.add_child(center)
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	start_card = _panel(Color(0.05, 0.075, 0.11, 0.86), Color(1.0, 1.0, 1.0, 0.20), 22, 42, 30)
	center.add_child(start_card)
	var sc_col := VBoxContainer.new()
	sc_col.mouse_filter = Control.MOUSE_FILTER_IGNORE
	sc_col.alignment = BoxContainer.ALIGNMENT_CENTER
	sc_col.add_theme_constant_override("separation", 10)
	start_card.add_child(sc_col)
	var sc_kicker := _label("SANYA ZHONGXUE  ·  GYMNASIUM  /  DEV PROTOTYPE", 12, Color(0.98, 0.80, 0.55), true)
	sc_kicker.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	sc_col.add_child(sc_kicker)
	var sc_title := _label("点击开始 / 继续", 36, Color(0.98, 0.985, 1.0), true)
	sc_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	sc_col.add_child(sc_title)
	var sc_hint := _label("鼠标环视  ·  WASD 行走  ·  Shift 奔跑  ·  E 互动  ·  Tab 回忆卡", 16, Color(0.82, 0.89, 0.96))
	sc_hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	sc_col.add_child(sc_hint)
	var sc_hint2 := _label("正在开发中：改 live_tuning.json，画面即时生效；按 F12，把此刻的截图发给我。", 14, Color(0.98, 0.84, 0.63))
	sc_hint2.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	sc_col.add_child(sc_hint2)

	# ---- 黑屏淡入淡出层 ----
	var fade_layer := CanvasLayer.new()
	fade_layer.layer = 60
	add_child(fade_layer)
	fade_rect = ColorRect.new()
	fade_rect.color = Color(0.015, 0.02, 0.028, 1.0)
	fade_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	fade_layer.add_child(fade_rect)
	fade_rect.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	fade_rect.visible = false
	fade_rect.modulate.a = 0.0


func _refresh_memory_card() -> void:
	if memory_title_label == null:
		return
	if mode == "exterior":
		memory_title_label.text = "体育馆 · 外景"
		memory_note_label.text = str(tuning.notes.exterior_text)
	else:
		memory_title_label.text = "篮球馆 · 内馆"
		memory_note_label.text = str(tuning.notes.interior_text)


func _apply_ui_state() -> void:
	if hud_root == null:
		return
	var show_hud: bool = bool(tuning.ui.show_hud) and not hud_manual_hidden
	hud_root.visible = show_hud
	hud_root.modulate.a = clampf(float(tuning.ui.hud_opacity), 0.1, 1.0)
	if memory_panel != null:
		memory_panel.visible = notes_open and show_hud
	_update_ui_visibility()


func _update_ui_visibility() -> void:
	if start_overlay != null:
		start_overlay.visible = (not auto_mode) and (not mouse_captured)
	_update_crosshair_visibility()
	_update_interaction_ui()


func _update_crosshair_visibility() -> void:
	if crosshair == null:
		return
	crosshair.visible = mouse_captured and not auto_mode and not transitioning


func _update_interaction_ui() -> void:
	if prompt_panel == null or tuning.is_empty():
		return
	var show_hud: bool = bool(tuning.ui.show_hud) and not hud_manual_hidden
	if auto_mode or transitioning or not show_hud:
		prompt_panel.visible = false
		return
	if mode == "exterior":
		if near_entrance:
			prompt_label.text = "[E] 进入体育馆"
			prompt_panel.visible = true
		else:
			prompt_panel.visible = false
	else:
		prompt_label.text = "[E] 返回操场"
		prompt_panel.visible = true


func _update_fps_label() -> void:
	if fps_label == null:
		return
	fps_label.text = "%d FPS" % int(round(Engine.get_frames_per_second()))
	# live toast 自动隐藏
	var now := Time.get_ticks_msec()
	if live_toast_panel != null and live_toast_panel.visible and live_error == "" and live_loaded_once and now > live_toast_until:
		live_toast_panel.visible = false
	if toast_panel != null and toast_panel.visible and now > toast_until:
		toast_panel.visible = false


func _show_live_toast(text: String, kind: String) -> void:
	if live_toast_panel == null:
		return
	live_toast_label.text = text
	if kind == "error":
		_restyle_panel(live_toast_panel, Color(0.36, 0.10, 0.11, 0.94), Color(1.0, 0.56, 0.52, 0.9), 12, 14, 9)
		live_toast_label.add_theme_color_override("font_color", Color(1.0, 0.90, 0.89))
	else:
		_restyle_panel(live_toast_panel, Color(0.075, 0.26, 0.17, 0.93), Color(0.48, 0.90, 0.65, 0.9), 12, 14, 9)
		live_toast_label.add_theme_color_override("font_color", Color(0.91, 1.0, 0.93))
	live_toast_panel.visible = true
	live_toast_panel.modulate.a = 1.0


func _show_toast(text: String, is_error: bool = false) -> void:
	if toast_panel == null:
		return
	toast_label.text = text
	if is_error:
		_restyle_panel(toast_panel, Color(0.36, 0.10, 0.11, 0.93), Color(1.0, 0.56, 0.52, 0.85), 20, 20, 9)
	else:
		_restyle_panel(toast_panel, Color(0.055, 0.09, 0.13, 0.90), Color(0.55, 0.85, 0.78, 0.75), 20, 20, 9)
	toast_panel.visible = true
	toast_until = Time.get_ticks_msec() + 2800


# =====================================================================
# 截图 / 自动 QA
# =====================================================================

func _on_f12_pressed() -> void:
	if _screenshot_busy:
		return
	_screenshot_busy = true
	var res := await _save_viewport_png(ProjectSettings.globalize_path(SCREENSHOT_PATH))
	_screenshot_busy = false
	if res.ok:
		print("SCREENSHOT_SAVED source=F12 path=%s width=%d height=%d" % [ProjectSettings.globalize_path(SCREENSHOT_PATH), int(res.width), int(res.height)])
		_show_toast("截图已保存 → debug_capture/current.png", false)
	else:
		print("SCREENSHOT_FAILED source=F12 error=%s" % str(res.error))
		_show_toast("截图保存失败：" + str(res.error), true)


func _save_viewport_png(abs_path: String) -> Dictionary:
	await RenderingServer.frame_post_draw
	var img: Image = get_viewport().get_texture().get_image()
	if img == null or img.is_empty():
		return {"ok": false, "error": "视口图像为空", "width": 0, "height": 0}
	var dir_path := abs_path.get_base_dir()
	var dir_err := DirAccess.make_dir_recursive_absolute(dir_path)
	var save_err := img.save_png(abs_path)
	if save_err != OK:
		return {"ok": false, "error": "save_png 失败(错误码 %d, 目录错误码 %d)" % [save_err, dir_err], "width": img.get_width(), "height": img.get_height()}
	return {"ok": true, "error": "", "width": img.get_width(), "height": img.get_height()}


func _run_auto_capture() -> void:
	if capture_abs == "":
		capture_abs = ProjectSettings.globalize_path("res://debug_capture/qa_capture.png")
	if capture_kind == "interior":
		_set_mode_immediate("interior")
		_set_capture_pose_interior()
	elif capture_kind == "overview":
		_set_mode_immediate("exterior")
		_set_overview_pose()
	else:
		_set_mode_immediate("exterior")
		if qa_cam_args.size() >= 3:
			var cam_pos := Vector3(float(qa_cam_args[0]), 0.0, float(qa_cam_args[1]))
			var cam_yaw: float
			if qa_cam_args.size() >= 4:
				cam_yaw = float(qa_cam_args[3])
			else:
				var anchor: Vector3 = gym_root.transform * GYM_DOOR_LOCAL
				cam_yaw = _yaw_deg_to_target(cam_pos, anchor)
			_set_player_pose(cam_pos, cam_yaw, float(qa_cam_args[2]))
		else:
			_set_start_pose("exterior")
	# 等天空/阴影/TAA 稳定，并让帧率读数进入稳态
	await get_tree().create_timer(2.6).timeout
	for i in range(8):
		await get_tree().process_frame
	var res := await _save_viewport_png(capture_abs)
	var fps_val := Engine.get_frames_per_second()
	if res.ok:
		print("CAPTURE_OK kind=%s path=%s width=%d height=%d fps=%.1f" % [capture_kind, capture_abs, int(res.width), int(res.height), fps_val])
		get_tree().quit(0)
	else:
		print("CAPTURE_FAILED kind=%s path=%s error=%s" % [capture_kind, capture_abs, str(res.error)])
		get_tree().quit(1)


# =====================================================================
# 自动自检（--selftest）：真实窗口内验证输入处理、切换、热加载、F12 与碰撞逻辑
# =====================================================================

func _st_check(label: String, cond: bool, detail: String = "") -> void:
	selftest_checks += 1
	if not cond:
		selftest_failures += 1
	print("SELFTEST_%s %s %s" % ["OK" if cond else "FAIL", label, detail])


func _inject_key(kc: int) -> void:
	var down := InputEventKey.new()
	down.keycode = kc
	down.physical_keycode = kc
	down.pressed = true
	Input.parse_input_event(down)
	await get_tree().process_frame
	var up := InputEventKey.new()
	up.keycode = kc
	up.physical_keycode = kc
	up.pressed = false
	Input.parse_input_event(up)
	await get_tree().process_frame


func _inject_mouse_motion(rel: Vector2) -> void:
	var mm := InputEventMouseMotion.new()
	mm.relative = rel
	mm.position = Vector2(800.0, 450.0)
	Input.parse_input_event(mm)


func _write_text_abs(abs_path: String, text: String) -> bool:
	var f := FileAccess.open(abs_path, FileAccess.WRITE)
	if f == null:
		return false
	f.store_string(text)
	f.close()
	return true


func _run_selftest() -> void:
	print("SELFTEST_BEGIN pid=%d engine=%s mode=%s" % [OS.get_process_id(), str(Engine.get_version_info().get("string", "?")), mode])
	await get_tree().create_timer(2.6).timeout
	var win_size := get_window().size
	print("SELFTEST_FPS engine_fps=%.1f window=%dx%d renderer=%s mouse_mode=%d" % [Engine.get_frames_per_second(), win_size.x, win_size.y, str(ProjectSettings.get_setting("rendering/renderer/rendering_method", "?")), int(Input.mouse_mode)])

	# 初始遮罩“点击开始 / 继续”留档，然后测试内把状态标成“已捕获”（不真正捕获系统鼠标）。
	var shot_cover := await _save_viewport_png(ProjectSettings.globalize_path("res://debug_capture/qa_start_overlay.png"))
	_st_check("start_overlay_capture", shot_cover.ok and start_overlay.visible, "path=debug_capture/qa_start_overlay.png visible=%s" % str(start_overlay.visible))
	mouse_captured = true
	_update_ui_visibility()
	await get_tree().process_frame

	# 1) 鼠标视角处理（走 _input 真实事件路径）
	var yaw_before := yaw
	var pitch_before := pitch
	_inject_mouse_motion(Vector2(40.0, -10.0))
	await get_tree().process_frame
	var dyaw := rad_to_deg(yaw - yaw_before)
	var dpitch := rad_to_deg(pitch - pitch_before)
	var sens: float = float(tuning.player.mouse_sensitivity)
	_st_check("mouse_look", absf(dyaw + 40.0 * sens) < 0.02 and absf(dpitch - 10.0 * sens) < 0.02, "yaw_delta=%.2f pitch_delta=%.2f sens=%.2f" % [dyaw, dpitch, sens])
	_set_start_pose("exterior")

	# 2) 外景/内馆边界与碰撞
	var tree_test_pos := Vector3(-72.9, 0.0, -10.6)
	var p_tree := _constrain_position(tree_test_pos)
	var d_tree := Vector2(p_tree.x - tree_test_pos.x, p_tree.z - tree_test_pos.z).length()
	_st_check("tree_collision", d_tree > 0.5, "pushed_dist=%.2f" % d_tree)
	var p_gym := _constrain_position(Vector3(DEFAULT_GYM_X, 0.0, DEFAULT_GYM_Z))
	var d_gym := Vector2(p_gym.x - DEFAULT_GYM_X, p_gym.z - DEFAULT_GYM_Z).length()
	_st_check("gym_shell_collision", d_gym > 21.0, "pushed_dist=%.2f expected>=21.8" % d_gym)
	var p_edge := _constrain_position(Vector3(500.0, 0.0, -500.0))
	_st_check("world_bounds", is_equal_approx(p_edge.x, WORLD_X_MAX) and is_equal_approx(p_edge.z, WORLD_Z_MIN), "pos=(%.1f,%.1f)" % [p_edge.x, p_edge.z])
	_set_mode_immediate("interior")
	var p_in := _constrain_position(Vector3(30.0, 0.0, 30.0))
	_st_check("interior_bounds", p_in.x <= INTERIOR_BOUND_X + 0.001 and p_in.z <= INTERIOR_BOUND_Z + 0.001 and p_in.y == 0.0, "pos=(%.2f,%.2f,%.2f)" % [p_in.x, p_in.y, p_in.z])
	_set_mode_immediate("exterior")

	# 3) 靠近主入口 → HUD 提示 → 按 E 进内馆
	var door_world: Vector3 = gym_root.transform * GYM_DOOR_LOCAL
	var entry_world: Vector3 = gym_root.transform * Vector3(22.6, 0.0, -2.52)
	_set_player_pose(entry_world, _yaw_deg_to_target(entry_world, door_world), 2.0)
	await get_tree().process_frame
	await get_tree().process_frame
	_st_check("entrance_prompt", near_entrance and prompt_panel.visible and prompt_label.text.contains("进入体育馆"), "near=%s visible=%s prompt=%s pos=(%.2f,%.2f)" % [str(near_entrance), str(prompt_panel.visible), prompt_label.text, player_pos.x, player_pos.z])
	await _inject_key(KEY_E)
	await get_tree().create_timer(0.85).timeout
	_st_check("enter_interior_by_E", mode == "interior" and interior_root.visible and not exterior_root.visible, "mode=%s interior_visible=%s player=(%.2f,%.2f,%.2f)" % [mode, str(interior_root.visible), player_pos.x, player_pos.y, player_pos.z])
	_st_check("interior_prompt", prompt_panel.visible and prompt_label.text.contains("返回操场"), "prompt=%s visible=%s" % [prompt_label.text, str(prompt_panel.visible)])
	var shot_spawn := await _save_viewport_png(ProjectSettings.globalize_path("res://debug_capture/qa_interior_spawn.png"))
	_st_check("interior_spawn_capture", shot_spawn.ok, "path=debug_capture/qa_interior_spawn.png %dx%d" % [int(shot_spawn.width), int(shot_spawn.height)])

	# 4) 按 E 回外景，出生在正门外
	await _inject_key(KEY_E)
	await get_tree().create_timer(0.95).timeout
	var d_out := Vector2(player_pos.x - door_world.x, player_pos.z - door_world.z).length()
	_st_check("return_exterior_by_E", mode == "exterior" and exterior_root.visible and not interior_root.visible and d_out > 2.0 and d_out < 6.0, "mode=%s outside_door_dist=%.2f yaw=%.1f" % [mode, d_out, rad_to_deg(yaw)])

	# 5) 回忆卡 Tab 开关
	_set_start_pose("exterior")
	await get_tree().create_timer(0.25).timeout
	await _inject_key(KEY_TAB)
	await get_tree().create_timer(0.15).timeout
	var mem_ok: bool = notes_open and memory_panel.visible and memory_title_label.text.contains("外景") and memory_note_label.text == str(tuning.notes.exterior_text)
	_st_check("memory_card_open", mem_ok, "visible=%s title=%s note_len=%d" % [str(memory_panel.visible), memory_title_label.text, memory_note_label.text.length()])
	var shot_mem := await _save_viewport_png(ProjectSettings.globalize_path("res://debug_capture/qa_memory_card.png"))
	_st_check("memory_card_capture", shot_mem.ok, "path=debug_capture/qa_memory_card.png")
	await _inject_key(KEY_TAB)
	await get_tree().create_timer(0.12).timeout
	_st_check("memory_card_close", not notes_open and not memory_panel.visible, "visible=%s" % str(memory_panel.visible))

	# 6) 热加载：只改 --tuning 指定的覆盖文件，不碰用户 live_tuning.json；测试后恢复覆盖文件
	if tuning_override_arg != "":
		var original_text := _read_text_abs(tuning_watch_path)
		var old_title: String = str(tuning.title)
		var base_gym_x: float = float(base_tuning.exterior.gym_x)
		var live_gym_x: float = base_gym_x + 4.0
		var partial := {
			"title": "三亚中学 · 体育馆互动原型 v0.1-dev · LIVE",
			"exterior": {"gym_x": live_gym_x, "field_stripe_count": 16, "field_green_a": "#3f9a58", "field_green_b": "#286d37"},
			"lighting": {"sun_energy": 1.25, "sun_azimuth_deg": 68.0, "sun_elevation_deg": 28.0, "sun_color": "#ffd2a0"},
			"notes": {"exterior_text": "LIVE RELOAD 热加载文案：正在修改参数，无需重启。"},
		}
		var w1 := _write_text_abs(tuning_watch_path, JSON.stringify(partial, "  ") + "\n")
		await get_tree().create_timer(0.95).timeout
		var ok_live: bool = w1 and is_equal_approx(float(tuning.lighting.sun_energy), 1.25) and is_equal_approx(float(tuning.exterior.gym_x), live_gym_x) and int(tuning.exterior.field_stripe_count) == 16 and stripe_nodes.size() == 16 and str(tuning.title).ends_with("LIVE") and live_toast_label.text.begins_with("LIVE RELOAD ✓") and memory_note_label.text.contains("热加载文案")
		_st_check("hot_reload_valid", ok_live, "sun=%.2f gym_x=%.2f stripes=%d toast=%s notes_live=%s" % [float(tuning.lighting.sun_energy), float(tuning.exterior.gym_x), stripe_nodes.size(), live_toast_label.text, str(memory_note_label.text.contains("热加载文案"))])
		var shot_live := await _save_viewport_png(ProjectSettings.globalize_path("res://debug_capture/qa_live_reload.png"))
		_st_check("hot_reload_toast_capture", shot_live.ok, "path=debug_capture/qa_live_reload.png")

		var keep_title: String = str(tuning.title)
		var keep_sun: float = float(tuning.lighting.sun_energy)
		var keep_gym: float = float(tuning.exterior.gym_x)
		_write_text_abs(tuning_watch_path, "{ \"lighting\": { \"sun_energy\": 2.0, ")
		await get_tree().create_timer(0.9).timeout
		var ok_err: bool = live_error != "" and live_toast_label.text.begins_with("Live JSON error") and is_equal_approx(float(tuning.lighting.sun_energy), keep_sun) and is_equal_approx(float(tuning.exterior.gym_x), keep_gym) and str(tuning.title) == keep_title
		_st_check("hot_reload_invalid_keeps_previous", ok_err, "error_count=%d live_error=%s sun_kept=%.2f" % [tuning_error_count, live_error, float(tuning.lighting.sun_energy)])
		var shot_err := await _save_viewport_png(ProjectSettings.globalize_path("res://debug_capture/qa_live_error.png"))
		_st_check("hot_reload_error_toast_capture", shot_err.ok, "path=debug_capture/qa_live_error.png")

		_write_text_abs(tuning_watch_path, JSON.stringify({"lighting": {"sun_energy": 2.0}, "exterior": {"not_a_real_key": 1}}) + "\n")
		await get_tree().create_timer(0.9).timeout
		var ok_unknown: bool = live_error.contains("未知键") and is_equal_approx(float(tuning.lighting.sun_energy), keep_sun)
		_st_check("hot_reload_unknown_key_rejected", ok_unknown, "live_error=%s sun_kept=%.2f" % [live_error, float(tuning.lighting.sun_energy)])

		_write_text_abs(tuning_watch_path, original_text)
		await get_tree().create_timer(0.95).timeout
		var ok_restore: bool = live_error == "" and is_equal_approx(float(tuning.lighting.sun_energy), float(base_tuning.lighting.sun_energy)) and str(tuning.title) == old_title and is_equal_approx(float(tuning.exterior.gym_x), base_gym_x) and memory_note_label.text == str(tuning.notes.exterior_text) and stripe_nodes.size() == int(tuning.exterior.field_stripe_count)
		_st_check("hot_reload_restore", ok_restore, "sun=%.2f gym_x=%.2f title_restored=%s stripes=%d" % [float(tuning.lighting.sun_energy), float(tuning.exterior.gym_x), str(str(tuning.title) == old_title), stripe_nodes.size()])
		# 恢复后回到 P01 起始位，并等 LIVE RELOAD 提示约 2.4s 自动消失，再给 F12 截图一个干净画面
		_set_start_pose("exterior")
		await get_tree().create_timer(2.65).timeout
		_st_check("live_toast_auto_hide", not live_toast_panel.visible, "toast_visible=%s after=2.65s" % str(live_toast_panel.visible))
	else:
		print("SELFTEST_SKIP hot_reload_file_test reason=no_override_tuning")

	# 7) F12 截图 → debug_capture/current.png + toast
	var cur_abs := ProjectSettings.globalize_path(SCREENSHOT_PATH)
	if FileAccess.file_exists(cur_abs):
		DirAccess.remove_absolute(cur_abs)
	await _inject_key(KEY_F12)
	await get_tree().create_timer(1.2).timeout
	var cur_size := 0
	if FileAccess.file_exists(cur_abs):
		var cf := FileAccess.open(cur_abs, FileAccess.READ)
		if cf != null:
			cur_size = cf.get_length()
			cf.close()
	_st_check("f12_screenshot", cur_size > 100000 and toast_panel.visible and toast_label.text.contains("截图已保存"), "path=%s bytes=%d toast=%s" % [cur_abs, cur_size, toast_label.text])

	mouse_captured = false
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	_update_ui_visibility()
	print("SELFTEST_RESULT checks=%d failures=%d pid=%d reload_count=%d error_count=%d" % [selftest_checks, selftest_failures, OS.get_process_id(), tuning_reload_count, tuning_error_count])
	get_tree().quit(0 if selftest_failures == 0 else 1)
