@tool
extends "res://addons/godot_mcp/commands/base_command.gd"


func get_commands() -> Dictionary:
	return {
		"create_theme": _create_theme,
		"set_theme_color": _set_theme_color,
		"set_theme_constant": _set_theme_constant,
		"set_theme_font_size": _set_theme_font_size,
		"set_theme_stylebox": _set_theme_stylebox,
		"setup_control": _setup_control,
		"get_theme_info": _get_theme_info,
		"add_virtual_joystick": _add_virtual_joystick,
		"set_theme_sound": _set_theme_sound,
	}


const _ANCHOR_PRESETS := {
	"top_left": Control.PRESET_TOP_LEFT,
	"top_right": Control.PRESET_TOP_RIGHT,
	"bottom_left": Control.PRESET_BOTTOM_LEFT,
	"bottom_right": Control.PRESET_BOTTOM_RIGHT,
	"center_left": Control.PRESET_CENTER_LEFT,
	"center_top": Control.PRESET_CENTER_TOP,
	"center_right": Control.PRESET_CENTER_RIGHT,
	"center_bottom": Control.PRESET_CENTER_BOTTOM,
	"center": Control.PRESET_CENTER,
	"left_wide": Control.PRESET_LEFT_WIDE,
	"top_wide": Control.PRESET_TOP_WIDE,
	"right_wide": Control.PRESET_RIGHT_WIDE,
	"bottom_wide": Control.PRESET_BOTTOM_WIDE,
	"vcenter_wide": Control.PRESET_VCENTER_WIDE,
	"hcenter_wide": Control.PRESET_HCENTER_WIDE,
	"full_rect": Control.PRESET_FULL_RECT,
}


func _create_theme(params: Dictionary) -> Dictionary:
	var result := require_string(params, "path")
	if result[1] != null:
		return result[1]
	var path: String = result[0]

	var theme := Theme.new()

	# Optionally set default font size; 0 counts as not given
	var blocked := guard_whole(params, "default_font_size", 0)
	if not blocked.is_empty():
		return blocked
	var font_size: int = optional_int(params, "default_font_size", 0)
	if font_size > 0:
		theme.default_font_size = font_size

	var ext_guard := guard_expected_extension(path, ["tres", "res", "theme"], "a theme resource")
	if not ext_guard.is_empty():
		return ext_guard

	var scene_guard := guard_offline_scene_save(path)
	if not scene_guard.is_empty():
		return scene_guard

	if FileAccess.file_exists(path) and not optional_bool(params, "force", false):
		return error_conflict("'%s' exists already. Nothing was changed." % path, {
			"suggestion": "Use another path, or pass force=true to replace the theme with an empty one.",
		})

	var used: Resource = ResourceLoader.load(path) if ResourceLoader.has_cached(path) else null
	var failed := save_resource_checked(theme, path)
	if not failed.is_empty():
		return failed
	replace_in_use(used, theme, path)

	EditorInterface.get_resource_filesystem().scan()
	return success({"path": path, "created": true})


func _set_theme_color(params: Dictionary) -> Dictionary:
	var result := require_string(params, "node_path")
	if result[1] != null:
		return result[1]
	var node_path: String = result[0]

	var result2 := require_string(params, "name")
	if result2[1] != null:
		return result2[1]
	var color_name: String = result2[0]

	var result3 := require_string(params, "color")
	if result3[1] != null:
		return result3[1]
	var color_str: String = result3[0]

	var node := find_node_by_path(node_path)
	if node == null or not (node is Control):
		return error_not_found("Control node at '%s'" % node_path)

	var control: Control = node
	var blocked := guard_saved_with_scene(control)
	if not blocked.is_empty():
		return blocked
	blocked = guard_values(params, {"color": TYPE_COLOR})
	if not blocked.is_empty():
		return blocked
	var color: Color = optional_value(params, "color", TYPE_COLOR, Color.WHITE)

	var had_old := control.has_theme_color_override(color_name)
	var old_value: Variant = control.get("theme_override_colors/" + color_name) if had_old else null
	var undo_redo := get_undo_redo()
	undo_redo.create_action("MCP: Set theme color override")
	undo_redo.add_do_method(control, "add_theme_color_override", color_name, color)
	undo_redo.add_undo_method(self, "_restore_theme_override", control, "color", color_name, had_old, old_value)
	undo_redo.commit_action()

	var out := _override_answer(control, "theme_override_colors/", color_name, {"node_path": node_path, "name": color_name, "color": "#" + color.to_html()})
	var theme_type: String = optional_string(params, "theme_type", "")
	if not theme_type.is_empty() and not control.is_class(theme_type) and control.theme_type_variation != theme_type:
		out["result"]["warning"] = "theme_type has no effect: the color was set for this node, not for all nodes of type '%s'." % theme_type
	return out


## The answer for an override, with a warning when Godot's own drawing of this
## control never asks for an item of that name.
func _override_answer(control: Control, prefix: String, item: String, payload: Dictionary) -> Dictionary:
	var items: PackedStringArray = []
	for prop: Dictionary in control.get_property_list():
		if str(prop["name"]).begins_with(prefix):
			items.append(str(prop["name"]).trim_prefix(prefix))
	if not items.has(item):
		payload["warning"] = "%s does not use an item called '%s', so this changes nothing unless a script of yours reads it. It uses: %s" % [
			control.get_class(), item, ", ".join(items) if not items.is_empty() else "(none of this kind)"]
	return success(payload)


