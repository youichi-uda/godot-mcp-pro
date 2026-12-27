@tool
extends "res://addons/godot_mcp/commands/base_command.gd"

## Test automation framework tools.
## Editor-side orchestration + runtime assertions via file-based IPC.

const MainLoopCheck := preload("res://addons/godot_mcp/utils/main_loop_check.gd")
const InputService := preload("res://addons/godot_mcp/mcp_input_service.gd")
const InputCommands := preload("res://addons/godot_mcp/commands/input_commands.gd")
const RuntimeCommands := preload("res://addons/godot_mcp/commands/runtime_commands.gd")


func get_commands() -> Dictionary:
	return {
		"run_test_scenario": _run_test_scenario,
		"assert_node_state": _assert_node_state,
		"assert_screen_text": _assert_screen_text,
		"run_stress_test": _run_stress_test,
		"get_test_report": _get_test_report,
		"set_game_speed": _set_game_speed,
	}


# ── Internal test result accumulator ──────────────────────────────────────────

## What each AI has checked since its last report: caller -> entries. The MCP
## server says who calls, "<server>/<client>" (see test-tools.ts). One before
## 1.31 does not, and those share the list "".
var _test_results := {}
## How many of them, the first ones, are from a connection that is gone. By who has them now.
var _taken_over := {}


## entry: a check with "passed", or a step with "error" that could not be done.
func _keep_result(params: Dictionary, entry: Dictionary) -> void:
	var who := str(params.get("_mcp_caller", ""))
	if not _test_results.has(who):
		_test_results[who] = []
	_test_results[who].append(entry)


# ── Commands ──────────────────────────────────────────────────────────────────

