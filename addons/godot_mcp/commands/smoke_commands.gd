@tool
extends "res://addons/godot_mcp/commands/repro_commands.gd"

## run_smoke_test: plays the whole game once without knowing it, and tells what
## breaks. mcp_smoke_session.gd is the part inside the game.
##
## The game runs in processes of its own, like a replay (repro_commands.gd):
## first some walks from the main scene, then every scene that they did not
## come across is opened alone. Each walk gets an empty user:// folder, so no
## save game of the developer is read or changed.

const SMOKE_ROOT := "res://.godot_mcp/smoke"
const MAX_WALKS := 6
const WALK_GAME_SEC := 90
const STALL_SEC := 20.0
const START_STALL_SEC := 45.0
const MAX_SCENES := 60
const MAX_SHOWN := 12

static var _smoke_counter := 0
static var _can_isolate := false  # the empty user:// folder was seen to work


func _init() -> void:
	# headless_commands.gd and repro_commands.gd number their temp files, too.
	_run_counter = 700000


func get_commands() -> Dictionary:
	return {"run_smoke_test": _run_smoke_test}


func _run_smoke_test(params: Dictionary) -> Dictionary:
	await leave_message_queue_flush()
	if _busy:
		return error_conflict("Another smoke test or repro command is still running")
	var main := optional_string(params, "scene", str(ProjectSettings.get_setting("application/run/main_scene", "")))
	if main.begins_with("uid://"):
		main = ResourceUID.get_id_path(ResourceUID.text_to_id(main))
	if main.is_empty():
		return error_invalid_params("The project has no main scene. Set one (set_project_setting application/run/main_scene), or pass scene: \"res://...\".")
	if not FileAccess.file_exists(main):
		return error_not_found("Scene '%s'" % main)
	var max_sec := clampf(optional_float(params, "max_sec", 30.0), 10.0, 600.0)
	var problem := MainLoopCheck.play_problem(self)
	if not problem.is_empty():
		return error(-32000, problem)
	_busy = true
	var result: Dictionary = await _smoke(params, main, max_sec)
	_busy = false
	return result


func _smoke(params: Dictionary, main: String, max_sec: float) -> Dictionary:
	var dir := SMOKE_ROOT.path_join("last")
	_remove_link(SMOKE_ROOT)
	_remove_tree(dir)
	if DirAccess.make_dir_recursive_absolute(dir) != OK:
		return error_internal("Cannot create %s" % dir)
	if not FileAccess.file_exists(SMOKE_ROOT.path_join(".gitignore")):
		write_file_atomic(SMOKE_ROOT.path_join(".gitignore"), "*\n")

	var headless: bool = optional_bool(params, "headless", false) or DisplayServer.get_name() == "headless"
	var all_scenes := _files_of(["tscn", "scn"])
	var only_walk: bool = not optional_bool(params, "all_scenes", true)
	var state := {
		"dir": dir, "max_sec": max_sec, "headless": headless, "main": main, "seed": optional_int(params, "seed", 1),
		"use_saves": optional_bool(params, "use_saves", false), "actions": _own_actions(),
		"counts": {}, "avoid": {}, "buttons": {}, "blocked": {}, "reached": {}, "uncovered": {}, "quits": [], "seen": {}, "alone": {}, "alone_errors": {}, "alone_told": [], "screens": {}, "leads": {}, "scripts": {}, "scripts_left": 0,
		"problems": {}, "suspects": {}, "pictures": [], "blank": {}, "shown_ok": {}, "game_sec": 0.0, "walks": 0, "notes": [],
	}
	var started := Time.get_ticks_msec()
	var left := func(share: float) -> float: return max_sec * share - (Time.get_ticks_msec() - started) / 1000.0
	if not state["use_saves"]:
		var refused := await _isolation_problem()
		if not refused.is_empty():
			return refused
	var walk_share := 1.0 if only_walk else 0.75
	while state["walks"] < MAX_WALKS and (state["walks"] == 0 or left.call(walk_share) > 5.0):
		state["walks"] += 1
		var run := await _one_run(state, {"wall_sec": maxf(left.call(walk_share), 5.0), "end_frame": int(WALK_GAME_SEC * FPS)}, main)
		if run.has("error"):
			return run["error"]
		if run["ended"] == "nothing" or run["ended"] == "end" and not _is_more_to_do(state):
			break
	if not only_walk:
		var rest := all_scenes.filter(func(s: String) -> bool: return not state["seen"].has(s) and s != main)
		var scripts := _scripts_to_load()
		if rest.size() > MAX_SCENES:
			state["notes"].append("Only the first %d of %d other scenes were opened." % [MAX_SCENES, rest.size()])
			rest = rest.slice(0, MAX_SCENES)
		var tries := 0
		while (tries == 0 or not rest.is_empty()) and tries < 4 and left.call(1.0) > 2.0:
			tries += 1
			var run := await _one_run(state, {"wall_sec": left.call(1.0), "end_frame": 0, "scenes": rest, "scripts": scripts, "alone": true}, "res://addons/godot_mcp/utils/empty_scene.tscn")
			if run.has("error"):
				return run["error"]
			scripts = scripts.filter(func(s: String) -> bool: return not state["scripts"].has(s))
			var before := rest.size()
			rest = rest.filter(func(s: String) -> bool: return not state["alone"].has(s))
			if run["ended"] == "end" or rest.size() == before:
				break
		state["scripts_left"] = scripts.size()
	return _report(state, main, all_scenes, (Time.get_ticks_msec() - started) / 1000.0)


