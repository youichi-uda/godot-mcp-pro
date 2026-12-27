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

	var answer := await _send_game_command("set_node_property", {
		"node_path": result[0],
		"property": prop_result[0],
		"value": params["value"],
		"look_id": new_input_ack_id(),
	})
	if answer.has("result") and answer["result"].has("look_id"):
		var done: Dictionary = answer["result"]
		var path := get_game_user_dir().path_join(Inspector.LOOK_PATH.trim_prefix("user://") + str(done["look_id"]))
		done.erase("look_id")
		var seen := ""
		var limit_ms := Time.get_ticks_msec() + Inspector.LOOK_AGAIN_MS
		while seen.is_empty() and Time.get_ticks_msec() < limit_ms and get_editor().is_playing_scene():
			await get_tree().create_timer(0.02).timeout
			if FileAccess.file_exists(path):
				seen = FileAccess.get_file_as_string(path)
		if FileAccess.file_exists(path):
			DirAccess.remove_absolute(path)
		if seen == "back":
			done["note"] = (str(done.get("note", "")) + " '%s' had its old value %s again a moment later: the game sets it by itself, or has already made use of the new one. For a change that stays, set what the game makes it from." % [prop_result[0], JSON.stringify(done["old_value"]).left(200)]).strip_edges()
	return answer


func _execute_game_script(params: Dictionary) -> Dictionary:
	var result := require_string(params, "code")
	if result[1] != null:
		return result[1]

	# Code with `await` (timers, signals, frames) runs as a coroutine and is
	# waited for, so it may need longer than the default.
	var timeout_sec: float = clampf(optional_float(params, "timeout_sec", 10.0), 1.0, 120.0)
	var deadline_ms := Time.get_ticks_msec() + int(timeout_sec * 1000.0)
	# `var x := f()` does not compile when the type of f() is not known. Nothing
	# has run then, so it is tried again with `var x = f()`.
	var untyped: Array = []
	var answer := {}
	var watch := {}
	var session := _play_session_gen
	while true:
		watch = {"running": true, "stops": [], "others": 0, "held": {}, "source": Inspector.build_execute_script_source(result[0]).split("\n")}
		_watch_for_errors(watch)
		answer = await _send_game_command("execute_script", {"code": result[0], "untyped": untyped}, maxf((deadline_ms - Time.get_ticks_msec()) / 1000.0, 0.5), func() -> Dictionary: return {} if (watch["held"] as Dictionary).is_empty() else {"held": true})
		watch["running"] = false
		if answer.has("held"):
			return _held_answer(watch, result[0], answer["sent"])
		if not answer.has("error") or not str(answer["error"]["message"]).contains("Script compilation failed"):
			break
		var why := await _why_not_compiled(result[0], untyped, watch["stops"])
		if session != _play_session_gen:
			return error(-32000, "The game was restarted before the code could run", {"suggestion": "Nothing of it has run. Send it again."})
		if not str(why["variable"]).is_empty() and untyped.size() < 40 and Time.get_ticks_msec() < deadline_ms - 500:
			untyped.append([why["line"], why["variable"]])
			continue
		if not str(why["text"]).is_empty():
			answer["error"]["message"] = "Script compilation failed: %s" % why["text"]
			return answer
		break
	answer = _with_script_errors(answer, watch["stops"], result[0])
	if not untyped.is_empty() and answer.has("result"):
		var names := ", ".join(PackedStringArray(untyped.map(func(one: Array) -> String: return one[1])))
		answer["result"]["changed"] = "`var x := …` was run as `var x = …` for %s: the type of the value is not known" % names
	return answer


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
## wrong while execute_game_script waits, and lets the game go on, instead of
## leaving it halted until the time is up: errors in the code itself, and up to
## three in the game's own scripts. A breakpoint is left to its owner. When the
## game stays halted, watch["held"] says where, and the call ends.
func _watch_for_errors(watch: Dictionary) -> void:
	var debugger := _find_script_editor_debugger()
	if debugger == null:
		return
	var seen := {}
	var seen_ms := 0
	if not debugger.is_connected("debug_data", _collect_variables):
		debugger.connect("debug_data", _collect_variables)
	while watch["running"] and is_instance_valid(debugger):
		await get_tree().create_timer(0.1).timeout
		var stop := read_stop(debugger)
		if stop.is_empty():
			seen = {}
			continue
		# The page needs a moment to change after Continue.
		if not watch["running"] or not is_debugger_paused() or (stop == seen and Time.get_ticks_msec() - seen_ms < 500):
			continue
		var ours: bool = stop["frames"].any(_is_sent_code)
		var breakpoint_there: bool = stop["reason"].begins_with("Breakpoint")
		if not breakpoint_there and (ours or watch["others"] < 3):
			seen = stop.duplicate()
			if not stop["reason"].begins_with("Parser Error"):
				stop["values"] = await _values_at(stop, watch)
			if not ours:
				watch["others"] += 1
			seen_ms = Time.get_ticks_msec()
			watch["stops"].append(stop)
			try_debugger_continue()
		else:
			watch["held"] = stop