func _run_test_scenario(params: Dictionary) -> Dictionary:
	## Execute a test scenario: optionally play a scene, run a sequence of steps
	## (input simulation, waits, assertions, screenshots), return pass/fail results.
	##
	## Steps array: [{type: "input"|"wait"|"assert"|"screenshot", ...params}]
	##   - input: {type:"input", action:str} or {type:"input", keycode:str}, see _execute_input_step
	##   - wait: {type:"wait", seconds:float} or {type:"wait", node_path:str, timeout:float}
	##   - assert: {type:"assert", node_path:str, property:str, expected:val, operator:str}
	##   - screenshot: {type:"screenshot"} — captures a frame for visual inspection

	if not params.has("steps") or not params["steps"] is Array:
		return error_invalid_params("Missing required parameter: steps (Array)")

	var steps: Array = params["steps"]
	if steps.is_empty():
		return error_invalid_params("Steps array is empty")
	var keys := _check_step_keys(steps)
	if not keys["wrong"].is_empty():
		return error_invalid_params("Nothing was done. " + " ".join(keys["wrong"].slice(0, 5)) + (" The same goes for %d more." % (keys["wrong"].size() - 5) if keys["wrong"].size() > 5 else ""))

	var waits_sec := 0.0
	for step: Variant in steps:
		if step is Dictionary and str(step.get("type")) == "wait" and not step.has("node_path") and str(step.get("seconds", 1.0)).is_valid_float():
			waits_sec += maxf(float(step.get("seconds", 1.0)), 0.0)
	if waits_sec > MOST_WAITS_SEC:
		return error_invalid_params("Nothing was done. The wait steps take %d s together, and a scenario can wait for %d s at most. Make several scenarios of it." % [waits_sec, MOST_WAITS_SEC])
	# What is done after the MCP server has given up is input that nobody expects.
	# It says how long it waits (test-tools.ts); one before 1.31 does not.
	var until_ms := Time.get_ticks_msec() + int((optional_float(params, "_mcp_wait_sec", 1e6) - INPUT_PATIENCE_SEC - RELEASE_PATIENCE_SEC) * 1000.0)

	var scene_path: String = optional_string(params, "scene_path")
	var ei := get_editor()

	# Play scene if requested
	if not scene_path.is_empty():
		# Validate before touching the running game.
		if scene_path != "main" and scene_path != "current":
			if not FileAccess.file_exists(scene_path):
				return error_not_found("Scene file '%s'" % scene_path)
			var ext := scene_path.get_extension().to_lower()
			if ext != "tscn" and ext != "scn":
				return error_invalid_params("'%s' is not a scene file (.tscn/.scn)" % scene_path)
		var problem := MainLoopCheck.play_problem(self)
		if not problem.is_empty():
			return error(-32000, problem)
		var blocked := {}
		var was_running := ei.is_playing_scene()
		if ei.is_playing_scene():
			blocked = guard_save_before_play()
			if not blocked.is_empty():
				return blocked
			# Same as stop_scene: end the session so waiting writers cannot
			# publish into the next game.
			bump_play_session()
			ei.stop_playing_scene()
			await get_tree().create_timer(0.5).timeout

		# Starting a game can save first ("save before running"); protect
		# script buffers against a failed implicit save.
		if not await leave_message_queue_flush():
			return error_files_unsettled("the scenario was not started. The game that was running was stopped" if was_running else "nothing was done")
		blocked = guard_save_before_play()
		if not blocked.is_empty():
			return blocked
		protect_script_buffers_before_save()
		if scene_path == "main":
			ei.play_main_scene()
		elif scene_path == "current":
			ei.play_current_scene()
		else:
			ei.play_custom_scene(scene_path)

		# Wait for game to start
		await get_tree().create_timer(1.0).timeout

	# Verify game is running
	if not ei.is_playing_scene():
		_keep_result(params, {"type": "scenario", "error": "No scene is currently playing, so none of the %d steps was carried out" % steps.size()})
		return error(-32000, "No scene is currently playing", {
			"suggestion": "Provide scene_path or use play_scene first"
		})

	var results: Array[Dictionary] = []
	var pass_count: int = 0
	var fail_count: int = 0
	var error_count: int = 0
	var held := {} # releases still owed
	var completed := 0
	var session := _play_session_gen

	for i in steps.size():
		var step: Dictionary = steps[i]
		if Time.get_ticks_msec() > until_ms:
			results.append({"step": i, "error": "The time was up, so this step and those after it were not carried out. The game or the editor is slow; make several scenarios of it."})
			_keep_result(params, results[-1])
			error_count += 1
			break
		completed = i + 1
		if not step.has("type"):
			results.append({"step": i, "error": "Missing 'type' field"})
			_keep_result(params, results[-1])
			error_count += 1
			continue

		var step_type: String = str(step["type"])
		var step_result: Dictionary = {"step": i, "type": step_type}

		match step_type:
			"input":
				var input_result := await _execute_input_step(step, held)
				step_result.merge(input_result)
				# An input step that could not be sent is an error; the
				# scenario must not report all_passed without its input.
				if input_result.has("error"):
					error_count += 1

			"wait":
				var wait_result := await _execute_wait_step(step, until_ms)
				step_result.merge(wait_result)
				if wait_result.has("error"):
					error_count += 1

			"assert":
				var assert_result := await _execute_assert_step(step)
				step_result.merge(assert_result)
				if assert_result.get("passed", false):
					pass_count += 1
				else:
					fail_count += 1

			"screenshot":
				var screenshot_result := await _send_game_command("capture_frames", {
					"count": 1,
					"frame_interval": 1,
					"half_resolution": optional_bool(step, "half_resolution", true),
				}, 5.0)
				if screenshot_result.has("result"):
					step_result["captured"] = true
				else:
					step_result["captured"] = false
					step_result["error"] = "Screenshot capture failed: %s" % screenshot_result["error"]["message"]
					error_count += 1

			_:
				step_result["error"] = "Unknown step type: %s" % step_type
				error_count += 1

		results.append(step_result)
		# For get_test_report: the checks, and the steps that could not be done.
		if step_type == "assert" or step_result.has("error"):
			_keep_result(params, step_result)

		# Check if game crashed between steps
		if not ei.is_playing_scene():
			results.append({"step": i + 1, "error": "Game stopped unexpectedly"})
			_keep_result(params, results[-1])
			error_count += 1
			break
		# The rest is not meant for another game.
		if session != _play_session_gen:
			results.append({"step": i + 1, "error": "The game was started again during the scenario"})
			_keep_result(params, results[-1])
			error_count += 1
			break
		# Nor can it mean anything once the game no longer takes the input, and
		# every further step would wait as long again.
		if step_result.has("unconfirmed"):
			break

	# Input still down here must not reach the next test.
	var released: Array = []
	var release_error := ""
	if not held.is_empty() and session == _play_session_gen and ei.is_playing_scene():
		release_error = (await _send_input(held.values(), 1, RELEASE_PATIENCE_SEC))["error"]
		if release_error.is_empty():
			released = held.values().map(func(e: Dictionary) -> String: return str(e.get("action", e.get("keycode"))))
		else:
			_keep_result(params, {"type": "release", "error": release_error})
			error_count += 1

	var summary := {
		"total_steps": steps.size(),
		"completed_steps": completed,
		"assertions_passed": pass_count,
		"assertions_failed": fail_count,
		"errors": error_count,
		"all_passed": fail_count == 0 and error_count == 0 and pass_count > 0,
		"results": results,
	}
	if pass_count + fail_count == 0:
		summary["no_checks"] = true
		summary["note"] = "There was no 'assert' step, so nothing was checked. 'errors' tells whether the steps could be carried out."
	if not keys["unused"].is_empty():
		summary["not_used"] = keys["unused"]
	if not released.is_empty():
		summary["released_at_end"] = released
	if not release_error.is_empty():
		summary["release_error"] = "Input may still be held: %s" % release_error

	return success(summary)


