@tool
extends "res://addons/godot_mcp/commands/base_command.gd"

const MainLoopCheck := preload("res://addons/godot_mcp/utils/main_loop_check.gd")

## Runs the project in a separate headless Godot process and returns its output.
##
## This is the CI-shaped half of the toolset: projects whose test suites run as
## `godot --headless --path <project> res://tests/runner.tscn` were previously
## invisible to MCP, because every other tool talks to the live editor instead.
##
## The child process writes to a temp file via the platform shell rather than a
## pipe: a pipe's buffer fills up on verbose runs and deadlocks the child, and
## OS.execute() would block the whole editor until the run finished.

## Set in the child's environment so the MCP IPC autoloads disable themselves
## there. Referenced by mcp_screenshot_service.gd and its two siblings.
const HEADLESS_CHILD_ENV := "GODOT_MCP_HEADLESS_CHILD"

const _DEFAULT_TIMEOUT_SEC := 120.0
const _MAX_TIMEOUT_SEC := 900.0
const _POLL_INTERVAL_SEC := 0.25
## How long to wait for a killed process tree to actually disappear.
const _KILL_CONFIRM_SEC := 2.0
## How long to try to open the output of a process that has just ended.
const _LOG_WAIT_SEC := 0.8
const _MAX_OUTPUT_CHARS := 100000
## Concurrent runs are possible — the router dispatches deferred commands and
## several MCP sessions can share one editor — so every run gets its own files.
var _run_counter := 0
var _running := {}  # process id of the runner -> its RunPaths


## The plugin stops, and with it the only one that knows the time limit of a run.
func _exit_tree() -> void:
	for pid: int in _running:
		if OS.is_process_running(pid):
			_kill_process_tree(pid)
		(_running[pid] as RunPaths).cleanup()
	_running.clear()


class RunPaths:
	var log_path: String
	var exit_path: String
	var runner_path: String

	func _init(prefix: String, is_windows: bool) -> void:
		log_path = "%s.log" % prefix
		exit_path = "%s.exit" % prefix
		runner_path = "%s.bat" % prefix if is_windows else "%s.sh" % prefix

	func cleanup() -> void:
		for p: String in [log_path, exit_path, runner_path]:
			DirAccess.remove_absolute(ProjectSettings.globalize_path(p))


func get_commands() -> Dictionary:
	return {
		"run_headless_scene": _run_headless_scene,
		"run_headless_script": _run_headless_script,
		"get_godot_executable": _get_godot_executable,
		"run_gut_tests": _run_gut_tests,
	}


func _get_godot_executable(_params: Dictionary) -> Dictionary:
	return success({
		"executable": OS.get_executable_path(),
		"project_path": ProjectSettings.globalize_path("res://"),
		"platform": OS.get_name(),
	})


func _run_headless_scene(params: Dictionary) -> Dictionary:
	var result := require_string(params, "scene_path")
	if result[1] != null:
		return result[1]
	var scene_path: String = result[0]

	if not scene_path.begins_with("res://"):
		return error_invalid_params("scene_path must be a res:// path, got '%s'" % scene_path)
	if not FileAccess.file_exists(scene_path):
		return error_not_found("Scene '%s'" % scene_path)
	# Godot would start the main scene instead.
	if not is_scene_resource_path(scene_path):
		return error_invalid_params("'%s' is not a scene (.tscn or .scn)%s" % [scene_path, ". run_headless_script runs a script." if scene_path.get_extension() == "gd" else ""])

	var unsaved := await _not_in_the_files()
	var answer := await _run_headless(params, [scene_path], scene_path)
	if answer.has("error"):
		return answer
	# A scene whose script does not load runs without it, and ends with code 0.
	var payload: Dictionary = answer["result"]
	var needed := {}
	_collect_needed(scene_path, needed)
	var broken: Array = []
	for hit in RegEx.create_from_string("(?:Failed to load script|Failed loading resource|Cannot open file)[^\\n]*?(res://[^\"'\\n]+?)[\"']?(?: with error|\\.(?:\\s|$)|[\"'])").search_all(without_colours(str(payload["output"]))):
		var path := hit.get_string(1)
		if needed.has(path) and not path in broken:
			broken.append(path)
	if not broken.is_empty():
		payload["success"] = false
		payload["not_loaded"] = broken
		payload["message"] = "The scene ran without files it needs: %s. See output for the reason." % ", ".join(PackedStringArray(broken))
	_add_warnings(payload, params, unsaved)
	return answer