func _set_theme_constant(params: Dictionary) -> Dictionary:
	var result := require_string(params, "node_path")
	if result[1] != null:
		return result[1]
	var node_path: String = result[0]

	var result2 := require_string(params, "name")
	if result2[1] != null:
		return result2[1]
	var const_name: String = result2[0]

	var node := find_node_by_path(node_path)
	if node == null or not (node is Control):
		return error_not_found("Control node at '%s'" % node_path)

	var control: Control = node
	var blocked := guard_saved_with_scene(control)
	if not blocked.is_empty():
		return blocked
	blocked = guard_values(params, {"value": TYPE_INT})
	if not blocked.is_empty():
		return blocked
	var value: int = optional_int(params, "value", 0)

	var had_old := control.has_theme_constant_override(const_name)
	var old_value: Variant = control.get("theme_override_constants/" + const_name) if had_old else null
	var undo_redo := get_undo_redo()
	undo_redo.create_action("MCP: Set theme constant override")
	undo_redo.add_do_method(control, "add_theme_constant_override", const_name, value)
	undo_redo.add_undo_method(self, "_restore_theme_override", control, "constant", const_name, had_old, old_value)
	undo_redo.commit_action()

	return _override_answer(control, "theme_override_constants/", const_name, {"node_path": node_path, "name": const_name, "value": value})


func _set_theme_font_size(params: Dictionary) -> Dictionary:
	var result := require_string(params, "node_path")
	if result[1] != null:
		return result[1]
	var node_path: String = result[0]

	var result2 := require_string(params, "name")
	if result2[1] != null:
		return result2[1]
	var font_name: String = result2[0]

	var node := find_node_by_path(node_path)
	if node == null or not (node is Control):
		return error_not_found("Control node at '%s'" % node_path)

	var control: Control = node
	var blocked := guard_saved_with_scene(control)
	if not blocked.is_empty():
		return blocked
	blocked = guard_whole(params, "size", 1)
	if not blocked.is_empty():
		return blocked
	var size: int = optional_int(params, "size", 16)

	var had_old := control.has_theme_font_size_override(font_name)
	var old_value: Variant = control.get("theme_override_font_sizes/" + font_name) if had_old else null
	var undo_redo := get_undo_redo()
	undo_redo.create_action("MCP: Set theme font size override")
	undo_redo.add_do_method(control, "add_theme_font_size_override", font_name, size)
	undo_redo.add_undo_method(self, "_restore_theme_override", control, "font_size", font_name, had_old, old_value)
	undo_redo.commit_action()

	return _override_answer(control, "theme_override_font_sizes/", font_name, {"node_path": node_path, "name": font_name, "size": size})


func _set_theme_stylebox(params: Dictionary) -> Dictionary:
	var result := require_string(params, "node_path")
	if result[1] != null:
		return result[1]
	var node_path: String = result[0]

	var result2 := require_string(params, "name")
	if result2[1] != null:
		return result2[1]
	var style_name: String = result2[0]

	var node := find_node_by_path(node_path)
	if node == null or not (node is Control):
		return error_not_found("Control node at '%s'" % node_path)

	var control: Control = node

	var blocked := guard_saved_with_scene(control)
	if not blocked.is_empty():
		return blocked

	for key: String in ["border_width", "corner_radius", "padding"]:
		blocked = guard_whole(params, key, 0)
		if not blocked.is_empty():
			return blocked
	# What was set here before stays, unless this call says something else.
	var before: Variant = control.get("theme_override_styles/" + style_name) if control.has_theme_stylebox_override(style_name) else null
	var stylebox: StyleBoxFlat = (before as StyleBoxFlat).duplicate() if before is StyleBoxFlat else StyleBoxFlat.new()

	for key: String in ["bg_color", "border_color"]:
		if not optional_string(params, key, "").is_empty():
			blocked = guard_values(params, {key: TYPE_COLOR})
			if not blocked.is_empty():
				return blocked
			stylebox.set(key, optional_value(params, key, TYPE_COLOR, Color.WHITE))

	var border_width: int = optional_int(params, "border_width", 0)
	if params.has("border_width"):
		stylebox.border_width_left = border_width
		stylebox.border_width_top = border_width
		stylebox.border_width_right = border_width
		stylebox.border_width_bottom = border_width

	var corner_radius: int = optional_int(params, "corner_radius", 0)
	if params.has("corner_radius"):
		stylebox.corner_radius_top_left = corner_radius
		stylebox.corner_radius_top_right = corner_radius
		stylebox.corner_radius_bottom_left = corner_radius
		stylebox.corner_radius_bottom_right = corner_radius

	# Without it the content keeps clear of the border; 0 puts it on top of that.
	var padding: int = optional_int(params, "padding", 0)
	if params.has("padding"):
		stylebox.content_margin_left = padding
		stylebox.content_margin_top = padding
		stylebox.content_margin_right = padding
		stylebox.content_margin_bottom = padding

	var had_old := control.has_theme_stylebox_override(style_name)
	var old_value: Variant = control.get("theme_override_styles/" + style_name) if had_old else null
	var undo_redo := get_undo_redo()
	undo_redo.create_action("MCP: Set theme stylebox override")
	undo_redo.add_do_method(control, "add_theme_stylebox_override", style_name, stylebox)
	undo_redo.add_do_reference(stylebox)
	undo_redo.add_undo_method(self, "_restore_theme_override", control, "stylebox", style_name, had_old, old_value)
	if old_value is Resource:
		undo_redo.add_undo_reference(old_value)
	undo_redo.commit_action()

	return _override_answer(control, "theme_override_styles/", style_name, {"node_path": node_path, "name": style_name, "type": "StyleBoxFlat", "changed_existing": before is StyleBoxFlat})


