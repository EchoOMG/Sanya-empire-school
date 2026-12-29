extends Node3D
## 三亚中学校园互动原型 · 19号教学楼（v0.2-b19-dev）
## 单脚本运行时：程序化操场 + 体育馆外观/内馆 GLB + 东区19号教学楼 GLB + 第一人称控制/参观位 + live_tuning.json 热加载 + F12 截图。
## 模型来源：models/gym_v0.4 与 models/b19_v0.6 中由本项目自制的概念模型（造型按现场参考与公开资料推定，不是实测/施工模型）。

const Tuning = preload("res://tuning_schema.gd")
const OnlineRoot = preload("res://online_root.gd")
# Web staging: live_tuning.json embedded at build time (see web_tuning_data.gd).
const WebTuningData = preload("res://web_tuning_data.gd")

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
# 世界原点 = 田径场/标准 400m 跑道中心；+X 东，-Z 北，+Z 南（长轴沿 Z 南北）：
#   标准 400m 合成跑道（世界田联口径）：8 道、道宽 1.22m；内沿半径 R_in=36.50m、直道段长 L=84.39m（半直道 42.195m）。
#   第 1 道实跑线距内沿 0.30m：周长 = 2×84.39 + 2π×(36.50+0.30) = 168.78 + 231.221 ≈ 400.00m。
#   外沿半径 R_out = 36.50 + 8×1.22 = 46.26m；外轮廓东西 2×46.26 = 92.52m，南北 84.39 + 2×46.26 = 176.91m。
#   内沿围合内场：x∈[-36.5,36.5]（宽 73m）、z∈[-78.695,78.695]（长 157.39m）；中间铺 68m×105m 标准足球场
#   （中心 (0,0)，x∈[-34,34]、z∈[-52.5,52.5]），四角仍在 R_in=36.5m 内弧内，白线/球门/点球点全部按 68×105 重算。
#   体育馆仍在西侧外略偏南：中心 (-94.4,+13.5)、北端东偏 6.4°（Godot yaw=-6.4°）；
#   蓝色室外篮球场仍在馆北侧/东北侧（3 列×2 排，x∈[-116.2,-73.8]、z∈[-72.5,-17.0]）；入口/碰撞/边界保持。
const TRACK_R_IN := 36.50
const TRACK_LANES := 8
const TRACK_LANE_W := 1.22
const TRACK_R_OUT := 46.26            # = TRACK_R_IN + TRACK_LANES * TRACK_LANE_W
const TRACK_STRAIGHT_LEN := 84.39
const TRACK_HALF_STRAIGHT := 42.195   # = TRACK_STRAIGHT_LEN * 0.5
const TRACK_RUNLINE_OFFSET := 0.30    # 第 1 道实跑线距内沿 0.30m
const TRACK_LINE_WIDTH := 0.10        # 9 条白色边线/分道线，每道边界一条
const TRACK_LINE_COUNT := 9           # 内沿线 + 7 条分道线 + 外沿线（= TRACK_LANES+1）
const PITCH_CENTER_X := 0.0
const PITCH_CENTER_Z := 0.0
const PITCH_WIDTH_X := 68.0           # 标准足球场宽 68m
const PITCH_LENGTH_Z := 105.0         # 标准足球场长 105m（南北）
const PITCH_HALF_W := 34.0
const PITCH_HALF_L := 52.5
const INFIELD_APRON_Y := 0.026        # 内场缓冲草皮（D 区）平面
const BLUE_COURT_COLS := [-109.6, -95.0, -80.4]
const BLUE_COURT_ROWS := [-30.0, -59.5]
const BLUE_COURT_W := 13.2
const BLUE_COURT_L := 26.0
const WORLD_X_MIN := -135.0
const WORLD_X_MAX := 290.0             # 东扩：覆盖 19号教学楼、东侧步道与入口前广场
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

# ---- 19号教学楼（东区，卫星锚点近似复原；非实测）----
# GLB 实测 AABB：X[-6.23,47.97]、Y[-0.18,26.40]、Z[-28.12,28.12]；+X 为 U 形开口方向。
# Godot 绕 Y 负角度把本地 +X 转向世界 +Z（南）：yaw=-11° → 开口朝东偏南约 11°，屏幕朝 +X 面向中庭。
const B19_GLB_PATH := "res://assets/b19_v0.6_event.glb"
const B19_WORLD_CENTER_X := 226.0     # 由卫星 U02 像素相对体育馆估算，误差未实测
const B19_WORLD_CENTER_Z := 7.0
const B19_YAW_DEG := -11.0
const B19_LOCAL_CENTER_X := 20.87     # 用 AABB 几何中心校正原点，使占地中心落在世界估算点
const B19_PLAYER_RADIUS := 0.32
# T 参观位（B19 模型本地坐标）：东侧 U 形开口外约 8.3m、中轴略偏北，面向西翼大屏。
# 参观预设使用 34° 中焦镜头（仅 T 参观期间生效；返回即恢复 live_tuning.player.fov，旧场景默认仍 50°）。
const B19_VISIT_LOCAL := Vector3(55.8, 0.0, -1.2)
const B19_LOOK_LOCAL := Vector3(6.88, 2.9, 0.0)
const B19_PITCH_OFFSET_DEG := 5.15
const B19_TOUR_FOV := 34.0
# 东区步道/前广场（同一 B19 本地坐标）。步道从操场东直道外沿起，沿中庭南侧开间入楼，实体铺地止于基座。
const B19_PROMENADE_X0 := -160.3
const B19_PROMENADE_X1 := -6.45
const B19_PROMENADE_Z := 8.5
const B19_PROMENADE_HALF_W := 1.8
const B19_FORECOURT_X0 := 47.90
const B19_FORECOURT_X1 := 67.0
const B19_FORECOURT_Z0 := -13.5
const B19_FORECOURT_Z1 := 19.0
# 源 GLB 的 7 个 M19_Pave_* 材质在导出时丢失 baseColorFactor（庭院拼砖会变纯白）；
# 这里仅在 Godot 运行时按建模脚本 TILE_COLS 还原底色，不改源文件（程序化木纹仍以平色近似）。
const B19_PAVE_PALETTE := {
	"M19_Pave_BeigeLight": "#ccc4b5",
	"M19_Pave_Beige": "#c1b7a5",
	"M19_Pave_Tan": "#b08f6b",
	"M19_Pave_Camel": "#a08367",
	"M19_Pave_Brown": "#8c6f5b",
	"M19_Pave_DarkBrown": "#5e544e",
	"M19_Pave_GreyBlue": "#717478",
}
# 源 GLB 的 LED 底板只导出了白色 emissiveFactor，红金竖向渐变（Blender 着色器）丢失会整屏发白。
# Godot 端用等价竖向色带恢复自发光底板；上方文字/金线/放射光/深红托条仍用原 GLB 材质。
const B19_LED_SHADER_CODE := """
shader_type spatial;
render_mode cull_disabled;
varying float height_t;
void vertex() {
	height_t = clamp((VERTEX.y - 0.5) / 4.5, 0.0, 1.0);
}
void fragment() {
	vec3 c = vec3(0.259, 0.024, 0.043);
	c = mix(c, vec3(0.620, 0.063, 0.086), clamp((height_t - 0.0) / 0.22, 0.0, 1.0));
	c = mix(c, vec3(0.886, 0.173, 0.106), clamp((height_t - 0.22) / 0.25, 0.0, 1.0));
	c = mix(c, vec3(0.769, 0.102, 0.090), clamp((height_t - 0.47) / 0.21, 0.0, 1.0));
	c = mix(c, vec3(0.502, 0.051, 0.071), clamp((height_t - 0.68) / 0.18, 0.0, 1.0));
	c = mix(c, vec3(0.282, 0.031, 0.055), clamp((height_t - 0.86) / 0.14, 0.0, 1.0));
	vec3 lit = pow(c, vec3(2.2));
	ALBEDO = lit * 0.25;
	ROUGHNESS = 0.24;
	METALLIC = 0.08;
	EMISSION = lit * 1.22;
}
"""
# 原 GLB 的主标题金字发光能量偏高，远距 bloom 会略糊笔画；只在实例材质上收一点亮度（暖白角标/副标已改 Label3D）。
const B19_SCREEN_EMISSION_SCALE := {
	"M19_ScreenEvent_TitleGold": 1.75,
}
# 角标“2026届”和细副标用原 GLB 挤出网格在 49m 外会因 bloom/低像素粘连；隐藏这两片网格，
# 用游戏字体 SystemFont 高分辨率 Label3D 贴在原位重绘（保留原徽章底板、金框、深红托条与原主标题）。
const B19_LED_TEXT_REPLACED := ["B19_WestScreen_LED_EventYearBadge", "B19_WestScreen_LED_EventSubtitle"]
const B19_LED_YEAR_TEXT := "2026届"
const B19_LED_SUBTITLE_TEXT := "三亚中学2026届高三百日冲刺誓师大会"
const B19_LED_YEAR_WIDTH := 1.86
const B19_LED_SUBTITLE_WIDTH := 6.55
const B19_LED_YEAR_POS := Vector3(6.94, 4.20, 0.0)
const B19_LED_SUBTITLE_POS := Vector3(6.94, 2.08, 0.0)

# ---- 程序化昼夜 / 天气循环常量 ----
const SUNRISE_HOUR := 6.25          # 06:15 日出
const SUNSET_HOUR := 18.583333      # 18:35 日落
const MAX_SUN_ELEV_DEG := 70.0
const SUN_AZ_START_DEG := -4.0      # 东偏北少许升起（az: 0=东、90=南、180=西）
const SUN_AZ_END_DEG := 184.0       # 西偏北少许落下
const MOON_AZ_DEG := 200.0
const MOON_ELEV_DEG := 17.0
const MOON_COLOR_HTML := "#a9c4ff"
const CLOCK_STEP_HOURS := 0.25      # [ ] 每次 ±15 分钟
const WETNESS_RATE := 0.6           # 湿润度每秒趋近目标的速度
const ATMO_APPLY_INTERVAL := 0.05   # 环境/灯光/材质约 20Hz 应用；时钟逐帧推进
const HUD_CLOCK_INTERVAL_MS := 250
const RAIN_STREAK_COUNT := 1600
const WET_KEYS := ["field_a", "field_b", "infield_green", "track_red", "line_white", "court_blue", "paving", "paving_seam", "ground"]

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

# ---- 昼夜时钟 / 天气状态 ----
var clock_hour := 16.0
var runtime_override_hour := -1.0
var clock_paused_runtime := false
var wetness := 0.0
var _applied_wetness := -1.0
var atmo: Dictionary = {}
var weather_state: Dictionary = {}
var day_curve: Array = []
var auto_weather_curve: Array = []
var weather_label_ranges: Array = []
var weather_period_ranges: Array = []
var _atmo_accum := 0.0
var _hud_clock_next_ms := 0
var _last_clock_text := ""
var _last_period_text := ""

# ---- CLI ----
var capture_kind := ""
var capture_path_arg := ""
var capture_abs := ""
var tuning_override_arg := ""
var status_out_arg := ""
var status_out_abs := ""
var exit_after := 0.0
var qa_cam_args: Array = []
var qa_fov_arg := 0.0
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
var b19_root: Node3D
var b19_model: Node3D
var b19_site_root: Node3D
var b19_rect_blockers: Array[Rect2] = []
var b19_circle_blockers: Array[Vector3] = []
var b19_pave_fixed := 0
var b19_led_material: ShaderMaterial
var b19_led_patched := false
var b19_screen_emission_overrides: Dictionary = {}
var b19_led_text_replaced := 0
var b19_led_labels: Array[Label3D] = []
var interior_root: Node3D
var interior_model: Node3D
var interior_lights_root: Node3D
var interior_fill_lights: Array = []
var interior_lamp_lights: Array = []
var stripes_root: Node3D
var stripe_nodes: Array = []
var field_marks_root: Node3D
var mats: Dictionary = {}
var mat_base_colors: Dictionary = {}
var mat_base_roughness: Dictionary = {}
var rain_root: Node3D
var rain_mesh: MeshInstance3D
var rain_mat: ShaderMaterial
var cloud_mesh: MeshInstance3D
var cloud_mat: ShaderMaterial
var lamp_root: Node3D
var lamp_lights: Array = []
var lamp_lantern_mat: StandardMaterial3D
var static_colliders: Array = []
var unit_sphere_mesh: SphereMesh
var round_trunk_mesh: CylinderMesh
var palm_trunk_mesh: CylinderMesh
var goal_root: Node3D
var track_lane_line_count := 0
var track_lane_label_count := 0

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
var controls_label: Label
var _b19_return_saved := false
var _b19_return_pos := Vector3.ZERO
var _b19_return_yaw_deg := 0.0
var _b19_return_pitch_deg := 0.0
var _b19_ui_active := false
var _b19_view_fov := 0.0
var mode := "exterior"
var transitioning := false
var mouse_captured := false
var play_locked: bool = true
var notes_open := false
var hud_manual_hidden := false
var near_entrance := false
var _screenshot_busy := false
var _web_capture_grace_until_msec := 0
var online: Node = null
const MobileTouchScript = preload("res://mobile_touch.gd")
const MobileRotateScript = preload("res://mobile_rotate.gd")
var mobile_touch: CanvasLayer = null
var mobile_rotate: CanvasLayer = null
var touch_ui_active: bool = false
var touch_move: Vector2 = Vector2.ZERO
var mobile_ui_ready: bool = false

# ---- 字体 / UI ----
var ui_font: Font
var ui_font_bold: Font
var hud_canvas: CanvasLayer
var hud_root: Control
var title_label: Label
var subtitle_label: Label
var mode_label: Label
var fps_label: Label
var clock_label: Label
var period_label: Label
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
var hud_margin: MarginContainer
var hud_main_col: VBoxContainer
var hud_title_panel: PanelContainer
var hud_right_col: VBoxContainer
var hud_status_panel: PanelContainer
var hud_controls_row: HBoxContainer
var hud_controls_panel: PanelContainer
var start_title_label: Label
var start_hint_label: Label
var start_hint2_label: Label


func _ready() -> void:
	_parse_args()
	auto_mode = capture_kind != ""
	play_locked = not (auto_mode or selftest)
	process_mode = Node.PROCESS_MODE_ALWAYS
	_make_fonts()
	_setup_mobile_touch()
	_init_atmosphere_data()
	_build_environment()
	_build_world()
	_build_ui()
	_init_tuning()
	_setup_player()
	_build_atmosphere_fx()
	_apply_tuning(["*"])
	_set_mode_immediate("exterior")
	_set_start_pose("exterior")
	_setup_timers()
	_start_log()
	if not auto_mode:
		_setup_online()
	mobile_ui_ready = true
	if mobile_touch != null:
		mobile_touch.attach_fonts(ui_font, ui_font_bold)
	if mobile_rotate != null:
		mobile_rotate.attach_fonts(ui_font, ui_font_bold)
	if touch_ui_active:
		_apply_mobile_hud(true)
		if online != null:
			online.ui.set_mobile_mode(true)
			online.gate.set_mobile_mode(true)
	call_deferred("_after_ready")


func _setup_mobile_touch() -> void:
	if auto_mode or DisplayServer.get_name() == "headless":
		return
	# 旋转提示层层级最高（110）；触控层 50 位于门禁 90 / 面板 45 / 开始遮罩 30 之间。
	mobile_rotate = MobileRotateScript.new()
	mobile_rotate.name = "MobileRotateOverlay"
	add_child(mobile_rotate)
	mobile_touch = MobileTouchScript.new()
	mobile_touch.name = "MobileTouchControls"
	mobile_touch.setup(self)
	add_child(mobile_touch)


func _setup_online() -> void:
	if online != null:
		return
	online = OnlineRoot.new()
	online.name = "OnlineRoot"
	add_child(online)
	online.setup(self)
	if touch_ui_active:
		online.ui.set_mobile_mode(true)
		online.gate.set_mobile_mode(true)
	print("ONLINE_READY web=%s has_base=%s" % [str(OS.has_feature("web")), str(online.client.base_url != "")])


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
			"--capture-b19-tour":
				# QA：直接用 T 参观位姿态/34° 参观镜头出图（不触发淡入淡出与 toast）
				if i + 1 < args.size():
					capture_kind = "b19_tour"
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
			"--qa-fov":
				# QA 取景可选镜头视野（仅自动截图，不改 live_tuning / 正常游玩 FOV）
				if i + 1 < args.size():
					qa_fov_arg = float(args[i + 1])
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


func _atmo_summary() -> String:
	if atmo.is_empty():
		return "clock=%.3f hhmm=%s atmo=empty" % [clock_hour, _fmt_hhmm(clock_hour)]
	return "clock=%.3f hhmm=%s period=%s weather=%s rain=%.2f cloud=%.2f overcast=%.2f sun_source=%s light_energy=%.3f sky_top=%s sky_horizon=%s night=%.2f lamp=%.2f wet=%.2f override=%.2f paused=%s" % [
		clock_hour, _fmt_hhmm(clock_hour), str(atmo.get("period", "")), str(atmo.get("weather_label", "")),
		float(atmo.get("rain", 0.0)), float(atmo.get("cloud_cover", 0.0)), float(atmo.get("overcast", 0.0)),
		str(atmo.get("sun_source", "")), float(atmo.get("light_energy", 0.0)),
		(atmo.get("sky_top", Color.BLACK) as Color).to_html(false), (atmo.get("sky_horizon", Color.BLACK) as Color).to_html(false),
		float(atmo.get("night_factor", 0.0)), float(atmo.get("lamp_factor", 0.0)), wetness,
		runtime_override_hour, str(clock_paused_runtime)]


func _start_log() -> void:
	var win_size := Vector2i(0, 0)
	if DisplayServer.get_name() != "headless":
		win_size = get_window().size
	print("SANYA_GAME_START name=%s version=%s engine=%s renderer=%s window=%dx%d display=%s pid=%d" % [
		"三亚中学校园互动原型·19号教学楼", "0.2-b19-dev", str(Engine.get_version_info().get("string", "?")),
		ProjectSettings.get_setting("rendering/renderer/rendering_method", "?"), win_size.x, win_size.y,
		DisplayServer.get_name(), OS.get_process_id()])
	print("LIVE_RELOAD READY path=%s watch=%s interval=%.2fs keys=%d" % [
		ProjectSettings.globalize_path("res://live_tuning.json"), tuning_watch_path, LIVE_INTERVAL_SEC,
		Tuning.to_flat(tuning).size()])
	if startup_tuning_error != "":
		print("LIVE_RELOAD STARTUP_ERROR reason=%s kept_previous=defaults" % startup_tuning_error)
	print("GAME_READY mode=exterior player=(%.2f,%.2f,%.2f) eye=%.2f fov=%.1f" % [
		player_pos.x, player_pos.y, player_pos.z, float(tuning.player.eye_height), float(tuning.player.fov)])
	print("ATMOS_INIT %s" % _atmo_summary())
	_write_status("startup", startup_tuning_error, [])


func _setup_timers() -> void:
	poll_timer = Timer.new()
	poll_timer.name = "LiveTuningPollTimer"
	poll_timer.wait_time = LIVE_INTERVAL_SEC
	poll_timer.one_shot = false
	poll_timer.autostart = not OS.has_feature("web")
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
	if OS.has_feature("web"):
		# Web cannot resolve the desktop SystemFont names; use bundled OFL Noto Sans SC subsets.
		var f_regular: Font = load("res://fonts/NotoSansSC-Game-500.ttf")
		var f_bold: Font = load("res://fonts/NotoSansSC-Game-700.ttf")
		# 手机触控层新增文案含少量原 1076 字子集之外的汉字；仅对缺字补一份本地 Noto Sans SC 子集回退。
		var fb_regular: Font = load("res://fonts/MobileFallback-500.ttf")
		var fb_bold: Font = load("res://fonts/MobileFallback-700.ttf")
		if f_regular != null and fb_regular != null:
			f_regular.fallbacks = [fb_regular]
		if f_bold != null and fb_bold != null:
			f_bold.fallbacks = [fb_bold]
		if f_regular != null:
			ui_font = f_regular
			ui_font_bold = f_bold if f_bold != null else f_regular
			return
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
	if not atmo.is_empty():
		_apply_atmosphere_to_scene(true)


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
# 昼夜 / 天气引擎（程序化 24h 亚热带海滨校园循环）
# =====================================================================

func _dk(t: float, se: float, sc: String, st: String, sh: String, ac: String, ae: float, fd: float, ex: float, ct: String, ca: float, me: float) -> Dictionary:
	return {"t": t, "sun_energy": se, "sun_color": Color.html(sc), "sky_top": Color.html(st), "sky_horizon": Color.html(sh),
		"ambient_color": Color.html(ac), "ambient_energy": ae, "fog_density": fd, "exposure": ex,
		"cloud_tint": Color.html(ct), "cloud_alpha": ca, "moon_energy": me}