## The scene and all files it needs, also those of the scenes inside it.
func _collect_needed(path: String, found: Dictionary) -> void:
	if found.has(path):
		return
	found[path] = true
	for dependency in ResourceLoader.get_dependencies(path):
		# "path", "uid::type::path" or "path::type"
		for part in dependency.split("::"):
			if part.begins_with("res://"):
				_collect_needed(part, found)


func _run_headless_script(params: Dictionary) -> Dictionary:
	var result := require_string(params, "script_path")
	if result[1] != null:
		return result[1]
	var script_path: String = result[0]

	if not script_path.begins_with("res://"):
		return error_invalid_params("script_path must be a res:// path, got '%s'" % script_path)
	if not FileAccess.file_exists(script_path):
		return error_not_found("Script '%s'" % script_path)

	if script_path.get_extension().to_lower() == "cs":
		await _wait_for_assembly()
	var unsaved := await _not_in_the_files()
	var answer := await _run_headless(params, ["--script", script_path], script_path)
	if answer.has("error"):
		return answer
	var payload: Dictionary = answer["result"]
	# On macOS Godot ends with 0 also when it could not load the script.
	if (payload["exit_code"] == 1 or (payload["exit_code"] == 0 and OS.get_name() == "macOS")) and not payload["timed_out"]:
		var reason := _why_not_loaded(script_path, str(payload["output"]))
		if not reason.is_empty():
			payload["success"] = false
			payload["message"] = reason
	_add_warnings(payload, params, unsaved)
	return answer


## What the editor has and the files do not, as a sentence, or "".
func _not_in_the_files() -> String:
	var scenes: Variant = get_unsaved_scene_paths()
	if scenes == null:
		# Before Godot 4.7, the "(*)" in the title of the scene's tab. It comes
		# some frames after an edit.
		for i in 3:
			await get_tree().process_frame
		var editor: Node = load("res://addons/godot_mcp/commands/editor_commands.gd").new()
		scenes = editor.call("_unsaved_scenes_from_tabs")
		editor.free()
	var other: Array = (scenes if scenes is Array else []).filter(func(path: String) -> bool: return not path.is_empty())
	for path: String in get_buffers_differing_from_disk():
		if not path in other:
			other.append(path)
	if not other.is_empty():
		return "The run used the files as they are saved. The editor has changes that are not saved in %s; they were not in this run." % ", ".join(PackedStringArray(other))
	if scenes == null and not get_open_scene_paths().is_empty():
		return "The run used the files as they are saved. Whether an open scene has changes that are not saved could not be found out."
	return ""


## `success` only says that the exit code was 0. What else is known about the run.
func _add_warnings(payload: Dictionary, params: Dictionary, unsaved: String) -> void:
	var warnings: Array = []
	var errors := int(payload.get("script_errors", 0))
	if errors > 0:
		if payload["success"]:
			warnings.append("%d script error%s in the output. A function ends at its error, so checks after that were not made, and a failure may not have been counted. success only says that the exit code was 0." % [errors, "" if errors == 1 else "s"])
	# Godot ends with code 0 then, so any other code is the project's own.
	var quit_after := optional_int(params, "quit_after_frames", 0)
	if quit_after > 0 and payload["success"]:
		warnings.append("It ran with quit_after_frames: %d. Whether it had come to its own end by then is not known, so results that it prints later can be missing." % quit_after)
	if not unsaved.is_empty():
		warnings.append(unsaved)
	if not warnings.is_empty():
		payload["warnings"] = warnings


## The .NET editor notices a new build only after a moment; until then it
## answers for the classes of the one before.
func _wait_for_assembly() -> void:
	const SETTLED_SEC := 3
	var age := int(Time.get_unix_time_from_system()) - MainLoopCheck.assembly_time()
	if age >= 0 and age < SETTLED_SEC:
		await get_tree().create_timer(SETTLED_SEC - age).timeout


## Godot 4.4 on macOS writes its errors in colours.
static func without_colours(output: String) -> String:
	return RegEx.create_from_string("\\x{1b}\\[[0-9;]*m").sub(output, "", true) if output.contains("\u001b[") else output


static func _count_script_errors(output: String) -> int:
	var count := output.count("SCRIPT ERROR: ") + output.count("SCRIPT ERROR:\u001b[")
	if output.contains("Exception"):
		# In a C# script: "ERROR: System.SomeException: ...", with colors in a terminal.
		var line := RegEx.create_from_string("(?m)^(?:\\x{1b}\\[[0-9;]*m)*ERROR:(?:\\x{1b}\\[[0-9;]*m)* [\\w.]+Exception\\b")
		var found := line.search(output)
		while found != null:
			count += 1
			found = line.search(output, found.get_end())
	return count


