@tool
extends "res://addons/godot_mcp/commands/base_command.gd"

const InputService := preload("res://addons/godot_mcp/mcp_input_service.gd")
const COMMANDS_PATH := "user://mcp_input_commands"
## How long to wait for the game to consume the previous payload.
const COMMAND_CONSUME_TIMEOUT_SEC := 1.0
## Extra time, beyond the hold itself, for a held key to reach the front of
## the game's input queue and be released.
const HOLD_ACK_GRACE_SEC := 30.0
## How long input waits for its turn behind earlier input.
const LINE_LIMIT_MSEC := 15000


func _init() -> void:
	# The games that this editor starts inherit it.
	OS.set_environment(InputService.EDITOR_PID, str(OS.get_process_id()))


func get_commands() -> Dictionary:
	return {
		"simulate_key": _simulate_key,
		"simulate_mouse_click": _simulate_mouse_click,
		"simulate_mouse_move": _simulate_mouse_move,
		"simulate_action": _simulate_action,
		"simulate_sequence": _simulate_sequence,
	}


const RESTARTED := "the game was stopped meanwhile, so the input was not sent to the next one"


## What is wrong with these events, or "". Input is looked at in the order it was
## asked for, and not before the input of the one before has been handed over: a
## release must not overtake the press that still waits for the game. The caller
## sends right after the answer, without waiting for anything else.
static func find_problem(host: Node, events: Array) -> String:
	var session := _play_session_gen
	var me := {"host": host}
	_input_line.append(me)
	# Whoever asked gives up after 30 s; input that comes later surprises them.
	var limit_ms := Time.get_ticks_msec() + LINE_LIMIT_MSEC
	while not is_same(_input_line[0], me) and Time.get_ticks_msec() <= limit_ms:
		if is_instance_valid(_input_line[0]["host"]):
			await host.get_tree().process_frame
		else:
			_input_line.pop_front()
	if Time.get_ticks_msec() > limit_ms:
		_leave_input_line(me)
		return "earlier input is still waiting for the game, which may be starting or stalled. Try again in a moment."
	var problem := RESTARTED
	if session == _play_session_gen:
		problem = await _look_for_problem(host, events)
	_leave_input_line(me)
	return problem


## An event that nothing in the game can
## react to must not be answered with "sent". host: a command object; the game
## is only asked about actions that the project does not have.
static func _look_for_problem(host: Node, events: Array) -> String:
	var actions: Array = []
	var pointer := {}  # where the pointer is by then, as far as these events tell
	var session := _play_session_gen
	var view := {}  # the size of the game's picture, looked up once
	var looked := false
	for i: int in events.size():
		var event: Dictionary = events[i]
		var place := "event %d: " % (i + 1) if events.size() > 1 else ""
		match str(event.get("type", "")):
			"key":
				var key := str(event.get("keycode", ""))
				if InputService.keycode_from_name(key) == KEY_NONE:
					return "%sthere is no key '%s'. Use Godot's names, such as KEY_A, KEY_ENTER, KEY_LEFT or KEY_SPACE." % [place, key]
			"text":
				var wrong := InputService.text_problem(event.get("text"))
				if not wrong.is_empty():
					return place + wrong
			"action":
				var action := str(event.get("action", ""))
				var strength: Variant = event.get("strength", 1.0)
				if not (strength is float or strength is int) or not (strength >= 0.0 and strength <= 1.0):
					return "%sstrength goes from 0 to 1, not %s" % [place, strength]
				if not ProjectSettings.has_setting("input/" + action) and not action in actions:
					actions.append(action)
			"mouse_button":
				var button: Variant = event.get("button", 1)
				if not (button is float or button is int) or button != floorf(button) or button < 1 or button > 9:
					return "%sthere is no mouse button %s. 1 is left, 2 right, 3 middle, 4 to 7 the wheel, 8 and 9 the side buttons." % [place, button]
				pointer.merge(_place_of(event), true)
				if event.get("pressed", true):
					if not looked and not pointer.is_empty():
						looked = true
						view = await _read_view(host)
						if session != _play_session_gen:
							return RESTARTED
						if view.is_empty() and EditorInterface.is_playing_scene():
							return "%sthe game has not told how large its picture is, so nobody knows whether the click is inside. It may still be starting: try again in a moment." % place
					var outside := _outside_view(view, pointer)
					if not outside.is_empty():
						return place + outside
			"mouse_motion":
				var to := _place_of(event)
				pointer.merge(to, true)
				var moves := func(key: String) -> bool: return event.get("relative_" + key, 0) or (event.get("relative") is Dictionary and event["relative"].get(key, 0))
				if to.is_empty() and not moves.call("x") and not moves.call("y"):
					return "%sa mouse movement needs a place (x, y) or a distance (relative_x, relative_y)" % place
			"wait":
				pass
			_:
				return "%sunknown type '%s'. Known: key, text, mouse_button, mouse_motion, action, wait." % [place, event.get("type", "")]
	if actions.is_empty():
		return ""
	var answer: Dictionary = await host.send_game_command("missing_actions", {"actions": actions}, 3.0)
	if session != _play_session_gen:
		return RESTARTED
	if answer.has("error"):
		return "the project's Input Map has no action '%s', and the game could not be asked whether it made one: %s" % [actions[0], answer["error"]["message"]]
	var missing: Array = host.unwrap_game_result(answer).get("missing", [])
	if missing.is_empty():
		return ""
	return "the Input Map has no action '%s'. See get_input_actions; set_input_action makes one, for a game that is started after that." % "', '".join(PackedStringArray(missing))


