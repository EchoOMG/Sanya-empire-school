extends Node3D
## 远程同学化身管理：低模校园小人（胶囊躯干 + 头 + 四肢 + 书包）、用户名 hash 配色、billboard 名字标签。
## 只做视觉与插值；不参与碰撞，不阻挡玩家。所有坐标直接使用中继下发的 pos（与发送端一致）。

const SNAP_DISTANCE_M := 4.0
const POS_XZ_LIMIT := 1000.0
const POS_Y_MIN := -100.0
const POS_Y_MAX := 1000.0

var font: Font = null
var avatars: Dictionary = {}  # userId(int) -> avatar dict
var self_id: int = 0

var _mesh_leg: CapsuleMesh
var _mesh_arm: CapsuleMesh
var _mesh_torso: CapsuleMesh
var _mesh_head: SphereMesh
var _mesh_hair: SphereMesh
var _mesh_eye: SphereMesh
var _mesh_shoe: BoxMesh
var _mesh_bag: BoxMesh
var _mesh_mouth: BoxMesh


func setup(ui_font: Font) -> void:
	font = ui_font
	_mesh_leg = CapsuleMesh.new()
	_mesh_leg.radius = 0.088
	_mesh_leg.height = 0.76
	_mesh_leg.radial_segments = 8
	_mesh_leg.rings = 4
	_mesh_arm = CapsuleMesh.new()
	_mesh_arm.radius = 0.068
	_mesh_arm.height = 0.60
	_mesh_arm.radial_segments = 8
	_mesh_arm.rings = 4
	_mesh_torso = CapsuleMesh.new()
	_mesh_torso.radius = 0.235
	_mesh_torso.height = 0.68
	_mesh_torso.radial_segments = 12
	_mesh_torso.rings = 5
	_mesh_head = SphereMesh.new()
	_mesh_head.radius = 0.155
	_mesh_head.height = 0.31
	_mesh_head.radial_segments = 16
	_mesh_head.rings = 8
	_mesh_hair = SphereMesh.new()
	_mesh_hair.radius = 0.168
	_mesh_hair.height = 0.22
	_mesh_hair.radial_segments = 16
	_mesh_hair.rings = 8
	_mesh_eye = SphereMesh.new()
	_mesh_eye.radius = 0.023
	_mesh_eye.height = 0.046
	_mesh_eye.radial_segments = 8
	_mesh_eye.rings = 4
	_mesh_shoe = BoxMesh.new()
	_mesh_shoe.size = Vector3(0.155, 0.085, 0.255)
	_mesh_bag = BoxMesh.new()
	_mesh_bag.size = Vector3(0.255, 0.32, 0.125)
	_mesh_mouth = BoxMesh.new()
	_mesh_mouth.size = Vector3(0.075, 0.018, 0.022)


static func _name_hash(name: String) -> int:
	var h: int = 5381
	for i in range(name.length()):
		h = ((h * 131) + name.unicode_at(i)) & 0x7fffffff
	return h


static func color_for(name: String) -> Color:
	# 用户名 hash → 色相；固定饱和度/明度，保证每位同学颜色稳定且通常互不相同。
	var hue := float(_name_hash(name) % 360) / 360.0
	return Color.from_hsv(hue, 0.62, 0.84)


func _mat(color: Color, roughness: float = 0.86, emission: bool = false) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = color
	m.roughness = roughness
	m.metallic = 0.0
	if emission:
		m.emission_enabled = true
		m.emission = color
		m.emission_energy_multiplier = 0.25
	return m


func _mi(parent: Node3D, mesh: Mesh, mat: Material, pos: Vector3, scl: Vector3 = Vector3.ONE) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.material_override = mat
	mi.position = pos
	mi.scale = scl
	parent.add_child(mi)
	return mi


