@tool
extends RefCounted

## Turns what an AI client sends (JSON) into Godot values, and sets properties.
##
## A value that cannot be understood is an error. It must never become 0, white
## or the origin: the property would lose what it held, and the caller would be
## told that all went well.

const _COMPONENTS := {
	TYPE_VECTOR2: ["x", "y"], TYPE_VECTOR2I: ["x", "y"],
	TYPE_VECTOR3: ["x", "y", "z"], TYPE_VECTOR3I: ["x", "y", "z"],
	TYPE_VECTOR4: ["x", "y", "z", "w"], TYPE_VECTOR4I: ["x", "y", "z", "w"],
	TYPE_QUATERNION: ["x", "y", "z", "w"],
	TYPE_RECT2: ["x", "y", "width", "height"], TYPE_RECT2I: ["x", "y", "width", "height"],
	TYPE_COLOR: ["r", "g", "b", "a"],
}

## Packed arrays and the type of their elements.
const _PACKED := {
	TYPE_PACKED_BYTE_ARRAY: TYPE_INT, TYPE_PACKED_INT32_ARRAY: TYPE_INT, TYPE_PACKED_INT64_ARRAY: TYPE_INT,
	TYPE_PACKED_FLOAT32_ARRAY: TYPE_FLOAT, TYPE_PACKED_FLOAT64_ARRAY: TYPE_FLOAT,
	TYPE_PACKED_STRING_ARRAY: TYPE_STRING, TYPE_PACKED_VECTOR2_ARRAY: TYPE_VECTOR2,
	TYPE_PACKED_VECTOR3_ARRAY: TYPE_VECTOR3, TYPE_PACKED_COLOR_ARRAY: TYPE_COLOR,
	TYPE_PACKED_VECTOR4_ARRAY: TYPE_VECTOR4,
}


static func _ok(value: Variant) -> Dictionary:
	return {"ok": true, "value": value, "error": ""}


static func _no(value: Variant, what: String) -> Dictionary:
	return {"ok": false, "value": null, "error": "cannot read %s as %s" % [JSON.stringify(serialize_value(value)).left(120), what]}


## {ok, value, error}. TYPE_NIL means: no type is known, take what it looks like.
static func convert_value(value: Variant, target_type: int = TYPE_NIL) -> Dictionary:
	if target_type == TYPE_NIL:
		return _guess(value)
	if value == null:
		if target_type == TYPE_OBJECT:
			return _ok(null)
		return _no(value, type_string(target_type))
	if typeof(value) == target_type and not target_type in [TYPE_ARRAY, TYPE_DICTIONARY]:
		return _ok(value)

	# Some clients send objects as their JSON text.
	if value is String and not target_type in [TYPE_STRING, TYPE_STRING_NAME, TYPE_NODE_PATH, TYPE_OBJECT]:
		var text := (value as String).strip_edges()
		if (text.begins_with("{") and text.ends_with("}")) or (text.begins_with("[") and text.ends_with("]")):
			var json := JSON.new()
			if json.parse(text) == OK:
				value = json.data

	match target_type:
		TYPE_BOOL:
			if value is bool or value is int or value is float:
				return _ok(bool(value))
			if value is String:
				var word := (value as String).strip_edges().to_lower()
				if word in ["true", "1", "yes", "on"]:
					return _ok(true)
				if word in ["false", "0", "no", "off"]:
					return _ok(false)
			return _no(value, "true or false")
		TYPE_INT:
			var number: Variant = _number(value)
			# Exactly: is_equal_approx() takes 100000.5 for a whole number.
			if number == null or (number is float and (not is_finite(number) or number != roundf(number))):
				return _no(value, "a whole number")
			return _ok(int(number) if number is int else int(roundf(number)))
		TYPE_FLOAT:
			var number: Variant = _number(value)
			return _no(value, "a number") if number == null else _ok(float(number))
		TYPE_STRING, TYPE_STRING_NAME, TYPE_NODE_PATH:
			if value is Array or value is Dictionary or value is Object:
				return _no(value, "text")
			# JSON has one kind of number, which Godot reads as a float: a score of 100
			# would be shown as "100.0".
			if value is float and value == floorf(value) and absf(value) < 1e15:
				value = int(value)
			match target_type:
				TYPE_STRING_NAME: return _ok(StringName(str(value)))
				TYPE_NODE_PATH: return _ok(NodePath(str(value)))
			return _ok(str(value))
		TYPE_COLOR:
			return _color(value)
		TYPE_ARRAY:
			return _ok(value) if value is Array else _no(value, "a list")
		TYPE_DICTIONARY:
			return _ok(value) if value is Dictionary else _no(value, "an object")
		TYPE_OBJECT:
			if value is Object:
				return _ok(value)
			if value is String:
				var path: String = value
				if (path.begins_with("res://") or path.begins_with("uid://")) and ResourceLoader.exists(path):
					var resource := ResourceLoader.load(path)
					if resource != null:
						return _ok(resource)
			return _no(value, "a resource: it needs the res:// path of a file that loads")
	if _COMPONENTS.has(target_type):
		return _components(value, target_type)
	if _PACKED.has(target_type):
		if value is Array:
			var items := convert_items(value, _PACKED[target_type])
			return _ok(type_convert(items["value"], target_type)) if items["ok"] else items
	# Transform3D(...), Basis(...), PackedVector2Array(...) as Godot writes them.
	# Only with the name of the type in front: str_to_var can also make objects.
	if value is String and (value as String).strip_edges().begins_with(type_string(target_type) + "("):
		var parsed: Variant = str_to_var((value as String).strip_edges())
		if typeof(parsed) == target_type:
			return _ok(parsed)
	return _no(value, "%s; write it as Godot does: %s" % [type_string(target_type), var_to_str(type_convert(null, target_type)).left(80)])