## {"x": ..., "y": ...} as far as the event has them.
static func _place_of(event: Dictionary) -> Dictionary:
	var from: Dictionary = event["position"] if event.get("position") is Dictionary else event
	var out := {}
	for axis: String in ["x", "y"]:
		if from.get(axis) is float or from.get(axis) is int:
			out[axis] = from[axis]
	return out


## How large the picture of the game is: {"width", "height"} as the game writes it
## down (see mcp_input_service.gd), or {}.
static func _read_view(host: Node) -> Dictionary:
	# The project's name, and with it the folder of the next game, may have been
	# changed since this one was started.
	var folders := [host.get_game_user_dir(), OS.get_user_data_dir()]
	var limit_ms := Time.get_ticks_msec() + 3000
	while true:
		for folder: String in folders:
			var view_file := folder.path_join(InputService.VIEW_FILE + str(OS.get_process_id()))
			if FileAccess.file_exists(view_file):
				var view: Variant = JSON.parse_string(FileAccess.get_file_as_string(view_file))
				if view is Dictionary:
					return view
		# A game that was started just now has not written it yet.
		if Time.get_ticks_msec() >= limit_ms or not EditorInterface.is_playing_scene():
			break
		await host.get_tree().create_timer(0.1).timeout
	return {}


## What is wrong with a click there, or "".
static func _outside_view(view: Dictionary, at: Dictionary) -> String:
	for axis: String in at:
		var size: float = view.get("width" if axis == "x" else "height", 0.0)
		if size >= 1.0 and (at[axis] < 0.0 or at[axis] >= size):
			return "%s %s is outside the game's view, which is %d x %d" % [axis, at[axis], view.get("width", 0), view.get("height", 0)]
	return ""


## One event, or an error when it cannot have an effect.
func _send_event(event: Dictionary) -> Dictionary:
	var problem: String = await find_problem(self, [event])
	if not problem.is_empty():
		return error_invalid_params("Nothing was sent: " + problem)
	return await _write_payload([event])


