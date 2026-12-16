@tool
extends "res://addons/godot_mcp/commands/base_command.gd"

const InputService := preload("res://addons/godot_mcp/mcp_input_service.gd")
const COMMANDS_PATH := "user://mcp_input_commands"
## How long to wait for the game to consume the previous payload.
const COMMAND_CONSUME_TIMEOUT_SEC := 1.0
## Extra time, beyond the hold itself, for a held key to reach the front of
## the game's input queue and be released.
const HOLD_ACK_GRACE_SEC := 30.0


func get_commands() -> Dictionary:
	return {
		"simulate_key": _simulate_key,
		"simulate_mouse_click": _simulate_mouse_click,
		"simulate_mouse_move": _simulate_mouse_move,
		"simulate_action": _simulate_action,
		"simulate_sequence": _simulate_sequence,
	}


## What is wrong with these events, or "". An event that nothing in the game can
## react to must not be answered with "sent". host: a command object; the game
## is only asked about actions that the project does not have.
static func find_problem(host: Node, events: Array) -> String:
	var actions: Array = []
	for i in events.size():
		var event: Dictionary = events[i]
		var place := "event %d: " % (i + 1) if events.size() > 1 else ""
		match str(event.get("type", "")):
			"key":
				var key := str(event.get("keycode", ""))
				if InputService.keycode_from_name(key) == KEY_NONE:
					return "%sthere is no key '%s'. Use Godot's names, such as KEY_A, KEY_ENTER, KEY_LEFT or KEY_SPACE." % [place, key]
			"action":
				var action := str(event.get("action", ""))
				if not ProjectSettings.has_setting("input/" + action) and not action in actions:
					actions.append(action)
			"mouse_button", "mouse_motion", "wait":
				pass
			_:
				return "%sunknown type '%s'. Known: key, mouse_button, mouse_motion, action, wait." % [place, event.get("type", "")]
	if actions.is_empty():
		return ""
	var answer: Dictionary = await host.send_game_command("missing_actions", {"actions": actions}, 3.0)
	if answer.has("error"):
		return "the project's Input Map has no action '%s', and the game could not be asked whether it made one: %s" % [actions[0], answer["error"]["message"]]
	var missing: Array = host.unwrap_game_result(answer).get("missing", [])
	if missing.is_empty():
		return ""
	return "the Input Map has no action '%s'. See get_input_actions; set_input_action makes one, for a game that is started after that." % "', '".join(PackedStringArray(missing))


## One event, or an error when it cannot have an effect.
func _send_event(event: Dictionary) -> Dictionary:
	var problem: String = await find_problem(self, [event])
	if not problem.is_empty():
		return error_invalid_params("Nothing was sent: " + problem)
	return await _write_payload([event])


func _simulate_key(params: Dictionary) -> Dictionary:
	var result := require_string(params, "keycode")
	if result[1] != null:
		return result[1]
	var keycode: String = result[0]

	var pressed: bool = optional_bool(params, "pressed", true)
	var shift: bool = optional_bool(params, "shift", false)
	var ctrl: bool = optional_bool(params, "ctrl", false)
	var alt: bool = optional_bool(params, "alt", false)

	var event := {
		"type": "key",
		"keycode": keycode,
		"pressed": pressed,
		"shift": shift,
		"ctrl": ctrl,
		"alt": alt,
	}
	# hold_sec: the game releases the key itself this long after the press is
	# actually dispatched. Timing it on the MCP side instead breaks when the
	# press waits in the game's queue behind a running sequence: press and
	# release would then land one frame apart.
	var hold_sec: float = optional_float(params, "hold_sec", 0.0)
	if hold_sec > 0.0:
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


func _simulate_mouse_click(params: Dictionary) -> Dictionary:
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
	var x: float = optional_float(params, "x", 0.0)
	var y: float = optional_float(params, "y", 0.0)
	var rel_x: float = optional_float(params, "relative_x", 0.0)
	var rel_y: float = optional_float(params, "relative_y", 0.0)
	var button_mask: int = optional_int(params, "button_mask", 0)
	var unhandled_explicit: bool = params.has("unhandled")
	var unhandled: bool = optional_bool(params, "unhandled", false)

	var event := {
		"type": "mouse_motion",
		"position": {"x": x, "y": y},
		"relative": {"x": rel_x, "y": rel_y},
		"button_mask": button_mask,
	}
	# Auto-enable unhandled for drag motions (camera-pan use case) ONLY when
	# the caller did NOT explicitly pass an "unhandled" key. If they passed
	# one — true or false — honor it. This lets UI drag-and-drop tests opt
	# back into normal GUI dispatch by passing unhandled: false explicitly.
	if unhandled_explicit:
		event["unhandled"] = unhandled
	elif button_mask > 0:
		event["unhandled"] = true
	var write_result: Dictionary = await _write_payload([event])
	if not write_result.is_empty():
		return write_result
	return success({"sent": true, "event": event})


func _simulate_action(params: Dictionary) -> Dictionary:
	var result := require_string(params, "action")
	if result[1] != null:
		return result[1]
	var action_name: String = result[0]

	var pressed: bool = optional_bool(params, "pressed", true)
	var strength: float = optional_float(params, "strength", 1.0)

	var event := {
		"type": "action",
		"action": action_name,
		"pressed": pressed,
		"strength": strength,
	}
	var write_result: Dictionary = await _send_event(event)
	if not write_result.is_empty():
		return write_result
	return success({"sent": true, "event": event})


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

	if frame_delay <= 0:
		# All events in one frame
		var flat_err: Dictionary = await _write_payload({"events": events, "ack_id": ack_id})
		if not flat_err.is_empty():
			return flat_err
	else:
		# Sequence with frame delay - game side handles timing
		var sequence_data := {
			"sequence_events": events,
			"frame_delay": frame_delay,
			"ack_id": ack_id,
		}
		var seq_err: Dictionary = await _write_payload(sequence_data)
		if not seq_err.is_empty():
			return seq_err

	var sent := {"sent": true, "event_count": events.size(), "frame_delay": frame_delay}
	if not wait_until_done:
		return success(sent)
	var limit := _sequence_limit_sec(events, frame_delay)
	if not await await_input_ack(ack_id, limit):
		return error(-32000, "The input was sent, but the game did not finish playing it within %.0fs" % limit, {
			"suggestion": "The game may have stopped or be stalled. Input of this sequence may still be held; release it with pressed=false.",
		})
	sent["completed"] = true
	sent["played_ms"] = Time.get_ticks_msec() - started_ms
	return success(sent)


## How long a sequence may take: its frames at 10 per second, and 30 s for
## input that is still queued before it. The MCP server counts the same way
## (input-tools.ts) and waits a little longer.
func _sequence_limit_sec(events: Array, frame_delay: int) -> float:
	var frames := 0
	if frame_delay > 0:
		for entry: Dictionary in events:
			frames += frame_delay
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