func _assert_node_state(params: Dictionary) -> Dictionary:
	## Assert a node's property equals expected value in the running game.
	## Supports operators: eq, neq, gt, lt, gte, lte, contains, type_is.
	## Returns pass/fail with actual value.

	var path_result := require_string(params, "node_path")
	if path_result[1] != null:
		return path_result[1]

	var prop_result := require_string(params, "property")
	if prop_result[1] != null:
		return prop_result[1]

	if not params.has("expected"):
		return error_invalid_params("Missing required parameter: expected")

	var operator: String = optional_string(params, "operator", "eq")
	var valid_operators := ["eq", "neq", "gt", "lt", "gte", "lte", "contains", "type_is"]
	if operator not in valid_operators:
		return error_invalid_params("Invalid operator '%s'. Valid: %s" % [operator, str(valid_operators)])

	var result := await _send_game_command("assert_node_state", {
		"node_path": path_result[0],
		"property": prop_result[0],
		"expected": params["expected"],
		"operator": operator,
	}, 5.0)

	if result.has("error"):
		# A check that could not be made has not passed, also in the report.
		_keep_result(params, {"assertion": "node_state", "node_path": path_result[0], "property": prop_result[0], "passed": false, "error": result["error"]["message"]})
		return result

	# The game reply is wrapped twice ({"result": {"result": {...}}}) — unwrap
	# defensively before storing/returning so "passed" sits at the top level.
	var payload := unwrap_game_result(result)
	if payload.has("passed"):
		_keep_result(params, payload)
	return success(payload)


func _assert_screen_text(params: Dictionary) -> Dictionary:
	## Assert that specific text is visible on screen.
	## Uses find_ui_elements internally to check all visible UI text.

	var text_result := require_string(params, "text")
	if text_result[1] != null:
		return text_result[1]

	var expected_text: String = text_result[0]
	var partial: bool = optional_bool(params, "partial", true)
	var case_sensitive: bool = optional_bool(params, "case_sensitive", true)

	# Use find_ui_elements to get all visible UI text
	var ui_result := await _send_game_command("find_ui_elements", {})
	if ui_result.has("error"):
		_keep_result(params, {"assertion": "screen_text", "expected_text": expected_text, "passed": false, "error": ui_result["error"]["message"]})
		return ui_result

	var elements: Array = []
	if ui_result.has("result") and ui_result["result"].has("elements"):
		elements = ui_result["result"]["elements"]

	var seen := _look_for_text(elements, expected_text, partial, case_sensitive)
	var matched_element: Dictionary = seen["match"]
	var found := not matched_element.is_empty()

	var assertion := {
		"passed": found,
		"expected_text": expected_text,
		"partial": partial,
		"case_sensitive": case_sensitive,
	}

	if found:
		assertion["matched_element"] = {
			"text": _text_on_screen(matched_element).left(4000),
			"type": matched_element.get("type", ""),
			"path": matched_element.get("path", ""),
		}
	else:
		assertion["visible_texts"] = seen["visible"]
		if not seen["not_seen"].is_empty():
			assertion["there_but_not_seen"] = seen["not_seen"]

	# Store for test report
	_keep_result(params, assertion)

	return success(assertion)


## The part of an element's text that a player can read now.
func _text_on_screen(element: Dictionary) -> String:
	return str(element.get("shown_text", element.get("whole_text", element.get("text", ""))))


## {match: the element that shows the text, or {}, visible: [texts],
##  not_seen: [{path, why}] of those that have the text and do not show it}.
func _look_for_text(elements: Array, expected: String, partial: bool, case_sensitive := true) -> Dictionary:
	var fits := func(text: String) -> bool:
		var a := text if case_sensitive else text.to_lower()
		var b := expected if case_sensitive else expected.to_lower()
		return a.contains(b) if partial else a == b
	var out := {"match": {}, "visible": [], "not_seen": []}
	for element: Dictionary in elements:
		var shown := _text_on_screen(element)
		var hidden: bool = element.get("on_screen") == false
		if not hidden and not shown.is_empty():
			out["visible"].append(shown.left(4000))
			if fits.call(shown):
				out["match"] = element
				break
		if fits.call(str(element.get("text", ""))) and not str(element.get("text", "")).is_empty():
			out["not_seen"].append({"path": element.get("path", ""), "why": element.get("not_seen_because", "only '%s' of it is shown yet" % shown)})
	return out


