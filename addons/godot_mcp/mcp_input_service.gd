## Autoload injected by Godot MCP Pro plugin at runtime.
## Monitors for input commands from the editor and dispatches them as Input events.
extends Node

const COMMANDS_PATH := "user://mcp_input_commands"
## How large the picture of this game is, for the editor that started it:
## {"width", "height"}, both 0 when it has no edges. Until it is there, the game
## is not ready for input. The name ends with the process id of that editor.
const VIEW_FILE := "mcp_game_view_"
const EDITOR_PID := RequestOwner.EDITOR_PID
const RequestOwner := preload("res://addons/godot_mcp/utils/request_owner.gd")
var _requests := RequestOwner.new()

var _sequence_queue: Array = []  # Array of event dicts
## Payloads that arrived while a sequence was still running, in order. Each is
## {"events": Array, "frame_delay": int}; frame_delay <= 0 means "dispatch all
## events in one frame", so every payload keeps the timing it was sent with.
var _payload_queue: Array = []
## ack_id of the running sequence, written as user://mcp_input_ack_<id> once
## its last event has been dispatched ("" = nobody is waiting).
var _sequence_ack_id := ""
## Timed key holds waiting for their release (see _dispatch_event).
var _pending_releases: Array = []

## Acknowledgements for input that went out in an earlier frame (_ack_next_frame).
var _due_acks: Array = []

## cancel_group of the running sequence (run_stress_test tags its batches so
## a cancellation only ever touches its own input).
var _sequence_group := ""
## Frame in which the running sequence started: its first event went out
## then, so the tick must not send the second one in that same frame.
var _sequence_started_frame := -1
## Inputs a cancel_group has pressed and not yet released, as
## {group: {input_key: true}}. Cancellation releases exactly these: queued
## releases of a batch that never started prove nothing was pressed.
var _group_held := {}
var _sequence_frame_delay: int = 0
var _sequence_frames_waited: int = 0
## Where the last simulated mouse event was, in the coordinates of the view.
var _pointer: Variant = null
## The text that is being typed for somebody who waits, and what got it (_watch_text).
var _typed := {}
## What came of it, by its id, until somebody asks (typed_report).
var _typed_reports := {}
## The frame in which an event was put into Input's buffer that still waits there.
static var _buffered_frame := -2


func _ready() -> void:
	# Editor-driven service only — disable it in exported builds rather than
	# stat'ing user:// every frame in players' games.
	if not OS.has_feature("editor") or OS.has_environment("GODOT_MCP_HEADLESS_CHILD"):
		process_mode = Node.PROCESS_MODE_DISABLED
		set_process(false)
		set_process_input(false)
		return
	process_mode = Node.PROCESS_MODE_ALWAYS
	_sweep_input_acks()
	get_tree().root.size_changed.connect(_note_view)
	_note_view()


## A game without a display has no edges worth naming, unless it sets a size.
func _has_edges() -> bool:
	return DisplayServer.get_name() != "headless" or get_tree().root.size.x > 64 or get_tree().root.size.y > 64


## Lets the editor refuse a click outside the picture without having to ask.
func _note_view() -> void:
	var path := "user://" + VIEW_FILE + OS.get_environment(EDITOR_PID)
	var size := get_tree().root.get_visible_rect().size if _has_edges() else Vector2.ZERO
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file != null:
		file.store_string(JSON.stringify({"width": size.x, "height": size.y}))


static func _is_valid_ack_id(ack_id: String) -> bool:
	if ack_id.is_empty() or ack_id.length() > 40:
		return false
	for ch in ack_id:
		if not (ch == "_" or (ch >= "0" and ch <= "9")):
			return false
	return true


## Removes release acknowledgements nobody will read: an ack written after the
## editor stopped waiting (timeout, paused game). Only ones older than the
## longest possible wait are removed, so an ack another editor sharing
## user:// is still waiting for is left alone.
const _ACK_MAX_AGE_SEC := 900
## The size of a game is written when it starts and may be good for days.
const _VIEW_MAX_AGE_SEC := 7 * 24 * 3600


