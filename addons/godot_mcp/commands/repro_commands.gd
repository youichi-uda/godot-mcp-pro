@tool
extends "res://addons/godot_mcp/commands/headless_commands.gd"

## Record a bug once, find the frame where it goes wrong, and replay the same
## input after a fix.
##
## The recording runs in the game the editor starts, so a person or the input
## tools can play it. Replays run in a process of their own: no debugger stops
## them, the editor's game is not involved, and --fixed-fps makes every frame
## advance the game by the same time, at whatever speed the machine manages.
## mcp_repro_session.gd is the part inside the game.
##
## A recording is a folder, res://.godot_mcp/repros/<name>/, that can be
## committed and replayed by somebody else:
##   repro.json    what was recorded, the checks, the last results
##   events.jsonl  the input and the state of the game, by frame
##   baseline/     pictures of the first replay, before any fix
##   runs/         the latest replays (ignored by git)

const ROOT := "res://.godot_mcp/repros"
const REQUEST_PATH := "/mcp_repro_request"
const FINISH_PATH := "/mcp_repro_finish"
const FPS := 60.0
const KEEP_RUNS := 5
const OPS := ["==", "!=", "<", "<=", ">", ">=", "contains", "exists", "missing"]
const SOURCE_EXTENSIONS := ["gd", "cs", "tscn", "scn", "tres", "res", "gdshader", "gdshaderinc", "json", "cfg", "csv"]

## Name of the recording that runs in the editor's game ("" = none).
static var _recording := ""
static var _busy := false
static var _request_counter := 0
static var _can_isolate := false  # a user:// folder in another place was seen to work

const _HOME_ROOT := "res://.godot_mcp/smoke"
## The copy of user:// that belongs to a recording; more than this is not copied.
const USER_COPY_BYTES := 200 * 1024 * 1024
const _USER_SKIPPED := ["logs", "shader_cache", "vulkan", "objectdb_snapshots"]


func _init() -> void:
	# headless_commands.gd numbers its temp files from 1 in the same folder.
	_run_counter = 500000


func get_commands() -> Dictionary:
	return {
		"repro_record": _repro_record,
		"repro_finish": _repro_finish,
		"repro_replay": _repro_replay,
		"repro_list": _repro_list,
	}


# ── repro_record ─────────────────────────────────────────────────────────────

func _repro_record(params: Dictionary) -> Dictionary:
	if not await leave_message_queue_flush():
		return error_files_unsettled()
	var name_result := require_string(params, "name")
	if name_result[1] != null:
		return name_result[1]
	var repro_name: String = (name_result[0] as String).strip_edges()
	if not repro_name.is_valid_filename() or repro_name.begins_with(".") or repro_name.length() > 80:
		return error_invalid_params("name must be usable as a folder name, got '%s'" % repro_name)
	var checks := _checks_param(params)
	if checks.has("error"):
		return checks["error"]
	var watch := _watch_param(params)
	if watch.has("error"):
		return watch["error"]
	if _busy:
		return error_conflict("Another repro command is still running")

	var scene: String = optional_string(params, "scene", "main")
	match scene:
		"main":
			scene = str(ProjectSettings.get_setting("application/run/main_scene", ""))
			if scene.begins_with("uid://"):
				scene = ResourceUID.get_id_path(ResourceUID.text_to_id(scene))
			if scene.is_empty():
				return error_invalid_params("The project has no main scene. Pass scene: \"res://...\".")
		"current":
			var root := get_edited_root()
			if root == null or root.scene_file_path.is_empty():
				return error_invalid_params("The open scene has not been saved yet")
			scene = root.scene_file_path
	if not FileAccess.file_exists(scene):
		return error_not_found("Scene '%s'" % scene)
	var problem := MainLoopCheck.play_problem(self)
	if not problem.is_empty():
		return error(-32000, problem)
	var blocked := guard_save_before_play()
	if not blocked.is_empty():
		return blocked

	var dir := ROOT.path_join(repro_name)
	# Left when an earlier overwrite could not put the old recording back.
	var old := ROOT.path_join(".old-" + repro_name)
	if DirAccess.dir_exists_absolute(old):
		if not FileAccess.file_exists(dir.path_join("repro.json")):
			_remove_tree(dir)
			DirAccess.rename_absolute(old, dir)
		if DirAccess.dir_exists_absolute(old):
			return error_conflict("Nothing was recorded. An earlier recording '%s' is still in %s" % [repro_name, ProjectSettings.globalize_path(old)], {"suggestion": "Move that folder away, or delete it if it is not needed, or choose another name."})
	if FileAccess.file_exists(dir.path_join("repro.json")) and not optional_bool(params, "overwrite", false):
		return error_conflict("A recording named '%s' exists" % repro_name, {"suggestion": "Choose another name, or pass overwrite: true."})
	# The old recording goes only when the new one has started.
	if DirAccess.dir_exists_absolute(dir) and DirAccess.rename_absolute(dir, old) != OK:
		return error(-32000, "The old recording in %s cannot be replaced: one of its files is open or write-protected" % dir)
	var result := await _start_recording(params, repro_name, dir, scene, checks["list"], watch["list"])
	if result.has("error") and DirAccess.dir_exists_absolute(old):
		_remove_tree(dir)
		if not DirAccess.dir_exists_absolute(dir) and DirAccess.rename_absolute(old, dir) == OK:
			result["error"]["message"] += ". The old recording is still there."
		else:
			result["error"]["message"] += ". The old recording is kept in %s, because a file in %s is still open." % [ProjectSettings.globalize_path(old), dir]
	else:
		_remove_tree(old)
	return result


func _start_recording(params: Dictionary, repro_name: String, dir: String, scene: String, checks: Array, watch: Array) -> Dictionary:
	var err := DirAccess.make_dir_recursive_absolute(dir)
	if err != OK:
		return error_internal("Cannot create %s: %s" % [dir, error_string(err)])
	_write_gitignore()

	if EditorInterface.is_playing_scene():
		await _stop_game()
		if not await files_settled():
			return error_files_unsettled("nothing was recorded. The game that was running was stopped")
		# Another program had time to change something.
		var blocked := guard_save_before_play()
		if not blocked.is_empty():
			return blocked

	# A replay begins with the saves that the recording began with.
	var not_copied := _copy_user_files(get_game_user_dir(), ProjectSettings.globalize_path(dir.path_join("user")))

	# Playing saves the open scenes and scripts first, so list the files after.
	var request := {
		"mode": "record",
		"out": ProjectSettings.globalize_path(dir.path_join("events.jsonl")),
		"seed": randi(),
		"checks": checks,
		"watch": watch,
		"expires_unix": Time.get_unix_time_from_system() + 60.0,
	}
	var request_path := get_game_user_dir() + REQUEST_PATH
	if write_file_atomic(request_path, JSON.stringify(request)) != OK:
		return error_internal("Cannot write %s" % request_path)

	_busy = true
	var started := await _play_with_fixed_step(scene)
	var start_entry := {}
	if started:
		start_entry = await _wait_for_entry(dir.path_join("events.jsonl"), "start", 30.0)
	_busy = false
	DirAccess.remove_absolute(request_path)
	if not started:
		return error(-32000, "The scene did not start", {"suggestion": "Check get_editor_errors (a script error, or no main scene)."})
	if start_entry.is_empty():
		return error(-32000, "The game started, but nothing is being recorded", {
			"suggestion": "The MCPGameInspector autoload is missing or a script error stopped the game. See get_editor_errors; reload_plugin adds the autoload.",
		})

	var meta := {
		"format": 1,
		"name": repro_name,
		"note": optional_string(params, "note"),
		"state": "recording",
		"created": Time.get_datetime_string_from_system(true) + "Z",
		"scene": scene,
		"seed": request["seed"],
		"checks": checks,
		"watch": watch,
		"fail_on_errors": optional_bool(params, "fail_on_errors", true),
		"files": _project_files(),
	}
	if not not_copied.is_empty():
		meta["user_files_left_out"] = not_copied.slice(0, 20)
	_save_meta(dir, meta)
	_recording = repro_name
	return success({
		"recording": true,
		"name": repro_name,
		"scene": scene,
		"folder": dir,
		"next": "Play until the bug shows (by hand in the game window, or with the simulate_* tools), then call repro_finish right away. Pass checks there that describe what should have been true.",
	})


