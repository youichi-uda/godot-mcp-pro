## Autoload injected by Godot MCP Pro plugin at runtime.
## Handles runtime game inspection: scene tree, node properties, frame capture, property monitoring.
extends Node

const CodeLines := preload("res://addons/godot_mcp/utils/code_lines.gd")
const InputService := preload("res://addons/godot_mcp/mcp_input_service.gd")
const RequestOwner := preload("res://addons/godot_mcp/utils/request_owner.gd")
const Pictures := preload("res://addons/godot_mcp/utils/pictures.gd")

const REQUEST_PATH := "user://mcp_game_request"
const RESPONSE_PATH := "user://mcp_game_response"
const GIVEN_UP_PATH := "user://mcp_game_given_up"  # the request the editor no longer waits for
const FIRST_FRAMES := 3  # drawn before the first picture shows the game

enum State { IDLE, CAPTURING_FRAMES, MONITORING, MOVING_TO, WATCHING_SIGNALS }

var _state := State.IDLE
var _requests := RequestOwner.new()
var _pending_command: bool = false  # Crash recovery flag
## While execute_script waits for code that uses `await`, no response exists
## yet and that is not a crash. Unix time until which the crash recovery
## leaves it alone: the request's own deadline, so code that dies inside an
## await is still reported once the editor has stopped waiting anyway.
## The scripts that still run: request id -> [until when the editor waits, their node].
var _scripts: Dictionary = {}
var _request_id: String = ""  # Echoed back so the editor can correlate replies
## pid of the editor that sent the current request, echoed in the response.
var _request_editor_pid := 0

# Frame capture state
var _capture_frames_remaining: int = 0
var _capture_frame_interval: int = 1
var _capture_frame_counter: int = 0
var _capture_starts_by: int = 0  # ticks; 0 when the first picture is taken
var _capture_half_res: bool = true
var _capture_folder: String = ""  # record_frames: where the pictures go
var _captured_images: Array = []  # Array of base64 strings
var _capture_node_path: String = ""  # Optional node to track per frame
var _capture_node_props: Array = []  # Properties to snapshot per frame
var _capture_frame_data: Array = []  # Array of per-frame node snapshots

# Recording state
var _recording := false
var _recording_events: Array = []
var _recording_start_msec: int = 0

# Monitor state
var _monitor_node_path: String = ""
var _monitor_properties: Array = []
var _monitor_frames_remaining: int = 0
var _monitor_frame_interval: int = 1
var _monitor_frame_counter: int = 0
var _monitor_timeline: Array = []  # Array of sample dicts

# Signal watch state
var _watch_nodes: Array = []  # Array of node paths being watched
var _watch_signal_filter: Array = []  # Optional signal name filter
var _watch_log: Array = []  # Array of {time_ms, node, signal, args}
var _watch_warnings: Array = []
var _watch_start_msec: int = 0
var _watch_duration_ms: int = 5000
var _watch_connections: Array = []  # Array of {node, signal, callable} for cleanup

# Move-to state
var _moveto_target: Vector3 = Vector3.ZERO
var _moveto_player: Node3D = null
var _moveto_camera_pivot: Node3D = null
var _moveto_arrival_radius: float = 1.5
var _moveto_timeout: float = 15.0
var _moveto_elapsed: float = 0.0
## Wall-clock start of the current move_to; its timeout must not stretch
## with Engine.time_scale (set_game_speed), or a slowed game keeps the
## injected movement keys held long after the editor has given up.
var _moveto_started_ms: int = 0
var _moveto_run: bool = false
var _moveto_look_at: bool = true
var _moveto_keys_held: Array = []  # Track injected keys for guaranteed release
var _moveto_from: Vector3 = Vector3.ZERO  # where the player was at the start
var _moveto_rest: Vector3 = Vector3.ZERO  # where it was when it last moved
var _moveto_still: float = 0.0  # seconds since then
var _moveto_walked: bool = false


## The running repro_record / repro_replay / run_smoke_test session, or null. See
## mcp_repro_session.gd and mcp_smoke_session.gd.
var repro: Node = null


## Before the main scene exists, so a recording starts with the first frame.
func _enter_tree() -> void:
	if not OS.has_feature("editor"):
		return
	# A replay runs in its own process and is named by the environment, a
	# recording runs in the game the editor starts and is named by a file.
	var path := OS.get_environment("GODOT_MCP_REPRO")
	if path.is_empty():
		path = "user://mcp_repro_request"
		if OS.has_environment("GODOT_MCP_HEADLESS_CHILD") or not FileAccess.file_exists(path):
			return
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	DirAccess.remove_absolute(path)
	if not parsed is Dictionary or Time.get_unix_time_from_system() > float(parsed.get("expires_unix", 0.0)):
		return
	var part := "smoke" if str(parsed.get("mode", "")) == "smoke" else "repro"
	var session: Node = load("res://addons/godot_mcp/mcp_%s_session.gd" % part).new()
	if session.setup(self, parsed):
		repro = session
		add_child(session)
	else:
		session.free()


## Game tools that change the running game. A recording notes them, because a
## replay only repeats input.
const _CHANGES_GAME := ["set_node_property", "execute_script", "set_game_speed"]


func _ready() -> void:
	# Editor-driven service only — disable it in exported builds rather than
	# stat'ing user:// every frame in players' games.
	if not OS.has_feature("editor") or OS.has_environment("GODOT_MCP_HEADLESS_CHILD"):
		process_mode = Node.PROCESS_MODE_DISABLED
		set_process(false)
		return
	process_mode = Node.PROCESS_MODE_ALWAYS


func _process(_delta: float) -> void:
	# Crash recovery: if a command was in progress but never wrote a response
	if _pending_command and _scripts.has(_request_id):
		# It awaits something: it did not crash. The code cannot be stopped from here.
		if _is_given_up():
			DirAccess.remove_absolute(GIVEN_UP_PATH)
			_pending_command = false
			_state = State.IDLE
		elif FileAccess.file_exists(REQUEST_PATH) and (not is_instance_valid(_scripts[_request_id][1]) or Time.get_unix_time_from_system() >= float(_scripts[_request_id][0])):
			# The editor gave up on it and asks for something else: an answer now
			# would be taken for the answer to that.
			_pending_command = false
			_state = State.IDLE
		elif not is_instance_valid(_scripts[_request_id][1]):
			_scripts.erase(_request_id)
			_state = State.IDLE
			_write_response({"error": "The code was cut off at an await: its node was freed with the scene that was running (did it change the scene?). What it did until then stays done, the rest was not run"})
		elif Time.get_unix_time_from_system() >= float(_scripts[_request_id][0]):
			_write_response({"error": "The code did not finish in time. It was NOT stopped: it still runs in the game, or waits for something that has not happened yet, and what comes after its await will still be done. Do not send the same code again now, it would run twice. Look at the game's state first; for code that takes longer give a longer timeout_sec (up to 120)"})
			_state = State.IDLE
	elif _pending_command and not FileAccess.file_exists(REQUEST_PATH) and not FileAccess.file_exists(_answer_path()):
		push_warning("[MCP] Recovered from crashed command — writing error response")
		_pending_command = false
		_state = State.IDLE
		# Signal editor plugin to auto-press debugger Continue
		var flag := FileAccess.open("user://mcp_debugger_continue", FileAccess.WRITE)
		if flag:
			flag.close()
		_write_response({"error": "Command crashed (runtime error). Check Godot debugger."})
		return

	match _state:
		State.IDLE:
			var text := _requests.read(REQUEST_PATH)
			if not text.is_empty():
				_handle_request(text)
		State.CAPTURING_FRAMES:
			_process_capture()
		State.MONITORING:
			_process_monitor()
		State.MOVING_TO:
			_process_move_to(_delta)
		State.WATCHING_SIGNALS:
			_process_watch_signals()


## The editor no longer waits for this request.
func _is_given_up() -> bool:
	return FileAccess.file_exists(GIVEN_UP_PATH) and FileAccess.get_file_as_string(GIVEN_UP_PATH) == _request_id


# ── Request handling ──────────────────────────────────────────────────────────

func _handle_request(text: String) -> void:
	var parsed = JSON.parse_string(text)
	if parsed == null or not parsed is Dictionary:
		_write_response({"error": "Invalid request JSON"})
		return

	# Abort any in-progress operation (an input recording is not one: it runs
	# until stop_recording, whatever else is called meanwhile)
	_state = State.IDLE
	_pending_command = true

	# Echoed back with the response so the editor can tell its own reply from
	# a late one belonging to a command that already timed out.
	_request_id = str(parsed.get("request_id", ""))
	if _is_given_up():
		if not FileAccess.file_exists(REQUEST_PATH):
			DirAccess.remove_absolute(GIVEN_UP_PATH)
		_pending_command = false
		return
	_request_editor_pid = int(parsed.get("editor_pid", 0)) if (parsed.get("editor_pid") is int or parsed.get("editor_pid") is float) else 0

	var command: String = parsed.get("command", "")
	var raw_params: Variant = parsed.get("params", {})
	var params: Dictionary = raw_params if raw_params is Dictionary else {}

	# The editor stops waiting at _mcp_expires_unix. A request read after
	# that (the game was stalled) must not run: nobody gets its result, and
	# input-injecting commands would act on their own.
	var expires: Variant = params.get("_mcp_expires_unix")
	if (expires is float or expires is int) and Time.get_unix_time_from_system() > float(expires):
		_write_response({"error": "Request expired before the game could handle it"})
		return

	if repro != null and command in _CHANGES_GAME:
		repro.note_tool(command)

	match command:
		"get_scene_tree":
			_cmd_get_scene_tree(params)
		"get_node_properties":
			_cmd_get_node_properties(params)
		"set_node_property":
			_cmd_set_node_property(params)
		"capture_frames":
			_cmd_capture_frames(params)
		"record_frames":
			_cmd_capture_frames(params, 600)
		"monitor_properties":
			_cmd_monitor_properties(params)
		"execute_script":
			_cmd_execute_script(params)
		"start_recording":
			_cmd_start_recording(params)
		"stop_recording":
			_cmd_stop_recording(params)
		"replay_recording":
			_cmd_replay_recording(params)
		"find_nodes_by_script":
			_cmd_find_nodes_by_script(params)
		"get_autoload":
			_cmd_get_autoload(params)
		"batch_get_properties":
			_cmd_batch_get_properties(params)
		"find_ui_elements":
			_cmd_find_ui_elements(params)
		"click_button_by_text":
			_cmd_click_button_by_text(params)
		"wait_for_node":
			_cmd_wait_for_node(params)
		"find_nearby_nodes":
			_cmd_find_nearby_nodes(params)
		"navigate_to":
			_cmd_navigate_to(params)
		"move_to":
			_cmd_move_to(params)
		"watch_signals":
			_cmd_watch_signals(params)
		"assert_node_state":
			_cmd_assert_node_state(params)
		"get_performance_monitors":
			_cmd_get_performance_monitors(params)
		"set_game_speed":
			_cmd_set_game_speed(params)
		"missing_actions":
			_cmd_missing_actions(params)
		"typed_report":
			var input_service := get_node_or_null("/root/MCPInputService")
			_write_response(input_service.call("typed_report", str(params.get("id", ""))) if input_service != null else {})
		_:
			_write_response({"error": "Unknown command: %s" % command})


# ── get_scene_tree ────────────────────────────────────────────────────────────

func _cmd_get_scene_tree(params: Dictionary) -> void:
	var root := get_tree().current_scene
	if root == null:
		_write_response({"error": "No current scene"})
		return

	var max_depth: int = params.get("max_depth", -1)
	var script_filter: String = params.get("script_filter", "")
	var type_filter: String = params.get("type_filter", "")
	var named_only: bool = params.get("named_only", false)

	var type_problem := _type_problem(type_filter)
	if not type_problem.is_empty():
		_write_response({"error": type_problem})
		return

	var has_filter: bool = not script_filter.is_empty() or not type_filter.is_empty() or named_only

	if has_filter:
		var tree: Variant = _build_filtered_node_tree(root, max_depth, script_filter, type_filter, named_only)
		if tree == null:
			_write_response({"tree": null, "message": "No nodes matched the filter"})
		else:
			_write_response({"tree": tree})
	else:
		var tree := _build_node_tree(root, max_depth)
		_write_response({"tree": tree})