static func _sweep_input_acks() -> void:
	var dir := DirAccess.open("user://")
	if dir == null:
		return
	var now := int(Time.get_unix_time_from_system())
	for f in dir.get_files():
		if f.begins_with("mcp_input_ack_") or f.begins_with(VIEW_FILE):
			var modified := FileAccess.get_modified_time("user://" + f)
			if modified > 0 and now - modified > (_VIEW_MAX_AGE_SEC if f.begins_with(VIEW_FILE) else _ACK_MAX_AGE_SEC):
				dir.remove(f)


func _process(_delta: float) -> void:
	_write_due_acks()
	_process_pending_releases()
	# Read new commands first, so a cancellation takes effect before the
	# running sequence dispatches another event this frame.
	if FileAccess.file_exists(COMMANDS_PATH):
		_process_commands()

	# Process queued sequence events; start the next queued payload only on a
	# later frame, so a sequence's last event (e.g. a click's release) and the
	# next payload's first event never land in the same frame.
	if not _sequence_queue.is_empty():
		if _sequence_started_frame != Engine.get_process_frames():
			_process_sequence_tick()
	elif not _payload_queue.is_empty():
		_run_payload(_payload_queue.pop_front())


func _process_commands() -> void:
	var text := _requests.read(COMMANDS_PATH)
	if text.is_empty():
		return

	var parsed = JSON.parse_string(text)
	if parsed == null:
		push_warning("[MCP Input] Failed to parse input commands JSON")
		return

	var plain_ack := ""
	var watched := parsed is Dictionary and bool(parsed.get("watch_text", false))
	if parsed is Dictionary:
		# Plain events arrive wrapped as {"events": [...]}. (Input left over
		# from an earlier play session is removed by the editor plugin when
		# that game stops; comparing timestamps with this autoload's start
		# wrongly dropped input sent while the game was still starting up.)
		if parsed.has("events") and not parsed.has("sequence_events") and not parsed.has("cancel_input_queue"):
			plain_ack = str(parsed.get("ack_id", ""))
			parsed = parsed["events"]

	# Cancellation (run_stress_test): drop the queued input of ONE group (the
	# caller's own payloads; other input sharing the queue is left alone) and
	# deliver every release that input still owed, so nothing stays held.
	if parsed is Dictionary and parsed.get("cancel_input_queue", false):
		var group := str(parsed.get("cancel_group", ""))
		var pending: Array = []
		if not group.is_empty():
			if _sequence_group == group:
				# Only the running sequence can have delivered presses.
				pending.append_array(_sequence_queue)
				_sequence_queue.clear()
				_sequence_ack_id = ""
				_sequence_group = ""
			# Queued payloads of the group never started: drop them without
			# dispatching anything (their releases would release input that
			# something else is holding).
			var kept: Array = []
			for queued: Variant in _payload_queue:
				if not (queued is Dictionary and str(queued.get("cancel_group", "")) == group):
					kept.append(queued)
			_payload_queue = kept
		# Presses already handed to Input may still sit in its buffer
		# (accumulated input): deliver them first, then release exactly what
		# this group pressed and has not released yet.
		_flush()
		var held: Dictionary = _group_held.get(group, {})
		for ev: Variant in pending:
			if not ev is Dictionary:
				continue
			var ev_data: Dictionary = ev
			if bool(ev_data.get("pressed", true)):
				continue
			var k := _input_key(ev_data)
			if k.is_empty() or not held.has(k):
				continue
			held.erase(k)
			var rel := _create_event(ev_data)
			if rel != null:
				_dispatch_now(rel, ev_data)
		_group_held.erase(group)
		_flush()
		_write_input_ack(str(parsed.get("ack_id", "")))
		return

	# A sequence command is {"sequence_events": [...], "frame_delay": n};
	# anything else is one or more events for the same frame.
	var payload: Dictionary
	if parsed is Dictionary and parsed.has("sequence_events"):
		payload = {"events": _spell_out(parsed.get("sequence_events", [])), "frame_delay": int(parsed.get("frame_delay", 1)), "ack_id": str(parsed.get("ack_id", "")), "cancel_group": str(parsed.get("cancel_group", ""))}
	else:
		payload = {"events": _spell_out(parsed if parsed is Array else [parsed]), "frame_delay": 0, "ack_id": plain_ack}
	payload["watch_text"] = watched

	if _sequence_queue.is_empty() and _payload_queue.is_empty():
		_run_payload(payload)
	else:
		# Something is still in flight (e.g. a click's press/release pair).
		# Replacing it would drop its remaining events — a lost release leaves
		# the button held — and dispatching now would overtake it. Queue the
		# whole payload so it runs afterwards with its own timing.
		_payload_queue.append(payload)