## Starts the scene with --fixed-fps 60. Godot 4.6+ asks the plugin for
## arguments (_run_scene); before that the only way in is the argument field of
## the Run Instances dialog, which is put back at once and never saved.
func _play_with_fixed_step(scene: String) -> bool:
	var args := PackedStringArray(["--fixed-fps", str(int(FPS))])
	var field: LineEdit = null
	var before := ""
	if Engine.get_version_info()["hex"] < 0x040600:
		for dialog in EditorInterface.get_base_control().find_children("*", "RunInstancesDialog", true, false):
			for edit in dialog.find_children("*", "LineEdit", true, false):
				if field == null and edit.get_parent() is GridContainer:
					field = edit
		if field != null:
			before = field.text
			field.text = ("%s %s" % [before, " ".join(args)]).strip_edges()
	else:
		editor_plugin.set("extra_run_args", args)
	protect_script_buffers_before_save()
	EditorInterface.play_custom_scene(scene)
	var playing := EditorInterface.is_playing_scene()
	if field != null:
		field.text = before
	else:
		editor_plugin.set("extra_run_args", PackedStringArray())
	await get_tree().process_frame
	return playing


func _stop_game() -> void:
	bump_play_session()
	EditorInterface.stop_playing_scene()
	handle_implicit_stop(true)
	var deadline := Time.get_ticks_msec() + 5000
	while EditorInterface.is_playing_scene() and Time.get_ticks_msec() < deadline:
		await get_tree().create_timer(0.05).timeout
	await get_tree().create_timer(0.2).timeout


# ── repro_finish ─────────────────────────────────────────────────────────────

func _repro_finish(params: Dictionary) -> Dictionary:
	if not await leave_message_queue_flush():
		return error_files_unsettled()
	if _busy:
		return error_conflict("Another repro command is still running")
	var repro_name := optional_string(params, "name", _recording)
	if repro_name.is_empty():
		return error(-32000, "Nothing is being recorded", {"suggestion": "Start with repro_record, or pass the name of an earlier recording."})
	var dir := ROOT.path_join(repro_name)
	var meta := _load_meta(dir)
	if meta.is_empty():
		return _no_recording(repro_name)
	var checks := _checks_param(params)
	if checks.has("error"):
		return checks["error"]
	if not (checks["list"] as Array).is_empty():
		meta["checks"] = checks["list"]
	if params.has("note"):
		meta["note"] = optional_string(params, "note")
	if params.has("fail_on_errors"):
		meta["fail_on_errors"] = optional_bool(params, "fail_on_errors", true)

	var events_path := dir.path_join("events.jsonl")
	var stopped_by := ""
	if _recording == repro_name and EditorInterface.is_playing_scene():
		_busy = true
		if is_debugger_paused():
			stopped_by = "script_error"  # the game stands still at the error
		else:
			write_file_atomic(get_game_user_dir() + FINISH_PATH, "finish")
			await _wait_for_entry(events_path, "end", 4.0)
		await _stop_game()
		DirAccess.remove_absolute(get_game_user_dir() + FINISH_PATH)
		_busy = false
	if _recording == repro_name:
		_recording = ""

	var rec := _read_events(events_path)
	if rec["start"].is_empty():
		return error(-32000, "The recording is empty", {"suggestion": "Record again with overwrite: true."})
	var end: Dictionary = rec["end"]
	meta["state"] = "recorded"
	meta["end_frame"] = rec["last_frame"]
	meta["ended_by"] = stopped_by if not stopped_by.is_empty() else (str(end.get("reason", "")) if not end.is_empty() else "crash_or_kill")
	if end.is_empty():
		# The game stopped dead, up to half a second after it last wrote: let
		# the replay run on until it gets there.
		meta["end_frame"] += int(FPS)
	meta["godot"] = rec["start"].get("godot", "")
	meta["window"] = rec["start"].get("window", [])
	meta["physics_tps"] = rec["start"].get("physics_tps", 60)
	meta["user_files"] = rec["start"].get("user_files", {})
	meta["uneven_frames"] = int(end.get("uneven_frames", 0))
	meta["input_events"] = rec["inputs"].size()
	meta["events_digest"] = _digest(events_path)
	if _save_meta(dir, meta) != OK:
		return error(-32000, "%s cannot be written, so the recording is not finished" % dir.path_join("repro.json"), {"suggestion": "Remove the write protection of the file and call repro_finish again."})

	var out := {
		"name": repro_name,
		"folder": dir,
		"duration_sec": _sec(meta["end_frame"]),
		"input_events": rec["inputs"].size(),
		"ended_by": meta["ended_by"],
		"checks": meta["checks"],
	}
	var warnings := _recording_warnings(meta, rec)
	if optional_bool(params, "confirm", true):
		_busy = true
		var run := await _run_replay(meta, dir, params, true)
		_busy = false
		if run.has("error"):
			out["confirmed"] = false
			out["confirm_error"] = run["error"]
		else:
			_describe_run(out, run, meta, rec)
			out["confirmed"] = run["failed"]
			if run["failed"]:
				out["next"] = "The bug happens again in the replay. Fix it, then call repro_replay with this name."
			elif (meta["checks"] as Array).is_empty():
				out["next"] = "The input plays back, but nothing says what is wrong with the result. Look at the picture and the state, then call repro_replay with checks (what should be true, e.g. {\"node_path\": \"Player\", \"property\": \"position:y\", \"op\": \"<\", \"value\": 600}) to find the frame where it breaks."
			elif run["unchecked"] > 0:
				out["next"] = "%d check(s) could not be evaluated in the replay, or not all the time: see their note. Correct the node path or property and call repro_replay with the checks." % run["unchecked"]
			else:
				out["next"] = "The checks hold in the replay, so this recording does not show the bug: the checks may test something else, or the game does not behave the same each time (see divergence)."
			warnings.append_array(run["warnings"])
	else:
		out["next"] = "Call repro_replay to see whether the bug happens again."
	if not warnings.is_empty():
		out["warnings"] = warnings
	return success(out)


