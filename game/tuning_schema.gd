extends RefCounted
## 实时调参白名单与校验器：只接受 schema 中声明的键；非法 JSON / 未知键 / 越界值整份拒绝，保留上一份有效配置。

const SCHEMA := {
	"title": {"type": "string", "max_len": 120, "default": "三亚中学 · 体育馆互动原型 v0.1-dev"},
	"subtitle": {"type": "string", "max_len": 240, "default": "操场边的一栋赭红建筑，装着整个放学后的傍晚 · 第一人称可走 · 实时调参开发版"},
	"exterior": {
		"gym_x": {"type": "float", "min": -180.0, "max": 180.0, "default": -94.4},
		"gym_z": {"type": "float", "min": -120.0, "max": 120.0, "default": 13.5},
		"gym_yaw_deg": {"type": "float", "min": -360.0, "max": 360.0, "default": -6.4},
		"gym_scale_uniform": {"type": "float", "min": 0.5, "max": 1.8, "default": 1.0},
		"field_stripe_count": {"type": "int", "min": 2, "max": 30, "default": 12},
		"field_green_a": {"type": "color", "default": "#56a552"},
		"field_green_b": {"type": "color", "default": "#327a3d"},
		"track_red": {"type": "color", "default": "#b44b3b"},
		"line_white": {"type": "color", "default": "#f6f3e8"},
		"court_blue": {"type": "color", "default": "#3f80b0"},
		"paving_color": {"type": "color", "default": "#c3bcae"},
		"ground_green": {"type": "color", "default": "#5f9754"},
	},
	"lighting": {
		"sun_azimuth_deg": {"type": "float", "min": 0.0, "max": 360.0, "default": 35.0},
		"sun_elevation_deg": {"type": "float", "min": 3.0, "max": 88.0, "default": 39.0},
		"sun_energy": {"type": "float", "min": 0.0, "max": 5.0, "default": 0.85},
		"sun_color": {"type": "color", "default": "#fff0d6"},
		"sky_top_color": {"type": "color", "default": "#2a72c4"},
		"sky_horizon_color": {"type": "color", "default": "#b6dcf4"},
		"ambient_energy": {"type": "float", "min": 0.0, "max": 3.0, "default": 0.27},
		"fog_density": {"type": "float", "min": 0.0, "max": 0.03, "default": 0.0006},
		"exposure": {"type": "float", "min": 0.2, "max": 3.0, "default": 0.74},
	},
	"interior_lighting": {
		"ambient_energy": {"type": "float", "min": 0.0, "max": 3.0, "default": 0.30},
		"fill_energy": {"type": "float", "min": 0.0, "max": 10.0, "default": 1.05},
		"fill_color": {"type": "color", "default": "#eef3fb"},
		"tone_exposure": {"type": "float", "min": 0.2, "max": 3.0, "default": 0.82},
		"lamp_energy": {"type": "float", "min": 0.0, "max": 8.0, "default": 0.65},
	},
	"player": {
		"move_speed": {"type": "float", "min": 0.5, "max": 20.0, "default": 4.2},
		"sprint_multiplier": {"type": "float", "min": 1.0, "max": 4.0, "default": 1.9},
		"mouse_sensitivity": {"type": "float", "min": 0.01, "max": 1.0, "default": 0.13},
		"fov": {"type": "float", "min": 40.0, "max": 110.0, "default": 50.0},
		"eye_height": {"type": "float", "min": 1.0, "max": 2.2, "default": 1.7},
		"head_bob": {"type": "float", "min": 0.0, "max": 1.5, "default": 0.45},
	},
	"interior": {
		"light_scale": {"type": "float", "min": 0.0, "max": 4.0, "default": 1.0},
		"light_color": {"type": "color", "default": "#ffe8c8"},
	},
	"ui": {
		"show_hud": {"type": "bool", "default": true},
		"hud_opacity": {"type": "float", "min": 0.1, "max": 1.0, "default": 1.0},
	},
	"time": {
		"enabled": {"type": "bool", "default": true},
		"start_hour": {"type": "float", "min": 0.0, "max": 23.999, "default": 16.0},
		"day_length_seconds": {"type": "float", "min": 30.0, "max": 3600.0, "default": 900.0},
		"sync_system_clock": {"type": "bool", "default": false},
		"paused": {"type": "bool", "default": false},
		"override_hour": {"type": "float", "min": -1.0, "max": 24.0, "default": -1.0},
		"show_clock": {"type": "bool", "default": true},
	},
	"weather": {
		"mode": {"type": "enum", "options": ["auto", "clear", "partly_cloudy", "overcast", "rain", "fog"], "default": "auto"},
		"rain_intensity_scale": {"type": "float", "min": 0.0, "max": 2.0, "default": 1.0},
		"wet_ground": {"type": "bool", "default": true},
	},
	"notes": {
		"exterior_text": {"type": "string", "max_len": 800, "default": "赭红色的竖向格栅，把傍晚的阳光切成一条一条。记忆里的体育馆总是这样站在操场西边：跑步的脚步声、运动会广播里的名字，还有放学后迟迟不肯落下的篮球。\n\n这里将放你的照片与回忆……"},
		"interior_text": {"type": "string", "max_len": 800, "default": "推开东侧的门，木地板还留着白天的温度。红色中圈、蓝色场边、头顶的钢桁架和一排排暖白的灯——在这里投进过的球、喊过的加油，都还没有散场。\n\n这里将放你的照片与回忆……"},
	},
}