func _build_node_tree(node: Node, max_depth: int, current_depth: int = 0) -> Dictionary:
	var result := {
		"name": node.name,
		"type": node.get_class(),
		"path": str(node.get_path()),
	}

	var script: Script = node.get_script()
	if script:
		result["script"] = script.resource_path

	if max_depth == -1 or current_depth < max_depth:
		var children: Array = []
		for child in node.get_children():
			children.append(_build_node_tree(child, max_depth, current_depth + 1))
		if not children.is_empty():
			result["children"] = children

	return result


## Build a filtered tree. Returns null if this subtree has no matches.
func _build_filtered_node_tree(node: Node, max_depth: int, script_filter: String, type_filter: String, named_only: bool, current_depth: int = 0) -> Variant:
	var node_matches := _node_matches_filter(node, script_filter, type_filter, named_only)

	# Build children first to check if any descendant matches
	var matched_children: Array = []
	if max_depth == -1 or current_depth < max_depth:
		for child in node.get_children():
			var child_tree: Variant = _build_filtered_node_tree(child, max_depth, script_filter, type_filter, named_only, current_depth + 1)
			if child_tree != null:
				matched_children.append(child_tree)

	# Include this node if it matches or if any descendant matches
	if not node_matches and matched_children.is_empty():
		return null

	var result := {
		"name": node.name,
		"type": node.get_class(),
		"path": str(node.get_path()),
	}

	var script: Script = node.get_script()
	if script:
		result["script"] = script.resource_path

	if not matched_children.is_empty():
		result["children"] = matched_children

	return result


func _node_matches_filter(node: Node, script_filter: String, type_filter: String, named_only: bool) -> bool:
	if named_only and (node.name as String).begins_with("@"):
		return false
	if not type_filter.is_empty() and not _is_type(node, type_filter):
		return false
	if not script_filter.is_empty():
		var script: Script = node.get_script()
		if script == null:
			return false
		if not script.resource_path.to_lower().contains(script_filter.to_lower()):
			return false
	return true


# ── Properties ────────────────────────────────────────────────────────────────

## utils/property_parser.gd. Loaded when it is needed: an exported game loads
## this service too, and has to start without the rest of the add-on.
func _parser() -> Variant:
	return load("res://addons/godot_mcp/utils/property_parser.gd")


## "material:albedo_color:r" -> [the material, "albedo_color:r"]: the last object
## on the way, and the rest of the path.
func _locate(node: Object, property: String) -> Array:
	var parts := property.split(":", false)
	var holder := node
	while parts.size() > 1:
		var inner: Variant = holder.get(parts[0])
		if typeof(inner) != TYPE_OBJECT or not is_instance_valid(inner):
			break
		holder = inner
		parts = parts.slice(1)
	return [holder, ":".join(parts)]


## A property, or a part of one such as "position:x": {found, value}.
func _read_property(node: Object, property: String) -> Dictionary:
	var spot := _locate(node, property)
	var holder: Object = spot[0]
	var path: String = spot[1]
	if not path.get_slice(":", 0) in holder:
		return {"found": false, "value": null}
	if not ":" in path:
		return {"found": true, "value": holder.get(path)}
	var value: Variant = holder.get_indexed(NodePath(path))
	return {"found": value != null, "value": value}


func _no_property(node: Node, property: String) -> String:
	return "%s (%s) has no property '%s'" % [node.get_path(), node.get_class(), property]


## The named properties, or all that the Inspector shows: {properties}, and
## `not_found` with the names that this node does not have.
func _read_properties(node: Node, names: Array) -> Dictionary:
	var props := {}
	var not_found: Array = []
	for prop_name: Variant in names:
		var read := _read_property(node, str(prop_name))
		if read["found"]:
			props[str(prop_name)] = _serialize_value(read["value"])
		else:
			not_found.append(str(prop_name))
	if names.is_empty():
		for prop_info in node.get_property_list():
			var prop_name: String = prop_info["name"]
			if prop_info["usage"] & PROPERTY_USAGE_EDITOR and not prop_name.begins_with("_") and prop_name != "script":
				props[prop_name] = _serialize_value(node.get(prop_name))
	var result := {"properties": props}
	if not not_found.is_empty():
		result["not_found"] = not_found
	return result


# ── get_node_properties ───────────────────────────────────────────────────────

func _cmd_get_node_properties(params: Dictionary) -> void:
	var node_path: String = params.get("node_path", "")
	if node_path.is_empty():
		_write_response({"error": "node_path is required"})
		return

	var node := get_node_or_null(NodePath(node_path))
	if node == null:
		_write_response({"error": "Node not found: %s" % node_path})
		return

	var result := {
		"node_path": str(node.get_path()),
		"type": node.get_class(),
	}
	result.merge(_read_properties(node, params.get("properties", [])))
	_write_response(result)


# ── capture_frames ────────────────────────────────────────────────────────────

## record_frames passes a `folder`: the pictures are saved there, not sent.
func _cmd_capture_frames(params: Dictionary, most := 30) -> void:
	_pending_command = false  # Async command — don't trigger crash recovery
	var count: int = clampi(params.get("count", 5), 1, most)
	_capture_folder = str(params.get("folder", ""))
	if not _capture_folder.is_empty():
		# Two in the same second: each has its own folder.
		var wanted := _capture_folder
		var n := 1
		while DirAccess.dir_exists_absolute(_capture_folder):
			n += 1
			_capture_folder = "%s-%d" % [wanted, n]
		var err := DirAccess.make_dir_recursive_absolute(_capture_folder)
		if err != OK:
			_write_response({"error": "Cannot create %s: %s" % [_capture_folder, error_string(err)]})
			return
	var interval: int = maxi(params.get("frame_interval", 10), 1)
	_capture_half_res = params.get("half_resolution", true)

	# Optional node_data tracking
	_capture_node_path = ""
	_capture_node_props = []
	_capture_frame_data.clear()
	var node_data: Dictionary = params.get("node_data", {})
	if not node_data.is_empty():
		_capture_node_path = node_data.get("node_path", "")
		_capture_node_props = node_data.get("properties", [])

	_captured_images.clear()
	_capture_frames_remaining = count
	_capture_frame_interval = interval
	_capture_frame_counter = 0
	_state = State.CAPTURING_FRAMES
	# Right after the start nothing is drawn yet, and the first pictures would be
	# empty. A window that is minimized draws nothing at all, so not for long.
	_capture_starts_by = Time.get_ticks_msec() + 1500
	_capture_first_frame()


func _capture_first_frame() -> void:
	if Engine.get_frames_drawn() < FIRST_FRAMES and Time.get_ticks_msec() < _capture_starts_by:
		return
	_capture_starts_by = 0
	_capture_one_frame()


func _process_capture() -> void:
	var next_request := _requests.read(REQUEST_PATH)
	if not next_request.is_empty():
		_state = State.IDLE
		_handle_request(next_request)
		return

	if _capture_starts_by > 0:
		_capture_first_frame()
		return
	_capture_frame_counter += 1
	if _capture_frame_counter >= _capture_frame_interval:
		_capture_frame_counter = 0
		_capture_one_frame()


func _capture_one_frame() -> void:
	var viewport := get_viewport()
	if viewport == null:
		_finish_capture()
		return

	var image := viewport.get_texture().get_image()
	if image == null:
		_finish_capture()
		return

	if _capture_half_res:
		var new_size := image.get_size() / 2
		image.resize(new_size.x, new_size.y, Image.INTERPOLATE_BILINEAR)
	image = Pictures.as_shown(image, viewport)

	if _capture_folder.is_empty():
		_captured_images.append(Marshalls.raw_to_base64(image.save_png_to_buffer()))
	else:
		var path := _capture_folder.path_join("frame_%04d.png" % (_captured_images.size() + 1))
		var err := image.save_png(path)
		if err != OK:
			_state = State.IDLE
			_write_response({"error": "Cannot write %s: %s. %d pictures were saved before it." % [path, error_string(err), _captured_images.size()]})
			_captured_images.clear()
			return
		_captured_images.append(ProjectSettings.globalize_path(path))

	# Snapshot node properties if tracking
	if not _capture_node_path.is_empty() and not _capture_node_props.is_empty():
		var snap := {}
		var node := get_tree().root.get_node_or_null(_capture_node_path)
		if node:
			snap = _read_properties(node, _capture_node_props)["properties"]
		_capture_frame_data.append(snap)

	_capture_frames_remaining -= 1
	if _capture_frames_remaining <= 0:
		_finish_capture()


func _finish_capture() -> void:
	_state = State.IDLE
	if _captured_images.is_empty():
		_write_response({"error": "No picture could be taken: the game has no window (started with --headless), or it has not drawn anything yet"})
		return
	var viewport := get_viewport()
	var w := 0
	var h := 0
	if viewport:
		var size := viewport.get_visible_rect().size
		if _capture_half_res:
			size /= 2
		w = int(size.x)
		h = int(size.y)

	var response := {
		"files" if not _capture_folder.is_empty() else "frames": _captured_images,
		"count": _captured_images.size(),
		"width": w,
		"height": h,
		"half_resolution": _capture_half_res,
	}
	if not _capture_folder.is_empty():
		response["directory"] = ProjectSettings.globalize_path(_capture_folder)
	if not _capture_frame_data.is_empty():
		response["frame_data"] = _capture_frame_data
	_write_response(response)
	_captured_images.clear()
	_capture_frame_data.clear()


# ── monitor_properties ────────────────────────────────────────────────────────

func _cmd_monitor_properties(params: Dictionary) -> void:
	_pending_command = false  # Async command — don't trigger crash recovery
	_monitor_node_path = params.get("node_path", "")
	_monitor_properties = params.get("properties", [])
	if _monitor_node_path.is_empty() or _monitor_properties.is_empty():
		_write_response({"error": "node_path and properties are required"})
		return

	var node := get_node_or_null(NodePath(_monitor_node_path))
	if node == null:
		_write_response({"error": "Node not found: %s" % _monitor_node_path})
		return
	for prop_name: Variant in _monitor_properties:
		if not _read_property(node, str(prop_name))["found"]:
			_write_response({"error": _no_property(node, str(prop_name))})
			return

	var frame_count: int = clampi(params.get("frame_count", 60), 1, 600)
	var interval: int = maxi(params.get("frame_interval", 1), 1)

	_monitor_timeline.clear()
	_monitor_frames_remaining = frame_count
	_monitor_frame_interval = interval
	_monitor_frame_counter = 0
	_state = State.MONITORING
	_sample_one_frame()


func _process_monitor() -> void:
	var next_request := _requests.read(REQUEST_PATH)
	if not next_request.is_empty():
		_state = State.IDLE
		_handle_request(next_request)
		return

	_monitor_frame_counter += 1
	if _monitor_frame_counter >= _monitor_frame_interval:
		_monitor_frame_counter = 0
		_sample_one_frame()


func _sample_one_frame() -> void:
	var sample: Dictionary = {}
	var node := get_node_or_null(NodePath(_monitor_node_path))

	if node == null:
		for prop_name: String in _monitor_properties:
			sample[prop_name] = null
	else:
		for prop_name: String in _monitor_properties:
			sample[prop_name] = _serialize_value(_read_property(node, prop_name)["value"])

	_monitor_timeline.append(sample)

	_monitor_frames_remaining -= 1
	if _monitor_frames_remaining <= 0:
		_finish_monitor()


func _finish_monitor() -> void:
	_state = State.IDLE
	_write_response({
		"node_path": _monitor_node_path,
		"properties": _monitor_properties,
		"samples": _monitor_timeline,
		"sample_count": _monitor_timeline.size(),
		"frame_interval": _monitor_frame_interval,
	})
	_monitor_timeline.clear()


# ── watch_signals ────────────────────────────────────────────────────────────