## What Godot printed when it could not load this script itself, as a sentence.
## "" when it ran: another script that it loads can have the same errors.
static func _why_not_loaded(path: String, output: String) -> String:
	output = without_colours(output)
	var own := path.replace("\\", "\\\\")
	for mark: String in "+*?[]{}()|^$.":
		own = own.replace(mark, "\\" + mark)
	if RegEx.create_from_string("(?m)^ERROR: Cannot instantiate C# script because .*'%s'" % own).search(output) != null:
		return "The script did not run: its C# class is not in the built assembly, or is not named like the file. Run build_csharp first."
	if RegEx.create_from_string("(?m)^ERROR: (?:Failed to load script \"%s\"|Can't load script: %s\\s*$)" % [own, own]).search(output) == null:
		return ""
	var parse := RegEx.create_from_string("(?m)^SCRIPT ERROR: (.*?)\\s*\\n\\s+at: .*\\(%s:(\\d+)\\)" % own).search(output)
	if parse != null:
		return "The script did not run. Line %s: %s. validate_script lists all its errors." % [parse.get_string(2), parse.get_string(1).trim_suffix(".")]
	if output.contains("contains invalid unicode"):
		return "The script did not run: it is not saved as UTF-8."
	return "The script did not run: Godot could not load it. See output."


# ── GUT test runner (issue #44) ───────────────────────────────────────────────

## GUT's documented command-line entry point. Checked for existence so a
## project without GUT gets a clear refusal instead of a child process that
## fails cryptically.
const _GUT_CMDLN := "res://addons/gut/gut_cmdln.gd"
## Per-run JUnit XML export path, so concurrent runs cannot clobber each other.
var _gut_run_counter := 0