func _run_payload(payload: Dictionary) -> void:
	var events: Array = payload.get("events", [])
	var ack_id := str(payload.get("ack_id", ""))
	if int(payload.get("frame_delay", 0)) > 0:
		if payload.get("watch_text", false):
			_watch_text(ack_id)
		_sequence_ack_id = ack_id
		_sequence_group = str(payload.get("cancel_group", ""))
		_start_sequence({"sequence_events": events, "frame_delay": payload["frame_delay"]})
		return
	# A pushed event arrives at once, the others wait in Input's buffer until the
	# next frame. Where both are in one payload, all of it is delivered now, so
	# that it keeps its order and stays in one frame.
	# What has the focus is only known when the input before each key has arrived.
	var now: bool = payload.get("watch_text", false) or events.any(func(entry: Variant) -> bool: return entry is Dictionary and _is_pushed(entry))
	if now and Engine.get_process_frames() <= _buffered_frame + 1:
		# The game has not yet had a frame with the input before this.
		_payload_queue.push_front(payload)
		return
	if payload.get("watch_text", false):
		_watch_text(ack_id)
	if now:
		_flush()  # what the game itself has put into the buffer
	for event_data: Variant in events:
		if not event_data is Dictionary:
			continue
		var event := _create_event(event_data)
		if event != null:
			_dispatch_event(event, event_data)
			if now:
				_flush()
	_ack_next_frame(ack_id)


func _start_sequence(data: Dictionary) -> void:
	_sequence_started_frame = Engine.get_process_frames()
	_sequence_queue = data.get("sequence_events", []).duplicate()
	_sequence_frame_delay = data.get("frame_delay", 1)
	_sequence_frames_waited = 0
	# Dispatch first event immediately
	if not _sequence_queue.is_empty():
		_dispatch_next_sequence_event()


func _process_sequence_tick() -> void:
	_sequence_frames_waited += 1
	if _sequence_frames_waited >= _sequence_frame_delay:
		_sequence_frames_waited = 0
		_dispatch_next_sequence_event()


func _dispatch_next_sequence_event() -> void:
	if _sequence_queue.is_empty():
		return
	var event_data: Dictionary = _sequence_queue.pop_front()
	if str(event_data.get("type", "")) == "wait":
		# {"type": "wait", "frames": N}: hold the next event back N extra frames
		# on top of the sequence's frame_delay. Without "frames" it waits 30.
		var frames := maxi(int(event_data.get("frames", 30)), 0)
		_sequence_frames_waited = -frames
		if _sequence_queue.is_empty() and not _sequence_ack_id.is_empty():
			if frames > 0:
				# Somebody waits for the end, and a pause at the end is part
				# of the sequence: come back once it is over. Nothing follows
				# it, so the delay between events does not count.
				_sequence_queue.append({"type": "wait", "frames": 0})
				_sequence_frames_waited += _sequence_frame_delay
			else:
				_ack_next_frame(_sequence_ack_id)
				_sequence_ack_id = ""
		return
	var event := _create_event(event_data)
	if event != null:
		_dispatch_event(event, event_data)
		_track_group_input(_sequence_group, event_data)
	# Tell a waiting editor (run_stress_test) that the whole sequence is out.
	if _sequence_queue.is_empty():
		_ack_next_frame(_sequence_ack_id)
		_sequence_ack_id = ""


## Confirms input once the game has had it for a frame. Confirming at once
## would have to flush it out of Input's buffer (see _write_input_ack), and the
## last event of a sequence would arrive a frame earlier than without anybody
## waiting: a press and its release could then be over before any _process ran.
func _ack_next_frame(ack_id: String) -> void:
	if not ack_id.is_empty():
		_due_acks.append({"id": ack_id, "frame": Engine.get_process_frames()})


func _write_due_acks() -> void:
	while not _due_acks.is_empty() and Engine.get_process_frames() > int(_due_acks[0]["frame"]):
		var id := str(_due_acks.pop_front()["id"])
		_write_input_ack(id)
		if _typed.get("id", "") == id:
			_finish_typed()


