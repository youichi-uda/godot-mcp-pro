## One recorded or replayed play session (repro_record / repro_replay).
##
## Created by the MCPGameInspector autoload before the main scene loads, so a
## recording covers the game from its first frame. Everything is stamped with
## the engine's process frame number, never with the wall clock: the game runs
## with --fixed-fps, where each frame advances the game by exactly 1/60 s, so
## the same input on the same frame gives the same game.
##
## What a replay cannot repeat, because the engine does not control it:
## randomize() or RandomNumberGenerator.randomize() in the game, threads, the
## network, the system clock, and files the game finds in user://.
extends Node

const Pictures := preload("res://addons/godot_mcp/utils/pictures.gd")
const FPS := 60
## A recording is stopped here (10 minutes of game time).
const MAX_FRAMES := FPS * 600
const SAMPLE_EVERY := 15
const FLUSH_EVERY := 30
const MAX_TRACKED := 64
const MAX_ERRORS := 50
const MAX_GAP := 6  # frames a check may be unreadable, e.g. during a scene change
const FINISH_PATH := "user://mcp_repro_finish"
## InputEvent properties that only describe where the event came from.
const SKIP_PROPERTIES := ["resource_local_to_scene", "resource_path", "resource_name", "resource_scene_unique_id", "script", "window_id"]

var request := {}
var replaying := false

## Lines not yet in the session file. The file is only open while they are
## appended: on Windows the editor could not read it otherwise.
var _out_path := ""
var _buffer := PackedStringArray()
var _inspector: Node
var _checks: Array = []
var _tracked := {}  # instance id -> path, in the order the nodes appeared
var _watch: Array = []
var _last_sample := {}
## Events injected by MCP or by the replay. The references are kept for a few
## frames so an instance id cannot be reused while it is still looked up.
var _known_events := {}
var _older_events := {}
var _in_process := false
var _late_frame := -1
var _uneven_frames := 0
var _ended := false
var _started_usec := 0
var _errors: Array = []
var _error_mutex := Mutex.new()
var _logger: Object
var _last_view := Transform2D()
var _last_window := Vector2i.ZERO

# Replay only
var _by_frame := {}  # frame -> entries to inject
var _sizes := {}  # frame -> window size from there on
var _expected := {}  # frame -> changed samples of the recording
var _expected_now := {}
var _divergence := {}
var _foreign := {"keys": 0, "buttons": 0, "motion": 0}
var _end_frame := 0
var _shot_frames := {}
var _shots: Array = []
var _pending_shot := -1
var _quit_at := -1


class Edge extends Node:
	## The first and the last node of every frame.
	var session: Node
	var last := false

	func _process(delta: float) -> void:
		if last:
			session._frame_end()
		else:
			session._frame_start(delta)


func setup(inspector: Node, req: Dictionary) -> bool:
	_inspector = inspector
	request = req
	replaying = str(req.get("mode", "")) == "replay"
	name = "MCPReproSession"
	process_mode = Node.PROCESS_MODE_ALWAYS
	_out_path = str(req.get("out", ""))
	if FileAccess.open(_out_path, FileAccess.WRITE) == null:
		push_error("[MCP] Cannot write the session file: %s" % _out_path)
		return false
	for c: Variant in req.get("checks", []):
		if c is Dictionary:
			_checks.append(_prepare_check(c))
			_checks[-1]["_index"] = _checks.size() - 1
	for w: Variant in req.get("watch", []):
		if w is Dictionary:
			_watch.append(w)
	if replaying and not _load_recording(str(req.get("events", ""))):
		return false
	return true


func _enter_tree() -> void:
	# Same start of the global random numbers in the recording and each replay.
	seed(int(request.get("seed", 0)))
	get_tree().node_added.connect(_on_node_added)
	_add_logger()
	for is_last: bool in [false, true]:
		var edge := Edge.new()
		edge.session = self
		edge.last = is_last
		edge.name = "Last" if is_last else "First"
		edge.process_mode = Node.PROCESS_MODE_ALWAYS
		edge.process_priority = 2147483000 if is_last else -2147483000
		add_child(edge)