func _wk(t: float, cloud: float, overcast: float, rain: float, fog_extra: float, wet_target: float) -> Dictionary:
	return {"t": t, "cloud_cover": cloud, "overcast": overcast, "rain": rain, "fog_extra": fog_extra, "wet_target": wet_target}


func _init_atmosphere_data() -> void:
	# 晴天基准曲线（按小时平滑）：太阳色温/能量、天顶/地平线、环境色/能量、雾、曝光、云色/云透明度、月光能量。
	# 天气（云量/阴天/降雨/额外雾/湿润目标）单独走天气日程，叠加修正光照，便于强制天气预览。
	day_curve = [
		_dk(0.0, 0.0, "#ffb680", "#07132b", "#162b4f", "#5e74b0", 0.38, 0.0009, 0.92, "#2a3a5e", 0.30, 0.34),
		_dk(4.5, 0.0, "#ffb680", "#0b1938", "#24355a", "#6676a8", 0.37, 0.0015, 0.90, "#3a4568", 0.34, 0.28),
		_dk(5.5, 0.0, "#ffb680", "#1c2e5c", "#6d537a", "#8e7e9f", 0.34, 0.0026, 0.86, "#a9849a", 0.45, 0.15),
		_dk(6.0, 0.18, "#ffb07e", "#3d4c85", "#e88a7c", "#b996a3", 0.38, 0.0028, 0.82, "#f0a890", 0.55, 0.0),
		_dk(6.3, 0.40, "#ffc28e", "#5e7fbd", "#ffbd9b", "#c7b3c0", 0.38, 0.0022, 0.80, "#ffd1b5", 0.55, 0.0),
		_dk(6.5, 0.46, "#ffc795", "#5f86c9", "#ffc4a3", "#cbbbc8", 0.37, 0.0018, 0.80, "#ffd4bd", 0.55, 0.0),
		_dk(7.5, 0.66, "#ffe0ba", "#3f85d0", "#e6d8cf", "#d2d3dc", 0.32, 0.0010, 0.78, "#ffe6d6", 0.50, 0.0),
		_dk(9.0, 0.82, "#fff0d8", "#2d7bd0", "#bfe3fa", "#c2d2e8", 0.29, 0.0006, 0.75, "#ffffff", 0.50, 0.0),
		_dk(10.5, 0.94, "#fff3df", "#2a7ad2", "#b9e3fc", "#b8d4ff", 0.27, 0.0005, 0.74, "#ffffff", 0.50, 0.0),
		_dk(12.5, 0.97, "#fff7e8", "#2475cf", "#c2e8fd", "#b8d4ff", 0.27, 0.0005, 0.72, "#ffffff", 0.52, 0.0),
		_dk(14.0, 0.86, "#fff0db", "#2b78cb", "#bfe0f5", "#bccfe8", 0.27, 0.0006, 0.74, "#fbfbfb", 0.55, 0.0),
		_dk(15.5, 0.78, "#ffe9cc", "#2e77c5", "#c4ddec", "#c3d0e3", 0.28, 0.0007, 0.75, "#fff3e4", 0.55, 0.0),
		_dk(16.5, 0.68, "#ffd8a6", "#356fae", "#d6d7d7", "#c9c6cd", 0.30, 0.0008, 0.76, "#ffd7b5", 0.58, 0.0),
		_dk(17.5, 0.52, "#ffb36f", "#3d5f96", "#f0b487", "#cdb1ad", 0.32, 0.0009, 0.78, "#ffb58d", 0.62, 0.0),
		_dk(18.2, 0.34, "#ff925c", "#3c477f", "#ff986c", "#d69c94", 0.38, 0.0010, 0.80, "#ff9d78", 0.68, 0.0),
		_dk(18.6, 0.07, "#ff7a52", "#393b78", "#ff845b", "#df9691", 0.42, 0.0010, 0.80, "#ff9a7d", 0.72, 0.0),
		_dk(18.8, 0.0, "#ff6e55", "#403878", "#ff7b5e", "#db8f9a", 0.43, 0.0011, 0.82, "#ffa085", 0.74, 0.0),
		_dk(19.1, 0.0, "#ff6e55", "#2e3269", "#e9657d", "#ab7ba4", 0.39, 0.0011, 0.84, "#e899a3", 0.66, 0.02),
		_dk(19.5, 0.0, "#ff6e55", "#172552", "#6c4c80", "#7e75a8", 0.35, 0.0011, 0.87, "#8e7fa5", 0.52, 0.10),
		_dk(20.0, 0.0, "#ff6e55", "#0d1a3c", "#2c3b66", "#687ab0", 0.37, 0.0009, 0.90, "#4a5680", 0.40, 0.26),
		_dk(21.5, 0.0, "#ff6e55", "#07132c", "#152a4e", "#5e74b0", 0.38, 0.0009, 0.92, "#2f3f63", 0.32, 0.34),
		_dk(24.0, 0.0, "#ffb680", "#07132b", "#162b4f", "#5e74b0", 0.38, 0.0009, 0.92, "#2a3a5e", 0.30, 0.34),
	]
	# 自动天气日程（线性/平滑插值）：云量、阴天权重、雨强 0..1、额外雾密度、目标湿润度（含雨后慢干/清晨露水）
	auto_weather_curve = [
		_wk(0.0, 0.22, 0.0, 0.0, 0.0004, 0.0), _wk(4.0, 0.24, 0.0, 0.0, 0.0005, 0.0),
		_wk(4.6, 0.34, 0.04, 0.0, 0.0018, 0.06), _wk(5.5, 0.48, 0.08, 0.0, 0.0036, 0.22),
		_wk(6.0, 0.46, 0.06, 0.0, 0.0032, 0.25), _wk(6.5, 0.38, 0.04, 0.0, 0.0027, 0.24),
		_wk(7.1, 0.30, 0.02, 0.0, 0.0019, 0.16), _wk(8.0, 0.24, 0.01, 0.0, 0.0009, 0.05),
		_wk(9.6, 0.18, 0.0, 0.0, 0.0005, 0.0), _wk(11.0, 0.16, 0.0, 0.0, 0.0004, 0.0),
		_wk(12.8, 0.24, 0.02, 0.0, 0.0005, 0.0), _wk(13.6, 0.50, 0.17, 0.0, 0.0007, 0.0),
		_wk(14.0, 0.62, 0.25, 0.0, 0.0008, 0.0), _wk(15.0, 0.72, 0.34, 0.04, 0.0010, 0.02),
		_wk(15.6, 0.82, 0.52, 0.25, 0.0012, 0.15), _wk(16.0, 0.90, 0.70, 0.52, 0.0015, 0.34),
		_wk(16.5, 0.97, 0.86, 0.82, 0.0017, 0.62), _wk(17.0, 1.0, 0.94, 1.0, 0.0018, 0.88),
		_wk(17.4, 1.0, 0.93, 0.94, 0.0018, 0.92), _wk(17.7, 0.95, 0.80, 0.55, 0.0016, 0.90),
		_wk(18.0, 0.86, 0.56, 0.14, 0.0014, 0.86), _wk(18.3, 0.68, 0.30, 0.0, 0.0013, 0.78),
		_wk(18.75, 0.52, 0.14, 0.0, 0.0012, 0.62), _wk(19.2, 0.44, 0.08, 0.0, 0.0011, 0.50),
		_wk(19.6, 0.36, 0.04, 0.0, 0.0012, 0.38), _wk(20.3, 0.28, 0.02, 0.0, 0.0011, 0.22),
		_wk(21.0, 0.22, 0.0, 0.0, 0.0010, 0.08), _wk(21.6, 0.20, 0.0, 0.0, 0.0010, 0.03),
		_wk(22.0, 0.20, 0.0, 0.0, 0.0009, 0.0), _wk(24.0, 0.22, 0.0, 0.0, 0.0004, 0.0),
	]
	weather_label_ranges = [
		[0.0, 4.6, "少云"], [4.6, 7.1, "薄雾转晴"], [7.1, 9.6, "晴到少云"], [9.6, 12.8, "晴间少云"],
		[12.8, 15.2, "多云"], [15.2, 15.9, "多云转阵雨"], [15.9, 17.6, "阵雨"], [17.6, 19.2, "阵雨转多云"],
		[19.2, 19.9, "多云"], [19.9, 22.0, "少云"], [22.0, 24.0, "晴夜"],
	]
	weather_period_ranges = [
		[0.0, 4.5, "深夜"], [4.5, 6.8, "清晨"], [6.8, 10.0, "上午"], [10.0, 13.5, "正午"],
		[13.5, 16.0, "午后"], [16.0, 18.0, "傍晚"], [18.0, 19.5, "黄昏"], [19.5, 22.0, "入夜"], [22.0, 24.0, "深夜"],
	]


func _sample_curve(keys: Array, hour: float) -> Dictionary:
	var h := clampf(hour, 0.0, 24.0)
	for i in range(keys.size() - 1):
		var a: Dictionary = keys[i]
		var b: Dictionary = keys[i + 1]
		if h >= float(a.t) and h <= float(b.t):
			var span: float = maxf(0.00001, float(b.t) - float(a.t))
			var u: float = clampf((h - float(a.t)) / span, 0.0, 1.0)
			u = u * u * (3.0 - 2.0 * u)
			var out := {}
			for key in a.keys():
				if key == "t":
					continue
				var va = a[key]
				var vb = b.get(key, va)
				if va is Color and vb is Color:
					out[key] = (va as Color).lerp(vb as Color, u)
				elif (va is float or va is int) and (vb is float or vb is int):
					out[key] = lerpf(float(va), float(vb), u)
			return out
	return keys[0].duplicate()


func _get_system_hour() -> float:
	var td := Time.get_time_dict_from_system()
	return float(td.hour) + float(td.minute) / 60.0 + float(td.second) / 3600.0


func _wrap_hour(h: float) -> float:
	return fposmod(h, 24.0)


func _track_400m_length() -> float:
	# 第 1 道实跑线（距内沿 0.30m）一圈长度：2×直道段长 + 2π×(R_in+0.30)
	return 2.0 * TRACK_STRAIGHT_LEN + 2.0 * PI * (TRACK_R_IN + TRACK_RUNLINE_OFFSET)


func _fmt_hhmm(h: float) -> String:
	var mins: int = int(floor(_wrap_hour(h) * 60.0 + 0.0001)) % 1440
	return "%02d:%02d" % [int(mins / 60), mins % 60]


func _solar_geometry(hour: float) -> Dictionary:
	var phase: float = (hour - SUNRISE_HOUR) / (SUNSET_HOUR - SUNRISE_HOUR)
	var el: float = MAX_SUN_ELEV_DEG * sin(PI * phase)
	var az: float = SUN_AZ_START_DEG + (SUN_AZ_END_DEG - SUN_AZ_START_DEG) * clampf(phase, 0.0, 1.0)
	return {"elevation_deg": el, "azimuth_deg": az}


func _hour_label_from_ranges(hour: float, ranges: Array) -> String:
	var h := _wrap_hour(hour)
	for r in ranges:
		if h >= float(r[0]) and h < float(r[1]):
			return str(r[2])
	return str(ranges[ranges.size() - 1][2])


func _forced_weather_label(mode: String) -> String:
	match mode:
		"clear": return "晴朗"
		"partly_cloudy": return "多云"
		"overcast": return "阴天"
		"rain": return "阵雨"
		"fog": return "薄雾"
	return "少云"


func _compute_weather(hour: float) -> Dictionary:
	var mode: String = str(tuning.weather.mode)
	var forced: bool = mode != "auto"
	var st := {}
	if forced:
		match mode:
			"clear":
				st = {"cloud_cover": 0.0, "overcast": 0.0, "rain": 0.0, "fog_extra": 0.0001, "wet_target": 0.0}
			"partly_cloudy":
				st = {"cloud_cover": 0.55, "overcast": 0.05, "rain": 0.0, "fog_extra": 0.0003, "wet_target": 0.0}
			"overcast":
				st = {"cloud_cover": 0.95, "overcast": 0.88, "rain": 0.0, "fog_extra": 0.0008, "wet_target": 0.0}
			"rain":
				st = {"cloud_cover": 1.0, "overcast": 0.92, "rain": 0.95, "fog_extra": 0.0025, "wet_target": 0.95}
			"fog":
				st = {"cloud_cover": 0.55, "overcast": 0.20, "rain": 0.0, "fog_extra": 0.0065, "wet_target": 0.20}
			_:
				st = {"cloud_cover": 0.4, "overcast": 0.1, "rain": 0.0, "fog_extra": 0.0003, "wet_target": 0.0}
		st["label"] = _forced_weather_label(mode)
	else:
		st = _sample_curve(auto_weather_curve, hour)
		st["label"] = _hour_label_from_ranges(hour, weather_label_ranges)
	var scale: float = float(tuning.weather.rain_intensity_scale)
	var base_rain: float = float(st.rain)
	var eff_rain: float = clampf(base_rain * scale, 0.0, 1.0)
	var wet_target: float = float(st.wet_target) * clampf(scale, 0.0, 1.0)
	if not bool(tuning.weather.wet_ground):
		wet_target = 0.0
	st["rain_base"] = base_rain
	st["rain"] = eff_rain
	st["wet_target"] = clampf(wet_target, 0.0, 1.0)
	st["forced"] = forced
	st["mode"] = mode
	st["period"] = _hour_label_from_ranges(hour, weather_period_ranges)
	return st


func _compute_atmosphere(hour: float, wstate: Dictionary) -> Dictionary:
	var w_cloud: float = float(wstate.cloud_cover)
	var w_over: float = float(wstate.overcast)
	var w_rain: float = float(wstate.rain)
	var w_fog: float = float(wstate.fog_extra)
	var st := {}
	var night_w := 0.0
	var sun_el := 0.0
	var sun_az := 0.0
	if bool(tuning.time.enabled):
		var k := _sample_curve(day_curve, hour)
		var base_top: Color = k.sky_top
		var base_hor: Color = k.sky_horizon
		var base_amb: Color = k.ambient_color
		var base_amb_e: float = float(k.ambient_energy)
		var base_fog: float = float(k.fog_density)
		var base_exp: float = float(k.exposure)
		var base_cloud_tint: Color = k.cloud_tint
		var base_cloud_a: float = float(k.cloud_alpha)
		var base_sun_e: float = float(k.sun_energy)
		var base_sun_col: Color = k.sun_color
		var base_moon_e: float = float(k.moon_energy)
		var solar := _solar_geometry(hour)
		sun_el = float(solar.elevation_deg)
		sun_az = float(solar.azimuth_deg)
		night_w = clampf(1.0 - smoothstep(-6.0, 4.0, sun_el), 0.0, 1.0)
		# 天气对阳光的削弱；阴雨天提高漫射环境光，避免“黑成不可玩”
		var dim: float = clampf(w_cloud * 0.22 + w_over * 0.55 + w_rain * 0.20, 0.0, 0.96)
		var sun_vis: float = 1.0 - dim
		var final_sun: float = base_sun_e * sun_vis
		if sun_el <= 0.0:
			final_sun = 0.0
		var moon_dim: float = clampf(w_cloud * 0.50 + w_over * 0.40 + w_rain * 0.15, 0.0, 0.90)
		var final_moon: float = base_moon_e * (1.0 - moon_dim)
		var src := "off"
		var light_e := 0.0
		var light_col := base_sun_col
		var light_az := sun_az
		var light_el := sun_el
		if sun_el < -3.0 and base_moon_e > 0.001:
			src = "moon"
			light_e = final_moon
			light_col = Color.html(MOON_COLOR_HTML)
			light_az = MOON_AZ_DEG
			light_el = MOON_ELEV_DEG
		elif final_sun > 0.0005:
			src = "sun"
			light_e = final_sun
		# 天气天空/环境：向阴雨灰蓝目标色混合（夜间目标更暗更蓝）
		var wblend: float = clampf(maxf(0.0, w_cloud - 0.25) * 0.85 + w_over * 0.35 + w_rain * 0.25, 0.0, 1.0)
		var target_top: Color = Color.html("#263a52").lerp(Color.html("#061226"), night_w)
		var target_hor: Color = Color.html("#5e7389").lerp(Color.html("#162a44"), night_w)
		var sky_top := base_top.lerp(target_top, wblend)
		var sky_hor := base_hor.lerp(target_hor, wblend)
		var w_amb: Color = Color.html("#95a8be").lerp(Color.html("#3f5380"), night_w)
		var amb_col := base_amb.lerp(w_amb, wblend * 0.65)
		var amb_e: float = base_amb_e * (1.0 + w_cloud * 0.20 + w_over * 0.16 + w_rain * 0.04)
		var fog: float = base_fog + w_fog + w_over * 0.00020 + w_rain * 0.00060
		var expo: float = base_exp * (1.0 + w_over * 0.02 + w_rain * 0.02)
		var fog_col: Color = sky_hor.lerp(Color.html("#9aacbe").lerp(Color.html("#22344f"), night_w), clampf(w_over * 0.55 + w_rain * 0.45, 0.0, 0.8)).lerp(Color.WHITE, 0.05)
		var cloud_tint: Color = base_cloud_tint.lerp(Color.html("#4a5d73").lerp(Color.html("#1b2840"), night_w), clampf(w_over * 0.80 + w_rain * 0.30, 0.0, 1.0))
		var cloud_a: float = clampf(base_cloud_a + w_over * 0.22 + w_rain * 0.10, 0.0, 0.94)
		var evening_lamp: float = (1.0 - smoothstep(1.0, 10.0, sun_el)) if hour >= 12.0 else 0.0
		var bad_lamp: float = smoothstep(0.42, 0.78, (w_over * 0.45 + w_rain * 0.55) * 0.92)
		var lamp_factor: float = clampf(maxf(maxf(night_w, evening_lamp), bad_lamp), 0.0, 1.0)
		st = {"sky_top": sky_top, "sky_horizon": sky_hor, "ambient_color": amb_col, "ambient_energy": amb_e,
			"fog_density": fog, "fog_color": fog_col, "exposure": expo,
			"cloud_tint": cloud_tint, "cloud_alpha": cloud_a, "cloud_cover": w_cloud,
			"rain": w_rain, "overcast": w_over, "snow": 0.0,
			"light_energy": light_e, "light_color": light_col, "light_azimuth_deg": light_az, "light_elevation_deg": light_el,
			"sun_source": src, "sun_energy": final_sun, "moon_energy": final_moon,
			"night_factor": night_w, "lamp_factor": lamp_factor, "sun_elevation_deg": sun_el, "sun_azimuth_deg": sun_az,
			"active_elevation_deg": light_el, "active_azimuth_deg": light_az}
	else:
		# 关闭自动昼夜：完全回退到静态 lighting 键；天气仍可按日程/强制叠加（强制 clear 时严格等于静态值）
		var lt: Dictionary = tuning.lighting
		var base_top := Color.html(lt.sky_top_color)
		var base_hor := Color.html(lt.sky_horizon_color)
		var base_amb := Color.html("#b8d4ff")
		var base_amb_e: float = float(lt.ambient_energy)
		var base_fog: float = float(lt.fog_density)
		var base_exp: float = float(lt.exposure)
		sun_az = float(lt.sun_azimuth_deg)
		sun_el = float(lt.sun_elevation_deg)
		var dim: float = clampf(w_cloud * 0.22 + w_over * 0.55 + w_rain * 0.20, 0.0, 0.96)
		var light_e: float = float(lt.sun_energy) * (1.0 - dim)
		var wblend: float = clampf(maxf(0.0, w_cloud - 0.25) * 0.85 + w_over * 0.35 + w_rain * 0.25, 0.0, 1.0)
		var sky_top := base_top.lerp(Color.html("#263a52"), wblend)
		var sky_hor := base_hor.lerp(Color.html("#5e7389"), wblend)
		var amb_col := base_amb.lerp(Color.html("#9fb2c8"), wblend * 0.65)
		var amb_e: float = base_amb_e * (1.0 + w_cloud * 0.20 + w_over * 0.25 + w_rain * 0.10)
		var fog: float = base_fog + w_fog + w_over * 0.00025 + w_rain * 0.0009
		var expo: float = base_exp * (1.0 + w_over * 0.08 + w_rain * 0.03)
		var fog_col: Color = sky_hor.lerp(Color.html("#a6b6c8"), clampf(w_over * 0.55 + w_rain * 0.45, 0.0, 0.8)).lerp(Color.WHITE, 0.06)
		var cloud_tint: Color = Color.html("#fff6ea").lerp(Color.html("#5d6f85"), clampf(w_over * 0.80 + w_rain * 0.30, 0.0, 1.0))
		var cloud_a: float = clampf(0.5 + w_over * 0.22 + w_rain * 0.10, 0.0, 0.94)
		var bad_lamp: float = smoothstep(0.42, 0.78, (w_over * 0.45 + w_rain * 0.55) * 0.92)
		st = {"sky_top": sky_top, "sky_horizon": sky_hor, "ambient_color": amb_col, "ambient_energy": amb_e,
			"fog_density": fog, "fog_color": fog_col, "exposure": expo,
			"cloud_tint": cloud_tint, "cloud_alpha": cloud_a, "cloud_cover": w_cloud,
			"rain": w_rain, "overcast": w_over, "snow": 0.0,
			"light_energy": light_e, "light_color": Color.html(lt.sun_color), "light_azimuth_deg": sun_az, "light_elevation_deg": sun_el,
			"sun_source": ("sun" if light_e > 0.0005 else "off"), "sun_energy": light_e, "moon_energy": 0.0,
			"night_factor": 0.0, "lamp_factor": bad_lamp, "sun_elevation_deg": sun_el, "sun_azimuth_deg": sun_az,
			"active_elevation_deg": sun_el, "active_azimuth_deg": sun_az}
	st["period"] = wstate.period
	st["weather_label"] = wstate.label
	st["forced"] = wstate.forced
	st["weather_mode"] = wstate.mode
	st["time_enabled"] = bool(tuning.time.enabled)
	st["hour"] = hour
	return st