## Identity of an input for press/release pairing ("" when not trackable).
static func _input_key(ev: Dictionary) -> String:
	match str(ev.get("type", "")):
		"action":
			return "action:" + str(ev.get("action", ""))
		"key":
			return "key:" + str(ev.get("keycode", ev.get("unicode", "")))
		"mouse_button":
			return "mouse:" + str(ev.get("button", 1))
	return ""


func _track_group_input(group: String, ev: Dictionary) -> void:
	if group.is_empty():
		return
	var k := _input_key(ev)
	if k.is_empty():
		return
	var held: Dictionary = _group_held.get(group, {})
	if bool(ev.get("pressed", true)):
		held[k] = true
	else:
		held.erase(k)
	if held.is_empty():
		_group_held.erase(group)
	else:
		_group_held[group] = held


static func _write_input_ack(ack_id: String) -> void:
	# Ids are generated by the addon as "<pid>_<usec>"; anything else (a path
	# separator, "..") could make this write land on another user:// file.
	if not _is_valid_ack_id(ack_id):
		return
	# Input.parse_input_event() only buffers the event (accumulated input);
	# the game sees it on the next flush. Deliver it now, so "done" means the
	# game has actually received the input.
	_flush()
	var ack := FileAccess.open("user://mcp_input_ack_%s" % ack_id, FileAccess.WRITE)
	if ack != null:
		ack.store_string("done")
		ack.close()


## Dispatch an input event using the appropriate method.
## Mouse drag motions (button_mask > 0) auto-promote to push_input to bypass
## GUI consumption and reach _unhandled_input — needed for camera-pan use
## cases where UI Controls would otherwise swallow drag events. But for UI
## drag-and-drop *testing* we want events to reach the GUI dispatcher so
## hit-testing and _get_drag_data / _drop_data fire. So: respect an explicit
## "unhandled": false in the event payload — only auto-promote when the
## caller did NOT pass an "unhandled" key. Default behavior preserved.
func _dispatch_event(event: InputEvent, event_data: Dictionary = {}) -> void:
	_dispatch_now(event, event_data)
	# A timed hold (duration of simulate_key and simulate_action): release it relative to the moment
	# the press really went out, in real seconds regardless of time_scale.
	var hold: float = float(event_data.get("hold_sec", 0.0))
	if hold > 0.0 and (event is InputEventKey or event is InputEventAction) and event.is_pressed():
		# Deliver the press now so the hold is timed from when the game
		# actually receives it, not from when it entered Input's buffer (a
		# frame later at low frame rates).
		_flush()
		var release_data := event_data.duplicate()
		release_data["pressed"] = false
		release_data.erase("hold_sec")
		var ack_id := str(release_data.get("ack_id", ""))
		release_data.erase("ack_id")
		# Released from _process once the monotonic deadline has passed AND a
		# later frame has started. A SceneTreeTimer created during _process is
		# charged that frame's whole delta at once, so at low frame rates the
		# release landed in the press frame with no gameplay frame between.
		_pending_releases.append({
			"deadline_ms": Time.get_ticks_msec() + int(hold * 1000.0),
			"frame": Engine.get_process_frames(),
			"data": release_data,
			"ack_id": ack_id,
		})


func _process_pending_releases() -> void:
	if _pending_releases.is_empty():
		return
	var now := Time.get_ticks_msec()
	var frame := Engine.get_process_frames()
	var still: Array = []
	for pr: Dictionary in _pending_releases:
		if now < int(pr["deadline_ms"]) or frame <= int(pr["frame"]):
			still.append(pr)
			continue
		var data: Dictionary = pr["data"]
		var release := _create_event(data)
		if release != null:
			_dispatch_now(release, data)
		if not str(pr["ack_id"]).is_empty():
			# Tells the editor the hold is over (see input_commands.gd).
			_write_input_ack(str(pr["ack_id"]))
	_pending_releases = still


## Input.flush_buffered_events(), noted in a running repro recording.
static func _flush() -> void:
	_buffered_frame = -2
	var session := _repro_session()
	if session != null:
		session.call("note_flush")
	Input.flush_buffered_events()