func _ready() -> void:
	var window := get_tree().root
	window.window_input.connect(_on_window_input)
	_started_usec = Time.get_ticks_usec()
	_match_window()
	if replaying:
		RenderingServer.frame_post_draw.connect(_on_frame_drawn)
		if float(request.get("speed", 0.0)) <= 0.0 and not _is_headless():
			DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
			AudioServer.set_bus_mute(0, true)
	elif FileAccess.file_exists(FINISH_PATH):
		DirAccess.remove_absolute(FINISH_PATH)
	_last_view = window.get_final_transform()
	_last_window = window.size
	_write({
		"k": "start",
		"godot": Engine.get_version_info().get("string", ""),
		"os": OS.get_name(),
		"renderer": RenderingServer.get_current_rendering_method() if RenderingServer.has_method("get_current_rendering_method") else "",
		"headless": _is_headless(),
		"physics_tps": Engine.physics_ticks_per_second,
		"window": [window.size.x, window.size.y],
		"view": _pack_transform(_last_view),
		"user_files": _user_files(),
	})
	_flush_file()
	if replaying:
		_inject_before(0)


func _is_headless() -> bool:
	return DisplayServer.get_name() == "headless"


func _write(entry: Dictionary) -> void:
	_buffer.append(JSON.stringify(entry, "", false, true))


func _flush_file() -> void:
	if _buffer.is_empty():
		return
	var file := FileAccess.open(_out_path, FileAccess.READ_WRITE)
	if file == null:
		return  # somebody reads it right now: the next flush writes it
	file.seek_end()
	file.store_string("\n".join(_buffer) + "\n")
	_buffer.clear()


# ── Frame clock ──────────────────────────────────────────────────────────────

func _frame_start(delta: float) -> void:
	_in_process = true
	var f := Engine.get_process_frames()
	if not replaying and not _ended:
		_note_view(f)
	# With --fixed-fps every frame is exactly 1/60 s of game time.
	if Engine.time_scale > 0.0 and absf(delta / Engine.time_scale - 1.0 / FPS) > 0.00001:
		_uneven_frames += 1
	if replaying:
		for entry: Dictionary in _by_frame.get(f, []):
			if str(entry.get("at", "")) == "in":
				_inject(entry)


## The window can change its size while recording: a person drags it, or the
## game starts inside the editor's Game tab and is fitted to it.
func _note_view(f: int) -> void:
	var window := get_tree().root
	var view := window.get_final_transform()
	if view == _last_view and window.size == _last_window:
		return
	_last_view = view
	_last_window = window.size
	_write({"k": "view", "f": f, "view": _pack_transform(view), "window": [window.size.x, window.size.y]})


func _frame_end() -> void:
	_in_process = false
	var f := Engine.get_process_frames()
	_late_frame = f
	if _ended:
		_flush_file()
		if _quit_at >= 0 and (f >= _quit_at or _pending_shot < 0):
			get_tree().quit(0)
		return
	_evaluate_checks(f)
	_collect_errors(f)
	if f % SAMPLE_EVERY == 0:
		_sample(f)
	if f % FLUSH_EVERY == 0:
		_write({"k": "tick", "f": f})
		_flush_file()
		_forget_old_events(f)
	if replaying:
		if _shot_frames.has(f):
			_request_shot(f)
		if f >= _end_frame:
			_end("end")
		else:
			_inject_before(f + 1)
	else:
		if f % 10 == 0 and FileAccess.file_exists(FINISH_PATH):
			DirAccess.remove_absolute(FINISH_PATH)
			_end("finished")
		elif f >= MAX_FRAMES:
			_end("limit")
	_pace(f)


## --fixed-fps turns the engine's own timing off, so a recording would run as
## fast as the machine can draw. Hold it at real time.
func _pace(f: int) -> void:
	var speed := 1.0 if not replaying else float(request.get("speed", 0.0))
	if speed <= 0.0 or _uneven_frames > 5:
		return
	var due := _started_usec + int(f * 1000000.0 / (FPS * speed))
	var now := Time.get_ticks_usec()
	if due > now:
		OS.delay_usec(mini(due - now, 100000))
	elif now - due > 100000:
		_started_usec += now - due  # a long hitch or a debugger break: do not catch up