func _setup_control(params: Dictionary) -> Dictionary:
	var result := require_string(params, "node_path")
	if result[1] != null:
		return result[1]
	var node_path: String = result[0]

	var node := find_node_by_path(node_path)
	if node == null or not (node is Control):
		return error_not_found("Control node at '%s'" % node_path)

	var control: Control = node
	var applied: Array = []

	# Version-gated transform/size properties are validated up front, before
	# the scratch duplicate exists, so an error cannot leak it.
	var extra := _parse_control_extras(params, control)
	if extra.has("error"):
		return extra

	# Everything is checked before anything is changed.
	var blocked := guard_saved_with_scene(control)
	if not blocked.is_empty():
		return blocked
	for spec: Array in [
		["anchor_preset", _ANCHOR_PRESETS], ["size_flags_h", _SIZE_FLAGS], ["size_flags_v", _SIZE_FLAGS],
		["grow_h", _GROW_DIRECTIONS], ["grow_v", _GROW_DIRECTIONS],
	]:
		var word: String = optional_string(params, spec[0], "")
		if not word.is_empty() and not spec[1].has(word):
			return error_invalid_params("Nothing was changed. Unknown %s '%s'. Valid: %s" % [spec[0], word, ", ".join(spec[1].keys())])
	var min_size_str: String = optional_string(params, "min_size", "")
	var min_size := {}
	if not min_size_str.is_empty():
		min_size = ValueParser.convert_value(min_size_str, TYPE_VECTOR2)
		var expression := Expression.new()
		if not min_size["ok"] and expression.parse(min_size_str) == OK:
			var worked_out: Variant = expression.execute([], null, false)
			if not expression.has_execute_failed() and worked_out is Vector2:
				min_size = {"ok": true, "value": worked_out}
		if not min_size["ok"]:
			return error_invalid_params("Nothing was changed. min_size: %s" % min_size["error"])
	var margins: Dictionary = params["margins"] if params.get("margins") is Dictionary else {}
	for side: Variant in margins:
		if not str(side) in ["left", "top", "right", "bottom"]:
			return error_invalid_params("Nothing was changed. Unknown margin '%s'. Valid: left, top, right, bottom" % side)
	blocked = guard_values(margins, {"left": TYPE_INT, "top": TYPE_INT, "right": TYPE_INT, "bottom": TYPE_INT})
	if blocked.is_empty():
		blocked = guard_values(params, {"separation": TYPE_INT})
	if not blocked.is_empty():
		return blocked
	if not margins.is_empty() and not control is MarginContainer:
		return error_invalid_params("Nothing was changed. margins are for a MarginContainer; '%s' is a %s." % [node_path, control.get_class()])
	var separations: Array = []
	if params.has("separation"):
		if control is BoxContainer:
			separations = ["separation"]
		elif control is GridContainer or control is FlowContainer:
			separations = ["h_separation", "v_separation"]
		else:
			return error_invalid_params("Nothing was changed. separation is for a VBoxContainer, HBoxContainer, GridContainer or FlowContainer; '%s' is a %s." % [node_path, control.get_class()])

	var old_state := _capture_control_setup_state(control)
	var target: Control = control.duplicate() as Control

	# Min size, before the preset: that places the node by its size
	if not min_size.is_empty():
		target.custom_minimum_size = min_size["value"]
		applied.append("min_size=%s" % min_size_str)

	# Anchor preset
	var anchor_preset: String = optional_string(params, "anchor_preset", "")
	if not anchor_preset.is_empty():
		_apply_anchor_preset(control, target, _ANCHOR_PRESETS[anchor_preset], old_state["properties"])
		applied.append("anchor_preset=%s" % anchor_preset)

	# Size flags and grow directions
	for spec: Array in [
		["size_flags_h", "size_flags_horizontal", _SIZE_FLAGS], ["size_flags_v", "size_flags_vertical", _SIZE_FLAGS],
		["grow_h", "grow_horizontal", _GROW_DIRECTIONS], ["grow_v", "grow_vertical", _GROW_DIRECTIONS],
	]:
		var word: String = optional_string(params, spec[0], "")
		if not word.is_empty():
			target.set(spec[1], spec[2][word])
			applied.append("%s=%s" % [spec[0], word])

	# Margins (for MarginContainer)
	for side: String in ["left", "top", "right", "bottom"]:
		if margins.has(side):
			target.add_theme_constant_override("margin_" + side, optional_int(margins, side))
	if not margins.is_empty():
		applied.append("margins=%s" % str(margins))

	# Separation
	for constant_name: String in separations:
		var sep: int = optional_int(params, "separation")
		target.add_theme_constant_override(constant_name, sep)
		applied.append("%s=%d" % [constant_name, sep])

	var extra_props: Dictionary = extra["properties"]
	for property: String in extra_props:
		target.set(property, extra_props[property])
		applied.append("%s=%s" % [property, str(extra_props[property])])

	if not applied.is_empty():
		var new_state := _capture_control_setup_state(target)
		_register_control_setup_undo(control, old_state, new_state)
	target.free()
	return success({"node_path": node_path, "applied": applied, "count": applied.size()})


const _SIZE_FLAGS := {
	"fill": Control.SIZE_FILL,
	"expand": Control.SIZE_EXPAND,
	"fill_expand": Control.SIZE_EXPAND_FILL,
	"shrink_center": Control.SIZE_SHRINK_CENTER,
	"shrink_end": Control.SIZE_SHRINK_END,
}
const _GROW_DIRECTIONS := {
	"begin": Control.GROW_DIRECTION_BEGIN,
	"end": Control.GROW_DIRECTION_END,
	"both": Control.GROW_DIRECTION_BOTH,
}