func _wet_target_color(base: Color, key: String) -> Color:
	# 湿润后更暗、略偏冷、饱和感更强；草地稍轻、硬地更明显
	if key == "field_a" or key == "field_b" or key == "ground" or key == "infield_green":
		var lum: float = base.get_luminance()
		return Color(base.r * 0.62, base.g * 0.68, base.b * 0.70).lerp(Color(lum * 0.50, lum * 0.66, lum * 0.58), 0.18)
	if key == "track_red":
		return Color(base.r * 0.56, base.g * 0.55, base.b * 0.62)
	if key == "court_blue":
		return Color(base.r * 0.55, base.g * 0.64, base.b * 0.76)
	if key == "line_white":
		return Color(base.r * 0.75, base.g * 0.78, base.b * 0.84)
	return Color(base.r * 0.59, base.g * 0.62, base.b * 0.69)


func _apply_wet_materials() -> void:
	for key in WET_KEYS:
		if not mats.has(key) or not mat_base_colors.has(key):
			continue
		var m: StandardMaterial3D = mats[key]
		var base: Color = mat_base_colors[key]
		var grass: bool = key == "field_a" or key == "field_b" or key == "ground" or key == "infield_green"
		var strength: float = clampf(wetness, 0.0, 1.0) * (0.78 if grass else 0.96)
		m.albedo_color = base.lerp(_wet_target_color(base, key), strength)
		var r0: float = float(mat_base_roughness.get(key, m.roughness))
		var r_wet: float = 0.64 if grass else 0.22
		if key == "line_white":
			r_wet = 0.42
		m.roughness = lerpf(r0, r_wet, clampf(wetness, 0.0, 1.0) * (0.7 if grass else 0.92))


func _refresh_clock_hud(force: bool = false) -> void:
	if clock_label == null or atmo.is_empty():
		return
	var show_clock: bool = bool(tuning.time.show_clock)
	clock_label.visible = show_clock
	period_label.visible = show_clock and not touch_ui_active
	if not show_clock:
		return
	var now := Time.get_ticks_msec()
	if not force and now < _hud_clock_next_ms:
		return
	_hud_clock_next_ms = now + HUD_CLOCK_INTERVAL_MS
	var hhmm := _fmt_hhmm(clock_hour)
	var clock_txt := "%s · %s" % [hhmm, str(atmo.get("weather_label", ""))]
	if clock_txt != _last_clock_text:
		clock_label.text = clock_txt
		_last_clock_text = clock_txt
	var parts: Array = [str(atmo.get("period", ""))]
	if runtime_override_hour >= 0.0:
		parts.append("预览 %s" % hhmm)
	elif bool(tuning.time.sync_system_clock):
		parts.append("跟随系统")
	elif clock_paused_runtime:
		parts.append("已暂停")
	else:
		parts.append("自动")
	if bool(atmo.get("forced", false)):
		parts.append("强制天气")
	var rain_now: float = float(atmo.get("rain", 0.0))
	if rain_now > 0.02:
		parts.append("雨强 %d%%" % int(round(rain_now * 100.0)))
	parts.append("[ ] 调时")
	var period_txt := " · ".join(PackedStringArray(parts))
	if period_txt != _last_period_text:
		period_label.text = period_txt
		_last_period_text = period_txt


func _update_atmosphere(delta: float, force: bool = false) -> void:
	if tuning.is_empty() or env == null:
		return
	var tm: Dictionary = tuning.time
	if runtime_override_hour >= 0.0:
		clock_hour = _wrap_hour(runtime_override_hour)
	elif bool(tm.sync_system_clock):
		clock_hour = _get_system_hour()
	elif not clock_paused_runtime and delta > 0.0:
		var day_len: float = maxf(1.0, float(tm.day_length_seconds))
		clock_hour = _wrap_hour(clock_hour + delta * (24.0 / day_len))
	var wstate := _compute_weather(clock_hour)
	weather_state = wstate
	var st := _compute_atmosphere(clock_hour, wstate)
	if delta > 0.0:
		wetness = move_toward(wetness, float(wstate.wet_target), WETNESS_RATE * delta)
	st["wetness"] = wetness
	atmo = st
	_atmo_accum += delta
	if force or _atmo_accum >= ATMO_APPLY_INTERVAL:
		_atmo_accum = 0.0
		_apply_atmosphere_to_scene(force)
	if force or Time.get_ticks_msec() >= _hud_clock_next_ms:
		_refresh_clock_hud(force)


func _clock_pause_toggle() -> void:
	if auto_mode:
		return
	clock_paused_runtime = not clock_paused_runtime
	_update_atmosphere(0.0, true)
	_refresh_clock_hud(true)
	_show_toast("时间已暂停 · 按 P 继续" if clock_paused_runtime else "时间继续流动", false)
	print("CLOCK_PAUSE paused=%s hour=%.3f" % [str(clock_paused_runtime), clock_hour])


func _clock_step_hours(step: float) -> void:
	if auto_mode:
		return
	if runtime_override_hour >= 0.0:
		runtime_override_hour = _wrap_hour(runtime_override_hour + step)
		clock_hour = runtime_override_hour
	else:
		clock_hour = _wrap_hour(clock_hour + step)
		if bool(tuning.time.sync_system_clock):
			# 跟随系统时钟时手动调时进入预览锁定，避免下一帧又被系统时间拉回去
			runtime_override_hour = clock_hour
	_update_atmosphere(0.0, true)
	_refresh_clock_hud(true)
	_show_toast("时间 → %s" % _fmt_hhmm(clock_hour), false)
	print("CLOCK_STEP hour=%.3f hhmm=%s override=%.2f paused=%s" % [clock_hour, _fmt_hhmm(clock_hour), runtime_override_hour, str(clock_paused_runtime)])


func _build_atmosphere_fx() -> void:
	_build_cloud_fx()
	_build_rain_fx()
	_build_lamps_fx()


func _build_cloud_fx() -> void:
	# 云层：10 簇柔和 billboard 云团（每簇 9 个椭圆软片），覆盖度控制哪些簇出现，整体在室外环境内、随天气染色。
	var sh := Shader.new()
	sh.code = """
shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled, skip_vertex_transform;

uniform vec4 cloud_color : source_color = vec4(1.0, 1.0, 1.0, 1.0);
uniform float cloud_alpha = 0.5;
uniform float cloud_cover = 0.3;
varying float v_seed;
varying vec2 v_uv;
varying float v_shade;

void vertex() {
    v_uv = UV;
    v_seed = UV2.x;
    v_shade = COLOR.r;
    float puff_size = UV2.y;
    vec3 center_world = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
    vec3 cam_right = INV_VIEW_MATRIX[0].xyz;
    vec3 cam_up = INV_VIEW_MATRIX[1].xyz;
    vec3 wp = center_world + cam_right * ((UV.x - 0.5) * puff_size) + cam_up * ((UV.y - 0.5) * puff_size * 0.52);
    VERTEX = (VIEW_MATRIX * vec4(wp, 1.0)).xyz;
}

void fragment() {
    vec2 p = v_uv * 2.0 - 1.0;
    float d = length(p);
    float soft = 1.0 - smoothstep(0.12, 1.0, d);
    soft = soft * soft;
    float gate = 1.0 - smoothstep(cloud_cover - 0.015, cloud_cover + 0.025, v_seed);
    float a = soft * cloud_alpha * gate;
    ALBEDO = cloud_color.rgb * v_shade;
    ALPHA = clamp(a, 0.0, 1.0);
}
"""
	cloud_mat = ShaderMaterial.new()
	cloud_mat.shader = sh
	cloud_mat.set_shader_parameter("cloud_color", Color(1, 1, 1, 1))
	cloud_mat.set_shader_parameter("cloud_alpha", 0.5)
	cloud_mat.set_shader_parameter("cloud_cover", 0.3)

	var rng := RandomNumberGenerator.new()
	rng.seed = 7744123
	var verts := PackedVector3Array()
	var uvs := PackedVector2Array()
	var uv2s := PackedVector2Array()
	var cols := PackedColorArray()
	var idxs := PackedInt32Array()
	# [方位角°, 距校园中心半径m, 云底高度m, 簇宽m, 出现阈值种子]；低种子簇安排在起始机位视野内
	var clusters := [
		[162.0, 340.0, 114.0, 150.0, 0.10],
		[190.0, 310.0, 108.0, 132.0, 0.16],
		[128.0, 380.0, 150.0, 140.0, 0.28],
		[222.0, 360.0, 142.0, 150.0, 0.36],
		[88.0, 390.0, 160.0, 145.0, 0.45],
		[260.0, 400.0, 150.0, 140.0, 0.54],
		[45.0, 360.0, 150.0, 140.0, 0.63],
		[305.0, 370.0, 152.0, 150.0, 0.72],
		[5.0, 350.0, 148.0, 140.0, 0.82],
		[340.0, 410.0, 160.0, 150.0, 0.92],
	]
	var center_x := -30.0
	var center_z := 0.0
	for c in clusters:
		var az: float = deg_to_rad(float(c[0]))
		var rad: float = float(c[1])
		var base_h: float = float(c[2])
		var width: float = float(c[3])
		var seed_v: float = float(c[4])
		var cx: float = center_x + cos(az) * rad
		var cz: float = center_z + sin(az) * rad
		var tx: float = -sin(az)
		var tz: float = cos(az)
		for j in range(9):
			var f: float = float(j) / 8.0 - 0.5
			var off_x: float = f * width * 1.55 + rng.randf_range(-10.0, 10.0)
			var off_z: float = rng.randf_range(-width * 0.22, width * 0.22)
			var off_y: float = (0.30 * cos(f * PI) - 0.28) * base_h * 0.42 + rng.randf_range(-0.15, 0.15) * base_h * 0.42
			var puff_size: float = rng.randf_range(0.44, 0.74) * width * (1.0 - absf(f) * 0.40)
			var shade: float = rng.randf_range(0.84, 1.02) * (0.93 + 0.07 * clampf((off_y / base_h) + 0.35, 0.0, 1.0))
			var center := Vector3(cx + tx * off_x + cos(az) * off_z, base_h + off_y, cz + tz * off_x + sin(az) * off_z)
			var base_i: int = verts.size()
			var quad_uv := [Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1)]
			for uv in quad_uv:
				verts.append(center)
				uvs.append(uv)
				uv2s.append(Vector2(seed_v, puff_size))
				cols.append(Color(shade, shade, shade, 1.0))
			for k in [0, 1, 2, 0, 2, 3]:
				idxs.append(base_i + k)
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_TEX_UV2] = uv2s
	arrays[Mesh.ARRAY_COLOR] = cols
	arrays[Mesh.ARRAY_INDEX] = idxs
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	cloud_mesh = MeshInstance3D.new()
	cloud_mesh.name = "WeatherCloudLayer"
	cloud_mesh.mesh = mesh
	cloud_mesh.material_override = cloud_mat
	cloud_mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	cloud_mesh.custom_aabb = AABB(Vector3(-650.0, -80.0, -650.0), Vector3(1300.0, 600.0, 1300.0))
	cloud_mesh.visible = false
	exterior_root.add_child(cloud_mesh)


func _build_rain_fx() -> void:
	# 雨丝：单 Mesh 1600 条 camera-facing 细长雨线，顶点着色器内做下落循环；随玩家水平位置移动，不进内馆。
	var sh := Shader.new()
	sh.code = """
shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled, skip_vertex_transform;

uniform float rain_amount = 0.8;
uniform float rain_opacity = 0.0;
uniform vec4 rain_color : source_color = vec4(0.82, 0.90, 0.98, 1.0);
uniform vec3 camera_world_pos = vec3(0.0, 1.7, 0.0);
uniform float volume_height = 18.0;
uniform float base_speed = 21.0;
uniform float base_length = 0.86;
uniform float base_width = 0.021;
uniform vec2 wind = vec2(0.9, 0.25);
varying float v_alpha;
varying float v_uvx;
varying float v_uvy;

void vertex() {
    float phase = UV2.x;
    float speed_var = UV2.y;
    float len_var = COLOR.r;
    float alpha_var = COLOR.g;
    v_uvx = UV.x;
    v_uvy = UV.y;
    float speed = base_speed * speed_var;
    float cycle = volume_height + 4.0;
    vec3 center = VERTEX;
    float fallen = mod(phase * cycle + TIME * speed, cycle);
    center.y = volume_height - fallen;
    center.x += sin(TIME * 0.7 + phase * 31.0) * 0.18;
    vec3 wc = (MODEL_MATRIX * vec4(center, 1.0)).xyz;
    vec3 fall_dir = normalize(vec3(wind.x, -1.0, wind.y));
    vec3 to_cam = normalize(camera_world_pos - wc);
    vec3 side = normalize(cross(fall_dir, to_cam));
    float width = base_width * (0.72 + 0.58 * alpha_var);
    float streak_len = base_length * len_var;
    vec3 wp = wc + side * (UV.x - 0.5) * width + fall_dir * (UV.y - 0.5) * streak_len;
    VERTEX = (VIEW_MATRIX * vec4(wp, 1.0)).xyz;
    float active = step(phase, clamp(rain_amount * 1.12, 0.0, 1.0));
    float cam_dist = length(camera_world_pos - wc);
    float near_fade = smoothstep(1.8, 5.5, cam_dist);
    float far_fade = 1.0 - smoothstep(38.0, 52.0, cam_dist);
    v_alpha = alpha_var * active * near_fade * far_fade;
}

void fragment() {
    float edge = 1.0 - pow(abs(v_uvx * 2.0 - 1.0), 2.0);
    float ends = smoothstep(0.0, 0.14, v_uvy) * (1.0 - smoothstep(0.84, 1.0, v_uvy));
    float a = v_alpha * edge * mix(0.35, 1.0, ends) * rain_opacity * 0.80;
    ALBEDO = rain_color.rgb;
    ALPHA = clamp(a, 0.0, 1.0);
}
"""
	rain_mat = ShaderMaterial.new()
	rain_mat.shader = sh
	rain_mat.render_priority = 4
	rain_mat.set_shader_parameter("rain_amount", 0.0)
	rain_mat.set_shader_parameter("rain_opacity", 0.0)

	var rng := RandomNumberGenerator.new()
	rng.seed = 20261226
	var verts := PackedVector3Array()
	var uvs := PackedVector2Array()
	var uv2s := PackedVector2Array()
	var cols := PackedColorArray()
	var idxs := PackedInt32Array()
	for i in range(RAIN_STREAK_COUNT):
		var center := Vector3(rng.randf_range(-24.0, 24.0), 0.0, rng.randf_range(-24.0, 24.0))
		var phase: float = rng.randf()
		var speed_var: float = rng.randf_range(0.80, 1.22)
		var len_var: float = rng.randf_range(0.70, 1.38)
		var alpha_var: float = rng.randf_range(0.55, 1.0)
		var base_i: int = verts.size()
		var quad_uv := [Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1)]
		for uv in quad_uv:
			verts.append(center)
			uvs.append(uv)
			uv2s.append(Vector2(phase, speed_var))
			cols.append(Color(len_var, alpha_var, 0.0, 1.0))
		for k in [0, 1, 2, 0, 2, 3]:
			idxs.append(base_i + k)
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_TEX_UV2] = uv2s
	arrays[Mesh.ARRAY_COLOR] = cols
	arrays[Mesh.ARRAY_INDEX] = idxs
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	rain_root = Node3D.new()
	rain_root.name = "RainVolumeRoot"
	exterior_root.add_child(rain_root)
	rain_mesh = MeshInstance3D.new()
	rain_mesh.name = "RainStreaks"
	rain_mesh.mesh = mesh
	rain_mesh.material_override = rain_mat
	rain_mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	rain_mesh.custom_aabb = AABB(Vector3(-32.0, -6.0, -32.0), Vector3(64.0, 34.0, 64.0))
	rain_mesh.visible = false
	rain_root.add_child(rain_mesh)


func _build_lamps_fx() -> void:
	# 6 盏暖色校园路灯：灯杆/灯罩常显，发光与 OmniLight 随夜/阴雨权重自动亮起。
	lamp_root = Node3D.new()
	lamp_root.name = "CampusLamps"
	exterior_root.add_child(lamp_root)
	lamp_lights.clear()
	lamp_lantern_mat = _make_material("路灯灯罩_夜暖光", "#d8c6a6", 0.38, 0.0)
	lamp_lantern_mat.emission_enabled = true
	lamp_lantern_mat.emission = Color.html("#ffb45e")
	lamp_lantern_mat.emission_energy_multiplier = 0.0
	var pole_mat := _make_material("路灯杆_深灰金属", "#343b43", 0.55, 0.55)
	var cap_mat := _make_material("路灯灯帽", "#262c33", 0.5, 0.4)
	var pole_mesh := CylinderMesh.new()
	pole_mesh.top_radius = 0.055
	pole_mesh.bottom_radius = 0.085
	pole_mesh.height = 3.55
	pole_mesh.radial_segments = 10
	pole_mesh.rings = 2
	var base_mesh := CylinderMesh.new()
	base_mesh.top_radius = 0.12
	base_mesh.bottom_radius = 0.18
	base_mesh.height = 0.30
	base_mesh.radial_segments = 10
	base_mesh.rings = 1
	var globe_mesh := SphereMesh.new()
	globe_mesh.radius = 0.24
	globe_mesh.height = 0.48
	globe_mesh.radial_segments = 14
	globe_mesh.rings = 8
	var cap_mesh := CylinderMesh.new()
	cap_mesh.top_radius = 0.04
	cap_mesh.bottom_radius = 0.27
	cap_mesh.height = 0.14
	cap_mesh.radial_segments = 12
	cap_mesh.rings = 1
	var lamp_positions := [
		Vector3(-70.3, 0.0, 17.9), Vector3(-69.3, 0.0, 9.55),
		Vector3(-63.3, 0.0, 19.3), Vector3(-62.3, 0.0, 9.7),
		Vector3(-69.5, 0.0, -22.0), Vector3(-69.0, 0.0, -52.0),
	]
	for pos in lamp_positions:
		var root := Node3D.new()
		root.name = "PathLamp"
		root.position = pos
		lamp_root.add_child(root)
		var base := MeshInstance3D.new(); base.mesh = base_mesh; base.material_override = pole_mat; base.position = Vector3(0, 0.15, 0); root.add_child(base)
		var pole := MeshInstance3D.new(); pole.mesh = pole_mesh; pole.material_override = pole_mat; pole.position = Vector3(0, 1.95, 0); root.add_child(pole)
		var globe := MeshInstance3D.new(); globe.mesh = globe_mesh; globe.material_override = lamp_lantern_mat; globe.position = Vector3(0, 3.76, 0); globe.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF; root.add_child(globe)
		var cap := MeshInstance3D.new(); cap.mesh = cap_mesh; cap.material_override = cap_mat; cap.position = Vector3(0, 4.04, 0); root.add_child(cap)
		var l := OmniLight3D.new()
		l.name = "LampLight"
		l.position = Vector3(0, 3.55, 0)
		l.omni_range = 13.0
		l.omni_attenuation = 1.25
		l.light_color = Color.html("#ffbf75")
		l.light_energy = 0.0
		l.light_specular = 0.25
		l.shadow_enabled = false
		l.visible = false
		root.add_child(l)
		lamp_lights.append(l)
		static_colliders.append(Vector3(float(pos.x), float(pos.z), 0.30))