## Runs the project's GUT (Godot Unit Testing) suite in a headless child
## process and returns structured results: pass/fail, totals, one suite per
## test script, each case with status and, for failures, GUT's message and
## detail (which carries the assertion and source line).
##
## GUT itself is used through its documented CLI, unmodified. The child runs
## through the same _run_headless machinery as run_headless_scene — timeout
## with process-tree kill, output capture, and the GODOT_MCP_HEADLESS_CHILD
## marker that keeps its MCP IPC services off, so a test run can never race
## the editor's played game for the user:// request files.
##
## GUT's exit code is the pass/fail signal (0 = all passed, 1 = anything
## failed; pending does not fail); a completed run with failing tests is a
## successful tool call whose result says so.
func _run_gut_tests(params: Dictionary) -> Dictionary:
	if not FileAccess.file_exists(_GUT_CMDLN):
		return error_not_found(
			"GUT's command line script (%s)" % _GUT_CMDLN,
			"Install the GUT addon into this project, then call reload_project. See https://gut.readthedocs.io."
		)

	var gut_args: Array = ["-s", _GUT_CMDLN]

	# GUT refuses to run with no directories configured ("You do not have any
	# directories configured"); -gtest full paths select their own scripts, so
	# dirs are only required when no scripts were given. Resolution order:
	# explicit param, the project's .gutconfig.json, res://tests.
	var has_gutconfig := FileAccess.file_exists("res://.gutconfig.json")
	var ignore_config: bool = optional_bool(params, "ignore_config", false)
	var scripts: Array = _string_array_param(params, "scripts")
	var dirs: Array = _string_array_param(params, "dirs")
	if dirs.is_empty() and scripts.is_empty() and not (has_gutconfig and not ignore_config):
		if DirAccess.dir_exists_absolute("res://tests"):
			dirs = ["res://tests"]
		else:
			return error_invalid_params(
				"No test directories configured. Pass dirs (e.g. [\"res://tests/unit\"]) or scripts (full paths), create a .gutconfig.json, or add a res://tests directory."
			)
	for d: String in dirs:
		if not DirAccess.dir_exists_absolute(d):
			return error_not_found("Test directory '%s'" % d)
		gut_args.append("-gdir=%s" % d)

	# -gtest is a list in GUT, so several exact scripts can be requested.
	for s: String in scripts:
		if not FileAccess.file_exists(s):
			return error_not_found("Test script '%s'" % s)
		gut_args.append("-gtest=%s" % s)
	var select: String = optional_string(params, "select")
	if not select.is_empty():
		gut_args.append("-gselect=%s" % select)
	var unit_test_name: String = optional_string(params, "unit_test_name")
	if not unit_test_name.is_empty():
		gut_args.append("-gunit_test_name=%s" % unit_test_name)

	if optional_bool(params, "include_subdirs", true):
		gut_args.append("-ginclude_subdirs")
	if ignore_config:
		# "-gconfig=" (empty value) is GUT's documented way to load no config.
		gut_args.append("-gconfig=")

	# Plain text in raw_output, and never sit there without exiting: without
	# -gexit the child would wait until the timeout killed it.
	gut_args.append("-gdisable_colors")
	gut_args.append("-gexit")

	# Structured results come from GUT's JUnit XML export into a temp file
	# under user://, parsed and deleted afterwards whatever happened. Without
	# `junit` only the number of tests is taken from it: GUT also ends with code
	# 0 when it ran none.
	var want_junit: bool = optional_bool(params, "junit", true)
	_gut_run_counter += 1
	var junit_path := "user://mcp_gut_junit_%d_%d.xml" % [OS.get_process_id(), _gut_run_counter]
	var junit_abs := ProjectSettings.globalize_path(junit_path)
	if FileAccess.file_exists(junit_abs):
		DirAccess.remove_absolute(junit_abs)
	gut_args.append("-gjunit_xml_file=%s" % junit_abs)

	var result: Dictionary = await _run_headless(params, gut_args, "GUT tests")

	# The JUnit file is this command's own temp file: read it before anything
	# else, then remove it — also on the error paths below.
	var parsed: Dictionary = {}
	var no_tests := false
	if FileAccess.file_exists(junit_abs):
		parsed = _parse_gut_junit(junit_abs)
		# An empty report, not one that cannot be read.
		no_tests = int(parsed["totals"]["tests"]) == 0 if not parsed.is_empty() else FileAccess.get_file_as_string(junit_abs).contains("<testsuites")
		DirAccess.remove_absolute(junit_abs)

	if result.has("error"):
		return result
	var payload: Dictionary = result.get("result", {})

	var response: Dictionary = {
		"passed": bool(payload.get("success", false)),
		"exit_code": payload.get("exit_code", -1),
		"timed_out": payload.get("timed_out", false),
		"duration_sec": payload.get("duration_sec", 0.0),
		"command": payload.get("command", ""),
		"raw_output": payload.get("output", ""),
	}
	if payload.has("output_not_read"):
		response["output_not_read"] = true
		response["message"] = payload["note"]
	if no_tests and not payload.get("timed_out", false):
		response["passed"] = false
		response["no_tests"] = true
		response["message"] = "No test was run. Look at dirs, scripts, select and unit_test_name, and at raw_output for test scripts that could not be loaded."
	if not parsed.is_empty():
		if want_junit:
			response["totals"] = parsed["totals"]
			response["suites"] = parsed["suites"]
	elif response["passed"]:
		response["passed"] = null
		response["junit_note"] = "The exit code is 0, but GUT wrote no JUnit XML that can be read, so it is not known whether any test ran. Look at raw_output."
	elif want_junit and not no_tests:
		if payload.get("timed_out", false):
			response["junit_note"] = "No JUnit XML was written; the run was killed at the timeout before GUT finished."
		else:
			response["junit_note"] = "No JUnit XML could be read or parsed; rely on raw_output and exit_code."
	if payload.get("timed_out", false):
		response["suggestion"] = "Raise timeout_sec (up to 900) or narrow the run with dirs/scripts/select/unit_test_name."
		if payload.has("many_lines"):
			response["suggestion"] += " " + payload["many_lines"]
	return success(response)


## Param value as an Array of Strings: a single string becomes a one-entry
## list; non-string entries are skipped rather than raising on caller input.
func _string_array_param(params: Dictionary, key: String) -> Array:
	var out: Array = []
	var raw: Variant = params.get(key, null)
	if raw is String:
		if not (raw as String).is_empty():
			out.append(raw)
	elif raw is Array:
		for entry: Variant in raw:
			if entry is String and not (entry as String).is_empty():
				out.append(entry)
	return out