func _cmd_watch_signals(params: Dictionary) -> void:
	_pending_command = false  # Async command — don't trigger crash recovery

	if not params.has("node_paths") or not params["node_paths"] is Array:
		_write_response({"error": "node_paths array is required"})
		return

	var node_paths: Array = params["node_paths"]
	if node_paths.is_empty():
		_write_response({"error": "node_paths array is empty"})
		return

	_watch_signal_filter = params.get("signal_filter", []) if params.has("signal_filter") and params["signal_filter"] is Array else []
	_watch_duration_ms = clampi(params.get("duration_ms", 5000), 500, 30000)
	_watch_log.clear()
	_watch_warnings.clear()
	_watch_connections.clear()
	_watch_nodes = node_paths

	# Connect to signals on each node
	var connected_count: int = 0
	for path_value: Variant in node_paths:
		var node_path_str := str(path_value)
		var node := get_node_or_null(NodePath(node_path_str))
		if node == null:
			_watch_warnings.append("Node not found: %s" % node_path_str)
			continue

		var before := connected_count
		for sig_info: Dictionary in node.get_signal_list():
			var sig_name: String = sig_info["name"]
			# Apply filter if specified
			if not _watch_signal_filter.is_empty():
				var match_found := false
				for filter_str: String in _watch_signal_filter:
					if sig_name.contains(filter_str):
						match_found = true
						break
				if not match_found:
					continue

			# Create a callable matched to the signal's argument count
			var arg_count: int = sig_info["args"].size()
			var cb := _make_signal_callback(node_path_str, sig_name, arg_count)
			if cb.is_valid() and not node.is_connected(sig_name, cb):
				node.connect(sig_name, cb)
				_watch_connections.append({"node": node, "path": node_path_str, "signal": sig_name, "callable": cb})
				connected_count += 1
		if connected_count == before:
			_watch_warnings.append("%s has no signal that matches signal_filter" % node_path_str)

	if connected_count == 0:
		_write_response({"error": "Nothing can be watched. %s" % "; ".join(PackedStringArray(_watch_warnings))})
		return

	_watch_start_msec = Time.get_ticks_msec()
	_state = State.WATCHING_SIGNALS


func _on_signal_fired(node_path_str: String, sig_name: String, args: Array) -> void:
	var elapsed: int = Time.get_ticks_msec() - _watch_start_msec
	var entry: Dictionary = {
		"time_ms": elapsed,
		"node": node_path_str,
		"signal": sig_name,
	}
	if not args.is_empty():
		var serialized: Array = []
		for a: Variant in args:
			serialized.append(_serialize_value(a))
		entry["args"] = serialized
	_watch_log.append(entry)


func _make_signal_callback(node_path_str: String, sig_name: String, arg_count: int) -> Callable:
	var np := node_path_str
	var sn := sig_name
	match arg_count:
		0:
			return func() -> void: _on_signal_fired(np, sn, [])
		1:
			return func(a: Variant) -> void: _on_signal_fired(np, sn, [a])
		2:
			return func(a: Variant, b: Variant) -> void: _on_signal_fired(np, sn, [a, b])
		3:
			return func(a: Variant, b: Variant, c: Variant) -> void: _on_signal_fired(np, sn, [a, b, c])
		4:
			return func(a: Variant, b: Variant, c: Variant, d: Variant) -> void: _on_signal_fired(np, sn, [a, b, c, d])
		_:
			# For 5+ args, drop extra args and log without them
			var cb := func() -> void: _on_signal_fired(np, sn, [])
			return cb.unbind(arg_count)


func _process_watch_signals() -> void:
	# Check for abort (new request)
	var next_request := _requests.read(REQUEST_PATH)
	if not next_request.is_empty():
		_finish_watch_signals()
		_state = State.IDLE
		_handle_request(next_request)
		return

	var elapsed: int = Time.get_ticks_msec() - _watch_start_msec
	if elapsed >= _watch_duration_ms:
		_finish_watch_signals()


func _finish_watch_signals() -> void:
	_state = State.IDLE
	# Disconnect all watchers
	for conn: Dictionary in _watch_connections:
		# A node that was freed meanwhile cannot be cast, not even to look at it.
		var node: Variant = conn["node"]
		if not is_instance_valid(node):
			var gone := "%s was removed from the game while it was watched" % conn["path"]
			if not gone in _watch_warnings:
				_watch_warnings.append(gone)
		else:
			var sig_name: String = conn["signal"]
			var cb: Callable = conn["callable"]
			if node.is_connected(sig_name, cb):
				node.disconnect(sig_name, cb)
	_watch_connections.clear()

	var response := {
		"node_paths": _watch_nodes,
		"signal_filter": _watch_signal_filter,
		"duration_ms": _watch_duration_ms,
		"events": _watch_log,
		"event_count": _watch_log.size(),
	}
	if not _watch_warnings.is_empty():
		response["warnings"] = _watch_warnings.duplicate()
	_write_response(response)
	_watch_log.clear()


# ── set_node_property ─────────────────────────────────────────────────────────

func _cmd_set_node_property(params: Dictionary) -> void:
	var node_path: String = params.get("node_path", "")
	if node_path.is_empty():
		_write_response({"error": "node_path is required"})
		return

	var property: String = params.get("property", "")
	if property.is_empty():
		_write_response({"error": "property is required"})
		return

	if not params.has("value"):
		_write_response({"error": "value is required"})
		return

	var node := get_node_or_null(NodePath(node_path))
	if node == null:
		_write_response({"error": "Node not found: %s" % node_path})
		return

	var done := _assign_property(node, property, params["value"])
	if not done["ok"]:
		_write_response({"error": "%s. Nothing was changed." % done["error"]})
		return
	var result := {
		"node_path": str(node.get_path()),
		"property": property,
		"old_value": _serialize_value(done["old"]),
		"new_value": _serialize_value(done["value"]),
	}
	if not done["note"].is_empty():
		result["note"] = done["note"]
	var look_id := str(params.get("look_id", ""))
	if not look_id.replace("_", "").is_valid_int() or _is_same(result["old_value"], result["new_value"]):
		_write_response(result)
		return
	# Answered before the second look: the new value may halt the game or keep it
	# busy, and that it was set would then not be known.
	result["look_id"] = look_id
	_write_response(result)
	await _look_again(node, property, result, look_id)


## How long the editor waits for the second look, and the game takes for it.
const LOOK_AGAIN_MS := 600
const LOOK_PATH := "user://mcp_look_"


## A value that the game sets in every frame is gone at once. Writes down whether
## the old one is back after two frames, a moment that is not counted in a slow game.
func _look_again(node: Node, property: String, result: Dictionary, look_id: String) -> void:
	var started_ms := Time.get_ticks_msec()
	var frame := Engine.get_process_frames() + 2
	var tick := Engine.get_physics_frames() + 2
	while Engine.get_process_frames() < frame or Engine.get_physics_frames() < tick:
		await get_tree().process_frame
		if Time.get_ticks_msec() - started_ms > LOOK_AGAIN_MS / 2:
			break
	if Time.get_ticks_msec() - started_ms > LOOK_AGAIN_MS - 100:
		return
	var now := _read_property(node, property) if is_instance_valid(node) else {"found": false}
	var file := FileAccess.open(LOOK_PATH + look_id, FileAccess.WRITE)
	if file != null:
		file.store_string("back" if now["found"] and _is_same(_serialize_value(now["value"]), result["old_value"]) else "other")


## A text == a number would be a script error.
static func _is_same(a: Variant, b: Variant) -> bool:
	return typeof(a) == typeof(b) and a == b


## Sets a property, or a part of one ("position:x"), as assign() of
## property_parser.gd does: {ok, error, old, value, note}.
func _assign_property(node: Node, property: String, raw: Variant) -> Dictionary:
	var parser: Variant = _parser()
	var read := _read_property(node, property)
	if not read["found"]:
		return {"ok": false, "error": _no_property(node, property)}
	# "Vector2(8, 8) * 2" and "PI / 2" are expressions; the parser does not read them.
	var type := typeof(read["value"])
	# JSON only knows decimals: 5 arrives as 5.0, and a label would show that.
	if raw is float and type == TYPE_STRING and raw == floorf(raw):
		raw = "%d" % raw
	if raw is String and type != TYPE_NIL and not parser.convert_value(raw, type)["ok"]:
		var expression := Expression.new()
		if expression.parse(raw) == OK:
			var result: Variant = expression.execute([], null, false)
			if not expression.has_execute_failed() and result != null:
				raw = result
	var spot := _locate(node, property)
	var holder: Object = spot[0]
	var path: String = spot[1]
	if not ":" in path:
		return parser.assign(holder, path, raw, get_tree().root)
	var wanted: Dictionary = parser.convert_value(raw, type)
	if not wanted["ok"]:
		return {"ok": false, "error": "%s: %s" % [property, wanted["error"]]}
	holder.set_indexed(NodePath(path), wanted["value"])
	var now: Variant = holder.get_indexed(NodePath(path))
	var done := {"ok": true, "error": "", "old": read["value"], "value": now, "note": ""}
	if not parser.is_same_value(wanted["value"], now):
		done["ok"] = not parser.is_same_value(read["value"], now)
		done["error"] = "'%s' did not take the value %s; it is still %s" % [property, wanted["value"], now]
		done["note"] = "'%s' was set to %s, but it is now %s" % [property, wanted["value"], now]
	return done


## Only for the checks of mcp_repro_session.gd; what is set goes through
## _assign_property().
func _parse_value_for_type(raw: Variant, target_type: int) -> Variant:
	if typeof(raw) == target_type:
		return raw

	# Handle Dictionary → Vector2/Vector3/Color conversion
	if raw is Dictionary:
		var dict: Dictionary = raw
		match target_type:
			TYPE_VECTOR3:
				return Vector3(
					float(dict.get("x", 0)),
					float(dict.get("y", 0)),
					float(dict.get("z", 0))
				)
			TYPE_VECTOR3I:
				return Vector3i(
					int(dict.get("x", 0)),
					int(dict.get("y", 0)),
					int(dict.get("z", 0))
				)
			TYPE_VECTOR2:
				return Vector2(
					float(dict.get("x", 0)),
					float(dict.get("y", 0))
				)
			TYPE_VECTOR2I:
				return Vector2i(
					int(dict.get("x", 0)),
					int(dict.get("y", 0))
				)
			TYPE_COLOR:
				return Color(
					float(dict.get("r", 0)),
					float(dict.get("g", 0)),
					float(dict.get("b", 0)),
					float(dict.get("a", 1))
				)
		return raw

	if raw is String:
		var raw_str: String = raw
		if raw_str.begins_with("#"):
			return Color.html(raw_str)

		var expr := Expression.new()
		var err := expr.parse(raw_str)
		if err == OK:
			var result: Variant = expr.execute()
			if not expr.has_execute_failed():
				return result
		return raw_str

	if raw is float and target_type == TYPE_INT:
		return int(raw)
	if raw is int and target_type == TYPE_FLOAT:
		return float(raw)

	return raw


# ── execute_script ────────────────────────────────────────────────────────────

func _cmd_execute_script(params: Dictionary) -> void:
	var code: String = params.get("code", "")
	if code.is_empty():
		_write_response({"error": "code is required"})
		return

	if CodeLines.split_functions(CodeLines.with_tabs(code))["nothing_to_run"]:
		_write_response({"error": CodeLines.NOTHING_TO_RUN})
		return
	var wrapped := build_execute_script_source(code)
	# Variables whose type could not be told: the editor saw why it did not compile.
	for one: Array in params.get("untyped", []):
		wrapped = CodeLines.without_inferred_type(wrapped, int(one[0]), str(one[1]))

	var script := GDScript.new()
	script.source_code = wrapped
	var err := script.reload()
	if err != OK:
		_write_response({"error": "Script compilation failed: %s" % error_string(err)})
		return

	var temp_node := Node.new()
	temp_node.set_script(script)
	get_tree().current_scene.add_child(temp_node)

	# Code that uses `await` makes run() a coroutine. Calling it without await
	# returned a function state at its first await, the node was freed while
	# the coroutine still ran, and the command broke. Awaiting the call waits
	# for the coroutine to finish; for code without await it returns at once.
	var output: Variant = null
	var request_id := _request_id
	var expires: Variant = params.get("_mcp_expires_unix")
	for id: String in _scripts.keys():
		if not is_instance_valid(_scripts[id][1]):
			_scripts.erase(id)
	var earlier := _scripts.size()
	_scripts[request_id] = [float(expires) if (expires is float or expires is int) else Time.get_unix_time_from_system() + 10.0, temp_node]
	if temp_node.has_method("_mcp_run"):
		output = await temp_node._mcp_run()
	_scripts.erase(request_id)

	# The editor was told that this one takes too long, and maybe another request
	# arrived: answering now would hand this result to that request.
	if _request_id != request_id or not _pending_command:
		if is_instance_valid(temp_node):
			temp_node.queue_free()
		return
	if not is_instance_valid(temp_node):
		_write_response({"error": "The script's node was freed before the script finished (did the code free it or change the scene?)"})
		return
	var mcp_output: Array = temp_node.get("_mcp_output") if temp_node.get("_mcp_output") is Array else []
	temp_node.queue_free()

	var answer := {"output": mcp_output}
	# Code without a `return` gives its own output back: nothing new.
	if not (output is Array and is_same(output, mcp_output)):
		answer["return_value"] = str(output) if output != null else null
	if earlier > 0:
		answer["note"] = "%d earlier call%s of execute_game_script had not finished when this one started, so both may have changed the game." % [earlier, "" if earlier == 1 else "s"]
	_write_response(answer)