func _apply_atmosphere_to_scene(force: bool = false) -> void:
	if atmo.is_empty() or env == null:
		return
	if force or absf(wetness - _applied_wetness) > 0.002:
		_applied_wetness = wetness
		_apply_wet_materials()
	var st := atmo
	if mode == "exterior":
		env.background_mode = Environment.BG_SKY
		env.sky = sky
		env.background_color = st.sky_horizon
		env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
		env.ambient_light_color = st.ambient_color
		env.ambient_light_energy = st.ambient_energy
		env.reflected_light_source = Environment.REFLECTION_SOURCE_SKY
		env.tonemap_exposure = clampf(float(st.exposure), 0.35, 1.6)
		env.fog_enabled = true
		env.fog_density = clampf(float(st.fog_density), 0.0, 0.03)
		env.fog_light_color = st.fog_color
		env.fog_light_energy = 0.8
		env.fog_sky_affect = clampf(0.05 + float(st.rain) * 0.20 + float(st.overcast) * 0.08, 0.05, 0.45)
		env.glow_intensity = 0.25
		env.glow_bloom = 0.03
		sky_mat.sky_top_color = st.sky_top
		sky_mat.sky_horizon_color = st.sky_horizon
		sky_mat.sky_curve = 0.11
		sky_mat.sky_energy_multiplier = 1.0
		sky_mat.ground_horizon_color = st.sky_horizon
		var gcol := Color.html(str(tuning.exterior.ground_green))
		sky_mat.ground_bottom_color = gcol.lerp(st.sky_horizon, 0.28)
		sky_mat.ground_curve = 0.08
		sky_mat.ground_energy_multiplier = 1.0
		sky_mat.sun_angle_max = 16.0
		sky_mat.sun_curve = 0.1
		var az: float = deg_to_rad(float(st.light_azimuth_deg))
		var el: float = deg_to_rad(float(st.light_elevation_deg))
		var to_light := Vector3(cos(el) * cos(az), sin(el), cos(el) * sin(az)).normalized()
		sun.look_at_from_position(to_light * 100.0, Vector3.ZERO, Vector3.UP)
		sun.light_energy = float(st.light_energy)
		sun.light_color = st.light_color
		# 云层
		cloud_mat.set_shader_parameter("cloud_color", Color(st.cloud_tint.r, st.cloud_tint.g, st.cloud_tint.b, 1.0))
		cloud_mat.set_shader_parameter("cloud_alpha", float(st.cloud_alpha))
		cloud_mat.set_shader_parameter("cloud_cover", float(st.cloud_cover))
		cloud_mesh.visible = float(st.cloud_cover) > 0.01 and float(st.cloud_alpha) > 0.01
		# 雨丝（跟随玩家水平位置，不旋转，始终世界竖直下落）
		rain_root.position = Vector3(camera.global_position.x, 0.0, camera.global_position.z)
		rain_mat.set_shader_parameter("camera_world_pos", camera.global_position)
		rain_mat.set_shader_parameter("rain_amount", clampf(float(st.rain), 0.0, 1.0))
		rain_mat.set_shader_parameter("rain_opacity", clampf(float(st.rain) * 1.15, 0.0, 1.0))
		rain_mesh.visible = float(st.rain) > 0.012
		# 路灯 / 远景窗灯
		var lf: float = clampf(float(st.lamp_factor), 0.0, 1.0)
		lamp_lantern_mat.emission_energy_multiplier = lf * 4.2
		lamp_lantern_mat.albedo_color = Color.html("#d8c6a6").lerp(Color.html("#ffe0a6"), lf)
		for l in lamp_lights:
			(l as OmniLight3D).light_energy = lf * 2.6
			(l as OmniLight3D).visible = lf > 0.012
		var win_mat: StandardMaterial3D = mats["bldg_window"]
		win_mat.emission_energy_multiplier = lf * 0.95
	else:
		# 内馆：主灯保持明亮；环境补光随外景夜晚/阴雨略微偏冷、最多减 10%，不会变黑。
		env.background_mode = Environment.BG_COLOR
		env.sky = null
		env.background_color = Color(0.035, 0.04, 0.05)
		env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
		var night_w: float = clampf(float(st.night_factor), 0.0, 1.0)
		var fill_col := Color.html(str(tuning.interior_lighting.fill_color))
		var cool_fill := Color(0.66, 0.77, 1.0)
		var tint_amt: float = clampf(night_w * 0.24 + float(st.overcast) * 0.05, 0.0, 0.30)
		env.ambient_light_color = fill_col.lerp(cool_fill, tint_amt)
		env.ambient_light_energy = float(tuning.interior_lighting.ambient_energy) * (1.0 - 0.10 * night_w)
		env.reflected_light_source = Environment.REFLECTION_SOURCE_DISABLED
		env.tonemap_exposure = clampf(float(tuning.interior_lighting.tone_exposure), 0.4, 1.5)
		env.fog_enabled = false
		env.fog_density = 0.0
		env.glow_intensity = 0.45
		env.glow_bloom = 0.08
		cloud_mesh.visible = false
		rain_mesh.visible = false
		for l in lamp_lights:
			(l as OmniLight3D).visible = false
		var win_mat2: StandardMaterial3D = mats["bldg_window"]
		win_mat2.emission_energy_multiplier = 0.0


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
	_build_b19()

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
	mats["infield_green"] = _make_material("内场草皮_缓冲绿", "#478d49", 0.94, 0.0, true)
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
	mat_base_roughness.clear()
	for key in WET_KEYS:
		if mats.has(key):
			mat_base_roughness[key] = (mats[key] as StandardMaterial3D).roughness
	# 远景楼窗：白天普通玻璃，夜间可带暖色自发光（由天气/昼夜引擎调 emission_energy_multiplier）
	var win_mat: StandardMaterial3D = mats["bldg_window"]
	win_mat.emission_enabled = true
	win_mat.emission = Color.html("#ffd18a")
	win_mat.emission_energy_multiplier = 0.0


func _build_site() -> void:
	static_colliders.clear()
	# 1) 校园草地基底：西界不变；东扩草坪覆盖 19号楼及东区前广场（可走边界 x≤290），四周留出远景。
	var ground := MeshInstance3D.new()
	var plane := PlaneMesh.new()
	plane.size = Vector2(590.0, 460.0)
	ground.mesh = plane
	ground.material_override = mats["ground"]
	ground.position = Vector3(35.0, -0.02, 0.0)
	ground.name = "CampusGround"
	ground.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	site_root.add_child(ground)

	# 2) 体育馆前广场/集散铺装：西起馆西侧，东延到标准 400m 跑道西外沿之外（东缘 -48.5，跑道外沿最西 -46.26，留 2.24m 草坪）
	#    z 从 -16 到 47：北缘让开北侧蓝色篮球场（最南排到 z=-17），避免共面/打架。
	_add_box(site_root, Vector3(79.5, 0.10, 63.0), Vector3(-88.25, -0.05, 15.5), mats["paving"], "Plaza", false)
	for z in [-8.0, 0.0, 8.0, 16.0, 24.0, 32.0, 40.0]:
		_add_box(site_root, Vector3(79.5, 0.014, 0.12), Vector3(-88.25, 0.012, z), mats["paving_seam"], "PlazaSeamZ", false)
	for x in [-120.0, -112.0, -104.0, -96.0, -88.0, -80.0, -72.0, -64.0, -56.0]:
		_add_box(site_root, Vector3(0.12, 0.014, 63.0), Vector3(x, 0.012, 15.5), mats["paving_seam"], "PlazaSeamX", false)

	# 3) 标准 400m·8 道田径跑道主体 + 9 条白色线 + 分道数字
	_build_track()

	# 4) 内场缓冲草皮（贴合内沿围合形状，不压跑道；上面再放 68×105m 条纹足球场）
	_build_infield_apron()

	# 5) 草皮条纹容器（由 apply_tuning 按 field_stripe_count 原地重建；只铺 68×105m 足球场）
	stripes_root = Node3D.new()
	stripes_root.name = "FieldStripes"
	site_root.add_child(stripes_root)

	# 6) 足球场白线（68×105m 标准足球场，南北长轴，居中）
	_build_field_markings()

	# 6) 体育馆北侧/东北侧室外蓝色篮球场（3 列 × 2 排）
	_build_blue_courts()

	# 7) 球门 + 树 + 远景楼群
	_build_goals()
	_build_trees()
	_build_buildings()


func _b19_transform() -> Transform3D:
	var basis := Basis(Vector3.UP, deg_to_rad(B19_YAW_DEG))
	var center := Vector3(B19_WORLD_CENTER_X, 0.0, B19_WORLD_CENTER_Z)
	return Transform3D(basis, center - basis * Vector3(B19_LOCAL_CENTER_X, 0.0, 0.0))


func _build_b19() -> void:
	b19_pave_fixed = 0
	b19_led_material = null
	b19_led_patched = false
	b19_screen_emission_overrides.clear()
	b19_led_text_replaced = 0
	b19_led_labels.clear()
	b19_rect_blockers.clear()
	b19_circle_blockers.clear()
	b19_root = Node3D.new()
	b19_root.name = "B19Root"
	b19_root.set_meta("placement", "卫星锚点近似复原，非实测")
	exterior_root.add_child(b19_root)
	b19_root.transform = _b19_transform()
	var packed: PackedScene = load(B19_GLB_PATH) as PackedScene
	if packed == null:
		push_error("19号教学楼 GLB 加载失败: %s" % B19_GLB_PATH)
		return
	b19_model = packed.instantiate() as Node3D
	b19_model.name = "B19_Teaching_Building_v0_6_Event"
	b19_root.add_child(b19_model)
	_apply_b19_materials(b19_model)
	_build_b19_led_labels()
	_build_b19_east_ground()
	_build_b19_collision()
	# 已获公开授权的 19 号楼课件屏：独立图层挂在 B19Root，沿用 LED 原位；不改碰撞、不接管按键。
	var b19_ppt_screen: Node3D = load("res://b19_screen_video.gd").new()
	b19_ppt_screen.name = "B19PptScreen"
	b19_root.add_child(b19_ppt_screen)
	print("B19_READY asset=%s origin=(%.3f,%.3f) yaw_deg=%.1f center=(%.2f,%.2f) pave_materials_fixed=%d led_gradient=%s led_text_redrawn=%d labels=%d" % [
		B19_GLB_PATH, b19_root.position.x, b19_root.position.z, B19_YAW_DEG,
		(b19_root.transform * Vector3(B19_LOCAL_CENTER_X, 0.0, 0.0)).x,
		(b19_root.transform * Vector3(B19_LOCAL_CENTER_X, 0.0, 0.0)).z, b19_pave_fixed, str(b19_led_patched), b19_led_text_replaced, b19_led_labels.size()])


func _apply_b19_materials(node: Node) -> void:
	if node is MeshInstance3D:
		var mi := node as MeshInstance3D
		if String(mi.name) in B19_LED_TEXT_REPLACED:
			mi.visible = false
			b19_led_text_replaced += 1
			return
		if mi.mesh != null:
			for s in range(mi.mesh.get_surface_count()):
				var mat := mi.get_active_material(s) as StandardMaterial3D
				if mat == null:
					continue
				var key := String(mat.resource_name)
				if B19_PAVE_PALETTE.has(key):
					# duplicate 只改本实例，保留导入的其余建筑材质与发光/双面设置。
					var restored := mat.duplicate() as StandardMaterial3D
					restored.albedo_color = Color.html(str(B19_PAVE_PALETTE[key]))
					restored.roughness = 0.74
					restored.metallic = 0.0
					mi.set_surface_override_material(s, restored)
					b19_pave_fixed += 1
				elif key == "M19_Screen_Event_RedGold":
					if b19_led_material == null:
						var led_shader := Shader.new()
						led_shader.code = B19_LED_SHADER_CODE
						b19_led_material = ShaderMaterial.new()
						b19_led_material.shader = led_shader
					mi.set_surface_override_material(s, b19_led_material)
					b19_led_patched = true
				elif B19_SCREEN_EMISSION_SCALE.has(key):
					if not b19_screen_emission_overrides.has(key):
						var tuned := mat.duplicate() as StandardMaterial3D
						tuned.emission_energy_multiplier = float(B19_SCREEN_EMISSION_SCALE[key])
						b19_screen_emission_overrides[key] = tuned
					mi.set_surface_override_material(s, b19_screen_emission_overrides[key] as Material)
	for child in node.get_children():
		_apply_b19_materials(child)


func _make_b19_screen_label(text: String, local_pos: Vector3, target_width: float, color: Color, node_name: String) -> Label3D:
	var lbl := Label3D.new()
	lbl.name = node_name
	var raster_px := 128
	var measured: float = ui_font_bold.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, raster_px).x
	lbl.text = text
	lbl.font = ui_font_bold
	lbl.font_size = raster_px
	lbl.pixel_size = target_width / maxf(measured, 1.0)
	lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	lbl.modulate = color
	lbl.outline_size = 0
	lbl.shaded = false
	lbl.double_sided = false
	lbl.position = local_pos
	lbl.rotation_degrees = Vector3(0.0, 90.0, 0.0)
	b19_root.add_child(lbl)
	b19_led_labels.append(lbl)
	return lbl


func _build_b19_led_labels() -> void:
	var year := _make_b19_screen_label(B19_LED_YEAR_TEXT, B19_LED_YEAR_POS, B19_LED_YEAR_WIDTH, Color("#fff5da"), "B19_LED_YearBadgeText")
	var subtitle := _make_b19_screen_label(B19_LED_SUBTITLE_TEXT, B19_LED_SUBTITLE_POS, B19_LED_SUBTITLE_WIDTH, Color("#fff3d4"), "B19_LED_SubtitleText")
	print("B19_LED_LABELS year='%s' width=%.2f px_size=%.6f subtitle='%s' width=%.2f px_size=%.6f" % [
		year.text, B19_LED_YEAR_WIDTH, year.pixel_size, subtitle.text, B19_LED_SUBTITLE_WIDTH, subtitle.pixel_size])


func _build_b19_east_ground() -> void:
	# 东区地基：沿用现有操场的暖灰铺装与分缝材质；不新增远景楼/水面，保留大草坪自然过渡。
	b19_site_root = Node3D.new()
	b19_site_root.name = "B19EastGround"
	site_root.add_child(b19_site_root)
	b19_site_root.transform = b19_root.transform
	var seam: Material = mats["paving_seam"]
	var walk_w := B19_PROMENADE_HALF_W * 2.0
	var walk_len := B19_PROMENADE_X1 - B19_PROMENADE_X0
	var walk_cx := (B19_PROMENADE_X0 + B19_PROMENADE_X1) * 0.5
	_add_box(b19_site_root, Vector3(walk_len, 0.070, walk_w), Vector3(walk_cx, -0.012, B19_PROMENADE_Z), mats["paving"], "B19ApproachWalk", false)
	for side in [-1.0, 1.0]:
		_add_box(b19_site_root, Vector3(walk_len, 0.012, 0.10), Vector3(walk_cx, 0.025, B19_PROMENADE_Z + float(side) * (B19_PROMENADE_HALF_W - 0.10)), seam, "B19WalkBorder", false)
	var joint_x := B19_PROMENADE_X0 + 6.0
	while joint_x < B19_PROMENADE_X1 - 0.3:
		_add_box(b19_site_root, Vector3(0.08, 0.012, walk_w - 0.24), Vector3(joint_x, 0.025, B19_PROMENADE_Z), seam, "B19WalkJoint", false)
		joint_x += 6.0

	# 东入口前广场：位于 U 形开口外，T 参观位脚下即此铺地；网格分缝与体育馆前广场同风格。
	var fc_len := B19_FORECOURT_X1 - B19_FORECOURT_X0
	var fc_w := B19_FORECOURT_Z1 - B19_FORECOURT_Z0
	var fc_cx := (B19_FORECOURT_X0 + B19_FORECOURT_X1) * 0.5
	var fc_cz := (B19_FORECOURT_Z0 + B19_FORECOURT_Z1) * 0.5
	_add_box(b19_site_root, Vector3(fc_len, 0.070, fc_w), Vector3(fc_cx, -0.012, fc_cz), mats["paving"], "B19EntranceForecourt", false)
	var edge := 0.14
	for side in [-1.0, 1.0]:
		_add_box(b19_site_root, Vector3(fc_len - 0.24, 0.012, edge), Vector3(fc_cx, 0.025, fc_cz + float(side) * (fc_w * 0.5 - 0.20)), seam, "B19ForecourtBorderX", false)
		_add_box(b19_site_root, Vector3(edge, 0.012, fc_w - 0.24), Vector3(fc_cx + float(side) * (fc_len * 0.5 - 0.20), 0.025, fc_cz), seam, "B19ForecourtBorderZ", false)
	joint_x = B19_FORECOURT_X0 + 4.2
	while joint_x < B19_FORECOURT_X1 - 0.5:
		_add_box(b19_site_root, Vector3(0.10, 0.012, fc_w - 0.56), Vector3(joint_x, 0.025, fc_cz), seam, "B19ForecourtJointX", false)
		joint_x += 4.2
	var joint_z := B19_FORECOURT_Z0 + 3.15
	while joint_z < B19_FORECOURT_Z1 - 0.5:
		_add_box(b19_site_root, Vector3(fc_len - 0.56, 0.012, 0.10), Vector3(fc_cx, 0.025, joint_z), seam, "B19ForecourtJointZ", false)
		joint_z += 4.5


func _add_b19_rect(min_x: float, max_x: float, min_z: float, max_z: float) -> void:
	b19_rect_blockers.append(Rect2(min_x, min_z, max_x - min_x, max_z - min_z))


func _build_b19_collision() -> void:
	# 简化静态代理（本地 X/Z，单位米）：只取地面层永久几何；EVENT 横幅/文字薄片、上层栏杆和屋顶不参与碰撞。
	# 北翼一楼为封闭围护（含外立面柱列带），四角楼梯间/塔体为实心，屏幕只挡 Frame/Cabinet/Stand/LED 硬件包围盒。
	_add_b19_rect(0.0, 47.50, -27.35, -16.05)       # 北翼封闭一楼整块，禁止穿入未建教室
	_add_b19_rect(-6.0, 0.05, -27.02, -22.48)       # 西北楼梯间塔体
	_add_b19_rect(-6.0, 0.05, 22.48, 27.02)         # 西南楼梯间塔体
	_add_b19_rect(42.98, 47.80, -27.07, -22.48)     # 东北塔体
	_add_b19_rect(42.98, 47.80, 22.48, 27.07)       # 东南塔体
	_add_b19_rect(47.32, 47.58, -22.50, -13.69)     # 东端北侧塔—柱间一楼墙
	_add_b19_rect(6.16, 7.13, -4.18, 4.18)          # 西翼 LED 大屏硬件（屏体+机柜+底座）
	# 中庭柱列（永久几何 B19_Court_Columns 的地面 30 根，圆形代理取半柱宽约 0.32m）
	var court_row_z := [-13.70, -10.80, -5.40, 0.0, 5.40, 10.80, 13.70]
	for z in court_row_z:
		b19_circle_blockers.append(Vector3(0.32, float(z), 0.32))
	for z in [-10.80, -5.40, 0.0, 5.40, 10.80]:
		b19_circle_blockers.append(Vector3(5.70, float(z), 0.32))
	for x in [8.90, 13.73, 18.55, 23.38, 28.20, 33.03, 37.85, 42.68, 47.50]:
		b19_circle_blockers.append(Vector3(float(x), 14.0, 0.32))
		b19_circle_blockers.append(Vector3(float(x), -14.0, 0.32))
	# 南翼一层架空：仅外檐 9 根落地柱（B19_Ground_OuterCols + 0.76m 见方柱础），柱间及中庭可自由穿行。
	for x in [0.42, 4.10, 8.00, 13.95, 19.90, 25.85, 31.80, 37.70, 42.62]:
		b19_circle_blockers.append(Vector3(float(x), 26.95, 0.39))
	print("B19_COLLISION rects=%d circles=%d player_radius=%.2f" % [b19_rect_blockers.size(), b19_circle_blockers.size(), B19_PLAYER_RADIUS])


func _build_track() -> void:
	# 标准 400m、8 道、道宽 1.22m；长轴沿 Z（南北）：东/西两条直道 + 北/南两个半圆弯道。
	# 几何：直道 z∈[-42.195,+42.195]；北弯圆心 (0,-42.195)、南弯圆心 (0,+42.195)；内沿半径 36.50m、外沿 46.26m。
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
	_add_arc_quads(tris, 0.0, -s, r_in, r_out, PI, TAU, y, 128)
	# 南端半圆（圆心 (0,+s)，东→南→西）
	_add_arc_quads(tris, 0.0, s, r_in, r_out, 0.0, PI, y, 128)
	_add_tris_mesh(site_root, tris, mats["track_red"], "RunningTrack")

	# 9 条白色线：内沿线 + 第 1–7 道分道线 + 外沿线（每道边界一条；线宽 0.10m）
	var lane_tris: Array = []
	var ly := 0.068
	var hw := TRACK_LINE_WIDTH * 0.5
	track_lane_line_count = 0
	for i in range(TRACK_LANES + 1):
		var r: float = r_in + float(i) * TRACK_LANE_W
		var ri := r - hw
		var ro := r + hw
		_quad(lane_tris, Vector2(ri, -s), Vector2(ro, -s), Vector2(ro, s), Vector2(ri, s), ly)
		_quad(lane_tris, Vector2(-ro, -s), Vector2(-ri, -s), Vector2(-ri, s), Vector2(-ro, s), ly)
		_add_arc_quads(lane_tris, 0.0, -s, ri, ro, PI, TAU, ly, 120)
		_add_arc_quads(lane_tris, 0.0, s, ri, ro, 0.0, PI, ly, 120)
		track_lane_line_count += 1
	_add_tris_mesh(site_root, lane_tris, mats["line_white"], "TrackLaneLines")
	_build_track_lane_labels()


