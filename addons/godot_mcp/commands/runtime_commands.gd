@tool
extends "res://addons/godot_mcp/commands/base_command.gd"

## Editor-side commands for runtime game inspection.
## Communicates with MCPGameInspector autoload via file-based IPC.

const CodeLines := preload("res://addons/godot_mcp/utils/code_lines.gd")
const Inspector := preload("res://addons/godot_mcp/mcp_game_inspector_service.gd")


func get_commands() -> Dictionary:
	return {
		"get_game_scene_tree": _get_game_scene_tree,
		"get_game_node_properties": _get_game_node_properties,
		"set_game_node_property": _set_game_node_property,
		"capture_frames": _capture_frames,
		"record_frames": _record_frames,
		"monitor_properties": _monitor_properties,
		"execute_game_script": _execute_game_script,
		"start_recording": _start_recording,
		"stop_recording": _stop_recording,
		"replay_recording": _replay_recording,
		"find_nodes_by_script": _find_nodes_by_script,
		"get_autoload": _get_autoload,
		"batch_get_properties": _batch_get_properties,
		"find_ui_elements": _find_ui_elements,
		"click_button_by_text": _click_button_by_text,
		"wait_for_node": _wait_for_node,
		"find_nearby_nodes": _find_nearby_nodes,
		"navigate_to": _navigate_to,
		"move_to": _move_to,
		"watch_signals": _watch_signals,
	}


func _get_game_scene_tree(params: Dictionary) -> Dictionary:
	var max_depth: int = optional_int(params, "max_depth", -1)
	var cmd_params := {"max_depth": max_depth}

	var script_filter: String = optional_string(params, "script_filter")
	if not script_filter.is_empty():
		cmd_params["script_filter"] = script_filter

	var type_filter: String = optional_string(params, "type_filter")
	if not type_filter.is_empty():
		cmd_params["type_filter"] = type_filter

	var named_only: bool = optional_bool(params, "named_only", false)
	if named_only:
		cmd_params["named_only"] = true

	return await _send_game_command("get_scene_tree", cmd_params)


func _get_game_node_properties(params: Dictionary) -> Dictionary:
	var result := require_string(params, "node_path")
	if result[1] != null:
		return result[1]

	var cmd_params := {"node_path": result[0]}
	# Optional property filter
	if params.has("properties") and params["properties"] is Array:
		cmd_params["properties"] = params["properties"]

	return await _send_game_command("get_node_properties", cmd_params)


func _set_game_node_property(params: Dictionary) -> Dictionary:
	var result := require_string(params, "node_path")
	if result[1] != null:
		return result[1]

	var prop_result := require_string(params, "property")
	if prop_result[1] != null:
		return prop_result[1]

	if not params.has("value"):
		return error_invalid_params("Missing required parameter: value")

	return await _send_game_command("set_node_property", {
		"node_path": result[0],
		"property": prop_result[0],
		"value": params["value"],
	})


func _execute_game_script(params: Dictionary) -> Dictionary:
	var result := require_string(params, "code")
	if result[1] != null:
		return result[1]

	# Code with `await` (timers, signals, frames) runs as a coroutine and is
	# waited for, so it may need longer than the default.
	var timeout_sec: float = clampf(optional_float(params, "timeout_sec", 10.0), 1.0, 120.0)
	var watch := {"running": true, "stops": []}
	_watch_for_errors(watch)
	var answer := await _send_game_command("execute_script", {
		"code": result[0],
	}, timeout_sec)
	watch["running"] = false
	if answer.has("error") and str(answer["error"]["message"]).contains("Script compilation failed"):
		var why := await _why_not_compiled(result[0])
		if not why.is_empty():
			answer["error"]["message"] = "Script compilation failed: %s" % why
	return _with_script_errors(answer, watch["stops"], result[0])


## The debugger's "Stack Trace" and "Errors" pages. Found by what is in them:
## their names are translated, and the Errors page has the count in its name.
static func debugger_page(debugger: Node, columns: int) -> Control:
	if debugger == null:
		return null
	for tabs in debugger.get_children():
		if not tabs is TabContainer:
			continue
		for page in tabs.get_children():
			if page.get_class() != "VBoxContainer":
				continue
			for tree in page.find_children("*", "Tree", true, false):
				if (tree as Tree).columns == columns:
					return page
	return null