## Builds the GDScript that execute_game_script compiles: top-level `func`
## blocks of the caller's code go to class level, everything else into run().
## Static so the regression suite can check the generated source: the wrapper
## must not declare a member it never uses, which raised
## UNUSED_PRIVATE_CLASS_VARIABLE in the debugger on every call (issue #43).
static func build_execute_script_source(code: String) -> String:
	var parts := CodeLines.split_functions(CodeLines.with_tabs(code))

	var wrapped := _SOURCE_HEAD
	# The user's top-level functions at class level
	if not str(parts["functions"]).is_empty():
		wrapped += parts["functions"] + "\n\n"

	wrapped += "func _mcp_run() -> Variant:\n"
	wrapped += CodeLines.one_tab_more(parts["body"]) + "\n"
	wrapped += "\treturn _mcp_output\n"
	return wrapped


## Which line of the caller's code, from 1, a line of that source is. 0: none.
static func line_of_code(code: String, line: int) -> int:
	var parts := CodeLines.split_functions(CodeLines.with_tabs(code))
	var before := _SOURCE_HEAD.count("\n")
	if not str(parts["functions"]).is_empty():
		var functions: Array[int] = parts["function_lines"]
		if line > before and line <= before + functions.size():
			return functions[line - before - 1]
		before += functions.size() + 1
	before += 1  # func _mcp_run
	var body: Array[int] = parts["body_lines"]
	return body[line - before - 1] if line > before and line <= before + body.size() else 0


const _SOURCE_HEAD := """extends Node

var _mcp_output: Array = []

func _mcp_print(value: Variant) -> void:
	_mcp_output.append(str(value))

func _safe_get(node: Node, prop: String, default: Variant = null) -> Variant:
	if node == null:
		return default
	return node.get(prop) if prop in node else default

"""


# ── find_nodes_by_script ──────────────────────────────────────────────────────

func _cmd_find_nodes_by_script(params: Dictionary) -> void:
	var script_name: String = params.get("script", "")
	if script_name.is_empty():
		_write_response({"error": "'script' is required"})
		return

	var root := get_tree().current_scene
	if root == null:
		_write_response({"error": "No current scene"})
		return

	var prop_filter: Array = params.get("properties", [])
	var matches: Array = []
	_find_nodes_by_script_recursive(root, script_name.to_lower(), prop_filter, matches)

	_write_response({"nodes": matches, "count": matches.size()})


func _find_nodes_by_script_recursive(node: Node, script_filter: String, prop_filter: Array, results: Array) -> void:
	var script: Script = node.get_script()
	if script and script.resource_path.to_lower().contains(script_filter):
		var entry := {
			"name": node.name,
			"path": str(node.get_path()),
			"type": node.get_class(),
			"script": script.resource_path,
		}
		entry.merge(_read_properties(node, prop_filter))
		results.append(entry)

	for child in node.get_children():
		_find_nodes_by_script_recursive(child, script_filter, prop_filter, results)


# ── get_autoload ─────────────────────────────────────────────────────────────

func _cmd_get_autoload(params: Dictionary) -> void:
	var autoload_name: String = params.get("name", "")
	if autoload_name.is_empty():
		_write_response({"error": "'name' is required"})
		return

	var autoloads := PackedStringArray()
	for setting: Dictionary in ProjectSettings.get_property_list():
		if str(setting["name"]).begins_with("autoload/"):
			autoloads.append(str(setting["name"]).trim_prefix("autoload/"))
	var node := get_node_or_null(NodePath("/root/" + autoload_name))
	if not autoload_name in autoloads or node == null:
		_write_response({"error": "Autoload not found: %s.%s The project's autoloads: %s" % [autoload_name, " /root/%s is an ordinary node, see get_game_node_properties." % autoload_name if node != null else "", ", ".join(autoloads) if not autoloads.is_empty() else "none"]})
		return

	var result := {
		"name": autoload_name,
		"path": str(node.get_path()),
		"type": node.get_class(),
	}
	result.merge(_read_properties(node, params.get("properties", [])))
	var script: Script = node.get_script()
	if script:
		result["script"] = script.resource_path

	_write_response(result)


# ── batch_get_properties ─────────────────────────────────────────────────────

func _cmd_batch_get_properties(params: Dictionary) -> void:
	var nodes: Array = params.get("nodes", [])
	if nodes.is_empty():
		_write_response({"error": "'nodes' array is required"})
		return

	var results: Array = []
	for entry: Dictionary in nodes:
		var node_path: String = entry.get("path", "")
		var prop_filter: Array = entry.get("properties", [])

		if node_path.is_empty():
			results.append({"path": "", "properties": {}, "error": "Empty path"})
			continue

		var node := get_node_or_null(NodePath(node_path))
		if node == null:
			results.append({"path": node_path, "properties": {}, "error": "Node not found"})
			continue

		var result := {"path": node_path}
		result.merge(_read_properties(node, prop_filter))
		results.append(result)

	_write_response({"nodes": results, "count": results.size()})


# ── find_ui_elements ─────────────────────────────────────────────────────────

const UI_TYPES: Array[String] = ["Button", "CheckBox", "OptionButton", "Label", "RichTextLabel", "LineEdit", "TextEdit", "HSlider", "VSlider"]


## The engine class behind a type name, which may be a class_name of the project;
## "" when there is no such type.
func _native_class(type: String) -> String:
	if ClassDB.class_exists(type):
		return type
	for one: Dictionary in ProjectSettings.get_global_class_list():
		if str(one["class"]) == type:
			return str(one["base"]) if ClassDB.class_exists(one["base"]) else _native_class(one["base"])
	return ""


func _type_problem(type: String) -> String:
	return "There is no type '%s'" % type if not type.is_empty() and _native_class(type).is_empty() else ""


func _is_type(node: Node, type: String) -> bool:
	if node.is_class(type):
		return true
	var script: Script = node.get_script()
	while script != null:
		if str(script.get_global_name()) == type:
			return true
		script = script.get_base_script()
	return false


func _cmd_find_ui_elements(params: Dictionary) -> void:
	# From the root: an autoload can have an interface as well.
	var type_filter: String = params.get("type_filter", "")
	var problem := _type_problem(type_filter)
	if problem.is_empty() and not type_filter.is_empty() and not UI_TYPES.any(func(known: String) -> bool:
		var native := _native_class(type_filter)
		return ClassDB.is_parent_class(known, native) or ClassDB.is_parent_class(native, known)):
		problem = "This tool does not list nodes of type %s" % type_filter
	if not problem.is_empty():
		_write_response({"error": "%s. Types it lists: %s" % [problem, ", ".join(UI_TYPES)]})
		return
	var elements: Array = []
	_find_ui_recursive(get_tree().root, type_filter, elements)
	_write_response({"elements": elements, "count": elements.size()})


func _find_ui_recursive(node: Node, type_filter: String, results: Array) -> void:
	if node is Control and node.is_visible_in_tree():
		var ctrl: Control = node
		var written := ""
		var entry: Dictionary = {}
		var include := false

		if ctrl is OptionButton:
			var ob: OptionButton = ctrl
			entry["type"] = "OptionButton"
			written = ob.text
			entry["disabled"] = ob.disabled
			entry["selected"] = ob.selected
			include = true
		elif ctrl is CheckBox:
			var cb: CheckBox = ctrl
			entry["type"] = "CheckBox"
			written = cb.text
			entry["disabled"] = cb.disabled
			entry["checked"] = cb.button_pressed
			include = true
		elif ctrl is Button:
			var btn: Button = ctrl
			entry["type"] = "Button"
			written = btn.text
			entry["disabled"] = btn.disabled
			include = true
		elif ctrl is Label:
			var lbl: Label = ctrl
			entry["type"] = "Label"
			written = lbl.text
			include = true
		elif ctrl is RichTextLabel:
			entry["type"] = "RichTextLabel"
			entry["text"] = (ctrl as RichTextLabel).get_parsed_text().left(4000)
			include = true
		elif ctrl is LineEdit:
			var le: LineEdit = ctrl
			entry["type"] = "LineEdit"
			entry["text"] = le.secret_character.left(1).repeat(le.text.length()) if le.secret else le.text
			if le.secret:
				entry["secret"] = true
			entry["placeholder"] = _shown(le, le.placeholder_text)
			include = true
		elif ctrl is TextEdit:
			var te: TextEdit = ctrl
			entry["type"] = "TextEdit"
			entry["text"] = te.text.left(200)
			include = true
		elif ctrl is HSlider or ctrl is VSlider:
			var sl: Range = ctrl
			entry["type"] = "HSlider" if ctrl is HSlider else "VSlider"
			entry["value"] = sl.value
			entry["min"] = sl.min_value
			entry["max"] = sl.max_value
			include = true

		if not written.is_empty():
			entry["text"] = _shown(ctrl, written)
			if entry["text"] != written:
				entry["text_key"] = written
		elif not entry.has("text") and not entry.has("value"):
			entry["text"] = ""

		if include:
			if not type_filter.is_empty() and not _is_type(ctrl, type_filter):
				pass  # Skip non-matching types
			else:
				# Where it is on the screen, also with a camera or a moved layer.
				var rect := ctrl.get_global_transform_with_canvas() * Rect2(Vector2.ZERO, ctrl.size)
				var hidden_by := _why_not_seen(ctrl, rect, entry)
				if not hidden_by.is_empty():
					entry["on_screen"] = false
					entry["not_seen_because"] = hidden_by
				entry["name"] = str(ctrl.name)
				entry["path"] = str(ctrl.get_path())
				entry["rect"] = {
					"x": rect.position.x,
					"y": rect.position.y,
					"width": rect.size.x,
					"height": rect.size.y,
				}
				entry["center"] = {
					"x": rect.position.x + rect.size.x / 2.0,
					"y": rect.position.y + rect.size.y / 2.0,
				}
				results.append(entry)

	# The text and the buttons of a dialog are internal children.
	for child in node.get_children(node is AcceptDialog):
		_find_ui_recursive(child, type_filter, results)


## The text as the game shows it: buttons and labels translate theirs.
func _shown(control: Control, text: String) -> String:
	var context: Variant = control.get("translation_context")  # Godot 4.8
	return control.atr(text, context if context is StringName or context is String else &"")


## "" when a player sees it. What lies in front of it is not looked at.
func _why_not_seen(ctrl: Control, rect: Rect2, entry: Dictionary) -> String:
	var tiny := _is_tiny_headless(ctrl.get_viewport())
	if not tiny:
		if not ctrl.get_viewport().get_visible_rect().intersects(rect):
			return "outside the screen"
		rect = rect.intersection(ctrl.get_viewport().get_visible_rect())
	if ctrl is Label or ctrl is RichTextLabel:
		var count: int = ctrl.get("visible_characters")
		# The text of the entry may be cut at its end.
		var all := (ctrl as RichTextLabel).get_parsed_text() if ctrl is RichTextLabel else str(entry["text"])
		if count == 0 and not all.is_empty():
			return "none of its characters is shown yet"
		if count > 0 and count < ctrl.call("get_total_character_count"):  # a list has more in `all`
			entry["shown_text"] = all.right(count) if ctrl.get("visible_characters_behavior") == TextServer.VC_GLYPHS_RTL else all.left(count)
		elif all.length() > str(entry["text"]).length():
			entry["whole_text"] = all.left(50000)  # to look in, not for the answer
	var alpha := ctrl.self_modulate.a
	var part: CanvasItem = ctrl
	while part != null:
		alpha *= part.modulate.a
		if alpha < 0.02:
			return "transparent" if part == ctrl else "transparent, by %s" % part.get_path()
		if part.top_level:
			break
		part = part.get_parent() as CanvasItem
		if not tiny and part is Control and (part as Control).clip_contents:
			var frame := part.get_global_transform_with_canvas() * Rect2(Vector2.ZERO, (part as Control).size)
			rect = rect.intersection(frame)
			if rect.size.x < 1.0 or rect.size.y < 1.0:
				return "cut off by %s (scrolled away?)" % part.get_path()
	return ""