## The running repro_record session, or null.
static func _repro_session() -> Node:
	var tree := Engine.get_main_loop() as SceneTree
	var inspector := tree.root.get_node_or_null("MCPGameInspector") if tree != null and tree.root != null else null
	return inspector.get("repro") as Node if inspector != null else null


static func _is_pushed(event_data: Dictionary) -> bool:
	if event_data.has("unhandled"):
		return bool(event_data.get("unhandled"))
	return str(event_data.get("type", "")) == "mouse_motion" and int(event_data.get("button_mask", 0)) != 0


func _dispatch_now(event: InputEvent, event_data: Dictionary = {}) -> void:
	var session := _repro_session()
	if _is_pushed(event_data):
		var vp := get_viewport()
		if vp:
			if event is InputEventMouse:
				# push_input() takes places in the view, not in the window.
				event = event.xformed_by(vp.get_final_transform().affine_inverse())
			if session != null:
				session.call("note_injected", event, "push")
			vp.push_input(event, true)
			return
	if session != null:
		session.call("note_injected", event)
	if not _typed.is_empty() and event is InputEventKey and event.is_pressed():
		_note_focus(event)
	_buffered_frame = Engine.get_process_frames()
	Input.parse_input_event(event)


func _create_event(data: Dictionary) -> InputEvent:
	var type: String = data.get("type", "")
	match type:
		"key":
			return _create_key_event(data)
		"mouse_button":
			return _create_mouse_button_event(data)
		"mouse_motion":
			return _create_mouse_motion_event(data)
		"action":
			return _create_action_event(data)
		"wait":
			# A pause step, handled by the sequence player; it has no input event.
			return null
		_:
			push_warning("[MCP Input] Unknown event type: %s" % type)
			return null


## Convert viewport coordinates to window coordinates for Input.parse_input_event().
## Godot applies viewport.get_final_transform() to mouse events internally,
## so we must pass window-space coordinates (pre-transform).
func _viewport_to_window(viewport_pos: Vector2) -> Vector2:
	var vp := get_viewport()
	if vp == null:
		return viewport_pos
	var xform := vp.get_final_transform()
	return xform * viewport_pos


## Device id that real keyboard / mouse events carry on the running engine.
##
## Godot 4.7 gives keyboard and mouse their own ids (InputEvent.DEVICE_ID_KEYBOARD
## = 16, DEVICE_ID_MOUSE = 32; ids 0-15 are joypads), and InputMap only matches
## an event whose device equals the mapped event's (or the mapping's "all
## devices" -1). A synthetic key left on device 0 would look like joypad 0: it
## would miss every keyboard-mapped action and fool game code that filters on
## event.device. Resolved by name because referencing the constants directly is
## a parse error on 4.5/4.6 — which would break the user's game — and there
## keyboard/mouse events use device 0, so 0 keeps the old behaviour.
static func _input_device_id(constant_name: String) -> int:
	if ClassDB.class_has_integer_constant("InputEvent", constant_name):
		return ClassDB.class_get_integer_constant("InputEvent", constant_name)
	return 0


## "KEY_SPACE", "Space" or "space" -> KEY_SPACE; KEY_NONE for an unknown name.
## The constant's name and Godot's key name differ only in that the latter uses
## spaces ("KEY_KP_0" / "Kp 0").
static func keycode_from_name(key_name: String) -> Key:
	var n := key_name.strip_edges().trim_prefix("KEY_")
	if n.is_empty():
		return KEY_NONE
	var code := OS.find_keycode_from_string(n)
	if code == KEY_NONE and n.contains("_"):
		code = OS.find_keycode_from_string(n.replace("_", " "))
	return code


## What the keys of a keyboard with the US layout type together with Shift.
const _WITH_SHIFT := {"1": "!", "2": "@", "3": "#", "4": "$", "5": "%", "6": "^", "7": "&", "8": "*", "9": "(", "0": ")",
	"-": "_", "=": "+", "[": "{", "]": "}", "\\": "|", ";": ":", "'": "\"", ",": "<", ".": ">", "/": "?", "`": "~"}
## Longest text of one call. Each character takes two frames.
const LONGEST_TEXT := 500