func _recording_warnings(meta: Dictionary, rec: Dictionary) -> Array:
	var out: Array = []
	if int(meta.get("uneven_frames", 0)) > 5:
		out.append("The game did not run with a fixed time step, so a replay can drift from the recording.")
	if not (rec["tools"] as Array).is_empty():
		out.append("These tools were used while recording; a replay repeats input only, not what they changed: %s" % ", ".join(rec["tools"]))
	for w: Dictionary in meta["watch"]:
		if not rec["sampled"].has("%s:%s" % [w["node_path"], w["property"]]):
			out.append("watch: %s of '%s' was not found at any of the moments when it was looked for (every 15 frames), so nothing is known about it. Check node_path and property." % [w["property"], w["node_path"]])
	if str(meta.get("ended_by", "")) == "limit":
		out.append("The recording stopped at its limit of 10 minutes.")
	return out


# ── repro_replay ─────────────────────────────────────────────────────────────

func _repro_replay(params: Dictionary) -> Dictionary:
	if not await leave_message_queue_flush():
		return error_files_unsettled()
	if _busy:
		return error_conflict("Another repro command is still running")
	var name_result := require_string(params, "name")
	if name_result[1] != null:
		return name_result[1]
	var dir := ROOT.path_join(name_result[0])
	var meta := _load_meta(dir)
	if meta.is_empty():
		return _no_recording(name_result[0])
	if str(meta.get("state", "")) != "recorded":
		return error(-32000, "The recording is not finished", {"suggestion": "Call repro_finish first."})
	var events_path := dir.path_join("events.jsonl")
	if _digest(events_path) != str(meta.get("events_digest", "")):
		return error(-32000, "The recording is damaged: %s is not what repro_finish saved (%d of %d input events are there)" % [events_path, _read_events(events_path)["inputs"].size(), int(meta.get("input_events", 0))], {
			"suggestion": "A replay of other input would prove nothing. Get the file back (e.g. from Git) or record the bug again with overwrite: true.",
		})
	var checks := _checks_param(params)
	if checks.has("error"):
		return checks["error"]
	var new_checks := false
	if not (checks["list"] as Array).is_empty():
		new_checks = _key(checks["list"]) != _key(meta["checks"])
	if new_checks:
		meta["checks"] = checks["list"]
		if _save_meta(dir, meta) != OK:
			return error(-32000, "%s cannot be written, so the new checks are not kept, and nothing was replayed" % dir.path_join("repro.json"), {"suggestion": "Another program may have the file open, or it is write-protected. Then repeat the call."})

	var rec := _read_events(events_path)
	var baseline: Dictionary = meta.get("baseline", {})
	var changed := _changed_files(meta.get("files", {}))
	# While the project is as it was recorded, a replay shows the bug itself:
	# it is the picture later runs are compared with. New checks need a new one.
	var as_baseline := baseline.is_empty() or (new_checks and changed.is_empty()) or optional_bool(params, "new_baseline", false)
	_busy = true
	var run := await _run_replay(meta, dir, params, as_baseline)
	_busy = false
	if run.has("error"):
		return run["error"]

	var out := {"name": meta["name"]}
	_describe_run(out, run, meta, rec)
	if not changed.is_empty():
		out["changed_since_recording"] = changed
	var warnings: Array = run["warnings"]
	var verdict := ""
	var why := ""
	if as_baseline and changed.is_empty():
		verdict = "reproduced" if run["failed"] else "not_reproduced"
		why = "The bug happens in the replay. Fix it and replay again." if run["failed"] else (
			"%d check(s) could not be evaluated, or not all the time: see their note." % run["unchecked"] if run["unchecked"] > 0 else
			"Nothing failed: %s." % ("there are no checks and no script errors" if (meta["checks"] as Array).is_empty() else "every check holds"))
	elif run["failed"]:
		verdict = "still_fails"
		why = "The same input still leads to a failure."
	elif not run["complete"]:
		verdict = "inconclusive"
		why = "The replay ended before the recorded input did (%s)." % run["ended_by"]
	elif run["unchecked"] > 0:
		verdict = "inconclusive"
		why = "%d check(s) could not be evaluated, or not all the time: see their note. A renamed node or property, a node that was removed, or a scene that was never reached?" % run["unchecked"]
	elif int(run["foreign_presses"]) > 0:
		verdict = "inconclusive"
		why = "Keys or buttons pressed on this computer reached the game during the replay."
	elif not bool(baseline.get("failed", false)):
		verdict = "inconclusive"
		why = "Everything holds, but the bug was never seen in a replay of this recording, so this proves nothing."
	elif not _still_tests_the_bug(baseline, meta, run):
		verdict = "inconclusive"
		why = "Everything holds, but the check that failed before is not among the checks now, or could not be read yet at the moment it used to fail, so nothing shows that the bug would have been caught. Replay with that check, or undo the fix and replay once with new_baseline: true."
		out["failed_before"] = (baseline.get("failed_checks", []) as Array).map(func(c: Dictionary) -> Dictionary: return c["check"])
	elif changed.is_empty():
		verdict = "inconclusive"
		why = "It passed without any change to the project: the bug does not happen every time."
	elif not (run["other_files"] as Array).is_empty():
		verdict = "inconclusive"
		why = "Everything holds, but the game began with other files in user:// (saves, settings) than when it was recorded, so the bug may only have lost its cause. Put those files back, or undo the fix and replay with new_baseline: true to see whether the bug still happens with the files that are there now."
	else:
		verdict = "passes"
		why = "The input that led to the failure now runs through without it."
	out["verdict"] = verdict
	out["why"] = why
	if not as_baseline:
		var pictures := _compare_pictures(dir, run, baseline)
		if not pictures.is_empty():
			out["pictures_before_after"] = pictures["list"]
			if pictures.has("image_base64"):
				out["image_base64"] = pictures["image_base64"]
				out["image_shows"] = pictures["image_shows"]
	meta["last_replay"] = {"when": Time.get_datetime_string_from_system(true) + "Z", "verdict": verdict}
	if _save_meta(dir, meta) != OK:
		warnings.append("%s could not be written: this result, and the pictures to compare with, are not kept for the next replay." % dir.path_join("repro.json"))
	if not warnings.is_empty():
		out["warnings"] = warnings
	return success(out)