func _simulate_key(params: Dictionary) -> Dictionary:
	# Some models fill in every parameter: an empty text next to a keycode is none.
	if params.get("text") != null and (params["text"] is String and not params["text"].is_empty() or str(params.get("keycode", "")).is_empty()):
		return await _type_text(params)
	if str(params.get("keycode", "")).is_empty():
		return error_invalid_params("Nothing was sent: give a keycode for one key, such as KEY_ENTER, or a text to type")
	var result := require_string(params, "keycode")
	if result[1] != null:
		return result[1]
	var keycode: String = result[0]

	var pressed: bool = optional_bool(params, "pressed", true)
	var shift: bool = optional_bool(params, "shift", false)
	var ctrl: bool = optional_bool(params, "ctrl", false)
	var alt: bool = optional_bool(params, "alt", false)
	var meta: bool = optional_bool(params, "meta", false)

	var event := {
		"type": "key",
		"keycode": keycode,
		"pressed": pressed,
		"shift": shift,
		"ctrl": ctrl,
		"alt": alt,
		"meta": meta,
	}
	# hold_sec: the game releases the key itself this long after the press is
	# actually dispatched. Timing it on the MCP side instead breaks when the
	# press waits in the game's queue behind a running sequence: press and
	# release would then land one frame apart.
	var hold_sec: float = optional_float(params, "hold_sec", 0.0)
	if params.has("hold_sec"):
		if not hold_sec > 0.0:
			return error_invalid_params("Nothing was sent: a key can be held for more than 0 seconds, not for %s" % str(params["hold_sec"]))
		if not pressed:
			return error_invalid_params("hold_sec needs pressed=true")
		if is_nan(hold_sec) or is_inf(hold_sec) or hold_sec > 600.0:
			return error_invalid_params("hold_sec must be a finite number of seconds up to 600")
		event["hold_sec"] = hold_sec
		event["ack_id"] = new_input_ack_id()
	var write_result: Dictionary = await _send_event(event)
	if not write_result.is_empty():
		return write_result
	if event.has("ack_id"):
		# Wait for the game to confirm the release. The press may sit in the
		# game's queue behind a running sequence, so answering after
		# hold_sec of wall time would report a key that has not even been
		# pressed yet.
		var limit := hold_sec + HOLD_ACK_GRACE_SEC
		if not await await_input_ack(event["ack_id"], limit):
			return error(-32000, "The key press was sent, but the game did not confirm its release within %.1fs" % limit, {
				"event": event,
				"hold_supported": true,
				"suggestion": "The game may have stopped, be paused, or still be busy with earlier input. The key may still be held; send simulate_key with pressed=false to release it.",
			})
		return success({"sent": true, "event": event, "hold_supported": true, "released": true})
	# hold_supported tells the MCP server this addon releases held keys
	# itself; an older addon lacks it, and the server then releases on a timer.
	return success({"sent": true, "event": event, "hold_supported": true})


## Types a text, and answers when the game has had it: with what got it.
func _type_text(params: Dictionary) -> Dictionary:
	if not str(params.get("keycode", "")).is_empty():
		return error_invalid_params("Nothing was sent: give either a keycode (one key) or a text, not both")
	for key: String in ["shift", "ctrl", "alt", "meta"]:
		if optional_bool(params, key, false):
			return error_invalid_params("Nothing was sent: a text is typed as it is, so it takes no %s. For a shortcut use keycode, e.g. KEY_A with ctrl." % key)
	if not optional_bool(params, "pressed", true) or params.has("hold_sec"):
		return error_invalid_params("Nothing was sent: a text is pressed and released by itself, so it takes neither pressed: false nor a duration")
	var events: Array = [{"type": "text", "text": params["text"]}]
	var problem: String = await find_problem(self, events)
	if not problem.is_empty():
		return error_invalid_params("Nothing was sent: " + problem)
	var ack_id := new_input_ack_id()
	var failed: Dictionary = await _write_payload({"sequence_events": events, "frame_delay": 1, "ack_id": ack_id, "watch_text": true})
	if not failed.is_empty():
		return failed
	var limit := _sequence_limit_sec(events, 1)
	if not await await_input_ack(ack_id, limit):
		return error(-32000, "The text was sent, but the game did not take all of it within %.0fs" % limit, {
			"suggestion": "The game may have stopped or be stalled. Look at the field before you send it again.",
		})
	return success({"sent": true, "characters": InputService.one_line_break(params["text"]).length()}.merged(await _what_had_the_focus(ack_id)))


