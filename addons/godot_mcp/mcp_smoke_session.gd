## The part of run_smoke_test inside the game: plays without knowing the game.
##
## It presses the buttons that a player could press, uses the project's input
## actions, and writes down what it did and what went wrong. The clock, the
## error log and the pictures are those of mcp_repro_session.gd: every frame is
## 1/60 s of game time and the random numbers are seeded, so the same call
## plays the same way again.
##
## Two modes (request "scenes"): without it, one walk through the game from its
## first scene; with it, each of these scenes is opened alone for a moment.
extends "res://addons/godot_mcp/mcp_repro_session.gd"

const SETTLE := 45  # frames between a press and the next look
const ALONE := 40  # frames for a scene that is opened alone
const FALL_SEC := 5.0
const TEXT := "Test"

var _rng := RandomNumberGenerator.new()
var _counts := {}  # button or action -> how often it was used, in earlier runs too
var _avoid := {}  # what ended the game in an earlier run
var _next_act := 60
var _held: Array[InputEvent] = []
var _taps := {}  # frame -> [InputEvent]
var _known := {}  # buttons already written down
var _reached := {}
var _uncovered := {}  # buttons that nothing covered when they were first seen
var _blocked := {}  # button -> how often it could not be clicked
var _screens := {}
var _screen := ""
var _screen_since := 0
var _scenes_seen := {}
var _falling := {}
var _told := {}
var _shot_names := {}  # frame -> screen
var _stuck_since := -1
var _was_paused := false
var _paused_by := ""
var _last_pressed := ""  # as a key of _counts
var _flushed_at := 0
var _last_new := 0
var _last_new_ms := 0
var _leads := {}  # buttons that opened another scene
var _pressed_in := []  # [button, scene it was pressed in]
var _acts_here := 0
var _acts := 0
var _actions: Array[String] = []
var _wall_end := 0
var _alone: Array = []
var _alone_at := -1
var _scripts: Array = []


func setup(inspector: Node, req: Dictionary) -> bool:
	_inspector = inspector
	request = req
	replaying = true
	name = "MCPSmokeSession"
	process_mode = Node.PROCESS_MODE_ALWAYS
	_out_path = str(req.get("out", ""))
	if FileAccess.open(_out_path, FileAccess.WRITE) == null:
		push_error("[MCP] Cannot write the session file: %s" % _out_path)
		return false
	_end_frame = int(req.get("end_frame", 3600))
	_last_new_ms = Time.get_ticks_msec()
	for key: Variant in req.get("leads", []):
		_leads[str(key)] = true
	_wall_end = Time.get_ticks_msec() + int(float(req.get("wall_sec", 30.0)) * 1000.0)
	_counts = req.get("counts", {})
	for key: Variant in req.get("avoid", []):
		_avoid[str(key)] = true
	_alone = req.get("scenes", [])
	_scripts = req.get("scripts", [])
	_rng.seed = int(req.get("seed", 0))
	for screen: Variant in req.get("screens", []):
		_screens[str(screen)] = 0
	for action: Variant in req.get("actions", []):
		if InputMap.has_action(str(action)):
			_actions.append(str(action))
	return true


## The game must not see the saves of the person who develops it, and must not
## change them. Said before the first scene of the game is loaded.
func _enter_tree() -> void:
	super()
	_write({"k": "user", "f": 0, "dir": OS.get_user_data_dir()})
	_flush_file()
	var wanted := str(request.get("home", ""))
	if not wanted.is_empty() and not OS.get_user_data_dir().simplify_path().to_lower().begins_with(wanted.simplify_path().to_lower()):
		_ended = true
		OS.kill(OS.get_process_id())


func _inject_before(_f: int) -> void:
	pass


func _note_view(_f: int) -> void:
	pass


func _on_node_added(node: Node) -> void:
	var path := node.scene_file_path
	if not path.is_empty() and not _scenes_seen.has(path):
		_scenes_seen[path] = true
		_write({"k": "seen", "f": Engine.get_process_frames(), "scene": path})
	if node is CharacterBody2D or node is RigidBody2D or node is CharacterBody3D or node is RigidBody3D:
		_tracked[node.get_instance_id()] = ""
	_look_for_lost_calls(node)