func _end(reason: String) -> void:
	if _ended:
		return
	_ended = true
	var f := Engine.get_process_frames()
	_finish_checks(f)
	_collect_errors(f)
	_sample(f)
	_write({
		"k": "end",
		"f": f,
		"reason": reason,
		"uneven_frames": _uneven_frames,
		"checks": _check_results(),
		"errors_captured": _logger != null,
		"foreign_input": _foreign,
		"divergence": _divergence,
	})
	_flush_file()
	if replaying and reason != "quit":
		_request_shot(f)
		_quit_at = f + 5


func _exit_tree() -> void:
	if not _ended:
		_end("quit")  # the game closed by itself or its window was closed
	if _logger != null:
		OS.call("remove_logger", _logger)
		_logger = null


# ── Recording input ──────────────────────────────────────────────────────────

## Real input, as it reaches the window. It arrives between two frames; the
## engine applies it to the frame that follows.
func _on_window_input(event: InputEvent) -> void:
	if _ended or _known_events.has(event.get_instance_id()) or _older_events.has(event.get_instance_id()):
		return
	# The game produces these itself, in the replay as well: actions sent with
	# parse_input_event (on-screen joysticks) and touch emulated from the mouse.
	if event is InputEventAction or event.device == InputEvent.DEVICE_ID_EMULATION:
		return
	if replaying:
		if event is InputEventKey:
			_foreign["keys"] += 1
		elif event is InputEventMouseButton or event is InputEventJoypadButton:
			_foreign["buttons"] += 1
		else:
			_foreign["motion"] += 1
		return
	if _in_process or Engine.is_in_physics_frame():
		return  # parse_input_event + flush from game code
	var f := Engine.get_process_frames()
	if f == _late_frame:
		f += 1
	_write_event(event, f, "before", "")


## Called by the MCP services for input they inject. `how`: "" is
## Input.parse_input_event, "push" is Viewport.push_input.
func note_injected(event: InputEvent, how: String = "") -> void:
	_known_events[event.get_instance_id()] = event
	if not replaying and not _ended:
		_write_event(event, Engine.get_process_frames(), "in", how)


func note_flush() -> void:
	if not replaying and not _ended:
		_write({"k": "in", "at": "in", "f": Engine.get_process_frames(), "how": "flush"})


## A button pressed by click_button_by_text.
func note_press(path: String) -> void:
	if not replaying and not _ended:
		_write({"k": "in", "at": "in", "f": Engine.get_process_frames(), "how": "press", "path": path})


## A tool that changes the running game in a way a replay cannot repeat.
func note_tool(command: String) -> void:
	if not replaying and not _ended:
		_write({"k": "tool", "f": Engine.get_process_frames(), "command": command})


func _write_event(event: InputEvent, f: int, at: String, how: String) -> void:
	_note_view(f)
	var entry := {"k": "in", "at": at, "f": f, "type": event.get_class()}
	if not how.is_empty():
		entry["how"] = how
	var props := {}
	for p: Dictionary in event.get_property_list():
		var prop: String = p["name"]
		if not (int(p["usage"]) & PROPERTY_USAGE_STORAGE) or SKIP_PROPERTIES.has(prop):
			continue
		var value: Variant = event.get(prop)
		if value == ClassDB.class_get_property_default_value(event.get_class(), prop):
			continue
		if value is Vector2:
			value = [value.x, value.y]
		elif not (value is bool or value is int or value is float or value is String or value is StringName):
			continue
		props[prop] = value
	entry["e"] = props
	_write(entry)
	if not (event is InputEventMouseMotion or event is InputEventJoypadMotion or event is InputEventScreenDrag):
		_flush_file()


static func event_from(entry: Dictionary) -> InputEvent:
	var type := str(entry.get("type", ""))
	if not ClassDB.class_exists(type) or not ClassDB.is_parent_class(type, "InputEvent") or not ClassDB.can_instantiate(type):
		return null
	var event: InputEvent = ClassDB.instantiate(type)
	var props: Dictionary = entry.get("e", {})
	for prop: String in props:
		if SKIP_PROPERTIES.has(prop):
			continue
		var value: Variant = props[prop]
		if value is Array and value.size() == 2:
			value = Vector2(value[0], value[1])
		event.set(prop, value)
	return event


func _forget_old_events(f: int) -> void:
	# In two steps: an event sent in this very frame is still on its way.
	if f % (FLUSH_EVERY * 2) == 0:
		_older_events = _known_events
		_known_events = {}