## Works out a preset for `target`, a copy that is not in the scene tree. There a
## text has no size on Godot 4.8, so the node itself does it, and gets its own
## place back (the change is made later, as one undo step).
func _apply_anchor_preset(control: Control, target: Control, preset: int, old: Dictionary) -> void:
	control.custom_minimum_size = target.custom_minimum_size
	place_by_preset(control, preset)
	for group: String in ["anchor_", "offset_"]:
		for side: String in ["left", "top", "right", "bottom"]:
			target.set(group + side, control.get(group + side))
	control.custom_minimum_size = old["custom_minimum_size"]
	for group: String in ["anchor_", "offset_"]:
		for side: String in ["left", "top", "right", "bottom"]:
			control.set(group + side, old[group + side])


func _restore_theme_override(control: Control, kind: String, override_name: String, had_old: bool, old_value: Variant) -> void:
	match kind:
		"color":
			if had_old:
				control.add_theme_color_override(override_name, old_value)
			else:
				control.remove_theme_color_override(override_name)
		"constant":
			if had_old:
				control.add_theme_constant_override(override_name, old_value)
			else:
				control.remove_theme_constant_override(override_name)
		"font_size":
			if had_old:
				control.add_theme_font_size_override(override_name, old_value)
			else:
				control.remove_theme_font_size_override(override_name)
		"stylebox":
			if had_old:
				control.add_theme_stylebox_override(override_name, old_value)
			else:
				control.remove_theme_stylebox_override(override_name)
		"sound":
			# Godot 4.8+ API, called by name so this file still parses on older versions.
			if had_old:
				control.call("add_theme_sound_override", override_name, old_value)
			else:
				control.call("remove_theme_sound_override", override_name)


## Control properties that only exist on newer Godot versions, with the version
## that added them (verified by diffing Control's property list on 4.5.1, 4.6.2
## and 4.7.2). Always accessed by name through get()/set().
const _VERSIONED_CONTROL_PROPERTIES := {
	"pivot_offset_ratio": "4.6",
	"custom_maximum_size": "4.7",
	"offset_transform_enabled": "4.7",
	"offset_transform_position": "4.7",
	"offset_transform_position_ratio": "4.7",
	"offset_transform_scale": "4.7",
	"offset_transform_rotation": "4.7",
	"offset_transform_pivot": "4.7",
	"offset_transform_pivot_ratio": "4.7",
	"offset_transform_visual_only": "4.7",
	"resize_font_to_fit": "4.8",
	"minimum_font_size": "4.8",
	"maximum_font_size": "4.8",
}

## fit_text sub-keys -> the Label / RichTextLabel property (Godot 4.8+).
const _FIT_TEXT_KEYS := {
	"enabled": "resize_font_to_fit",
	"min_font_size": "minimum_font_size",
	"max_font_size": "maximum_font_size",
}

## offset_transform sub-keys that take a Vector2 -> the Control property.
const _OFFSET_TRANSFORM_VECTOR_KEYS := {
	"position": "offset_transform_position",
	"position_ratio": "offset_transform_position_ratio",
	"scale": "offset_transform_scale",
	"pivot": "offset_transform_pivot",
	"pivot_ratio": "offset_transform_pivot_ratio",
}


func _control_has_property(control: Control, property: String) -> bool:
	for prop in control.get_property_list():
		if prop["name"] == property:
			return true
	return false


## Parses pivot_offset_ratio (4.6+), max_size (custom_maximum_size, 4.7+) and
## offset_transform (4.7+). Returns {"properties": {name: value}} or an error
## dictionary. Nothing is touched when a parameter is absent.
func _parse_control_extras(params: Dictionary, control: Control) -> Dictionary:
	var props := {}

	if params.has("pivot_offset_ratio"):
		var v: Variant = _parse_vector2_param(params["pivot_offset_ratio"])
		if v == null:
			return error_invalid_params("pivot_offset_ratio must be a Vector2, e.g. 'Vector2(0.5, 0.5)' or {\"x\": 0.5, \"y\": 0.5}")
		props["pivot_offset_ratio"] = v

	if params.has("max_size"):
		var v: Variant = _parse_vector2_param(params["max_size"])
		if v == null:
			return error_invalid_params("max_size must be a Vector2, e.g. 'Vector2(400, 300)'")
		props["custom_maximum_size"] = v

	if params.has("offset_transform"):
		if not params["offset_transform"] is Dictionary:
			return error_invalid_params("offset_transform must be an object")
		var ot: Dictionary = params["offset_transform"]
		for key: Variant in ot:
			var k := str(key)
			if _OFFSET_TRANSFORM_VECTOR_KEYS.has(k):
				var v: Variant = _parse_vector2_param(ot[key])
				if v == null:
					return error_invalid_params("offset_transform.%s must be a Vector2" % k)
				props[_OFFSET_TRANSFORM_VECTOR_KEYS[k]] = v
			elif k == "rotation_degrees":
				if not (ot[key] is int or ot[key] is float):
					return error_invalid_params("offset_transform.rotation_degrees must be a number")
				props["offset_transform_rotation"] = deg_to_rad(float(ot[key]))
			elif k == "enabled" or k == "visual_only":
				if not ot[key] is bool:
					return error_invalid_params("offset_transform.%s must be a boolean" % k)
				props["offset_transform_" + k] = ot[key]
			else:
				return error_invalid_params(
					"Unknown offset_transform key '%s'. Valid: position, position_ratio, scale, rotation_degrees, pivot, pivot_ratio, visual_only, enabled" % k
				)
		# The transform only applies while enabled; setting its values without
		# enabling it would look like a silent no-op. enabled=false still wins.
		if not ot.is_empty() and not ot.has("enabled"):
			props["offset_transform_enabled"] = true

	if params.has("fit_text"):
		if not params["fit_text"] is Dictionary:
			return error_invalid_params("fit_text must be an object, e.g. {\"enabled\": true, \"min_font_size\": 10, \"max_font_size\": 48}")
		# Resize-to-fit exists on Label and RichTextLabel only; on any other
		# Control the missing property is not a version problem.
		if not (control is Label or control is RichTextLabel):
			return error_invalid_params("fit_text only applies to Label and RichTextLabel nodes, not %s" % control.get_class())
		var ft: Dictionary = params["fit_text"]
		for key: Variant in ft:
			var k := str(key)
			if not _FIT_TEXT_KEYS.has(k):
				return error_invalid_params("Unknown fit_text key '%s'. Valid: enabled, min_font_size, max_font_size" % k)
			if k == "enabled":
				if not ft[key] is bool:
					return error_invalid_params("fit_text.enabled must be a boolean")
				props["resize_font_to_fit"] = ft[key]
			else:
				if not (ft[key] is int or ft[key] is float) or float(ft[key]) < 1.0 or float(ft[key]) != floorf(float(ft[key])):
					return error_invalid_params("fit_text.%s must be a whole number of 1 or more" % k)
				props[_FIT_TEXT_KEYS[k]] = int(ft[key])
		if props.has("minimum_font_size") and props.has("maximum_font_size") and props["minimum_font_size"] > props["maximum_font_size"]:
			return error_invalid_params("fit_text.min_font_size must not exceed max_font_size")
		# Sizes do nothing while the feature is off; giving them without
		# 'enabled' turns it on. enabled=false still wins.
		if not ft.is_empty() and not ft.has("enabled"):
			props["resize_font_to_fit"] = true

	for property: String in props:
		if not _control_has_property(control, property):
			return error_requires_godot("setup_control '%s'" % property, _VERSIONED_CONTROL_PROPERTIES.get(property, "?"))
	return {"properties": props}