## Every item of a list, or the first one that cannot be read.
static func convert_items(items: Array, type: int) -> Dictionary:
	var out: Array = []
	for i in items.size():
		var one := convert_value(items[i], type)
		if not one["ok"]:
			one["error"] = "item %d: %s" % [i, one["error"]]
			return one
		out.append(one["value"])
	return _ok(out)


## Godot makes an empty list out of one with a single item of the wrong class.
static func _fitting_items(items: Array, builtin: int, wanted_class: StringName, script: Script) -> Dictionary:
	if builtin != TYPE_OBJECT:
		return _ok(items)
	var needed := str(wanted_class)
	if script != null:
		needed = str(script.get_global_name()) if not script.get_global_name().is_empty() else script.resource_path
	for i in items.size():
		var item: Object = items[i]
		if item == null:
			continue
		var own: Script = item.get_script()
		var fits := wanted_class.is_empty() or item.is_class(wanted_class)
		if fits and script != null:
			var base := own
			while base != null and base != script:
				base = base.get_base_script()
			fits = base != null
		if not fits:
			var kind := str(own.get_global_name()) if own != null and not own.get_global_name().is_empty() else item.get_class()
			return {"ok": false, "value": null, "error": "item %d: a %s does not fit, it needs %s" % [i, kind, needed]}
	return _ok(items)


## A dictionary with the types of `like`. Godot makes an empty one out of one with a
## single key or value of the wrong type, and the game finds nothing in it.
static func _typed_dictionary(value: Dictionary, like: Dictionary) -> Dictionary:
	var keys := value.keys()
	var values := value.values()
	if like.is_typed_key():
		var read := convert_items(keys, like.get_typed_key_builtin())
		if read["ok"]:
			read = _fitting_items(read["value"], like.get_typed_key_builtin(), like.get_typed_key_class_name(), like.get_typed_key_script())
		if not read["ok"]:
			return {"ok": false, "value": null, "error": "a key does not fit: " + read["error"]}
		keys = read["value"]
	if like.is_typed_value():
		for i in values.size():
			var read := convert_value(values[i], like.get_typed_value_builtin())
			if read["ok"]:
				read = _fitting_items([read["value"]], like.get_typed_value_builtin(), like.get_typed_value_class_name(), like.get_typed_value_script())
				if read["ok"]:
					read = _ok(read["value"][0])
			if not read["ok"]:
				return {"ok": false, "value": null, "error": "key %s: %s" % [JSON.stringify(serialize_value(keys[i])), str(read["error"]).trim_prefix("item 0: ")]}
			values[i] = read["value"]
	var out := {}
	for i in keys.size():
		if out.has(keys[i]):
			return {"ok": false, "value": null, "error": "two keys are the same as %s: %s" % [type_string(like.get_typed_key_builtin()), str(keys[i])]}
		out[keys[i]] = values[i]
	var typed := Dictionary(out, like.get_typed_key_builtin(), like.get_typed_key_class_name(), like.get_typed_key_script(),
		like.get_typed_value_builtin(), like.get_typed_value_class_name(), like.get_typed_value_script())
	if typed.size() != out.size():
		return {"ok": false, "value": null, "error": "Godot did not take these entries for a %s" % var_to_str(like).get_slice("(", 0)}
	return _ok(typed)