func _build_avatar(user_id: int, uname: String) -> Dictionary:
	var h := _name_hash(uname)
	var primary := color_for(uname)
	var sleeve := primary.darkened(0.18)
	var pants := Color.from_hsv(fposmod(float(h % 360) / 360.0 + 0.55, 1.0), 0.34, 0.30)
	var shoes := Color(0.085, 0.095, 0.115)
	var skin_palette := [Color("#f1c9a5"), Color("#e8b98f"), Color("#d9a77f"), Color("#f3d3b5")]
	var hair_palette := [Color("#2b2320"), Color("#3b2a20"), Color("#1f1c1a"), Color("#4a3426")]
	var bag_palette := [Color("#3a4f6b"), Color("#6b3a4f"), Color("#4f6b3a"), Color("#6b5a3a")]
	var skin: Color = skin_palette[h % skin_palette.size()]
	var hair: Color = hair_palette[(h / 7) % hair_palette.size()]
	var bag: Color = bag_palette[(h / 13) % bag_palette.size()]
	var mat_primary := _mat(primary)
	var mat_sleeve := _mat(sleeve)
	var mat_pants := _mat(pants)
	var mat_shoes := _mat(shoes, 0.7)
	var mat_skin := _mat(skin, 0.72)
	var mat_hair := _mat(hair, 0.9)
	var mat_bag := _mat(bag, 0.8)
	var mat_eye := _mat(Color(0.06, 0.055, 0.06), 0.4)
	var mat_mouth := _mat(skin.darkened(0.38), 0.7)

	var root := Node3D.new()
	root.name = "RemoteAvatar_%d" % user_id
	add_child(root)
	var visual := Node3D.new()
	visual.name = "Visual"
	root.add_child(visual)

	# 腿：髋部 pivot + 胶囊小腿/裤腿 + 鞋（行走时绕 X 前后摆）
	var leg_l := Node3D.new(); leg_l.name = "LegL"; leg_l.position = Vector3(-0.105, 0.80, 0.0); visual.add_child(leg_l)
	_mi(leg_l, _mesh_leg, mat_pants, Vector3(0.0, -0.38, 0.0))
	_mi(leg_l, _mesh_shoe, mat_shoes, Vector3(0.0, -0.758, -0.045))
	var leg_r := Node3D.new(); leg_r.name = "LegR"; leg_r.position = Vector3(0.105, 0.80, 0.0); visual.add_child(leg_r)
	_mi(leg_r, _mesh_leg, mat_pants, Vector3(0.0, -0.38, 0.0))
	_mi(leg_r, _mesh_shoe, mat_shoes, Vector3(0.0, -0.758, -0.045))

	# 躯干（校服色）
	var torso := Node3D.new(); torso.name = "Torso"; torso.position = Vector3(0.0, 1.04, 0.0); visual.add_child(torso)
	_mi(torso, _mesh_torso, mat_primary, Vector3.ZERO, Vector3(1.0, 1.0, 0.78))
	# 衣领/拉链细条，增加辨识度
	_mi(torso, _mesh_mouth, _mat(Color(1.0, 1.0, 1.0).lerp(primary, 0.35), 0.7), Vector3(0.0, 0.12, -0.185), Vector3(0.55, 5.0, 0.4))

	# 手臂：肩部 pivot + 胶囊袖
	var arm_l := Node3D.new(); arm_l.name = "ArmL"; arm_l.position = Vector3(-0.305, 1.28, 0.0); visual.add_child(arm_l)
	_mi(arm_l, _mesh_arm, mat_sleeve, Vector3(0.0, -0.29, 0.0))
	_mi(arm_l, _mesh_eye, mat_skin, Vector3(0.0, -0.60, 0.0), Vector3(1.45, 1.45, 1.45))  # 手
	var arm_r := Node3D.new(); arm_r.name = "ArmR"; arm_r.position = Vector3(0.305, 1.28, 0.0); visual.add_child(arm_r)
	_mi(arm_r, _mesh_arm, mat_sleeve, Vector3(0.0, -0.29, 0.0))
	_mi(arm_r, _mesh_eye, mat_skin, Vector3(0.0, -0.60, 0.0), Vector3(1.45, 1.45, 1.45))

	# 头 + 头发 + 眼睛 + 嘴（面向 -Z，与 yaw=0 的玩家 forward 一致）
	_mi(visual, _mesh_head, mat_skin, Vector3(0.0, 1.525, 0.0)).name = "Head"
	_mi(visual, _mesh_hair, mat_hair, Vector3(0.0, 1.615, 0.022), Vector3(1.02, 0.78, 1.02)).name = "Hair"
	_mi(visual, _mesh_eye, mat_eye, Vector3(-0.052, 1.54, -0.138))
	_mi(visual, _mesh_eye, mat_eye, Vector3(0.052, 1.54, -0.138))
	_mi(visual, _mesh_mouth, mat_mouth, Vector3(0.0, 1.468, -0.146))

	# 书包（背在身后 +Z）
	_mi(visual, _mesh_bag, mat_bag, Vector3(0.0, 1.03, 0.205)).name = "Backpack"
	_mi(visual, _mesh_mouth, _mat(bag.lightened(0.25), 0.7), Vector3(0.0, 1.13, 0.273), Vector3(1.6, 0.9, 1.0))

	# 头顶用户名标签（ASCII，billboard，始终先按世界空间定位在头顶）
	var label := Label3D.new()
	label.name = "NameLabel"
	label.text = uname
	if font != null:
		label.font = font
	label.font_size = 48
	label.pixel_size = 0.0052
	label.position = Vector3(0.0, 1.98, 0.0)
	label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	label.shaded = false
	label.double_sided = true
	label.no_depth_test = false
	label.modulate = Color(1.0, 0.965, 0.88)
	label.outline_size = 12
	label.outline_modulate = Color(0.025, 0.045, 0.075, 1.0)
	label.alpha_cut = Label3D.ALPHA_CUT_DISABLED
	label.render_priority = 4
	visual.add_child(label)

	return {
		"root": root, "visual": visual, "label": label,
		"leg_l": leg_l, "leg_r": leg_r, "arm_l": arm_l, "arm_r": arm_r,
		"name": uname, "target_pos": Vector3.ZERO, "cur_pos": Vector3.ZERO,
		"target_yaw": 0.0, "cur_yaw": 0.0, "anim": "idle", "phase": float(h % 17) * 0.37,
		"ttl": 0.0, "last_seq": 0,
	}


