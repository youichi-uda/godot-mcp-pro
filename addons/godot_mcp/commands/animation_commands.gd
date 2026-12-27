@tool
extends "res://addons/godot_mcp/commands/base_command.gd"


func get_commands() -> Dictionary:
	return {
		"list_animations": _list_animations,
		"create_animation": _create_animation,
		"add_animation_track": _add_animation_track,
		"set_animation_keyframe": _set_animation_keyframe,
		"get_animation_info": _get_animation_info,
		"remove_animation": _remove_animation,
	}


func _find_animation_player(node_path: String) -> AnimationPlayer:
	var node := find_node_by_path(node_path)
	if node is AnimationPlayer:
		return node as AnimationPlayer
	return null


## Refuses a change that would not be saved with the open scene: the player, or
## the animation or library itself, belongs to another scene's file.
func _guard_saved(player: AnimationPlayer, stored: Resource) -> Dictionary:
	var blocked := guard_saved_with_scene(player)
	if not blocked.is_empty() or stored == null or not stored.resource_path.contains("::"):
		return blocked
	var file := stored.resource_path.get_slice("::", 0)
	if file == get_edited_root().scene_file_path:
		return {}
	# In a library with a file of its own: Godot saves that file together with the scene.
	if stored is Animation and file.get_extension().to_lower() in ["tres", "res"]:
		if player.get_animation_library(player.find_animation_library(stored)).resource_path == file:
			return {}
	return error_conflict("This animation is stored in '%s'. The change would be lost when this scene is saved. Nothing was changed." % file, {
		"suggestion": "Open '%s' and change it there, or create the animation in an AnimationPlayer of this scene." % file,
	})


func _with_sharers(out: Dictionary, changed: Resource, player: AnimationPlayer) -> Dictionary:
	return with_users(out, changed, player, "animations",
		"var p = EditorInterface.get_edited_scene_root().get_node(\"%s\")\nfor n in p.get_animation_library_list():\n\tvar l = load(\"res://addons/godot_mcp/utils/own_copy.gd\").of(p.get_animation_library(n))\n\tp.remove_animation_library(n)\n\tp.add_animation_library(n, l)" % get_edited_root().get_path_to(player))


func _list_animations(params: Dictionary) -> Dictionary:
	var result := require_string(params, "node_path")
	if result[1] != null:
		return result[1]
	var node_path: String = result[0]

	var player := _find_animation_player(node_path)
	if player == null:
		return error_not_found("AnimationPlayer at '%s'" % node_path)

	var animations: Array = []
	for anim_name in player.get_animation_list():
		var anim := player.get_animation(anim_name)
		animations.append({
			"name": anim_name,
			"length": anim.length,
			"loop_mode": anim.loop_mode,
			"track_count": anim.get_track_count(),
		})

	return success({"node_path": node_path, "animations": animations, "count": animations.size()})


func _create_animation(params: Dictionary) -> Dictionary:
	var result := require_string(params, "node_path")
	if result[1] != null:
		return result[1]
	var node_path: String = result[0]

	var result2 := require_string(params, "name")
	if result2[1] != null:
		return result2[1]
	var anim_name: String = result2[0]

	var player := _find_animation_player(node_path)
	if player == null:
		return error_not_found("AnimationPlayer at '%s'" % node_path)

	var wrong := guard_values(params, {"length": TYPE_FLOAT, "loop_mode": TYPE_INT})
	if not wrong.is_empty():
		return wrong
	if optional_float(params, "length", 1.0) <= 0.0 or not is_finite(optional_float(params, "length", 1.0)):
		return error_invalid_params("Nothing was created. length is in seconds and must be more than 0, not %s" % str(params["length"]))
	if not optional_int(params, "loop_mode", 0) in [0, 1, 2]:
		return error_invalid_params("Nothing was created. loop_mode is 0 (none), 1 (linear) or 2 (ping-pong), not %s" % str(params["loop_mode"]))
	var length: float = optional_float(params, "length", 1.0)
	var loop_mode: int = optional_int(params, "loop_mode", 0)  # 0=none, 1=linear, 2=pingpong

	var anim := Animation.new()
	anim.length = length
	anim.loop_mode = loop_mode as Animation.LoopMode

	# AnimationLibrary refuses these names without an error that reaches us.
	for character: String in ["/", ":", ",", "["]:
		if anim_name.contains(character):
			return error_invalid_params("The name of an animation cannot contain '%s': %s. Nothing was created." % [character, anim_name])

	var lib := player.get_animation_library("") if player.has_animation_library("") else null
	var blocked := _guard_saved(player, lib)
	if not blocked.is_empty():
		return blocked
	var created_library := false
	if lib == null:
		lib = AnimationLibrary.new()
		created_library = true

	if lib.has_animation(anim_name):
		return error_invalid_params("Animation '%s' already exists" % anim_name)

	var undo_redo := get_undo_redo()
	undo_redo.create_action("MCP: Create animation %s" % anim_name)
	if created_library:
		undo_redo.add_do_method(player, "add_animation_library", "", lib)
		undo_redo.add_do_reference(lib)
		undo_redo.add_undo_method(player, "remove_animation_library", "")
	undo_redo.add_do_method(lib, "add_animation", anim_name, anim)
	undo_redo.add_do_reference(anim)
	undo_redo.add_undo_method(lib, "remove_animation", anim_name)
	undo_redo.commit_action()

	# Godot has a smallest length.
	return success(_with_sharers({"name": anim_name, "length": anim.length, "created": true}, lib, player))