# ── Replaying input ──────────────────────────────────────────────────────────

func _load_recording(path: String) -> bool:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		push_error("[MCP] Cannot read the recording: %s" % path)
		return false
	_end_frame = int(request.get("end_frame", 0))
	for s: Variant in request.get("shots", []):
		_shot_frames[int(s)] = true
	var view := []
	while not file.eof_reached():
		var line := file.get_line()
		if line.is_empty():
			continue
		var entry: Variant = JSON.parse_string(line)
		if not entry is Dictionary:
			continue
		match str(entry.get("k", "")):
			"start":
				view = entry.get("view", [])
			"view":
				view = entry.get("view", [])
				_sizes[int(entry.get("f", 0))] = entry.get("window", [])
			"in":
				entry["view"] = view
				var f := int(entry.get("f", 0))
				if not _by_frame.has(f):
					_by_frame[f] = []
				_by_frame[f].append(entry)
			"s":
				_expected[int(entry.get("f", 0))] = entry.get("v", {})
	return true


## Input that reached the recorded game between two frames. Buffered, so the
## engine hands it out where it hands out real input: before the next frame.
func _inject_before(f: int) -> void:
	if _sizes.has(f):
		_resize(_sizes[f])
	var accumulate := Input.use_accumulated_input
	Input.use_accumulated_input = true
	for entry: Dictionary in _by_frame.get(f, []):
		if str(entry.get("at", "")) == "before":
			_inject(entry)
	Input.use_accumulated_input = accumulate


func _inject(entry: Dictionary) -> void:
	var how := str(entry.get("how", ""))
	if how == "flush":
		Input.flush_buffered_events()
		return
	if how == "press":
		var button := get_node_or_null(NodePath(str(entry.get("path", ""))))
		if button is BaseButton:
			button.pressed.emit()
		return
	var event := event_from(entry)
	if event == null:
		return
	_to_current_view(event, entry.get("view", []), how == "push")
	_known_events[event.get_instance_id()] = event
	if how == "push":
		get_tree().root.push_input(event, true)
	else:
		Input.parse_input_event(event)


## The window may have another size now: keep the position in the game's view.
func _to_current_view(event: InputEvent, recorded: Array, local: bool) -> void:
	if local or recorded.size() != 6 or not (event is InputEventMouse or event is InputEventScreenTouch or event is InputEventScreenDrag):
		return
	var was := Transform2D(Vector2(recorded[0], recorded[1]), Vector2(recorded[2], recorded[3]), Vector2(recorded[4], recorded[5]))
	var now := get_tree().root.get_final_transform()
	if was.is_equal_approx(now) or is_zero_approx(was.determinant()):
		return
	var map := now * was.affine_inverse()
	event.set("position", map * (event.get("position") as Vector2))
	if event is InputEventMouse:
		event.global_position = event.position
	if event is InputEventMouseMotion or event is InputEventScreenDrag:
		event.set("relative", map.basis_xform(event.get("relative") as Vector2))


static func _pack_transform(t: Transform2D) -> Array:
	return [t.x.x, t.x.y, t.y.x, t.y.y, t.origin.x, t.origin.y]


func _match_window() -> void:
	var want: Array = request.get("window", [])
	# Without a display the window is 64x64, and clicks on anything outside of
	# that would be lost.
	if want.size() != 2 and _is_headless():
		want = [ProjectSettings.get_setting("display/window/size/viewport_width", 1152), ProjectSettings.get_setting("display/window/size/viewport_height", 648)]
	_resize(want)


func _resize(want: Array) -> void:
	var window := get_tree().root
	if want.size() == 2 and (_is_headless() or window.mode == Window.MODE_WINDOWED):
		window.size = Vector2i(int(want[0]), int(want[1]))


# ── State of the game ────────────────────────────────────────────────────────

## Moving bodies are followed without being asked for: they tell when a replay
## stops doing what the recording did.
func _on_node_added(node: Node) -> void:
	if _tracked.size() >= MAX_TRACKED:
		return
	if node is CharacterBody2D or node is CharacterBody3D or node is RigidBody2D or node is RigidBody3D:
		_tracked[node.get_instance_id()] = true