func _run_stress_test(params: Dictionary) -> Dictionary:
	## Run rapid random inputs for N seconds and check for crashes.
	## Returns frame count, timing, and any errors from game output.

	var duration: float = optional_float(params, "duration", 5.0)
	if duration <= 0 or duration > 60:
		return error_invalid_params("Duration must be between 0 and 60 seconds")

	var ei := get_editor()
	if not ei.is_playing_scene():
		return error(-32000, "No scene is currently playing", {
			"suggestion": "Use play_scene first"
		})

	var initial_errors := _count_game_errors()

	# Generate random input events
	var actions := ["ui_up", "ui_down", "ui_left", "ui_right", "ui_accept", "ui_cancel"]
	# Add common game actions if specified
	var custom_actions: Array = params.get("actions", [])
	for action in custom_actions:
		actions.append(str(action))
	var problem: String = await InputCommands.find_problem(self, actions.map(func(a: String) -> Dictionary: return {"type": "action", "action": a}))
	if not problem.is_empty():
		return error_invalid_params("Nothing was sent: " + problem)

	var files_before := _user_files()
	var events_sent: int = 0
	var last_ack := ""
	var batches_unconfirmed := 0
	# Tags this run's batches, so cancelling them cannot touch other input.
	var stress_group := "stress_%d_%d" % [OS.get_process_id(), Time.get_ticks_usec()]
	var stopped_early := false
	var start_time := Time.get_ticks_msec()
	var duration_ms := int(duration * 1000.0)

	while Time.get_ticks_msec() - start_time < duration_ms:
		if not ei.is_playing_scene():
			var elapsed := (Time.get_ticks_msec() - start_time) / 1000.0
			var crash := {
				"completed": false,
				"crashed": true,
				"elapsed_seconds": elapsed,
				"events_sent": events_sent,
				"error": "Game stopped during stress test",
			}
			crash.merge(_changed_user_files(files_before))
			return success(crash)

		# Send a batch of random inputs
		var batch: Array = []
		for j in 3:
			var action_name: String = actions[randi() % actions.size()]
			batch.append({
				"type": "action",
				"action": action_name,
				"pressed": true,
				"strength": 1.0,
			})
			batch.append({
				"type": "action",
				"action": action_name,
				"pressed": false,
				"strength": 0.0,
			})

		# Backpressure: wait until the game has dispatched the previous batch.
		# The game plays one event per frame, so at low frame rates batches
		# sent on a fixed timer piled up and kept firing after the test had
		# reported completion.
		if not last_ack.is_empty():
			if not await _await_input_ack(last_ack, 2.0):
				# The game is not keeping up (very low frame rate, paused):
				# sending more would only grow its queue. Stop here; the batch
				# gets its final wait (and is counted once) after the loop.
				stopped_early = true
				break
			last_ack = ""
		# The wait above may have run past the requested duration; do not
		# start another batch after it.
		if Time.get_ticks_msec() - start_time >= duration_ms:
			break
		var ack_id := "%d_%d" % [OS.get_process_id(), Time.get_ticks_usec()]
		var sent: Dictionary = await write_input_payload({
			"sequence_events": batch,
			"frame_delay": 1,
			"ack_id": ack_id,
			"cancel_group": stress_group,
		})
		if not sent.is_empty():
			# Never overwrite input the game has not read yet.
			stopped_early = true
			break
		events_sent += batch.size()
		last_ack = ack_id
		await get_tree().create_timer(0.1).timeout

	# Let the final batch play out before counting errors, so errors it
	# causes are included and nothing keeps firing into the next test.
	var input_cancelled := false
	if not last_ack.is_empty() and not await _await_input_ack(last_ack, 5.0):
		batches_unconfirmed += 1
		# Still not played out: cancel what is queued (releasing its actions)
		# so nothing keeps firing into whatever runs next.
		input_cancelled = await _cancel_game_input_queue(stress_group)
	var elapsed := (Time.get_ticks_msec() - start_time) / 1000.0
	# What the game has just reported is still on its way to the debugger.
	await get_tree().create_timer(0.3).timeout
	var final_errors := _count_game_errors()
	var new_errors: Variant = maxi(final_errors - initial_errors, 0)
	if final_errors < 0 or initial_errors < 0:
		new_errors = null

	# Check if game is still running
	var still_running := ei.is_playing_scene()
	var stop := RuntimeCommands.read_stop(_find_script_editor_debugger())

	var report := {
		"completed": true,
		"crashed": not still_running,
		"duration_seconds": elapsed,
		"events_sent": events_sent,
		"new_errors": new_errors,
		"game_still_running": still_running,
		"batches_unconfirmed": batches_unconfirmed,
		"stopped_early": stopped_early,
		"input_cancelled": input_cancelled,
	}
	if not stop.is_empty():
		report["stopped_at_error"] = "%s (%s:%d). The debugger has halted the game." % [stop["reason"], stop["file"], stop["line"]]
		if new_errors != null:
			report["new_errors"] = maxi(new_errors, 1)
	if new_errors == null:
		report["errors_unknown"] = "The debugger's list of errors could not be read. See get_editor_errors."
	report.merge(_changed_user_files(files_before))
	return success(report)


## Folders in user:// that are Godot's own, as in repro_commands.gd.
const USER_SKIPPED := ["logs", "shader_cache", "vulkan", "objectdb_snapshots"]
const USER_MOST_FILES := 5000
const USER_MOST_MSEC := 1000
## Of so many bytes the content is compared; of the rest the size and the time.
const USER_READ_BYTES := 20 * 1048576


## The saves and settings of the game: {files: {path: [size, time, md5 or ""]},
## all: false when there are too many to look at}.
func _user_files() -> Dictionary:
	var files := {}
	var base := get_game_user_dir()
	var left := USER_READ_BYTES
	var limit_ms := Time.get_ticks_msec() + USER_MOST_MSEC
	var dirs: Array = [""]
	var looked := 0
	while looked < dirs.size():
		if Time.get_ticks_msec() > limit_ms:
			return {"files": files, "all": false}
		var below: String = dirs[looked]
		looked += 1
		var dir := DirAccess.open(base.path_join(below))
		if dir == null:
			continue
		dir.include_hidden = true
		for one in dir.get_directories():
			if not dir.is_link(one) and not (below.is_empty() and (one in USER_SKIPPED or one.begins_with("mcp_"))):
				dirs.append(below.path_join(one))
		for one in dir.get_files():
			# The second is Godot's own note that the project is being opened.
			if one.begins_with("mcp_") or one == ".recovery_mode_lock":
				continue
			if files.size() >= USER_MOST_FILES or Time.get_ticks_msec() > limit_ms:
				return {"files": files, "all": false}
			var path := base.path_join(below).path_join(one)
			var file := FileAccess.open(path, FileAccess.READ)
			var size := file.get_length() if file != null else -1
			file = null
			var md5 := ""
			if size >= 0 and size <= left:
				left -= size
				md5 = FileAccess.get_md5(path)
			files[below.path_join(one)] = [size, FileAccess.get_modified_time(path), md5]
	return {"files": files, "all": true}