func _build_track_lane_labels() -> void:
	# 东直道南段平放 1–8 道白色数字标记（辅助从内到外数清 8 道；俯视/东侧看台方向最明显）。
	var labels_root := Node3D.new()
	labels_root.name = "TrackLaneNumbers"
	site_root.add_child(labels_root)
	track_lane_label_count = 0
	for i in range(TRACK_LANES):
		var lane_no: int = i + 1
		var x: float = TRACK_R_IN + (float(i) + 0.5) * TRACK_LANE_W
		var lbl := Label3D.new()
		lbl.name = "LaneNumber_%d" % lane_no
		lbl.text = str(lane_no)
		lbl.font = ui_font_bold
		lbl.font_size = 64
		lbl.pixel_size = 0.019
		lbl.modulate = Color.html("#fbf5e6")
		lbl.outline_size = 8
		lbl.outline_modulate = Color(0.25, 0.09, 0.06, 0.6)
		lbl.shaded = false
		lbl.double_sided = true
		lbl.position = Vector3(x, 0.078, 28.0)
		lbl.rotation_degrees = Vector3(-90.0, 0.0, 0.0)
		labels_root.add_child(lbl)
		track_lane_label_count += 1


func _build_infield_apron() -> void:
	# 标准 400m 内沿围合的内场（宽 73m × 总长 157.39m）：73×84.39m 矩形 + 北/南两个半圆（半径 36.5m）。
	# 只铺在内沿以内，不压跑道（内沿半径 36.5m 与跑道内沿重合）；上面再叠 68×105m 条纹足球场。
	var r := TRACK_R_IN
	var s := TRACK_HALF_STRAIGHT
	var y := INFIELD_APRON_Y
	var tris: Array = []
	_quad(tris, Vector2(-r, -s), Vector2(r, -s), Vector2(r, s), Vector2(-r, s), y)
	_add_arc_quads(tris, 0.0, -s, 0.002, r, PI, TAU, y, 128)
	_add_arc_quads(tris, 0.0, s, 0.002, r, 0.0, PI, y, 128)
	_add_tris_mesh(site_root, tris, mats["infield_green"], "InfieldApron")


func _build_field_markings() -> void:
	field_marks_root = Node3D.new()
	field_marks_root.name = "FieldMarkings"
	site_root.add_child(field_marks_root)
	# 标准足球场（68m 东西宽 × 105m 南北长）居中于 (0,0)；白线全部在 68×105m 条纹草皮内，四角 (34,52.5) 仍在 R_in=36.5m 内弧内（允许 35.02m）。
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
	# 东侧行道树（x 82.5 左右）：东扩后进入可走范围，保留为步道旁的列植并给树干加圆形碰撞；步道从株距间穿过。
	for z in range(-92, 94, 13):
		var jx3 := float((k * 3) % 5 - 2)
		var jz3 := float((k * 5) % 5 - 2)
		if k % 3 == 0:
			_add_palm_tree(tree_root, 82.5 + jx3, float(z) + jz3, 1.1, true)
		else:
			_add_round_tree(tree_root, 82.5 + jx3, float(z) + jz3, 1.18 + 0.08 * float(k % 3), true, k)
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
	# 东侧原 6 栋纯背景占位楼不再生成：东区现由真实 19号教学楼 GLB + 步道/前广场取代，
	# 否则会横挡在步道上并与东扩后的真实建筑重复（仅移除东排占位，北/南/西背景保持不变）。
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
	# 条纹草皮只铺 68m×105m 标准足球场（居中 (0,0)）：沿东西方向交替，每条南北通长；完全不压跑道/内场缓冲草皮。
	var stripe_w: float = PITCH_WIDTH_X / float(n) + 0.008
	for i in range(n):
		var x_center: float = (PITCH_CENTER_X - PITCH_HALF_W) + (float(i) + 0.5) * (PITCH_WIDTH_X / float(n))
		var mi := MeshInstance3D.new()
		var bm := BoxMesh.new()
		bm.size = Vector3(stripe_w, 0.030, PITCH_LENGTH_Z)
		mi.mesh = bm
		mi.material_override = mats["field_a"] if i % 2 == 0 else mats["field_b"]
		mi.position = Vector3(x_center, 0.025, PITCH_CENTER_Z)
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


func _b19_visit_pose() -> Dictionary:
	var base: Vector3 = b19_root.transform * Vector3(B19_VISIT_LOCAL.x, 0.0, B19_VISIT_LOCAL.z)
	var target: Vector3 = b19_root.transform * B19_LOOK_LOCAL
	var eye: float = float(tuning.player.eye_height) + 0.025
	var horiz: float = Vector2(target.x - base.x, target.z - base.z).length()
	return {
		"pos": Vector3(base.x, 0.0, base.z),
		"yaw_deg": _yaw_deg_to_target(base, target),
		"pitch_deg": rad_to_deg(atan2(target.y - eye, horiz)) + B19_PITCH_OFFSET_DEG,
	}


func _set_b19_visit_pose() -> void:
	var pose := _b19_visit_pose()
	_set_player_pose(pose.pos, float(pose.yaw_deg), float(pose.pitch_deg))


func _player_in_b19_precinct() -> bool:
	if b19_root == null:
		return false
	var local: Vector3 = b19_root.transform.affine_inverse() * player_pos
	return local.x > -40.0 and local.x < 78.0 and absf(local.z) < 44.0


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
	if new_mode != "exterior":
		_b19_view_fov = 0.0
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
		_b19_ui_active = b19_root != null and _player_in_b19_precinct()
		if _b19_ui_active:
			mode_label.text = "● 外景 · 19号教学楼"
			mode_label.add_theme_color_override("font_color", Color(1.0, 0.88, 0.68))
		else:
			mode_label.text = "● 外景 · 操场"
			mode_label.add_theme_color_override("font_color", Color(0.76, 0.93, 0.96))
	else:
		_b19_ui_active = false
		mode_label.text = "● 内馆 · 篮球馆"
		mode_label.add_theme_color_override("font_color", Color(1.0, 0.86, 0.65))
	_refresh_memory_card()


func _set_mouse_captured(captured: bool) -> void:
	if DisplayServer.get_name() == "headless" or auto_mode:
		mouse_captured = false
		return
	if captured and play_locked:
		captured = false
	if touch_ui_active:
		# 触屏“游玩中”状态：不请求 Pointer Lock，由手机触控层接管摇杆/视角；鼠标捕获位仅作为统一游玩开关。
		mouse_captured = captured
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
		_web_capture_grace_until_msec = 0
		if not captured:
			touch_move = Vector2.ZERO
		if start_overlay != null:
			start_overlay.visible = (not captured) and not play_locked and not (online != null and online.panel_open)
		_update_crosshair_visibility()
		_update_ui_visibility()
		if captured:
			print("MOBILE_PLAY_START source=touch pointer_lock=not_requested")
		else:
			print("MOBILE_PLAY_STOP source=touch")
		return
	mouse_captured = captured
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED if captured else Input.MOUSE_MODE_VISIBLE
	if OS.has_feature("web"):
		# Pointer Lock is granted asynchronously; allow a short grace period before checking it.
		_web_capture_grace_until_msec = Time.get_ticks_msec() + 700 if captured else 0
	if start_overlay != null:
		start_overlay.visible = not captured
	_update_crosshair_visibility()


func _set_play_locked(locked: bool) -> void:
	# P3 强制账号门禁 / 服务下线时锁死全部游玩入口：释放 Pointer Lock、停移动/交互/按键，隐藏开始遮罩。
	if auto_mode or selftest:
		play_locked = false
		return
	if play_locked == locked and not (locked and mouse_captured):
		return
	play_locked = locked
	if locked:
		velocity = Vector3.ZERO
		touch_move = Vector2.ZERO
		bob_strength = 0.0
		if mouse_captured or Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
			_set_mouse_captured(false)
		if notes_open:
			notes_open = false
			_apply_ui_state()
		_web_capture_grace_until_msec = 0
	_update_ui_visibility()
	_update_interaction_ui()
	print("PLAY_LOCK locked=%s mouse_captured=%s" % [str(play_locked), str(mouse_captured)])


func _web_guard_pointer_lock() -> void:
	# Web: the browser can revoke Pointer Lock on its own (Esc key / tab switch) without a key event
	# reaching the page. Godot's Input.mouse_mode reflects the real lock; release our capture state
	# (and show the start overlay again) when the lock was not obtained or has been lost.
	if touch_ui_active or not OS.has_feature("web") or not mouse_captured or transitioning or auto_mode:
		return
	if _web_capture_grace_until_msec > 0 and Time.get_ticks_msec() >= _web_capture_grace_until_msec:
		_web_capture_grace_until_msec = 0
		if Input.mouse_mode != Input.MOUSE_MODE_CAPTURED:
			print("WEB_POINTER_LOCK_LOST releasing_capture")
			_set_mouse_captured(false)


func _on_mobile_touch_mode_changed(enabled: bool) -> void:
	if touch_ui_active == enabled:
		return
	touch_ui_active = enabled
	if not enabled:
		touch_move = Vector2.ZERO
	if mobile_rotate != null:
		mobile_rotate.set_active(enabled)
	if hud_root != null:
		_apply_mobile_hud(enabled)
	if online != null:
		if online.ui != null:
			online.ui.set_mobile_mode(enabled)
		if online.gate != null:
			online.gate.set_mobile_mode(enabled)
	print("MOBILE_UI_LAYOUT touch=%s logical=%dx%d" % [str(enabled), roundi(get_viewport().get_visible_rect().size.x), roundi(get_viewport().get_visible_rect().size.y)])


func _apply_mobile_hud(enabled: bool) -> void:
	if hud_root == null:
		return
	if enabled:
		hud_margin.add_theme_constant_override("margin_left", 8)
		hud_margin.add_theme_constant_override("margin_right", 8)
		hud_margin.add_theme_constant_override("margin_top", 8)
		hud_margin.add_theme_constant_override("margin_bottom", 8)
		hud_main_col.add_theme_constant_override("separation", 4)
		hud_title_panel.visible = false
		hud_right_col.custom_minimum_size = Vector2(196.0, 0.0)
		hud_right_col.add_theme_constant_override("separation", 4)
		hud_status_panel.add_theme_stylebox_override("panel", _stylebox(Color(0.045, 0.07, 0.10, 0.72), 6, Color(1.0, 1.0, 1.0, 0.16), 1, 10, 6))
		mode_label.add_theme_font_size_override("font_size", 12)
		fps_label.add_theme_font_size_override("font_size", 10)
		clock_label.add_theme_font_size_override("font_size", 15)
		period_label.visible = false
		live_status_label.visible = false
		hud_controls_row.visible = false
		start_card.add_theme_stylebox_override("panel", _stylebox(Color(0.05, 0.075, 0.11, 0.88), 8, Color(1.0, 1.0, 1.0, 0.22), 1, 24, 16))
		start_title_label.text = "轻触下方按钮开始 / 继续"
		start_title_label.add_theme_font_size_override("font_size", 23)
		start_hint_label.text = "左摇杆移动 · 右半屏拖动环视 · 右侧按钮互动 / 19楼 / 联机"
		start_hint_label.add_theme_font_size_override("font_size", 13)
		start_hint2_label.text = "触控手机版：保留强制登录、联机面板与 19 号楼 PPT 大屏。"
		start_hint2_label.add_theme_font_size_override("font_size", 12)
		toast_label.add_theme_font_size_override("font_size", 13)
		prompt_label.add_theme_font_size_override("font_size", 14)
		toast_panel.add_theme_stylebox_override("panel", _stylebox(Color(0.055, 0.09, 0.13, 0.90), 6, Color(0.55, 0.85, 0.78, 0.75), 1, 14, 7))
		prompt_panel.add_theme_stylebox_override("panel", _stylebox(Color(0.06, 0.09, 0.13, 0.84), 6, Color(0.98, 0.80, 0.55, 0.85), 1, 14, 7))
		_update_interaction_ui()
	else:
		hud_margin.add_theme_constant_override("margin_left", 28)
		hud_margin.add_theme_constant_override("margin_right", 28)
		hud_margin.add_theme_constant_override("margin_top", 24)
		hud_margin.add_theme_constant_override("margin_bottom", 22)
		hud_main_col.add_theme_constant_override("separation", 10)
		hud_title_panel.visible = true
		hud_right_col.custom_minimum_size = Vector2(430.0, 0.0)
		hud_right_col.add_theme_constant_override("separation", 10)
		hud_status_panel.add_theme_stylebox_override("panel", _stylebox(Color(0.045, 0.07, 0.10, 0.64), 13, Color(1.0, 1.0, 1.0, 0.14), 1, 16, 11))
		mode_label.add_theme_font_size_override("font_size", 17)
		fps_label.add_theme_font_size_override("font_size", 13)
		clock_label.add_theme_font_size_override("font_size", 21)
		period_label.visible = true
		live_status_label.visible = true
		hud_controls_row.visible = true
		start_card.add_theme_stylebox_override("panel", _stylebox(Color(0.05, 0.075, 0.11, 0.86), 22, Color(1.0, 1.0, 1.0, 0.20), 1, 42, 30))
		start_title_label.text = "点击开始 / 继续"
		start_title_label.add_theme_font_size_override("font_size", 36)
		start_hint_label.text = "鼠标环视  ·  WASD 行走  ·  Shift 奔跑  ·  E 互动  ·  T 19号楼/操场  ·  Tab 回忆卡"
		start_hint_label.add_theme_font_size_override("font_size", 16)
		start_hint2_label.text = "网页版原型：使用导出时打包的参数；浏览器内不支持实时热加载与本地截图。"
		start_hint2_label.add_theme_font_size_override("font_size", 14)
		toast_label.add_theme_font_size_override("font_size", 15)
		prompt_label.add_theme_font_size_override("font_size", 20)
		_update_interaction_ui()


func _mobile_touch_start() -> void:
	if play_locked or transitioning or mouse_captured or auto_mode:
		return
	if online != null and (online.gate_active() or online.panel_open):
		return
	_set_mouse_captured(true)


func _mobile_touch_action(id: String) -> void:
	if play_locked or transitioning:
		return
	match id:
		"e":
			if not mouse_captured:
				return
			print("MOBILE_ACTION id=e mode=%s near_entrance=%s" % [mode, str(near_entrance)])
			_try_interact()
		"t":
			if not mouse_captured:
				return
			print("MOBILE_ACTION id=t mode=%s" % mode)
			_toggle_b19_visit()
		"o":
			if online == null or online.gate_active():
				return
			print("MOBILE_ACTION id=o")
			online.toggle_panel()
		"pause":
			if not mouse_captured:
				return
			print("MOBILE_ACTION id=pause")
			_set_mouse_captured(false)


func _apply_touch_look(rel_x: float, rel_y: float) -> void:
	if not touch_ui_active or play_locked or transitioning or not mouse_captured or auto_mode:
		return
	if tuning.is_empty():
		return
	# 与桌面 mm.relative 同一灵敏度量纲；触屏略放大便于拇指短划。
	var sens: float = float(tuning.player.mouse_sensitivity) * 1.25
	yaw -= deg_to_rad(rel_x * sens)
	pitch -= deg_to_rad(rel_y * sens)
	pitch = clampf(pitch, deg_to_rad(-82.0), deg_to_rad(82.0))


func _input(event: InputEvent) -> void:
	if online != null and online.intercept_input(event):
		return
	if auto_mode:
		return
	if touch_ui_active and (event is InputEventMouseMotion or event is InputEventMouseButton):
		# 手机上 Godot 会把触摸模拟成鼠标事件；触控模式下屏蔽，避免穿透成点击/环视。
		return
	if play_locked:
		if event is InputEventKey and event.pressed and not event.echo:
			print("PLAY_INPUT_BLOCKED source=key keycode=%d" % (event as InputEventKey).keycode)
		elif event is InputEventMouseButton and event.pressed:
			print("PLAY_INPUT_BLOCKED source=mouse")
		return
	if event is InputEventMouseMotion and mouse_captured and not transitioning:
		_web_guard_pointer_lock()
		if not mouse_captured:
			return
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
			KEY_T:
				_toggle_b19_visit()
				get_viewport().set_input_as_handled()
			KEY_1:
				_request_mode("exterior")
				get_viewport().set_input_as_handled()
			KEY_2:
				_request_mode("interior")
				get_viewport().set_input_as_handled()
			KEY_P:
				_clock_pause_toggle()
				get_viewport().set_input_as_handled()
			KEY_BRACKETLEFT:
				_clock_step_hours(-CLOCK_STEP_HOURS)
				get_viewport().set_input_as_handled()
			KEY_BRACKETRIGHT:
				_clock_step_hours(CLOCK_STEP_HOURS)
				get_viewport().set_input_as_handled()


func _try_interact() -> void:
	if play_locked or transitioning:
		return
	if mode == "exterior":
		if near_entrance:
			_switch_mode("interior", true)
		else:
			_show_toast("再靠近主入口一点，门就在赭红格栅下面", false)
	else:
		_switch_mode("exterior", true)


func _request_mode(target: String) -> void:
	if play_locked or transitioning or target == mode:
		return
	_switch_mode(target, false)


func _switch_mode(target: String, via_e: bool) -> void:
	if transitioning:
		return
	transitioning = true
	_b19_return_saved = false
	_b19_view_fov = 0.0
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


func _toggle_b19_visit() -> void:
	if play_locked or transitioning or b19_root == null:
		return
	if mode != "exterior":
		_show_toast("19号教学楼在中庭外景，请先按 E 或 1 返回外景", false)
		return
	transitioning = true
	velocity = Vector3.ZERO
	_update_crosshair_visibility()
	if start_overlay != null:
		start_overlay.visible = false
	fade_rect.visible = true
	fade_rect.modulate.a = 0.0
	var tw := create_tween()
	tw.tween_property(fade_rect, "modulate:a", 1.0, 0.16)
	await tw.finished
	var went_to_b19 := not _b19_return_saved
	if went_to_b19:
		# 首次按 T：记住按 T 前的位置与视线；再按一次原位原向返回（不强制送回出生点）。
		_b19_return_pos = Vector3(player_pos.x, 0.0, player_pos.z)
		_b19_return_yaw_deg = rad_to_deg(yaw)
		_b19_return_pitch_deg = rad_to_deg(pitch)
		_b19_return_saved = true
		_b19_view_fov = B19_TOUR_FOV
		_set_b19_visit_pose()
	else:
		_set_player_pose(_b19_return_pos, _b19_return_yaw_deg, _b19_return_pitch_deg)
		_b19_return_saved = false
		_b19_view_fov = 0.0
	_refresh_mode_ui()
	var tw2 := create_tween()
	tw2.tween_property(fade_rect, "modulate:a", 0.0, 0.22)
	await tw2.finished
	fade_rect.visible = false
	fade_rect.modulate.a = 0.0
	transitioning = false
	_update_ui_visibility()
	_update_camera_transform(0.0)
	if went_to_b19:
		_show_toast("已到 19号教学楼参观位 · 东侧中庭入口外（再按 T 返回原处）", false)
	else:
		_show_toast("已返回按 T 前的位置与视角", false)
	print("B19_TOGGLE at_b19=%s pos=(%.2f,%.2f,%.2f) yaw_deg=%.2f pitch_deg=%.2f fov=%.1f saved=%s" % [
		str(went_to_b19), player_pos.x, player_pos.y, player_pos.z, rad_to_deg(yaw), rad_to_deg(pitch), camera.fov, str(_b19_return_saved)])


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
	_web_guard_pointer_lock()
	_elapsed += delta
	if delta > 0.0:
		_perf_time += delta
		_perf_frames += 1
	if _perf_time >= 5.0:
		print("PERF fps=%.1f avg_frame_ms=%.2f frames=%d mode=%s" % [float(_perf_frames) / _perf_time, _perf_time * 1000.0 / float(_perf_frames), _perf_frames, mode])
		_perf_time = 0.0
		_perf_frames = 0

	# 昼夜与天气：时钟逐帧推进；环境/灯光/云雨/材质约 20Hz 平滑应用；内馆同样走时钟
	_update_atmosphere(delta)
	if not auto_mode and not transitioning:
		_update_movement(delta)
	_update_camera_transform(delta)

	if mode == "exterior":
		near_entrance = _is_near_entrance()
		var b19_here := _player_in_b19_precinct()
		if b19_here != _b19_ui_active:
			_b19_ui_active = b19_here
			_refresh_mode_ui()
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
	if play_locked or not mouse_captured:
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
	if touch_ui_active:
		# 摇杆输出：x 向右为正，y 向下为正（屏幕坐标）。
		f += -touch_move.y
		r += touch_move.x
		f = clampf(f, -1.0, 1.0)
		r = clampf(r, -1.0, 1.0)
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
	# 东区 19号教学楼：永久体块的盒体/圆柱简化代理（本地坐标，移动前先转换再按半径推出）
	if b19_root != null:
		p = _constrain_b19(p)
	# 最后再夹一次边界，避免被体育馆推到校园边界外
	p.x = clampf(p.x, WORLD_X_MIN, WORLD_X_MAX)
	p.z = clampf(p.z, WORLD_Z_MIN, WORLD_Z_MAX)
	p.y = 0.0
	return p