## add_animation_track 'interpolation' value -> Animation.InterpolationType
## constant name. The makima pair exists on Godot 4.8+ only.
const _INTERPOLATION_TYPES := {
	"nearest": "INTERPOLATION_NEAREST",
	"linear": "INTERPOLATION_LINEAR",
	"cubic": "INTERPOLATION_CUBIC",
	"linear_angle": "INTERPOLATION_LINEAR_ANGLE",
	"cubic_angle": "INTERPOLATION_CUBIC_ANGLE",
	"makima": "INTERPOLATION_MAKIMA",
	"makima_angle": "INTERPOLATION_MAKIMA_ANGLE",
}


func _add_animation_track(params: Dictionary) -> Dictionary:
	var result := require_string(params, "node_path")
	if result[1] != null:
		return result[1]
	var node_path: String = result[0]

	var result2 := require_string(params, "animation")
	if result2[1] != null:
		return result2[1]
	var anim_name: String = result2[0]

	var result3 := require_string(params, "track_path")
	if result3[1] != null:
		return result3[1]
	var track_path: String = result3[0]

	var player := _find_animation_player(node_path)
	if player == null:
		return error_not_found("AnimationPlayer at '%s'" % node_path)

	var anim := player.get_animation(anim_name)
	if anim == null:
		return error_not_found("Animation '%s'" % anim_name)

	var blocked := _guard_saved(player, anim)
	if not blocked.is_empty():
		return blocked

	var target := _track_target(player, NodePath(track_path))
	var track_type_str: String = optional_string(params, "track_type", "value")
	var track_type: int
	match track_type_str:
		"value": track_type = Animation.TYPE_VALUE
		# Godot has these tracks for 3D nodes only. In 2D (and for Controls) the
		# property is animated with a value track.
		"position_2d", "rotation_2d", "scale_2d":
			if target["node"] is Node3D:
				track_type = {
					"position_2d": Animation.TYPE_POSITION_3D,
					"rotation_2d": Animation.TYPE_ROTATION_3D,
					"scale_2d": Animation.TYPE_SCALE_3D,
				}[track_type_str]
			else:
				track_type = Animation.TYPE_VALUE
				if not track_path.contains(":"):
					track_path += ":" + track_type_str.trim_suffix("_2d")
					target = _track_target(player, NodePath(track_path))
		"method": track_type = Animation.TYPE_METHOD
		"bezier": track_type = Animation.TYPE_BEZIER
		"blend_shape": track_type = Animation.TYPE_BLEND_SHAPE
		_: return error_invalid_params("Unknown track_type '%s'. Valid: value, position_2d, rotation_2d, scale_2d, method, bezier, blend_shape. Nothing was changed." % track_type_str)

	# Interpolation. Makima (smooth, no overshoot) is Godot 4.8+; its enum
	# values are looked up by name so this file still parses on older versions.
	var interpolation_str: String = optional_string(params, "interpolation", "")
	var interpolation := -1
	if not interpolation_str.is_empty():
		if not _INTERPOLATION_TYPES.has(interpolation_str):
			return error_invalid_params("Unknown interpolation '%s'. Valid: %s" % [interpolation_str, ", ".join(_INTERPOLATION_TYPES.keys())])
		var constant_name: String = _INTERPOLATION_TYPES[interpolation_str]
		if not ClassDB.class_get_enum_constants("Animation", "InterpolationType").has(constant_name):
			return error_requires_godot("add_animation_track interpolation '%s'" % interpolation_str, "4.8")
		interpolation = ClassDB.class_get_integer_constant("Animation", constant_name)

	var update_mode_str: String = optional_string(params, "update_mode", "")
	if not update_mode_str.is_empty():
		if not update_mode_str in ["continuous", "discrete", "capture"]:
			return error_invalid_params("Unknown update_mode '%s'. Valid: continuous, discrete, capture. Nothing was changed." % update_mode_str)
		if track_type != Animation.TYPE_VALUE:
			return error_invalid_params("update_mode is for value tracks only, not for '%s'. Nothing was changed." % track_type_str)

	var track_idx := anim.get_track_count()
	var undo_redo := get_undo_redo()
	undo_redo.create_action("MCP: Add animation track", UndoRedo.MERGE_DISABLE, player)
	undo_redo.add_do_method(anim, "add_track", track_type, track_idx)
	undo_redo.add_do_method(anim, "track_set_path", track_idx, NodePath(track_path))
	if interpolation >= 0:
		undo_redo.add_do_method(anim, "track_set_interpolation_type", track_idx, interpolation)

	if not update_mode_str.is_empty():
		match update_mode_str:
			"continuous": undo_redo.add_do_method(anim, "value_track_set_update_mode", track_idx, Animation.UPDATE_CONTINUOUS)
			"discrete": undo_redo.add_do_method(anim, "value_track_set_update_mode", track_idx, Animation.UPDATE_DISCRETE)
			"capture": undo_redo.add_do_method(anim, "value_track_set_update_mode", track_idx, Animation.UPDATE_CAPTURE)
	undo_redo.add_undo_method(anim, "remove_track", track_idx)
	undo_redo.commit_action()

	var track_out := {"track_index": track_idx, "track_path": track_path, "track_type": track_type_str}
	if interpolation >= 0:
		track_out["interpolation"] = interpolation_str
	var needs_property := track_type in [Animation.TYPE_VALUE, Animation.TYPE_BEZIER]
	if target["node"] == null or (needs_property and not target["has_property"]):
		track_out["warning"] = "This track does nothing as things are: %s" % target["problem"]
	return success(_with_sharers(track_out, anim, player))