## Accepts 'Vector2(x, y)' / '(x, y)' / 'x, y' strings, {"x", "y"} objects and
## [x, y] arrays. Returns null (instead of a silent Vector2.ZERO) when the
## value is not exactly two numbers.
func _parse_vector2_param(value: Variant) -> Variant:
	if value is Vector2:
		return value
	if value is Dictionary:
		var d: Dictionary = value
		if d.has("x") and d.has("y") and (d["x"] is int or d["x"] is float) and (d["y"] is int or d["y"] is float):
			return Vector2(float(d["x"]), float(d["y"]))
		return null
	if value is Array:
		var a: Array = value
		if a.size() == 2 and (a[0] is int or a[0] is float) and (a[1] is int or a[1] is float):
			return Vector2(float(a[0]), float(a[1]))
		return null
	if value is String:
		var text := (value as String).strip_edges()
		# The "2" in the constructor name would otherwise count as a number.
		for prefix: String in ["Vector2i", "Vector2"]:
			if text.begins_with(prefix):
				text = text.substr(prefix.length())
				break
		var re := RegEx.create_from_string("[-+]?(?:[0-9]+[.]?[0-9]*|[.][0-9]+)(?:[eE][-+]?[0-9]+)?")
		var nums: Array = []
		for m: RegExMatch in re.search_all(text):
			nums.append(m.get_string().to_float())
		if nums.size() == 2:
			return Vector2(nums[0], nums[1])
	return null


func _capture_control_setup_state(control: Control) -> Dictionary:
	var state := {"properties": {}, "theme_constants": {}}
	var properties: Array = [
		"anchor_left", "anchor_top", "anchor_right", "anchor_bottom",
		"offset_left", "offset_top", "offset_right", "offset_bottom",
		"custom_minimum_size", "size_flags_horizontal", "size_flags_vertical",
		"grow_horizontal", "grow_vertical",
	]
	# Newer-version properties join the undo snapshot only where they exist.
	for property: String in _VERSIONED_CONTROL_PROPERTIES:
		if _control_has_property(control, property):
			properties.append(property)
	for property: String in properties:
		state["properties"][property] = control.get(property)
	for constant_name: String in ["margin_left", "margin_top", "margin_right", "margin_bottom", "separation", "h_separation", "v_separation"]:
		var had_override := control.has_theme_constant_override(constant_name)
		state["theme_constants"][constant_name] = {
			"had": had_override,
			"value": control.get("theme_override_constants/" + constant_name) if had_override else null,
		}
	return state


func _register_control_setup_undo(control: Control, old_state: Dictionary, new_state: Dictionary) -> void:
	var undo_redo := get_undo_redo()
	undo_redo.create_action("MCP: Setup Control")
	for property: String in new_state["properties"]:
		undo_redo.add_do_property(control, property, new_state["properties"][property])
		undo_redo.add_undo_property(control, property, old_state["properties"][property])
	for constant_name: String in new_state["theme_constants"]:
		var new_constant: Dictionary = new_state["theme_constants"][constant_name]
		var old_constant: Dictionary = old_state["theme_constants"][constant_name]
		undo_redo.add_do_method(self, "_restore_theme_override", control, "constant", constant_name, new_constant["had"], new_constant["value"])
		undo_redo.add_undo_method(self, "_restore_theme_override", control, "constant", constant_name, old_constant["had"], old_constant["value"])
	undo_redo.commit_action()