func _push_out_b19_rect(p: Vector2, rect: Rect2, radius: float) -> Vector2:
	var grown := rect.grow(radius)
	if p.x <= grown.position.x or p.x >= grown.end.x or p.y <= grown.position.y or p.y >= grown.end.y:
		return p
	var dl := p.x - grown.position.x
	var dr := grown.end.x - p.x
	var dt := p.y - grown.position.y
	var db := grown.end.y - p.y
	var m := minf(minf(dl, dr), minf(dt, db))
	if m == dl:
		return Vector2(grown.position.x, p.y)
	if m == dr:
		return Vector2(grown.end.x, p.y)
	if m == dt:
		return Vector2(p.x, grown.position.y)
	return Vector2(p.x, grown.end.y)


func _constrain_b19(world_pos: Vector3) -> Vector3:
	var xf := b19_root.transform
	var local := xf.affine_inverse() * world_pos
	# 只要不在建筑附近就零开销跳过；坐标仍是模型本地（x 沿开口轴，z 沿两翼）。
	if local.x < -8.0 or local.x > 51.0 or absf(local.z) > 30.0:
		return world_pos
	var p := Vector2(local.x, local.z)
	# 两步松弛：让紧邻墙角/塔体与柱础的投影稳定，不产生穿插或累积弹飞。
	for _pass in range(2):
		for rect in b19_rect_blockers:
			var r: Rect2 = rect
			p = _push_out_b19_rect(p, r, B19_PLAYER_RADIUS)
		for col in b19_circle_blockers:
			var c: Vector3 = col
			var center := Vector2(c.x, c.y)
			var limit: float = c.z + B19_PLAYER_RADIUS
			var d := p - center
			var d2 := d.length_squared()
			if d2 < limit * limit:
				if d2 < 0.000001:
					d = Vector2(1.0, 0.0)
					d2 = 1.0
				p = center + d * (limit / sqrt(d2))
	var resolved := xf * Vector3(p.x, 0.0, p.y)
	resolved.y = 0.0
	return resolved


func _b19_local_clear(local_xz: Vector2) -> bool:
	for rect in b19_rect_blockers:
		var r: Rect2 = rect
		if r.grow(B19_PLAYER_RADIUS).has_point(local_xz):
			return false
	for col in b19_circle_blockers:
		var c: Vector3 = col
		var limit: float = c.z + B19_PLAYER_RADIUS
		if local_xz.distance_squared_to(Vector2(c.x, c.y)) < limit * limit:
			return false
	return true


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
	if _b19_view_fov > 0.0:
		camera.fov = _b19_view_fov
	if auto_mode and capture_fov_override > 0.0:
		camera.fov = capture_fov_override


# =====================================================================
# 调参加载 / 热更新
# =====================================================================

func _init_tuning() -> void:
	defaults_tuning = Tuning.defaults()
	var res_abs := ProjectSettings.globalize_path("res://live_tuning.json").replace("\\", "/")
	if OS.has_feature("web"):
		# Web: use the tuning JSON embedded verbatim at build time (no filesystem watching).
		res_abs = "res://live_tuning.json"
	var res_text := _read_tuning_source(res_abs)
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

	var text := _read_tuning_source(tuning_watch_path)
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
	if OS.has_feature("web"):
		# Browsers cannot watch files on disk. Web uses the tuning JSON bundled at export time.
		return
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
	print("LIVE_RELOAD_OK time=%s changed=%s %s | %s" % [hms, str(changed), fields, _atmo_summary()])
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


func _read_tuning_source(path: String) -> String:
	if OS.has_feature("web"):
		return WebTuningData.JSON_TEXT
	return _read_text_abs(path)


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
	if status_out_abs == "" or OS.has_feature("web"):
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
		"clock_hour": snappedf(clock_hour, 0.001),
		"clock_hhmm": _fmt_hhmm(clock_hour),
		"weather_label": str(atmo.get("weather_label", weather_state.get("label", ""))),
		"period": str(atmo.get("period", weather_state.get("period", ""))),
		"rain": snappedf(float(atmo.get("rain", 0.0)), 0.001),
		"wetness": snappedf(wetness, 0.001),
		"sun_source": str(atmo.get("sun_source", "")),
		"light_energy": snappedf(float(atmo.get("light_energy", 0.0)), 0.001),
		"night_factor": snappedf(float(atmo.get("night_factor", 0.0)), 0.001),
		"time_paused_runtime": clock_paused_runtime,
		"override_hour_runtime": snappedf(runtime_override_hour, 0.001),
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
	# 内场缓冲草皮（D 区）颜色由草皮暗条纹+校园草地自动派生，随 field_green_*/ground_green 热改
	var apron_col := Color.html(str(tuning.exterior.field_green_b)).lerp(Color.html(str(tuning.exterior.ground_green)), 0.50).lerp(Color.html(str(tuning.exterior.field_green_a)), 0.12)
	_set_mat_color("infield_green", "#" + apron_col.to_html(false))
	_set_mat_color("track_red", str(tuning.exterior.track_red))
	_set_mat_color("line_white", str(tuning.exterior.line_white))
	_set_mat_color("court_blue", str(tuning.exterior.court_blue))
	_set_mat_color("paving", str(tuning.exterior.paving_color))
	_set_mat_color("ground", str(tuning.exterior.ground_green))

	# 时钟热加载语义：只有 start_hour / sync_system_clock / override_hour 会按预期重置/锁定；
	# 改 day_length_seconds / paused / weather.mode 等不重置当前 clock_hour。
	if changed.has("*"):
		runtime_override_hour = float(tuning.time.override_hour)
		clock_paused_runtime = bool(tuning.time.paused)
		if runtime_override_hour >= 0.0:
			clock_hour = _wrap_hour(runtime_override_hour)
		elif bool(tuning.time.sync_system_clock):
			clock_hour = _get_system_hour()
		else:
			clock_hour = fposmod(float(tuning.time.start_hour), 24.0)
	else:
		if changed.has("time.start_hour"):
			runtime_override_hour = float(tuning.time.override_hour)
			if runtime_override_hour >= 0.0:
				clock_hour = _wrap_hour(runtime_override_hour)
			elif bool(tuning.time.sync_system_clock):
				clock_hour = _get_system_hour()
			else:
				clock_hour = fposmod(float(tuning.time.start_hour), 24.0)
		if changed.has("time.sync_system_clock"):
			if bool(tuning.time.sync_system_clock) and runtime_override_hour < 0.0:
				clock_hour = _get_system_hour()
		if changed.has("time.override_hour"):
			runtime_override_hour = float(tuning.time.override_hour)
			if runtime_override_hour >= 0.0:
				clock_hour = _wrap_hour(runtime_override_hour)
		if changed.has("time.paused"):
			clock_paused_runtime = bool(tuning.time.paused)

	# 外景灯光/天空/太阳/雾/云雨/湿润地面/路灯 + 内馆环境微调（统一由昼夜天气引擎应用）
	_apply_exterior_lighting()

	# 玩家相机 / UI
	_update_camera_transform(0.0)
	_apply_ui_state()
	_refresh_memory_card()
	_refresh_clock_hud(true)
	if live_error != "":
		_show_live_toast("Live JSON error · 保留上一份有效参数\n" + live_error, "error")
	# 若玩家因模型/边界改动卡入碰撞体，下一帧 _constrain_position 自动推出


func _set_mat_color(key: String, hex: String) -> void:
	# 只记录 tuning 的基础色；实际 albedo/roughness 由 _apply_wet_materials 按当前湿润度在基础色上混色，
	# 因此热改草绿/跑道红等会即时生效，且不会被天气湿润度锁死。
	if mats.has(key):
		var m: StandardMaterial3D = mats[key]
		var base := Color.html(hex)
		mat_base_colors[key] = base
		m.albedo_color = base
		if mat_base_roughness.has(key):
			m.roughness = float(mat_base_roughness[key])
	_apply_wet_materials()


func _apply_exterior_lighting() -> void:
	# 兼容旧调用名：统一走昼夜/天气引擎（time.enabled=false 时自动回退静态 lighting 键）
	_update_atmosphere(0.0, true)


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
	hud_margin = margin
	margin.mouse_filter = Control.MOUSE_FILTER_IGNORE
	margin.add_theme_constant_override("margin_left", 28)
	margin.add_theme_constant_override("margin_right", 28)
	margin.add_theme_constant_override("margin_top", 24)
	margin.add_theme_constant_override("margin_bottom", 22)
	hud_root.add_child(margin)
	margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	var main_col := VBoxContainer.new()
	hud_main_col = main_col
	main_col.mouse_filter = Control.MOUSE_FILTER_IGNORE
	main_col.add_theme_constant_override("separation", 10)
	margin.add_child(main_col)

	# 顶部：左标题卡 + 右状态列
	var top_row := HBoxContainer.new()
	top_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	top_row.add_theme_constant_override("separation", 18)
	main_col.add_child(top_row)

	var title_panel := _panel(Color(0.055, 0.085, 0.125, 0.70), Color(1.0, 1.0, 1.0, 0.16), 16, 22, 16)
	hud_title_panel = title_panel
	title_panel.custom_minimum_size = Vector2(640.0, 0.0)
	title_panel.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	title_panel.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	top_row.add_child(title_panel)
	var title_col := VBoxContainer.new()
	title_col.mouse_filter = Control.MOUSE_FILTER_IGNORE
	title_col.add_theme_constant_override("separation", 6)
	title_panel.add_child(title_col)
	var kicker := _label("SANYA ZHONGXUE  ·  CAMPUS  /  校园记忆原型", 12, Color(0.98, 0.80, 0.55), true)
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
	hud_right_col = right_col
	right_col.mouse_filter = Control.MOUSE_FILTER_IGNORE
	right_col.custom_minimum_size = Vector2(430.0, 0.0)
	right_col.size_flags_horizontal = Control.SIZE_SHRINK_END
	right_col.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	right_col.add_theme_constant_override("separation", 10)
	top_row.add_child(right_col)

	var status_panel := _panel(Color(0.045, 0.07, 0.10, 0.64), Color(1.0, 1.0, 1.0, 0.14), 13, 16, 11)
	hud_status_panel = status_panel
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
	clock_label = _label("16:00 · 多云", 21, Color(1.0, 0.94, 0.82), true)
	status_col.add_child(clock_label)
	period_label = _label("傍晚 · 自动 · [ ] 调时", 12, Color(0.82, 0.89, 0.96))
	status_col.add_child(period_label)
	var live_status_text := "实时参数 · 每 250 ms 自动检测"
	if OS.has_feature("web"):
		live_status_text = "实时参数 · 导出时已打包"
	live_status_label = _label(live_status_text, 11, Color(0.62, 0.76, 0.88))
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
	hud_controls_row = controls_row
	controls_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	bottom_col.add_child(controls_row)
	var controls_panel := _panel(Color(0.045, 0.07, 0.10, 0.66), Color(1.0, 1.0, 1.0, 0.10), 12, 16, 8)
	hud_controls_panel = controls_panel
	controls_row.add_child(controls_panel)
	var controls_text := "WASD 移动  ·  鼠标 环视  ·  Shift 奔跑  ·  E 互动  ·  T 19号楼/操场  ·  Tab 回忆卡  ·  F12 截图  ·  F5 重载  ·  1/2 场景  ·  P 暂停时间  ·  [ ] 调时 ±15 分  ·  F9 隐藏HUD  ·  Esc 释放鼠标"
	if OS.has_feature("web"):
		controls_text = "WASD 移动  ·  鼠标 环视  ·  Shift 奔跑  ·  E 互动  ·  T 19号楼/操场  ·  Tab 回忆卡  ·  1/2 场景  ·  P 暂停时间  ·  [ ] 调时 ±15 分  ·  F9 隐藏HUD  ·  Esc 释放鼠标"
	controls_label = _label(controls_text, 13, Color(0.86, 0.91, 0.96))
	controls_panel.add_child(controls_label)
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
	var sc_kicker := _label("SANYA ZHONGXUE  ·  CAMPUS  /  DEV PROTOTYPE", 12, Color(0.98, 0.80, 0.55), true)
	sc_kicker.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	sc_col.add_child(sc_kicker)
	start_title_label = _label("点击开始 / 继续", 36, Color(0.98, 0.985, 1.0), true)
	start_title_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	sc_col.add_child(start_title_label)
	start_hint_label = _label("鼠标环视  ·  WASD 行走  ·  Shift 奔跑  ·  E 互动  ·  T 19号楼/操场  ·  Tab 回忆卡", 16, Color(0.82, 0.89, 0.96))
	start_hint_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	sc_col.add_child(start_hint_label)
	var sc_hint2_text := "正在开发中：改 live_tuning.json，画面即时生效；按 F12，把此刻的截图发给我。"
	if OS.has_feature("web"):
		sc_hint2_text = "网页版原型：使用导出时打包的参数；浏览器内不支持实时热加载与本地截图。"
	start_hint2_label = _label(sc_hint2_text, 14, Color(0.98, 0.84, 0.63))
	start_hint2_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	sc_col.add_child(start_hint2_label)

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
		start_overlay.visible = (not auto_mode) and (not play_locked) and (not mouse_captured) and not (online != null and online.panel_open)
	_update_crosshair_visibility()
	_update_interaction_ui()


func _update_crosshair_visibility() -> void:
	if crosshair == null:
		return
	crosshair.visible = mouse_captured and not auto_mode and not transitioning and not play_locked


func _update_interaction_ui() -> void:
	if prompt_panel == null or tuning.is_empty():
		return
	var show_hud: bool = bool(tuning.ui.show_hud) and not hud_manual_hidden
	if auto_mode or transitioning or not show_hud or play_locked:
		prompt_panel.visible = false
		return
	if mode == "exterior":
		if near_entrance:
			prompt_label.text = ("[互动] 进入体育馆" if touch_ui_active else "[E] 进入体育馆")
			prompt_panel.visible = true
		else:
			prompt_panel.visible = false
	else:
		prompt_label.text = ("[互动] 返回操场" if touch_ui_active else "[E] 返回操场")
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
	if OS.has_feature("web"):
		_show_toast("网页版暂不支持保存本地截图", true)
		return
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
	if OS.has_feature("web"):
		return {"ok": false, "error": "web_unsupported", "width": 0, "height": 0}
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
	if capture_kind == "b19_tour":
		_set_mode_immediate("exterior")
		_set_b19_visit_pose()
		_b19_view_fov = B19_TOUR_FOV
		_refresh_mode_ui()
	elif capture_kind == "interior":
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
		if qa_fov_arg > 0.0:
			capture_fov_override = qa_fov_arg
	# 等天空/阴影/TAA 稳定，并让帧率读数进入稳态
	await get_tree().create_timer(2.6).timeout
	for i in range(8):
		await get_tree().process_frame
	var res := await _save_viewport_png(capture_abs)
	var fps_val := Engine.get_frames_per_second()
	if res.ok:
		print("CAPTURE_ATMOS kind=%s %s" % [capture_kind, _atmo_summary()])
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


func _st_color_close(a: Color, b: Color, tol: float = 0.012) -> bool:
	return absf(a.r - b.r) <= tol and absf(a.g - b.g) <= tol and absf(a.b - b.b) <= tol


func _st_reset_clock_defaults() -> void:
	clock_hour = fposmod(float(base_tuning.time.start_hour), 24.0)
	runtime_override_hour = float(base_tuning.time.override_hour)
	clock_paused_runtime = bool(base_tuning.time.paused)
	wetness = 0.0
	_applied_wetness = -1.0
	_update_atmosphere(0.0, true)
	_refresh_clock_hud(true)