static func _guess(value: Variant) -> Dictionary:
	if not value is String:
		return _ok(value)
	var s: String = value
	if s == "true" or s == "false":
		return _ok(s == "true")
	if s.is_valid_int():
		return _ok(s.to_int())
	if s.is_valid_float():
		return _ok(s.to_float())
	if s.begins_with("#"):
		return _color(s) if Color.html_is_valid(s) else _ok(s)
	for type: int in [TYPE_COLOR, TYPE_VECTOR2, TYPE_VECTOR2I, TYPE_VECTOR3, TYPE_VECTOR3I, TYPE_RECT2, TYPE_RECT2I, TYPE_VECTOR4, TYPE_VECTOR4I, TYPE_QUATERNION, TYPE_TRANSFORM2D, TYPE_TRANSFORM3D, TYPE_BASIS]:
		if s.begins_with(type_string(type) + "("):
			return convert_value(s, type)
	if (s.begins_with("res://") or s.begins_with("uid://")) and ResourceLoader.exists(s):
		return convert_value(s, TYPE_OBJECT)
	return _ok(s)


static func _number(value: Variant) -> Variant:
	if value is int or value is float:
		return value
	if value is bool:
		return int(value)
	if value is String:
		var s := (value as String).strip_edges()
		if s.is_valid_int():
			return s.to_int()
		if s.is_valid_float():
			return s.to_float()
		if s.to_lower() in ["inf", "-inf"]:
			return -INF if s.begins_with("-") else INF
	return null


static func _components(value: Variant, type: int) -> Dictionary:
	var names: Array = _COMPONENTS[type]
	var what := "%s with the numbers %s" % [type_string(type), ", ".join(PackedStringArray(names))]
	var parts: Array = []
	# Vector2 for Vector2i and the like
	if type_string(typeof(value)).trim_suffix("i") == type_string(type).trim_suffix("i"):
		return _ok(type_convert(value, type))
	if value is Dictionary:
		var dict: Dictionary = value
		for name: String in names:
			var key := name
			if not dict.has(key) and name in ["width", "height"]:
				key = name.left(1)
			if not dict.has(key):
				return _no(value, what)
			parts.append(dict[key])
	elif value is Array:
		parts = value
	elif value is String:
		var s := (value as String).strip_edges()
		var open := s.find("(")
		if open >= 0 and s.ends_with(")"):
			# "Vector2(1, 2)" also where a Vector2i is wanted, and "(1, 2)"
			if not s.left(open) in ["", type_string(type), type_string(type).trim_suffix("i"), type_string(type) + "i"]:
				return _no(value, what)
			s = s.substr(open + 1, s.length() - open - 2)
		parts = Array(s.split(","))
	if parts.size() != names.size():
		return _no(value, what)
	var n := PackedFloat64Array()
	for part: Variant in parts:
		var number: Variant = _number(part)
		if number == null:
			return _no(value, what)
		n.append(float(number))
	match type:
		TYPE_VECTOR2: return _ok(Vector2(n[0], n[1]))
		TYPE_VECTOR2I: return _ok(Vector2i(int(n[0]), int(n[1])))
		TYPE_VECTOR3: return _ok(Vector3(n[0], n[1], n[2]))
		TYPE_VECTOR3I: return _ok(Vector3i(int(n[0]), int(n[1]), int(n[2])))
		TYPE_VECTOR4: return _ok(Vector4(n[0], n[1], n[2], n[3]))
		TYPE_VECTOR4I: return _ok(Vector4i(int(n[0]), int(n[1]), int(n[2]), int(n[3])))
		TYPE_QUATERNION: return _ok(Quaternion(n[0], n[1], n[2], n[3]))
		TYPE_RECT2: return _ok(Rect2(n[0], n[1], n[2], n[3]))
		TYPE_RECT2I: return _ok(Rect2i(int(n[0]), int(n[1]), int(n[2]), int(n[3])))
		TYPE_COLOR: return _ok(Color(n[0], n[1], n[2], n[3]))
	return _no(value, what)