func _sample(f: int) -> void:
	var now := {}
	for id: int in _tracked.keys():
		var node: Variant = instance_from_id(id)
		if not is_instance_valid(node):
			_tracked.erase(id)
			continue
		if (node as Node).is_inside_tree():
			now["%s:position" % node.get_path()] = plain(node.get("position"))
	for w: Dictionary in _watch:
		var read := _read_property(str(w.get("node_path", "")), str(w.get("property", "")))
		if read["found"]:
			now["%s:%s" % [w.get("node_path", ""), w.get("property", "")]] = plain(read["value"])
	var changed := {}
	for key: String in now:
		if not _last_sample.has(key) or _last_sample[key] != now[key]:
			changed[key] = now[key]
	for key: String in _last_sample:
		if not now.has(key):
			changed[key] = null
	_last_sample = now
	if not changed.is_empty():
		_write({"k": "s", "f": f, "v": changed})
	if replaying:
		_compare_with_recording(f, now)


func _compare_with_recording(f: int, now: Dictionary) -> void:
	if f % SAMPLE_EVERY != 0:
		return
	var delta: Dictionary = _expected.get(f, {})
	for key: String in delta:
		if delta[key] == null:
			_expected_now.erase(key)
		else:
			_expected_now[key] = delta[key]
	if not _divergence.is_empty():
		return
	for key: String in _expected_now:
		if not _close(_expected_now[key], now.get(key)):
			_divergence = {"f": f, "what": key, "recorded": _expected_now[key], "now": now.get(key)}
			return


static func _close(a: Variant, b: Variant) -> bool:
	if a is Array and b is Array:
		if a.size() != b.size():
			return false
		for i in a.size():
			if not _close(a[i], b[i]):
				return false
		return true
	if (a is float or a is int) and (b is float or b is int):
		return absf(float(a) - float(b)) <= 0.01 + absf(float(a)) * 0.00001
	return typeof(a) == typeof(b) and a == b


## A value JSON can hold: vectors as arrays, objects as text.
static func plain(value: Variant) -> Variant:
	match typeof(value):
		TYPE_NIL, TYPE_BOOL, TYPE_INT, TYPE_STRING:
			return value
		TYPE_FLOAT:
			return value if is_finite(value) else str(value)
		TYPE_VECTOR2, TYPE_VECTOR2I:
			return [value.x, value.y]
		TYPE_VECTOR3, TYPE_VECTOR3I:
			return [value.x, value.y, value.z]
		TYPE_COLOR:
			return [value.r, value.g, value.b, value.a]
		TYPE_ARRAY:
			return (value as Array).slice(0, 20).map(func(v: Variant) -> Variant: return plain(v))
		TYPE_OBJECT:
			if not is_instance_valid(value):
				return null
			return str((value as Node).get_path()) if value is Node and value.is_inside_tree() else value.get_class()
	return str(value).left(200)


func _find_node(path: String) -> Node:
	if path.is_empty() or path == ".":
		return get_tree().current_scene
	if path.begins_with("/"):
		return get_node_or_null(NodePath(path))
	var scene := get_tree().current_scene
	return scene.get_node_or_null(NodePath(path)) if scene != null else null


## {"found": bool, "value": Variant}. `property` may be a subpath: position:y
func _read_property(node_path: String, property: String) -> Dictionary:
	var node := _find_node(node_path)
	if node == null:
		return {"found": false, "missing": "node"}
	var base := property.get_slice(":", 0)
	if not base in node:
		return {"found": false, "missing": "property"}
	return {"found": true, "value": node.get_indexed(NodePath(property))}


# ── Checks ───────────────────────────────────────────────────────────────────

func _prepare_check(def: Dictionary) -> Dictionary:
	var check := def.duplicate()
	check["_seen"] = 0
	check["_gaps"] = 0
	check["_status"] = ""
	check["_history"] = []
	if def.has("expr"):
		var expr := Expression.new()
		if expr.parse(str(def["expr"]), PackedStringArray(["scene", "tree", "time"])) != OK:
			check["_problem"] = expr.get_error_text()
		check["_expr"] = expr
	return check