## What has happened to them since, as a part of the answer; {} when nothing has.
func _changed_user_files(before: Dictionary) -> Dictionary:
	var after := _user_files()
	var base := get_game_user_dir()
	var found := {"changed": [], "removed": [], "added": []}
	for path: String in before["files"]:
		var was: Array = before["files"][path]
		if not after["files"].has(path):
			if not FileAccess.file_exists(base.path_join(path)):
				found["removed"].append("user://" + path)
			continue
		var now: Array = after["files"][path]
		var i := 1 if was[2].is_empty() or now[2].is_empty() else 2
		if was[0] != now[0] or was[i] != now[i]:
			found["changed"].append("user://" + path)
	if before["all"]:
		for path: String in after["files"]:
			if not before["files"].has(path):
				found["added"].append("user://" + path)
	var out := {}
	for what: String in found:
		var paths: Array = found[what]
		if paths.is_empty():
			continue
		if not out.has("user_files"):
			out["user_files"] = {}
		out["user_files"][what] = paths.slice(0, 20) + (["and %d more" % (paths.size() - 20)] if paths.size() > 20 else [])
	if not out.is_empty():
		out["user_files_note"] = "This happened to the game's real files in user:// while the random input was played, so saves or settings may be different now. run_smoke_test presses the buttons too, but with an empty user://."
	if not before["all"] or not after["all"]:
		out["user_files_not_compared"] = "There are many files in user://; only the first %d were looked at." % mini(before["files"].size(), after["files"].size())
	return out


## Asks the game to drop this run's queued input (cancel_group) and deliver
## the releases it still owed. Returns true once the game confirms.
func _cancel_game_input_queue(group: String) -> bool:
	var ack_id := "%d_%d" % [OS.get_process_id(), Time.get_ticks_usec()]
	var sent: Dictionary = await write_input_payload({"cancel_input_queue": true, "ack_id": ack_id, "cancel_group": group})
	if not sent.is_empty():
		return false
	return await _await_input_ack(ack_id, 5.0)


## Waits for the game's completion ack of an input payload (see
## mcp_input_service.gd). Returns false on timeout; the ack file is removed.
func _await_input_ack(ack_id: String, timeout_sec: float) -> bool:
	var path := "user://mcp_input_ack_%s" % ack_id
	var deadline := Time.get_ticks_msec() + int(timeout_sec * 1000.0)
	while not FileAccess.file_exists(path) and Time.get_ticks_msec() < deadline:
		await get_tree().create_timer(0.02).timeout
	if not FileAccess.file_exists(path):
		return false
	DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
	return true


func _get_test_report(params: Dictionary) -> Dictionary:
	## Collect and format results from accumulated assertions into a test report.
	## Returns pass count, fail count, and detailed results.

	var clear: bool = optional_bool(params, "clear", true)
	var who := str(params.get("_mcp_caller", ""))
	_take_over_results(who)
	var taken_over := int(_taken_over.get(who, 0))

	var report := _tally(_test_results.get(who, []))
	if taken_over > 0:
		report["from_before"] = taken_over
		report["note"] = "The first %d of these are from a connection that is gone: yours, before your MCP server was started again, or one of another AI." % taken_over
	var others: Array = []
	for other: String in _test_results:
		if other != who:
			others.append_array(_test_results[other])
	if not others.is_empty():
		var theirs := _tally(others)
		theirs["not_passed"] = theirs["details"].filter(func(entry: Dictionary) -> bool: return not entry.get("passed", false)).slice(0, 10)
		for key: String in ["details", "pass_rate", "all_passed", "no_results"]:
			theirs.erase(key)
		report["other_connections"] = theirs
		report["note"] = (str(report.get("note", "")) + " other_connections is not counted here and was not cleared: another AI has checked that in this editor, or you did before your MCP server was started again.").strip_edges()

	if clear:
		_test_results.erase(who)
		_taken_over.erase(who)

	return success(report)


func _tally(results: Array) -> Dictionary:
	var pass_count: int = 0
	var fail_count: int = 0
	var error_count: int = 0
	var details: Array[Dictionary] = []

	for result: Dictionary in results:
		var entry := unwrap_game_result(result)
		if not entry.has("passed"):
			error_count += 1
		elif entry["passed"]:
			pass_count += 1
		else:
			fail_count += 1
		details.append(entry)

	var total := pass_count + fail_count
	return {
		"total": total,
		"passed": pass_count,
		"failed": fail_count,
		"errors": error_count,
		"pass_rate": ("%.1f%%" % (100.0 * pass_count / (total + error_count))) if total + error_count > 0 else "N/A",
		"all_passed": fail_count == 0 and error_count == 0 and total > 0,
		"no_results": details.is_empty(),
		"details": details,
	}