## VirtualJoystick (Godot 4.7+) enum values, looked up by name at runtime: the
## class does not exist on 4.5/4.6, so naming it statically would be a parse
## error there. Verified on 4.7.2: JOYSTICK_FIXED=0, JOYSTICK_DYNAMIC=1,
## JOYSTICK_FOLLOWING=2, VISIBILITY_ALWAYS=0, VISIBILITY_WHEN_TOUCHED=1.
const _JOYSTICK_MODES := {
	"fixed": "JOYSTICK_FIXED",
	"dynamic": "JOYSTICK_DYNAMIC",
	"following": "JOYSTICK_FOLLOWING",
}
const _JOYSTICK_VISIBILITY := {
	"always": "VISIBILITY_ALWAYS",
	"when_touched": "VISIBILITY_WHEN_TOUCHED",
}


func _add_virtual_joystick(params: Dictionary) -> Dictionary:
	if not ClassDB.class_exists("VirtualJoystick"):
		return error_requires_godot("add_virtual_joystick", "4.7")

	var root := get_edited_root()
	if root == null:
		return error_no_scene()

	var parent_path: String = optional_string(params, "parent_path", ".")
	var parent := find_node_by_path(parent_path)
	if parent == null:
		return error_not_found("Parent node '%s'" % parent_path, "Use get_scene_tree to see available nodes")
	var blocked := guard_saved_with_scene(parent)
	if not blocked.is_empty():
		return blocked

	var node_name: String = optional_string(params, "name", "VirtualJoystick")
	if node_name.is_empty() or node_name.validate_node_name() != node_name:
		return error_invalid_params("Invalid node name '%s'" % node_name)

	# Enums
	var mode_name: String = optional_string(params, "mode", "fixed")
	if not _JOYSTICK_MODES.has(mode_name):
		return error_invalid_params("Invalid mode '%s'. Valid: %s" % [mode_name, ", ".join(_JOYSTICK_MODES.keys())])
	var visibility_name: String = optional_string(params, "visibility", "always")
	if not _JOYSTICK_VISIBILITY.has(visibility_name):
		return error_invalid_params("Invalid visibility '%s'. Valid: %s" % [visibility_name, ", ".join(_JOYSTICK_VISIBILITY.keys())])

	# Numbers, range-checked against the inspector hints measured on 4.7.2.
	var numbers := {}
	for spec: Array in [
		["joystick_size", 10.0, 500.0],
		["tip_size", 5.0, 250.0],
		["deadzone_ratio", 0.0, 1.0],
		["clampzone_ratio", 0.0, 2.0],
	]:
		var key: String = spec[0]
		if not params.has(key):
			continue
		var raw: Variant = params[key]
		if not (raw is int or raw is float) or is_nan(float(raw)) or float(raw) < spec[1] or float(raw) > spec[2]:
			return error_invalid_params("%s must be a number between %s and %s" % [key, str(spec[1]), str(spec[2])])
		numbers[key] = float(raw)

	var vectors := {}
	for key: String in ["initial_offset_ratio", "size", "position"]:
		if params.has(key):
			var v: Variant = _parse_vector2_param(params[key])
			if v == null:
				return error_invalid_params("%s must be a Vector2, e.g. 'Vector2(300, 300)' or {\"x\": 300, \"y\": 300}" % key)
			vectors[key] = v
	if vectors.has("size") and (vectors["size"].x <= 0.0 or vectors["size"].y <= 0.0):
		return error_invalid_params("size must be positive: the Control's rect is the joystick's touch area")

	var anchor_preset: String = optional_string(params, "anchor_preset", "")
	if not anchor_preset.is_empty() and not _ANCHOR_PRESETS.has(anchor_preset):
		return error_invalid_params("Invalid anchor_preset '%s'. Valid: %s" % [anchor_preset, ", ".join(_ANCHOR_PRESETS.keys())])
	if not anchor_preset.is_empty() and vectors.has("position"):
		return error_invalid_params("Pass either anchor_preset or position, not both")
	blocked = guard_values(params, {"margin": TYPE_INT})
	if not blocked.is_empty():
		return blocked
	var margin: int = optional_int(params, "margin", 0)

	# Actions default to the built-in ui_* ones, like the node itself. A missing
	# action is a warning rather than an error: the caller may add it with
	# set_input_action next.
	var warnings: Array = []
	if margin != 0 and anchor_preset.is_empty():
		warnings.append("margin is the distance to the edges of an anchor_preset. None was given, so it had no effect.")
	var actions := {}
	for dir: String in ["left", "right", "up", "down"]:
		var key := "action_" + dir
		var action: String = optional_string(params, key, "ui_" + dir)
		if action.is_empty():
			return error_invalid_params("%s must not be empty" % key)
		if not ProjectSettings.has_setting("input/" + action):
			warnings.append("Input action '%s' (%s) is not defined in the project's Input Map; that direction does nothing (and the running game logs 'InputMap action doesn't exist' errors) until it is added with set_input_action." % [action, key])
		actions[key] = action

	var joystick: Control = ClassDB.instantiate("VirtualJoystick")
	if joystick == null:
		return error_internal("Could not instantiate VirtualJoystick")
	joystick.name = node_name
	for key: String in actions:
		joystick.set(key, StringName(actions[key]))
	joystick.set("joystick_mode", ClassDB.class_get_integer_constant("VirtualJoystick", _JOYSTICK_MODES[mode_name]))
	joystick.set("visibility_mode", ClassDB.class_get_integer_constant("VirtualJoystick", _JOYSTICK_VISIBILITY[visibility_name]))
	for key: String in numbers:
		joystick.set(key, numbers[key])
	if vectors.has("initial_offset_ratio"):
		joystick.set("initial_offset_ratio", vectors["initial_offset_ratio"])

	# A new VirtualJoystick is 0x0, and its rect is where touches register (the
	# stick is drawn at size * initial_offset_ratio), so give it a usable
	# default: a square 2.5x the stick's diameter.
	var stick_size: float = joystick.get("joystick_size")
	joystick.size = vectors.get("size", Vector2(stick_size, stick_size) * 2.5)
	if not anchor_preset.is_empty():
		joystick.set_anchors_and_offsets_preset(_ANCHOR_PRESETS[anchor_preset], Control.PRESET_MODE_KEEP_SIZE, margin)
	elif vectors.has("position"):
		joystick.position = vectors["position"]

	if not bool(ProjectSettings.get_setting("input_devices/pointing/emulate_touch_from_mouse", false)):
		warnings.append("VirtualJoystick only reacts to touch input. To try it with a mouse (desktop, simulate_mouse_click), enable input_devices/pointing/emulate_touch_from_mouse.")

	add_child_with_undo(parent, joystick, root, "MCP: Add VirtualJoystick")

	var info := {
		"node_path": str(root.get_path_to(joystick)),
		"type": "VirtualJoystick",
		"name": str(joystick.name),
		"mode": mode_name,
		"visibility": visibility_name,
		"actions": actions,
		"joystick_size": joystick.get("joystick_size"),
		"tip_size": joystick.get("tip_size"),
		"deadzone_ratio": joystick.get("deadzone_ratio"),
		"clampzone_ratio": joystick.get("clampzone_ratio"),
		"size": {"x": joystick.size.x, "y": joystick.size.y},
	}
	if anchor_preset.is_empty():
		info["position"] = {"x": joystick.position.x, "y": joystick.position.y}
	else:
		# Position is relative to the anchors, which the parent resolves at
		# layout time, so report what is actually stored.
		info["anchor_preset"] = anchor_preset
		info["offsets"] = {
			"left": joystick.offset_left, "top": joystick.offset_top,
			"right": joystick.offset_right, "bottom": joystick.offset_bottom,
		}
	if not warnings.is_empty():
		info["warnings"] = warnings
	return success(info)