## The character that a key types, 0 for none. Fields read only the character: a
## key without it moves a player, and leaves every LineEdit empty.
static func character_of(code: int, shift: bool, ctrl: bool, alt: bool, meta: bool = false) -> int:
	if ctrl or alt or meta:
		return 0
	if code >= KEY_KP_MULTIPLY and code <= KEY_KP_9:
		return 0 if shift else "*/-.+0123456789".unicode_at(code - KEY_KP_MULTIPLY)
	if code < KEY_SPACE or code >= KEY_SPECIAL:
		return 0
	if code >= KEY_A and code <= KEY_Z:
		return code if shift else code + 32
	return str(_WITH_SHIFT.get(String.chr(code), String.chr(code))).unicode_at(0) if shift else code


## What is wrong with a text that is to be typed, or "".
static func text_problem(text: Variant) -> String:
	if not text is String or (text as String).is_empty():
		return "typing needs a text"
	var plain := one_line_break(text)
	if plain.length() > LONGEST_TEXT:
		return "one call types up to %d characters, not %d. Send it in parts: the next one goes on where this one ends." % [LONGEST_TEXT, plain.length()]
	for i in plain.length():
		var c := plain.unicode_at(i)
		if (c < 32 and c != 9 and c != 10) or (c >= 127 and c < 160):
			return "character %d of the text (code %d) is a control character that no key types. Only a line break (Enter) and a tab are possible; for other keys use keycode, such as KEY_BACKSPACE." % [i + 1, c]
	return ""


static func one_line_break(text: String) -> String:
	return text.replace("\r\n", "\n").replace("\r", "\n")


## The presses and releases that type a text. Characters that the US layout has come
## with their key, as from a real keyboard; the others have a character only, as from
## an input method.
static func keys_for_text(text: String) -> Array:
	var out: Array = []
	for c: String in one_line_break(text):
		var event := {"type": "key", "pressed": true, "unicode": c.unicode_at(0)}
		if c == "\n" or c == "\t":
			event = {"type": "key", "pressed": true, "keycode": "Enter" if c == "\n" else "Tab"}
		elif _WITH_SHIFT.find_key(c) != null:
			event["keycode"] = OS.get_keycode_string(str(_WITH_SHIFT.find_key(c)).unicode_at(0) as Key)
			event["shift"] = true
		elif c.unicode_at(0) < 127:
			event["keycode"] = OS.get_keycode_string(c.to_upper().unicode_at(0) as Key)
			event["shift"] = c >= "A" and c <= "Z"
		out.append(event)
		var release := event.duplicate()
		release["pressed"] = false
		out.append(release)
	return out


static func _spell_out(events: Array) -> Array:
	var out: Array = []
	for event: Variant in events:
		if event is Dictionary and event.get("type") is String and event["type"] == "text":
			out.append_array(keys_for_text(str(event.get("text", ""))))
		else:
			out.append(event)
	return out


# ── What had the focus while a text was typed ─────────────────────────────────
# Only what can be seen from outside is told: which control had the focus before each key,
# and its text before and after. Whether a control took the keys is not guessed.

func _watch_text(id: String) -> void:
	_typed = {"id": id, "focus": [], "nowhere": 0}


## The control that gets the keys: in the window in front, when the game has one of its
## own, or in a SubViewport, which gets every key as well.
func _focused() -> Control:
	var view: Window = get_tree().root
	var deeper := true
	while deeper:
		deeper = false
		for window: Window in view.get_embedded_subwindows():
			if window.has_focus():
				view = window
				deeper = true
				break
	if view.gui_get_focus_owner() != null:
		return view.gui_get_focus_owner()
	for below: SubViewport in view.find_children("*", "SubViewport", true, false):
		if below.get_parent() is SubViewportContainer and below.gui_get_focus_owner() != null:
			return below.gui_get_focus_owner()
	return null


## Before a key is pressed: the input before it has arrived by now.
func _note_focus(key: InputEventKey) -> void:
	var control := _focused()
	if control == null:
		_typed["nowhere"] += 1
		return
	var entry := {}
	for one: Dictionary in _typed["focus"]:
		if one["id"] == control.get_instance_id():
			entry = one
	if entry.is_empty():
		entry = _entry_of(control)
		_typed["focus"].append(entry)
	entry["secret"] = entry["secret"] or _is_secret(control)
	# Many fields empty themselves or go away with Enter.
	if control is LineEdit and key.keycode in [KEY_ENTER, KEY_KP_ENTER]:
		entry["at_enter"] = (control as LineEdit).text