func _set_animation_keyframe(params: Dictionary) -> Dictionary:
	var result := require_string(params, "node_path")
	if result[1] != null:
		return result[1]
	var node_path: String = result[0]

	var result2 := require_string(params, "animation")
	if result2[1] != null:
		return result2[1]
	var anim_name: String = result2[0]

	var player := _find_animation_player(node_path)
	if player == null:
		return error_not_found("AnimationPlayer at '%s'" % node_path)

	var anim := player.get_animation(anim_name)
	if anim == null:
		return error_not_found("Animation '%s'" % anim_name)

	var wrong := guard_values(params, {"track_index": TYPE_INT, "time": TYPE_FLOAT, "easing": TYPE_FLOAT})
	if not wrong.is_empty():
		return wrong
	var track_index: int = optional_int(params, "track_index", 0)
	if track_index < 0 or track_index >= anim.get_track_count():
		return error_invalid_params("Invalid track_index: %d" % track_index)

	var blocked := _guard_saved(player, anim)
	if not blocked.is_empty():
		return blocked

	var time: float = optional_float(params, "time", 0.0)
	if time < 0.0 or not is_finite(time):
		return error_invalid_params("Nothing was changed. time must be 0 or more, not %s" % str(params["time"]))
	var old_key_idx := _find_animation_key_at_time(anim, track_index, time)
	var had_old_key := old_key_idx >= 0
	var old_value: Variant = anim.track_get_key_value(track_index, old_key_idx) if had_old_key else null
	var old_easing: float = anim.track_get_key_transition(track_index, old_key_idx) if had_old_key else 1.0

	var read := _read_key(player, anim, track_index, params.get("value"))
	if not read["ok"]:
		return error_invalid_params("Nothing was changed. value: %s" % read["error"])
	var value: Variant = read["value"]
	if anim.track_get_type(track_index) == Animation.TYPE_BEZIER and had_old_key:
		# Keep the handles of the key.
		value = [value[0]] + (old_value as Array).slice(1)
	var easing: float = optional_float(params, "easing", old_easing)

	# With the player as context: the step belongs to the scene, so undo in the
	# scene takes it back and Godot knows that the scene has changed.
	var undo_redo := get_undo_redo()
	undo_redo.create_action("MCP: Set animation keyframe", UndoRedo.MERGE_DISABLE, player)
	undo_redo.add_do_method(self, "_upsert_animation_key", anim, track_index, time, value, easing)
	undo_redo.add_undo_method(self, "_restore_animation_key", anim, track_index, time, had_old_key, old_value, old_easing)
	# Godot marks only the objects of the step as edited, and writes an animation
	# with a file of its own only when it has that mark.
	undo_redo.add_do_method(anim, "emit_changed")
	undo_redo.add_undo_method(anim, "emit_changed")
	undo_redo.commit_action()

	var key_idx := _find_animation_key_at_time(anim, track_index, time)
	if key_idx < 0:
		return error_internal("Godot did not accept this key for track %d. Nothing was changed." % track_index)

	var payload := {
		"track_index": track_index,
		"time": time,
		"key_index": key_idx,
		"value": str(anim.track_get_key_value(track_index, key_idx)),
		"easing": anim.track_get_key_transition(track_index, key_idx),
	}
	if time > anim.length and not is_equal_approx(time, anim.length):
		payload["warning"] = "The animation is only %s s long, so this key is never reached. Make the animation longer (its property 'length') or use an earlier time." % anim.length
	return success(_with_sharers(payload, anim, player))