## Connected in a scene file to a function that the node does not have, for
## example because it was named differently. Godot does not say a word about it.
func _look_for_lost_calls(node: Node) -> void:
	var lost: PackedStringArray = []
	for c: Dictionary in node.get_incoming_connections():
		var from: Object = (c["signal"] as Signal).get_object()
		var callable: Callable = c["callable"]
		if int(c["flags"]) & CONNECT_PERSIST and from is Node and not node.has_method(callable.get_method()):
			lost.append("%s() on '%s' of '%s'" % [callable.get_method(), (c["signal"] as Signal).get_name(), from.name])
	var script: Script = node.get_script()
	# A script that does not compile has no functions either, and is reported as that.
	if lost.is_empty() or script != null and not script.can_instantiate():
		return
	var scene := node.scene_file_path if node.owner == null or not node.scene_file_path.is_empty() else node.owner.scene_file_path
	var message := "The scene calls a function that '%s' does not have%s: %s. Nothing happens then, and Godot gives no error." % [node.name, "" if script != null else " (it has no script)", ", ".join(lost.slice(0, 8))]
	if not _told.has(message + scene):
		_told[message + scene] = true
		_write({"k": "suspect", "f": Engine.get_process_frames(), "kind": "signal_without_function", "message": message, "scene": scene})


func _frame_start(_delta: float) -> void:
	_in_process = true
	var f := Engine.get_process_frames()
	for event: InputEvent in _taps.get(f, []):
		_send(event)
	_taps.erase(f)


func _frame_end() -> void:
	_in_process = false
	var f := Engine.get_process_frames()
	if _ended:
		_flush_file()
		if _quit_at >= 0 and (f >= _quit_at or _pending_shot < 0):
			get_tree().quit(0)
		return
	_collect_errors(f)
	if get_tree().paused != _was_paused:
		_was_paused = not _was_paused
		_paused_by = _last_pressed if _was_paused else ""
	# By the clock too: the editor takes a silent game for one that hangs.
	if f % FLUSH_EVERY == 0 or Time.get_ticks_msec() - _flushed_at > 1000:
		_flushed_at = Time.get_ticks_msec()
		_write({"k": "tick", "f": f})
		_flush_file()
		_forget_old_events(f)
	if not _alone.is_empty() or not _scripts.is_empty() or _alone_at >= 0:
		_open_alone(f)
		return
	if f % 15 == 0:
		_look(f)
	if f % 30 == 0:
		_watch_falling(f)
	if f >= _next_act:
		_act(f)
	# Nothing new here, and buttons from before are waiting: begin again there.
	if (f - _last_new > FPS * 20 or Time.get_ticks_msec() - _last_new_ms > float(request.get("wall_sec", 30.0)) * 250.0) and _reached.keys().any(func(key: String) -> bool: return not _avoid.has(key) and int(_counts.get(key, 0)) == 0):
		_end("end")
	if f >= _end_frame or Time.get_ticks_msec() > _wall_end:
		_end("end")


# ── One scene after the other ────────────────────────────────────────────────

func _open_alone(f: int) -> void:
	if f < maxi(_alone_at, 20):
		return
	for path: String in _scripts:
		if Time.get_ticks_msec() > _wall_end:
			break
		_write({"k": "script", "f": f, "path": path})
		_flush_file()
		load(path)
		_collect_errors(f)
	_scripts = []
	if _alone.is_empty() or Time.get_ticks_msec() > _wall_end:
		_end("end")
		return
	var path := str(_alone.pop_front())
	_error_counts.clear()  # the same error in the next scene is news again
	_mark("alone " + path)
	_write({"k": "alone", "f": f, "scene": path})
	_flush_file()
	_alone_at = f + ALONE
	get_tree().paused = false
	var err := get_tree().change_scene_to_file(path)
	_collect_errors(f)
	if err != OK:
		_write({"k": "broken", "f": f, "scene": path, "error": error_string(err)})


# ── Looking ──────────────────────────────────────────────────────────────────

func _buttons(node: Node, out: Array[BaseButton]) -> void:
	for child in node.get_children():
		if child is CanvasItem and not (child as CanvasItem).visible or child is CanvasLayer and not (child as CanvasLayer).visible or child is Window and not (child as Window).visible:
			continue
		if child is BaseButton and (child as BaseButton).size.x >= 1.0 and (child as BaseButton).is_visible_in_tree():
			out.append(child)
		_buttons(child, out)


## The same button has the same name in every run.
func _key(button: BaseButton) -> String:
	# From the scene, not from the button's owner: a list may hold the same row many times.
	var from := get_tree().current_scene
	var place := str(from.get_path_to(button)) if from != null and from.is_ancestor_of(button) else str(button.get_path())
	var parts: PackedStringArray = []
	var node: Node = button
	# Nodes without a name of their own have another one each time: their place counts.
	for part in Array(place.split("/", false)).size():
		parts.insert(0, "*%d" % node.get_index() if str(node.name).begins_with("@") else str(node.name))
		node = node.get_parent()
		if node == null:
			break
	return "%s::%s" % [from.scene_file_path if from != null else "", "/".join(parts)] + ("::" + _label(button) if place.contains("@") else "")