## An AI whose MCP server was started again comes back as somebody else. When its
## server is the only one here, what is left of others can only be its own, or of
## an AI that is gone.
func _take_over_results(who: String) -> void:
	var connections: Node = editor_plugin.get("websocket_server") if editor_plugin != null else null
	if connections == null or connections.call("get_client_count") != 1:
		return
	var all: Array = []
	for other: String in _test_results.keys():
		if other.get_slice("/", 0) != who.get_slice("/", 0):
			all.append_array(_test_results[other])
			_test_results.erase(other)
			_taken_over.erase(other)
	if not all.is_empty():
		_test_results[who] = all + _test_results.get(who, [])
		_taken_over[who] = all.size() + int(_taken_over.get(who, 0))


# ── Step Executors (for run_test_scenario) ────────────────────────────────────

## What a step reads, by its type and by the key that decides about the rest.
const STEP_KEYS := {
	"input": {
		"action": ["action", "strength", "pressed", "auto_release", "frame_delay"],
		"keycode": ["keycode", "shift", "ctrl", "alt", "meta", "pressed", "auto_release", "frame_delay"],
	},
	"wait": {
		"node_path": ["node_path", "timeout", "poll_frames"],
		"seconds": ["seconds"],
	},
	"assert": {
		"text": ["text", "partial"],
		"node_path": ["node_path", "property", "expected", "operator"],
	},
	"screenshot": {"": ["half_resolution"]},
}
const HOW_TO_HOLD := "to hold it, send pressed: true, then a wait step, then pressed: false"
## Names that others use, with which a step would do something else than meant:
## [key of ours, what to say instead of its name].
const STEP_KEYS_MEANT := {
	"input": {
		"key": ["keycode"], "action_name": ["action"],
		"duration": ["pressed", HOW_TO_HOLD], "hold": ["pressed", HOW_TO_HOLD], "seconds": ["pressed", HOW_TO_HOLD],
		"hold_sec": ["pressed", HOW_TO_HOLD], "hold_seconds": ["pressed", HOW_TO_HOLD], "hold_time": ["pressed", HOW_TO_HOLD],
		"frames": ["pressed", HOW_TO_HOLD], "release": ["pressed", "use pressed: false"],
	},
	"wait": {
		"duration": ["seconds"], "time": ["seconds"], "sec": ["seconds"], "secs": ["seconds"], "delay": ["seconds"],
		"frames": ["seconds", "use 'seconds' (60 frames are about 1 second)"],
		"ms": ["seconds", "use 'seconds' (1000 ms are 1)"], "milliseconds": ["seconds", "use 'seconds' (1000 ms are 1)"], "duration_ms": ["seconds", "use 'seconds' (1000 ms are 1)"],
		"node": ["node_path"], "path": ["node_path"],
	},
	"assert": {
		"op": ["operator"], "comparison": ["operator"], "comparator": ["operator"], "compare": ["operator"],
		"value": ["expected"], "equals": ["expected"], "expect": ["expected"],
		"node": ["node_path"], "path": ["node_path"], "prop": ["property"],
		"exact": ["partial", "use partial: false"], "exact_match": ["partial", "use partial: false"],
	},
	"screenshot": {},
}


## {wrong: [sentences] about keys that have another name here, unused: [texts]
##  about those that do nothing in their step}. A key is wrong only when the
## step does not have the right one.
func _check_step_keys(steps: Array) -> Dictionary:
	var wrong: Array = []
	var unused := {}
	for i in steps.size():
		var step: Variant = steps[i]
		if not step is Dictionary or not STEP_KEYS.has(str(step.get("type"))):
			continue # it gets its error when its turn comes
		var type := str(step["type"])
		var kinds: Dictionary = STEP_KEYS[type]
		var reads: Array = []
		for decides: String in kinds:
			if reads.is_empty() and (decides.is_empty() or step.has(decides)):
				reads = kinds[decides]
		if reads.is_empty():
			for decides: String in kinds:
				reads = reads + kinds[decides]
		for key: Variant in step:
			var given := str(key)
			if given == "type" or given in reads:
				continue
			var said := _step_key_meant(type, step, reads, given)
			if said.is_empty():
				unused.get_or_add(given, []).append(i)
			else:
				wrong.append("steps[%d] (%s): '%s' is not a key of this step; %s." % [i, type, given, said])
	return {"wrong": wrong, "unused": unused.keys().map(func(given: String) -> String: return "%s (steps %s)" % [given, ", ".join(unused[given].slice(0, 20))])}