func _run_selftest() -> void:
	print("SELFTEST_BEGIN pid=%d engine=%s mode=%s" % [OS.get_process_id(), str(Engine.get_version_info().get("string", "?")), mode])
	await get_tree().create_timer(2.6).timeout
	var win_size := get_window().size
	print("SELFTEST_FPS engine_fps=%.1f window=%dx%d renderer=%s mouse_mode=%d" % [Engine.get_frames_per_second(), win_size.x, win_size.y, str(ProjectSettings.get_setting("rendering/renderer/rendering_method", "?")), int(Input.mouse_mode)])

	# 0a) 标准 400m·8 道几何断言（世界田联常见合成跑道：R_in=36.50, L=84.39, w=1.22 -> 外沿 46.26, 92.52×176.91）
	var track_perimeter := _track_400m_length()
	var infield_corner_dz: float = absf(PITCH_HALF_L) - TRACK_HALF_STRAIGHT
	var infield_allowed_x: float = sqrt(maxf(0.0, TRACK_R_IN * TRACK_R_IN - infield_corner_dz * infield_corner_dz))
	_st_check("track_lanes_8", TRACK_LANES == 8, "TRACK_LANES=%d" % TRACK_LANES)
	_st_check("track_lane_width_1_22", absf(TRACK_LANE_W - 1.22) < 0.0005, "TRACK_LANE_W=%.3f" % TRACK_LANE_W)
	_st_check("track_inner_radius_36_5", absf(TRACK_R_IN - 36.50) < 0.0005, "TRACK_R_IN=%.3f" % TRACK_R_IN)
	_st_check("track_straight_84_39", absf(TRACK_STRAIGHT_LEN - 84.39) < 0.0005 and absf(TRACK_HALF_STRAIGHT - 42.195) < 0.0005, "straight_len=%.3f half=%.3f" % [TRACK_STRAIGHT_LEN, TRACK_HALF_STRAIGHT])
	_st_check("track_perimeter_400m", absf(track_perimeter - 400.0) <= 0.05, "perimeter=%.4fm (2×%.2f + 2π×(%.2f+%.2f))" % [track_perimeter, TRACK_STRAIGHT_LEN, TRACK_R_IN, TRACK_RUNLINE_OFFSET])
	_st_check("track_outer_envelope", absf(TRACK_R_OUT - 46.26) < 0.0005 and absf(2.0 * TRACK_R_OUT - 92.52) < 0.001 and absf(TRACK_STRAIGHT_LEN + 2.0 * TRACK_R_OUT - 176.91) < 0.001, "R_out=%.2f width=%.2f length=%.2f" % [TRACK_R_OUT, 2.0 * TRACK_R_OUT, TRACK_STRAIGHT_LEN + 2.0 * TRACK_R_OUT])
	_st_check("track_visible_lines_9", TRACK_LINE_COUNT == 9 and track_lane_line_count == 9 and track_lane_label_count == 8, "line_count_const=%d built_loops=%d lane_labels=%d" % [TRACK_LINE_COUNT, track_lane_line_count, track_lane_label_count])
	_st_check("pitch_68x105_inside_400m_infield", absf(PITCH_WIDTH_X - 68.0) < 0.001 and absf(PITCH_LENGTH_Z - 105.0) < 0.001 and PITCH_HALF_W < infield_allowed_x - 0.5 and PITCH_HALF_L < TRACK_HALF_STRAIGHT + TRACK_R_IN and stripe_nodes.size() == int(tuning.exterior.field_stripe_count) and EXTERIOR_START_POS.x > -PITCH_HALF_W and EXTERIOR_START_POS.x < PITCH_HALF_W and EXTERIOR_START_POS.z > -PITCH_HALF_L and EXTERIOR_START_POS.z < PITCH_HALF_L, "pitch=%.0fx%.0f corner_allowed_x=%.2f pitch_half_w=%.1f stripes=%d start=(%.1f,%.1f) inside=%s" % [PITCH_WIDTH_X, PITCH_LENGTH_Z, infield_allowed_x, PITCH_HALF_W, stripe_nodes.size(), EXTERIOR_START_POS.x, EXTERIOR_START_POS.z, str(EXTERIOR_START_POS.x > -PITCH_HALF_W and EXTERIOR_START_POS.x < PITCH_HALF_W and EXTERIOR_START_POS.z > -PITCH_HALF_L and EXTERIOR_START_POS.z < PITCH_HALF_L)])

	# 0) 初始时钟自动推进 + HUD 天气时钟行
	_st_check("clock_auto_running", runtime_override_hour < 0.0 and not clock_paused_runtime and clock_hour > float(base_tuning.time.start_hour) + 0.03 and clock_hour < 16.6, "hour=%.3f hhmm=%s weather=%s" % [clock_hour, _fmt_hhmm(clock_hour), str(atmo.get("weather_label", ""))])
	_st_check("hud_clock_visible", clock_label.visible and clock_label.text.contains("·") and period_label.text.contains("自动") and period_label.text.contains("[ ] 调时"), "clock='%s' period='%s'" % [clock_label.text, period_label.text])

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

	# 3) 时钟快捷键：P 暂停/继续；[ ] 每次 ±15 分钟
	await _inject_key(KEY_P)
	var h_pause := clock_hour
	await get_tree().create_timer(0.55).timeout
	_st_check("clock_pause_key", clock_paused_runtime and absf(clock_hour - h_pause) < 0.002 and period_label.text.contains("已暂停"), "paused=%s delta=%.4f period='%s'" % [str(clock_paused_runtime), clock_hour - h_pause, period_label.text])
	await _inject_key(KEY_P)
	var h_resume := clock_hour
	await get_tree().create_timer(0.60).timeout
	var d_resume := fposmod(clock_hour - h_resume, 24.0)
	_st_check("clock_resume_key", not clock_paused_runtime and d_resume > 0.008 and d_resume < 0.045, "delta=%.4fh period='%s'" % [d_resume, period_label.text])
	var h_step0 := clock_hour
	await _inject_key(KEY_BRACKETRIGHT)
	var d_step_plus := fposmod(clock_hour - h_step0, 24.0)
	_st_check("clock_step_forward", absf(d_step_plus - CLOCK_STEP_HOURS) < 0.025, "delta=%.3fh displayed=%s" % [d_step_plus, clock_label.text])
	await _inject_key(KEY_BRACKETLEFT)
	var d_step_back := fposmod(clock_hour - h_step0 + 12.0, 24.0) - 12.0
	_st_check("clock_step_back", absf(d_step_back) < 0.025, "net_delta=%.3fh displayed=%s" % [d_step_back, clock_label.text])

	# 4) 靠近主入口 → HUD 提示 → 按 E 进内馆（内馆隐藏雨丝、时钟继续）
	var door_world: Vector3 = gym_root.transform * GYM_DOOR_LOCAL
	var entry_world: Vector3 = gym_root.transform * Vector3(22.6, 0.0, -2.52)
	_set_player_pose(entry_world, _yaw_deg_to_target(entry_world, door_world), 2.0)
	await get_tree().process_frame
	await get_tree().process_frame
	_st_check("entrance_prompt", near_entrance and prompt_panel.visible and prompt_label.text.contains("进入体育馆"), "near=%s visible=%s prompt=%s pos=(%.2f,%.2f)" % [str(near_entrance), str(prompt_panel.visible), prompt_label.text, player_pos.x, player_pos.z])
	var h_enter0 := clock_hour
	var rain_ext_before: bool = rain_mesh.visible
	var label_before_enter := str(atmo.get("weather_label", ""))
	await _inject_key(KEY_E)
	await get_tree().create_timer(0.85).timeout
	_st_check("enter_interior_by_E", mode == "interior" and interior_root.visible and not exterior_root.visible, "mode=%s interior_visible=%s player=(%.2f,%.2f,%.2f)" % [mode, str(interior_root.visible), player_pos.x, player_pos.y, player_pos.z])
	var d_inside := fposmod(clock_hour - h_enter0, 24.0)
	_st_check("interior_rain_hidden_and_clock_runs", not rain_mesh.visible and d_inside > 0.012 and d_inside < 0.07 and clock_label.visible and clock_label.text.contains("·"), "rain_mesh_visible=%s clock_delta=%.4fh clock='%s'" % [str(rain_mesh.visible), d_inside, clock_label.text])
	_st_check("interior_prompt", prompt_panel.visible and prompt_label.text.contains("返回操场"), "prompt=%s visible=%s" % [prompt_label.text, str(prompt_panel.visible)])
	toast_panel.visible = false
	live_toast_panel.visible = false
	var shot_spawn := await _save_viewport_png(ProjectSettings.globalize_path("res://debug_capture/qa_interior_spawn.png"))
	_st_check("interior_spawn_capture", shot_spawn.ok, "path=debug_capture/qa_interior_spawn.png %dx%d" % [int(shot_spawn.width), int(shot_spawn.height)])

	# 按 E 回外景，出生在正门外；时钟/天气延续，雨丝重新显示
	await _inject_key(KEY_E)
	await get_tree().create_timer(0.95).timeout
	var d_out := Vector2(player_pos.x - door_world.x, player_pos.z - door_world.z).length()
	_st_check("return_exterior_by_E", mode == "exterior" and exterior_root.visible and not interior_root.visible and d_out > 2.0 and d_out < 6.0, "mode=%s outside_door_dist=%.2f yaw=%.1f" % [mode, d_out, rad_to_deg(yaw)])
	_st_check("exterior_rain_restored_state_continues", rain_mesh.visible == rain_ext_before and str(atmo.get("weather_label", "")) == label_before_enter and rain_mesh.visible, "rain_restored=%s rain_ext_before=%s weather='%s'" % [str(rain_mesh.visible), str(rain_ext_before), str(atmo.get("weather_label", ""))])

	# 4b) 19号教学楼接入：模型/材质修复、落位朝向、东区铺地连通、简化碰撞、T 参观与返回
	var b19_mesh_count := 0
	var b19_tri_check := 0
	for child in b19_model.get_children():
		if child is MeshInstance3D:
			b19_mesh_count += 1
			var mm := (child as MeshInstance3D).mesh
			if mm != null:
				for s in range(mm.get_surface_count()):
					var arr := mm.surface_get_arrays(s)
					var idxv = arr[Mesh.ARRAY_INDEX]
					if idxv != null and (idxv as PackedInt32Array).size() > 0:
						b19_tri_check += int((idxv as PackedInt32Array).size() / 3)
					else:
						b19_tri_check += int((arr[Mesh.ARRAY_VERTEX] as PackedVector3Array).size() / 3)
	var b19_center_world: Vector3 = b19_root.transform * Vector3(B19_LOCAL_CENTER_X, 0.0, 0.0)
	var b19_axis_x: Vector3 = b19_root.transform.basis.x.normalized()
	_st_check("b19_model_loaded", b19_mesh_count == 105 and b19_tri_check == 217808, "meshes=%d tris=%d expected=105/217808" % [b19_mesh_count, b19_tri_check])
	_st_check("b19_placement_center_and_yaw", absf(b19_center_world.x - B19_WORLD_CENTER_X) < 0.01 and absf(b19_center_world.z - B19_WORLD_CENTER_Z) < 0.01 and absf(b19_center_world.y) < 0.001 and absf(B19_YAW_DEG + 11.0) < 0.001 and b19_axis_x.x > 0.98 and b19_axis_x.z > 0.18, "center=(%.2f,%.2f) yaw=%.1f local+X->world(%.3f,%.3f) (east, +south)" % [b19_center_world.x, b19_center_world.z, B19_YAW_DEG, b19_axis_x.x, b19_axis_x.z])
	_st_check("b19_materials_restored_in_godot", b19_pave_fixed == 7 and b19_led_patched and b19_led_material != null and b19_led_material.shader != null and b19_screen_emission_overrides.has("M19_ScreenEvent_TitleGold"), "pave_fixed=%d led_gradient=%s title_emission_tuned=%s" % [b19_pave_fixed, str(b19_led_patched), str(b19_screen_emission_overrides.has("M19_ScreenEvent_TitleGold"))])
	var hidden_year := b19_model.find_child("B19_WestScreen_LED_EventYearBadge", true, false) as MeshInstance3D
	var hidden_sub := b19_model.find_child("B19_WestScreen_LED_EventSubtitle", true, false) as MeshInstance3D
	_st_check("b19_led_text_redrawn_crisp", b19_led_text_replaced == 2 and hidden_year != null and not hidden_year.visible and hidden_sub != null and not hidden_sub.visible and b19_led_labels.size() == 2 and b19_led_labels[0].text == "2026届" and b19_led_labels[1].text == "三亚中学2026届高三百日冲刺誓师大会" and b19_led_labels[0].is_visible_in_tree() and b19_led_labels[1].is_visible_in_tree(), "hidden_original=%d labels=%d year='%s' subtitle_len=%d" % [b19_led_text_replaced, b19_led_labels.size(), b19_led_labels[0].text, b19_led_labels[1].text.length()])
	_st_check("b19_east_ground_and_path_built", b19_site_root != null and b19_site_root.get_node_or_null("B19ApproachWalk") != null and b19_site_root.get_node_or_null("B19EntranceForecourt") != null and WORLD_X_MAX >= 290.0, "walk_len=%.1fm forecourt_len=%.1fm world_x_max=%.1f" % [B19_PROMENADE_X1 - B19_PROMENADE_X0, B19_FORECOURT_X1 - B19_FORECOURT_X0, WORLD_X_MAX])
	var approach_drift := 0.0
	var approach_samples := 0
	var sx := B19_PROMENADE_X0 + 0.5
	while sx < B19_PROMENADE_X1:
		var wp: Vector3 = b19_root.transform * Vector3(sx, 0.0, B19_PROMENADE_Z)
		var cp := _constrain_position(wp)
		approach_drift = maxf(approach_drift, Vector2(cp.x - wp.x, cp.z - wp.z).length())
		approach_samples += 1
		sx += 2.0
	var walk_start_world: Vector3 = b19_root.transform * Vector3(B19_PROMENADE_X0, 0.0, B19_PROMENADE_Z)
	_st_check("b19_approach_walkable_from_track", approach_drift < 0.001 and approach_samples > 60 and walk_start_world.x < 47.0 and walk_start_world.x > TRACK_R_OUT and walk_start_world.z > -42.0 and walk_start_world.z < 42.0, "samples=%d max_drift=%.4fm start_world=(%.2f,%.2f) track_east=%.2f" % [approach_samples, approach_drift, walk_start_world.x, walk_start_world.z, TRACK_R_OUT])

	var t_pose := _b19_visit_pose()
	var t_spawn_expected: Vector3 = t_pose.pos
	var t_spawn_local: Vector3 = b19_root.transform.affine_inverse() * t_spawn_expected
	var t_spawn_checked := _constrain_position(t_spawn_expected)
	_st_check("b19_tour_spawn_outside_clear", Vector2(t_spawn_checked.x - t_spawn_expected.x, t_spawn_checked.z - t_spawn_expected.z).length() < 0.001 and t_spawn_local.x - 47.78 >= 8.0 and t_spawn_local.x - 47.78 <= 15.0 and _b19_local_clear(Vector2(t_spawn_local.x, t_spawn_local.z)) and t_spawn_expected.x <= WORLD_X_MAX, "local=(%.2f,%.2f) outside_tower=%.2fm collider_drift=%.4f" % [t_spawn_local.x, t_spawn_local.z, t_spawn_local.x - 47.78, Vector2(t_spawn_checked.x - t_spawn_expected.x, t_spawn_checked.z - t_spawn_expected.z).length()])

	var p_screen_in: Vector3 = b19_root.transform * Vector3(6.70, 0.0, 0.0)
	var p_screen_out := _constrain_position(p_screen_in)
	var l_screen: Vector3 = b19_root.transform.affine_inverse() * p_screen_out
	var p_col_in: Vector3 = b19_root.transform * Vector3(8.90, 0.0, 14.0)
	var p_col_out := _constrain_position(p_col_in)
	var l_col: Vector3 = b19_root.transform.affine_inverse() * p_col_out
	var p_wall_in: Vector3 = b19_root.transform * Vector3(20.0, 0.0, -15.80)
	var p_wall_out := _constrain_position(p_wall_in)
	var l_wall: Vector3 = b19_root.transform.affine_inverse() * p_wall_out
	_st_check("b19_screen_solid_collision", Vector2(l_screen.x, l_screen.z).distance_to(Vector2(6.70, 0.0)) > 0.70 and l_screen.x >= 7.44 and not Rect2(6.16, -4.18, 0.97, 8.36).grow(B19_PLAYER_RADIUS - 0.02).has_point(Vector2(l_screen.x, l_screen.z)), "in_local(x=6.70,z=0) -> resolved_local(x=%.3f,z=%.3f)" % [l_screen.x, l_screen.z])
	_st_check("b19_column_solid_collision", Vector2(l_col.x, l_col.z).distance_to(Vector2(8.90, 14.0)) >= B19_PLAYER_RADIUS + 0.32 - 0.005, "column center -> dist=%.3f expected>=%.3f" % [Vector2(l_col.x, l_col.z).distance_to(Vector2(8.90, 14.0)), B19_PLAYER_RADIUS + 0.32])
	_st_check("b19_closed_wing_wall_collision", l_wall.z >= -16.05 + B19_PLAYER_RADIUS - 0.01 and absf(l_wall.z - (-16.05 + B19_PLAYER_RADIUS)) < 0.03, "near wall local z=-15.80 -> resolved z=%.3f (limit %.3f)" % [l_wall.z, -16.05 + B19_PLAYER_RADIUS])
	var pilotis_waypoints := [Vector2(25.79, 12.0), Vector2(25.79, 17.0), Vector2(28.80, 20.0), Vector2(28.80, 23.0), Vector2(28.80, 29.0), Vector2(28.80, 30.0)]
	var pilotis_clear := true
	var pilotis_drift := 0.0
	for wp2 in pilotis_waypoints:
		pilotis_clear = pilotis_clear and _b19_local_clear(wp2)
		var wpw: Vector3 = b19_root.transform * Vector3(wp2.x, 0.0, wp2.y)
		var wpc := _constrain_position(wpw)
		pilotis_drift = maxf(pilotis_drift, Vector2(wpc.x - wpw.x, wpc.z - wpw.z).length())
	_st_check("b19_pilotis_and_east_gate_walkable", pilotis_clear and pilotis_drift < 0.001 and _b19_local_clear(Vector2(49.2, 0.0)) and _b19_local_clear(Vector2(12.0, 4.0)), "waypoints=%d max_drift=%.4f columns=%d rects=%d" % [pilotis_waypoints.size(), pilotis_drift, b19_circle_blockers.size(), b19_rect_blockers.size()])

	# T：真实按键路径 → 淡出 → 参观位/34°镜头 → 再按恢复按前位置、朝向与默认 FOV
	toast_panel.visible = false
	live_toast_panel.visible = false
	_set_start_pose("exterior")
	await get_tree().process_frame
	await get_tree().process_frame
	var t_from_pos := player_pos
	var t_from_yaw := rad_to_deg(yaw)
	var t_from_pitch := rad_to_deg(pitch)
	var t_from_fov := camera.fov
	await _inject_key(KEY_T)
	await get_tree().create_timer(0.65).timeout
	var t_to_spawn := Vector2(player_pos.x - t_spawn_expected.x, player_pos.z - t_spawn_expected.z).length()
	var cam_fwd := -camera.global_transform.basis.z
	var look_vec := ((b19_root.transform * Vector3(6.88, 2.75, 0.0)) - camera.global_position).normalized()
	_st_check("b19_T_enter_tour_pose_and_fov", _b19_return_saved and mode == "exterior" and mouse_captured and t_to_spawn < 0.02 and absf(camera.fov - B19_TOUR_FOV) < 0.01 and cam_fwd.dot(look_vec) > 0.993 and _b19_ui_active and mode_label.text.contains("19号教学楼") and controls_label.text.contains("T 19号楼/操场") and toast_panel.visible and toast_label.text.contains("19号教学楼"), "pos=(%.2f,%.2f) spawn_err=%.3fm fov=%.1f aim_dot=%.4f label='%s' toast='%s'" % [player_pos.x, player_pos.z, t_to_spawn, camera.fov, cam_fwd.dot(look_vec), mode_label.text, toast_label.text])
	await get_tree().create_timer(0.20).timeout
	toast_panel.visible = false
	live_toast_panel.visible = false
	var shot_b19 := await _save_viewport_png(ProjectSettings.globalize_path("res://debug_capture/qa_b19_selftest_T.png"))
	_st_check("b19_T_capture_real_window", shot_b19.ok and int(shot_b19.width) >= 1600 and int(shot_b19.height) >= 900, "path=debug_capture/qa_b19_selftest_T.png %dx%d" % [int(shot_b19.width), int(shot_b19.height)])
	await _inject_key(KEY_T)
	await get_tree().create_timer(0.65).timeout
	var t_back_pos_err := Vector2(player_pos.x - t_from_pos.x, player_pos.z - t_from_pos.z).length()
	var t_back_yaw_err := absf(rad_to_deg(yaw) - t_from_yaw)
	var t_back_pitch_err := absf(rad_to_deg(pitch) - t_from_pitch)
	_st_check("b19_T_return_restores_pose_and_fov", not _b19_return_saved and not _b19_ui_active and t_back_pos_err < 0.01 and t_back_yaw_err < 0.01 and t_back_pitch_err < 0.01 and absf(camera.fov - t_from_fov) < 0.01 and absf(camera.fov - float(base_tuning.player.fov)) < 0.01 and mode_label.text.contains("操场") and toast_panel.visible and toast_label.text.contains("已返回"), "pos_err=%.4f yaw_err=%.4f pitch_err=%.4f fov=%.1f base_fov=%.1f label='%s'" % [t_back_pos_err, t_back_yaw_err, t_back_pitch_err, camera.fov, float(base_tuning.player.fov), mode_label.text])
	toast_panel.visible = false
	live_toast_panel.visible = false

	# 5) 回忆卡 Tab 开关
	_set_start_pose("exterior")
	await get_tree().create_timer(0.25).timeout
	await _inject_key(KEY_TAB)
	await get_tree().create_timer(0.15).timeout
	var mem_ok: bool = notes_open and memory_panel.visible and memory_title_label.text.contains("外景") and memory_note_label.text == str(tuning.notes.exterior_text)
	_st_check("memory_card_open", mem_ok, "visible=%s title=%s note_len=%d" % [str(memory_panel.visible), memory_title_label.text, memory_note_label.text.length()])
	toast_panel.visible = false
	live_toast_panel.visible = false
	var shot_mem := await _save_viewport_png(ProjectSettings.globalize_path("res://debug_capture/qa_memory_card.png"))
	_st_check("memory_card_capture", shot_mem.ok, "path=debug_capture/qa_memory_card.png")
	await _inject_key(KEY_TAB)
	await get_tree().create_timer(0.12).timeout
	_st_check("memory_card_close", not notes_open and not memory_panel.visible, "visible=%s" % str(memory_panel.visible))

	if tuning_override_arg == "":
		_st_check("tuning_override_required_for_time_tests", false, "selftest 需要 --tuning 指向可写覆盖文件")
	else:
		var original_text := _read_text_abs(tuning_watch_path)
		var old_title: String = str(tuning.title)
		var base_gym_x: float = float(base_tuning.exterior.gym_x)
		var live_gym_x: float = base_gym_x + 4.0

		# 6a) 时间/天气热预览：show_clock 开关
		_write_text_abs(tuning_watch_path, JSON.stringify({"time": {"show_clock": false}}) + "\n")
		await get_tree().create_timer(0.8).timeout
		_st_check("show_clock_toggle", not bool(tuning.time.show_clock) and not clock_label.visible and not period_label.visible, "clock_visible=%s period_visible=%s" % [str(clock_label.visible), str(period_label.visible)])

		# 6b) 06:30 清晨薄雾/日出
		_write_text_abs(tuning_watch_path, JSON.stringify({"time": {"override_hour": 6.5}}) + "\n")
		await get_tree().create_timer(0.95).timeout
		_st_check("time_0630_dawn", absf(clock_hour - 6.5) < 0.01 and str(weather_state.label) == "薄雾转晴" and str(atmo.period) == "清晨" and str(atmo.sun_source) == "sun" and float(atmo.light_energy) > 0.25 and float(atmo.light_energy) < 0.7 and float(atmo.fog_density) > 0.0035 and float(atmo.active_elevation_deg) > 1.0 and float(atmo.active_elevation_deg) < 9.0 and clock_label.visible and clock_label.text == "06:30 · 薄雾转晴", "clock='%s' period='%s' light=%.3f elev=%.1f fog=%.4f source=%s" % [clock_label.text, str(atmo.period), float(atmo.light_energy), float(atmo.active_elevation_deg), float(atmo.fog_density), str(atmo.sun_source)])

		# 6c) 10:30 晴朗
		_write_text_abs(tuning_watch_path, JSON.stringify({"time": {"override_hour": 10.5}}) + "\n")
		await get_tree().create_timer(0.9).timeout
		var sunny_light := float(atmo.light_energy)
		var sunny_sky: Color = atmo.sky_top
		_st_check("time_1030_sunny", absf(clock_hour - 10.5) < 0.01 and str(weather_state.label) == "晴间少云" and str(atmo.period) == "正午" and str(atmo.sun_source) == "sun" and sunny_light > 0.8 and float(atmo.rain) < 0.01 and not rain_mesh.visible and float(atmo.cloud_cover) < 0.25 and sunny_sky.b > sunny_sky.r and float(atmo.active_elevation_deg) > 55.0 and clock_label.text == "10:30 · 晴间少云", "light=%.3f elev=%.1f cloud=%.2f sky_top=%s" % [sunny_light, float(atmo.active_elevation_deg), float(atmo.cloud_cover), sunny_sky.to_html(false)])

		# 6d) 14:00 午后多云
		_write_text_abs(tuning_watch_path, JSON.stringify({"time": {"override_hour": 14.0}}) + "\n")
		await get_tree().create_timer(0.9).timeout
		var cloudy_light := float(atmo.light_energy)
		_st_check("time_1400_cloudy", absf(clock_hour - 14.0) < 0.01 and str(weather_state.label) == "多云" and str(atmo.period) == "午后" and float(atmo.cloud_cover) > 0.55 and float(atmo.cloud_cover) < 0.75 and float(atmo.rain) < 0.01 and not rain_mesh.visible and cloud_mesh.visible and cloudy_light < sunny_light - 0.12 and clock_label.text == "14:00 · 多云", "light=%.3f sunny=%.3f cloud=%.2f clouds_visible=%s" % [cloudy_light, sunny_light, float(atmo.cloud_cover), str(cloud_mesh.visible)])

		# 6e) 17:00 傍晚阵雨：雨丝可见、天空压暗、地面湿润、路灯亮起
		_write_text_abs(tuning_watch_path, JSON.stringify({"time": {"override_hour": 17.0}}) + "\n")
		await get_tree().create_timer(2.0).timeout
		var track_mat: StandardMaterial3D = mats["track_red"]
		var base_track := Color.html(str(tuning.exterior.track_red))
		var wet_dark: bool = track_mat.albedo_color.get_luminance() < base_track.get_luminance() * 0.82
		var wet_smooth: bool = track_mat.roughness < float(mat_base_roughness["track_red"]) * 0.55
		var lamp_ok: bool = float(atmo.lamp_factor) > 0.75 and lamp_lights[0].visible and (lamp_lights[0] as OmniLight3D).light_energy > 1.5 and lamp_lantern_mat.emission_energy_multiplier > 2.0
		_st_check("time_1700_rain", absf(clock_hour - 17.0) < 0.01 and str(weather_state.label) == "阵雨" and str(atmo.period) == "傍晚" and float(atmo.rain) > 0.85 and rain_mesh.visible and float(atmo.light_energy) < 0.12 and float(atmo.cloud_cover) > 0.9 and float(atmo.fog_density) > 0.0025 and clock_label.text == "17:00 · 阵雨" and period_label.text.contains("雨强"), "clock='%s' sub='%s' rain=%.2f light=%.3f fog=%.4f rain_mesh=%s" % [clock_label.text, period_label.text, float(atmo.rain), float(atmo.light_energy), float(atmo.fog_density), str(rain_mesh.visible)])
		_st_check("rain_wet_ground_materials", wetness > 0.72 and wet_dark and wet_smooth, "wetness=%.2f track_lum=%.3f base_lum=%.3f rough=%.2f base_rough=%.2f" % [wetness, track_mat.albedo_color.get_luminance(), base_track.get_luminance(), track_mat.roughness, float(mat_base_roughness["track_red"])])
		_st_check("rain_lamps_and_windows_on", lamp_ok and (mats["bldg_window"] as StandardMaterial3D).emission_energy_multiplier > 0.5, "lamp_factor=%.2f lamp_energy=%.2f emission=%.2f window_emission=%.2f" % [float(atmo.lamp_factor), (lamp_lights[0] as OmniLight3D).light_energy, lamp_lantern_mat.emission_energy_multiplier, (mats["bldg_window"] as StandardMaterial3D).emission_energy_multiplier])

		# 6f) 18:45 雨后晚霞：雨停、暖色地平线、地面仍湿、路灯/窗灯亮
		_write_text_abs(tuning_watch_path, JSON.stringify({"time": {"override_hour": 18.75}}) + "\n")
		await get_tree().create_timer(1.3).timeout
		var sunset_hor: Color = atmo.sky_horizon
		_st_check("time_1845_sunset_after_rain", absf(clock_hour - 18.75) < 0.01 and str(weather_state.label) == "阵雨转多云" and str(atmo.period) == "黄昏" and float(atmo.rain) < 0.03 and not rain_mesh.visible and str(atmo.sun_source) == "off" and float(atmo.light_energy) < 0.02 and sunset_hor.r > sunset_hor.b + 0.08 and float(atmo.lamp_factor) > 0.6 and clock_label.text == "18:45 · 阵雨转多云", "clock='%s' rain=%.2f source=%s light=%.3f horizon=%s lamp=%.2f" % [clock_label.text, float(atmo.rain), str(atmo.sun_source), float(atmo.light_energy), sunset_hor.to_html(false), float(atmo.lamp_factor)])
		_st_check("sunset_after_rain_wet", wetness > 0.45 and wetness < 0.78, "wetness=%.2f target=%.2f" % [wetness, float(weather_state.wet_target)])

		# 6g) 21:30 入夜：月亮为方向光、深蓝天空、路灯/窗灯、地面亮度可辨
		_write_text_abs(tuning_watch_path, JSON.stringify({"time": {"override_hour": 21.5}}) + "\n")
		await get_tree().create_timer(0.95).timeout
		var night_col: Color = atmo.light_color
		var night_sky: Color = atmo.sky_top
		_st_check("time_2130_night", absf(clock_hour - 21.5) < 0.01 and str(weather_state.label) == "少云" and str(atmo.period) == "入夜" and str(atmo.sun_source) == "moon" and night_col.b > night_col.r and float(atmo.light_energy) > 0.18 and float(atmo.light_energy) < 0.5 and float(atmo.night_factor) > 0.95 and float(atmo.lamp_factor) > 0.95 and (lamp_lights[0] as OmniLight3D).light_energy > 2.0 and night_sky.get_luminance() < 0.11 and float(atmo.ambient_energy) > 0.3 and not rain_mesh.visible and clock_label.text == "21:30 · 少云", "clock='%s' source=%s light=%.3f color=%s sky_top=%s(lum=%.3f) ambient=%.2f lamp=%.2f" % [clock_label.text, str(atmo.sun_source), float(atmo.light_energy), night_col.to_html(false), night_sky.to_html(false), night_sky.get_luminance(), float(atmo.ambient_energy), float(atmo.lamp_factor)])

		# 6h) 强制天气预览（固定 10:30 便于对比）：clear / rain / fog / overcast / partly_cloudy
		_write_text_abs(tuning_watch_path, JSON.stringify({"time": {"override_hour": 10.5}, "weather": {"mode": "clear"}}) + "\n")
		await get_tree().create_timer(0.9).timeout
		var clear_light := float(atmo.light_energy)
		var clear_fog := float(atmo.fog_density)
		_st_check("forced_clear", str(weather_state.label) == "晴朗" and str(atmo.get("weather_mode", "")) == "clear" and bool(atmo.forced) and clear_light > 0.88 and float(atmo.rain) < 0.01 and float(atmo.cloud_cover) == 0.0 and not cloud_mesh.visible and not rain_mesh.visible and period_label.text.contains("强制天气") and clock_label.text == "10:30 · 晴朗", "light=%.3f cloud_cover=%.2f label='%s' sub='%s'" % [clear_light, float(atmo.cloud_cover), str(weather_state.label), period_label.text])

		_write_text_abs(tuning_watch_path, JSON.stringify({"time": {"override_hour": 10.5}, "weather": {"mode": "rain"}}) + "\n")
		await get_tree().create_timer(2.1).timeout
		var forced_rain_light := float(atmo.light_energy)
		_st_check("forced_rain", str(weather_state.label) == "阵雨" and float(atmo.rain) > 0.85 and rain_mesh.visible and wetness > 0.72 and forced_rain_light < clear_light * 0.25 and clock_label.text == "10:30 · 阵雨" and period_label.text.contains("强制天气"), "rain=%.2f light=%.3f clear_light=%.3f wetness=%.2f label='%s'" % [float(atmo.rain), forced_rain_light, clear_light, wetness, clock_label.text])

		_write_text_abs(tuning_watch_path, JSON.stringify({"time": {"override_hour": 10.5}, "weather": {"mode": "fog"}}) + "\n")
		await get_tree().create_timer(0.9).timeout
		_st_check("forced_fog", str(weather_state.label) == "薄雾" and float(atmo.rain) < 0.01 and not rain_mesh.visible and float(atmo.fog_density) > clear_fog + 0.0045 and cloud_mesh.visible and clock_label.text == "10:30 · 薄雾", "fog=%.4f clear_fog=%.4f rain_visible=%s label='%s'" % [float(atmo.fog_density), clear_fog, str(rain_mesh.visible), clock_label.text])

		_write_text_abs(tuning_watch_path, JSON.stringify({"time": {"override_hour": 10.5}, "weather": {"mode": "overcast"}}) + "\n")
		await get_tree().create_timer(0.9).timeout
		var overcast_light := float(atmo.light_energy)
		_st_check("forced_overcast", str(weather_state.label) == "阴天" and float(atmo.overcast) > 0.8 and float(atmo.rain) < 0.01 and not rain_mesh.visible and cloud_mesh.visible and overcast_light < clear_light * 0.6, "overcast=%.2f light=%.3f clear_light=%.3f label='%s'" % [float(atmo.overcast), overcast_light, clear_light, str(weather_state.label)])

		_write_text_abs(tuning_watch_path, JSON.stringify({"time": {"override_hour": 10.5}, "weather": {"mode": "partly_cloudy"}}) + "\n")
		await get_tree().create_timer(0.9).timeout
		var partly_light := float(atmo.light_energy)
		_st_check("forced_partly_cloudy", str(weather_state.label) == "多云" and float(atmo.cloud_cover) > 0.45 and float(atmo.cloud_cover) < 0.65 and float(atmo.rain) < 0.01 and partly_light > overcast_light + 0.2 and cloud_mesh.visible, "cloud=%.2f light=%.3f overcast_light=%.3f label='%s'" % [float(atmo.cloud_cover), partly_light, overcast_light, str(weather_state.label)])

		_write_text_abs(tuning_watch_path, JSON.stringify({"time": {"override_hour": 10.5}, "weather": {"mode": "rain", "rain_intensity_scale": 0.5}}) + "\n")
		await get_tree().create_timer(1.35).timeout
		_st_check("rain_intensity_scale", absf(float(atmo.rain) - 0.475) < 0.02 and rain_mesh.visible and str(weather_state.label) == "阵雨", "rain=%.3f expected=0.475 visible=%s" % [float(atmo.rain), str(rain_mesh.visible)])

		# wet_ground=true 先淋湿，再 wet_ground=false 验证雨仍下但材质回干色
		_write_text_abs(tuning_watch_path, JSON.stringify({"time": {"override_hour": 10.5}, "weather": {"mode": "rain", "wet_ground": true}}) + "\n")
		await get_tree().create_timer(1.95).timeout
		_write_text_abs(tuning_watch_path, JSON.stringify({"time": {"override_hour": 10.5}, "weather": {"mode": "rain", "wet_ground": false}}) + "\n")
		await get_tree().create_timer(2.0).timeout
		var dry_track: StandardMaterial3D = mats["track_red"]
		_st_check("wet_ground_toggle", wetness < 0.08 and float(atmo.rain) > 0.85 and rain_mesh.visible and _st_color_close(dry_track.albedo_color, base_track, 0.012) and absf(dry_track.roughness - float(mat_base_roughness["track_red"])) < 0.03, "wetness=%.3f rain=%.2f albedo=%s base=%s rough=%.3f base_rough=%.3f" % [wetness, float(atmo.rain), dry_track.albedo_color.to_html(false), base_track.to_html(false), dry_track.roughness, float(mat_base_roughness["track_red"])])

		# 6i) time.enabled=false 静态 lighting 回退
		_write_text_abs(tuning_watch_path, JSON.stringify({"time": {"enabled": false, "override_hour": 10.5}, "weather": {"mode": "clear"}}) + "\n")
		await get_tree().create_timer(0.9).timeout
		var fb_top := Color.html(str(base_tuning.lighting.sky_top_color))
		_st_check("time_disabled_static_fallback", (not bool(tuning.time.enabled)) and (not bool(atmo.time_enabled)) and absf(float(atmo.light_energy) - float(base_tuning.lighting.sun_energy)) < 0.006 and _st_color_close(atmo.sky_top, fb_top, 0.006) and str(atmo.sun_source) == "sun" and not rain_mesh.visible and float(atmo.lamp_factor) < 0.03 and clock_label.text == "10:30 · 晴朗", "light=%.3f static=%.3f sky_top=%s static_top=%s source=%s" % [float(atmo.light_energy), float(base_tuning.lighting.sun_energy), (atmo.sky_top as Color).to_html(false), fb_top.to_html(false), str(atmo.sun_source)])

		# 6j) 热改 day_length_seconds 立即改变流速、不重置当前时刻
		_write_text_abs(tuning_watch_path, original_text)
		await get_tree().create_timer(0.85).timeout
		_st_reset_clock_defaults()
		await get_tree().create_timer(0.2).timeout
		var h_len0 := clock_hour
		_write_text_abs(tuning_watch_path, JSON.stringify({"time": {"day_length_seconds": 60.0}}) + "\n")
		await get_tree().create_timer(0.9).timeout
		var d_len := fposmod(clock_hour - h_len0, 24.0)
		_st_check("hot_reload_day_length_live", absf(float(tuning.time.day_length_seconds) - 60.0) < 0.001 and d_len > 0.16 and d_len < 0.5 and runtime_override_hour < 0.0 and not clock_paused_runtime, "day_length=%.0fs delta=%.3fh from_hour=%.3f" % [float(tuning.time.day_length_seconds), d_len, h_len0])

		# 6k) sync_system_clock 跟随系统本地时间
		_write_text_abs(tuning_watch_path, original_text)
		await get_tree().create_timer(0.85).timeout
		_st_reset_clock_defaults()
		_write_text_abs(tuning_watch_path, JSON.stringify({"time": {"sync_system_clock": true}}) + "\n")
		await get_tree().create_timer(0.85).timeout
		var sysdiff := absf(fposmod(clock_hour - _get_system_hour() + 12.0, 24.0) - 12.0)
		_st_check("sync_system_clock", bool(tuning.time.sync_system_clock) and sysdiff < 0.012 and period_label.text.contains("跟随系统"), "clock=%.3f system=%.3f diff=%.4fh sub='%s'" % [clock_hour, _get_system_hour(), sysdiff, period_label.text])

		# 恢复默认覆盖文件，重置时钟，再测主热加载（时钟不重置 + 旧功能保持）
		_write_text_abs(tuning_watch_path, original_text)
		await get_tree().create_timer(0.9).timeout
		_st_reset_clock_defaults()
		await get_tree().create_timer(0.25).timeout
		var hour_pre_hot := clock_hour
		var partial := {
			"title": "三亚中学校园互动原型 · 19号教学楼 · LIVE",
			"exterior": {"gym_x": live_gym_x, "field_stripe_count": 16, "field_green_a": "#3f9a58", "field_green_b": "#286d37"},
			"lighting": {"sun_energy": 1.25, "sun_azimuth_deg": 68.0, "sun_elevation_deg": 28.0, "sun_color": "#ffd2a0"},
			"notes": {"exterior_text": "LIVE RELOAD 热加载文案：正在修改参数，无需重启。"},
		}
		var w1 := _write_text_abs(tuning_watch_path, JSON.stringify(partial, "  ") + "\n")
		await get_tree().create_timer(0.95).timeout
		var ok_live: bool = w1 and is_equal_approx(float(tuning.lighting.sun_energy), 1.25) and is_equal_approx(float(tuning.exterior.gym_x), live_gym_x) and int(tuning.exterior.field_stripe_count) == 16 and stripe_nodes.size() == 16 and str(tuning.title).ends_with("LIVE") and live_toast_label.text.begins_with("LIVE RELOAD ✓") and memory_note_label.text.contains("热加载文案")
		_st_check("hot_reload_valid", ok_live, "cfg_sun=%.2f gym_x=%.2f stripes=%d toast=%s notes_live=%s" % [float(tuning.lighting.sun_energy), float(tuning.exterior.gym_x), stripe_nodes.size(), live_toast_label.text, str(memory_note_label.text.contains("热加载文案"))])
		var d_hot := fposmod(clock_hour - hour_pre_hot, 24.0)
		_st_check("hot_reload_preserves_clock", d_hot > 0.012 and d_hot < 0.09 and runtime_override_hour < 0.0 and not clock_paused_runtime, "hour %.3f→%.3f delta=%.4fh weather='%s'" % [hour_pre_hot, clock_hour, d_hot, str(weather_state.label)])
		var shot_live := await _save_viewport_png(ProjectSettings.globalize_path("res://debug_capture/qa_live_reload.png"))
		_st_check("hot_reload_toast_capture", shot_live.ok, "path=debug_capture/qa_live_reload.png")

		var keep_title: String = str(tuning.title)
		var keep_sun: float = float(tuning.lighting.sun_energy)
		var keep_gym: float = float(tuning.exterior.gym_x)
		_write_text_abs(tuning_watch_path, "{ \"lighting\": { \"sun_energy\": 2.0, ")
		await get_tree().create_timer(0.9).timeout
		var ok_err: bool = live_error != "" and live_toast_label.text.begins_with("Live JSON error") and is_equal_approx(float(tuning.lighting.sun_energy), keep_sun) and is_equal_approx(float(tuning.exterior.gym_x), keep_gym) and str(tuning.title) == keep_title
		_st_check("hot_reload_invalid_keeps_previous", ok_err, "error_count=%d live_error=%s cfg_sun_kept=%.2f" % [tuning_error_count, live_error, float(tuning.lighting.sun_energy)])
		var shot_err := await _save_viewport_png(ProjectSettings.globalize_path("res://debug_capture/qa_live_error.png"))
		_st_check("hot_reload_error_toast_capture", shot_err.ok, "path=debug_capture/qa_live_error.png")

		_write_text_abs(tuning_watch_path, JSON.stringify({"lighting": {"sun_energy": 2.0}, "exterior": {"not_a_real_key": 1}}) + "\n")
		await get_tree().create_timer(0.9).timeout
		var ok_unknown: bool = live_error.contains("未知键") and is_equal_approx(float(tuning.lighting.sun_energy), keep_sun)
		_st_check("hot_reload_unknown_key_rejected", ok_unknown, "live_error=%s cfg_sun_kept=%.2f" % [live_error, float(tuning.lighting.sun_energy)])

		_write_text_abs(tuning_watch_path, original_text)
		await get_tree().create_timer(0.95).timeout
		var ok_restore: bool = live_error == "" and is_equal_approx(float(tuning.lighting.sun_energy), float(base_tuning.lighting.sun_energy)) and str(tuning.title) == old_title and is_equal_approx(float(tuning.exterior.gym_x), base_gym_x) and memory_note_label.text == str(tuning.notes.exterior_text) and stripe_nodes.size() == int(tuning.exterior.field_stripe_count) and bool(tuning.time.enabled)
		_st_check("hot_reload_restore", ok_restore, "cfg_sun=%.2f gym_x=%.2f title_restored=%s stripes=%d time_enabled=%s" % [float(tuning.lighting.sun_energy), float(tuning.exterior.gym_x), str(str(tuning.title) == old_title), stripe_nodes.size(), str(bool(tuning.time.enabled))])
		# 恢复后回到默认外景起始位，并等 LIVE RELOAD 提示约 2.4s 自动消失，再给 F12 截图一个干净画面
		_set_start_pose("exterior")
		await get_tree().create_timer(2.65).timeout
		_st_check("live_toast_auto_hide", not live_toast_panel.visible, "toast_visible=%s after=2.65s" % str(live_toast_panel.visible))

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
	print("SELFTEST_RESULT checks=%d failures=%d pid=%d reload_count=%d error_count=%d clock=%.3f weather=%s" % [selftest_checks, selftest_failures, OS.get_process_id(), tuning_reload_count, tuning_error_count, clock_hour, str(atmo.get("weather_label", ""))])
	get_tree().quit(0 if selftest_failures == 0 else 1)