# ── click_button_by_text ─────────────────────────────────────────────────────

func _cmd_click_button_by_text(params: Dictionary) -> void:
	var text: String = params.get("text", "")
	var partial: bool = params.get("partial", true)
	if text.is_empty():
		_write_response({"error": "'text' is required"})
		return

	var hidden: Array[Button] = []
	var shown: Array[Button] = []
	_find_buttons(get_tree().root, text.to_lower().strip_edges(), partial, shown, hidden)
	if shown.is_empty():
		if hidden.is_empty():
			_write_response({"error": "No visible button found with text: '%s'" % text})
		else:
			_write_response({"error": "No visible button found with text: '%s'. %s is hidden." % [text, hidden[0].get_path()]})
		return
	# "Start" is the button Start, not Restart.
	var exact := shown.filter(func(b: Button) -> bool: return text.to_lower().strip_edges() in _button_texts(b))
	if not exact.is_empty():
		shown.assign(exact)

	var usable: Array[Button] = []
	var problems: PackedStringArray = []
	for one in shown:
		var problem := _why_not_clickable(one)
		if problem.is_empty():
			usable.append(one)
		else:
			problems.append("'%s' (%s) %s" % [_shown(one, one.text), one.get_path(), problem])
	if usable.is_empty():
		_write_response({"error": "Not clicked, a player could not press it: %s" % "; ".join(problems)})
		return
	if usable.size() > 1:
		var list := usable.map(func(b: Button) -> String: return "'%s' (%s) at %s" % [_shown(b, b.text), b.get_path(), _click_point(b)])
		_write_response({"error": "%d buttons fit '%s': %s. None was clicked. Give the whole text of one, or use simulate_mouse_click at its place." % [usable.size(), text, "; ".join(PackedStringArray(list))]})
		return

	var btn := usable[0]
	var center := _click_point(btn)
	var btn_text_value := _shown(btn, btn.text)
	var viewport := btn.get_viewport()

	# Capture button path before clicking — the click may trigger a scene
	# transition that removes the node from the tree.
	var btn_path := str(btn.get_path())
	if repro != null and _mouse_entry(viewport, center)[0] != get_tree().root:
		# A replay can only play input into the main window.
		repro.note_press(btn_path)

	# A real press and release, straight into the button's viewport: it arrives
	# at once, and check boxes and lists do what they do for a player.
	var reacted := [false]
	var watch := func() -> void: reacted[0] = true
	btn.pressed.connect(watch)
	_push_mouse(viewport, center, true)
	if is_instance_valid(viewport):
		_push_mouse(viewport, center, false)
	if is_instance_valid(btn):
		btn.pressed.disconnect(watch)
		if not reacted[0]:
			_write_response({"error": "'%s' (%s) did not react to the click. The game may be paused (see its process_mode), a window may be open in front of it, or the game took the click in _input()." % [btn_text_value, btn_path]})
			return

	# After the click, the node may have been freed due to scene transition.
	# Re-check before accessing any node properties.
	if not is_instance_valid(btn) or not btn.is_inside_tree():
		_write_response({
			"clicked": true,
			"button_text": btn_text_value,
			"button_path": btn_path,
			"position": {"x": center.x, "y": center.y},
			"note": "Button was removed from scene tree after click (likely a scene transition)",
		})
		return

	_write_response({
		"clicked": true,
		"button_text": _shown(btn, btn.text),
		"button_path": str(btn.get_path()),
		"position": {"x": center.x, "y": center.y},
	})


func _find_buttons(node: Node, text: String, partial: bool, shown: Array[Button], hidden: Array[Button]) -> void:
	if node is Button:
		var btn: Button = node
		if _button_texts(btn).any(func(one: String) -> bool: return one == text or (partial and one.contains(text))):
			(shown if btn.is_visible_in_tree() else hidden).append(btn)
	for child in node.get_children(node is AcceptDialog):
		_find_buttons(child, text, partial, shown, hidden)


## What a button says on the screen, and the key that it is translated from.
func _button_texts(btn: Button) -> Array[String]:
	return [_shown(btn, btn.text).to_lower().strip_edges(), btn.text.to_lower().strip_edges()]


## The middle of a control, in the coordinates of its viewport.
func _click_point(control: Control) -> Vector2:
	return control.get_global_transform_with_canvas() * (control.size / 2.0)


## Without a display a window has 64x64 pixels or less unless the game sets its
## size. Nothing can be said about the edges of the screen then.
func _is_tiny_headless(viewport: Viewport) -> bool:
	return DisplayServer.get_name() == "headless" and viewport is Window and (viewport as Window).size <= Vector2i(64, 64)


## "" when a click in the middle of the button would reach it.
func _why_not_clickable(btn: BaseButton) -> String:
	if btn.disabled:
		return "is disabled"
	var viewport := btn.get_viewport()
	var at := _click_point(btn)
	if not _is_tiny_headless(viewport) and not viewport.get_visible_rect().has_point(at):
		return "is outside the screen, at %s" % at
	# Move the mouse there and ask Godot which control is under it.
	_push_mouse(viewport, at)
	var top := viewport.gui_get_hovered_control()
	var over: Node = top
	while over != null and over != btn:
		# Only a child passes the click on to the button.
		if not over is Control or (over as Control).mouse_filter == Control.MOUSE_FILTER_STOP:
			over = null
		else:
			over = over.get_parent()
	if over == btn:
		return ""
	if top == null and _mouse_entry(viewport, at)[0] != get_tree().root:
		# Godot does not say it here. The click itself will show it.
		return ""
	if top == null:
		return "cannot be reached by the mouse at %s (cut off by its container, or behind a window)" % at
	return "is covered by %s" % top.get_path()


## Where a player's mouse input comes in: [viewport, position]. A SubViewport in
## a container gets it from the container, a window inside the game's window from
## the viewport that shows it.
func _mouse_entry(viewport: Viewport, at: Vector2) -> Array:
	while true:
		if viewport is SubViewport and viewport.get_parent() is SubViewportContainer:
			var container: SubViewportContainer = viewport.get_parent()
			var shrink := container.stretch_shrink if container.stretch else 1
			at = container.get_global_transform_with_canvas() * (viewport.get_final_transform() * at * shrink)
			viewport = container.get_viewport()
		elif viewport is Window and viewport.get_parent() != null and (viewport as Window).is_embedded():
			at = Vector2((viewport as Window).position) + viewport.get_final_transform() * at
			viewport = viewport.get_parent().get_viewport()
			while not viewport.gui_embed_subwindows and viewport.get_parent() != null:
				viewport = viewport.get_parent().get_viewport()
		else:
			break
	return [viewport, at]


## Mouse input for one viewport, in its own coordinates. Without `pressed` the
## mouse only moves there.
func _push_mouse(viewport: Viewport, at: Vector2, pressed: Variant = null) -> void:
	var entry := _mouse_entry(viewport, at)
	viewport = entry[0]
	at = entry[1]
	var event: InputEventMouse
	if pressed == null:
		event = InputEventMouseMotion.new()
	else:
		event = InputEventMouseButton.new()
		event.set("button_index", MOUSE_BUTTON_LEFT)
		event.set("pressed", pressed)
		event.button_mask = MOUSE_BUTTON_MASK_LEFT if pressed else 0
	event.device = _input_device_id("DEVICE_ID_MOUSE")
	event.position = at
	event.global_position = at
	if repro != null and viewport == get_tree().root:
		repro.note_injected(event, "push")
	viewport.push_input(event, true)


# ── wait_for_node ────────────────────────────────────────────────────────────

func _cmd_wait_for_node(params: Dictionary) -> void:
	_pending_command = false  # Async command — don't trigger crash recovery
	var node_path: String = params.get("node_path", "")
	if node_path.is_empty():
		_write_response({"error": "'node_path' is required"})
		return

	var timeout_sec: float = params.get("timeout", 5.0)
	var poll_interval: int = maxi(int(params.get("poll_frames", 5)), 1)

	# By the clock: frames are not always 60 per second.
	var deadline_ms := Time.get_ticks_msec() + int(timeout_sec * 1000.0)
	var request_id := _request_id

	while true:
		var node := get_node_or_null(NodePath(node_path))
		if node != null:
			var result := {
				"found": true,
				"node_path": str(node.get_path()),
				"type": node.get_class(),
				"name": str(node.name),
			}
			var script: Script = node.get_script()
			if script:
				result["script"] = script.resource_path
			_write_response(result)
			return
		if Time.get_ticks_msec() >= deadline_ms:
			break

		# Wait poll_interval frames
		for _f in poll_interval:
			await get_tree().process_frame
		# The editor has given up on this request and sent another one.
		if _request_id != request_id:
			return

	_write_response({
		"found": false,
		"node_path": node_path,
		"error": "Node not found after %.1fs" % timeout_sec,
	})


# ── find_nearby_nodes ─────────────────────────────────────────────────────────

func _cmd_find_nearby_nodes(params: Dictionary) -> void:
	var radius: float = float(params.get("radius", 20.0))
	var max_results: int = int(params.get("max_results", 10))
	var type_filter: String = params.get("type_filter", "")
	var group_filter: String = params.get("group_filter", "")

	# Resolve origin position
	var origin := Vector3.ZERO
	var position_param: Variant = params.get("position", null)
	if position_param is String:
		# node_path — use its global_position
		var origin_node := get_node_or_null(NodePath(position_param as String))
		if origin_node == null:
			_write_response({"error": "Origin node not found: %s" % position_param})
			return
		if origin_node is Node3D:
			origin = (origin_node as Node3D).global_position
		elif origin_node is Node2D:
			var pos2d: Vector2 = (origin_node as Node2D).global_position
			origin = Vector3(pos2d.x, pos2d.y, 0)
		else:
			_write_response({"error": "Origin node is not Node2D or Node3D: %s" % position_param})
			return
	elif position_param is Dictionary:
		var dict: Dictionary = position_param
		origin = Vector3(float(dict.get("x", 0)), float(dict.get("y", 0)), float(dict.get("z", 0)))
	else:
		_write_response({"error": "'position' is required (node_path string or {x,y,z} object)"})
		return
	var type_problem := _type_problem(type_filter)
	if not type_problem.is_empty():
		_write_response({"error": type_problem})
		return

	var root := get_tree().current_scene
	if root == null:
		_write_response({"error": "No current scene"})
		return

	# Collect all spatial nodes within radius
	var candidates: Array = []
	_find_nearby_recursive(root, origin, radius, type_filter, group_filter, candidates)

	# Sort by distance
	candidates.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return a["distance"] < b["distance"]
	)

	# Limit results
	var total := candidates.size()
	if total > max_results:
		candidates.resize(maxi(max_results, 0))

	var response := {
		"origin": {"x": origin.x, "y": origin.y, "z": origin.z},
		"radius": radius,
		"nodes": candidates,
		"count": candidates.size(),
		"total": total,
	}
	if total > candidates.size():
		response["truncated"] = true
	_write_response(response)


func _find_nearby_recursive(node: Node, origin: Vector3, radius: float, type_filter: String, group_filter: String, results: Array) -> void:
	var pos := Vector3.ZERO
	var is_spatial := false

	if node is Node3D:
		pos = (node as Node3D).global_position
		is_spatial = true
	elif node is Node2D:
		var pos2d: Vector2 = (node as Node2D).global_position
		pos = Vector3(pos2d.x, pos2d.y, 0)
		is_spatial = true

	if is_spatial:
		var diff := pos - origin
		var dist := diff.length()
		if dist <= radius:
			# Apply filters
			var passes := true
			if not type_filter.is_empty() and not _is_type(node, type_filter):
				passes = false
			if not group_filter.is_empty() and not node.is_in_group(group_filter):
				passes = false

			if passes:
				var entry: Dictionary = {
					"node_path": str(node.get_path()),
					"name": str(node.name),
					"type": node.get_class(),
					"distance": snappedf(dist, 0.01),
					"global_position": {"x": snappedf(pos.x, 0.01), "y": snappedf(pos.y, 0.01), "z": snappedf(pos.z, 0.01)},
					"direction": {"x": snappedf(diff.x, 0.01), "y": snappedf(diff.y, 0.01), "z": snappedf(diff.z, 0.01)},
				}
				var script: Script = node.get_script()
				if script:
					entry["script"] = script.resource_path
				results.append(entry)

	for child in node.get_children():
		_find_nearby_recursive(child, origin, radius, type_filter, group_filter, results)