func set_self_id(id: int) -> void:
	self_id = id
	if self_id > 0 and avatars.has(self_id):
		remove_peer(self_id)


func apply_room_snapshot(p_self_id: int, _members: Array, states: Array) -> void:
	self_id = p_self_id
	clear_all()
	for st in states:
		if typeof(st) != TYPE_DICTIONARY:
			continue
		var id := int(st.get("id", 0))
		if id <= 0 or id == self_id:
			continue
		var state: Variant = st.get("state", null)
		if typeof(state) != TYPE_DICTIONARY:
			continue
		_apply_state_dict(id, str(st.get("name", "")), state)


func apply_state(from_id: int, name: String, seq: int, pos: Vector3, yaw_deg: float, anim: String) -> void:
	_apply_state_values(from_id, name, seq, pos, yaw_deg, anim)


func _apply_state_dict(from_id: int, name: String, state: Dictionary) -> void:
	var raw_pos: Variant = state.get("pos", null)
	if typeof(raw_pos) != TYPE_ARRAY or (raw_pos as Array).size() != 3:
		return
	var arr: Array = raw_pos
	for v in arr:
		if typeof(v) != TYPE_FLOAT and typeof(v) != TYPE_INT:
			return
	var pos := Vector3(float(arr[0]), float(arr[1]), float(arr[2]))
	_apply_state_values(from_id, name, int(state.get("seq", 0)), pos, float(state.get("yaw", 0.0)), str(state.get("anim", "idle")))


func _apply_state_values(from_id: int, name: String, seq: int, pos: Vector3, yaw_deg: float, anim: String) -> void:
	if from_id <= 0 or from_id == self_id or not pos.is_finite():
		return
	if absf(pos.x) > POS_XZ_LIMIT or absf(pos.z) > POS_XZ_LIMIT or pos.y < POS_Y_MIN or pos.y > POS_Y_MAX:
		return
	if yaw_deg != yaw_deg:  # NaN guard
		yaw_deg = 0.0
	if anim != "walk":
		anim = "idle"
	if name == "":
		name = "Player_%d" % from_id
	var a: Dictionary
	var created := false
	if not avatars.has(from_id):
		a = _build_avatar(from_id, name)
		avatars[from_id] = a
		created = true
		a["cur_pos"] = pos
		a["target_pos"] = pos
		a["cur_yaw"] = deg_to_rad(yaw_deg)
		a["target_yaw"] = deg_to_rad(yaw_deg)
		a["anim"] = anim
		a["last_seq"] = seq
		(a["root"] as Node3D).position = pos
		(a["root"] as Node3D).rotation.y = deg_to_rad(yaw_deg)
		print("ONLINE_AVATAR_CREATED user=%s id=%d seq=%d pos=(%.2f,%.2f,%.2f) yaw=%.1f anim=%s" % [name, from_id, seq, pos.x, pos.y, pos.z, yaw_deg, anim])
		return
	a = avatars[from_id]
	if seq > 0 and seq <= int(a.get("last_seq", 0)):
		return  # 丢弃重复或乱序到达的陈旧 state，避免旧位置覆盖新目标
	if str(a["name"]) != name:
		a["name"] = name
		(a["label"] as Label3D).text = name
	var prev_anim := str(a["anim"])
	var dist := (a["cur_pos"] as Vector3).distance_to(pos)
	if dist > SNAP_DISTANCE_M:
		a["cur_pos"] = pos
		a["target_pos"] = pos
		a["cur_yaw"] = deg_to_rad(yaw_deg)
		a["target_yaw"] = deg_to_rad(yaw_deg)
		(a["root"] as Node3D).position = pos
		(a["root"] as Node3D).rotation.y = deg_to_rad(yaw_deg)
		print("ONLINE_AVATAR_SNAP user=%s id=%d seq=%d dist=%.1f pos=(%.2f,%.2f,%.2f)" % [name, from_id, seq, dist, pos.x, pos.y, pos.z])
	else:
		a["target_pos"] = pos
		a["target_yaw"] = deg_to_rad(yaw_deg)
	a["anim"] = anim
	a["last_seq"] = seq
	if created or prev_anim != anim:
		print("ONLINE_AVATAR_ANIM user=%s id=%d anim=%s seq=%d" % [name, from_id, anim, seq])