## The game must not see the developer's saves. Its autoloads run before anything
## of this add-on does, so this is tried out with a project that has none.
func _isolation_problem() -> Dictionary:
	if _can_isolate:
		return {}
	var probe := SMOKE_ROOT.path_join("probe")
	var home := ProjectSettings.globalize_path(SMOKE_ROOT.path_join("home"))
	DirAccess.make_dir_recursive_absolute(probe)
	DirAccess.make_dir_recursive_absolute(home)
	write_file_atomic(probe.path_join("project.godot"), "config_version=5\n\n[application]\n\nconfig/name=\"Probe\"\n")
	var result: Dictionary = await _run_headless({"timeout_sec": 30.0},
		["--path", ProjectSettings.globalize_path(probe), "--script", ProjectSettings.globalize_path("res://addons/godot_mcp/utils/user_dir_probe.gd")],
		"user:// probe", 30.0, Callable(), {"env": _home_env(home)})
	_remove_tree(probe)
	if result.has("error"):
		return result
	var output := str(result["result"]["output"])
	var dir := output.get_slice("[mcp user dir] ", 1).get_slice("\n", 0).strip_edges() if output.contains("[mcp user dir] ") else ""
	_can_isolate = _is_below(dir, home)
	if _can_isolate:
		return {}
	return error(-32000, "Nothing was tested: on this system the game cannot be kept away from its real user:// folder. Pass use_saves: true to let it read and write its saves there.", {"user_dir": dir, "output": output.right(600)})


func _is_below(dir: String, parent: String) -> bool:
	return not dir.is_empty() and dir.simplify_path().to_lower().begins_with(parent.simplify_path().to_lower())


func _home_env(home: String) -> Dictionary:
	match OS.get_name():
		"Windows": return {"APPDATA": home.replace("/", "\\")}
		"macOS": return {"HOME": home}
	return {"XDG_DATA_HOME": home}


## A button that was seen but never pressed is reached in another walk.
func _is_more_to_do(state: Dictionary) -> bool:
	for key: String in state["reached"]:
		if not state["avoid"].has(key) and int(state["counts"].get(key, 0)) == 0:
			return true
	return state["walks"] < 2