static func _is_sent_code(frame: Dictionary) -> bool:
	return str(frame["file"]).begins_with("gdscript://")


## The game stays halted, so waiting makes no sense.
func _held_answer(watch: Dictionary, code: String, sent: String) -> Dictionary:
	const UNKNOWN := "It is not known whether the code has begun: another program has the request file open. Look at the game's state before you send it again"
	var stop: Dictionary = watch["held"]
	var where := describe_stop(stop)
	var stopped_at := {"reason": stop["reason"], "file": stop["file"], "line": stop["line"], "function": stop["function"]}
	if stop["reason"].begins_with("Breakpoint"):
		return error(-32000, "The game is stopped at a breakpoint (%s). %s" % [where, {"yes": "The code has begun and goes on when the game does. Do not send it again now, it would run twice", "no": "Nothing was sent", "unknown": UNKNOWN}[sent]], {
			"stopped_at": stopped_at,
			"suggestion": "Ask the person at the editor to press Continue, or to remove the breakpoint. Or stop_scene and play_scene.",
		})
	var told := _with_script_errors(error(-32000, "The game's own scripts fail again and again (%s). %s" % [where, {"yes": "The code has begun and has not finished", "no": "Nothing was sent", "unknown": UNKNOWN}[sent]]), watch["stops"], code)
	told["error"]["data"] = {"stopped_at": stopped_at, "suggestion": "If the code that was sent took something away that the game needs, start again with stop_scene and play_scene. Else fix the script."}
	return told


## The variables where the game was stopped last: [name, 0 local / 1 member / 2
## global, type, value]. Godot sends them one by one after each stop.
var _stop_variables: Array = []
var _stop_variables_count := -1


func _collect_variables(message: String, data: Array) -> void:
	match message:
		"debug_enter":
			_stop_variables = []
			_stop_variables_count = -1
		"stack_frame_vars":
			_stop_variables = []
			_stop_variables_count = int(data[0])
		"stack_frame_var":
			_stop_variables.append(data.slice(0, 4))


## "a = null, b = 3": the variables where it stopped, those of the line first.
func _values_at(stop: Dictionary, watch: Dictionary) -> String:
	const MAX_CHARACTERS := 400
	var until := Time.get_ticks_msec() + 500
	while _stop_variables_count < 0 or _stop_variables.size() < _stop_variables_count:
		if Time.get_ticks_msec() > until:
			return ""
		await get_tree().process_frame
	var line := ""
	if not _is_sent_code(stop):
		var lines := FileAccess.get_file_as_string(stop["file"]).split("\n")
		line = lines[stop["line"] - 1] if stop["line"] >= 1 and stop["line"] <= lines.size() else ""
	else:
		line = watch["source"][stop["line"] - 1] if stop["line"] >= 1 and stop["line"] <= watch["source"].size() else ""
	var named: PackedStringArray = []
	var others: PackedStringArray = []
	for one: Array in _stop_variables:
		var variable := str(one[0])
		if variable.begins_with("_mcp") or int(one[1]) == 2:
			continue
		var in_line := RegEx.create_from_string("(?<![\\w.])%s\\b" % variable).search(line) != null if variable.is_valid_identifier() else false
		var value := "(an object)" if one[3] is EncodedObjectAsID else (JSON.stringify(one[3]) if one[3] is String else str(one[3]))
		var text := "%s = %s" % [variable, value if value.length() <= 80 else value.left(80) + "…"]
		if in_line:
			named.append(text)
		elif int(one[1]) == 0:
			others.append(text)
	var out := ""
	for text in named + others:
		if out.length() + text.length() > MAX_CHARACTERS:
			return out + ", …"
		out += (", " if not out.is_empty() else "") + text
	return out