func _evaluate_checks(f: int) -> void:
	for check: Dictionary in _checks:
		if not str(check["_status"]).is_empty() or check.has("_problem"):
			continue
		if f < int(check.get("from_frame", 0)) or f > int(check.get("to_frame", MAX_FRAMES)):
			continue
		var when := str(check.get("when", "always"))
		if when == "end":
			# Was there ever anything to read? A misspelled name is no failure.
			# Not for an expression: it may change the game.
			if not check.has("_readable") and not check.has("_expr") and _test(check, f)["ran"]:
				check["_readable"] = true
				check.erase("_note")
			continue
		var r := _test(check, f)
		if r.has("invalid"):
			check["_invalid"] = "in frame %d %s" % [f, r["invalid"]]
			continue
		if not r["ran"]:
			if int(check["_seen"]) > 0:
				check["_gaps"] += 1
				if int(check["_gaps"]) == 1:
					check["_first_gap"] = f
			continue
		if int(check["_seen"]) == 0:
			check["_first_seen"] = f
		check["_seen"] += 1
		_remember(check, f, r["value"])
		if when == "always" and not r["ok"]:
			_fail(check, f, r["value"])
		elif when == "eventually" and r["ok"]:
			check["_status"] = "pass"
			check["_frame"] = f
			check["_value"] = plain(r["value"])


func _finish_checks(f: int) -> void:
	for check: Dictionary in _checks:
		if not str(check["_status"]).is_empty() or check.has("_problem"):
			continue
		if check.has("_invalid"):
			# Nobody knows whether it held there.
			check["_status"] = "not_evaluated"
			check["_note"] = check["_invalid"]
			continue
		match str(check.get("when", "always")):
			"end":
				var r := _test(check, f)
				check["_seen"] += 1
				_remember(check, f, r["value"])
				if r.has("invalid"):
					check["_status"] = "not_evaluated"
					check["_note"] = r["invalid"]
				elif r["ran"] and r["ok"]:
					check["_status"] = "pass"
				elif not r["ran"] and not check.has("_readable"):
					check["_status"] = "not_evaluated"
				else:
					_fail(check, f, r["value"])
			"eventually":
				if int(check["_seen"]) == 0:
					check["_status"] = "not_evaluated"
				else:
					_fail(check, f, null if check["_history"].is_empty() else check["_history"][-1][1])
			_:
				# A change of scene takes a frame or two. A value that is gone for
				# longer may have broken the check unseen.
				var gaps := int(check["_gaps"])
				if int(check["_seen"]) > 0 and gaps <= MAX_GAP and gaps < int(check["_seen"]):
					check["_status"] = "pass"
				else:
					check["_status"] = "not_evaluated"
					if gaps > 0:
						check["_note"] = "%s: could not be read in %d frames, first in frame %d" % [check.get("_note", ""), gaps, check["_first_gap"]]


## {"ran": could it be evaluated, "ok": does it hold, "value": what it saw,
## "invalid": why the value cannot be compared, if so}
func _test(check: Dictionary, f: int) -> Dictionary:
	if check.has("_expr"):
		var scene := get_tree().current_scene
		if scene == null:
			return {"ran": false, "ok": false, "value": null}
		var expr: Expression = check["_expr"]
		var value: Variant = expr.execute([scene, get_tree(), float(f) / FPS], scene, false)
		if expr.has_execute_failed():
			check["_note"] = expr.get_error_text()
			return {"ran": false, "ok": false, "value": null}
		return {"ran": true, "ok": bool(value) if (value is bool or value is int or value is float) else value != null, "value": value}
	var op := str(check.get("op", "=="))
	var path := str(check.get("node_path", ""))
	if op == "exists" or op == "missing":
		var there := _find_node(path) != null
		return {"ran": true, "ok": there == (op == "exists"), "value": there}
	var read := _read_property(path, str(check.get("property", "")))
	if not read["found"]:
		check["_note"] = "%s not found" % read["missing"]
		return {"ran": false, "ok": false, "value": null}
	var result: Variant = compare(read["value"], op, check.get("value"))
	if result is String:
		return {"ran": false, "ok": false, "value": null, "invalid": result}
	return {"ran": true, "ok": result, "value": read["value"]}


