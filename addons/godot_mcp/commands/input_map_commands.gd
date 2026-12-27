@tool
extends "res://addons/godot_mcp/commands/base_command.gd"

const ProjectCommands := preload("res://addons/godot_mcp/commands/project_commands.gd")


func get_commands() -> Dictionary:
	return {
		"get_input_actions": _get_input_actions,
		"set_input_action": _set_input_action,
	}


func _get_input_actions(params: Dictionary) -> Dictionary:
	var filter: String = optional_string(params, "filter", "")
	var include_builtin: bool = optional_bool(params, "include_builtin", false)
	var file := ProjectCommands.take_over_or_compare()

	# The project's actions live in ProjectSettings (input/<name>, the [input]
	# section of project.godot). The addon runs in the editor process, whose
	# InputMap holds the editor's own actions, not the project's: reading
	# InputMap returned 0 actions for a project that defines some.
	var actions: Dictionary = {}
	for prop: Dictionary in ProjectSettings.get_property_list():
		var key: String = prop.get("name", "")
		if not key.begins_with("input/"):
			continue
		var action_str := key.trim_prefix("input/")
		if action_str.is_empty() or action_str.contains("/"):
			continue
		# Godot's own ui_* actions are always present as project settings; they are
		# listed only with include_builtin. Only they have a default: the project
		# may have actions of its own whose name starts with ui_.
		var builtin := action_str.begins_with("ui_") and ProjectSettings.property_can_revert(key) and ProjectSettings.property_get_revert(key) != null
		if builtin and not include_builtin:
			continue
		if not filter.is_empty() and not action_str.contains(filter):
			continue
		var value: Variant = ProjectSettings.get_setting(key)
		if not value is Dictionary:
			continue
		actions[action_str] = _serialize_action(value)
		if builtin:
			actions[action_str]["builtin"] = true

	var out := {"actions": actions, "count": actions.size()}
	var in_file := {}
	for key: String in file.get("values", {}):
		if key.begins_with("input/") and (filter.is_empty() or key.trim_prefix("input/").contains(filter)):
			var value: Variant = file["values"][key]
			in_file[key.trim_prefix("input/")] = _serialize_action(value) if value is Dictionary else null
	if not in_file.is_empty():
		out["in_file"] = in_file
	if not file.is_empty() and (not in_file.is_empty() or file["values"].is_empty()):
		out["in_file_note"] = ProjectCommands.note_on_file(file)
	return success(out)


func _serialize_action(value: Dictionary) -> Dictionary:
	var events: Array = []
	for event: Variant in value.get("events", []):
		if event is InputEvent:
			events.append(_with_device(event))
	return {"deadzone": float(value.get("deadzone", 0.5)), "events": events}


func _set_input_action(params: Dictionary) -> Dictionary:
	var result := require_string(params, "action")
	if result[1] != null:
		return result[1]
	var action_name: String = result[0]
	for character: String in ["/", ":", "=", "\\", "\""]:
		if action_name.contains(character):
			return error_invalid_params("Nothing was changed. The name of an action cannot contain '%s': %s" % [character, action_name])

	if not params.has("events") or not params["events"] is Array:
		return error_invalid_params("'events' array is required")
	var event_defs: Array = params["events"]

	var blocked := guard_values(params, {"deadzone": TYPE_FLOAT})
	if blocked.is_empty():
		blocked = prepare_project_settings_write()
	if not blocked.is_empty():
		return blocked

	# An action that exists keeps its deadzone.
	var setting := "input/" + action_name
	var old: Variant = ProjectSettings.get_setting(setting, null)
	var old_deadzone: float = old.get("deadzone", 0.5) if old is Dictionary else 0.5
	var deadzone: float = optional_value(params, "deadzone", TYPE_FLOAT, old_deadzone)
	if deadzone < 0.0 or deadzone > 1.0:
		return error_invalid_params("Nothing was changed. deadzone goes from 0 to 1, not %s" % deadzone)

	# Build the events array
	var events: Array[InputEvent] = []
	for i in event_defs.size():
		var problem := _event_problem(event_defs[i])
		if not problem.is_empty():
			return error_invalid_params("Nothing was changed. Event %d: %s" % [i + 1, problem])
		events.append(_parse_event(event_defs[i]))

	# Save to ProjectSettings
	var setting_value := {
		"deadzone": deadzone,
		"events": events,
	}

	ProjectSettings.set_setting(setting, setting_value)
	blocked = save_project_settings_checked({setting: old})
	if not blocked.is_empty():
		return blocked

	# Also update the runtime InputMap. The editor itself is used with the ui_ actions.
	if action_name.begins_with("ui_"):
		pass
	elif not InputMap.has_action(action_name):
		InputMap.add_action(action_name, deadzone)
	else:
		InputMap.action_set_deadzone(action_name, deadzone)
		InputMap.action_erase_events(action_name)
	if not action_name.begins_with("ui_"):
		for event in events:
			InputMap.action_add_event(action_name, event)

	var out := {
		"action": action_name,
		"deadzone": deadzone,
		"events_count": events.size(),
		"events": events.map(_with_device),
		"saved": true,
	}
	var removed: Array = []
	for event: Variant in old.get("events", []) if old is Dictionary else []:
		if event is InputEvent and not events.any(_is_same_event.bind(event)):
			removed.append(_with_device(event))
	if not removed.is_empty():
		out["removed_events"] = removed
	return success(out)