## The list of errors and warnings that the running game has sent, or null.
static func debugger_error_tree(debugger: Node) -> Tree:
	var page := debugger_page(debugger, 2)
	return page.find_children("*", "Tree", true, false)[0] if page != null else null


## Where the debugger holds the game: {reason, file, function, line, frames},
## or {} when the game runs.
static func read_stop(debugger: Node) -> Dictionary:
	var page := debugger_page(debugger, 1)
	if page == null:
		return {}
	var frames: Array = []
	var root := (page.find_children("*", "Tree", true, false)[0] as Tree).get_root()
	for item: TreeItem in (root.get_children() if root != null else []):
		var frame: Variant = item.get_metadata(0)
		if frame is Dictionary and frame.has("file"):
			frames.append(frame)
	if frames.is_empty():
		return {}
	var reason := ""
	for label in page.get_child(0).get_children():
		if label is Label or label is RichTextLabel:
			reason = str(label.get("text"))
			break
	return {"reason": reason, "file": str(frames[0]["file"]), "function": str(frames[0].get("function", "")), "line": int(frames[0].get("line", 0)), "frames": frames}


## A script error halts a game that runs under the debugger. Notes what went
## wrong in the code of execute_game_script and lets the game go on, instead of
## leaving it halted until the time is up. A breakpoint is left to its owner.
func _watch_for_errors(watch: Dictionary) -> void:
	var debugger := _find_script_editor_debugger()
	var seen := {}
	var seen_ms := 0
	while watch["running"] and is_instance_valid(debugger):
		await get_tree().create_timer(0.1).timeout
		var stop := read_stop(debugger)
		if stop.is_empty():
			seen = {}
			continue
		var ours: bool = stop["frames"].any(func(frame: Dictionary) -> bool: return str(frame["file"]).begins_with("gdscript://"))
		# The page needs a moment to change after Continue.
		if not watch["running"] or not ours or (stop == seen and Time.get_ticks_msec() - seen_ms < 500):
			continue
		seen = stop
		seen_ms = Time.get_ticks_msec()
		watch["stops"].append(stop)
		if not stop["reason"].begins_with("Breakpoint"):
			try_debugger_continue()


## The game only knows that code does not compile; the editor's own analyser says
## why. The line is quoted, because the code was put into a function.
func _why_not_compiled(code: String) -> String:
	var source := Inspector.build_execute_script_source(code)
	var lint: Node = load("res://addons/godot_mcp/commands/gdscript_lint_commands.gd").new()
	add_child(lint)
	var read: Dictionary = await lint._lsp_diagnostics(source, "res://__mcp_game_script__.gd", 5.0, 0)
	if is_instance_valid(lint):
		lint.queue_free()
	var lines := source.split("\n")
	for one: Dictionary in read.get("diagnostics", []):
		if int(one.get("severity", 1)) == 1:
			var line := int((one.get("range", {}) as Dictionary).get("start", {}).get("line", -1))
			var text := str(one.get("message", "")).trim_suffix(".")
			return "%s, at the line '%s'" % [text, lines[line].strip_edges()] if line >= 0 and line < lines.size() else text
	return ""