## What a track animates: {node, has_property, type, problem}. Paths start at
## the player's root_node. type is TYPE_NIL when it is not known.
func _track_target(player: AnimationPlayer, path: NodePath) -> Dictionary:
	var out := {"node": null, "has_property": false, "type": TYPE_NIL, "problem": ""}
	var base := player.get_node_or_null(player.root_node)
	if base == null:
		out["problem"] = "the AnimationPlayer's root_node '%s' does not exist" % player.root_node
		return out
	var node := base.get_node_or_null(NodePath(str(path.get_concatenated_names())))
	if node == null:
		out["problem"] = "there is no node '%s' below %s" % [path.get_concatenated_names(), base.name]
		return out
	out["node"] = node
	if path.get_subname_count() == 0:
		out["problem"] = "the path names no property; write '%s:property'" % path
		return out
	var value: Variant = node.get_indexed(NodePath(":" + str(path.get_concatenated_subnames())))
	if value != null:
		out["has_property"] = true
		out["type"] = typeof(value)
		return out
	for info: Dictionary in node.get_property_list():
		if info["name"] == str(path.get_subname(0)):
			out["has_property"] = true
			if path.get_subname_count() == 1:
				out["type"] = info["type"]
			return out
	out["problem"] = "%s has no property '%s'" % [node.name, path.get_concatenated_subnames()]
	return out


## The value of a key as its track needs it: {ok, value, error}.
func _read_key(player: AnimationPlayer, anim: Animation, track: int, raw: Variant) -> Dictionary:
	match anim.track_get_type(track):
		Animation.TYPE_VALUE:
			var path := anim.track_get_path(track)
			var target := _track_target(player, path)
			var type: int = target["type"]
			if type == TYPE_NIL and anim.track_get_key_count(track) > 0:
				type = typeof(anim.track_get_key_value(track, 0))
			var read := _read_as(raw, type)
			if read["ok"] and read["value"] is Resource and target["has_property"] and path.get_subname_count() == 1:
				for info: Dictionary in target["node"].get_property_list():
					if info["name"] == str(path.get_subname(0)):
						read["error"] = ValueParser._misfit(target["node"], info, read["value"])
						read["ok"] = str(read["error"]).is_empty()
			return read
		Animation.TYPE_BEZIER:
			var number := _read_as(raw, TYPE_FLOAT)
			if not number["ok"]:
				number["error"] += " (a bezier track animates one number, e.g. Sprite:position:x)"
				return number
			return {"ok": true, "value": [number["value"], 0.0, 0.0, 0.0, 0.0], "error": ""}
		Animation.TYPE_METHOD:
			var text := str(raw).strip_edges()
			if raw is String and text.trim_suffix("()").is_valid_identifier():
				return {"ok": true, "value": {"method": StringName(text.trim_suffix("()")), "args": []}, "error": ""}
			var entry := _read_as(raw, TYPE_DICTIONARY)
			if not entry["ok"] or str(entry["value"].get("method", "")).is_empty() or not entry["value"].get("args", []) is Array:
				return {"ok": false, "value": null, "error": "a method track needs the name of a method, or {\"method\": \"name\", \"args\": []}"}
			return {"ok": true, "value": {"method": StringName(str(entry["value"]["method"])), "args": entry["value"].get("args", [])}, "error": ""}
		Animation.TYPE_POSITION_3D, Animation.TYPE_SCALE_3D:
			return _read_as(raw, TYPE_VECTOR3)
		Animation.TYPE_ROTATION_3D:
			return _read_as(raw, TYPE_QUATERNION)
		Animation.TYPE_BLEND_SHAPE:
			return _read_as(raw, TYPE_FLOAT)
	return _read_as(raw, TYPE_NIL)