## Plays the recording in a process of its own. The result describes the run:
## failed, complete, checks, errors, first_failure, shots ...; or {"error": …}.
func _run_replay(meta: Dictionary, dir: String, params: Dictionary, as_baseline: bool) -> Dictionary:
	var alone := false
	if not optional_bool(params, "use_saves", false):
		var refused := await _isolation_problem()
		if not refused.is_empty():
			return {"error": refused}  # before anything of an earlier run is removed
		alone = true
	var run_dir := dir.path_join("baseline") if as_baseline else dir.path_join("runs/%s" % Time.get_datetime_string_from_system(true).replace(":", "").replace("-", ""))
	_remove_tree(run_dir)
	if DirAccess.make_dir_recursive_absolute(run_dir) != OK:
		return {"error": error_internal("Cannot create %s" % run_dir)}
	if not as_baseline:
		_prune_runs(dir.path_join("runs"))
	var end_frame := int(meta["end_frame"])
	var shots: Array = []
	if as_baseline:
		for i in [1, 2, 3]:
			shots.append(int(end_frame * i / 4.0))
	else:
		shots = (meta.get("baseline", {}) as Dictionary).get("shots", [])
	var speed := clampf(optional_float(params, "speed", 0.0), 0.0, 10.0)
	var request := {
		"mode": "replay",
		"events": ProjectSettings.globalize_path(dir.path_join("events.jsonl")),
		"out": ProjectSettings.globalize_path(run_dir.path_join("run.jsonl")),
		"shot_dir": ProjectSettings.globalize_path(run_dir),
		"shots": shots,
		"seed": meta["seed"],
		"end_frame": end_frame,
		"window": meta.get("window", []),
		"checks": meta["checks"],
		"watch": meta["watch"],
		"speed": speed,
		"expires_unix": Time.get_unix_time_from_system() + 120.0,
	}
	_request_counter += 1
	var request_path := ProjectSettings.globalize_path("user://mcp_repro_replay_%d_%d.json" % [OS.get_process_id(), _request_counter])
	if write_file_atomic(request_path, JSON.stringify(request)) != OK:
		return {"error": error_internal("Cannot write %s" % request_path)}

	# The game plays with a copy of its saves: what the input buys, overwrites or
	# deletes would else happen to the developer's own, once more with each replay.
	var env := {"GODOT_MCP_REPRO": request_path}
	var home := _HOME_ROOT.path_join("replay")
	var has_copy := DirAccess.dir_exists_absolute(dir.path_join("user"))
	if alone:
		_remove_link(_HOME_ROOT)
		if not FileAccess.file_exists(_HOME_ROOT.path_join(".gitignore")):
			write_file_atomic(_HOME_ROOT.path_join(".gitignore"), "*\n")
		_empty_home(home)
		var inside := _user_dir_in(home)
		DirAccess.make_dir_recursive_absolute(inside)
		_copy_user_files(ProjectSettings.globalize_path(dir.path_join("user")) if has_copy else get_game_user_dir(), inside)
		env.merge(_home_env(ProjectSettings.globalize_path(home)))

	var headless: bool = optional_bool(params, "headless", false) or DisplayServer.get_name() == "headless"
	var args: Array = ["--fixed-fps", str(int(FPS))]
	# The scene first, as the editor does it: the project's arguments may hold
	# a "--", and what follows that belongs to the game.
	args.append(str(meta["scene"]))
	args.append_array(_split_arguments(str(ProjectSettings.get_setting("editor/run/main_run_args", ""))))
	var limit := _sec(end_frame) * (3.0 if speed <= 0.0 else maxf(1.5 / speed, 1.5)) + 60.0
	var result: Dictionary = await _run_headless(
		{"timeout_sec": optional_float(params, "timeout_sec", limit)}, args, str(meta["scene"]), _MAX_TIMEOUT_SEC, Callable(),
		{"windowed": not headless, "env": env}
	)
	DirAccess.remove_absolute(request_path)
	if alone:
		_empty_home(home)
	if result.has("error"):
		return {"error": result}
	var payload: Dictionary = result["result"]
	var seen := _read_events(run_dir.path_join("run.jsonl"))
	if seen["start"].is_empty():
		return {"error": error(-32000, "The game did not start for the replay", {
			"exit_code": payload["exit_code"], "output": str(payload["output"]).right(3000),
		})}

	var end: Dictionary = seen["end"]
	var run := {
		"folder": run_dir,
		"checks": end.get("checks", []),
		"errors": seen["errors"],
		"shots": seen["shots"],
		"shot_files": seen["shot_files"],
		"last_frame": seen["last_frame"],
		"ended_by": str(end.get("reason", "")),
		"complete": str(end.get("reason", "")) == "end",
		"divergence": end.get("divergence", {}),
		"took_sec": payload["duration_sec"],
		"headless": headless,
		"warnings": [],
		"unchecked": 0,
		"foreign_presses": 0,
	}
	var foreign: Dictionary = end.get("foreign_input", {})
	run["foreign_presses"] = int(foreign.get("keys", 0)) + int(foreign.get("buttons", 0))
	if not bool(end.get("errors_captured", true)):
		run["errors"] = _errors_from_output(without_colours(str(payload["output"])))
	# The game may end where the recording ended by itself.
	if run["ended_by"] == "quit" and str(meta.get("ended_by", "")) == "quit" and end_frame - int(run["last_frame"]) < 30:
		run["complete"] = true

	var failures: Array = []
	if end.is_empty():
		run["ended_by"] = "timeout" if payload["timed_out"] else "crash"
		if not payload["timed_out"]:
			failures.append({"f": run["last_frame"], "what": "crash", "detail": "The game process ended (exit code %s)." % str(payload["exit_code"]), "output": str(payload["output"]).right(1500)})
		for entry: Dictionary in seen["fails"]:
			run["checks"].append({"name": entry.get("check", ""), "index": entry.get("index", -1), "status": "fail", "frame": entry["f"], "value": entry.get("value")})
	for check: Dictionary in run["checks"]:
		match str(check["status"]):
			"fail":
				failures.append({"f": int(check["frame"]), "what": "check", "check": check})
			"not_evaluated", "invalid":
				run["unchecked"] += 1
	if bool(meta.get("fail_on_errors", true)):
		for e: Dictionary in run["errors"]:
			if str(e.get("type", "")) == "script":
				failures.append({"f": int(e.get("f", -1)), "what": "script_error", "error": e})
				break
	failures.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return int(a["f"]) < int(b["f"]))
	run["failed"] = not failures.is_empty()
	run["first_failure"] = failures[0] if not failures.is_empty() else {}

	var warnings: Array = run["warnings"]
	if headless:
		warnings.append("Replayed without a window: no pictures.")
	if int(foreign.get("motion", 0)) > 0 and not headless:
		warnings.append("The mouse moved over the replay window.")
	if int(end.get("uneven_frames", 0)) > 5:
		warnings.append("The replay did not run with a fixed time step.")
	var files_now: Dictionary = seen["start"].get("user_files", {})
	# A new baseline is itself still judged by the one before.
	var known: Dictionary = (meta.get("baseline", {}) as Dictionary).get("user_files", meta.get("user_files", {}))
	var other_files := _differing(known, files_now).filter(func(file: String) -> bool:
		# "large" is from before version 1.30: 1 MB or more, which now also have their size.
		var now := str(files_now.get(file, ""))
		return not (str(known.get(file)) == "large" and now.contains(" ") and now.get_slice(" ", 1).to_int() >= 1048576))
	# Every replay begins with the whole copy. Then only the game itself can have made
	# them different, before this was looked at: a new player id, the time of the start.
	var same_begin: bool = alone and has_copy and (meta.get("user_files_left_out", []) as Array).is_empty()
	if not other_files.is_empty():
		warnings.append("Files the game can read in user:// differ from the recording, for example a save game: %s. %s" % [", ".join(other_files.slice(0, 5)),
			"This recording has no copy of them (made on another computer, or before version 1.30), so a copy of those that are there now was used." if alone and not has_copy else
			"The game began with the same files as then and wrote these itself while it started, so this does not change the verdict." if same_begin else "Not everything there could be copied with the recording: %s. With use_saves: true the replay has the real ones, and can change them." % ", ".join((meta.get("user_files_left_out", []) as Array).slice(0, 5))])
	run["other_files"] = [] if same_begin else other_files
	if not alone:
		warnings.append("use_saves: this replay read and wrote the real saves.")
	var unsaved := _unsaved()
	if not unsaved.is_empty():
		warnings.append("Not saved in the editor, so not part of this replay: %s" % ", ".join(unsaved))
	if _csharp_is_stale():
		warnings.append("C# sources are newer than the built assembly. Run build_csharp first.")

	if as_baseline:
		meta["baseline"] = {
			"failed": run["failed"],
			"user_files": files_now,
			"shots": run["shots"],
			"shot_files": run["shot_files"],
			"failure_frame": run["first_failure"].get("f", -1),
			"failed_checks": _failed_checks(run, meta),
			"failed_without_check": failures.any(func(e: Dictionary) -> bool: return e["what"] != "check"),
		}
		_save_meta(dir, meta)
	return run