# ── navigate_to ──────────────────────────────────────────────────────────────

func _cmd_navigate_to(params: Dictionary) -> void:
	# Resolve player position
	var player_path: String = params.get("player_path", "/root/Main/Player")
	var player := get_node_or_null(NodePath(player_path))
	if player == null:
		_write_response({"error": "Player not found: %s" % player_path})
		return

	var player_pos := Vector3.ZERO
	if player is Node3D:
		player_pos = (player as Node3D).global_position
	else:
		_write_response({"error": "Player is not Node3D: %s" % player_path})
		return

	# Resolve target position
	var target_param: Variant = params.get("target", null)
	var target_pos := Vector3.ZERO
	if target_param is String:
		var target_node := get_node_or_null(NodePath(target_param as String))
		if target_node == null:
			_write_response({"error": "Target node not found: %s" % target_param})
			return
		if target_node is Node3D:
			target_pos = (target_node as Node3D).global_position
		else:
			_write_response({"error": "Target is not Node3D: %s" % target_param})
			return
	elif target_param is Dictionary:
		var dict: Dictionary = target_param
		target_pos = Vector3(float(dict.get("x", 0)), float(dict.get("y", 0)), float(dict.get("z", 0)))
	else:
		_write_response({"error": "'target' is required (node_path string or {x,y,z} object)"})
		return

	# Calculate world direction (XZ plane for 3D movement)
	var world_dir := target_pos - player_pos
	var distance := world_dir.length()
	var flat_dir := Vector3(world_dir.x, 0, world_dir.z).normalized()

	# Find camera for relative direction
	var camera_path: String = params.get("camera_path", "")
	var camera: Camera3D = null
	if not camera_path.is_empty():
		camera = get_node_or_null(NodePath(camera_path)) as Camera3D
		if camera == null:
			_write_response({"error": "Camera not found, or not a Camera3D: %s" % camera_path})
			return
	else:
		# Auto-detect: find Camera3D in scene
		camera = get_viewport().get_camera_3d()

	var suggested_keys: Array = []
	var camera_yaw_delta: float = 0.0
	var camera_forward := Vector3.ZERO

	if camera != null:
		# Camera forward (XZ plane)
		camera_forward = -camera.global_basis.z
		var cam_flat := Vector3(camera_forward.x, 0, camera_forward.z).normalized()
		var cam_right := Vector3(-camera_forward.z, 0, camera_forward.x).normalized()

		if flat_dir.length() > 0.01:
			# Project target direction onto camera axes
			var forward_dot := flat_dir.dot(cam_flat)
			var right_dot := flat_dir.dot(cam_right)

			# Suggest keys based on dominant direction
			if forward_dot > 0.3:
				suggested_keys.append("KEY_W")
			elif forward_dot < -0.3:
				suggested_keys.append("KEY_S")
			if right_dot > 0.3:
				suggested_keys.append("KEY_D")
			elif right_dot < -0.3:
				suggested_keys.append("KEY_A")

			# Calculate yaw rotation needed to face target directly (W only)
			var angle_to_target := atan2(flat_dir.x, flat_dir.z)
			var cam_yaw := atan2(cam_flat.x, cam_flat.z)
			camera_yaw_delta = angle_to_target - cam_yaw
			# Normalize to [-PI, PI]
			while camera_yaw_delta > PI:
				camera_yaw_delta -= TAU
			while camera_yaw_delta < -PI:
				camera_yaw_delta += TAU

	# Estimate walk duration (rough: assume ~5 units/sec movement speed)
	var move_speed: float = float(params.get("move_speed", 5.0))
	var estimated_duration := distance / move_speed

	# Convert yaw delta to approximate mouse relative_x pixels
	# Typical: 400px mouse movement ≈ PI radians
	var mouse_sensitivity_scale: float = 400.0 / PI
	var suggested_mouse_x := -camera_yaw_delta * mouse_sensitivity_scale

	var response := {
		"distance": snappedf(distance, 0.01),
		"world_direction": {
			"x": snappedf(world_dir.x, 0.01),
			"y": snappedf(world_dir.y, 0.01),
			"z": snappedf(world_dir.z, 0.01),
		},
		"flat_direction": {
			"x": snappedf(flat_dir.x, 0.01),
			"z": snappedf(flat_dir.z, 0.01),
		},
		"suggested_keys": suggested_keys,
		"camera_rotation_delta": {
			"yaw_radians": snappedf(camera_yaw_delta, 0.001),
			"suggested_mouse_relative_x": snappedf(suggested_mouse_x, 1.0),
		},
		"estimated_duration": snappedf(estimated_duration, 0.1),
		"player_position": {"x": snappedf(player_pos.x, 0.01), "y": snappedf(player_pos.y, 0.01), "z": snappedf(player_pos.z, 0.01)},
		"target_position": {"x": snappedf(target_pos.x, 0.01), "y": snappedf(target_pos.y, 0.01), "z": snappedf(target_pos.z, 0.01)},
	}
	if camera == null:
		response["warning"] = "The game has no active Camera3D, so the keys and the rotation could not be worked out."
	_write_response(response)


# ── move_to ───────────────────────────────────────────────────────────────────

func _cmd_move_to(params: Dictionary) -> void:
	# Resolve player node
	var player_path: String = params.get("player_path", "/root/Main/Player")
	var player := get_node_or_null(NodePath(player_path))
	if player == null or not player is Node3D:
		_write_response({"error": "Player not found or not Node3D: %s" % player_path})
		return

	_moveto_player = player as Node3D

	# Resolve target position
	var target_param: Variant = params.get("target", null)
	if target_param is String:
		var target_node := get_node_or_null(NodePath(target_param as String))
		if target_node == null:
			_write_response({"error": "Target node not found: %s" % target_param})
			return
		if target_node is Node3D:
			_moveto_target = (target_node as Node3D).global_position
		else:
			_write_response({"error": "Target is not Node3D: %s" % target_param})
			return
	elif target_param is Dictionary:
		var dict: Dictionary = target_param
		_moveto_target = Vector3(float(dict.get("x", 0)), float(dict.get("y", 0)), float(dict.get("z", 0)))
	else:
		_write_response({"error": "'target' is required (node_path string or {x,y,z} object)"})
		return

	# Resolve camera pivot
	_moveto_camera_pivot = null
	var camera_path: String = params.get("camera_path", "")
	if not camera_path.is_empty():
		_moveto_camera_pivot = get_node_or_null(NodePath(camera_path)) as Node3D
		if _moveto_camera_pivot == null:
			_write_response({"error": "Camera not found, or not a Node3D: %s" % camera_path})
			return
	else:
		# Auto-detect: look for SpringArm3D child of player
		for child in _moveto_player.get_children():
			if child is SpringArm3D:
				_moveto_camera_pivot = child as Node3D
				break
		# Fallback: active Camera3D's parent, but not one that the player is
		# in: that is often the level, and all of it would turn.
		if _moveto_camera_pivot == null:
			var cam := get_viewport().get_camera_3d()
			if cam != null and cam.get_parent() is Node3D and not cam.get_parent().is_ancestor_of(_moveto_player):
				_moveto_camera_pivot = cam.get_parent() as Node3D

	# Read params
	_moveto_arrival_radius = float(params.get("arrival_radius", 1.5))
	_moveto_timeout = float(params.get("timeout", 15.0))
	# Finish (and release the movement keys) before the editor stops
	# waiting; it may have spent part of its budget queued behind another
	# game command.
	var expires: Variant = params.get("_mcp_expires_unix")
	if expires is float or expires is int:
		var left := float(expires) - Time.get_unix_time_from_system()
		_moveto_timeout = minf(_moveto_timeout, maxf(left - 1.5, 0.5))
	_moveto_run = bool(params.get("run", false))
	_moveto_look_at = bool(params.get("look_at_target", true))
	_moveto_elapsed = 0.0
	_moveto_started_ms = Time.get_ticks_msec()
	_moveto_keys_held.clear()
	_moveto_from = _moveto_player.global_position
	_moveto_rest = _moveto_from
	_moveto_still = 0.0
	_moveto_walked = false

	# Check if already at target
	var dist := _moveto_player.global_position.distance_to(_moveto_target)
	if dist <= _moveto_arrival_radius:
		_write_response({
			"success": true,
			"arrived": true,
			"final_distance": snappedf(dist, 0.01),
			"final_position": _serialize_value(_moveto_player.global_position),
			"target_position": _serialize_value(_moveto_target),
			"elapsed_time": 0.0,
		})
		return

	# Start walking — async state, don't trigger crash recovery
	_pending_command = false
	_state = State.MOVING_TO

	# Inject walk key
	_inject_key(KEY_W, true)
	if _moveto_run:
		_inject_key(KEY_SHIFT, true)


## How far the target may be above or below the player's origin: one of them is
## often on the ground and the other in the middle of a figure.
const MOVETO_HEIGHT := 2.0
## A player that has not walked at all and stands still for so many seconds does
## not know the W key. Once it has walked it may stand at a door or a wall.
const MOVETO_PATIENCE := 1.0
## Many games let nobody walk in their first seconds.
const MOVETO_GAME_BEGINS_MS := 5000


func _process_move_to(delta: float) -> void:
	# Check for abort (new command arrived)
	var next_request := _requests.read(REQUEST_PATH)
	if not next_request.is_empty():
		_finish_move_to(false, "Aborted by new command")
		_state = State.IDLE
		_handle_request(next_request)
		return

	_moveto_elapsed = (Time.get_ticks_msec() - _moveto_started_ms) / 1000.0

	# Timeout check
	if _moveto_elapsed >= _moveto_timeout:
		_finish_move_to(false, "Timeout after %.1fs" % _moveto_timeout + _moveto_advice())
		return

	# Safety: player freed
	if not is_instance_valid(_moveto_player):
		_finish_move_to(false, "Player node was freed")
		return

	var player_pos := _moveto_player.global_position
	var flat_target := Vector3(_moveto_target.x, player_pos.y, _moveto_target.z)
	var dist := player_pos.distance_to(flat_target)

	# Walking ends when the player is over or under the target.
	if dist <= _moveto_arrival_radius:
		var higher := _moveto_target.y - player_pos.y
		if absf(higher) <= maxf(_moveto_arrival_radius, MOVETO_HEIGHT):
			_finish_move_to(true, "Arrived")
		else:
			_finish_move_to(false, "The player stands %s the target, which is %.1f m %s. Walking cannot get it closer." % ["below" if higher > 0.0 else "above", absf(higher), "higher" if higher > 0.0 else "lower"])
		return

	if not _moveto_walked:
		if player_pos.distance_to(_moveto_rest) > 0.01:
			_moveto_rest = player_pos
			_moveto_still = 0.0
			_moveto_walked = Vector2(player_pos.x - _moveto_from.x, player_pos.z - _moveto_from.z).length() > 0.1
		else:
			# Seconds of the game when it runs slowly, and not those of a hitch.
			_moveto_still += minf(delta / maxf(Engine.time_scale, 1.0), 0.1)
			if _moveto_still >= MOVETO_PATIENCE and Time.get_ticks_msec() >= MOVETO_GAME_BEGINS_MS:
				_finish_move_to(false, "Stopped after %.1fs" % _moveto_elapsed + _moveto_advice())
				return

	# Rotate camera pivot toward target
	if _moveto_look_at and _moveto_camera_pivot != null and is_instance_valid(_moveto_camera_pivot):
		var dir := flat_target - player_pos
		if dir.length_squared() > 0.01:
			var target_yaw := atan2(-dir.x, -dir.z)
			# In the world: a pivot inside of a turned player has another
			# rotation.y. Straight up or down there is no direction to see.
			var back := _moveto_camera_pivot.global_basis.z
			var current_yaw := atan2(back.x, back.z) if Vector2(back.x, back.z).length() > 0.01 * back.length() else _moveto_camera_pivot.global_rotation.y
			# Lerp toward target yaw (~10 rad/s)
			var yaw_diff := target_yaw - current_yaw
			# Normalize to [-PI, PI]
			while yaw_diff > PI:
				yaw_diff -= TAU
			while yaw_diff < -PI:
				yaw_diff += TAU
			var max_step := 10.0 * delta
			var step := clampf(yaw_diff, -max_step, max_step)
			_moveto_camera_pivot.rotation.y += step