## true or false, or a text that says why the two cannot be compared.
func compare(actual: Variant, op: String, wanted: Variant) -> Variant:
	if op == "contains":
		return str(wanted) in (actual if actual is Array or actual is PackedStringArray else str(actual))
	var to: Variant = wanted
	# Numbers as they are: an int property can be checked against 3.5.
	if wanted is String and (actual is int or actual is float) and (wanted as String).is_valid_float():
		to = float(wanted)
	var needs_order := op in ["<", "<=", ">", ">="]
	if needs_order and not typeof(actual) in [TYPE_BOOL, TYPE_INT, TYPE_FLOAT, TYPE_STRING, TYPE_STRING_NAME, TYPE_NODE_PATH]:
		return "%s is neither more nor less than something else, so '%s' says nothing. Compare a number, e.g. position:y" % ["nothing (null)" if actual == null else "a " + type_string(typeof(actual)), op]
	if needs_order and (wanted == null or ((actual is String or actual is StringName or actual is NodePath) and not (wanted is String or wanted is StringName))):
		return "the property is a %s, and %s is not: '%s' says nothing" % [type_string(typeof(actual)), JSON.stringify(wanted), op]
	if wanted is Array and typeof(actual) in [TYPE_VECTOR2, TYPE_VECTOR2I, TYPE_VECTOR3, TYPE_VECTOR3I, TYPE_COLOR]:
		return _ordered(op, 0 if _close(plain(actual), wanted) else 1, false)
	var both_numbers := (actual is int or actual is float) and (to is int or to is float)
	if _inspector != null and typeof(actual) != typeof(wanted) and not both_numbers:
		to = _inspector._parse_value_for_type(wanted, typeof(actual))
	if needs_order and to == null:
		return "%s is no value that is more or less than something: '%s' says nothing" % [JSON.stringify(wanted), op]
	var numbers := (actual is float or actual is int or actual is bool) and (to is float or to is int or to is bool)
	if not numbers and to != null and (actual is float or actual is int or actual is bool):
		return "the property is a %s, and %s is not: they cannot be compared" % [type_string(typeof(actual)), JSON.stringify(wanted)]
	# Whole numbers exactly. Those from JSON may be floats.
	if actual is int and (to is int or (to is float and to == roundf(to))):
		return _ordered(op, 0 if actual == to else (-1 if actual < to else 1), true)
	if numbers:
		var a := float(actual)
		var b := float(to)
		return _ordered(op, 0 if is_equal_approx(a, b) else (-1 if a < b else 1), true)
	if actual is String or actual is StringName or actual is NodePath or typeof(actual) != typeof(to):
		return _ordered(op, str(actual).casecmp_to(str(to)), true)
	return _ordered(op, 0 if actual == to else 1, false)


static func _ordered(op: String, c: int, has_order: bool) -> bool:
	match op:
		"==": return c == 0
		"!=": return c != 0
		"<": return has_order and c < 0
		"<=": return has_order and c <= 0
		">": return has_order and c > 0
		">=": return has_order and c >= 0
	return false


## The last values before a failure, one entry per change.
func _remember(check: Dictionary, f: int, value: Variant) -> void:
	var history: Array = check["_history"]
	var v: Variant = plain(value)
	if not history.is_empty() and _close(history[-1][1], v):
		return
	history.append([f, v])
	if history.size() > 12:
		history.pop_front()


func _fail(check: Dictionary, f: int, value: Variant) -> void:
	check["_status"] = "fail"
	check["_frame"] = f
	check["_value"] = plain(value)
	_write({"k": "fail", "f": f, "check": check.get("name", ""), "index": check["_index"], "value": check["_value"]})
	_flush_file()
	if replaying:
		_request_shot(f)


func _check_results() -> Array:
	var out: Array = []
	for check: Dictionary in _checks:
		var r := {"name": check.get("name", ""), "status": check["_status"], "frames_checked": check["_seen"], "index": check["_index"], "first_seen": check.get("_first_seen", -1)}
		if check.has("_problem"):
			r["status"] = "invalid"
			r["problem"] = check["_problem"]
		if check.has("_frame"):
			r["frame"] = check["_frame"]
			r["value"] = check["_value"]
		if r["status"] == "fail":
			r["values_before"] = check["_history"]
		if r["status"] in ["not_evaluated", "fail"] and check.has("_note"):
			r["note"] = check["_note"]
		out.append(r)
	return out