## Parses GUT's JUnit XML export (GUT 9.x element and attribute names) into
## totals plus one suite per test script. Returns {} when the file cannot be
## opened or nothing was recognized; the caller then falls back to raw_output.
func _parse_gut_junit(path: String) -> Dictionary:
	var parser := XMLParser.new()
	if parser.open(path) != OK:
		return {}
	var totals := {"tests": 0, "failures": 0, "skipped": 0}
	var suites: Array = []
	var suite: Dictionary = {}
	var case: Dictionary = {}
	var capture := ""  # "" = off, else the element whose CDATA is collected

	while parser.read() == OK:
		match parser.get_node_type():
			XMLParser.NODE_ELEMENT:
				if parser.is_empty():
					# A self-closing element never switches capture on.
					match parser.get_node_name():
						"testcase":
							case = _gut_case_from_attributes(parser)
							if not suite.is_empty():
								(suite["cases"] as Array).append(case)
					continue
				match parser.get_node_name():
					"testsuite":
						suite = {
							"script": parser.get_named_attribute_value_safe("name"),
							"tests": parser.get_named_attribute_value_safe("tests").to_int(),
							"failures": parser.get_named_attribute_value_safe("failures").to_int(),
							"skipped": parser.get_named_attribute_value_safe("skipped").to_int(),
							"time": parser.get_named_attribute_value_safe("time").to_float(),
							"cases": [],
						}
					"testcase":
						case = _gut_case_from_attributes(parser)
					"failure":
						capture = "failure"
						case["message"] = parser.get_named_attribute_value_safe("message")
					"skipped":
						capture = "skipped"
						case["message"] = parser.get_named_attribute_value_safe("message")
			XMLParser.NODE_TEXT, XMLParser.NODE_CDATA:
				if not capture.is_empty():
					# Godot's XMLParser delivers CDATA content through
					# get_node_name(); get_node_data() only works on NODE_TEXT
					# and logs an engine error for anything else.
					var chunk := parser.get_node_name() \
						if parser.get_node_type() == XMLParser.NODE_CDATA \
						else parser.get_node_data()
					case["detail"] = str(case.get("detail", "")) + chunk
			XMLParser.NODE_ELEMENT_END:
				match parser.get_node_name():
					"failure", "skipped":
						capture = ""
					"testcase":
						if not suite.is_empty() and not case.is_empty():
							(suite["cases"] as Array).append(case)
						case = {}
					"testsuite":
						if not suite.is_empty():
							suites.append(suite)
							totals["tests"] += int(suite["tests"])
							totals["failures"] += int(suite["failures"])
							totals["skipped"] += int(suite["skipped"])
						suite = {}
	if suites.is_empty():
		return {}
	totals["passing"] = int(totals["tests"]) - int(totals["failures"]) - int(totals["skipped"])
	return {"totals": totals, "suites": suites}


func _gut_case_from_attributes(parser: XMLParser) -> Dictionary:
	return {
		"name": parser.get_named_attribute_value_safe("name"),
		"status": parser.get_named_attribute_value_safe("status"),
		"time": parser.get_named_attribute_value_safe("time").to_float(),
	}