func _one_run(state: Dictionary, more: Dictionary, scene: String) -> Dictionary:
	_smoke_counter += 1
	var dir: String = state["dir"]
	var number := _smoke_counter
	var out := dir.path_join("run%d.jsonl" % number)
	var shots := dir.path_join("run%d" % number)
	var home := SMOKE_ROOT.path_join("home")
	_empty_home(home)
	DirAccess.make_dir_recursive_absolute(shots)
	DirAccess.make_dir_recursive_absolute(home)
	var home_path := ProjectSettings.globalize_path(home)
	var request := {
		"mode": "smoke",
		"out": ProjectSettings.globalize_path(out),
		"shot_dir": ProjectSettings.globalize_path(shots),
		"seed": int(state["seed"]) * 100 + int(state["walks"]),
		"counts": state["counts"], "avoid": state["avoid"].keys(), "screens": state["screens"].keys(), "leads": state["leads"].keys(), "actions": state["actions"],
		"home": "" if state["use_saves"] else home_path,
		"expires_unix": Time.get_unix_time_from_system() + 120.0,
	}
	request.merge(more, true)
	var request_path := ProjectSettings.globalize_path("user://mcp_repro_replay_smoke_%d_%d.json" % [OS.get_process_id(), number])
	if write_file_atomic(request_path, JSON.stringify(request)) != OK:
		return {"error": error_internal("Cannot write %s" % request_path)}
	var env := {"GODOT_MCP_REPRO": request_path}
	if not state["use_saves"]:
		env.merge(_home_env(home_path))
	var args: Array = ["--fixed-fps", str(int(FPS)), scene]
	args.append_array(_split_arguments(str(ProjectSettings.get_setting("editor/run/main_run_args", ""))))

	# A game that hangs writes nothing any more.
	var watch := {"size": -1, "since": Time.get_ticks_msec()}
	var is_stalled := func() -> bool:
		var file := FileAccess.open(out, FileAccess.READ)
		var size := file.get_length() if file != null else 0
		if size != watch["size"]:
			watch["size"] = size
			watch["since"] = Time.get_ticks_msec()
		return Time.get_ticks_msec() - int(watch["since"]) > (STALL_SEC if size > 1500 else START_STALL_SEC) * 1000.0
	var limit := float(request["wall_sec"]) + 60.0
	var result: Dictionary = await _run_headless({"timeout_sec": limit}, args, scene, _MAX_TIMEOUT_SEC, Callable(),
		{"windowed": not state["headless"], "env": env, "is_stalled": is_stalled})
	DirAccess.remove_absolute(request_path)
	_empty_home(home)
	if result.has("error"):
		return {"error": result}
	return _read_run(state, out, shots, result["result"], request)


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