## set_theme_sound (Godot 4.8+): overrides one of a Control's theme sound
## items (e.g. "pressed_sound", "focus_sound") with an AudioStream, or removes
## the override when 'stream' is empty. With theme_path + theme_type instead of
## node_path it sets the item in a Theme resource, so every control of that
## type using the theme plays it. The 4.8 API is called by name so this file
## still parses on older versions.
func _set_theme_sound(params: Dictionary) -> Dictionary:
	var result2 := require_string(params, "name")
	if result2[1] != null:
		return result2[1]
	var sound_name: String = result2[0]

	var theme_path: String = optional_string(params, "theme_path", "")
	var node_path_given: String = optional_string(params, "node_path", "")
	if not theme_path.is_empty() and not node_path_given.is_empty():
		return error_invalid_params("Pass either node_path (an override on one control) or theme_path + theme_type (a Theme resource), not both")
	if not theme_path.is_empty():
		return _set_theme_resource_sound(theme_path, optional_string(params, "theme_type", ""), sound_name, optional_string(params, "stream", ""))

	var result := require_string(params, "node_path")
	if result[1] != null:
		return error_invalid_params("node_path (a Control) or theme_path + theme_type (a Theme resource) is required")
	var node_path: String = result[0]

	var node := find_node_by_path(node_path)
	if node == null or not (node is Control):
		return error_not_found("Control node at '%s'" % node_path)
	var control: Control = node
	var blocked := guard_saved_with_scene(control)
	if not blocked.is_empty():
		return blocked

	if not control.has_method("add_theme_sound_override"):
		return error_requires_godot("set_theme_sound", "4.8")

	# The sound items a control type actually plays are the ones its property
	# list exposes; an override under any other name would never be heard.
	var available: Array = []
	for prop in control.get_property_list():
		var pname: String = prop["name"]
		if pname.begins_with("theme_override_sounds/"):
			available.append(pname.substr(22))
	if not available.has(sound_name):
		return error_invalid_params("%s has no theme sound '%s'. Available: %s" % [
			control.get_class(), sound_name, ", ".join(available) if not available.is_empty() else "(none)"])

	var stream_path: String = optional_string(params, "stream", "")
	var stream: AudioStream = null
	if not stream_path.is_empty():
		if not ResourceLoader.exists(stream_path):
			return error_not_found("Audio stream '%s'" % stream_path)
		stream = ResourceLoader.load(stream_path) as AudioStream
		if stream == null:
			return error_invalid_params("'%s' is not an AudioStream" % stream_path)

	var had_old: bool = control.call("has_theme_sound_override", sound_name)
	var old_value: Variant = control.get("theme_override_sounds/" + sound_name) if had_old else null
	var undo_redo := get_undo_redo()
	undo_redo.create_action("MCP: Set theme sound override")
	if stream != null:
		undo_redo.add_do_method(control, "add_theme_sound_override", sound_name, stream)
	else:
		undo_redo.add_do_method(control, "remove_theme_sound_override", sound_name)
	undo_redo.add_undo_method(self, "_restore_theme_override", control, "sound", sound_name, had_old, old_value)
	undo_redo.commit_action()

	return success({
		"node_path": node_path,
		"name": sound_name,
		"stream": stream_path,
		"removed": stream == null,
		"had_override": had_old,
	})


## The theme sound items a Control type plays, from a throwaway instance's
## property list (theme_override_sounds/<item>). Empty for unknown or
## non-Control types.
static func _theme_sound_items(type_name: String) -> Array:
	var items: Array = []
	if not ClassDB.class_exists(type_name) or not ClassDB.is_parent_class(type_name, "Control") \
			or not ClassDB.can_instantiate(type_name):
		return items
	var probe: Object = ClassDB.instantiate(type_name)
	for prop in probe.get_property_list():
		var pname: String = prop["name"]
		if pname.begins_with("theme_override_sounds/"):
			items.append(pname.substr(22))
	(probe as Node).free()
	return items