## "#ff8800", "ff8800", "red", "Color(1, 0, 0)", "Color.RED", [1, 0, 0] or {r, g, b, a}
static func _color(value: Variant) -> Dictionary:
	var what := "a color (a name such as red, #rrggbb, or Color(r, g, b, a))"
	if value is Color:
		return _ok(value)
	if value is Dictionary:
		var dict: Dictionary = (value as Dictionary).duplicate()
		if dict.get("html") is String:
			return _color(dict["html"])
		if not dict.has("a"):
			dict["a"] = 1.0
		value = dict
	elif value is Array:
		if (value as Array).size() == 3:
			value = (value as Array) + [1.0]
	elif value is String:
		var s := (value as String).strip_edges()
		if s.begins_with("Color(") and s.ends_with(")"):
			var inner := s.substr(6, s.length() - 7).strip_edges()
			if inner.count(",") >= 2:
				value = inner if inner.count(",") == 3 else inner + ", 1"
			else:
				return _color(inner.trim_prefix("\"").trim_suffix("\""))
		else:
			s = s.trim_prefix("Color.")
			# from_string gives the second argument back for what it does not know.
			var one := Color.from_string(s, Color(0, 0, 0, 0))
			if one == Color.from_string(s, Color(1, 1, 1, 1)):
				return _ok(one)
			return _no(value, what)
	else:
		return _no(value, what)
	var result := _components(value, TYPE_COLOR)
	return result if result["ok"] else _no(value, what)


## ── Setting properties ────────────────────────────────────────────────────