## What had the focus while the text with this id was typed (typed_report() in the game).
func _what_had_the_focus(ack_id: String) -> Dictionary:
	var answer: Dictionary = await send_game_command("typed_report", {"id": ack_id}, 3.0)
	var report: Dictionary = {} if answer.has("error") else unwrap_game_result(answer)
	return report if report.has("focus") else {"note": "The game did not tell what had the focus. Look at the field to see whether the text is there."}


func _simulate_mouse_click(params: Dictionary) -> Dictionary:
	var blocked := guard_values(params, {"x": TYPE_FLOAT, "y": TYPE_FLOAT, "button": TYPE_INT})
	if not blocked.is_empty():
		return blocked
	var button: int = optional_int(params, "button", 1)  # MOUSE_BUTTON_LEFT
	var pressed: bool = optional_bool(params, "pressed", true)
	var double_click: bool = optional_bool(params, "double_click", false)
	var auto_release: bool = optional_bool(params, "auto_release", true)
	var x: float = optional_float(params, "x", 0.0)
	var y: float = optional_float(params, "y", 0.0)

	var press_event := {
		"type": "mouse_button",
		"button": button,
		"pressed": pressed,
		"double_click": double_click,
		"position": {"x": x, "y": y},
	}

	var problem: String = await find_problem(self, [press_event])
	if not problem.is_empty():
		return error_invalid_params("Nothing was sent: " + problem)

	# Auto-release: send press + release in sequence so UI buttons actually fire
	if pressed and auto_release:
		var release_event := press_event.duplicate()
		release_event["pressed"] = false
		var sequence_data := {
			"sequence_events": [press_event, release_event],
			"frame_delay": 1,
		}
		var write_err: Dictionary = await _write_payload(sequence_data)
		if not write_err.is_empty():
			return write_err
		return success({"sent": true, "event": press_event, "auto_release": true})

	var err: Dictionary = await _write_payload([press_event])
	if not err.is_empty():
		return err
	return success({"sent": true, "event": press_event})


func _simulate_mouse_move(params: Dictionary) -> Dictionary:
	var blocked := guard_values(params, {"x": TYPE_FLOAT, "y": TYPE_FLOAT, "relative_x": TYPE_FLOAT, "relative_y": TYPE_FLOAT, "button_mask": TYPE_INT})
	if not blocked.is_empty():
		return blocked
	var rel_x: float = optional_float(params, "relative_x", 0.0)
	var rel_y: float = optional_float(params, "relative_y", 0.0)
	var button_mask: int = optional_int(params, "button_mask", 0)
	var unhandled_explicit: bool = params.has("unhandled")
	var unhandled: bool = optional_bool(params, "unhandled", false)

	var event := {
		"type": "mouse_motion",
		"relative": {"x": rel_x, "y": rel_y},
		"button_mask": button_mask,
	}
	# Without a place the pointer stays where it is (see mcp_input_service.gd).
	var place := {}
	for axis: String in ["x", "y"]:
		if params.has(axis):
			place[axis] = optional_float(params, axis)
	if not place.is_empty():
		event["position"] = place
	# Auto-enable unhandled for drag motions (camera-pan use case) ONLY when
	# the caller did NOT explicitly pass an "unhandled" key. If they passed
	# one — true or false — honor it. This lets UI drag-and-drop tests opt
	# back into normal GUI dispatch by passing unhandled: false explicitly.
	if unhandled_explicit:
		event["unhandled"] = unhandled
	elif button_mask > 0:
		event["unhandled"] = true
	var write_result: Dictionary = await _send_event(event)
	if not write_result.is_empty():
		return write_result
	var out := {"sent": true, "event": event}
	if not place.is_empty():
		out["note"] = _MOUSE_NOTE
	return success(out)