## The answer of the game, with the script errors that were seen meanwhile.
func _with_script_errors(answer: Dictionary, stops: Array, code: String) -> Dictionary:
	var lines := Inspector.build_execute_script_source(code).split("\n")
	var told: PackedStringArray = []
	var fatal := ""
	for stop: Dictionary in stops:
		var line: int = stop["line"]
		var ours: bool = stop["file"].begins_with("gdscript://")
		var where := "%s:%d" % [stop["file"], line]
		if ours and line >= 1 and line <= lines.size():
			where = "the line '%s'" % lines[line - 1].strip_edges()
		var text := "%s, at %s" % [stop["reason"].trim_suffix("."), where]
		if not text in told:
			told.append(text)
		if ours and stop["function"] == "_mcp_run" and not stop["reason"].begins_with("Breakpoint"):
			fatal = text
	if answer.has("error"):
		if not told.is_empty():
			answer["error"]["message"] = "%s. %s" % [str(answer["error"]["message"]).trim_suffix("."), "; ".join(told)]
		return answer
	var result: Dictionary = answer["result"]
	# Code that gets to its end has no return_value, so null comes from a
	# `return`, or from an error that did not halt the game.
	if fatal.is_empty() and result.has("return_value") and result["return_value"] == null and not code.contains("return"):
		fatal = "a script error, see get_editor_errors"
	if not fatal.is_empty():
		return error(-32000, "The code stopped before its end: %s. What it did until then stays done. Output until then: %s" % [fatal, result.get("output", [])])
	if not told.is_empty():
		result["script_errors"] = Array(told)
	return answer


func _capture_frames(params: Dictionary) -> Dictionary:
	var count: int = optional_int(params, "count", 5)
	var frame_interval: int = optional_int(params, "frame_interval", 10)
	var half_resolution: bool = optional_bool(params, "half_resolution", true)

	# Dynamic timeout: allow enough time for frame capture
	# At 60fps, 30 frames * 10 interval = 300 frames = 5 seconds + overhead
	var estimated_seconds: float = (count * frame_interval) / 60.0 + 2.0
	var timeout := minf(estimated_seconds, 25.0)

	var cmd_params := {
		"count": count,
		"frame_interval": frame_interval,
		"half_resolution": half_resolution,
	}
	if params.get("node_data") is Dictionary:
		cmd_params["node_data"] = params["node_data"]
	return await _send_game_command("capture_frames", cmd_params, timeout)


## As capture_frames, but the pictures stay on the disk: more and for longer.
func _record_frames(params: Dictionary) -> Dictionary:
	var cmd_params := {
		"count": optional_int(params, "count", 30),
		"frame_interval": optional_int(params, "frame_interval", 10),
		"half_resolution": optional_bool(params, "half_resolution", true),
		"folder": "user://mcp_recorded_frames/%s" % Time.get_datetime_string_from_system().replace(":", "-"),
	}
	if cmd_params["count"] < 1 or cmd_params["count"] > 600 or cmd_params["frame_interval"] < 1:
		return error_invalid_params("count is 1 to 600, and frame_interval 1 or more")
	if params.get("node_data") is Dictionary:
		cmd_params["node_data"] = params["node_data"]
	# 30 pictures per second, and time to write each of them.
	var timeout: float = cmd_params["count"] * (cmd_params["frame_interval"] / 30.0 + 0.2) + 5.0
	if timeout > 600.0:
		return error_invalid_params("%d pictures, one every %d frames, would take too long. Nothing was recorded. Ask for fewer, or record in parts." % [cmd_params["count"], cmd_params["frame_interval"]])
	return await _send_game_command("record_frames", cmd_params, timeout)


func _monitor_properties(params: Dictionary) -> Dictionary:
	var result := require_string(params, "node_path")
	if result[1] != null:
		return result[1]

	if not params.has("properties") or not params["properties"] is Array:
		return error_invalid_params("'properties' array is required")

	var frame_count: int = optional_int(params, "frame_count", 60)
	var frame_interval: int = optional_int(params, "frame_interval", 1)

	# Dynamic timeout
	var estimated_seconds: float = (frame_count * frame_interval) / 60.0 + 2.0
	var timeout := minf(estimated_seconds, 25.0)

	return await _send_game_command("monitor_properties", {
		"node_path": result[0],
		"properties": params["properties"],
		"frame_count": frame_count,
		"frame_interval": frame_interval,
	}, timeout)


func _start_recording(params: Dictionary) -> Dictionary:
	return await _send_game_command("start_recording", {})


func _stop_recording(params: Dictionary) -> Dictionary:
	return await _send_game_command("stop_recording", {}, 5.0)