## What to use in place of a key, or "" when nothing says that it means another.
func _step_key_meant(type: String, step: Dictionary, reads: Array, given: String) -> String:
	# Off or zero asks for nothing.
	var asks: bool = str(step[given]).to_lower() not in ["<null>", "false", "0", "0.0", ""]
	var known: Dictionary = STEP_KEYS_MEANT[type]
	var name := given.to_snake_case()
	if type == "assert" and (asks and name in ["not", "negate", "invert", "absent"] or not asks and name in ["visible", "exists", "present"]):
		return "a step cannot check that a text is not there. For a value use operator: 'neq'"
	if type == "assert" and step.has("text"):
		var means: String = known[name][0] if known.has(name) else name
		var said := str(step[given]).to_lower()
		if means == "operator" and said not in ["contains", "exists", "visible", "is_visible", ""]:
			if said in ["eq", "==", "=", "equal", "equals", "is"]:
				# partial: false asks for just that.
				return "" if step.has("partial") and not optional_bool(step, "partial", true) else "a step with 'text' has no operator, and a part of what is shown is enough for it. For the whole text use partial: false"
			return "a step with 'text' only checks that the text is there, and has no operator. For a value use node_path, property and operator"
		if means == "expected" and said in ["false", "no", "hidden", "absent"]:
			return "a step cannot check that a text is not there. For a value use operator: 'neq'"
	if known.has(name):
		var ours: String = known[name][0]
		if ours == "pressed":
			return known[name][1] if asks and optional_bool(step, "pressed", true) else ""
		if step.has(ours) or ours not in reads or (ours == "partial" and not asks):
			return ""
		return known[name][1] if known[name].size() > 1 else "use '%s'" % ours
	for kind: Array in STEP_KEYS[type].values():
		if given in kind:
			return ""
	for ours: String in reads:
		if not step.has(ours) and (name == ours or name.similarity(ours) >= 0.7):
			return "did you mean '%s'?" % ours
	return ""


func _execute_input_step(step: Dictionary, held: Dictionary) -> Dictionary:
	## Execute an input step: simulate action or key press.
	##   no "pressed"         a tap: press and release
	##   "pressed": true      stays down until a step with "pressed": false, or
	##                        the end of the scenario
	##   "pressed": false     release
	## "auto_release" overrules it: true makes a tap, false leaves the input
	## down even after the scenario.
	var event: Dictionary
	if step.has("action"):
		event = {
			"type": "action",
			"action": str(step["action"]),
			"strength": float(step.get("strength", 1.0)),
		}
	elif step.has("keycode"):
		for modifier: String in ["shift", "ctrl", "alt", "meta"]:
			if step.get(modifier) != null and not step[modifier] is bool:
				return {"error": "%s has to be true or false, not %s" % [modifier, var_to_str(step[modifier])]}
		event = {
			"type": "key",
			"keycode": str(step["keycode"]),
			"shift": optional_bool(step, "shift"),
			"ctrl": optional_bool(step, "ctrl"),
			"alt": optional_bool(step, "alt"),
			"meta": optional_bool(step, "meta"),
		}
	else:
		return {"error": "Input step requires 'action' or 'keycode'"}

	var problem: String = await InputCommands.find_problem(self, [event])
	if not problem.is_empty():
		return {"error": problem}

	var pressed: bool = optional_bool(step, "pressed", true)
	var tap: bool = pressed and optional_bool(step, "auto_release", step.get("pressed") == null)
	event["pressed"] = pressed
	var release := event.duplicate()
	release["pressed"] = false
	if release.has("strength"):
		release["strength"] = 0.0
	var events: Array = [event]
	if tap:
		events.append(release)

	# The step is over when the game has the input: it may be queued behind a
	# sequence that still plays, and a wait after this step must not start
	# before the key is down.
	var sent := await _send_input(events, int(step.get("frame_delay", 1)), INPUT_PATIENCE_SEC)
	var failed: String = sent["error"]

	# The game accepts several spellings of a key.
	var key := "action:%s" % event.get("action", "")
	if event["type"] == "key":
		key = "key:%d" % InputService.keycode_from_name(event["keycode"])
	# "auto_release": false was always the caller's own business. A press the
	# game has not confirmed may still arrive, so it is noted as well; one that
	# was never sent is not.
	if not sent["published"]:
		return {"error": failed}
	if pressed and not tap and step.get("auto_release") == null:
		held[key] = release
	elif failed.is_empty():
		held.erase(key)
	if not failed.is_empty():
		return {"error": failed, "unconfirmed": true}
	var result := {"sent": true, "event_count": events.size()}
	if pressed and not tap:
		result["held"] = true
	return result


const MOST_WAITS_SEC := 600
## For a game that is busy with other input. The MCP server waits longer than
## both together (test-tools.ts).
const INPUT_PATIENCE_SEC := 10.0
const RELEASE_PATIENCE_SEC := 5.0


## Sends input and waits until the game has it. "error" is empty when it has;
## "published" tells whether the game can still get it when it is not.
func _send_input(events: Array, frame_delay: int, patience_sec: float) -> Dictionary:
	var ack_id := new_input_ack_id()
	var sent: Dictionary = await write_input_payload({
		"sequence_events": events,
		"frame_delay": frame_delay,
		"ack_id": ack_id,
	})
	if not sent.is_empty():
		var info: Variant = sent.get("error")
		return {"published": false, "error": str((info as Dictionary).get("message", "Failed to write input commands")) if info is Dictionary else "Failed to write input commands"}
	var limit := patience_sec + maxi(frame_delay, 0) * events.size() / 10.0
	if not await await_input_ack(ack_id, limit):
		return {"published": true, "error": "The game did not confirm the input within %.1f s (stopped, stalled, or busy with earlier input)" % limit}
	return {"published": true, "error": ""}