func _set_theme_resource_sound(theme_path: String, theme_type: String, sound_name: String, stream_path: String) -> Dictionary:
	if theme_type.is_empty():
		return error_invalid_params("theme_type is required with theme_path: the Control type whose sound to set, e.g. 'Button'")
	if not ClassDB.class_exists("Theme") or not ClassDB.class_has_method("Theme", "set_sound"):
		return error_requires_godot("set_theme_sound", "4.8")
	if not ResourceLoader.exists(theme_path):
		return error_not_found("Theme '%s' (create_theme makes one)" % theme_path)
	var theme := ResourceLoader.load(theme_path) as Theme
	if theme == null:
		return error_invalid_params("'%s' is not a Theme resource" % theme_path)
	# A built-in type must have the item, or the sound is never played. A
	# custom type variation (any other name) is taken as given.
	var items := _theme_sound_items(theme_type)
	if ClassDB.class_exists(theme_type) and not items.has(sound_name):
		return error_invalid_params("%s has no theme sound '%s'. Available: %s" % [
			theme_type, sound_name, ", ".join(items) if not items.is_empty() else "(none)"])

	var stream: AudioStream = null
	if not stream_path.is_empty():
		if not ResourceLoader.exists(stream_path):
			return error_not_found("Audio stream '%s'" % stream_path)
		stream = ResourceLoader.load(stream_path) as AudioStream
		if stream == null:
			return error_invalid_params("'%s' is not an AudioStream" % stream_path)

	# Saving writes the whole theme from memory, see edit_resource.
	var current := bring_up_to_date(theme, theme_path, true)
	if current.has("error"):
		return current
	theme = current["resource"] as Theme
	if theme == null:
		return error_invalid_params("'%s' is not a Theme resource" % theme_path)
	var kept := keep_references(theme, theme_path, ["%s/sounds/%s" % [theme_type, sound_name]])
	if kept.has("error"):
		return kept

	var had_old: bool = theme.call("has_sound", sound_name, theme_type)
	var old_stream: Variant = theme.call("get_sound", sound_name, theme_type) if had_old else null
	if stream != null:
		theme.call("set_sound", sound_name, theme_type, stream)
	elif had_old:
		theme.call("clear_sound", sound_name, theme_type)
	var failed := save_resource_checked(theme, theme_path)
	if not failed.is_empty():
		# The theme is shared: do not leave it changed in the editor.
		if old_stream != null:
			theme.call("set_sound", sound_name, theme_type, old_stream)
		elif theme.call("has_sound", sound_name, theme_type):
			theme.call("clear_sound", sound_name, theme_type)
		return failed
	note_written(theme.resource_path)

	var project_theme := file_of_setting("gui/theme/custom")
	var res := {
		"theme_path": theme_path,
		"theme_type": theme_type,
		"name": sound_name,
		"stream": stream_path,
		"removed": stream == null,
		"had_sound": had_old,
		"project_theme": project_theme == theme_path,
	}
	if project_theme != theme_path:
		res["note"] = "Heard on controls that use this theme: set it as the project theme (set_project_setting gui/theme/custom = %s) or assign it to a Control's theme property." % theme_path
	for note: String in [current["note"], kept.get("note", "")]:
		if not note.is_empty():
			res["note"] = (str(res.get("note", "")) + " " + note).strip_edges()
	return success(res)


func _get_theme_info(params: Dictionary) -> Dictionary:
	var result := require_string(params, "node_path")
	if result[1] != null:
		return result[1]
	var node_path: String = result[0]

	var node := find_node_by_path(node_path)
	if node == null or not (node is Control):
		return error_not_found("Control node at '%s'" % node_path)

	var control: Control = node
	var info := {"node_path": node_path, "class": control.get_class()}

	# Check if node has a theme
	var theme := control.theme
	if theme:
		info["theme_path"] = theme.resource_path
		info["type_list"] = Array(theme.get_type_list())

	# List the overrides that are actually set. Every theme item of the control
	# appears in the property list, holding null while it is not overridden.
	var overrides := {"colors": {}, "constants": {}, "fonts": {}, "font_sizes": {}, "icons": {}, "styleboxes": {}}
	for prop in control.get_property_list():
		var pname: String = prop["name"]
		if not pname.begins_with("theme_override_"):
			continue
		var value: Variant = control.get(pname)
		if value == null:
			continue
		if pname.begins_with("theme_override_colors/"):
			if value is Color:
				overrides["colors"][pname.substr(22)] = "#" + (value as Color).to_html()
		elif pname.begins_with("theme_override_constants/"):
			overrides["constants"][pname.substr(25)] = value
		elif pname.begins_with("theme_override_font_sizes/"):
			overrides["font_sizes"][pname.substr(26)] = value
		elif pname.begins_with("theme_override_fonts/") or pname.begins_with("theme_override_icons/"):
			var resource := value as Resource
			var own := resource == null or resource.resource_path.is_empty() or resource.resource_path.contains("::")
			overrides[pname.get_slice("/", 0).trim_prefix("theme_override_")][pname.get_slice("/", 1)] = (value as Object).get_class() if own else resource.resource_path
		elif pname.begins_with("theme_override_styles/"):
			overrides["styleboxes"][pname.substr(22)] = (value as Object).get_class()
		elif pname.begins_with("theme_override_sounds/"):
			# Godot 4.8+.
			if not overrides.has("sounds"):
				overrides["sounds"] = {}
			overrides["sounds"][pname.substr(22)] = (value as Resource).resource_path if value is Resource else str(value)

	info["overrides"] = overrides
	return success(info)