func _replay_recording(params: Dictionary) -> Dictionary:
	# `for e: Dictionary in ...` raises on the first non-Dictionary entry,
	# aborting the handler before it can answer.
	var events_guard := require_dictionary_array(params, "events")
	if not events_guard.is_empty():
		return events_guard
	var blocked := guard_values(params, {"speed": TYPE_FLOAT})
	if not blocked.is_empty():
		return blocked
	var speed: float = optional_float(params, "speed", 1.0)
	if not speed > 0.0 or is_inf(speed):
		return error_invalid_params("Nothing was replayed. speed must be more than 0 (1 is as recorded), not %s" % str(params["speed"]))
	if (params["events"] as Array).is_empty():
		return error_invalid_params("Nothing was replayed: there are no events")
	for i: int in (params["events"] as Array).size():
		var one: Dictionary = params["events"][i]
		if not one.get("type") in ["key", "mouse_button", "mouse_motion", "action"]:
			return error_invalid_params("Nothing was replayed. Event %d has the unknown type '%s'. Pass the events as stop_recording returned them." % [i + 1, one.get("type", "")])
		for key: String in ["keycode", "physical_keycode"]:
			var key_name := str(one.get(key, ""))
			if one["type"] == "key" and not key_name.is_empty() and OS.find_keycode_from_string(key_name) == KEY_NONE:
				return error_invalid_params("Nothing was replayed. Event %d names a key that does not exist: '%s'" % [i + 1, key_name])
	# Calculate timeout based on event duration
	var max_time_ms: int = 0
	for event_data: Dictionary in params["events"]:
		# time_ms comes straight from JSON; int() raises on an array or object.
		var raw_t: Variant = event_data.get("time_ms", 0)
		var t: int = int(raw_t) if (raw_t is int or raw_t is float or raw_t is bool) else 0
		if t > max_time_ms:
			max_time_ms = t
	var timeout := (max_time_ms / 1000.0 / speed) + 5.0

	return await _send_game_command("replay_recording", {
		"events": params["events"],
		"speed": speed,
	}, minf(timeout, 120.0))


func _find_nodes_by_script(params: Dictionary) -> Dictionary:
	var result := require_string(params, "script")
	if result[1] != null:
		return result[1]

	var cmd_params := {"script": result[0]}
	if params.has("properties") and params["properties"] is Array:
		cmd_params["properties"] = params["properties"]

	return await _send_game_command("find_nodes_by_script", cmd_params)


func _get_autoload(params: Dictionary) -> Dictionary:
	var result := require_string(params, "name")
	if result[1] != null:
		return result[1]

	var cmd_params := {"name": result[0]}
	if params.has("properties") and params["properties"] is Array:
		cmd_params["properties"] = params["properties"]

	return await _send_game_command("get_autoload", cmd_params)


func _batch_get_properties(params: Dictionary) -> Dictionary:
	if not params.has("nodes") or not params["nodes"] is Array:
		return error_invalid_params("'nodes' array is required")

	return await _send_game_command("batch_get_properties", {
		"nodes": params["nodes"],
	})


func _find_ui_elements(params: Dictionary) -> Dictionary:
	var cmd_params := {}
	var type_filter: String = optional_string(params, "type_filter")
	if not type_filter.is_empty():
		cmd_params["type_filter"] = type_filter
	var answer := await _send_game_command("find_ui_elements", cmd_params)
	for element: Dictionary in unwrap_game_result(answer).get("elements", []):
		element.erase("whole_text")
	return answer


func _click_button_by_text(params: Dictionary) -> Dictionary:
	var result := require_string(params, "text")
	if result[1] != null:
		return result[1]

	var cmd_params := {"text": result[0]}
	var partial: bool = optional_bool(params, "partial", true)
	cmd_params["partial"] = partial

	return await _send_game_command("click_button_by_text", cmd_params)


func _wait_for_node(params: Dictionary) -> Dictionary:
	var result := require_string(params, "node_path")
	if result[1] != null:
		return result[1]

	var timeout: float = optional_float(params, "timeout", 5.0)
	var poll_frames: int = optional_int(params, "poll_frames", 5)

	return await _send_game_command("wait_for_node", {
		"node_path": result[0],
		"timeout": timeout,
		"poll_frames": poll_frames,
	}, timeout + 2.0)