## Godot's is_match() does not look at the device. With joypads that is which player
## it is for; a key has other numbers there in other versions, and means the same.
func _is_same_event(one: InputEvent, other: InputEvent) -> bool:
	return one.is_match(other) and (one.device == other.device or not (one is InputEventJoypadButton or one is InputEventJoypadMotion))


func _with_device(event: InputEvent) -> Dictionary:
	var info := _serialize_event(event)
	info["device"] = event.device
	return info


func _serialize_event(event: InputEvent) -> Dictionary:
	if event is InputEventKey:
		var key_event: InputEventKey = event
		var info := {
			"type": "key",
			"keycode": OS.get_keycode_string(key_event.keycode) if key_event.keycode != KEY_NONE else "",
			"physical_keycode": OS.get_keycode_string(key_event.physical_keycode) if key_event.physical_keycode != KEY_NONE else "",
		}
		if key_event.ctrl_pressed: info["ctrl"] = true
		if key_event.shift_pressed: info["shift"] = true
		if key_event.alt_pressed: info["alt"] = true
		if key_event.meta_pressed: info["meta"] = true
		return info
	elif event is InputEventMouseButton:
		var mb_event: InputEventMouseButton = event
		return {
			"type": "mouse_button",
			"button_index": mb_event.button_index,
		}
	elif event is InputEventJoypadButton:
		var jb_event: InputEventJoypadButton = event
		return {
			"type": "joypad_button",
			"button_index": jb_event.button_index,
		}
	elif event is InputEventJoypadMotion:
		var jm_event: InputEventJoypadMotion = event
		return {
			"type": "joypad_motion",
			"axis": jm_event.axis,
			"axis_value": jm_event.axis_value,
		}
	return {"type": event.get_class()}


func _parse_event(def: Dictionary) -> InputEvent:
	var event := _parse_event_body(def)
	if event != null:
		# Match Godot's own Input Map editor, which saves "All Devices" (-1).
		# The constructor default is 0 for joypads (only the first pad) and,
		# on 4.7+, 16/32 for keyboard/mouse; either silently narrows the binding.
		event.device = int(def.get("device", -1))
	return event


## What is wrong with an event as it was given, or "".
func _event_problem(def: Variant) -> String:
	if not def is Dictionary:
		return "it has to be an object such as {\"type\": \"key\", \"keycode\": \"Space\"}"
	match def.get("type", ""):
		"key":
			var has_key := false
			for field: String in ["keycode", "physical_keycode"]:
				var key_name := str(def.get(field, ""))
				if key_name.is_empty():
					continue
				has_key = true
				if OS.find_keycode_from_string(key_name) == KEY_NONE:
					return "Godot knows no key '%s'. Use its names: A, 1, F1, Space, Enter, Escape, Tab, Backspace, Shift, Ctrl, Alt, Left, Right, Up, Down, Kp 1, Comma, Period, Slash" % key_name
			return "" if has_key else "a key event needs 'keycode' or 'physical_keycode'"
		"mouse_button":
			return "" if _is_index(def, "button_index", 1, 9) else "a mouse button has an index from 1 to 9 (1 left, 2 right, 3 middle, 4 wheel up, 5 wheel down)"
		"joypad_button":
			return "" if _is_index(def, "button_index", 0, JOY_BUTTON_MAX - 1) else "a joypad button has an index from 0 to %d" % (JOY_BUTTON_MAX - 1)
		"joypad_motion":
			return "" if _is_index(def, "axis", 0, JOY_AXIS_MAX - 1) else "a joypad axis has an index from 0 to %d (0 left stick x, 1 left stick y, 2 right stick x, 3 right stick y, 4 and 5 the triggers)" % (JOY_AXIS_MAX - 1)
	return "unknown type '%s'. Use key, mouse_button, joypad_button or joypad_motion" % str(def.get("type", ""))


## Is the field a whole number in this range? A missing one takes its default,
## which the answer shows.
func _is_index(def: Dictionary, field: String, lowest: int, highest: int) -> bool:
	var value: Variant = def.get(field, lowest)
	return (value is int or value is float) and value == floorf(value) and value >= lowest and value <= highest


func _parse_event_body(def: Dictionary) -> InputEvent:
	var type: String = def.get("type", "")
	match type:
		"key":
			var event := InputEventKey.new()
			var keycode_str: String = def.get("keycode", "")
			if not keycode_str.is_empty():
				event.keycode = OS.find_keycode_from_string(keycode_str)
			var phys_str: String = def.get("physical_keycode", "")
			if not phys_str.is_empty():
				event.physical_keycode = OS.find_keycode_from_string(phys_str)
			event.ctrl_pressed = def.get("ctrl", false)
			event.shift_pressed = def.get("shift", false)
			event.alt_pressed = def.get("alt", false)
			event.meta_pressed = def.get("meta", false)
			return event
		"mouse_button":
			var event := InputEventMouseButton.new()
			event.button_index = int(def.get("button_index", 1))
			return event
		"joypad_button":
			var event := InputEventJoypadButton.new()
			event.button_index = int(def.get("button_index", 0))
			return event
		"joypad_motion":
			var event := InputEventJoypadMotion.new()
			event.axis = int(def.get("axis", 0))
			event.axis_value = float(def.get("axis_value", 1.0))
			return event
	return null