## Viewport.get_mouse_position() asks the system where the real pointer is.
const _MOUSE_NOTE := "The game got the event (event.position). Code that asks get_global_mouse_position() or get_viewport().get_mouse_position() still gets the place of the real pointer when the game has a window: for a game that aims that way, run get_viewport().warp_mouse(Vector2(x, y)) with execute_game_script; it moves the person's pointer."


func _simulate_action(params: Dictionary) -> Dictionary:
	var result := require_string(params, "action")
	if result[1] != null:
		return result[1]
	var action_name: String = result[0]

	var blocked := guard_values(params, {"strength": TYPE_FLOAT})
	if not blocked.is_empty():
		return blocked
	var pressed: bool = optional_bool(params, "pressed", true)
	var strength: float = optional_float(params, "strength", 1.0)

	var event := {
		"type": "action",
		"action": action_name,
		"pressed": pressed,
		"strength": strength,
	}
	# As simulate_key: the game releases it, timed from when it got the press.
	var hold_sec: float = optional_float(params, "duration", 0.0)
	if params.has("duration"):
		if not pressed or is_nan(hold_sec) or hold_sec <= 0.0 or hold_sec > 600.0:
			return error_invalid_params("Nothing was sent: duration holds the action down, so it takes seconds (more than 0, up to 600) and no pressed: false")
		event["hold_sec"] = hold_sec
		event["ack_id"] = new_input_ack_id()
	var write_result: Dictionary = await _send_event(event)
	if not write_result.is_empty():
		return write_result
	if params.has("duration"):
		var limit := hold_sec + HOLD_ACK_GRACE_SEC
		if not await await_input_ack(event["ack_id"], limit):
			return error(-32000, "The action was pressed, but the game did not confirm its release within %.1fs" % limit, {
				"event": event,
				"suggestion": "The game may have stopped, be paused, or still be busy with earlier input. The action may still be held; send simulate_action with pressed=false to release it.",
			})
		event.erase("hold_sec")
		event.erase("ack_id")
		return success({"sent": true, "event": event, "held_sec": hold_sec, "released": true})
	var out := {"sent": true, "event": event}
	if pressed:
		out["held"] = true
		out["note"] = "The action stays pressed until simulate_action with pressed: false. Pressing it again before that is no new press for Input.is_action_just_pressed(). duration (e.g. 0.1) presses and releases in one call."
	return success(out)