func _label(button: BaseButton) -> String:
	var text := str(button.get("text")).strip_edges() if "text" in button else ""
	if text.is_empty():
		text = button.tooltip_text.strip_edges()
	if text.is_empty():
		for label: Label in button.find_children("*", "Label", true, false):
			if not label.text.strip_edges().is_empty():
				text = label.text.strip_edges()
				break
	if text.is_empty():
		text = str(button.name)
		if text.begins_with("@"):  # made by a script without a name
			var parent := button.get_parent()
			text = "%s in %s" % [button.get_class(), parent.get_class() if str(parent.name).begins_with("@") else str(parent.name)]
	return text.replace("\n", " ").left(40)


func _look(f: int) -> void:
	var buttons: Array[BaseButton] = []
	_buttons(get_tree().root, buttons)
	var names: PackedStringArray = []
	for button in buttons:
		var key := _key(button)
		if not _known.has(key):
			_known[key] = true
			_last_new = f
			_last_new_ms = Time.get_ticks_msec()
			_write({"k": "button", "f": f, "key": key, "text": _label(button), "path": str(button.get_path()), "dead": not button.disabled and _is_dead(button)})
			# What covers it later is a dialog that was opened over it.
			if button.disabled or _inspector._why_not_clickable(button).is_empty():
				_uncovered[key] = true
				_write({"k": "uncovered", "f": f, "key": key})
		names.append(key)
	names.sort()
	var scene := get_tree().current_scene
	var screen := "%s|%s" % [scene.scene_file_path if scene != null else "", "|".join(names)]
	if screen != _screen:
		_acts_here = 0
		_screen = screen
		_screen_since = f
	# Not at once: menus often fade in.
	elif f - _screen_since >= 30 and not _screens.has(screen) and _screens.size() < 24:
		_screens[screen] = f
		_last_new = f
		_last_new_ms = Time.get_ticks_msec()
		_shot_names[f] = scene.scene_file_path if scene != null else ""
		_write({"k": "screen", "f": f, "key": screen})
		_request_shot(f)
	_watch_stuck(f, buttons)


## Nothing hears it: no signal is connected and no script handles it.
func _is_dead(button: BaseButton) -> bool:
	# The state of these may simply be read by the game.
	if button.toggle_mode or button is OptionButton or button is MenuButton or button is LinkButton or button.button_group != null:
		return false
	if button.get_script() != null or button.shortcut != null:
		return false
	for signal_name in ["pressed", "button_down", "button_up", "toggled", "gui_input", "focus_entered", "mouse_entered"]:
		if not button.get_signal_connection_list(signal_name).is_empty():
			return false
	return true


## The game stands still, no button can be pressed, and no input changed that.
func _watch_stuck(f: int, buttons: Array[BaseButton]) -> void:
	if not get_tree().paused or buttons.any(func(b: BaseButton) -> bool: return not b.disabled):
		_stuck_since = -1
		return
	if _stuck_since < 0:
		_stuck_since = f
	elif f - _stuck_since > FPS * 12 and _once("stuck"):
		_write({"k": "suspect", "f": f, "kind": "stuck", "scene": _scene_path(), "since": _stuck_since, "cause": _paused_by})
		# There is nothing left to try in this walk.
		_end("stuck")


func _once(key: String) -> bool:
	if _told.has(key):
		return false
	_told[key] = true
	return true


func _scene_path() -> String:
	return get_tree().current_scene.scene_file_path if get_tree().current_scene != null else ""


## A body that goes down for seconds without a pause has no ground below it.
func _watch_falling(f: int) -> void:
	for id: int in _tracked.keys():
		var node := instance_from_id(id) as Node
		if node == null or node.is_queued_for_deletion():
			_tracked.erase(id)
			_falling.erase(id)
			continue
		if not node.is_inside_tree():
			continue
		var flat := node is Node2D
		var y: float = (node as Node2D).global_position.y if flat else -(node as Node3D).global_position.y
		var last: Array = _falling.get(id, [f, y, y])
		if y <= float(last[2]) + (1.0 if flat else 0.02):
			last = [f, y, y]
		last[2] = y
		_falling[id] = last
		if f - int(last[0]) >= FPS * FALL_SEC and y - float(last[1]) > (3000.0 if flat else 60.0):
			var source := node.scene_file_path
			if _once("fall:" + (source if not source.is_empty() else str(node.get_path()))):
				_write({"k": "suspect", "f": f, "kind": "falls", "scene": _scene_path(), "node": str(node.get_path()), "source": source, "distance": roundf(y - float(last[1])), "sec": FALL_SEC})
				_request_shot(f)