func remove_peer(user_id: int) -> void:
	if not avatars.has(user_id):
		return
	var a: Dictionary = avatars[user_id]
	var nm := str(a["name"])
	var root: Node3D = a["root"]
	root.queue_free()
	avatars.erase(user_id)
	print("ONLINE_AVATAR_REMOVED user=%s id=%d" % [nm, user_id])


func clear_all() -> void:
	var n := avatars.size()
	if n == 0:
		return
	for id in avatars.keys():
		var a: Dictionary = avatars[id]
		var root: Node3D = a["root"]
		if is_instance_valid(root):
			root.queue_free()
	avatars.clear()
	print("ONLINE_AVATARS_CLEARED count=%d" % n)


func avatar_count() -> int:
	return avatars.size()


func debug_snapshot() -> Dictionary:
	var out: Dictionary = {}
	for id in avatars.keys():
		var a: Dictionary = avatars[id]
		out[int(id)] = {
			"name": str(a["name"]), "cur_pos": a["cur_pos"], "target_pos": a["target_pos"],
			"cur_yaw": float(a["cur_yaw"]), "target_yaw": float(a["target_yaw"]),
			"anim": str(a["anim"]), "phase": float(a["phase"]), "label_text": (a["label"] as Label3D).text,
			"visible": (a["root"] as Node3D).visible, "children": (a["root"] as Node3D).get_child_count(),
		}
	return out


func _process(delta: float) -> void:
	var pos_alpha := 1.0 - exp(-11.0 * delta)
	var yaw_alpha := 1.0 - exp(-13.0 * delta)
	for id in avatars.keys():
		var a: Dictionary = avatars[id]
		var cur: Vector3 = a["cur_pos"]
		var tgt: Vector3 = a["target_pos"]
		cur = cur.lerp(tgt, pos_alpha)
		a["cur_pos"] = cur
		var cy: float = a["cur_yaw"]
		cy = lerp_angle(cy, float(a["target_yaw"]), yaw_alpha)
		a["cur_yaw"] = cy
		var root: Node3D = a["root"]
		root.position = cur
		root.rotation.y = cy
		var visual: Node3D = a["visual"]
		var leg_l: Node3D = a["leg_l"]
		var leg_r: Node3D = a["leg_r"]
		var arm_l: Node3D = a["arm_l"]
		var arm_r: Node3D = a["arm_r"]
		var ttl: float = float(a["ttl"]) + delta
		var ph: float = float(a["phase"])
		if str(a["anim"]) == "walk":
			ph += delta * 8.4
			ttl += delta
			var sw := sin(ph)
			leg_l.rotation.x = sw * 0.62
			leg_r.rotation.x = -sw * 0.62
			arm_l.rotation.x = -sw * 0.50
			arm_r.rotation.x = sw * 0.50
			arm_l.rotation.z = 0.06
			arm_r.rotation.z = -0.06
			visual.position.y = absf(cos(ph)) * 0.036
			visual.rotation.z = sin(ph) * 0.02
		else:
			ph += delta * 2.1
			ttl += delta
			var br := sin(ph)
			leg_l.rotation.x = move_toward(leg_l.rotation.x, 0.0, delta * 4.0)
			leg_r.rotation.x = move_toward(leg_r.rotation.x, 0.0, delta * 4.0)
			arm_l.rotation.x = br * 0.035
			arm_r.rotation.x = -br * 0.035
			arm_l.rotation.z = 0.05 + br * 0.012
			arm_r.rotation.z = -0.05 - br * 0.012
			visual.position.y = 0.008 + br * 0.012
			visual.rotation.z = move_toward(visual.rotation.z, 0.0, delta * 1.5)
		a["phase"] = ph
		a["ttl"] = ttl