func _simulate_sequence(params: Dictionary) -> Dictionary:
	if not params.has("events") or not params["events"] is Array:
		return error_invalid_params("Missing required parameter: events (Array)")

	var events: Array = params["events"]
	if events.is_empty():
		return error_invalid_params("Events array is empty")

	var frame_delay: int = optional_int(params, "frame_delay", 1)
	# ack_id and hold_sec are internal fields the addon sets itself; one
	# supplied by a caller would name a file the game then writes.
	var clean_events: Array = []
	for entry: Variant in events:
		if entry is Dictionary:
			var e: Dictionary = (entry as Dictionary).duplicate()
			e.erase("ack_id")
			e.erase("hold_sec")
			clean_events.append(e)
		else:
			clean_events.append(entry)
	events = clean_events

	for entry: Variant in events:
		# Typed iteration would raise on a non-Dictionary entry, and `as String`
		# raises on a non-String type — both abort before any response is sent.
		if not entry is Dictionary:
			return error_invalid_params("Each sequence event must be an object, got %s" % type_string(typeof(entry)))
		var event_data: Dictionary = entry
		if not event_data.has("type") or not event_data["type"] is String or (event_data["type"] as String).is_empty():
			return error_invalid_params("Invalid event in sequence: %s" % str(event_data))
		if event_data.get("meta") == true and event_data["type"] != "key":
			return error_invalid_params("Nothing was sent: meta (Cmd) works with events of the type 'key', not with '%s'." % event_data["type"])
		if frame_delay <= 0 and event_data["type"] == "wait":
			return error_invalid_params("Nothing was sent: with frame_delay 0 all events go out in one frame, so a 'wait' between them has no effect. Use a frame_delay of 1 or more.")
	var problem: String = await find_problem(self, events)
	if not problem.is_empty():
		return error_invalid_params("Nothing was sent: " + problem)

	# The game plays the sequence by itself. With wait_until_done this call
	# answers once the last event (or the pause after it) is over.
	var wait_until_done: bool = optional_bool(params, "wait_until_done", false)
	var ack_id := new_input_ack_id() if wait_until_done else ""
	var started_ms := Time.get_ticks_msec()
	var types := wait_until_done and events.any(func(e: Dictionary) -> bool: return e["type"] == "text")

	if frame_delay <= 0:
		# All events in one frame
		var flat_err: Dictionary = await _write_payload({"events": events, "ack_id": ack_id, "watch_text": types})
		if not flat_err.is_empty():
			return flat_err
	else:
		# Sequence with frame delay - game side handles timing
		var sequence_data := {
			"sequence_events": events,
			"frame_delay": frame_delay,
			"ack_id": ack_id,
			"watch_text": types,
		}
		var seq_err: Dictionary = await _write_payload(sequence_data)
		if not seq_err.is_empty():
			return seq_err

	var sent := {"sent": true, "event_count": events.size(), "frame_delay": frame_delay}
	if events.any(func(e: Dictionary) -> bool: return e.get("meta") == true):
		sent["meta"] = true  # an older add-on would send the keys without it, and the server says so
	if not wait_until_done:
		return success(sent)
	var limit := _sequence_limit_sec(events, frame_delay)
	if not await await_input_ack(ack_id, limit):
		return error(-32000, "The input was sent, but the game did not finish playing it within %.0fs" % limit, {
			"suggestion": "The game may have stopped or be stalled. Input of this sequence may still be held; release it with pressed=false.",
		})
	sent["completed"] = true
	sent["played_ms"] = Time.get_ticks_msec() - started_ms
	if types:
		sent.merge(await _what_had_the_focus(ack_id))
	return success(sent)


## How long a sequence may take: its frames at 10 per second, and 30 s for
## input that is still queued before it. The MCP server counts the same way
## (input-tools.ts) and waits a little longer.
func _sequence_limit_sec(events: Array, frame_delay: int) -> float:
	var frames := 0
	if frame_delay > 0:
		for entry: Dictionary in events:
			frames += frame_delay * (InputService.one_line_break(str(entry.get("text", ""))).length() * 2 if entry["type"] == "text" else 1)
			if str(entry["type"]) == "wait":
				frames += maxi(optional_int(entry, "frames", 30), 0)
	return minf(30.0 + frames / 10.0, 600.0)


## Writes one command payload for the running game's MCPInputService.
##
## The game polls this single file once per frame, reads it and deletes it.
## Two tool calls in quick succession (simulate_key then simulate_mouse_click)
## used to overwrite the first payload before the game had read it, silently
## dropping that input. Wait for the previous payload to be consumed first;
## if it is still there after the grace period (game paused, not running, or
## stalled), fail instead of overwriting it. A stale file left by a stopped
## game is removed when the next play starts.
func _write_payload(payload: Variant) -> Dictionary:
	# If the game has not read the previous payload (paused, stalled, not
	# running), overwriting it would silently drop that input, e.g. a key
	# release, leaving the key held. Refuse instead.
	if is_debugger_paused():
		return error(-32000, "Nothing was sent: the debugger has stopped the game, at a script error or a breakpoint", {
			"suggestion": "See get_editor_errors, fix the script and start the scene again.",
		})
	return await write_input_payload(payload)