func _read_run(state: Dictionary, path: String, shots: String, payload: Dictionary, request: Dictionary) -> Dictionary:
	var alone: bool = request.get("alone", false)
	var acts: Array = []
	var last := 0
	var ended := ""
	var started := false
	var errors_captured := true
	var now_alone := ""
	var user_dir := ""
	var file := FileAccess.open(path, FileAccess.READ)
	while file != null and not file.eof_reached():
		var json := JSON.new()
		if json.parse(file.get_line()) != OK or not json.data is Dictionary:
			continue
		var e: Dictionary = json.data
		var f := int(e.get("f", 0))
		last = maxi(last, f)
		match str(e.get("k", "")):
			"start": started = true
			"user": user_dir = str(e["dir"])
			"end":
				ended = str(e["reason"])
				errors_captured = bool(e.get("errors_captured", true))
			"seen": if not alone: state["seen"][e["scene"]] = true
			"alone":
				now_alone = str(e["scene"])
				state["alone"][now_alone] = true
			"script": state["scripts"][e["path"]] = true
			"broken": _add(state["problems"], {"kind": "scene_does_not_open", "message": "%s: %s" % [e["scene"], e["error"]], "scene": e["scene"]}, f, acts)
			"button": state["buttons"][e["key"]] = {"text": e["text"], "path": e["path"], "dead": e["dead"]}
			"leads": state["leads"][e["key"]] = true
			"screen": state["screens"][e["key"]] = true
			"reached": state["reached"][e["key"]] = true
			"uncovered": state["uncovered"][e["key"]] = true
			"blocked": state["blocked"][e["key"]] = e
			"act":
				acts.append(e)
				state["counts"][e["key"]] = int(state["counts"].get(e["key"], 0)) + 1
				if e.get("with") is String and not str(e["with"]).is_empty():
					state["counts"]["action::" + str(e["with"])] = int(state["counts"].get("action::" + str(e["with"]), 0)) + 1
			"suspect":
				if e["kind"] == "stuck" and not str(e["cause"]).is_empty():
					state["avoid"][str(e["cause"])] = true
				_add(state["suspects"], e, f, acts)
			"picture" when str(e["scene"]).begins_with("res://addons/godot_mcp/"): pass
			"picture":
				var picture := {"file": shots.path_join(str(e["file"])), "scene": e["scene"], "f": f, "screen": e["screen"]}
				state["pictures"].append(picture)
				if e["screen"]:
					(state["blank"] if e["blank"] else state["shown_ok"])[e["scene"]] = picture["file"]
				for list: String in ["problems", "suspects"]:
					for one: Dictionary in state[list].values():
						if not alone and one.get("run") == path and int(one["f"]) == f and not one.has("picture"):
							one["picture"] = picture["file"]
			"err": _add_error(state, e, 0 if alone else f, acts, now_alone, path)
	for list: String in ["problems", "suspects"]:
		for one: Dictionary in state[list].values():
			if not one.has("run"):
				one["run"] = path
	if not started:
		if not user_dir.is_empty() and not str(request["home"]).is_empty() and not _is_below(user_dir, str(request["home"])):
			return {"error": error(-32000, "Nothing was tested: on this system the game cannot be kept away from its real user:// folder (%s). Pass use_saves: true to let it read and write its saves there." % user_dir)}
		return {"error": error(-32000, "The game did not start", {"exit_code": payload["exit_code"], "output": str(payload["output"]).right(2500)})}
	state["game_sec"] += _sec(last)
	# What was printed before the error log was there, and everything in Godot 4.4.
	var printed := 0
	var in_scene := ""
	var at := RegEx.create_from_string("\\((res://[^:]+):(\\d+)\\)")
	var lines := without_colours(str(payload["output"])).split("\n")
	for i in lines.size():
		var line := lines[i].strip_edges()
		if line == "[mcp smoke] act":
			printed += 1
		elif line.begins_with("[mcp smoke] alone "):
			in_scene = line.trim_prefix("[mcp smoke] alone ")
		var is_script := line.begins_with("SCRIPT ERROR: ")
		if not is_script and not (line.begins_with("ERROR: ") and line.contains("res://")):
			continue
		var e := {"type": "script" if is_script else "error", "message": line.get_slice("ERROR: ", 1)}
		var m := at.search(lines[i + 1]) if is_script and i + 1 < lines.size() else null
		if m != null:
			e["file"] = m.get_string(1)
			e["line"] = int(m.get_string(2))
		if not _is_known(state, str(e["message"]), "%s:%d" % [e["file"], e["line"]] if e.has("file") else "", "" if errors_captured else in_scene):
			_add_error(state, e, 0, acts.slice(0, printed), in_scene, path)
	if ended.is_empty():
		var hangs: bool = payload.get("stalled", false) or payload["timed_out"]
		var what := {"kind": "freeze" if hangs else "crash", "message": "The game did not react any more for %d s: a loop that does not end, or loading that takes very long." % int(STALL_SEC) if hangs else "The game process ended by itself (exit code %s)." % payload["exit_code"], "run": path}
		if not alone:
			what["scene"] = state["main"]
		else:
			what["scene"] = now_alone
		if not hangs:
			what["output"] = "\n".join(Array(lines).filter(func(line: String) -> bool: return not line.begins_with("[mcp smoke]"))).strip_edges().right(600)
		_add(state["problems"], what, last, acts)
	elif payload.get("stalled", false) or payload["timed_out"] or str(payload["output"]).contains("crashed with signal") or int(payload["exit_code"]) < -1 or int(payload["exit_code"]) in [132, 134, 135, 136, 139]:
		var hangs: bool = payload.get("stalled", false) or payload["timed_out"]
		_add(state["suspects"], {"kind": "freeze_at_the_end" if hangs else "crash_at_the_end", "message": "The game did not end when it was closed, and was stopped." if hangs else "The game crashed while it was closed.", "scene": now_alone if alone else state["main"], "run": path}, last, acts)
	if ended == "stuck":
		return {"ended": ended}
	if ended != "end" and not acts.is_empty():
		var end_act: Dictionary = acts[-1]
		state["avoid"][end_act.get("stops", end_act["key"])] = true
		if ended.is_empty() and end_act["what"] == "action":
			state["avoid"][end_act["key"]] = true
			state["avoid"]["action::" + str(end_act["with"])] = true
		if ended == "quit":
			state["quits"].append(end_act["text"])
	elif ended != "end" and acts.is_empty() and not alone:
		return {"ended": "nothing"}
	return {"ended": ended}