## options: "windowed" (bool) leaves --headless out, "env" ({name: value}) adds
## variables to the child's environment.
func _run_headless(params: Dictionary, target_args: Array, target: String, max_timeout_sec: float = _MAX_TIMEOUT_SEC, on_started: Callable = Callable(), options: Dictionary = {}) -> Dictionary:
	var godot_bin := OS.get_executable_path()
	if godot_bin.is_empty():
		return error_internal("Could not determine the Godot executable path")

	# Godot would show a message box on the screen and wait for a click.
	var problem := MainLoopCheck.problem(target_args)
	if not problem.is_empty():
		return error_invalid_params(problem)

	var project_dir := ProjectSettings.globalize_path("res://")
	var timeout_sec: float = clampf(
		optional_float(params, "timeout_sec", _DEFAULT_TIMEOUT_SEC), 1.0, maxf(max_timeout_sec, 1.0)
	)

	var godot_args: Array = ["--path", project_dir]
	if not options.get("windowed", false):
		godot_args.push_front("--headless")
	godot_args.append_array(target_args)

	var quit_after: int = optional_int(params, "quit_after_frames", 0)
	if quit_after > 0:
		godot_args.append("--quit-after")
		godot_args.append(str(quit_after))

	var is_windows := OS.get_name() == "Windows"

	# Extra arguments for the project itself, after the `--` separator.
	var extra: Array = params.get("args", [])
	if extra is Array and not extra.is_empty():
		godot_args.append("--")
		for a: Variant in extra:
			var arg := str(a)
			if is_windows:
				# A batch file is line-oriented: a newline ends the command and
				# whatever follows runs as the next batch command. And there is
				# no escape for " inside a quoted batch string.
				if arg.contains('"'):
					return error_invalid_params(
						"Argument %s contains a double quote, which a Windows batch runner cannot represent." % arg
					)
				if arg.contains("\n") or arg.contains("\r"):
					return error_invalid_params(
						"Argument %s contains a line break, which would terminate the Windows batch command line." % arg
					)
			godot_args.append(arg)

	# Validate EVERY argument, not only the caller's extra args: target args
	# built from tool parameters (scene paths, export output paths, preset
	# names) end up on the same batch command line, and one embedded quote or
	# line break there would let the rest of the value run as a shell command.
	if is_windows:
		for a: Variant in godot_args:
			var arg := str(a)
			if arg.contains('"'):
				return error_invalid_params(
					"Argument %s contains a double quote, which a Windows batch runner cannot represent." % arg
				)
			if arg.contains("\n") or arg.contains("\r"):
				return error_invalid_params(
					"Argument %s contains a line break, which would terminate the Windows batch command line." % arg
				)

	for old: int in _running.keys():
		if not OS.is_process_running(old):
			_running.erase(old)
	_run_counter += 1
	var prefix := "user://mcp_headless_%d_%d" % [OS.get_process_id(), _run_counter]
	var paths := RunPaths.new(prefix, is_windows)
	paths.cleanup()

	var shell := _shell_invocation(godot_bin, godot_args, paths, is_windows, options.get("env", {}))
	if shell.is_empty():
		# It may have written the runner before failing on the path check.
		paths.cleanup()
		return error_internal("Could not prepare the headless runner script under user://")

	var pid := OS.create_process(shell[0], shell[1])
	if pid <= 0:
		paths.cleanup()
		return error_internal("Failed to start headless Godot process")
	_running[pid] = paths
	if on_started.is_valid():
		on_started.call(pid)

	# Measure against the clock rather than counting poll ticks: a stalled
	# editor frame makes a tick longer than _POLL_INTERVAL_SEC, and an
	# accumulator would then let the child run well past timeout_sec.
	var started_msec := Time.get_ticks_msec()
	var elapsed := 0.0
	var timed_out := false
	var stalled := false
	var is_stalled: Callable = options.get("is_stalled", Callable())
	var kill_confirmed := true
	while OS.is_process_running(pid):
		await get_tree().create_timer(_POLL_INTERVAL_SEC).timeout
		elapsed = (Time.get_ticks_msec() - started_msec) / 1000.0
		stalled = is_stalled.is_valid() and is_stalled.call()
		if elapsed >= timeout_sec or stalled:
			# The child may have finished during the sleep above. Deciding from
			# the loop condition alone would report a successful run that
			# landed on the deadline as a timeout, and kill nothing.
			if not OS.is_process_running(pid):
				break
			timed_out = true
			_kill_process_tree(pid)
			kill_confirmed = await _await_process_exit(pid, _KILL_CONFIRM_SEC)
			break

	if kill_confirmed:
		_running.erase(pid)  # else it is ended with the plugin

	# A run that finished before the first poll never entered the loop, so take
	# the elapsed time here rather than leaving it at zero. On a timeout the
	# value is left as the deadline it hit, not the deadline plus the time
	# spent confirming the kill.
	if not timed_out:
		elapsed = (Time.get_ticks_msec() - started_msec) / 1000.0

	# Give the shell a moment to flush the redirect before reading it.
	await get_tree().create_timer(0.2).timeout

	var read: Variant = await _read_log(paths.log_path)
	var output: String = read if read != null else ""
	var script_errors := _count_script_errors(output)  # also in what is cut off below
	var lines := output.count("\n")
	var printed_nothing := output.strip_edges().is_empty()
	var truncated := false
	if output.length() > _MAX_OUTPUT_CHARS:
		output = output.substr(output.length() - _MAX_OUTPUT_CHARS)
		truncated = true

	var exit_code := -1
	var exit_text := _read_text(paths.exit_path).strip_edges()
	if exit_text.is_valid_int():
		exit_code = exit_text.to_int()

	paths.cleanup()

	var arg_strings := PackedStringArray()
	for a: Variant in godot_args:
		arg_strings.append(str(a))

	var payload := {
		"target": target,
		"command": "%s %s" % [godot_bin, " ".join(arg_strings)],
		"output": output,
		"exit_code": exit_code,
		"success": exit_code == 0 and not timed_out,
		"timed_out": timed_out,
		"duration_sec": snappedf(elapsed, 0.01),
	}
	if script_errors > 0:
		payload["script_errors"] = script_errors
	if stalled and timed_out:
		payload["stalled"] = true
	if truncated:
		payload["output_truncated"] = true
		payload["note"] = "Output exceeded %d characters; only the tail is returned." % _MAX_OUTPUT_CHARS
	if read == null:
		payload["output_not_read"] = true
		payload["note"] = "What it printed is not known: the file with its output could not be opened."
	if timed_out:
		payload["kill_confirmed"] = kill_confirmed
		var printed := "Partial output is included."
		if read == null:
			printed = "What it had printed is not known: the file with its output could not be opened."
		elif printed_nothing:
			printed = "It had printed nothing by then."
		if kill_confirmed:
			payload["message"] = "Process exceeded timeout_sec=%s and was killed. %s" % [str(timeout_sec), printed]
		else:
			# Say so rather than claiming a kill that did not demonstrably happen.
			payload["message"] = "Process exceeded timeout_sec=%s and a kill was issued, but it was still running %ss later. It may survive this call — check for a stray Godot process. %s" % [
				str(timeout_sec), str(_KILL_CONFIRM_SEC), printed
			]

		# Seen on Windows with a slow disk: 0.05 s for each line.
		if not stalled and lines >= maxi(100, int(timeout_sec * 5.0)):
			payload["many_lines"] = "It printed %d lines. Godot writes each one to the disk at once, and on a slow disk that can take most of the time: print less, or gather the text and print it once." % lines
			payload["message"] += " " + payload["many_lines"]

	return success(payload)