## Sets one property and looks whether the object took it.
## {ok, error, old, value, note}: not ok means the object is as it was. `value`
## is what it holds now; `note` says when Godot made something else of the value
## (a limit, for example). root: where node paths are looked up as well.
## check_only: nothing is set; only the name and the kind of value are looked at.
static func assign(target: Object, property: String, raw: Variant, root: Node = null, check_only := false) -> Dictionary:
	var result := {"ok": false, "error": "", "old": null, "value": null, "note": ""}
	var info := {}
	var names: PackedStringArray = []
	for entry: Dictionary in target.get_property_list():
		if entry["name"] == property:
			info = entry
		if entry["usage"] & PROPERTY_USAGE_EDITOR:
			names.append(entry["name"])
	if info.is_empty() and not property in target:
		result["error"] = "%s has no property '%s'%s" % [target.get_class(), property, _similar(property, names)]
		return result
	var old: Variant = target.get(property)
	result["old"] = old
	if int(info.get("usage", 0)) & PROPERTY_USAGE_READ_ONLY:
		result["error"] = "'%s' is read-only" % property
		return result

	var type: int = info.get("type", TYPE_NIL)
	if type == TYPE_NIL:
		type = typeof(old)
	var wanted := {}
	if raw is String and int(info.get("hint", 0)) == PROPERTY_HINT_NODE_TYPE and target is Node:
		var node := (target as Node).get_node_or_null(NodePath(raw))
		if node == null and root != null:
			node = root.get_node_or_null(NodePath(raw))
		wanted = _ok(node) if node != null else _no(raw, "a node: there is none at this path")
	else:
		wanted = convert_value(raw, type)
		if not wanted["ok"] and type == TYPE_INT and raw is String and int(info.get("hint", 0)) == PROPERTY_HINT_ENUM:
			wanted = _enum_value(raw, info["hint_string"])
		if wanted["ok"] and wanted["value"] is Array and old is Array and (old as Array).is_typed():
			var like: Array = old
			wanted = convert_items(wanted["value"], like.get_typed_builtin())
			if wanted["ok"]:
				wanted = _fitting_items(wanted["value"], like.get_typed_builtin(), like.get_typed_class_name(), like.get_typed_script())
			if wanted["ok"]:
				wanted["value"] = Array(wanted["value"], like.get_typed_builtin(), like.get_typed_class_name(), like.get_typed_script())
		elif wanted["ok"] and wanted["value"] is Dictionary and old is Dictionary and (old as Dictionary).is_typed():
			wanted = _typed_dictionary(wanted["value"], old)
		# A packed export variable with a plain list as default holds an Array in
		# the editor, and Godot does not take a packed one in its place.
		elif wanted["ok"] and _PACKED.has(type) and old is Array:
			wanted["value"] = Array(wanted["value"])
	if wanted["ok"] and wanted["value"] is Object:
		var misfit := _misfit(target, info, wanted["value"])
		if not misfit.is_empty():
			wanted = {"ok": false, "error": misfit}
	if not wanted["ok"]:
		result["error"] = "%s: %s" % [property, wanted["error"]]
		return result

	if check_only:
		result["ok"] = true
		result["value"] = wanted["value"]
		return result

	# The old value as it is now: arrays are shared, and a setter may change it.
	var before: Variant = old.duplicate() if old is Array or old is Dictionary else old
	target.set(property, wanted["value"])
	var now: Variant = target.get(property)
	result["value"] = now
	if is_same_value(wanted["value"], now):
		result["ok"] = true
	elif is_same_value(before, now):
		result["error"] = "%s did not take the value %s for '%s'; it is still %s" % [target.get_class(), _show(wanted["value"]), property, _show(now)]
	else:
		result["ok"] = true
		result["note"] = "'%s' was set to %s, but it is now %s" % [property, _show(wanted["value"]), _show(now)]
	return result


## Why this resource or node cannot be the value of the property; "" when it can.
## Godot would make it null without a word, or keep it until the game fails.
static func _misfit(target: Object, info: Dictionary, value: Object) -> String:
	if info.get("name", "") == "script" and value is Script:
		var base := (value as Script).get_instance_base_type()
		if not base.is_empty() and not target.is_class(base):
			return "the script extends %s, but this is a %s" % [base, target.get_class()]
		return ""
	if not int(info.get("hint", 0)) in [PROPERTY_HINT_RESOURCE_TYPE, PROPERTY_HINT_NODE_TYPE]:
		return ""
	var classes: PackedStringArray = []
	for entry in str(info.get("hint_string", "")).split(",", false):
		# "-Name" takes a class out of the list that the Inspector offers.
		if not entry.begins_with("-"):
			classes.append(entry.strip_edges())
	if classes.is_empty():
		return ""
	var script: Script = value.get_script()
	while script != null:
		if str(script.get_global_name()) in classes or script.resource_path in classes:
			return ""
		script = script.get_base_script()
	for wanted in classes:
		if value.is_class(wanted):
			return ""
	return "a %s does not fit, it needs %s" % [value.get_class(), " or ".join(classes)]


## Sets several. {ok, error, notes}. Not ok means that some may be set already,
## so use it on an object that is thrown away then. Properties that limit each other
## (max_value and value) work in any order.
static func assign_all(target: Object, values: Dictionary, root: Node = null) -> Dictionary:
	var once_more: Array[String] = []
	for property: String in values:
		var one := assign(target, property, values[property], root)
		if not one["ok"] or not one["note"].is_empty():
			once_more.append(property)
	var notes: Array[String] = []
	for property in once_more:
		var again := assign(target, property, values[property], root)
		if not again["ok"]:
			return {"ok": false, "error": again["error"], "notes": []}
		if not again["note"].is_empty():
			notes.append("'%s' is %s, not %s" % [property, _show(target.get(property)), JSON.stringify(serialize_value(values[property]))])
	return {"ok": true, "error": "", "notes": notes}