# ── Acting ───────────────────────────────────────────────────────────────────

func _act(f: int) -> void:
	_let_go()
	_acts += 1
	_acts_here += 1
	if not _pressed_in.is_empty():
		if _pressed_in[1] != _scene_path() and not _leads.has(_pressed_in[0]):
			_leads[_pressed_in[0]] = true
			_write({"k": "leads", "f": f, "key": _pressed_in[0]})
		_pressed_in = []
	var buttons: Array[BaseButton] = []
	_buttons(get_tree().root, buttons)
	var best: BaseButton = null
	var best_count := 0
	var onward: BaseButton = null
	for button in buttons:
		var key := _key(button)
		if _avoid.has(key) or button.disabled:
			continue
		var count := int(_counts.get(key, 0))
		if best != null and count >= best_count and _reached.has(key) and not _leads.has(key):
			continue
		var problem: String = _inspector._why_not_clickable(button)
		if not problem.is_empty():
			_blocked[key] = int(_blocked.get(key, 0)) + 1
			if not _reached.has(key) and not _uncovered.has(key) and _blocked[key] == 3:
				_write({"k": "blocked", "f": f, "key": key, "why": problem, "scrolls": _in_scroll(button)})
			continue
		if not _reached.has(key):
			_reached[key] = true
			_write({"k": "reached", "f": f, "key": key})
		if _leads.has(key) and (onward == null or count < int(_counts.get(_key(onward), 0))):
			onward = button
		if best == null or count < best_count:
			best = button
			best_count = count
	# A menu that has nothing new any more: on into the game.
	if onward != null and best_count > 0 and _acts_here > 2 and not get_tree().paused:
		_press_button(f, onward)
		return
	# New buttons first. When all were pressed, playing and pressing take turns.
	if best != null and (best_count == 0 or _acts % 4 == 0 or get_tree().paused):
		_press_button(f, best)
	elif not _type_into_field(f):
		_play(f)


## Godot 4.4 cannot tell a script about errors. The editor reads them from the
## output then, and these lines say between which acts they were printed.
func _mark(what: String) -> void:
	if _logger == null:
		printerr("[mcp smoke] ", what)


func _in_scroll(node: Node) -> bool:
	while node != null:
		if node is ScrollContainer:
			return true
		node = node.get_parent()
	return false


func _press_button(f: int, button: BaseButton) -> void:
	var key := _key(button)
	_counts[key] = int(_counts.get(key, 0)) + 1
	_last_pressed = key
	_pressed_in = [key, _scene_path()]
	_next_act = f + SETTLE
	# Written first: the press may end the game, or never come back.
	_mark("act")
	_write({"k": "act", "f": f, "what": "press", "key": key, "text": _label(button)})
	_flush_file()
	var viewport := button.get_viewport()
	var at: Vector2 = _inspector._click_point(button)
	_inspector._push_mouse(viewport, at, true)
	if is_instance_valid(viewport):
		_inspector._push_mouse(viewport, at, false)


func _type_into_field(f: int) -> bool:
	for field: LineEdit in get_tree().root.find_children("*", "LineEdit", true, false):
		var key := "field::%s" % field.get_path()
		if not field.is_visible_in_tree() or not field.editable or not field.text.is_empty() or _counts.has(key) or field.get_parent() is SpinBox:
			continue
		_counts[key] = 1
		_mark("act")
		_write({"k": "act", "f": f, "what": "type", "key": key, "text": TEXT})
		_flush_file()
		field.grab_focus()
		for i in TEXT.length():
			for down: bool in [true, false]:
				var event := InputEventKey.new()
				event.keycode = OS.find_keycode_from_string(TEXT[i].to_upper())
				event.unicode = TEXT.unicode_at(i) if down else 0
				event.pressed = down
				_later(f + 2 + i * 4 + (0 if down else 2), event)
		_next_act = f + SETTLE
		return true
	return false