func _read_as(raw: Variant, type: int) -> Dictionary:
	if type in [TYPE_STRING, TYPE_STRING_NAME, TYPE_NODE_PATH] and raw is float and raw == floorf(raw) and absf(raw) < 1e15:
		raw = int(raw)  # JSON has no whole numbers
	var one := ValueParser.convert_value(raw, type)
	# A whole-number property can have keys in between.
	if not one["ok"] and type == TYPE_INT:
		one = ValueParser.convert_value(raw, TYPE_FLOAT)
	if one["ok"] and not (type == TYPE_NIL and one["value"] is String):
		return one
	# Something to work out, such as "deg_to_rad(90)" or "Vector2(1, 2) * 3".
	if raw is String:
		var expression := Expression.new()
		if expression.parse(raw) == OK:
			var result: Variant = expression.execute([], null, false)
			if not expression.has_execute_failed() and result != null and not result is Object:
				var worked_out := ValueParser.convert_value(result, type)
				if worked_out["ok"]:
					return worked_out
	return one


func _get_animation_info(params: Dictionary) -> Dictionary:
	var result := require_string(params, "node_path")
	if result[1] != null:
		return result[1]
	var node_path: String = result[0]

	var result2 := require_string(params, "animation")
	if result2[1] != null:
		return result2[1]
	var anim_name: String = result2[0]

	var player := _find_animation_player(node_path)
	if player == null:
		return error_not_found("AnimationPlayer at '%s'" % node_path)

	var anim := player.get_animation(anim_name)
	if anim == null:
		return error_not_found("Animation '%s'" % anim_name)

	var tracks: Array = []
	for i in anim.get_track_count():
		var track_info := {
			"index": i,
			"path": str(anim.track_get_path(i)),
			"type": anim.track_get_type(i),
			"key_count": anim.track_get_key_count(i),
		}
		var keys: Array = []
		for k in anim.track_get_key_count(i):
			keys.append({
				"time": anim.track_get_key_time(i, k),
				"value": str(anim.track_get_key_value(i, k)),
				"easing": anim.track_get_key_transition(i, k),
			})
		track_info["keys"] = keys
		tracks.append(track_info)

	return success({
		"name": anim_name,
		"length": anim.length,
		"loop_mode": anim.loop_mode,
		"step": anim.step,
		"tracks": tracks,
	})


func _remove_animation(params: Dictionary) -> Dictionary:
	var result := require_string(params, "node_path")
	if result[1] != null:
		return result[1]
	var node_path: String = result[0]

	var result2 := require_string(params, "name")
	if result2[1] != null:
		return result2[1]
	var anim_name: String = result2[0]

	var player := _find_animation_player(node_path)
	if player == null:
		return error_not_found("AnimationPlayer at '%s'" % node_path)

	var lib := player.get_animation_library("")
	if lib == null or not lib.has_animation(anim_name):
		return error_not_found("Animation '%s'" % anim_name)

	var blocked := _guard_saved(player, lib)
	if not blocked.is_empty():
		return blocked

	var anim := lib.get_animation(anim_name)
	var undo_redo := get_undo_redo()
	undo_redo.create_action("MCP: Remove animation %s" % anim_name)
	undo_redo.add_do_method(lib, "remove_animation", anim_name)
	undo_redo.add_undo_method(lib, "add_animation", anim_name, anim)
	undo_redo.add_undo_reference(anim)
	undo_redo.commit_action()
	return success(_with_sharers({"name": anim_name, "removed": true}, lib, player))


func _find_animation_key_at_time(anim: Animation, track_index: int, time: float) -> int:
	for key_index: int in anim.track_get_key_count(track_index):
		if is_equal_approx(anim.track_get_key_time(track_index, key_index), time):
			return key_index
	return -1


func _upsert_animation_key(anim: Animation, track_index: int, time: float, value: Variant, easing: float) -> void:
	var key_idx := _find_animation_key_at_time(anim, track_index, time)
	if key_idx < 0:
		key_idx = anim.track_insert_key(track_index, time, value)
	else:
		anim.track_set_key_value(track_index, key_idx, value)
	if key_idx >= 0:
		anim.track_set_key_transition(track_index, key_idx, easing)


func _restore_animation_key(anim: Animation, track_index: int, time: float, had_old_key: bool, old_value: Variant, old_easing: float) -> void:
	var key_idx := _find_animation_key_at_time(anim, track_index, time)
	if had_old_key:
		if key_idx < 0:
			key_idx = anim.track_insert_key(track_index, time, old_value)
		else:
			anim.track_set_key_value(track_index, key_idx, old_value)
		anim.track_set_key_transition(track_index, key_idx, old_easing)
	elif key_idx >= 0:
		anim.track_remove_key(track_index, key_idx)