func _find_nearby_nodes(params: Dictionary) -> Dictionary:
	if not params.has("position"):
		return error_invalid_params("Missing required parameter: position")

	var cmd_params: Dictionary = {"position": params["position"]}
	if params.has("radius"):
		cmd_params["radius"] = optional_float(params, "radius")
	var type_filter: String = optional_string(params, "type_filter")
	if not type_filter.is_empty():
		cmd_params["type_filter"] = type_filter
	var group_filter: String = optional_string(params, "group_filter")
	if not group_filter.is_empty():
		cmd_params["group_filter"] = group_filter
	if params.has("max_results"):
		cmd_params["max_results"] = optional_int(params, "max_results")

	return await _send_game_command("find_nearby_nodes", cmd_params)


func _navigate_to(params: Dictionary) -> Dictionary:
	if not params.has("target"):
		return error_invalid_params("Missing required parameter: target")

	var cmd_params: Dictionary = {"target": params["target"]}
	var player_path: String = optional_string(params, "player_path")
	if not player_path.is_empty():
		cmd_params["player_path"] = player_path
	var camera_path: String = optional_string(params, "camera_path")
	if not camera_path.is_empty():
		cmd_params["camera_path"] = camera_path
	if params.has("move_speed"):
		var blocked := guard_values(params, {"move_speed": TYPE_FLOAT})
		if not blocked.is_empty():
			return blocked
		if not optional_float(params, "move_speed") > 0.0:
			return error_invalid_params("move_speed must be more than 0, not %s" % str(params["move_speed"]))
		cmd_params["move_speed"] = optional_float(params, "move_speed")

	return await _send_game_command("navigate_to", cmd_params)


func _move_to(params: Dictionary) -> Dictionary:
	if not params.has("target"):
		return error_invalid_params("Missing required parameter: target")

	var cmd_params: Dictionary = {"target": params["target"]}
	var player_path: String = optional_string(params, "player_path")
	if not player_path.is_empty():
		cmd_params["player_path"] = player_path
	var camera_path: String = optional_string(params, "camera_path")
	if not camera_path.is_empty():
		cmd_params["camera_path"] = camera_path
	if params.has("arrival_radius"):
		cmd_params["arrival_radius"] = optional_float(params, "arrival_radius")
	if params.has("timeout"):
		cmd_params["timeout"] = optional_float(params, "timeout")
	if params.has("run"):
		cmd_params["run"] = optional_bool(params, "run")
	if params.has("look_at_target"):
		cmd_params["look_at_target"] = optional_bool(params, "look_at_target")

	# Dynamic timeout: game-side timeout + overhead for IPC polling
	var game_timeout: float = optional_float(params, "timeout", 15.0)
	var ipc_timeout: float = game_timeout + 5.0

	return await _send_game_command("move_to", cmd_params, ipc_timeout)


func _watch_signals(params: Dictionary) -> Dictionary:
	if not params.has("node_paths") or not params["node_paths"] is Array:
		return error_invalid_params("Missing required parameter: node_paths (Array)")

	var cmd_params: Dictionary = {"node_paths": params["node_paths"]}
	if params.has("signal_filter") and params["signal_filter"] is Array:
		cmd_params["signal_filter"] = params["signal_filter"]
	var duration_ms: int = optional_int(params, "duration_ms", 5000)
	cmd_params["duration_ms"] = duration_ms

	# Dynamic timeout: duration + overhead
	var timeout_sec: float = (duration_ms / 1000.0) + 5.0

	return await _send_game_command("watch_signals", cmd_params, timeout_sec)


# ── IPC Helper ────────────────────────────────────────────────────────────────

func _send_game_command(command: String, params: Dictionary = {}, timeout_sec: float = 5.0) -> Dictionary:
	# Delegates to the shared helper in base_command.gd, which serialises game
	# commands (one request/response file pair) and tags each request with an
	# id. This file used to carry its own copy without either, so a command
	# from another file could overwrite a running capture's request or take
	# its reply.
	return await send_game_command(command, params, timeout_sec)