## Holds one action, taps another one, and moves the mouse: about a second.
func _play(f: int) -> void:
	var usable := _actions.filter(func(a: String) -> bool: return not _avoid.has("action::" + a))
	var length := _rng.randi_range(50, 110)
	_next_act = f + length + 5
	if usable.is_empty():
		return
	var hold := _least_used(usable, "")
	var tap := _least_used(usable, hold)
	_aim(f)
	for action: String in [hold, tap]:
		if not action.is_empty():
			_counts["action::" + action] = int(_counts.get("action::" + action, 0)) + 1
	_mark("act")
	_write({"k": "act", "f": f, "what": "action", "key": "action::" + hold, "text": hold, "with": tap, "frames": length, "stops": "action::" + (tap if not tap.is_empty() and _stops(tap) else hold)})
	_flush_file()
	var event := _event_of(hold)
	event.set("pressed", true)
	event.set_meta("mcp_action", "action::" + hold)
	_held.append(event)
	_send(event)
	if tap.is_empty():
		return
	for at in range(f + 10, f + length - 10, 30):
		for down: bool in [true, false]:
			var one := _event_of(tap)
			one.set("pressed", down)
			one.set_meta("mcp_action", "action::" + tap)
			_later(at if down else at + 6, one)


func _least_used(actions: Array, other_than: String) -> String:
	var best := ""
	var fewest := 1 << 30
	var start := _rng.randi_range(0, 1000)
	for i in actions.size():
		var action: String = actions[(start + i) % actions.size()]
		# Escape and pause stop the game: now and then is enough.
		var count := int(_counts.get("action::" + action, 0)) * (4 if _stops(action) else 1)
		if action != other_than and count < fewest:
			best = action
			fewest = count
	return best


func _stops(action: String) -> bool:
	return InputMap.action_get_events(action).any(func(e: InputEvent) -> bool: return e is InputEventKey and KEY_ESCAPE in [e.keycode, e.physical_keycode])


## The key or mouse button of an action, as a player would press it.
func _event_of(action: String) -> InputEvent:
	for kind in ["InputEventKey", "InputEventMouseButton", "InputEventJoypadButton"]:
		for event in InputMap.action_get_events(action):
			if event.is_class(kind):
				var copy: InputEvent = event.duplicate()
				copy.device = 0
				if copy is InputEventKey and copy.keycode == KEY_NONE:
					copy.keycode = copy.physical_keycode
				if copy is InputEventMouseButton:
					copy.position = _pointer
					copy.global_position = _pointer
				return copy
	var made := InputEventAction.new()
	made.action = action
	return made


var _pointer := Vector2.ZERO

## Somewhere on the screen where no button is.
func _aim(_f: int) -> void:
	var size := get_tree().root.get_visible_rect().size
	for i in 8:
		_pointer = Vector2(_rng.randf_range(0.1, 0.9), _rng.randf_range(0.1, 0.9)) * size
		var buttons: Array[BaseButton] = []
		_buttons(get_tree().root, buttons)
		if not buttons.any(func(b: BaseButton) -> bool: return (b.get_global_transform_with_canvas() * Rect2(Vector2.ZERO, b.size)).has_point(_pointer)):
			break
	var event := InputEventMouseMotion.new()
	event.position = get_tree().root.get_final_transform() * _pointer
	event.global_position = event.position
	event.relative = Vector2(_rng.randf_range(-60, 60), _rng.randf_range(-30, 30))
	event.screen_relative = event.relative
	_send(event)


func _later(f: int, event: InputEvent) -> void:
	if not _taps.has(f):
		_taps[f] = []
	_taps[f].append(event)


func _send(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		event.position = get_tree().root.get_final_transform() * _pointer
		event.global_position = event.position
	if event.is_pressed() and event.has_meta("mcp_action"):
		_last_pressed = event.get_meta("mcp_action")
	note_injected(event)
	Input.parse_input_event(event)


func _let_go() -> void:
	for event in _held:
		var up: InputEvent = event.duplicate()
		up.set("pressed", false)
		_send(up)
	_held.clear()


func note_injected(event: InputEvent, _how: String = "") -> void:
	_known_events[event.get_instance_id()] = event


# ── Pictures ─────────────────────────────────────────────────────────────────

func _on_frame_drawn() -> void:
	var f := _pending_shot
	var before := _shots.size()
	super()
	if f < 0 or _shots.size() == before:
		return
	var image := Image.load_from_file(str(request.get("shot_dir", "")).path_join(_shots[-1]))
	_write({"k": "picture", "f": f, "file": _shots[-1], "scene": _shot_names.get(f, _scene_path()), "screen": _shot_names.has(f), "blank": _is_blank(image)})


static func _is_blank(image: Image) -> bool:
	if image == null or image.is_empty():
		return false
	var first := image.get_pixel(0, 0)
	for x in 48:
		for y in 32:
			if not image.get_pixel(x * (image.get_width() - 1) / 47, y * (image.get_height() - 1) / 31).is_equal_approx(first):
				return false
	return true


func _sample(_f: int) -> void:
	pass