## The checks that failed in this run: [{check: its definition, frame}]. By
## place in the list: two checks may have the same name.
func _failed_checks(run: Dictionary, meta: Dictionary) -> Array:
	var out: Array = []
	for c: Dictionary in run["checks"]:
		var i := int(c.get("index", -1))
		if c["status"] == "fail" and i >= 0 and i < (meta["checks"] as Array).size():
			out.append({"check": meta["checks"][i], "frame": int(c["frame"])})
	return out


## Whether a run without a failure says something about the recorded bug: it
## showed as a script error or crash, or by a check that is still there and
## could be read when the bug used to show.
func _still_tests_the_bug(baseline: Dictionary, meta: Dictionary, run: Dictionary) -> bool:
	if bool(baseline.get("failed_without_check", false)):
		return true
	var now: Array = (meta["checks"] as Array).map(_key)
	for failed: Dictionary in baseline.get("failed_checks", []):
		var i := now.find(_key(failed["check"]))
		if i < 0:
			continue
		if str(failed["check"].get("when", "always")) != "always":
			return true
		for c: Dictionary in run["checks"]:
			if int(c.get("index", -1)) == i and int(c.get("first_seen", -1)) <= int(failed["frame"]):
				return true
	return false


## Text to compare two values by; numbers look the same before and after they
## have been in a JSON file.
func _key(value: Variant) -> String:
	return JSON.stringify(JSON.parse_string(JSON.stringify(value)))


## Line endings aside: Git may change them when a recording is shared.
func _digest(path: String) -> String:
	return FileAccess.get_file_as_string(path).replace("\r", "").md5_text()


## The run arguments of the project the way the editor reads them: quotes keep
## spaces together, and "wrapper %command% args" names a program around Godot.
func _split_arguments(text: String) -> Array:
	var out: Array = []
	var current := ""
	var quote := ""
	var started := false
	for c in text:
		if not quote.is_empty():
			if c == quote:
				quote = ""
			else:
				current += c
		elif c == '"' or c == "'":
			quote = c
			started = true
		elif c == " ":
			if started or not current.is_empty():
				out.append(current)
			current = ""
			started = false
		else:
			current += c
	if started or not current.is_empty():
		out.append(current)
	return out.slice(out.find("%command%") + 1)


## The part of the answer that repro_finish and repro_replay share.
func _describe_run(out: Dictionary, run: Dictionary, meta: Dictionary, rec: Dictionary) -> void:
	out["replay"] = {
		"game_sec": _sec(run["last_frame"]),
		"took_sec": run["took_sec"],
		"headless": run["headless"],
		"folder": run["folder"],
	}
	var checks: Array = []
	for check: Dictionary in run["checks"]:
		var c := {"name": check["name"], "status": check["status"]}
		if check.has("frame"):
			c["at_sec"] = _sec(check["frame"])
			c["value"] = check["value"]
		for key in ["note", "problem"]:
			if check.has(key):
				c[key] = check[key]
		checks.append(c)
	out["checks"] = checks
	if not run["errors"].is_empty():
		out["errors"] = run["errors"].slice(0, 10).map(_describe_error)
	var failure: Dictionary = run["first_failure"]
	if not failure.is_empty():
		var f := int(failure["f"])
		var first := {"what": failure["what"]}
		if f >= 0:
			first["at_sec"] = _sec(f)
			first["frame"] = f
			first["input_before"] = _input_before(rec["inputs"], f)
			var held := _held_at(rec["inputs"], f)
			if not held.is_empty():
				first["held"] = held
		match str(failure["what"]):
			"check":
				var check: Dictionary = failure["check"]
				first["check"] = _definition(meta["checks"], str(check["name"]))
				first["value"] = check["value"]
				if check.has("note"):
					first["note"] = check["note"]
				if check.has("values_before"):
					first["values_before"] = check["values_before"].map(func(v: Array) -> String: return "%.2fs: %s" % [_sec(v[0]), JSON.stringify(_whole(v[1]))])
			"script_error":
				first["error"] = _describe_error(failure["error"])
			"crash":
				first["detail"] = failure["detail"]
				first["output"] = failure["output"]
		out["first_failure"] = first
	var div: Dictionary = run["divergence"]
	if not div.is_empty():
		out["divergence"] = {
			"at_sec": _sec(div["f"]),
			"what": div["what"],
			"recorded": div["recorded"],
			"replayed": div["now"],
			"meaning": "From here on the game is not in the state it was recorded in. Expected after a fix that changes movement; before a fix it means the game depends on something other than the input (randomize(), threads, the clock, saved files).",
		}
	# The picture that says most: the failure, else the end.
	var frame := int(failure.get("f", -1))
	var file := _shot_at(run, frame if frame >= 0 else int(run["last_frame"]))
	if not file.is_empty():
		out["image_base64"] = Marshalls.raw_to_base64(FileAccess.get_file_as_bytes(run["folder"].path_join(file)))
		out["image_shows"] = "%s at %.2f s" % ["the first failure" if frame >= 0 else "the end", _sec(_frame_of(file))]


func _repro_list(_params: Dictionary) -> Dictionary:
	var list: Array = []
	var dir := DirAccess.open(ROOT)
	if dir != null:
		for d in dir.get_directories():
			var meta := _load_meta(ROOT.path_join(d))
			if meta.is_empty():
				if _is_damaged(d):
					list.append({"name": d, "state": "damaged", "problem": "repro.json cannot be read. Get the file back (e.g. from Git) or record the bug again with overwrite: true."})
				continue
			list.append({
				"name": meta["name"],
				"note": meta.get("note", ""),
				"state": "recording" if d == _recording else meta.get("state", ""),
				"created": meta.get("created", ""),
				"scene": meta.get("scene", ""),
				"duration_sec": _sec(meta.get("end_frame", 0)),
				"checks": meta.get("checks", []),
				"bug_seen_in_replay": (meta.get("baseline", {}) as Dictionary).get("failed", false),
				"last_replay": meta.get("last_replay", {}),
			})
	return success({"folder": ROOT, "recordings": list})