## `alone`: only what this scene, opened alone, has told. Empty: any scene.
func _is_known(state: Dictionary, message: String, at: String, alone: String) -> bool:
	for list: Array in [state["problems"].values(), state["suspects"].values(), state["alone_told"]]:
		for one: Dictionary in list:
			if not at.is_empty() and one.has("at") and one["at"] != at:
				continue
			if not alone.is_empty() and is_same(list, state["alone_told"]) and one["scene"] != alone:
				continue
			if str(one.get("message", "")).contains(message) or message.contains(str(one.get("message", "?"))):
				return true
	return false


func _add_error(state: Dictionary, e: Dictionary, f: int, acts: Array, alone: String, run: String) -> void:
	var kind := str(e.get("type", "error"))
	var message := str(e.get("message", ""))
	var file := str(e.get("file", ""))
	var stack: Array = e["stack"] if e.get("stack") is Array else []
	var own := func(line: Variant) -> bool: return str(line).begins_with("res://addons/godot_mcp/")
	# An error in the add-on itself says nothing about the game. But the add-on
	# presses the buttons and opens the scenes, so it is in the stack of others.
	if own.call(file) or kind == "script" and not stack.is_empty() and own.call(stack[0]):
		return
	stack = stack.filter(func(line: Variant) -> bool: return not own.call(line))
	# Messages of the engine that nothing in the project caused.
	if kind == "error" and stack.is_empty() and not message.contains("res://"):
		return
	var at := "%s:%d" % [file, int(e.get("line", 0))] if file.begins_with("res://") else ""
	if at.is_empty() and not stack.is_empty():
		at = str(stack[0]).get_slice(" in ", 0)
	var one := {"kind": {"script": "script_error", "shader": "shader_error"}.get(kind, "error"), "message": message, "run": run}
	if not at.is_empty():
		one["at"] = at
	if stack.size() > 1:
		one["called_from"] = stack.slice(1, 4)
	if not alone.is_empty():
		one["scene"] = alone
		# Many scenes need the one they belong to. What cannot be loaded is wrong anyway.
		var loads := ["Parse Error", "Compile Error", "Failed to load", "Cannot open file", "Failed loading", "File not found", "No loader found", "non-existent resource"].any(func(s: String) -> bool: return message.contains(s))
		if not loads:
			# One for every scene, though many may share the script.
			state["alone_told"].append(one)
			if not state["alone_errors"].has(alone):
				one["f"] = maxi(f, 0)
				state["alone_errors"][alone] = one
			return
	_add(state["problems"], one, f, acts)


## The same problem once, with the first time it happened.
func _add(list: Dictionary, one: Dictionary, f: int, acts: Array) -> void:
	# The compiler often says the same thing about a line in two ways.
	var key: String = "parse|%s" % one["at"] if one.has("at") and str(one.get("message", "")).begins_with("Parse Error") else "%s|%s|%s|%s" % [one["kind"], one.get("message", ""), one.get("at", ""), one.get("source", one.get("scene", "") if not one.has("at") else "")]
	if list.has(key):
		return
	one["f"] = maxi(f, 0)
	if not acts.is_empty():
		one["after"] = acts.slice(-3).map(func(a: Dictionary) -> String: return _act_text(a))
	one.erase("k")
	list[key] = one


func _act_text(a: Dictionary) -> String:
	match str(a["what"]):
		"press": return "%.1fs pressed '%s'" % [_sec(a["f"]), a["text"]]
		"type": return "%.1fs typed '%s'" % [_sec(a["f"]), a["text"]]
	return "%.1fs held %s%s" % [_sec(a["f"]), a["text"], "" if str(a.get("with", "")).is_empty() else ", tapped %s" % a["with"]]


# ── The report ───────────────────────────────────────────────────────────────