## Writes a runner script that redirects both streams to the log file and
## records the child's exit status in a second file, then returns the
## invocation for it.
##
## OS.create_process cannot capture output or an exit code on its own, and a
## pipe would deadlock a child that outprints the buffer before we read it.
## The command goes through a script file rather than an inline `-c` string
## because create_process re-quotes its arguments, which mangles a command line
## that already carries its own quoting — and paths with spaces are the norm on
## Windows and macOS.
func _shell_invocation(godot_bin: String, godot_args: Array, paths: RunPaths, is_windows: bool, env: Dictionary = {}) -> Array:
	var native_log := _to_native(ProjectSettings.globalize_path(paths.log_path), is_windows)
	var native_exit := _to_native(ProjectSettings.globalize_path(paths.exit_path), is_windows)

	var command := _quote_arg(_to_native(godot_bin, is_windows), is_windows)
	for a: Variant in godot_args:
		command += " " + _quote_arg(str(a), is_windows)

	# The child runs the same editor binary and shares user://, so it would
	# otherwise pass the OS.has_feature("editor") check and start the MCP IPC
	# autoloads — which then race the editor's own play session for the
	# mcp_* request files. This marker tells the services to stand down.
	var body := ""
	var extra_env := ""
	for key: String in env:
		if is_windows:
			extra_env += "set \"%s=%s\"\r\n" % [key, str(env[key]).replace("%", "%%")]
		else:
			extra_env += "%s=%s\nexport %s\n" % [key, _quote_arg(str(env[key]), false), key]
	if is_windows:
		# DisableDelayedExpansion matters when the machine has delayed expansion
		# on by default (a registry setting): a `!` in a path or argument would
		# otherwise be eaten or expanded.
		body = "@echo off\r\nchcp 65001 > nul\r\nsetlocal DisableDelayedExpansion\r\nset \"%s=1\"\r\n%s%s > %s 2>&1\r\necho %%errorlevel%% > %s\r\n" % [
			HEADLESS_CHILD_ENV, extra_env, command, _quote_arg(native_log, true), _quote_arg(native_exit, true)
		]
	else:
		body = "#!/bin/sh\n%s=1\nexport %s\n%s%s > %s 2>&1\necho $? > %s\n" % [
			HEADLESS_CHILD_ENV, HEADLESS_CHILD_ENV, extra_env,
			command, _quote_arg(native_log, false), _quote_arg(native_exit, false)
		]

	var file := FileAccess.open(paths.runner_path, FileAccess.WRITE)
	if file == null:
		return []
	file.store_string(body)
	file.close()

	var runner_native := _to_native(ProjectSettings.globalize_path(paths.runner_path), is_windows)
	if is_windows:
		# This path is parsed by cmd itself, where %VAR% is expanded regardless
		# of quoting and cannot be reliably escaped. Doubling only works inside
		# a batch file, not on cmd's own command line — so refuse rather than
		# run a command that means something else.
		if runner_native.contains("%"):
			push_error("[MCP] user:// path contains '%%', which cmd.exe would expand: %s" % runner_native)
			return []
		return ["cmd.exe", ["/c", runner_native]]
	return ["sh", [runner_native]]