# ── Errors ───────────────────────────────────────────────────────────────────

## Godot 4.5+ can hand every engine and script error to a Logger, with file,
## line and call stack. Compiled at run time: the class is unknown to 4.4.
func _add_logger() -> void:
	if not ClassDB.class_exists("Logger") or not OS.has_method("add_logger"):
		return
	var script := GDScript.new()
	script.source_code = """extends Logger
var sink: Callable
func _log_error(function: String, file: String, line: int, code: String, rationale: String, _editor_notify: bool, error_type: int, script_backtraces: Array[ScriptBacktrace]) -> void:
	var stack := []
	for bt: ScriptBacktrace in script_backtraces:
		for i in mini(bt.get_frame_count(), 8):
			stack.append("%s:%d in %s" % [bt.get_frame_file(i), bt.get_frame_line(i), bt.get_frame_function(i)])
	sink.call({"type": ["error", "warning", "script", "shader"][clampi(error_type, 0, 3)], "message": rationale if not rationale.is_empty() else code, "file": file, "line": line, "function": function, "stack": stack})
"""
	if script.reload() != OK:
		return
	_logger = script.new()
	_logger.set("sink", _on_error)
	OS.call("add_logger", _logger)


## Runs on whatever thread raised the error.
func _on_error(error: Dictionary) -> void:
	if error["type"] == "warning":
		return
	_error_mutex.lock()
	if _errors.size() < MAX_ERRORS:
		_errors.append(error)
	_error_mutex.unlock()


var _error_counts := {}

func _collect_errors(f: int) -> void:
	_error_mutex.lock()
	var found := _errors
	_errors = []
	_error_mutex.unlock()
	for error: Dictionary in found:
		var key := "%s:%d:%s" % [error["file"], error["line"], error["message"]]
		_error_counts[key] = int(_error_counts.get(key, 0)) + 1
		# An error in _process repeats every frame; the first one is the news.
		if _error_counts[key] > 1 or _error_counts.size() > MAX_ERRORS:
			continue
		error["k"] = "err"
		error["f"] = f
		_write(error)
		_flush_file()
		if replaying and error["type"] == "script":
			_request_shot(f)


# ── Pictures ─────────────────────────────────────────────────────────────────

func _request_shot(f: int) -> void:
	if not _is_headless() and _pending_shot < 0 and _shots.size() < 24:
		_pending_shot = f


func _on_frame_drawn() -> void:
	if _pending_shot < 0:
		return
	var f := _pending_shot
	_pending_shot = -1
	var texture := get_tree().root.get_texture()
	var image: Image = texture.get_image() if texture != null else null
	if image == null or image.is_empty():
		return
	if image.get_width() > 960:
		image.resize(960, maxi(1, roundi(image.get_height() * 960.0 / image.get_width())), Image.INTERPOLATE_BILINEAR)
	image = Pictures.as_shown(image, get_tree().root)
	var file := "f%06d.png" % f
	if image.save_png(str(request.get("shot_dir", "")).path_join(file)) == OK:
		_shots.append(file)
		_write({"k": "shot", "f": f, "file": file})
		_flush_file()


## Files the game reads back can change what it does (save games, settings).
static func _user_files() -> Dictionary:
	var out := {}
	var dirs: Array = ["user://"]
	var left := 200 * 1048576  # to be read
	while not dirs.is_empty() and out.size() < 200:
		var path: String = dirs.pop_back()
		var dir := DirAccess.open(path)
		if dir == null:
			continue
		for d in dir.get_directories():
			if not (path == "user://" and d in ["logs", "shader_cache", "vulkan", "objectdb_snapshots"]):
				dirs.append(path.path_join(d))
		for f in dir.get_files():
			# The second is Godot's own note that the project is being opened.
			if f.begins_with("mcp_") or f == ".recovery_mode_lock":
				continue
			var size := _file_size(path.path_join(f))
			var read := size <= left
			if read:
				left -= size
			out[path.path_join(f)] = (FileAccess.get_md5(path.path_join(f)) if read else "") + (" %d bytes" % size if size >= 1048576 or not read else "")
	return out


static func _file_size(path: String) -> int:
	var f := FileAccess.open(path, FileAccess.READ)
	return f.get_length() if f != null else 0