func _report(state: Dictionary, main: String, all_scenes: Array, took: float) -> Dictionary:
	var buttons: Dictionary = state["buttons"]
	for key: String in buttons:
		if buttons[key]["dead"]:
			_add(state["suspects"], {"kind": "button_does_nothing", "message": "Nothing is connected to the button '%s' (%s) and it has no script." % [buttons[key]["text"], buttons[key]["path"]]}, 0, [])
	var pressed: Array = []
	var not_pressed: Array = []
	for key: String in buttons:
		if int(state["counts"].get(key, 0)) > 0:
			pressed.append(buttons[key]["text"])
			continue
		not_pressed.append(buttons[key]["text"])
		if state["blocked"].has(key) and not state["reached"].has(key) and not state["uncovered"].has(key) and not state["blocked"][key]["scrolls"]:
			_add(state["suspects"], {"kind": "button_cannot_be_pressed", "message": "The button '%s' (%s) was shown, but no click could reach it: it %s." % [buttons[key]["text"], buttons[key]["path"], state["blocked"][key]["why"]]}, 0, [])
	for scene: String in state["blank"]:
		if not state["shown_ok"].has(scene):
			_add(state["suspects"], {"kind": "blank_screen", "message": "The picture of %s has only one colour." % scene, "picture": state["blank"][scene]}, 0, [])

	_drop_followers(state["problems"])
	var before := _last_keys()
	var problems := _shown(state["problems"], before)
	var suspects := _shown(state["suspects"], before)
	var now := {}
	for list: String in ["problems", "suspects"]:
		for key: String in state[list]:
			now[key] = _title(state[list][key])
	# The next walk is another one, so this says nothing about whether they are repaired.
	var unseen: Array = []
	if before.get("main") == main:
		for key: String in before["keys"]:
			if not now.has(key):
				unseen.append(before["keys"][key])
	write_file_atomic(SMOKE_ROOT.path_join("last.json"), JSON.stringify({"main": main, "keys": now}, "\t"))

	var used := 0
	var never: Array = []
	var without_key: Array = []
	for action: String in state["actions"]:
		if int(state["counts"].get("action::" + action, 0)) > 0:
			used += 1
		else:
			never.append(action)
		if not action.begins_with("ui_") and _has_no_event(action):
			without_key.append(action)
	var opened := all_scenes.filter(func(s: String) -> bool: return state["seen"].has(s) or state["alone"].has(s))
	var missed := all_scenes.filter(func(s: String) -> bool: return not s in opened)

	var ok := (state["problems"] as Dictionary).is_empty()
	var verdict := "No errors seen." if ok else "%d problem(s)." % state["problems"].size()
	if not state["suspects"].is_empty():
		verdict += " %d thing(s) to look at." % state["suspects"].size()
	var out := {
		"ok": ok,
		"summary": "%s Played %d s of the game in %d run(s), %d s of real time: %d of %d buttons pressed, %d of %d actions used, %d of %d scenes opened." % [
			verdict, roundi(state["game_sec"]), state["walks"], roundi(took), pressed.size(), buttons.size(), used, state["actions"].size(), opened.size(), all_scenes.size()],
	}
	if not problems.is_empty():
		out["problems"] = problems
	if not suspects.is_empty():
		out["look_at"] = suspects
	if state["problems"].size() + state["suspects"].size() > problems.size() + suspects.size():
		state["notes"].append("Only the first %d of each list are shown." % MAX_SHOWN)
	if not unseen.is_empty():
		out["not_seen_this_time"] = unseen.slice(0, MAX_SHOWN)
	if not state["alone_errors"].is_empty():
		var first := {"about": "The first error of scenes that playing did not get to, each opened without the rest of the game. Normal for a part that needs its parent; a fault if it is a whole level."}
		for scene: String in state["alone_errors"].keys().slice(0, MAX_SHOWN):
			var one: Dictionary = state["alone_errors"][scene]
			first[scene] = str(one["message"]) if not one.has("at") else "%s, at %s" % [str(one["message"]).trim_suffix("."), one["at"]]
		if state["alone_errors"].size() > MAX_SHOWN:
			first["not_shown"] = "%d more scenes" % (state["alone_errors"].size() - MAX_SHOWN)
		out["errors_when_opened_alone"] = first
	if not state["quits"].is_empty():
		out["closed_the_game"] = state["quits"]
	var untested := {"never": "Only errors, crashes and dead ends are looked for. No message does not mean that the game is right: wrong rules, numbers, words and sounds, a level that cannot be won, collisions that let things through, lost saves, and errors that need skill, a certain order or more than 90 seconds of play are not found."}
	if not not_pressed.is_empty():
		var times := {}
		for text: String in not_pressed:
			times[text] = int(times.get(text, 0)) + 1
		untested["buttons"] = times.keys().slice(0, 20).map(func(text: String) -> String: return text if times[text] == 1 else "%s (%d times)" % [text, times[text]])
	if not never.is_empty():
		untested["actions"] = never.slice(0, 20)
	if not missed.is_empty():
		untested["scenes"] = missed.slice(0, 20)
	if int(state["scripts_left"]) > 0:
		untested["scripts"] = "%d scripts were not loaded" % int(state["scripts_left"])
	if not missed.is_empty() or int(state["scripts_left"]) > 0:
		if took >= state["max_sec"] - 2.0:
			state["notes"].append("The time was up. A larger max_sec gets further.")
	out["not_tested"] = untested
	if not without_key.is_empty():
		state["notes"].append("Input actions without a key or button: %s" % ", ".join(PackedStringArray(without_key)))
	var unsaved := _unsaved()
	if not unsaved.is_empty():
		state["notes"].append("Not saved in the editor, so not part of this test: %s" % ", ".join(PackedStringArray(unsaved)))
	if _csharp_is_stale():
		state["notes"].append("C# sources are newer than the built assembly. Run build_csharp first.")
	if state["headless"]:
		state["notes"].append("Without a window there are no pictures.")
	if not state["notes"].is_empty():
		out["notes"] = state["notes"]
	_add_sheet(out, state)
	return success(out)