static func _entry_of(control: Control) -> Dictionary:
	# The field of a SpinBox has no name of its own.
	var named: Control = control.get_parent() if control.get_parent() is SpinBox else control
	return {"id": control.get_instance_id(), "path": str(named.get_path()), "type": named.get_class(), "is_text": control is LineEdit or control is TextEdit, "before": str(control.get("text")), "secret": _is_secret(control)}


static func _is_secret(control: Control) -> bool:
	return control is LineEdit and (control as LineEdit).secret


## At the acknowledgement: input that comes after it is not a part of the answer.
func _finish_typed() -> void:
	_typed_reports[_typed["id"]] = _report()
	_typed = {}
	# Somebody who gave up never asks for the report.
	while _typed_reports.size() > 8:
		_typed_reports.erase(_typed_reports.keys()[0])


## The report for the text that was sent with this id, or {}.
func typed_report(id: String) -> Dictionary:
	var report: Dictionary = _typed_reports.get(id, {})
	_typed_reports.erase(id)
	return report


## {"focus": [each control that had the focus at a key], "keys_without_focus",
## "focus_now": when that is another one, "note"}
func _report() -> Dictionary:
	var out := {"focus": []}
	var notes := PackedStringArray()
	for entry: Dictionary in _typed["focus"]:
		var told := _told(entry)
		out["focus"].append(told)
		if not entry["is_text"]:
			notes.append("%s is no text field. To type into a field, click into it first (simulate_mouse_click)." % entry["path"])
		elif told.get("unchanged", false):
			notes.append("The text of %s is the same as before, so it is not known whether it took the keys. A field takes text only when it is editable, not full (max_length) and being edited, which a click into it or KEY_ENTER begins." % entry["path"])
	if _typed["nowhere"] > 0:
		out["keys_without_focus"] = _typed["nowhere"]
	var now := _focused()
	if now == null or _typed["focus"].is_empty() or now.get_instance_id() != _typed["focus"][-1]["id"]:
		out["focus_now"] = null
		if now != null:
			var there := _told(_entry_of(now))
			for key: String in ["text_before", "text_length_before", "unchanged"]:
				there.erase(key)
			# One that is in the list has its text there, or only its length.
			for entry: Dictionary in _typed["focus"]:
				if entry["id"] == now.get_instance_id():
					there = {"path": there["path"], "type": there["type"]}
			out["focus_now"] = there
	if _typed["focus"].is_empty():
		notes.append("No control had the keyboard focus when the keys were sent. Code of the game that reads keys itself, such as _input() or _unhandled_key_input(), may have used them. To type into a field, click into it first (simulate_mouse_click).")
	if not notes.is_empty():
		notes.append("Before you send the text again, look whether it is in the game already.")
		out["note"] = " ".join(notes)
	return out


## An entry in the words of the answer. The text of a password field is never told.
static func _told(entry: Dictionary) -> Dictionary:
	var out := {"path": entry["path"], "type": entry["type"]}
	if not entry["is_text"]:
		return out
	var texts := {"text_before": entry["before"]}
	if entry.has("at_enter"):
		texts["text_at_enter"] = entry["at_enter"]
	var control := instance_from_id(entry["id"]) as Control
	if control == null or control.is_queued_for_deletion() or not control.is_inside_tree():
		out["gone"] = true
	else:
		texts["text"] = str(control.get("text"))
		if control.get_parent() is SpinBox:
			out["value"] = (control.get_parent() as SpinBox).value
		if texts["text"] == entry["before"] and entry.get("at_enter", entry["before"]) == entry["before"]:
			out["unchanged"] = true
	if entry["secret"] or (control != null and _is_secret(control)):
		out["secret"] = true
	for key: String in texts:
		var text: String = texts[key]
		if out.has("secret"):
			out[key.replace("text", "text_length")] = text.length()
		else:
			out[key] = text if text.length() <= 2000 else text.left(1000) + " [...] " + text.right(1000)
	return out