func _execute_wait_step(step: Dictionary, until_ms: int) -> Dictionary:
	## Execute a wait step: wait for seconds or wait for a node to appear.
	if step.has("node_path"):
		# Not after the time of the whole scenario is up: until_ms.
		var timeout := minf(float(step.get("timeout", 5.0)), maxf((until_ms - Time.get_ticks_msec()) / 1000.0, 0.1))
		var result := await _send_game_command("wait_for_node", {
			"node_path": str(step["node_path"]),
			"timeout": timeout,
			"poll_frames": int(step.get("poll_frames", 5)),
		}, timeout + 2.0)
		if result.has("error"):
			return {"error": "Wait for node failed: %s" % result["error"]["message"]}
		return {"waited_for": str(step["node_path"]), "found": true}
	else:
		if not str(step.get("seconds", 1.0)).is_valid_float():
			return {"error": "'seconds' is not a number: %s" % step["seconds"]}
		var seconds: float = float(step.get("seconds", 1.0))
		await get_tree().create_timer(seconds).timeout
		return {"waited_seconds": seconds}


func _execute_assert_step(step: Dictionary) -> Dictionary:
	## Execute an assertion step within a scenario.
	if step.has("text"):
		# Screen text assertion
		var ui_result := await _send_game_command("find_ui_elements", {})
		if ui_result.has("error"):
			return {"passed": false, "error": "Could not get UI elements"}

		var elements: Array = []
		if ui_result.has("result") and ui_result["result"].has("elements"):
			elements = ui_result["result"]["elements"]

		var expected_text: String = str(step["text"])
		var partial: bool = step.get("partial", true) as bool
		# "assert_type" (not "type") so the caller's step_result.merge() cannot
		# collide with the step's own "type": "assert" key
		var seen := _look_for_text(elements, expected_text, partial)
		if not seen["match"].is_empty():
			return {"passed": true, "assert_type": "screen_text", "expected": expected_text, "found_in": _text_on_screen(seen["match"])}
		var missing := {"passed": false, "assert_type": "screen_text", "expected": expected_text, "error": "Text not found on screen"}
		if not seen["not_seen"].is_empty():
			missing["there_but_not_seen"] = seen["not_seen"]
		var visible: Array = seen["visible"]
		missing["visible_texts"] = visible.slice(0, 30).map(func(shown: String) -> String: return shown if shown.length() <= 200 else shown.left(200) + "…")
		if visible.size() > 30:
			missing["visible_texts_left_out"] = visible.size() - 30
		return missing

	elif step.has("node_path") and step.has("property") and not step.has("expected"):
		return {"passed": false, "error": "Assert step requires 'expected'"}

	elif step.has("node_path") and step.has("property"):
		# Node state assertion
		var result := await _send_game_command("assert_node_state", {
			"node_path": str(step["node_path"]),
			"property": str(step["property"]),
			"expected": step["expected"],
			"operator": str(step.get("operator", "eq")),
		}, 5.0)
		if result.has("error"):
			return {"passed": false, "error": result["error"]["message"]}
		# Game replies are double-wrapped — unwrap until "passed" surfaces
		var payload := unwrap_game_result(result)
		if payload.has("passed"):
			return payload
		return {"passed": false, "error": "Unknown assertion error"}

	else:
		return {"passed": false, "error": "Assert step requires 'text' or 'node_path'+'property'"}


# ── IPC Helper ────────────────────────────────────────────────────────────────

func _send_game_command(command: String, params: Dictionary = {}, timeout_sec: float = 5.0) -> Dictionary:
	# Delegates to the shared helper in base_command.gd, which serialises game
	# commands (one request/response file pair) and tags each request with an
	# id. This file used to carry its own copy without either, so a command
	# from another file could overwrite a running capture's request or take
	# its reply.
	return await send_game_command(command, params, timeout_sec)

func _set_game_speed(params: Dictionary) -> Dictionary:
	## Read or set Engine.time_scale in the running game. With `scale` omitted
	## (or null) it only reports the current values. The game clamps the value
	## to its allowed range and reports whether it did.
	var cmd_params := {}
	var raw: Variant = params.get("scale", null)
	if raw != null:
		if not (raw is float or raw is int):
			return error_invalid_params("scale must be a number, got %s" % type_string(typeof(raw)))
		var scale := float(raw)
		if is_nan(scale) or is_inf(scale):
			return error_invalid_params("scale must be a finite number")
		cmd_params["scale"] = scale

	var result := await send_game_command("set_game_speed", cmd_params, 5.0)
	if result.has("error"):
		return result
	return success(unwrap_game_result(result))


# ── Utility ───────────────────────────────────────────────────────────────────

## Errors that the running game has sent to the debugger, without the warnings;
## -1 when the list cannot be found. The log file is no help: on Windows it reads
## as empty while the game has it open.
func _count_game_errors() -> int:
	var tree := RuntimeCommands.debugger_error_tree(_find_script_editor_debugger())
	if tree == null:
		return -1
	var count := 0
	var root := tree.get_root()
	for item: TreeItem in (root.get_children() if root != null else []):
		if item.get_icon(0) != _get_editor_icon("Warning"):
			count += 1
	return count