## One missing or broken file gives a row of errors. The one that says why stays.
func _drop_followers(problems: Dictionary) -> void:
	const FOLLOWERS := ["Failed loading resource", "Failed to load script", "Attempt to open script", "Cannot open file", "Error loading resource"]
	var is_follower := func(one: Dictionary) -> bool: return FOLLOWERS.any(func(s: String) -> bool: return str(one["message"]).begins_with(s)) if one.has("message") else false
	var regex := RegEx.create_from_string("res://[^'\":]+\\.\\w+")
	for key: String in problems.keys():
		if not is_follower.call(problems[key]):
			continue
		var found := regex.search(str(problems[key]["message"]))
		if found == null:
			continue
		for other: String in problems:
			var one: Dictionary = problems[other]
			if not is_follower.call(one) and (str(one.get("message", "")).contains(found.get_string()) or str(one.get("at", "")).begins_with(found.get_string() + ":")):
				problems.erase(key)
				break


func _title(one: Dictionary) -> String:
	return "%s: %s" % [one["kind"], str(one.get("message", one.get("node", one.get("scene", "")))).left(160)]


func _shown(list: Dictionary, before: Dictionary) -> Array:
	var out: Array = []
	for key: String in list:
		if out.size() == MAX_SHOWN:
			break
		var one: Dictionary = (list[key] as Dictionary).duplicate()
		match str(one["kind"]):
			"falls":
				one["message"] = "%s falls and falls: %s further down after %d s, nothing stops or removes it." % [one["node"], "%d px" % int(one["distance"]) if int(one["distance"]) >= 3000 else "%d m" % int(one["distance"]), int(one["sec"])]
			"stuck":
				var cause := str(one["cause"])
				one["message"] = "The game is paused%s, shows no button that can be pressed, and no input action ends the pause. A node that ends it needs process_mode Always or When Paused." % ("" if cause.is_empty() else " after '%s'" % cause.get_slice("::", 1))
		if int(one["f"]) > 0:
			one["at_sec"] = _sec(one["f"])
		if before.has("keys") and not before["keys"].has(key):
			one["new"] = true
		for unneeded in ["f", "run", "node", "distance", "sec", "since", "source", "cause"]:
			one.erase(unneeded)
		if str(one.get("scene", "x")).is_empty():
			one.erase("scene")
		out.append(one)
	return out


func _last_keys() -> Dictionary:
	var path := SMOKE_ROOT.path_join("last.json")
	var parsed: Variant = JSON.parse_string(_read_text(path)) if FileAccess.file_exists(path) else null
	if not parsed is Dictionary or not parsed.get("keys") is Dictionary:
		return {}
	return parsed