## A recording's folder whose repro.json is gone or cannot be read.
func _is_damaged(repro_name: String) -> bool:
	var dir := ROOT.path_join(repro_name)
	return not repro_name.begins_with(".") and repro_name.is_valid_filename() and _load_meta(dir).is_empty() \
		and (FileAccess.file_exists(dir.path_join("repro.json")) or FileAccess.file_exists(dir.path_join("events.jsonl")))


func _no_recording(repro_name: String) -> Dictionary:
	if _is_damaged(repro_name):
		return error(-32000, "The recording '%s' is damaged: its repro.json cannot be read" % repro_name, {"suggestion": "Get the file back (e.g. from Git) or record the bug again with overwrite: true."})
	return error_not_found("Recording '%s'" % repro_name, "repro_list shows what exists.")


# ── Parameters ───────────────────────────────────────────────────────────────

## {"list": [...]} with every check normalised, or {"error": …}.
func _checks_param(params: Dictionary) -> Dictionary:
	var out: Array = []
	var guard := {}
	if params.has("checks"):
		guard = require_dictionary_array(params, "checks")
	if not guard.is_empty():
		return {"error": guard}
	for raw: Dictionary in params.get("checks", []):
		var c := {}
		var when := str(raw.get("when", "always"))
		if not when in ["always", "end", "eventually"]:
			return {"error": error_invalid_params("checks: when must be always, end or eventually, got '%s'" % when)}
		if raw.has("expr"):
			c["expr"] = str(raw["expr"])
			var expr := Expression.new()
			if expr.parse(c["expr"], PackedStringArray(["scene", "tree", "time"])) != OK:
				return {"error": error_invalid_params("checks: '%s': %s" % [c["expr"], expr.get_error_text()])}
		else:
			var op := str(raw.get("op", "=="))
			if not op in OPS:
				return {"error": error_invalid_params("checks: op must be one of %s, got '%s'" % [", ".join(OPS), op])}
			if str(raw.get("node_path", "")).is_empty():
				return {"error": error_invalid_params("checks: each needs node_path (with property, op, value) or expr")}
			c["node_path"] = str(raw["node_path"])
			c["op"] = op
			if not op in ["exists", "missing"]:
				if str(raw.get("property", "")).is_empty() or not raw.has("value"):
					return {"error": error_invalid_params("checks: '%s' needs property and value" % op)}
				c["property"] = str(raw["property"]).replace(".", ":")
				c["value"] = raw["value"]
		c["when"] = when
		for key in ["from_sec", "to_sec"]:
			if raw.get(key) is float or raw.get(key) is int:
				c[key.replace("sec", "frame")] = int(float(raw[key]) * FPS)
		var label := str(raw.get("name", ""))
		if label.is_empty():
			label = c["expr"] if c.has("expr") else _check_label(c)
		c["name"] = label
		out.append(c)
	return {"list": out}


func _check_label(c: Dictionary) -> String:
	var what: String = "scene" if c["node_path"] == "." else c["node_path"]
	if c.has("property"):
		what += "." + str(c["property"])
	var label := "%s %s" % [what, c["op"]]
	if c.has("value"):
		label += " " + JSON.stringify(_whole(c["value"]))
	return label


## JSON numbers arrive as floats: 500.0 reads better as 500.
func _whole(value: Variant) -> Variant:
	if value is float and is_finite(value) and value == floorf(value) and absf(value) < 1e15:
		return int(value)
	return value.map(_whole) if value is Array else value


func _watch_param(params: Dictionary) -> Dictionary:
	if not params.has("watch"):
		return {"list": []}
	var guard := require_dictionary_array(params, "watch")
	if not guard.is_empty():
		return {"error": guard}
	var out: Array = []
	for w: Dictionary in params["watch"]:
		if str(w.get("node_path", "")).is_empty() or str(w.get("property", "")).is_empty():
			return {"error": error_invalid_params("watch: each needs node_path and property")}
		out.append({"node_path": str(w["node_path"]), "property": str(w["property"]).replace(".", ":")})
	return {"list": out}


func _definition(checks: Array, label: String) -> Variant:
	for c: Dictionary in checks:
		if str(c["name"]) == label:
			return c
	return label


# ── Reading a session file ───────────────────────────────────────────────────

func _read_events(path: String) -> Dictionary:
	var out := {"start": {}, "end": {}, "inputs": [], "errors": [], "shots": [], "shot_files": [], "fails": [], "tools": [], "sampled": {}, "last_frame": 0}
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return out
	while not file.eof_reached():
		var line := file.get_line()
		if line.is_empty():
			continue
		# The last line of a game that was killed may be cut off.
		var json := JSON.new()
		if json.parse(line) != OK or not json.data is Dictionary:
			continue
		var e: Dictionary = json.data
		out["last_frame"] = maxi(out["last_frame"], int(e.get("f", 0)))
		match str(e.get("k", "")):
			"start": out["start"] = e
			"end": out["end"] = e
			"in": out["inputs"].append(e)
			"err": out["errors"].append(e)
			"s":
				if e.get("v") is Dictionary:
					for key: String in e["v"]:
						out["sampled"][key] = true
			"fail": out["fails"].append(e)
			"shot":
				out["shots"].append(int(e["f"]))
				out["shot_files"].append(str(e["file"]))
			"tool":
				if not e["command"] in out["tools"]:
					out["tools"].append(e["command"])
	if not out["end"].is_empty():
		out["last_frame"] = int(out["end"]["f"])
	return out


func _wait_for_entry(path: String, kind: String, limit_sec: float) -> Dictionary:
	var deadline := Time.get_ticks_msec() + int(limit_sec * 1000.0)
	while Time.get_ticks_msec() < deadline:
		await get_tree().create_timer(0.1).timeout
		if not FileAccess.file_exists(path):
			continue
		var found: Dictionary = _read_events(path)[kind]
		if not found.is_empty():
			return found
		if not EditorInterface.is_playing_scene():
			return _read_events(path)[kind]
	return {}


func _sec(frame: Variant) -> float:
	return snappedf(float(frame) / FPS, 0.01)


func _describe_error(e: Dictionary) -> Dictionary:
	var out := {"message": e.get("message", ""), "at": "%s:%d" % [e.get("file", ""), int(e.get("line", 0))], "type": e.get("type", "")}
	if e.has("f"):
		out["at_sec"] = _sec(e["f"])
	if e.get("stack") is Array and not (e["stack"] as Array).is_empty():
		out["stack"] = e["stack"]
	return out


## Godot 4.4 has no Logger: take script errors from the printed output.
func _errors_from_output(output: String) -> Array:
	var out: Array = []
	var lines := output.split("\n")
	var at := RegEx.create_from_string("\\((res://[^:]+):(\\d+)\\)")
	for i in lines.size():
		if not lines[i].contains("SCRIPT ERROR:"):
			continue
		var e := {"type": "script", "message": lines[i].get_slice("SCRIPT ERROR:", 1).strip_edges()}
		var m := at.search(lines[i + 1]) if i + 1 < lines.size() else null
		if m != null:
			e["file"] = m.get_string(1)
			e["line"] = int(m.get_string(2))
		out.append(e)
		if out.size() >= 10:
			break
	return out