## What move_to did and what to try instead, or "" when the player got closer.
func _moveto_advice() -> String:
	if not is_instance_valid(_moveto_player):
		return ""
	var turned := "nothing was turned"
	if not _moveto_look_at:
		turned += " (look_at_target is false)"
	elif _moveto_camera_pivot != null and is_instance_valid(_moveto_camera_pivot):
		turned = "%s was turned toward the target" % _moveto_camera_pivot.get_path()
	else:
		turned += " (the player has no SpringArm3D, and the camera no parent that could be turned without the player and all else in it)"
	var did := "W%s was held and %s." % [" with Shift" if _moveto_run else "", turned]
	if not _moveto_walked:
		if get_tree().paused:
			return ": the player did not move from its place. The game is paused (get_tree().paused). " + did
		var actions: Array = InputMap.get_actions().map(func(a: StringName) -> String: return str(a)).filter(func(a: String) -> bool: return not a.begins_with("ui_") and not a.contains("/"))
		var names := "ui_up, ui_down, ui_left, ui_right"
		if not actions.is_empty():
			names = ", ".join(actions.slice(0, 15)) + (" and %d more" % (actions.size() - 15) if actions.size() > 15 else "")
		return ": the player did not move from its place. %s move_to can walk with the W key only. If this game uses other input, try simulate_action with a duration (actions: %s) or simulate_key. If something was in the way, or the player could not walk yet (countdown, dialog, cutscene), call move_to again when it can." % [did, names]
	var before := _moveto_from.distance_to(_moveto_target)
	if _moveto_look_at and _moveto_camera_pivot != null and _moveto_player.global_position.distance_to(_moveto_target) < before:
		return ""
	var nodes := [_moveto_player, get_viewport().get_camera_3d()].filter(func(n: Node3D) -> bool: return n != null and n != _moveto_camera_pivot).map(func(n: Node3D) -> String: return str(n.get_path()))
	return ". The player walked, but did not arrive; it was %.1f m away at the start. %s Call it again with camera_path: the node that gives the direction in this game, such as %s. Or steer with simulate_action or simulate_mouse_move." % [before, did, " or ".join(nodes)]


func _finish_move_to(success: bool, message: String) -> void:
	# Release all held keys
	_release_all_keys()
	_state = State.IDLE

	var final_pos := Vector3.ZERO
	var final_dist := 0.0
	if is_instance_valid(_moveto_player):
		final_pos = _moveto_player.global_position
		final_dist = final_pos.distance_to(_moveto_target)

	_write_response({
		"success": success,
		"arrived": success,
		"message": message,
		"final_distance": snappedf(final_dist, 0.01),
		"final_position": _serialize_value(final_pos),
		"target_position": _serialize_value(_moveto_target),
		"elapsed_time": snappedf(_moveto_elapsed, 0.01),
	})


## Device id that real keyboard / mouse events carry on the running engine
## (see mcp_input_service.gd): 16 / 32 on Godot 4.7+, 0 before. Looked up by
## name so this autoload still parses on 4.5/4.6.
static func _input_device_id(constant_name: String) -> int:
	if ClassDB.class_has_integer_constant("InputEvent", constant_name):
		return ClassDB.class_get_integer_constant("InputEvent", constant_name)
	return 0


func _inject_key(keycode: int, pressed: bool) -> void:
	var event := InputEventKey.new()
	event.device = _input_device_id("DEVICE_ID_KEYBOARD")
	event.keycode = keycode
	event.physical_keycode = keycode  # actions mapped to a physical key
	event.pressed = pressed
	_inject_event(event)
	if pressed:
		_moveto_keys_held.append(keycode)
	else:
		_moveto_keys_held.erase(keycode)


func _inject_event(event: InputEvent) -> void:
	if repro != null:
		repro.note_injected(event)
	Input.parse_input_event(event)


func _release_all_keys() -> void:
	for keycode: int in _moveto_keys_held.duplicate():
		var event := InputEventKey.new()
		event.device = _input_device_id("DEVICE_ID_KEYBOARD")
		event.keycode = keycode
		event.physical_keycode = keycode
		event.pressed = false
		_inject_event(event)
	_moveto_keys_held.clear()


# ── Recording ────────────────────────────────────────────────────────────────

func _cmd_start_recording(_params: Dictionary) -> void:
	if _recording:
		_write_response({"error": "A recording is already running, for %.1f s and with %d events so far. It goes on. Call stop_recording to get it before you start another one." % [(Time.get_ticks_msec() - _recording_start_msec) / 1000.0, _recording_events.size()]})
		return
	_recording_events.clear()
	_recording_start_msec = Time.get_ticks_msec()
	_recording = true
	set_process_input(true)
	_write_response({"recording": true, "message": "Recording started"})


func _cmd_stop_recording(_params: Dictionary) -> void:
	if not _recording:
		_write_response({"error": "Nothing is being recorded. Call start_recording first; a recording also ends when the game does."})
		return
	set_process_input(false)
	_recording = false
	var events := _recording_events.duplicate()
	var duration_ms := Time.get_ticks_msec() - _recording_start_msec
	_write_response({
		"recording": false,
		"events": events,
		"event_count": events.size(),
		"duration_ms": duration_ms,
	})


func _flush_input() -> void:
	if repro != null:
		repro.note_flush()
	Input.flush_buffered_events()


func _cmd_replay_recording(params: Dictionary) -> void:
	_pending_command = false  # Async command — don't trigger crash recovery
	var events: Array = params.get("events", [])
	if events.is_empty():
		_write_response({"error": "No events to replay"})
		return

	var speed: float = params.get("speed", 1.0)
	var request_id := _request_id
	var expires: Variant = params.get("_mcp_expires_unix")
	var until := float(expires) if (expires is float or expires is int) else INF
	var takes_ms := 0
	for event_data: Dictionary in events:
		takes_ms = maxi(takes_ms, int(event_data.get("time_ms", 0)))
	if Time.get_unix_time_from_system() + takes_ms / 1000.0 / speed > until:
		_write_response({"error": "Nothing was replayed: other commands took so long that it could not be played to its end any more. Try again."})
		return

	# Other input of this frame must reach the game in its own time, not with the
	# flushes below: at the beginning of a frame nothing waits in the buffer.
	await get_tree().process_frame
	var start_msec := Time.get_ticks_msec()
	var not_there := {}  # actions that the Input Map did not have at their moment
	var skipped := 0
	var played := 0
	var down := {}  # what is pressed -> the event that releases it
	for event_data: Dictionary in events:
		var delay_ms: int = event_data.get("time_ms", 0)
		var adjusted_delay := int(delay_ms / speed)

		while Time.get_ticks_msec() - start_msec < adjusted_delay and _request_id == request_id:
			await get_tree().process_frame

		# The editor has given up, and has said so: what comes now would be input
		# that nobody expects, or play the same recording twice.
		var late := Time.get_unix_time_from_system() - until
		if late > 0.0 or _request_id != request_id:
			for release: Dictionary in down.values():
				_inject_event(_reconstruct_event(release))
			_flush_input()
			if late < 1.5 and _request_id == request_id:
				_write_response({"error": "The replay was stopped after %d of %d events: the game was halted or too slow to play it in time. What was still pressed was released." % [played, events.size()]})
			return
		played += 1

		if event_data.get("type") == "action" and not InputMap.has_action(str(event_data.get("action", ""))):
			not_there[str(event_data.get("action", ""))] = true
			skipped += 1
			continue
		var event := _reconstruct_event(event_data)
		if event != null:
			_inject_event(event)
			# Each one arrives at once: it may be what makes the next action.
			_flush_input()
			if not event is InputEventMouseMotion:
				var what := str([event_data["type"], event_data.get("keycode"), event_data.get("physical_keycode"), event_data.get("button"), event_data.get("action")])
				if event.is_pressed():
					down[what] = event_data.merged({"pressed": false, "strength": 0.0}, true)
				else:
					down.erase(what)

	var names := "', '".join(PackedStringArray(not_there.keys()))
	if skipped == events.size():
		_write_response({"error": "Nothing was replayed: the game's Input Map has no action '%s'" % names})
		return
	var answer := {
		"replayed": true,
		"event_count": events.size() - skipped,
		"speed": speed,
	}
	if skipped > 0:
		answer["events_skipped"] = skipped
		answer["warning"] = "%d events were skipped: the game's Input Map had no action '%s' at their moment." % [skipped, names]
	_write_response(answer)


func _input(event: InputEvent) -> void:
	if not _recording:
		return

	var time_ms := Time.get_ticks_msec() - _recording_start_msec
	var data: Dictionary = {"time_ms": time_ms}

	if event is InputEventKey:
		var key: InputEventKey = event
		data["type"] = "key"
		data["keycode"] = OS.get_keycode_string(key.keycode) if key.keycode != 0 else ""
		data["physical_keycode"] = OS.get_keycode_string(key.physical_keycode) if key.physical_keycode != 0 else ""
		data["pressed"] = key.pressed
		data["shift"] = key.shift_pressed
		data["ctrl"] = key.ctrl_pressed
		data["alt"] = key.alt_pressed
		data["meta"] = key.meta_pressed
		data["unicode"] = key.unicode
		if key.echo:
			data["echo"] = true
	elif event is InputEventMouseButton:
		var mb: InputEventMouseButton = event
		data["type"] = "mouse_button"
		data["button"] = mb.button_index
		data["pressed"] = mb.pressed
		data["position"] = {"x": mb.position.x, "y": mb.position.y}
		data["double_click"] = mb.double_click
	elif event is InputEventMouseMotion:
		var mm: InputEventMouseMotion = event
		data["type"] = "mouse_motion"
		data["position"] = {"x": mm.position.x, "y": mm.position.y}
		data["relative"] = {"x": mm.relative.x, "y": mm.relative.y}
	elif event is InputEventAction:
		var act: InputEventAction = event
		data["type"] = "action"
		data["action"] = act.action
		data["pressed"] = act.pressed
		data["strength"] = act.strength
	else:
		return

	_recording_events.append(data)


## _input() gets mouse events in the coordinates of the view, parse_input_event()
## takes those of the window. They differ when the game scales its picture.
func _recorded_view() -> Transform2D:
	return get_viewport().get_final_transform() if is_inside_tree() else Transform2D.IDENTITY


func _recorded_point(data: Dictionary, key: String) -> Vector2:
	var point: Dictionary = data.get(key, {})
	return Vector2(point.get("x", 0.0), point.get("y", 0.0))


func _reconstruct_event(data: Dictionary) -> InputEvent:
	var type: String = data.get("type", "")
	match type:
		"key":
			var event := InputEventKey.new()
			event.device = _input_device_id("DEVICE_ID_KEYBOARD")
			var keycode_str: String = data.get("keycode", "")
			if not keycode_str.is_empty():
				event.keycode = OS.find_keycode_from_string(keycode_str)
			# Recorded separately; without it, actions mapped to a physical key
			# (the Input Map default) did not fire in a replay.
			var physical_str: String = data.get("physical_keycode", "")
			if not physical_str.is_empty():
				event.physical_keycode = OS.find_keycode_from_string(physical_str)
			else:
				event.physical_keycode = event.keycode
			event.pressed = data.get("pressed", true)
			event.shift_pressed = data.get("shift", false)
			event.ctrl_pressed = data.get("ctrl", false)
			event.alt_pressed = data.get("alt", false)
			event.meta_pressed = data.get("meta", false)
			event.echo = data.get("echo", false)
			# Recordings up to 1.30 have no character.
			if event.pressed:
				event.unicode = int(data["unicode"]) if data.has("unicode") else InputService.character_of(event.keycode, event.shift_pressed, event.ctrl_pressed, event.alt_pressed, event.meta_pressed)
			return event
		"mouse_button":
			var event := InputEventMouseButton.new()
			event.device = _input_device_id("DEVICE_ID_MOUSE")
			event.button_index = data.get("button", MOUSE_BUTTON_LEFT)
			event.pressed = data.get("pressed", true)
			event.double_click = data.get("double_click", false)
			event.position = _recorded_view() * _recorded_point(data, "position")
			event.global_position = event.position
			return event
		"mouse_motion":
			var event := InputEventMouseMotion.new()
			event.device = _input_device_id("DEVICE_ID_MOUSE")
			event.position = _recorded_view() * _recorded_point(data, "position")
			event.global_position = event.position
			event.relative = _recorded_view().basis_xform(_recorded_point(data, "relative"))
			event.screen_relative = event.relative
			return event
		"action":
			var event := InputEventAction.new()
			event.action = data.get("action", "")
			event.pressed = data.get("pressed", true)
			event.strength = data.get("strength", 1.0)
			return event
	return null