## The game only knows that code does not compile. The debugger has the reason, or
## else the editor's own analyser: {text, line: in the source that the game
## compiles, variable: one whose type could not be told}.
func _why_not_compiled(code: String, untyped: Array, stops: Array) -> Dictionary:
	var source := Inspector.build_execute_script_source(code)
	for one: Array in untyped:
		source = CodeLines.without_inferred_type(source, one[0], one[1])
	var reason := ""
	var line := 0
	for stop: Dictionary in stops:
		if _is_sent_code(stop) and stop["reason"].begins_with("Parser Error"):
			reason = stop["reason"].trim_prefix("Parser Error").trim_prefix(":").strip_edges()
			line = stop["line"]
			break
	if reason.is_empty():
		var lint: Node = load("res://addons/godot_mcp/commands/gdscript_lint_commands.gd").new()
		add_child(lint)
		var read: Dictionary = await lint._lsp_diagnostics(source, "res://__mcp_game_script__.gd", 5.0, 0)
		if is_instance_valid(lint):
			lint.queue_free()
		for one: Dictionary in read.get("diagnostics", []):
			if int(one.get("severity", 1)) == 1:
				reason = str(one.get("message", ""))
				line = int((one.get("range", {}) as Dictionary).get("start", {}).get("line", -1)) + 1
				break
	var out := {"text": "", "line": line, "variable": ""}
	if reason.is_empty():
		return out
	var lines := source.split("\n")
	out["text"] = "%s, at %s" % [reason.trim_suffix("."), _line_of(code, lines, line)] if line >= 1 and line <= lines.size() else reason.trim_suffix(".")
	var named := RegEx.create_from_string("^Cannot infer the type of \"(\\w+)\" variable").search(reason)
	if named == null and reason.begins_with("The variable type is being inferred from a Variant value") and line >= 1 and line <= lines.size():
		# It does not say which one. With two in the line, the wrong one could lose its type.
		var all := RegEx.create_from_string("\\bvar\\s+(\\w+)\\s*:\\s*=").search_all(CodeLines.without_texts(source).split("\n")[line - 1])
		named = all[0] if all.size() == 1 else null
	if named != null and not CodeLines.without_inferred_type(source, line, named.get_string(1)).is_empty():
		out["variable"] = named.get_string(1)
	return out


## A line of the source that the game compiles, as the caller knows it.
static func _line_of(code: String, lines: PackedStringArray, line: int) -> String:
	var own := Inspector.line_of_code(code, line)
	return "the line '%s'%s" % [lines[line - 1].strip_edges(), " (line %d)" % own if own > 0 else ""]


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
			where = _line_of(code, lines, line)
		var text := "%s, at %s" % [stop["reason"].trim_suffix("."), where]
		if not str(stop.get("values", "")).is_empty():
			text += " with %s" % stop["values"]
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
		if one.has("time_ms") and not one["time_ms"] is int and not one["time_ms"] is float:
			return error_invalid_params("Nothing was replayed. time_ms of event %d is not a number: %s" % [i + 1, JSON.stringify(one["time_ms"])])
	# Calculate timeout based on event duration
	var max_time_ms: int = 0
	for event_data: Dictionary in params["events"]:
		max_time_ms = maxi(max_time_ms, int(event_data.get("time_ms", 0)))
	var takes_sec := max_time_ms / 1000.0 / speed
	if takes_sec > MOST_REPLAY_SEC:
		return error_invalid_params("Nothing was replayed. This would take %d s, and a replay can take %d s at most. Raise speed, or replay it in parts." % [takes_sec, MOST_REPLAY_SEC])
	var answer := await _send_game_command("replay_recording", {
		"events": params["events"],
		"speed": speed,
	}, takes_sec + 10.0)
	if answer.has("error") and str(answer["error"]["message"]).contains("timed out"):
		answer["error"]["message"] += " A part of the recording may have been played. The rest will not be: the game drops it when it goes on."
	return answer


## runtime-tools.ts counts the same way and waits a little longer.
const MOST_REPLAY_SEC := 600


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

func _send_game_command(command: String, params: Dictionary = {}, timeout_sec: float = 5.0, give_up := Callable()) -> Dictionary:
	# Delegates to the shared helper in base_command.gd, which serialises game
	# commands (one request/response file pair) and tags each request with an
	# id. This file used to carry its own copy without either, so a command
	# from another file could overwrite a running capture's request or take
	# its reply.
	return await send_game_command(command, params, timeout_sec, give_up)