## One picture with up to six screens: problems first, then what was seen.
func _add_sheet(out: Dictionary, state: Dictionary) -> void:
	var chosen: Array = []
	for list: String in ["problems", "suspects"]:
		for one: Dictionary in state[list].values():
			if one.has("picture") and chosen.size() < 3 and not chosen.any(func(c: Array) -> bool: return c[0] == one["picture"]):
				chosen.append([one["picture"], _title(one).left(70)])
	# Screens with other buttons first, then how the walks ended.
	for picture: Dictionary in state["pictures"].filter(func(p: Dictionary) -> bool: return p["screen"]) + state["pictures"].filter(func(p: Dictionary) -> bool: return not p["screen"]):
		if chosen.size() < 6 and not chosen.any(func(c: Array) -> bool: return c[0] == picture["file"]):
			chosen.append([picture["file"], "%s at %.1f s" % [picture["scene"], _sec(picture["f"])]])
	var images: Array[Image] = []
	var words: PackedStringArray = []
	for one: Array in chosen:
		var image := Image.load_from_file(one[0])
		if image != null and not image.is_empty():
			images.append(image)
			words.append("%d: %s" % [images.size(), one[1]])
	if images.is_empty():
		return
	var columns := mini(images.size(), 2 if images.size() in [2, 4] else 3)
	var width := 960 / columns
	var height := 0
	for image in images:
		image.convert(Image.FORMAT_RGB8)
		var h := maxi(1, roundi(float(image.get_height()) * width / image.get_width()))
		if h > width * 1.5:
			image.resize(maxi(1, roundi(image.get_width() * width * 1.5 / image.get_height())), roundi(width * 1.5), Image.INTERPOLATE_LANCZOS)
		else:
			image.resize(width, h, Image.INTERPOLATE_LANCZOS)
		height = maxi(height, image.get_height())
	var rows := ceili(images.size() / float(columns))
	var sheet := Image.create_empty(columns * width, rows * height, false, Image.FORMAT_RGB8)
	for i in images.size():
		sheet.blit_rect(images[i], Rect2i(Vector2i.ZERO, images[i].get_size()), Vector2i(i % columns * width, i / columns * height))
	out["image_shows"] = words
	out["pictures"] = ProjectSettings.globalize_path(state["dir"])
	out["image_base64"] = Marshalls.raw_to_base64(sheet.save_png_to_buffer())


# ── The project ──────────────────────────────────────────────────────────────

func _files_of(extensions: Array) -> Array:
	var found: Array = []
	var folders: Array = ["res://"]
	while not folders.is_empty():
		var folder: String = folders.pop_front()
		var dir := DirAccess.open(folder)
		if dir == null or FileAccess.file_exists(folder.path_join(".gdignore")):
			continue
		for name in dir.get_files():
			if name.get_extension().to_lower() in extensions and not name.begins_with("."):
				found.append(folder.path_join(name))
		for name in dir.get_directories():
			if not name.begins_with(".") and folder.path_join(name) != "res://addons":
				folders.append(folder.path_join(name))
	return found


## Scripts that a game can load; tools of the editor cannot always.
func _scripts_to_load() -> Array:
	return _files_of(["gd"]).filter(func(path: String) -> bool:
		var text := FileAccess.get_file_as_string(path)
		return not text.contains("extends Editor") and not text.contains("extends SceneTree") and not text.contains("extends GutTest"))


## The project's own actions, or the keys that every game has.
func _own_actions() -> Array:
	var own: Array = []
	for property in ProjectSettings.get_property_list():
		var name: String = property["name"]
		if name.begins_with("input/") and not name.begins_with("input/ui_"):
			own.append(name.trim_prefix("input/"))
	if own.is_empty():
		return ["ui_left", "ui_right", "ui_up", "ui_down", "ui_accept", "ui_cancel"]
	for action in ["ui_accept", "ui_cancel"]:
		if not action in own:
			own.append(action)
	return own


func _has_no_event(action: String) -> bool:
	var setting: Variant = ProjectSettings.get_setting("input/" + action, {})
	return setting is Dictionary and (setting.get("events", []) as Array).is_empty()