# ── Helpers ───────────────────────────────────────────────────────────────────

## Every editor has its own, so that the game of one never touches an answer for another
## that shares user://.
func _answer_path() -> String:
	return RESPONSE_PATH if _request_editor_pid == 0 else "%s_%d" % [RESPONSE_PATH, _request_editor_pid]


func _write_response(data: Dictionary) -> void:
	_pending_command = false
	var path := _answer_path()
	if not _request_id.is_empty() or _request_editor_pid != 0:
		data = data.duplicate()
		if not _request_id.is_empty():
			data["request_id"] = _request_id
		# Lets cleanup in an editor tell its own pending reply from another's.
		if _request_editor_pid != 0:
			data["editor_pid"] = _request_editor_pid
	var json := JSON.stringify(data)
	# Publish atomically (temp file + rename) so the editor, which polls for
	# this file, never reads it half-written.
	var tmp := "%s.tmp_%d" % [path, Time.get_ticks_usec()]
	var file := FileAccess.open(tmp, FileAccess.WRITE)
	if file:
		file.store_string(json)
		file.close()
		# Publish under the channel lock the editor's cleanup uses (see
		# base_command.gd), so a cleanup that has verified ownership cannot
		# then delete this new response. Bounded wait; publish anyway after
		# it, since an unanswered editor is worse than a rare race.
		var lock_dir := ProjectSettings.globalize_path(path + ".lock")
		var from := ProjectSettings.globalize_path(tmp)
		var to := ProjectSettings.globalize_path(path)
		var without_lock := Time.get_ticks_msec() + 100
		# A virus scanner can have one of the two files open for a moment. Without the
		# answer the editor would say that the game did nothing.
		var give_up := Time.get_ticks_msec() + 1000
		var done := false
		while not done:
			var last := Time.get_ticks_msec() > give_up
			var locked := DirAccess.make_dir_absolute(lock_dir) == OK
			if locked or Time.get_ticks_msec() > without_lock:
				if FileAccess.file_exists(path):
					DirAccess.remove_absolute(to)
				done = DirAccess.rename_absolute(from, to) == OK
			if locked:
				DirAccess.remove_absolute(lock_dir)
			if last and not done:
				DirAccess.remove_absolute(from)
				break
			if not done:
				OS.delay_msec(10)


# ── assert_node_state ─────────────────────────────────────────────────────────

func _cmd_assert_node_state(params: Dictionary) -> void:
	var node_path: String = params.get("node_path", "")
	if node_path.is_empty():
		_write_response({"error": "node_path is required"})
		return

	var property: String = params.get("property", "")
	if property.is_empty():
		_write_response({"error": "property is required"})
		return

	var node := get_node_or_null(NodePath(node_path))
	if node == null:
		_write_response({"error": "Node not found: %s" % node_path})
		return

	var read := _read_property(node, property)
	if not read["found"]:
		_write_response({"error": _no_property(node, property)})
		return
	var actual: Variant = read["value"]
	var expected: Variant = params.get("expected", null)
	var operator: String = params.get("operator", "eq")
	var passed: bool = false

	match operator:
		"eq":
			passed = _equals(actual, expected)
		"neq":
			passed = not _equals(actual, expected)
		"gt", "lt", "gte", "lte":
			var a: Dictionary = _parser().convert_value(actual, TYPE_FLOAT)
			var b: Dictionary = _parser().convert_value(expected, TYPE_FLOAT)
			if not a["ok"] or not b["ok"]:
				_write_response({"error": "'%s' needs two numbers, but '%s' is %s and expected is %s" % [operator, property, actual, expected]})
				return
			match operator:
				"gt": passed = a["value"] > b["value"]
				"lt": passed = a["value"] < b["value"]
				"gte": passed = a["value"] >= b["value"]
				"lte": passed = a["value"] <= b["value"]
		"contains":
			passed = _contains(actual, expected)
		"type_is":
			var type := typeof(actual)
			if expected is int or expected is float or str(expected).is_valid_int():
				passed = type == int(expected)
			else:
				passed = type_string(type) == str(expected) or (type == TYPE_OBJECT and is_instance_valid(actual) and actual.is_class(str(expected)))
		_:
			_write_response({"error": "Unknown operator: %s" % operator})
			return

	_write_response({
		"result": {
			"assertion": "node_state",
			"node_path": node_path,
			"property": property,
			"operator": operator,
			"expected": _serialize_value(expected),
			"actual": _serialize_value(actual),
			"passed": passed,
		}
	})


## `expected` comes from JSON: "Vector2(3, 4)" or {x, y} is a position there.
func _equals(actual: Variant, expected: Variant) -> bool:
	if str(actual) == str(expected):
		return true
	if (actual is int or actual is float) and (expected is int or expected is float):
		return actual == expected
	if typeof(actual) >= TYPE_ARRAY and expected is Array:
		if actual.size() != expected.size():
			return false
		for i in actual.size():
			if not _equals(actual[i], expected[i]):
				return false
		return true
	var wanted: Dictionary = _parser().convert_value(expected, typeof(actual))
	return wanted["ok"] and _parser().is_same_value(actual, wanted["value"])


## A list contains one of its items; everything else is searched as text, also a
## list of lists or objects.
func _contains(actual: Variant, expected: Variant) -> bool:
	if typeof(actual) < TYPE_ARRAY:
		return str(actual).contains(str(expected))
	for item: Variant in actual:
		if typeof(item) in [TYPE_OBJECT, TYPE_DICTIONARY] or typeof(item) >= TYPE_ARRAY:
			return str(actual).contains(str(expected))
		if _equals(item, expected):
			return true
	return false


# ── missing_actions ───────────────────────────────────────────────────────────

## Which of these actions the Input Map of the game does not have.
func _cmd_missing_actions(params: Dictionary) -> void:
	var missing: Array = []
	for action: Variant in params.get("actions", []):
		if not InputMap.has_action(str(action)):
			missing.append(str(action))
	_write_response({"missing": missing})


# ── get_performance_monitors ──────────────────────────────────────────────────

func _cmd_get_performance_monitors(_params: Dictionary) -> void:
	var monitors := {}
	monitors["fps"] = Performance.get_monitor(Performance.TIME_FPS)
	monitors["frame_time_msec"] = Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0
	monitors["physics_frame_time_msec"] = Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000.0
	monitors["navigation_process_msec"] = Performance.get_monitor(Performance.TIME_NAVIGATION_PROCESS) * 1000.0

	monitors["memory_static"] = Performance.get_monitor(Performance.MEMORY_STATIC)
	monitors["memory_static_max"] = Performance.get_monitor(Performance.MEMORY_STATIC_MAX)

	monitors["object_count"] = Performance.get_monitor(Performance.OBJECT_COUNT)
	monitors["object_resource_count"] = Performance.get_monitor(Performance.OBJECT_RESOURCE_COUNT)
	monitors["object_node_count"] = Performance.get_monitor(Performance.OBJECT_NODE_COUNT)
	monitors["object_orphan_node_count"] = Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)

	monitors["render_total_objects_in_frame"] = Performance.get_monitor(Performance.RENDER_TOTAL_OBJECTS_IN_FRAME)
	monitors["render_total_primitives_in_frame"] = Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME)
	monitors["render_total_draw_calls_in_frame"] = Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME)
	monitors["render_video_mem_used"] = Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED)

	monitors["physics_2d_active_objects"] = Performance.get_monitor(Performance.PHYSICS_2D_ACTIVE_OBJECTS)
	monitors["physics_2d_collision_pairs"] = Performance.get_monitor(Performance.PHYSICS_2D_COLLISION_PAIRS)
	monitors["physics_2d_island_count"] = Performance.get_monitor(Performance.PHYSICS_2D_ISLAND_COUNT)

	monitors["physics_3d_active_objects"] = Performance.get_monitor(Performance.PHYSICS_3D_ACTIVE_OBJECTS)
	monitors["physics_3d_collision_pairs"] = Performance.get_monitor(Performance.PHYSICS_3D_COLLISION_PAIRS)
	monitors["physics_3d_island_count"] = Performance.get_monitor(Performance.PHYSICS_3D_ISLAND_COUNT)

	monitors["navigation_active_maps"] = Performance.get_monitor(Performance.NAVIGATION_ACTIVE_MAPS)
	monitors["navigation_region_count"] = Performance.get_monitor(Performance.NAVIGATION_REGION_COUNT)
	monitors["navigation_agent_count"] = Performance.get_monitor(Performance.NAVIGATION_AGENT_COUNT)

	_write_response({"result": {"monitors": monitors, "process": "game"}})


# ── set_game_speed ────────────────────────────────────────────────────────────

## Bounds for Engine.time_scale. Below ~0.05 the game looks frozen and a test
## waiting on it just times out; far above 20 the physics step cap
## (max_physics_steps_per_frame) can no longer keep up, so physics silently
## runs slower than the requested scale.
const GAME_SPEED_MIN := 0.05
const GAME_SPEED_MAX := 20.0


## Reads or sets Engine.time_scale. Only time_scale is touched: changing
## physics_ticks_per_second would change the simulation itself (step size,
## collision tunnelling, jump heights) rather than just its speed.
func _cmd_set_game_speed(params: Dictionary) -> void:
	var previous := Engine.time_scale
	var response := {}
	var raw: Variant = params.get("scale", null)
	if raw != null:
		if not (raw is float or raw is int):
			_write_response({"error": "scale must be a number, got %s" % type_string(typeof(raw))})
			return
		var requested := float(raw)
		if is_nan(requested) or is_inf(requested):
			_write_response({"error": "scale must be a finite number"})
			return
		var applied := clampf(requested, GAME_SPEED_MIN, GAME_SPEED_MAX)
		Engine.time_scale = applied
		response["requested_scale"] = requested
		response["clamped"] = applied != requested
	response["time_scale"] = Engine.time_scale
	response["previous_time_scale"] = previous
	response["changed"] = raw != null
	response["physics_ticks_per_second"] = Engine.physics_ticks_per_second
	response["max_physics_steps_per_frame"] = Engine.max_physics_steps_per_frame
	response["allowed_range"] = [GAME_SPEED_MIN, GAME_SPEED_MAX]
	_write_response(response)


func _serialize_value(value: Variant) -> Variant:
	if value == null:
		return null
	match typeof(value):
		TYPE_VECTOR2:
			var v: Vector2 = value
			return {"x": v.x, "y": v.y}
		TYPE_VECTOR2I:
			var v: Vector2i = value
			return {"x": v.x, "y": v.y}
		TYPE_VECTOR3:
			var v: Vector3 = value
			return {"x": v.x, "y": v.y, "z": v.z}
		TYPE_VECTOR3I:
			var v: Vector3i = value
			return {"x": v.x, "y": v.y, "z": v.z}
		TYPE_RECT2:
			var r: Rect2 = value
			return {"x": r.position.x, "y": r.position.y, "width": r.size.x, "height": r.size.y}
		TYPE_COLOR:
			var c: Color = value
			return {"r": c.r, "g": c.g, "b": c.b, "a": c.a, "html": "#" + c.to_html()}
		TYPE_NODE_PATH:
			return str(value)
		TYPE_OBJECT:
			if value is Resource:
				var res: Resource = value
				return {"type": res.get_class(), "path": res.resource_path}
			return str(value)
		TYPE_ARRAY:
			var arr: Array = value
			var result: Array = []
			for item in arr:
				result.append(_serialize_value(item))
			return result
		TYPE_DICTIONARY:
			var dict: Dictionary = value
			var result: Dictionary = {}
			for key in dict:
				result[str(key)] = _serialize_value(dict[key])
			return result
		_:
			return value