func _create_key_event(data: Dictionary) -> InputEventKey:
	var event := InputEventKey.new()
	event.device = _input_device_id("DEVICE_ID_KEYBOARD")
	event.keycode = keycode_from_name(str(data.get("keycode", "")))
	# A real key press carries both codes. Input Map entries made in Project
	# Settings use the physical key by default and only compare that one, so an
	# event with just a keycode never triggered those actions.
	event.physical_keycode = event.keycode
	event.pressed = data.get("pressed", true)
	event.shift_pressed = data.get("shift", false)
	event.ctrl_pressed = data.get("ctrl", false)
	event.alt_pressed = data.get("alt", false)
	event.meta_pressed = data.get("meta", false)
	if event.pressed:
		event.unicode = int(data["unicode"]) if data.has("unicode") else character_of(event.keycode, event.shift_pressed, event.ctrl_pressed, event.alt_pressed, event.meta_pressed)
	return event


## The pointer is also moved by a person and by the other services.
func _input(event: InputEvent) -> void:
	if event is InputEventMouse:
		_pointer = _in_view((event as InputEventMouse).position)


## Without x or y the pointer stays where it was.
func _extract_position(data: Dictionary) -> Vector2:
	# Support nested {"position": {"x": ..., "y": ...}} or flat {"x": ..., "y": ...}
	var pos: Dictionary = data["position"] if data.get("position") is Dictionary else data
	var last := Vector2.ZERO
	if _pointer is Vector2:
		last = _pointer
	elif get_viewport() != null:
		last = get_viewport().get_mouse_position()
	last = _in_view(last)  # the view may be smaller by now
	var at := Vector2(pos.get("x", last.x), pos.get("y", last.y))
	_pointer = _in_view(at)
	return at


## A pointer that is moved too far stays at the edge.
func _in_view(at: Vector2) -> Vector2:
	if not is_inside_tree() or not _has_edges():
		return at
	return at.clamp(Vector2.ZERO, get_viewport().get_visible_rect().size - Vector2.ONE)


func _create_mouse_button_event(data: Dictionary) -> InputEventMouseButton:
	var event := InputEventMouseButton.new()
	event.device = _input_device_id("DEVICE_ID_MOUSE")
	event.button_index = data.get("button", MOUSE_BUTTON_LEFT)
	event.pressed = data.get("pressed", true)
	event.double_click = data.get("double_click", false)
	var window_pos := _viewport_to_window(_extract_position(data))
	event.position = window_pos
	event.global_position = window_pos
	return event


func _create_mouse_motion_event(data: Dictionary) -> InputEventMouseMotion:
	var event := InputEventMouseMotion.new()
	event.device = _input_device_id("DEVICE_ID_MOUSE")
	var window_pos := _viewport_to_window(_extract_position(data))
	event.position = window_pos
	event.global_position = window_pos
	# Support nested {"relative": {"x": ..., "y": ...}} or flat {"relative_x": ..., "relative_y": ...}
	var rel_x: float = 0.0
	var rel_y: float = 0.0
	var rel = data.get("relative", null)
	if rel is Dictionary:
		rel_x = float(rel.get("x", 0.0))
		rel_y = float(rel.get("y", 0.0))
	else:
		rel_x = float(data.get("relative_x", 0.0))
		rel_y = float(data.get("relative_y", 0.0))
	# Scale relative movement by the same transform (scale only, no offset)
	var vp := get_viewport()
	if vp:
		var scale := vp.get_final_transform().get_scale()
		event.relative = Vector2(rel_x, rel_y) * scale
	else:
		event.relative = Vector2(rel_x, rel_y)
	# What a mouse look that does not depend on the window's size reads.
	event.screen_relative = event.relative
	# Set button_mask so drag detection works (e.g. camera pan checks button_mask)
	var button_mask: int = int(data.get("button_mask", 0))
	event.button_mask = button_mask
	return event


func _create_action_event(data: Dictionary) -> InputEventAction:
	# Left at the default device 0 on purpose: an InputEventAction is matched
	# by action name, not through InputMap's per-device lookup, so its device
	# does not affect is_action_pressed(). simulate_action keeps its behaviour.
	var event := InputEventAction.new()
	event.action = data.get("action", "")
	event.pressed = data.get("pressed", true)
	event.strength = data.get("strength", 1.0)
	return event