func _input_before(inputs: Array, f: int) -> Array:
	var out: Array = []
	for e: Dictionary in inputs:
		if int(e["f"]) > f:
			break
		var text := _input_text(e)
		if not text.is_empty():
			out.append("%.2fs: %s" % [_sec(e["f"]), text])
	return out.slice(-8)


## What is held down at frame f.
func _held_at(inputs: Array, f: int) -> Array:
	var held := {}
	for e: Dictionary in inputs:
		if int(e["f"]) > f:
			break
		var what := _input_name(e)
		if what.is_empty():
			continue
		if bool((e.get("e", {}) as Dictionary).get("pressed", false)):
			held[what] = true
		else:
			held.erase(what)
	return held.keys()


func _input_name(e: Dictionary) -> String:
	var p: Dictionary = e.get("e", {})
	match str(e.get("type", "")):
		"InputEventKey":
			var code := int(p.get("keycode", p.get("physical_keycode", 0)))
			return OS.get_keycode_string(code)
		"InputEventMouseButton":
			return "mouse button %d" % int(p.get("button_index", 0))
		"InputEventJoypadButton":
			return "gamepad button %d" % int(p.get("button_index", 0))
		"InputEventAction":
			return "action %s" % p.get("action", "")
		"InputEventScreenTouch":
			return "touch %d" % int(p.get("index", 0))
	return ""


func _input_text(e: Dictionary) -> String:
	if str(e.get("how", "")) == "press":
		return "button %s pressed" % e.get("path", "")
	var what := _input_name(e)
	var p: Dictionary = e.get("e", {})
	if what.is_empty() or bool(p.get("echo", false)):
		return ""
	var text := "%s %s" % [what, "down" if bool(p.get("pressed", false)) else "up"]
	if p.get("position") is Array:
		text += " at (%d, %d)" % [int(p["position"][0]), int(p["position"][1])]
	return text


# ── Pictures ─────────────────────────────────────────────────────────────────

func _frame_of(file: String) -> int:
	return int(file.get_basename().trim_prefix("f"))


func _shot_at(run: Dictionary, frame: int) -> String:
	var best := ""
	for file: String in run["shot_files"]:
		if best.is_empty() or absi(_frame_of(file) - frame) < absi(_frame_of(best) - frame):
			best = file
	return best


## The same frames before and after, and one picture of both side by side: the
## frame where it used to fail.
func _compare_pictures(dir: String, run: Dictionary, baseline: Dictionary) -> Dictionary:
	var list: Array = []
	var out := {}
	var wanted := int(baseline.get("failure_frame", -1))
	var best := -1
	for file: String in baseline.get("shot_files", []):
		if not file in run["shot_files"]:
			continue
		var a := Image.load_from_file(ProjectSettings.globalize_path(dir.path_join("baseline").path_join(file)))
		var b := Image.load_from_file(ProjectSettings.globalize_path(run["folder"].path_join(file)))
		if a == null or b == null or a.is_empty() or b.is_empty():
			continue
		var f := _frame_of(file)
		list.append({"at_sec": _sec(f), "changed_percent": _changed_percent(a, b)})
		if best < 0 or (wanted >= 0 and absi(f - wanted) < absi(best - wanted)) or (wanted < 0 and f > best):
			best = f
			out["image_base64"] = Marshalls.raw_to_base64(_side_by_side(a, b).save_png_to_buffer())
			out["image_shows"] = "left: before, right: now, at %.2f s" % _sec(f)
	if list.is_empty():
		return {}
	out["list"] = list
	return out


func _changed_percent(a: Image, b: Image) -> float:
	var x := a.duplicate() as Image
	var y := b.duplicate() as Image
	for image: Image in [x, y]:
		image.convert(Image.FORMAT_RGB8)
		image.resize(240, 135, Image.INTERPOLATE_BILINEAR)
	var da := x.get_data()
	var db := y.get_data()
	var changed := 0
	for i in range(0, da.size(), 3):
		if absi(da[i] - db[i]) > 12 or absi(da[i + 1] - db[i + 1]) > 12 or absi(da[i + 2] - db[i + 2]) > 12:
			changed += 1
	return snappedf(changed * 100.0 / (240 * 135), 0.1)


func _side_by_side(a: Image, b: Image) -> Image:
	var left := a.duplicate() as Image
	var right := b.duplicate() as Image
	for image: Image in [left, right]:
		image.convert(Image.FORMAT_RGB8)
		image.resize(640, maxi(1, roundi(image.get_height() * 640.0 / image.get_width())), Image.INTERPOLATE_BILINEAR)
	var out := Image.create(1288, maxi(left.get_height(), right.get_height()), false, Image.FORMAT_RGB8)
	out.fill(Color.WHITE)
	out.blit_rect(left, Rect2i(Vector2i.ZERO, left.get_size()), Vector2i.ZERO)
	out.blit_rect(right, Rect2i(Vector2i.ZERO, right.get_size()), Vector2i(648, 0))
	return out


# ── Files ────────────────────────────────────────────────────────────────────

func _load_meta(dir: String) -> Dictionary:
	var parsed: Variant = JSON.parse_string(_read_text(dir.path_join("repro.json"))) if FileAccess.file_exists(dir.path_join("repro.json")) else null
	if not parsed is Dictionary or not parsed.has("scene"):
		return {}
	for key in ["checks", "watch"]:
		if not parsed.get(key) is Array:
			parsed[key] = []
	return parsed


func _save_meta(dir: String, meta: Dictionary) -> Error:
	return write_file_atomic(dir.path_join("repro.json"), JSON.stringify(meta, "\t", false, true) + "\n")


func _write_gitignore() -> void:
	var path := ROOT.path_join(".gitignore")
	var text := _read_text(path) if FileAccess.file_exists(path) else ""
	# A save can hold what should not get into a repository.
	for line: String in ["*/runs/", "*/user/"]:
		if not line in text.split("\n"):
			text += ("" if text.is_empty() or text.ends_with("\n") else "\n") + line + "\n"
	if not FileAccess.file_exists(path) or text != _read_text(path):
		write_file_atomic(path, text)


## Where a game whose data folder is home has its user://.
func _user_dir_in(home: String) -> String:
	var base := OS.get_environment("HOME") if OS.get_name() == "macOS" else OS.get_data_dir()
	return ProjectSettings.globalize_path(home).path_join(get_game_user_dir().simplify_path().trim_prefix(base.simplify_path())).simplify_path()


## Copies what a game may read back. Returns what was left out.
func _copy_user_files(from: String, to: String) -> Array:
	var left_out: Array = []
	var room := USER_COPY_BYTES
	DirAccess.make_dir_recursive_absolute(to)
	var dirs: Array = [""]
	while not dirs.is_empty():
		var below: String = dirs.pop_back()
		var dir := DirAccess.open(from.path_join(below))
		if dir == null:
			continue
		dir.include_hidden = true
		for one in dir.get_directories():
			if below.is_empty() and one in _USER_SKIPPED:
				continue
			if dir.is_link(one):
				left_out.append("user://" + below.path_join(one) + "/")
			else:
				dirs.append(below.path_join(one))
				DirAccess.make_dir_recursive_absolute(to.path_join(below).path_join(one))
		for one in dir.get_files():
			if one.begins_with("mcp_") or one == ".recovery_mode_lock":
				continue
			var path := from.path_join(below).path_join(one)
			var file := FileAccess.open(path, FileAccess.READ)
			var size := file.get_length() if file != null else 0
			file = null
			if dir.is_link(one) or size > room or DirAccess.copy_absolute(path, to.path_join(below).path_join(one)) != OK:
				left_out.append("user://" + below.path_join(one))
			else:
				room -= size
	return left_out