static func defaults() -> Dictionary:
	return _defaults_from(SCHEMA)


static func _defaults_from(section: Dictionary) -> Dictionary:
	var out := {}
	for key in section.keys():
		var spec = section[key]
		if spec is Dictionary and not spec.has("type"):
			out[key] = _defaults_from(spec)
		else:
			out[key] = spec.get("default")
	return out


## 用候选 JSON 覆盖 base（base 必须是完整有效配置）；成功返回完整新配置。
## 返回 {"ok": bool, "value": Dictionary, "error": String}。
static func overlay(candidate: Dictionary, base: Dictionary) -> Dictionary:
	var result := _overlay_section(candidate, SCHEMA, base, "")
	if not result.ok:
		return {"ok": false, "value": {}, "error": result.error}
	return {"ok": true, "value": result.value, "error": ""}


static func _overlay_section(candidate: Dictionary, schema: Dictionary, base: Dictionary, path: String) -> Dictionary:
	var out := base.duplicate(true)
	for raw_key in candidate.keys():
		if typeof(raw_key) != TYPE_STRING:
			return {"ok": false, "error": "键名必须是字符串（%s）" % (path if path != "" else "<root>")}
		var key: String = raw_key
		var full: String = key if path == "" else path + "." + key
		if not schema.has(key):
			return {"ok": false, "error": "未知键: " + full}
		var spec = schema[key]
		var value = candidate[key]
		if spec is Dictionary and not spec.has("type"):
			if typeof(value) != TYPE_DICTIONARY:
				return {"ok": false, "error": full + " 必须是对象"}
			var sub_base: Dictionary = base.get(key, _defaults_from(spec))
			var sub := _overlay_section(value, spec, sub_base, full)
			if not sub.ok:
				return sub
			out[key] = sub.value
		else:
			var checked := _check_leaf(value, spec, full)
			if not checked.ok:
				return checked
			out[key] = checked.value
	return {"ok": true, "value": out, "error": ""}


static func _check_leaf(value, spec: Dictionary, full: String) -> Dictionary:
	var kind: String = spec.type
	match kind:
		"float":
			if typeof(value) != TYPE_FLOAT and typeof(value) != TYPE_INT:
				return {"ok": false, "error": full + " 必须是数字"}
			var f := float(value)
			if not is_finite(f):
				return {"ok": false, "error": full + " 不是有限数字"}
			if f < float(spec.min) or f > float(spec.max):
				return {"ok": false, "error": "%s 超出范围 [%s, %s]" % [full, str(spec.min), str(spec.max)]}
			return {"ok": true, "value": f}
		"int":
			if typeof(value) != TYPE_INT and typeof(value) != TYPE_FLOAT:
				return {"ok": false, "error": full + " 必须是整数"}
			var n := float(value)
			if not is_finite(n) or not is_equal_approx(n, round(n)):
				return {"ok": false, "error": full + " 必须是整数"}
			var i := int(round(n))
			if i < int(spec.min) or i > int(spec.max):
				return {"ok": false, "error": "%s 超出范围 [%d, %d]" % [full, int(spec.min), int(spec.max)]}
			return {"ok": true, "value": i}
		"bool":
			if typeof(value) != TYPE_BOOL:
				return {"ok": false, "error": full + " 必须是 true 或 false"}
			return {"ok": true, "value": bool(value)}
		"enum":
			if typeof(value) != TYPE_STRING:
				return {"ok": false, "error": full + " 必须是字符串，可选：" + ", ".join(PackedStringArray(spec.options))}
			var sv: String = value
			if not spec.options.has(sv):
				return {"ok": false, "error": "%s 取值无效（可选：%s）" % [full, ", ".join(PackedStringArray(spec.options))]}
			return {"ok": true, "value": sv}
		"string":
			if typeof(value) != TYPE_STRING:
				return {"ok": false, "error": full + " 必须是字符串"}
			var s: String = value
			if s.length() > int(spec.max_len):
				return {"ok": false, "error": "%s 文本过长（上限 %d 字符）" % [full, int(spec.max_len)]}
			return {"ok": true, "value": s}
		"color":
			if typeof(value) != TYPE_STRING:
				return {"ok": false, "error": full + " 必须是 #RRGGBB 或 #RRGGBBAA 十六进制颜色"}
			var raw: String = (value as String).strip_edges()
			if not raw.begins_with("#") or (raw.length() != 7 and raw.length() != 9) or not Color.html_is_valid(raw):
				return {"ok": false, "error": full + " 不是合法颜色（例：#5aa251）"}
			var normalized: String = "#" + Color.html(raw).to_html(false).to_lower()
			return {"ok": true, "value": normalized}
	return {"ok": false, "error": full + " schema 类型未知"}


static func to_flat(d: Dictionary, prefix: String = "") -> Dictionary:
	var out := {}
	for key in d.keys():
		var v = d[key]
		var full: String = key if prefix == "" else prefix + "." + key
		if typeof(v) == TYPE_DICTIONARY:
			out.merge(to_flat(v, full))
		else:
			out[full] = v
	return out


static func diff_keys(old_d: Dictionary, new_d: Dictionary) -> Array:
	var a := to_flat(old_d)
	var b := to_flat(new_d)
	var changed := []
	for k in b.keys():
		if not a.has(k) or str(a[k]) != str(b[k]):
			changed.append(k)
	return changed