## Equal as far as a property can keep it: floats are often stored with 32 bits.
static func is_same_value(a: Variant, b: Variant) -> bool:
	if (a is int or a is float) and (b is int or b is float):
		if a is int and b is int:
			return a == b
		return a == b or is_equal_approx(a, b)
	if typeof(a) != typeof(b):
		if a == null or b == null:
			return false
		var texts := [TYPE_STRING, TYPE_STRING_NAME, TYPE_NODE_PATH]
		if typeof(a) in texts and typeof(b) in texts:
			return str(a) == str(b)
		if typeof(a) < TYPE_ARRAY or typeof(b) < TYPE_ARRAY:
			return false
	match typeof(a):
		TYPE_VECTOR2, TYPE_RECT2, TYPE_VECTOR3, TYPE_TRANSFORM2D, TYPE_VECTOR4, TYPE_PLANE, TYPE_QUATERNION, TYPE_AABB, TYPE_BASIS, TYPE_TRANSFORM3D, TYPE_COLOR:
			return a.is_equal_approx(b)
	if typeof(a) >= TYPE_ARRAY:
		if a.size() != b.size():
			return false
		for i in a.size():
			if not is_same_value(a[i], b[i]):
				return false
		return true
	return a == b


static func _enum_value(raw: String, hint: String) -> Dictionary:
	var wanted := raw.to_lower().replace("_", " ").strip_edges()
	var next := 0
	for option in hint.split(","):
		var parts := option.split(":")
		if parts.size() > 1 and parts[1].is_valid_int():
			next = parts[1].to_int()
		if parts[0].to_lower().replace("_", " ").strip_edges() == wanted:
			return _ok(next)
		next += 1
	return _no(raw, "one of %s" % hint)


static func _similar(wanted: String, names: PackedStringArray) -> String:
	var scored: Array = []
	for name in names:
		var score := name.similarity(wanted)
		if score > 0.35 or wanted in name:
			scored.append([score, name])
	scored.sort_custom(func(a: Array, b: Array) -> bool: return a[0] > b[0])
	var best := PackedStringArray(scored.slice(0, 5).map(func(pair: Array) -> String: return pair[1]))
	return ". Similar: " + ", ".join(best) if not best.is_empty() else ""


static func _show(value: Variant) -> String:
	if value is Object:
		return str(serialize_value(value))
	return var_to_str(value).left(120)


## Serialize a Variant to JSON-safe representation
static func serialize_value(value: Variant) -> Variant:
	if value == null:
		return null
	match typeof(value):
		TYPE_VECTOR2:
			var v: Vector2 = value
			return {"x": v.x, "y": v.y}
		TYPE_VECTOR2I:
			var v: Vector2i = value
			return {"x": v.x, "y": v.y}
		TYPE_VECTOR3:
			var v: Vector3 = value
			return {"x": v.x, "y": v.y, "z": v.z}
		TYPE_VECTOR3I:
			var v: Vector3i = value
			return {"x": v.x, "y": v.y, "z": v.z}
		TYPE_RECT2:
			var r: Rect2 = value
			return {"x": r.position.x, "y": r.position.y, "width": r.size.x, "height": r.size.y}
		TYPE_COLOR:
			var c: Color = value
			return {"r": c.r, "g": c.g, "b": c.b, "a": c.a, "html": "#" + c.to_html()}
		TYPE_NODE_PATH:
			return str(value)
		TYPE_OBJECT:
			if value is Resource:
				var res: Resource = value
				return {"type": res.get_class(), "path": res.resource_path}
			return str(value)
		TYPE_ARRAY:
			var arr: Array = value
			var result: Array = []
			for item in arr:
				result.append(serialize_value(item))
			return result
		TYPE_DICTIONARY:
			var dict: Dictionary = value
			var result: Dictionary = {}
			for key in dict:
				result[str(key)] = serialize_value(dict[key])
			return result
		_:
			return value