## The game must not see the developer's saves. Its autoloads run before anything
## of this add-on does, so this is tried out with a project that has none.
func _isolation_problem() -> Dictionary:
	if _can_isolate:
		return {}
	var probe := _HOME_ROOT.path_join("probe")
	var home := ProjectSettings.globalize_path(_HOME_ROOT.path_join("home"))
	DirAccess.make_dir_recursive_absolute(probe)
	DirAccess.make_dir_recursive_absolute(home)
	write_file_atomic(probe.path_join("project.godot"), "config_version=5\n\n[application]\n\nconfig/name=\"Probe\"\n")
	var result: Dictionary = await _run_headless({"timeout_sec": 30.0},
		["--path", ProjectSettings.globalize_path(probe), "--script", ProjectSettings.globalize_path("res://addons/godot_mcp/utils/user_dir_probe.gd")],
		"user:// probe", 30.0, Callable(), {"env": _home_env(home)})
	_remove_tree(probe)
	if result.has("error"):
		return error(-32000, "Nothing was played: whether the game can be kept away from its real user:// folder could not be tried out (%s). Pass use_saves: true to let it read and write its saves there." % result["error"]["message"])
	var output := str(result["result"]["output"])
	var dir := output.get_slice("[mcp user dir] ", 1).get_slice("\n", 0).strip_edges() if output.contains("[mcp user dir] ") else ""
	_can_isolate = _is_below(dir, home)
	if _can_isolate:
		return {}
	return error(-32000, "Nothing was played: on this system the game cannot be kept away from its real user:// folder. Pass use_saves: true to let it read and write its saves there.", {"user_dir": dir, "output": output.right(600)})


func _is_below(dir: String, parent: String) -> bool:
	return not dir.is_empty() and dir.simplify_path().to_lower().begins_with(parent.simplify_path().to_lower())


func _home_env(home: String) -> Dictionary:
	match OS.get_name():
		"Windows": return {"APPDATA": home.replace("/", "\\")}
		"macOS": return {"HOME": home}
	return {"XDG_DATA_HOME": home}


## No save game of an earlier walk stays, only the shaders that Godot compiled:
## without them a 3D game would begin every walk with seconds of compiling.
func _empty_home(dir: String) -> void:
	var base := OS.get_environment("HOME") if OS.get_name() == "macOS" else OS.get_data_dir()
	var user := OS.get_user_data_dir().simplify_path().trim_prefix(base.simplify_path())
	var kept := ProjectSettings.globalize_path(dir).path_join(user).simplify_path()
	_empty_folder(ProjectSettings.globalize_path(dir), [kept.path_join("shader_cache"), kept.path_join("vulkan")])


func _empty_folder(dir: String, kept: Array) -> void:
	if _remove_link(dir):
		return
	var d := DirAccess.open(dir)
	if d == null:
		return
	d.include_hidden = true
	for name in d.get_files():
		d.remove(name)
	for name in d.get_directories():
		if d.is_link(name):
			d.remove(name)
		elif not dir.path_join(name).simplify_path() in kept:
			_empty_folder(dir.path_join(name), kept)
			d.remove(name)  # fails, as it should, when shaders are left in it


func _prune_runs(dir: String) -> void:
	var d := DirAccess.open(dir)
	if d == null:
		return
	var names := Array(d.get_directories())
	names.sort()
	while names.size() > KEEP_RUNS:
		_remove_tree(dir.path_join(names.pop_front()))


## Is this folder a link to another place? Then only the link goes: what is in the
## other folder is not ours.
func _remove_link(dir: String) -> bool:
	var parent := DirAccess.open(dir.get_base_dir())
	if parent == null or not parent.is_link(dir.get_file()):
		return false
	parent.remove(dir.get_file())
	return true


## Only ever called for folders below ROOT or that of the smoke test.
func _remove_tree(dir: String) -> void:
	if not (dir.begins_with(ROOT + "/") or dir.begins_with("res://.godot_mcp/smoke/")) or dir.contains("..") or _remove_link(dir):
		return
	var d := DirAccess.open(dir)
	if d == null:
		return
	d.include_hidden = true
	for sub in d.get_directories():
		if d.is_link(sub):
			d.remove(sub)
		else:
			_remove_tree(dir.path_join(sub))
	for f in d.get_files():
		d.remove(f)
	DirAccess.remove_absolute(dir)


## Text of the project that decides how the game behaves, as {path: md5}.
func _project_files() -> Dictionary:
	var out := {"res://project.godot": _project_godot_md5()}
	var dirs: Array = ["res://"]
	while not dirs.is_empty() and out.size() < 5000:
		var path: String = dirs.pop_back()
		var dir := DirAccess.open(path)
		if dir == null:
			continue
		for d in dir.get_directories():
			if not d.begins_with(".") and path.path_join(d) != "res://addons/godot_mcp":
				dirs.append(path.path_join(d))
		for f in dir.get_files():
			if f.get_extension().to_lower() in SOURCE_EXTENSIONS:
				out[path.path_join(f)] = FileAccess.get_md5(path.path_join(f))
	return out


## project.godot without the MCP autoloads, which come and go with the editor.
func _project_godot_md5() -> String:
	var kept := PackedStringArray()
	for line in _read_text("res://project.godot").split("\n"):
		if not line.contains("res://addons/godot_mcp/") and not line.strip_edges().is_empty() and line.strip_edges() != "[autoload]":
			kept.append(line.strip_edges())
	return "\n".join(kept).md5_text()


func _changed_files(before: Dictionary) -> Array:
	return _differing(before, _project_files()).slice(0, 30) if not before.is_empty() else []


func _differing(a: Dictionary, b: Dictionary) -> Array:
	var out: Array = []
	for key: String in a:
		if a[key] != b.get(key):
			out.append(key)
	for key: String in b:
		if not a.has(key):
			out.append(key)
	out.sort()
	return out


func _unsaved() -> Array:
	var out: Array = []
	for list: Variant in [get_unsaved_scene_paths(), get_unsaved_script_paths()]:
		if list is Array or list is PackedStringArray:
			for path: Variant in list:
				out.append(str(path))
	return out


func _csharp_is_stale() -> bool:
	var dir := DirAccess.open("res://.godot/mono/temp/bin/Debug")
	if dir == null:
		return false
	var built := 0
	for f in dir.get_files():
		if f.ends_with(".dll"):
			built = maxi(built, FileAccess.get_modified_time("res://.godot/mono/temp/bin/Debug/" + f))
	if built == 0:
		return false
	for path: String in _project_files():
		if path.ends_with(".cs") and FileAccess.get_modified_time(path) > built:
			return true
	return false