## Quotes one argument for the generated runner script.
##
## Without this, a value containing $VAR, $(...), a backtick or a quote is
## expanded or executed by sh, and %VAR% is expanded by cmd — so ordinary
## caller-supplied arguments could be corrupted or run as shell syntax.
func _quote_arg(arg: String, is_windows: bool) -> String:
	if is_windows:
		# Batch neutralises % only by doubling it. A literal " cannot be
		# represented at all, which is why callers are rejected earlier.
		var escaped := arg.replace("%", "%%")
		# A run of backslashes immediately before the closing quote is read as
		# escapes by the callee's argv parser, so `C:\dir\` would swallow the
		# quote and merge with the next argument. Doubling them fixes it.
		var trailing := 0
		while trailing < escaped.length() and escaped[escaped.length() - 1 - trailing] == "\\":
			trailing += 1
		if trailing > 0:
			escaped += "\\".repeat(trailing)
		return '"%s"' % escaped
	# POSIX single quotes suppress every expansion; a literal ' is closed,
	# escaped and reopened.
	return "'%s'" % arg.replace("'", "'\\''")


## Waits for `pid` to disappear. Returns false if it is still running after
## `limit_sec`, so the caller can report an unconfirmed kill instead of
## asserting one that may not have happened.
func _await_process_exit(pid: int, limit_sec: float) -> bool:
	var waited := 0.0
	while OS.is_process_running(pid) and waited < limit_sec:
		await get_tree().create_timer(0.1).timeout
		waited += 0.1
	return not OS.is_process_running(pid)


## `pid` is the shell wrapper, not Godot itself. Killing only the shell orphans
## the Godot process, which then runs forever holding the log file open — so the
## whole tree has to go.
func _kill_process_tree(pid: int) -> void:
	var out: Array = []
	if OS.get_name() == "Windows":
		OS.execute("taskkill", ["/F", "/T", "/PID", str(pid)], out, true)
		return

	# pkill -P would only reach the shell's direct child. A test runner that
	# spawns its own helpers (a server, workers) would leave those running
	# after Godot exits, so walk the whole descendant tree depth-first.
	#
	# The script has to go through a FILE. Passing it inline to OS.execute does
	# not work: measured on Linux, every `$1`, `$c` and `$#` inside a `sh -c`
	# string arrives empty, so `pgrep -P ""` errors out and nothing is killed —
	# while the call still reports success. The pid is passed as an argv
	# element, which survives intact.
	var script_path := "user://mcp_kill_tree.sh"
	var file := FileAccess.open(script_path, FileAccess.WRITE)
	if file == null:
		push_error("[MCP] Could not write the kill helper; falling back to killing only the runner.")
		OS.kill(pid)
		return
	file.store_string(
		"#!/bin/sh\n"
		+ "kill_tree() {\n"
		+ "  for c in $(pgrep -P \"$1\" 2>/dev/null); do kill_tree \"$c\"; done\n"
		+ "  kill -9 \"$1\" 2>/dev/null\n"
		+ "}\n"
		+ "kill_tree \"$1\"\n"
	)
	file.close()

	OS.execute("sh", [ProjectSettings.globalize_path(script_path), str(pid)], out, true)
	OS.kill(pid)
	DirAccess.remove_absolute(ProjectSettings.globalize_path(script_path))


## Godot reports forward-slash paths everywhere; cmd.exe redirects want backslashes.
func _to_native(path: String, is_windows: bool) -> String:
	return path.replace("/", "\\") if is_windows else path


## What a process that has ended wrote to `path`, or null when the file cannot
## be opened.
##
## On Windows the editor cannot open a file that another process has open for
## writing (a game or a script run can), and a process that was just killed
## keeps its files a little longer, most of all when the disk is busy.
func _read_log(path: String) -> Variant:
	var since := Time.get_ticks_msec()
	while true:
		var file := FileAccess.open(path, FileAccess.READ)
		if file != null:
			return file.get_as_text()
		if not FileAccess.file_exists(path) or Time.get_ticks_msec() - since >= _LOG_WAIT_SEC * 1000.0:
			break
		await get_tree().create_timer(0.05).timeout
	return null


func _read_text(path: String) -> String:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return ""
	var text := file.get_as_text()
	file.close()
	return text
