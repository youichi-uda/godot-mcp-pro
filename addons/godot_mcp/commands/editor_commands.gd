@tool
extends "res://addons/godot_mcp/commands/base_command.gd"

const RuntimeCommands := preload("res://addons/godot_mcp/commands/runtime_commands.gd")
const LintCommands := preload("res://addons/godot_mcp/commands/gdscript_lint_commands.gd")
const ScriptCommands := preload("res://addons/godot_mcp/commands/script_commands.gd")
const CodeLines := preload("res://addons/godot_mcp/utils/code_lines.gd")
const Pictures := preload("res://addons/godot_mcp/utils/pictures.gd")
const SceneTabs := preload("res://addons/godot_mcp/utils/scene_tabs.gd")
const ResourceCommands := preload("res://addons/godot_mcp/commands/resource_commands.gd")
const ProjectCommands := preload("res://addons/godot_mcp/commands/project_commands.gd")


func get_commands() -> Dictionary:
	return {
		"get_editor_errors": _get_editor_errors,
		"get_output_log": _get_output_log,
		"get_editor_screenshot": _get_editor_screenshot,
		"get_game_screenshot": _get_game_screenshot,
		"execute_editor_script": _execute_editor_script,
		"clear_output": _clear_output,
		"reload_plugin": _reload_plugin,
		"reload_project": _reload_project,
		"get_signals": _get_signals,
		"compare_screenshots": _compare_screenshots,
		"set_auto_dismiss": _set_auto_dismiss,
		"get_editor_camera": _get_editor_camera,
		"set_editor_camera": _set_editor_camera,
		"focus_node": _focus_node,
		"get_unsaved_state": _get_unsaved_state,
		"save_all": _save_all,
		"show_editor_dock": _show_editor_dock,
	}


func _get_editor_errors(params: Dictionary) -> Dictionary:
	var errors: Array = []
	var max_lines: int = optional_int(params, "max_lines", 50)
	if max_lines < 1:
		return error_invalid_params("max_lines must be 1 or more")

	# 1. Read from the editor's Output panel (EditorLog RichTextLabel)
	#    This captures runtime errors, warnings, and print output
	var older := 0
	var corrected := 0
	var times := {}  # line -> how often
	await _check_scripts_again()
	var log_text := _find_log_text()
	if log_text != null:
		var lines: PackedStringArray = log_text.get_parsed_text().split("\n")
		var start: int = maxi(0, lines.size() - max_lines)
		for i in lines.size():
			var line: String = lines[i]
			if line.contains("ERROR:") or line.contains("Parse Error") or line.contains("WARNING:"):
				if is_corrected_error(lines, i):
					corrected += 1
				elif i < start:
					older += 1
				else:
					line = line.strip_edges()
					times[line] = int(times.get(line, 0)) + 1
	for line: String in times:
		errors.append(line if times[line] == 1 else "%s (%d times)" % [line, times[line]])

	# 2. (Removed.) Earlier versions inferred "compile errors" from lines with a
	#    red-ish background in the first CodeEdit found under the ScriptEditor.
	#    That paired the focused tab's path with another tab's line numbers and
	#    text, and flagged warning highlights as errors (issue #40). Step 3 reads
	#    the analyzer panels of every open editor, which is the real source.
	var script_errors: Array = []
	var script_editor: ScriptEditor = EditorInterface.get_script_editor()

	# 3. Read from script editor error/warning panels (GDScript analyzer messages)
	#    Each open script editor has a VSplitContainer with two RichTextLabels:
	#    child[1] = warnings panel, child[2] = errors panel
	var analyzer_errors: Array = []
	if script_editor:
		# Paired through get_open_script_editor_pairs(): pairing the raw arrays
		# by index attributed messages to the wrong file after a text tab.
		for pair: Dictionary in get_open_script_editor_pairs():
			var editor_node: Node = pair["editor"]
			var script_path: String = pair["path"]
			var vsplit: VSplitContainer = null
			for c in editor_node.get_children():
				if c is VSplitContainer:
					vsplit = c as VSplitContainer
					break
			if vsplit == null:
				continue
			var children: Array = vsplit.get_children()
			# child[1] = warnings panel (RichTextLabel)
			if children.size() > 1 and children[1] is RichTextLabel:
				var text: String = (children[1] as RichTextLabel).get_parsed_text().strip_edges()
				if not text.is_empty():
					for line in text.split("\n"):
						var stripped: String = line.strip_edges()
						if stripped.is_empty() or stripped == "[Ignore]":
							continue
						# Remove leading "[Ignore]" prefix from warning lines
						stripped = stripped.trim_prefix("[Ignore]")
						var prefix: String = "WARNING: %s:" % script_path if not script_path.is_empty() else "WARNING: "
						analyzer_errors.append(prefix + stripped)
			# child[2] = errors panel (RichTextLabel)
			if children.size() > 2 and children[2] is RichTextLabel:
				var text: String = (children[2] as RichTextLabel).get_parsed_text().strip_edges()
				if not text.is_empty():
					for line in text.split("\n"):
						var stripped: String = line.strip_edges()
						if stripped.is_empty():
							continue
						var prefix: String = "SCRIPT ERROR: %s:" % script_path if not script_path.is_empty() else "SCRIPT ERROR: "
						analyzer_errors.append(prefix + stripped)

	# 4. Read from the debugger Errors tab (runtime errors/warnings)
	#    Path: ScriptEditorDebugger > TabContainer > "Errors" VBoxContainer > Tree
	var debugger_errors: Array = []
	var debugger := _find_script_editor_debugger()
	var stop := RuntimeCommands.read_stop(debugger)
	if not stop.is_empty():
		debugger_errors.append("DEBUGGER: the game is halted at %s:%d, in %s(): %s" % [stop["file"], stop["line"], stop["function"], stop["reason"]])
	var tree := RuntimeCommands.debugger_error_tree(debugger)
	var root_item: TreeItem = tree.get_root() if tree != null else null
	for item: TreeItem in (root_item.get_children() if root_item != null else []):
		var message := _tree_item_text(item)
		if not message.is_empty():
			debugger_errors.append("DEBUGGER: " + message)
		# The details of the error (source, stack trace)
		for detail: TreeItem in item.get_children():
			message = _tree_item_text(detail)
			if not message.is_empty():
				debugger_errors.append("DEBUGGER:   " + message)

	errors.append_array(script_errors)
	errors.append_array(analyzer_errors)
	errors.append_array(debugger_errors)
	var result := {"errors": errors, "count": errors.size()}
	var notes: PackedStringArray = []
	if older > 0:
		result["older_errors"] = older
		notes.append("Only the last %d lines of the Output panel were searched; the older ones have %d more errors and warnings. Raise max_lines to see them." % [max_lines, older])
	if corrected > 0:
		notes.append("Left out: %d older lines about scripts that compile by now." % corrected)
	if log_text == null:
		notes.append("The Output panel was not found, so errors printed there are missing.")
	if tree == null:
		notes.append("The debugger's list of errors was not found, so errors of the running game are missing.")
	if not notes.is_empty():
		result["note"] = " ".join(notes)
	return success(result)


## Scripts that a tool wrote and that did not compile then: what they needed may
## have come since (an autoload, a class, a scene).
func _check_scripts_again() -> void:
	if not _scripts_changed or _broken_scripts.is_empty():
		return
	_scripts_changed = false
	var scripts: Node = ScriptCommands.new()
	scripts.editor_plugin = editor_plugin
	scripts.without_reasons = true
	add_child(scripts)
	for path: String in _broken_scripts.keys().slice(0, 20):
		if FileAccess.file_exists(path):
			await scripts._validate_script({"path": path})
		else:
			_broken_scripts.erase(path)
	if is_instance_valid(scripts):
		scripts.queue_free()


func _tree_item_text(item: TreeItem) -> String:
	return ("%s %s" % [item.get_text(0).strip_edges(), item.get_text(1).strip_edges()]).strip_edges()


## The text of the Output panel, or null. By class: the node is only named
## "Output" in newer versions of Godot.
func _find_log_text() -> RichTextLabel:
	for panel in get_editor().get_base_control().find_children("*", "EditorLog", true, false):
		return _find_rtl(panel)
	return null


func _get_output_log(params: Dictionary) -> Dictionary:
	var max_lines: int = optional_int(params, "max_lines", 100)
	var filter: String = optional_string(params, "filter", "")
	if max_lines < 1:
		return error_invalid_params("max_lines must be 1 or more")
	var log_text := _find_log_text()
	if log_text == null:
		return error_internal("The Output panel was not found in this editor")

	# First the filter, then the last lines of what is left.
	var found: Array = []
	for line in log_text.get_parsed_text().split("\n"):
		if filter.is_empty() or line.contains(filter):
			found.append(line)
	var older := maxi(0, found.size() - max_lines)
	var result := {"lines": found.slice(older), "count": found.size() - older, "source": "output_panel"}
	if older > 0:
		result["older_lines"] = older
	return success(result)


func _find_rtl(node: Node, depth: int = 0) -> RichTextLabel:
	if depth > 6:
		return null
	if node is RichTextLabel:
		return node as RichTextLabel
	for child in node.get_children():
		var found: RichTextLabel = _find_rtl(child, depth + 1)
		if found:
			return found
	return null


func _get_editor_screenshot(params: Dictionary) -> Dictionary:
	var source := optional_string(params, "source", "editor").to_lower()
	if source not in ["editor", "viewport_3d", "viewport_2d"]:
		return error_invalid_params("source must be 'editor', 'viewport_3d' or 'viewport_2d'")
	var wrong := _guard_picture_path(params)
	if not wrong.is_empty():
		return wrong

	# Wait out a filesystem scan or an import progress dialog first, so the
	# capture does not show the "(Re)Importing Assets" dialog. An idle editor
	# is captured at once, without awaiting a frame.
	var wait_info := {}
	if optional_bool(params, "wait_for_idle", true):
		var state := get_editor_busy_state()
		if state["busy"]:
			var timeout_sec := clampf(optional_float(params, "idle_timeout_sec", 20.0), 0.0, 120.0)
			wait_info = await wait_for_editor_idle(timeout_sec, 0.5)

	var viewport: Viewport = null
	match source:
		"viewport_3d":
			viewport = EditorInterface.get_editor_viewport_3d(clampi(optional_int(params, "viewport_index", 0), 0, 3))
		"viewport_2d":
			viewport = EditorInterface.get_editor_viewport_2d()
		_:
			var base_control: Control = get_editor().get_base_control()
			if base_control == null:
				return error_internal("Could not access editor base control")
			viewport = base_control.get_viewport()
	if viewport == null:
		return error_internal("Could not access the %s viewport" % source)

	var texture: ViewportTexture = viewport.get_texture()
	if texture == null:
		return error_internal("Could not get viewport texture")

	var image: Image = texture.get_image()
	if image == null:
		return error_internal("Could not get image from viewport")
	image = Pictures.as_shown(image, viewport)

	var extra := {"source": source}
	if not wait_info.is_empty():
		extra["waited_for_idle_ms"] = wait_info["waited_ms"]
		if not wait_info["idle"]:
			extra["busy_at_capture"] = true
			extra["warning"] = "The editor was still scanning or importing when idle_timeout_sec ran out; the capture may show a progress dialog."

	var save_path: String = params.get("save_path", "")
	if save_path != "":
		var abs_path := _resolve_save_path(save_path)
		_make_folder_for(save_path)
		var err := image.save_png(abs_path)
		if err != OK:
			return error_internal("Failed to save screenshot: %s" % error_string(err))
		var saved := {
			"saved_path": save_path,
			"width": image.get_width(),
			"height": image.get_height(),
			"format": "png",
		}
		saved.merge(extra)
		return success(saved)

	var png_buffer := image.save_png_to_buffer()
	var base64 := Marshalls.raw_to_base64(png_buffer)

	var payload := {
		"image_base64": base64,
		"width": image.get_width(),
		"height": image.get_height(),
		"format": "png",
	}
	payload.merge(extra)
	return success(payload)


## The picture is a PNG: under the name of a script it would destroy that.
func _guard_picture_path(params: Dictionary) -> Dictionary:
	var path := optional_string(params, "save_path", "")
	return {} if path.is_empty() else guard_expected_extension(path, ["png"], "a PNG picture")


var _picture_seq := 0


func _get_game_screenshot(params: Dictionary) -> Dictionary:
	var wrong := _guard_picture_path(params)
	if not wrong.is_empty():
		return wrong
	var ei := get_editor()
	if not ei.is_playing_scene():
		return error(-32000, "No scene is currently playing", {"suggestion": "Use play_scene first"})

	# A halted game draws nothing, however long this waits.
	if is_debugger_paused():
		return await _no_screenshot_while_halted()

	# Communicate with the game process via file system
	var user_dir := get_game_user_dir()
	var request_path := user_dir + "/mcp_screenshot_request"
	# The picture has the id in its name, see mcp_screenshot_service.gd.
	_picture_seq += 1
	var id := "%d_%d_%d" % [OS.get_process_id(), Time.get_ticks_msec(), _picture_seq]
	var screenshot_path := user_dir + "/mcp_picture_%s.png" % id
	var view_path := user_dir + "/mcp_picture_%s.view" % id
	var request := JSON.stringify({"editor_pid": OS.get_process_id(), "request_id": id})
	var is_asked := func() -> bool: return FileAccess.file_exists(request_path) and FileAccess.get_file_as_string(request_path) == request

	# Not over a request of another call, or of another editor, that the game is about to
	# read. One that stays there is left over: every call waits 10 seconds at most for that.
	var session := _play_session_gen
	var there := FileAccess.get_file_as_string(request_path) if FileAccess.file_exists(request_path) else ""
	var sent := await publish_ipc_exclusive(request_path, request, Time.get_ticks_msec() + 11000, false, session)
	if sent == ERR_BUSY:
		if not there.is_empty():
			sent = await replace_left_over_ipc(request_path, there, request, Time.get_ticks_msec() + 2000)
		if sent == ERR_BUSY:  # another one came first. The server waits 30 seconds for this call.
			sent = await publish_ipc_exclusive(request_path, request, Time.get_ticks_msec() + 6000, false, session)
	if sent == ERR_BUSY:
		return error(-32000, "No screenshot: other calls were asking for one all the time", {"game_running": true, "suggestion": "Try again when they are through."})
	if sent == ERR_UNAVAILABLE:
		return _no_screenshot_of_that_game()
	if sent != OK:
		return error_internal("Could not create screenshot request file")

	# Poll for the screenshot file (max 3 seconds, 0.1s interval). A game that has
	# not read the request may still be loading: it gets more time.
	var attempts := 100
	var halted := false
	while attempts > 0:
		await get_tree().create_timer(0.1).timeout
		if FileAccess.file_exists(screenshot_path) or not ei.is_playing_scene() or session != _play_session_gen:
			break
		halted = is_debugger_paused()
		if halted:
			break
		attempts -= 1
		if not is_asked.call():
			attempts = mini(attempts, 30)

	var gone: bool = session != _play_session_gen or not ei.is_playing_scene()
	if session != _play_session_gen or not FileAccess.file_exists(screenshot_path):
		# Did the game read the request, and then make no picture?
		var was_read: bool = not is_asked.call()
		# Clean up request file if it still exists
		if not was_read:
			DirAccess.remove_absolute(request_path)
		if gone:
			return _no_screenshot_of_that_game()
		if halted:
			return await _no_screenshot_while_halted()
		return error(-32000, "Screenshot timed out: the game runs, but %s" % ("made no picture (a game without a window has none)" if was_read else "did not react within 10 seconds"), {
			"game_running": true,
			"suggestion": "Ensure the game is running and MCPScreenshot autoload is active" if was_read else "It may still be loading, or be busy in a long loop: try again in a few seconds. If that does not help, see get_editor_errors, and ensure the MCPScreenshot autoload is active.",
		})

	# Load the PNG file
	var image := Image.new()
	var err := image.load(screenshot_path)
	# The game may be writing it, or a virus scanner has it open for a moment.
	for _again in 20:
		if err == OK:
			break
		await get_tree().create_timer(0.05).timeout
		err = image.load(screenshot_path)
	if err != OK:
		DirAccess.remove_absolute(screenshot_path)
		return error_internal("Failed to load screenshot: %s" % error_string(err))

	# Clean up temp file
	DirAccess.remove_absolute(screenshot_path)
	var note := {}
	if FileAccess.file_exists(view_path):
		var places := _note_on_places(JSON.parse_string(FileAccess.get_file_as_string(view_path)), image.get_size())
		if not places.is_empty():
			note["note"] = places
		DirAccess.remove_absolute(view_path)

	var save_path_param: String = params.get("save_path", "")
	if save_path_param != "":
		var abs_path := _resolve_save_path(save_path_param)
		_make_folder_for(save_path_param)
		var save_err := image.save_png(abs_path)
		if save_err != OK:
			return error_internal("Failed to save screenshot: %s" % error_string(save_err))
		return success({
			"saved_path": save_path_param,
			"width": image.get_width(),
			"height": image.get_height(),
			"format": "png",
		}.merged(note))

	var png_buffer := image.save_png_to_buffer()
	var base64 := Marshalls.raw_to_base64(png_buffer)

	return success({
		"image_base64": base64,
		"width": image.get_width(),
		"height": image.get_height(),
		"format": "png",
	}.merged(note))


func _no_screenshot_of_that_game() -> Dictionary:
	if get_editor().is_playing_scene():
		return error(-32000, "No screenshot: the game was started again before the picture was made", {"game_running": true, "suggestion": "Call get_game_screenshot again for a picture of the new game."})
	return error(-32000, "No screenshot: the game has stopped", {"game_running": false, "suggestion": "get_output_log and get_editor_errors may say why. Call play_scene to start it again."})


## A game that is stretched to its window is drawn in another size than the one that
## it counts in, and a click is told in the latter. "" when they are the same. Black
## bars are not in the picture, so there is nothing to add to a place.
func _note_on_places(view: Variant, picture: Vector2i) -> String:
	if not view is Dictionary or picture.x < 1 or picture.y < 1:
		return ""
	var game := Vector2(view.get("width", 0.0), view.get("height", 0.0))
	if game.x < 1.0 or game.y < 1.0:
		return ""
	if not view.get("plain", false):
		return "The game has moved or scaled its whole view (global_canvas_transform), so a place in this picture is not the one for simulate_mouse_click, and where that is is not known"
	# A picture that is larger, if only by one, has places that are not in the game.
	if picture.x - game.x < 1.0 and picture.y - game.y < 1.0 and game.x - picture.x < 2.0 and game.y - picture.y < 2.0:
		return ""
	var x := String.num(game.x / picture.x, 4)
	var y := String.num(game.y / picture.y, 4)
	return "The game counts in %dx%d. For simulate_mouse_click and simulate_mouse_move take a place in this picture and multiply its %s" % [
		game.x, game.y, "x and y by %s" % x if x == y else "x by %s and its y by %s" % [x, y]]


func _no_screenshot_while_halted() -> Dictionary:
	var stop := where_game_is_halted()
	if not stop.has("file"):  # that comes a moment after the stop
		await get_tree().create_timer(0.3).timeout
		var later := where_game_is_halted()
		if not later.is_empty():
			stop = later
	if stop.is_empty():
		return error(-32000, "No screenshot: the debugger had stopped the game just now, and it goes on again", {"suggestion": "Try again."})
	return error_game_halted("No screenshot", stop)


func _resolve_save_path(path: String) -> String:
	if path.begins_with("res://") or path.begins_with("user://"):
		return ProjectSettings.globalize_path(path)
	return path


## In the project and in user:// a missing folder is made. A wrong path outside
## of them stays an error.
func _make_folder_for(path: String) -> void:
	if (path.begins_with("res://") or path.begins_with("user://")) and not path.contains(".."):
		ensure_parent_dir(path)


func _execute_editor_script(params: Dictionary) -> Dictionary:
	var result := require_string(params, "code")
	if result[1] != null:
		return result[1]
	var code: String = result[0]
	var allow_unsafe_editor_io: bool = optional_bool(params, "allow_unsafe_editor_io", false)
	var unsafe_guard := _guard_editor_script_file_io(code, allow_unsafe_editor_io)
	if not unsafe_guard.is_empty():
		return unsafe_guard

	# Wrap user code in a @tool script. Its own functions stay functions.
	var parts := CodeLines.split_functions(CodeLines.with_tabs(code))
	if parts["nothing_to_run"]:
		return error_invalid_params(CodeLines.NOTHING_TO_RUN)
	# The wrapper returns a sentinel rather than _mcp_output, so a caller that
	# never returns anything of its own does not get the printed output echoed
	# back a second time as an escaped string in return_value.
	var wrapped_code := """@tool
extends Node

var _mcp_output: Array = []
# Read back through `self` below, so a same-named local in the caller's code
# cannot shadow it.
var _mcp_sentinel := RefCounted.new()

func _mcp_print(value: Variant) -> void:
	_mcp_output.append(str(value))

%s
func _mcp_run() -> Variant:
	# User code begins
%s
	# User code ends
	return self._mcp_sentinel
""" % [parts["functions"], CodeLines.one_tab_more(parts["body"])]

	# Create a temporary script
	var script := GDScript.new()
	script.source_code = wrapped_code
	var logger := _start_error_logger()
	var err := script.reload()

	if err != OK:
		var why := _stop_error_logger(logger, script, wrapped_code)
		if why.is_empty():
			why = await _ask_language_server(wrapped_code)
		return error(-32002, "Script compilation failed: %s" % (why[0]["text"] if not why.is_empty() else "get_editor_errors has the reason"), {
			"error": error_string(err),
		})

	# Create temp node and execute
	var temp_node := Node.new()
	temp_node.set_script(script)
	add_child(temp_node)

	# Code with `await` goes on in later frames and is waited for; other code
	# is done when _run_code() returns.
	var state := {"done": false, "value": null}
	_run_code(temp_node, state)
	var deadline_ms := Time.get_ticks_msec() + int(EDITOR_SCRIPT_WAIT_SEC * 1000.0)
	while not state["done"] and is_instance_valid(temp_node) and is_inside_tree():
		if Time.get_ticks_msec() > deadline_ms:
			state["abandoned"] = true
			_stop_error_logger(logger, script, wrapped_code)
			return error(-32000, "The code still waits at an 'await' after %d s. It stays in the editor and goes on when that is over; nobody gets its result. Output until then: %s" % [EDITOR_SCRIPT_WAIT_SEC, temp_node.get("_mcp_output")])
		await get_tree().process_frame
	var output: Variant = state["value"]

	# The script may have torn the plugin down (restart_editor, disabling the
	# plugin, reload_project): this command object and temp_node are then
	# already freed, and touching them only raises "previously freed" errors.
	if not is_instance_valid(self):
		return {"result": {"output": [], "note": "The script shut the plugin down, so no output could be collected."}}
	var script_errors := _stop_error_logger(logger, script, wrapped_code)
	if not is_instance_valid(temp_node) or not is_inside_tree():
		return success({"output": [], "note": "The script shut the plugin down (for example restart_editor), so no output could be collected."})

	var mcp_output: Array = []
	var raw_output: Variant = temp_node.get("_mcp_output")
	if raw_output is Array:
		mcp_output = raw_output

	# Read the sentinel before freeing the node that owns it.
	var sentinel: Variant = temp_node.get("_mcp_sentinel")

	# Cleanup
	temp_node.queue_free()

	# An error in run() ends it, and Godot then hands back null. Without the
	# logger (before Godot 4.5) that is only certain if nothing returns a value.
	var stopped := ""
	for one: Dictionary in script_errors:
		if one["function"] == "_mcp_run":
			stopped = one["text"]
	if stopped.is_empty() and output == null and logger == null and not code.contains("return"):
		stopped = "a script error, see get_editor_errors"
	if not stopped.is_empty() and output == null:
		return error(-32000, "The code stopped before its end: %s. What it did until then stays done. Output until then: %s" % [stopped, mcp_output])

	# Suppress only the sentinel. An explicit `return null` from the caller's
	# code is a real return value and stays distinguishable from no return.
	# The sentinel is an object identity rather than a magic string, because
	# any string a caller might return is a legitimate result.
	var payload := {"output": mcp_output}
	if not (output is RefCounted and output == sentinel):
		payload["return_value"] = str(output) if output != null else null
		if output == null and logger == null:
			payload["note"] = "null also comes when a script error stops the code. get_editor_errors would show it."
	if not script_errors.is_empty():
		payload["script_errors"] = script_errors.map(func(one: Dictionary) -> String: return one["text"])
	return success(payload)


## The MCP server gives up after 30 s.
const EDITOR_SCRIPT_WAIT_SEC := 25


func _run_code(node: Node, state: Dictionary) -> void:
	state["value"] = await node.call("_mcp_run")
	state["done"] = true
	if state.has("abandoned") and is_instance_valid(node):
		node.queue_free()


## Godot 4.5 and later hand every error to a Logger. Its script is made here,
## because older versions do not know the class. null when there is none.
static var _logger_script: GDScript = null


func _start_error_logger() -> Object:
	if not ClassDB.class_exists("Logger"):
		return null
	if _logger_script == null:
		var script := GDScript.new()
		script.source_code = """@tool
extends Logger
var seen := []
var mutex := Mutex.new()
func _log_error(function: String, file: String, line: int, code: String, rationale: String, _editor_notify: bool, _error_type: int, _script_backtraces: Array[ScriptBacktrace]) -> void:
	mutex.lock()
	seen.append([function, file, line, rationale if not rationale.is_empty() else code])
	mutex.unlock()
"""
		if script.reload() != OK:
			return null
		_logger_script = script
	var logger: Object = _logger_script.new()
	OS.call("add_logger", logger)
	return logger


## The errors in this script since _start_error_logger(): [{function, text}]
func _stop_error_logger(logger: Object, script: GDScript, source: String) -> Array:
	var found: Array = []
	if logger == null:
		return found
	OS.call("remove_logger", logger)
	var lines := source.split("\n")
	for entry: Array in logger.get("seen"):
		if not str(entry[1]).contains(str(script.get_instance_id())):
			continue
		var line: int = entry[2]
		var text := str(entry[3]).trim_suffix(".")
		if line >= 1 and line <= lines.size():
			text += ", at the line '%s'" % lines[line - 1].strip_edges()
		found.append({"function": entry[0], "text": text})
	return found


## The same for code that does not compile, from the editor's own analyser. For
## Godot 4.4, which has no Logger.
func _ask_language_server(source: String) -> Array:
	var lint: Node = LintCommands.new()
	add_child(lint)
	var read: Dictionary = await lint._lsp_diagnostics(source, "res://__mcp_editor_script__.gd", 5.0, 0)
	if is_instance_valid(lint):
		lint.queue_free()
	var lines := source.split("\n")
	var found: Array = []
	for one: Dictionary in read.get("diagnostics", []):
		if int(one.get("severity", 1)) == 1:
			var line := int((one.get("range", {}) as Dictionary).get("start", {}).get("line", -1))
			var text := str(one.get("message", "")).trim_suffix(".")
			if line >= 0 and line < lines.size():
				text += ", at the line '%s'" % lines[line].strip_edges()
			found.append({"function": "", "text": text})
	return found


func _guard_editor_script_file_io(code: String, allow_unsafe_editor_io: bool) -> Dictionary:
	if allow_unsafe_editor_io:
		return {}
	var compact := code.replace(" ", "").replace("\t", "").replace("\n", "")
	var unsafe_patterns: Array[String] = []
	if compact.contains("ResourceSaver.save("):
		unsafe_patterns.append("ResourceSaver.save")
	if compact.contains("ProjectSettings.save("):
		unsafe_patterns.append("ProjectSettings.save")
	if compact.contains("ConfigFile.save("):
		unsafe_patterns.append("ConfigFile.save")
	if compact.contains("FileAccess.open(") and _contains_any(compact, ["FileAccess.WRITE", "FileAccess.READ_WRITE", "FileAccess.WRITE_READ"]):
		unsafe_patterns.append("FileAccess.open WRITE")
	if _contains_any(compact, ["DirAccess.remove_absolute(", "DirAccess.rename_absolute(", "DirAccess.copy_absolute(", "DirAccess.make_dir_absolute(", "DirAccess.make_dir_recursive_absolute("]):
		unsafe_patterns.append("DirAccess filesystem mutation")
	if unsafe_patterns.is_empty():
		return {}
	return error_conflict(
		"Refusing to execute editor script with direct file/resource write APIs",
		{
			"unsafe_patterns": unsafe_patterns,
			"open_scenes": get_open_scene_paths(),
			"suggestion": "Use dedicated MCP commands and save_scene for editor-owned resources, or pass allow_unsafe_editor_io=true only when no open editor resource can be overwritten.",
			"note": "This is a text match on the submitted source, meant to catch accidents. It is not a security boundary: a dynamically built call, or a destructive API not on the list, is not caught.",
		}
	)


func _contains_any(value: String, needles: Array[String]) -> bool:
	for needle: String in needles:
		if value.contains(needle):
			return true
	return false


func _clear_output(params: Dictionary) -> Dictionary:
	var log_text := _find_log_text()
	if log_text == null:
		return error_internal("The Output panel was not found in this editor")
	# Its own Clear button, found by its picture: the panel would bring lines
	# back that are only removed from the text.
	var icon := _get_editor_icon("Clear")
	for panel in get_editor().get_base_control().find_children("*", "EditorLog", true, false):
		for button: Button in panel.find_children("*", "Button", true, false):
			if icon != null and button.icon == icon:
				button.pressed.emit()
				return success({"cleared": true})
	return error_internal("The Clear button of the Output panel was not found. Nothing was cleared.")


func _reload_plugin(params: Dictionary) -> Dictionary:
	# Disable and re-enable this plugin to reload all scripts
	var plugin_name := "godot_mcp"
	var ei := get_editor()

	# Godot writes the whole project.godot from its memory when a plugin is switched
	# off or on. What another program changed in it has to be there before.
	var problem := take_over_project_file()
	if not problem.is_empty():
		return error_conflict("The plugin was not reloaded, because that writes project.godot, and what another program changed in it would be lost. " + problem)

	# Send success BEFORE reloading (connection will briefly drop)
	# Use call_deferred so the response is sent first
	_deferred_reload_plugin.call_deferred(ei, plugin_name)
	return success({"reloading": true, "message": "Plugin will reload momentarily. Connection will briefly drop and auto-reconnect."})


func _deferred_reload_plugin(ei: EditorInterface, plugin_name: String) -> void:
	_plugin_reloads = true
	ei.set_plugin_enabled(plugin_name, false)
	ei.set_plugin_enabled(plugin_name, true)
	_plugin_reloads = false
	# Godot writes project.godot at once when a plugin is disabled but only
	# after a delay when it is enabled, so for a second or more (longer in a
	# busy editor) the file on disk says this plugin is off. An editor crash in
	# that window would leave it disabled. Write the enabled state now.
	ProjectSettings.save()
	print("[MCP] Plugin reloaded")


func _reload_project(params: Dictionary) -> Dictionary:
	var settings := ProjectCommands.take_over_or_compare()
	# Rescan filesystem and reload changed scripts
	var files := get_editor().get_resource_filesystem()
	var give_up := Time.get_ticks_msec() + 15000
	# A scan that runs already may have passed the changed files.
	while files.is_scanning() and Time.get_ticks_msec() < give_up:
		await get_tree().process_frame
	if not await files_settled(true):
		return error_files_unsettled()
	files.scan()
	await get_tree().process_frame
	while files.is_scanning() and Time.get_ticks_msec() < give_up:
		await get_tree().process_frame
	if files.is_scanning():
		return success({"reloaded": false, "scanning": true, "message": "The filesystem scan has started and still runs. Scripts were not reloaded yet. Use wait_for_import, or call this again."})

	# Godot itself never tries a file again that it could not import, also when it is a good one now.
	var replaced: Array = []
	_collect_replaced_imports(files.get_filesystem(), replaced)
	if not replaced.is_empty():
		# What the scan found is taken in after it: not in the middle of an import.
		if not await files_settled():
			return error_files_unsettled("the scripts were not reloaded yet")
		files.reimport_files(PackedStringArray(replaced))
		if not await files_settled(true):
			return error_files_unsettled("the scripts were not reloaded yet")
	var found := {"changed": {}, "kept": [], "not_read": [], "old_tabs": []}
	_collect_changed_scripts(files.get_filesystem(), scripts_with_typing(), found)
	var changed: Dictionary = found["changed"]  # script: what is on the disk
	var kept: Array = found["kept"]
	var not_read: Array = found["not_read"]
	var failed := ScriptRefresh.read(changed, open_scene_roots(), true)
	ScriptRefresh.heal(open_scene_roots())
	var reloaded: Array = []
	for script: GDScript in _scripts_with_errors.keys():
		# Those that were passed over this time stay on the list.
		if changed.has(script) or not FileAccess.file_exists(script.resource_path):
			_scripts_with_errors.erase(script)
	for script: GDScript in failed:
		_scripts_with_errors[script] = true
	for script: GDScript in changed:
		if not _scripts_with_errors.has(script):
			reloaded.append(script.resource_path)
	var payload := {"reloaded": true, "message": "Filesystem rescanned.", "scripts_reloaded": reloaded}
	if not replaced.is_empty():
		payload["imported_again"] = replaced  # wait_for_import tells whether it worked this time
	if not settings.is_empty():
		payload["settings_note"] = "What is in project.godot was not taken over%s. %s" % [
			"" if settings["values"].is_empty() else ": " + ", ".join(settings["values"].keys().slice(0, 50)), settings["why"]]
	var old_tabs := _show_in_tabs(changed.keys() + found["old_tabs"])
	if not old_tabs.is_empty():
		payload["tabs_with_old_text"] = old_tabs
		payload["tabs_warning"] = "The script editor still shows the old text of tabs_with_old_text, and saving there would undo what is on the disk. Close those tabs without saving and open the scripts again."
	if not _scripts_with_errors.is_empty():
		payload["scripts_with_errors"] = _scripts_with_errors.keys().map(func(script: GDScript) -> String: return script.resource_path)
		payload["warning"] = "scripts_with_errors do not compile, so they were not reloaded: see validate_script or lint_gdscript."
	if not not_read.is_empty():
		payload["not_read"] = not_read  # locked, just deleted or no text; the scripts in memory stay
	if not kept.is_empty():
		payload["kept_unsaved"] = kept
		payload["note"] = "kept_unsaved: the script editor has unsaved changes in these, so they were left alone."
	return success(payload)


## Files whose import failed, and that were replaced since.
func _collect_replaced_imports(folder: EditorFileSystemDirectory, found: Array) -> void:
	if folder == null:
		return
	for i: int in folder.get_file_count():
		if not folder.get_file_import_is_valid(i) and ResourceCommands.was_replaced_since_it_failed(folder.get_file_path(i)):
			found.append(folder.get_file_path(i))
	for i: int in folder.get_subdir_count():
		_collect_replaced_imports(folder.get_subdir(i), found)


## Scripts whose last reload failed: they are tried again next time.
var _scripts_with_errors := {}


## Brings the open tabs of these scripts up to date. Returns the paths of those
## that still show the old text: Godot looks at the time of a file, in seconds,
## and before 4.7 a tab cannot be reloaded from here. The files are only read.
func _show_in_tabs(scripts: Array) -> Array:
	var is_old := func(script: GDScript) -> bool:
		var shown: Variant = get_script_buffer_text(script.resource_path)
		return shown is String and (shown as String).replace("\r\n", "\n") != FileAccess.get_file_as_string(script.resource_path).replace("\r\n", "\n")
	var old := scripts.filter(is_old)
	if not old.is_empty() and get_protected_unsaved_buffers().is_empty() and reload_script_editor_buffers():
		old = old.filter(is_old)
	return old.map(func(script: GDScript) -> String: return script.resource_path)


## Finds scripts in memory whose text is not the one on the disk: Godot does not
## reload them by itself while something uses them. Not the add-on itself, which
## reload_plugin is for. `unsaved`: scripts with typing that is not saved. `found`
## gets changed {script: text on the disk}, kept, not_read (paths) and old_tabs:
## scripts that are up to date but whose tab is not.
func _collect_changed_scripts(folder: EditorFileSystemDirectory, unsaved: Array, found: Dictionary) -> void:
	if folder == null or (folder.get_path().trim_suffix("/") + "/").begins_with("res://addons/godot_mcp/"):
		return
	for i: int in folder.get_file_count():
		var path := folder.get_file_path(i)
		if path.get_extension().to_lower() != "gd" or not ResourceLoader.has_cached(path):
			continue
		var script := load(path) as GDScript
		if script == null:
			continue
		var file := read_text_checked(path, "a script")
		if not file.has("text"):
			found["not_read"].append(path)
			continue
		var on_disk: String = file["text"]
		var as_is := on_disk
		on_disk = on_disk.replace("\r\n", "\n")
		var in_memory := script.source_code.replace("\r\n", "\n")
		var typed: Variant = get_script_buffer_text(path)
		var other_tab: bool = typed is String and (typed as String).replace("\r\n", "\n") != on_disk
		if in_memory == on_disk and not _scripts_with_errors.has(script):
			if other_tab and not path in unsaved:
				found["old_tabs"].append(script)
		elif path in unsaved and (other_tab or not typed is String):
			found["kept"].append(path)
		else:
			found["changed"][script] = as_is
	for i: int in folder.get_subdir_count():
		_collect_changed_scripts(folder.get_subdir(i), unsaved, found)


func _get_signals(params: Dictionary) -> Dictionary:
	var result := require_string(params, "node_path")
	if result[1] != null:
		return result[1]
	var node_path: String = result[0]

	var root := get_edited_root()
	if root == null:
		return error_no_scene()

	var node := find_node_by_path(node_path)
	if node == null:
		return error_not_found("Node '%s'" % node_path)

	var signals: Array = []
	for sig in node.get_signal_list():
		var sig_info: Dictionary = {
			"name": sig["name"],
			"args": [],
		}
		for arg in sig["args"]:
			sig_info["args"].append({"name": arg["name"], "type": arg["type"]})

		# Get connections for this signal
		var connections: Array = []
		for conn in node.get_signal_connection_list(sig["name"]):
			var target: Object = conn["callable"].get_object()
			connections.append({
				# Also a resource, or a node that is in no tree, can listen.
				"target": str(root.get_path_to(target)) if target is Node and target.is_inside_tree() else "(%s, not a node in the tree)" % (target.get_class() if target != null else "nothing"),
				"method": conn["callable"].get_method(),
			})
		sig_info["connections"] = connections
		signals.append(sig_info)

	return success({
		"node_path": str(root.get_path_to(node)),
		"type": node.get_class(),
		"signals": signals,
		"count": signals.size(),
	})


func _load_image_from_param(value: String, label: String) -> Array:
	## Returns [Image, null] on success or [null, error_dict] on failure.
	## Accepts a file path (res://, user://) or raw base64 PNG data.
	var img := Image.new()
	if value.begins_with("res://") or value.begins_with("user://"):
		var err := img.load(value)
		if err != OK:
			return [null, error_invalid_params("Failed to load %s from path '%s': %s" % [label, value, error_string(err)])]
		return [img, null]
	# Treat as base64 PNG
	var buf := Marshalls.base64_to_raw(value)
	var err := img.load_png_from_buffer(buf)
	if err != OK:
		return [null, error_invalid_params("Failed to decode %s from base64: %s" % [label, error_string(err)])]
	return [img, null]


func _compare_screenshots(params: Dictionary) -> Dictionary:
	var result := require_string(params, "image_a")
	if result[1] != null:
		return result[1]
	var image_a_value: String = result[0]

	var result2 := require_string(params, "image_b")
	if result2[1] != null:
		return result2[1]
	var image_b_value: String = result2[0]

	var blocked := guard_values(params, {"threshold": TYPE_FLOAT})
	if not blocked.is_empty():
		return blocked
	var threshold: float = optional_float(params, "threshold", 10.0)
	if threshold < 0.0 or threshold > 255.0:
		return error_invalid_params("threshold goes from 0 (every difference counts) to 255 (none does), not %s" % str(params["threshold"]))

	# Load images (from path or base64)
	var load_a := _load_image_from_param(image_a_value, "image_a")
	if load_a[1] != null:
		return load_a[1]
	var img_a: Image = load_a[0]

	var load_b := _load_image_from_param(image_b_value, "image_b")
	if load_b[1] != null:
		return load_b[1]
	var img_b: Image = load_b[0]

	if img_a.get_size() != img_b.get_size():
		return error_invalid_params("Image sizes differ: %s vs %s" % [str(img_a.get_size()), str(img_b.get_size())])

	var width := img_a.get_width()
	var height := img_a.get_height()
	var diff_image := Image.create(width, height, false, Image.FORMAT_RGBA8)

	var changed_pixels: int = 0
	var total_pixels: int = width * height

	for y in height:
		for x in width:
			var ca: Color = img_a.get_pixel(x, y)
			var cb: Color = img_b.get_pixel(x, y)
			var dr := absi(int(ca.r8) - int(cb.r8))
			var dg := absi(int(ca.g8) - int(cb.g8))
			var db := absi(int(ca.b8) - int(cb.b8))
			var max_diff := maxi(maxi(dr, absi(int(ca.a8) - int(cb.a8))), maxi(dg, db))
			if max_diff > threshold:
				changed_pixels += 1
				# Red highlight for changed pixels
				diff_image.set_pixel(x, y, Color(1, 0, 0, clampf(float(max_diff) / 255.0, 0.3, 1.0)))
			else:
				# Dim version of original
				diff_image.set_pixel(x, y, Color(ca.r * 0.3, ca.g * 0.3, ca.b * 0.3, 1.0))

	var diff_percentage: float = (float(changed_pixels) / float(total_pixels)) * 100.0
	var identical: bool = changed_pixels == 0

	# Encode diff image
	var diff_png := diff_image.save_png_to_buffer()
	var diff_base64 := Marshalls.raw_to_base64(diff_png)

	return success({
		"identical": identical,
		"changed_pixels": changed_pixels,
		"total_pixels": total_pixels,
		"diff_percentage": snappedf(diff_percentage, 0.01),
		"threshold": threshold,
		"width": width,
		"height": height,
		"diff_image_base64": diff_base64,
	})


func _get_editor_camera(_params: Dictionary) -> Dictionary:
	var vp3d := EditorInterface.get_editor_viewport_3d()
	var cam := vp3d.get_camera_3d() if vp3d else null
	if not cam:
		return error(-32000, "No 3D editor camera found", {
			"suggestion": "Make sure a 3D scene is open in the editor",
		})
	var pos := cam.global_position
	var rot := cam.rotation_degrees
	var payload := {
		"position": {"x": pos.x, "y": pos.y, "z": pos.z},
		"rotation_degrees": {"x": rot.x, "y": rot.y, "z": rot.z},
		"fov": cam.fov,
		"near": cam.near,
		"far": cam.far,
	}
	var snap := _get_snap_3d()
	if not snap.is_empty():
		payload["snap_3d"] = snap
	return success(payload)


## The 3D viewport's snap settings (EditorInterface, Godot 4.6+). Returns {}
## on older versions, where the snap state is not exposed, so the key is
## simply omitted rather than reported with guessed values.
func _get_snap_3d() -> Dictionary:
	if not EditorInterface.has_method("is_node_3d_snap_enabled"):
		return {}
	return {
		"enabled": EditorInterface.call("is_node_3d_snap_enabled"),
		"translate": EditorInterface.call("get_node_3d_translate_snap"),
		"rotate_degrees": EditorInterface.call("get_node_3d_rotate_snap"),
		"scale_percent": EditorInterface.call("get_node_3d_scale_snap"),
	}


func _set_editor_camera(params: Dictionary) -> Dictionary:
	var vp3d := EditorInterface.get_editor_viewport_3d()
	var cam := vp3d.get_camera_3d() if vp3d else null
	if not cam:
		return error(-32000, "No 3D editor camera found", {
			"suggestion": "Make sure a 3D scene is open in the editor",
		})

	# Vectors come as {"x", "y", "z"} or [x, y, z]. A typed Dictionary local
	# used to raise on an array, which aborted the handler: the caller got an
	# empty result and the camera did not move.
	for key: String in ["position", "rotation_degrees", "look_at"]:
		if params.has(key) and _camera_vec3(params[key], Vector3.ZERO) == null:
			return error_invalid_params("'%s' must be {\"x\", \"y\", \"z\"} or [x, y, z]" % key)

	if params.has("look_at"):
		var from: Vector3 = _camera_vec3(params.get("position"), cam.global_position) if params.has("position") else cam.global_position
		if from.is_equal_approx(_camera_vec3(params["look_at"], Vector3.ZERO)):
			return error_invalid_params("Nothing was changed. The camera cannot look at its own place: look_at and the position are both %s" % from)

	# Set position
	if params.has("position"):
		cam.global_position = _camera_vec3(params["position"], cam.global_position)

	# Set rotation
	if params.has("rotation_degrees"):
		cam.rotation_degrees = _camera_vec3(params["rotation_degrees"], cam.rotation_degrees)

	# Look at target (overrides rotation if set)
	if params.has("look_at"):
		cam.look_at(_camera_vec3(params["look_at"], Vector3.ZERO))

	# Set FOV
	if params.has("fov"):
		cam.fov = optional_float(params, "fov")

	var wanted := cam.global_transform
	var stays := await _keep_camera(cam)
	if not is_instance_valid(cam):
		return error_internal("The 3D view was closed while the camera was placed")
	var pos := cam.global_position
	var rot := cam.rotation_degrees
	var payload := {
		"position": {"x": pos.x, "y": pos.y, "z": pos.z},
		"rotation_degrees": {"x": rot.x, "y": rot.y, "z": rot.z},
		"fov": cam.fov,
	}
	if not stays:
		payload["warning"] = "The editor moves this camera at the same time (it was asked for %s). This is where it is now; call again when the view is still." % wanted.origin
	elif not _is_view_shown(cam):
		payload["warning"] = "The 3D view is not shown now, and Godot puts its camera back to the old place when it is shown again. Call show_editor_dock with \"3D\" first, then this again."
	return success(payload)


## A view that is hidden does not follow the camera.
func _is_view_shown(cam: Camera3D) -> bool:
	var container := cam.get_viewport().get_parent() as Control
	return container == null or container.is_visible_in_tree()


## The editor has its own idea of where its camera is. When the camera is moved
## from outside, it glides back towards that for a moment, and its field of view
## jumps back at the next movement. So the camera is put back until the editor
## leaves it alone. Returns whether that worked.
func _keep_camera(cam: Camera3D) -> bool:
	var place := cam.global_transform
	var fov := cam.fov
	var size := cam.size
	var fov_field := _editor_fov_field(cam)
	if fov_field != null and not is_equal_approx(fov_field.value, fov):
		fov_field.value = fov
	var still := 0
	var give_up := Time.get_ticks_msec() + 3000
	while still < 5:
		if Time.get_ticks_msec() > give_up or not is_instance_valid(cam):
			return false
		await get_tree().process_frame
		if cam.global_transform.is_equal_approx(place) and is_equal_approx(cam.fov, fov) and is_equal_approx(cam.size, size):
			still += 1
			continue
		still = 0
		cam.global_transform = place
		cam.fov = fov
		cam.size = size
	return true


## The field "Perspective VFOV" of the 3D view's settings, which the editor takes
## the angle from, or null.
func _editor_fov_field(cam: Camera3D) -> SpinBox:
	var view: Node = cam
	while view != null and view.get_class() != "Node3DEditor":
		view = view.get_parent()
	if view == null or cam.projection != Camera3D.PROJECTION_PERSPECTIVE:
		return null
	for dialog: Node in view.get_children():
		if dialog is ConfirmationDialog:
			# The angle, the near and the far end of the view.
			var fields := dialog.find_children("*", "SpinBox", true, false)
			if fields.size() == 3 and (fields[0] as SpinBox).max_value <= 180.0 and is_equal_approx((fields[1] as SpinBox).value, cam.near):
				return fields[0]
	return null


## {"x", "y", "z"} (missing axes from `fallback`) or [x, y, z] -> Vector3;
## null for anything else.
static func _camera_vec3(value: Variant, fallback: Vector3) -> Variant:
	if value is Dictionary:
		var d: Dictionary = value
		return Vector3(float(d.get("x", fallback.x)), float(d.get("y", fallback.y)), float(d.get("z", fallback.z)))
	if value is Array and (value as Array).size() == 3:
		var a: Array = value
		for c: Variant in a:
			if not (c is float or c is int):
				return null
		return Vector3(float(a[0]), float(a[1]), float(a[2]))
	return null


## Points a 3D editor viewport camera at a node so that the node (all the
## geometry under it) fills the view, for example before get_editor_screenshot.
##
## The camera is placed directly, the way set_editor_camera does it. Godot
## does not expose the viewport's orbit pivot to scripts, so the next manual
## orbit/zoom in that viewport starts from the previous pivot and may jump.
func _focus_node(params: Dictionary) -> Dictionary:
	var result := require_string(params, "node_path")
	if result[1] != null:
		return result[1]
	var node_path: String = result[0]

	var root := get_edited_root()
	if root == null:
		return error_no_scene()
	var node := find_node_by_path(node_path)
	if node == null:
		return error_not_found("Node '%s'" % node_path, "Use get_scene_tree to find the node path")
	if not node is Node3D:
		return error_invalid_params("Node '%s' is a %s, not a Node3D; focus_node frames 3D nodes only" % [node_path, node.get_class()])

	var view := optional_string(params, "view", "current").to_lower()
	if view not in FOCUS_VIEWS:
		return error_invalid_params("Unknown view '%s'. Use one of: %s" % [view, ", ".join(FOCUS_VIEWS)])

	var vp_index := optional_int(params, "viewport_index", 0)
	if vp_index < 0 or vp_index > 3:
		return error_invalid_params("viewport_index must be 0-3")

	if optional_bool(params, "switch_to_3d", true):
		EditorInterface.set_main_screen_editor("3D")

	var vp3d := EditorInterface.get_editor_viewport_3d(vp_index)
	var cam := vp3d.get_camera_3d() if vp3d else null
	if not cam:
		return error(-32000, "No 3D editor camera found", {
			"suggestion": "Make sure a 3D scene is open in the editor",
		})

	var bounds := _collect_world_aabb(node as Node3D)
	var aabb: AABB = bounds["aabb"]

	var basis := _focus_basis(view, cam.global_transform.basis, params)
	var fill := clampf(optional_float(params, "fill", 0.8), 0.05, 1.0)
	var center := aabb.get_center()

	var vp_size := Vector2(vp3d.size)
	var aspect := vp_size.x / maxf(vp_size.y, 1.0)
	var distance := 0.0
	var max_depth := 0.0
	for i in 8:
		var c := aabb.get_endpoint(i) - center
		max_depth = maxf(max_depth, c.dot(basis.z))

	if cam.projection == Camera3D.PROJECTION_ORTHOGONAL:
		# Orthogonal size is the view height (KEEP_HEIGHT) or width (KEEP_WIDTH).
		var half_w := 0.0
		var half_h := 0.0
		for i in 8:
			var c := aabb.get_endpoint(i) - center
			half_w = maxf(half_w, absf(c.dot(basis.x)))
			half_h = maxf(half_h, absf(c.dot(basis.y)))
		var needed_h := maxf(half_h, half_w / maxf(aspect, 0.001)) * 2.0 / fill
		cam.size = needed_h if cam.keep_aspect == Camera3D.KEEP_HEIGHT else needed_h * aspect
		distance = max_depth + maxf(aabb.get_longest_axis_size(), 1.0) * 2.0
	else:
		var half_fov := deg_to_rad(cam.fov) * 0.5
		var tan_v := tan(half_fov)
		var tan_h := tan_v * aspect
		if cam.keep_aspect == Camera3D.KEEP_WIDTH:
			tan_h = tan(half_fov)
			tan_v = tan_h / maxf(aspect, 0.001)
		# Each corner must project inside the fill fraction of the frame:
		# |x| <= (d - z) * tan_h * fill, likewise for y. Solve for d.
		for i in 8:
			var c := aabb.get_endpoint(i) - center
			var x := absf(c.dot(basis.x))
			var y := absf(c.dot(basis.y))
			var z := c.dot(basis.z)
			distance = maxf(distance, z + x / (tan_h * fill))
			distance = maxf(distance, z + y / (tan_v * fill))
	distance = maxf(distance, max_depth + cam.near * 2.0)

	cam.global_transform = Transform3D(basis, center + basis.z * distance)

	if optional_bool(params, "select", false):
		var selection := EditorInterface.get_selection()
		selection.clear()
		selection.add_node(node)

	# This also lets the viewport render the new view, so a screenshot taken
	# right after this call shows it.
	var stays := await _keep_camera(cam)
	if not is_instance_valid(node) or not is_instance_valid(cam):
		return error_internal("The scene was closed while the camera was placed")

	var pos := cam.global_position
	var rot := cam.rotation_degrees
	var payload := {
		"node_path": str(root.get_path_to(node)),
		"view": view,
		"has_geometry": bounds["has_geometry"],
		"geometry_count": bounds["count"],
		"aabb": {
			"position": {"x": aabb.position.x, "y": aabb.position.y, "z": aabb.position.z},
			"size": {"x": aabb.size.x, "y": aabb.size.y, "z": aabb.size.z},
		},
		"center": {"x": center.x, "y": center.y, "z": center.z},
		"distance": distance,
		"fill": fill,
		"viewport_index": vp_index,
		"camera": {
			"position": {"x": pos.x, "y": pos.y, "z": pos.z},
			"rotation_degrees": {"x": rot.x, "y": rot.y, "z": rot.z},
			"fov": cam.fov,
		},
	}
	if not stays:
		payload["warning"] = "The editor moves this camera at the same time, so the node may not be in view. Call again when the view is still."
	return success(payload)


const FOCUS_VIEWS := ["current", "front", "back", "left", "right", "top", "bottom", "three_quarter"]


## Camera orientation for focus_node. yaw/pitch follow the camera's own
## rotation_degrees convention: yaw 0 looks down -Z (the "front" view, camera
## on +Z), yaw 90 looks down -X (camera on +X), negative pitch looks down.
func _focus_basis(view: String, current: Basis, params: Dictionary) -> Basis:
	var yaw := 0.0
	var pitch := 0.0
	match view:
		"current":
			var euler := current.orthonormalized().get_euler()
			pitch = rad_to_deg(euler.x)
			yaw = rad_to_deg(euler.y)
		"front":
			yaw = 0.0
		"back":
			yaw = 180.0
		"left":
			yaw = -90.0
		"right":
			yaw = 90.0
		"top":
			pitch = -89.9
		"bottom":
			pitch = 89.9
		"three_quarter":
			yaw = 35.0
			pitch = -25.0
	if params.has("yaw_degrees"):
		yaw = optional_float(params, "yaw_degrees", yaw)
	if params.has("pitch_degrees"):
		pitch = clampf(optional_float(params, "pitch_degrees", pitch), -89.9, 89.9)
	return Basis.from_euler(Vector3(deg_to_rad(pitch), deg_to_rad(yaw), 0.0))


## World-space bounds of every visible GeometryInstance3D under `node`
## (lights, probes and other non-geometry visuals are ignored, since their
## bounds are their range, not their shape). Falls back to a 1 m box at the
## node's origin when there is no geometry.
func _collect_world_aabb(node: Node3D) -> Dictionary:
	var merged := AABB()
	var count := 0
	var stack: Array[Node] = [node]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		if n != node and n is Node3D and not (n as Node3D).visible:
			continue
		if n is GeometryInstance3D:
			var local: AABB = (n as GeometryInstance3D).get_aabb()
			if local.has_volume() or local.has_surface():
				var world: AABB = (n as Node3D).global_transform * local
				merged = world if count == 0 else merged.merge(world)
				count += 1
		for child in n.get_children():
			stack.append(child)
	if count == 0:
		merged = AABB(node.global_position - Vector3(0.5, 0.5, 0.5), Vector3.ONE)
	return {"aabb": merged, "has_geometry": count > 0, "count": count}


## Reports which open scenes and scripts hold unsaved changes. The scene and
## script lists come from Godot 4.7 APIs; on older versions they are null
## (unknown), never an empty list that would read as "all saved".
##
## Before 4.7 the scene list falls back to the editor's scene tabs, which mark
## unsaved scenes with "(*)". Tab titles refresh a frame late, see _tabs_up_to_date().
func _get_unsaved_state(_params: Dictionary) -> Dictionary:
	await _tabs_up_to_date()
	return success(_collect_unsaved_state())


func _tabs_up_to_date() -> void:
	keep_unsaved_mark()
	if not EditorInterface.has_method("get_unsaved_scenes"):
		for _i: int in 3:
			await get_tree().process_frame


## Paths of open scenes whose scene tab carries Godot's "(*)" unsaved marker,
## or null when the tabs cannot be matched to the open scenes reliably (tab
## bar not found, or a title that does not match its scene).
func _unsaved_scenes_from_tabs() -> Variant:
	var bar := SceneTabs.bar()
	if bar == null:
		return null
	var open_paths: PackedStringArray = EditorInterface.get_open_scenes()
	# get_open_scenes() skips tabs without a scene root ("+"); the tab bar does not.
	# When something was changed in one, a scene lost its root there, so it is not passed over.
	var titles: Array = range(bar.tab_count).filter(func(i: int) -> bool: return not SceneTabs.is_empty_tab(bar, i) or bar.get_tab_title(i).strip_edges().ends_with("(*)")) \
		.map(func(i: int) -> String: return bar.get_tab_title(i).strip_edges())
	# Only a one-to-one match lets index i of both refer to the same scene.
	if titles.size() != open_paths.size():
		return null
	var unsaved: Array = []
	for i in titles.size():
		var title: String = titles[i]
		var dirty := title.ends_with("(*)")
		var tab_name := title.trim_suffix("(*)").strip_edges().to_lower()
		var scene_path: String = open_paths[i]
		if scene_path.is_empty():
			continue  # untitled scene; reported as untitled_open_scenes
		# Tab titles are the file name without extension, prefixed with part
		# of the folder when two open scenes share a name.
		var base_name := scene_path.get_file().get_basename().to_lower()
		if not tab_name.contains(base_name):
			return null
		if dirty:
			unsaved.append(normalize_project_path(scene_path))
	return unsaved


func _collect_unsaved_state() -> Dictionary:
	var open_scripts: Array = []
	var script_editor := EditorInterface.get_script_editor()
	if script_editor != null:
		for open_resource in script_editor.get_open_scripts():
			if open_resource is Resource and not (open_resource as Resource).resource_path.is_empty():
				open_scripts.append(normalize_project_path((open_resource as Resource).resource_path))

	# get_open_scene_roots() is Godot 4.5+; a static call is a parse error on
	# 4.4 that would stop the whole addon from loading, so resolve it by name.
	var untitled_scenes := 0
	if EditorInterface.has_method("get_open_scene_roots"):
		for scene_root in EditorInterface.call("get_open_scene_roots"):
			if scene_root is Node and (scene_root as Node).scene_file_path.is_empty():
				untitled_scenes += 1
	else:
		untitled_scenes = Array(EditorInterface.get_open_scenes()).count("")
	# The scene that is being edited, when Godot does not list it.
	var root := get_edited_root()
	if untitled_scenes == 0 and root != null and root.scene_file_path.is_empty():
		untitled_scenes = 1

	var unsaved_scenes: Variant = get_unsaved_scene_paths()
	var source := "api"
	if unsaved_scenes == null:
		unsaved_scenes = _unsaved_scenes_from_tabs()
		source = "scene_tabs"
	# Godot takes its mark off a scene also when the save failed.
	_prune_failed_scene_saves()
	if unsaved_scenes is Array:
		for scene_path: String in _failed_scene_saves:
			if not unsaved_scenes.has(scene_path):
				unsaved_scenes.append(scene_path)

	var state := {
		"unsaved_scenes": unsaved_scenes,
		"unsaved_scripts": get_unsaved_script_paths(),
		"open_scenes": get_open_scene_paths(),
		"open_scripts": open_scripts,
		"godot_version": get_godot_version_string(),
	}
	if unsaved_scenes != null:
		state["unsaved_scenes_source"] = source
	if untitled_scenes > 0:
		state["untitled_open_scenes"] = untitled_scenes
	if not _failed_scene_saves.is_empty():
		state["failed_scene_saves"] = _failed_scene_saves.keys()
	# Buffers whose text is not what is on disk, whatever Godot's modified
	# flag says (a failed save clears the flag but keeps the edits unsaved).
	state["buffers_differ_from_disk"] = get_buffers_differing_from_disk()
	var notes: Array = []
	if state["unsaved_scenes"] == null:
		notes.append("unsaved_scenes could not be read: this Godot has no EditorInterface.get_unsaved_scenes (4.7+), and its scene tabs do not match the open scenes. null means unknown, not clean.")
	elif source == "scene_tabs":
		notes.append("unsaved_scenes was read from the scene tab titles (the \"(*)\" marker) because this Godot has no EditorInterface.get_unsaved_scenes (4.7+). Scenes never saved to a file are counted in untitled_open_scenes, not listed.")
	if not _failed_scene_saves.is_empty():
		notes.append("failed_scene_saves: saving these failed earlier, and their file has not changed since. Godot itself shows them as saved. Correct the cause (a write-protected file, for example), make any edit to them and save again.")
	if state["unsaved_scripts"] == null:
		notes.append("unsaved_scripts requires Godot 4.7+ (ScriptEditor.get_unsaved_files). null means unknown, not clean.")
	if not notes.is_empty():
		state["notes"] = notes
	return state


## Saves every open scene (EditorInterface.save_all_scenes, all versions) and
## every modified script-editor buffer (ScriptEditor.save_all_scripts, 4.7+),
## then reports what was unsaved before and what is still unsaved afterwards.
func _ready() -> void:
	# Listen for scene closes from the moment this handler exists: failed
	# save records are static and survive a plugin reload, so the listener
	# must not depend on a failure having happened in this instance.
	if editor_plugin != null and editor_plugin.has_signal("scene_closed") and not editor_plugin.is_connected("scene_closed", _on_scene_closed_clear_failure):
		editor_plugin.connect("scene_closed", _on_scene_closed_clear_failure)


func _on_scene_closed_clear_failure(filepath: String) -> void:
	var target := normalize_project_path(filepath)
	for sp: String in _failed_scene_saves.keys():
		if paths_match(normalize_project_path(sp), target):
			_failed_scene_saves.erase(sp)


func _save_all(params: Dictionary) -> Dictionary:
	var save_scenes := optional_bool(params, "scenes", true)
	var save_scripts := optional_bool(params, "scripts", true)
	if not save_scenes and not save_scripts:
		return error_invalid_params("Nothing to save: both 'scenes' and 'scripts' are false")

	# Saving scenes shows a progress dialog; leave the message-queue flush
	# first (see leave_message_queue_flush), before measuring the state.
	if not await leave_message_queue_flush():
		return error_files_unsettled()

	var script_editor := EditorInterface.get_script_editor()
	var can_save_scripts := script_editor != null and script_editor.has_method("save_all_scripts")
	if save_scripts and not save_scenes and not can_save_scripts:
		return error_requires_godot("save_all with scripts=true", "4.7")

	# From here on nothing waits until the scenes are saved.
	var give_up := Time.get_ticks_msec() + 8000
	while true:
		await _tabs_up_to_date()
		if not files_unsettled():
			break
		if Time.get_ticks_msec() >= give_up:
			return error_files_unsettled()
		await files_settled(true, 1000)
	var before := _collect_unsaved_state()
	var notes: Array = []
	var script_md5_rewritten: Array = []

	# A built-in script ("res://level.tscn::GDScript_x") can only be saved by
	# saving its scene, which save_all_scripts() does — including every other
	# unsaved edit in that scene. With scenes=false that would save exactly
	# what the caller asked to leave alone, so refuse instead.
	if save_scripts and not save_scenes:
		# Any OPEN built-in script counts, not only modified ones: Godot formats
		# buffers (e.g. trim trailing whitespace on save) before deciding what
		# is dirty, so a clean built-in script can still become dirty and take
		# its whole scene with it.
		var built_in: Array = []
		for pair: Dictionary in get_open_script_editor_pairs():
			if str(pair["path"]).contains("::"):
				built_in.append(pair["path"])
		if before["unsaved_scripts"] is Array:
			for s in before["unsaved_scripts"]:
				if str(s).contains("::") and not built_in.has(s):
					built_in.append(s)
		if not built_in.is_empty():
			return error_conflict(
				"Refusing to save scripts only: built-in scripts are open, and saving them saves their whole scene",
				{
					"built_in_scripts": built_in,
					"suggestion": "Call save_all with scenes=true (or save_scene for those scenes) to keep the edits, or save only file-based scripts by closing the scene tabs first.",
				}
			)

	# Godot's scene save also saves every modified script-editor buffer (the
	# script editor plugin's save_external_data), so scenes=true with
	# scripts=false would write exactly what the caller asked to keep.
	if save_scenes and not save_scripts:
		var unsaved_scripts: Variant = before["unsaved_scripts"]
		if unsaved_scripts is Array and not (unsaved_scripts as Array).is_empty():
			return error_conflict(
				"Refusing to save scenes only: Godot also saves modified script buffers when it saves scenes",
				{
					"unsaved_scripts": unsaved_scripts,
					"suggestion": "Save everything with save_all (scripts=true), or discard the script edits first (close_script with discard_unsaved=true).",
				}
			)
		if unsaved_scripts == null:
			notes.append("Godot saves modified script-editor buffers whenever it saves scenes, so scripts=false cannot keep them unsaved. This Godot version cannot report which buffers are modified.")


	# Before Godot 4.5 saving all scenes also writes those without edits.
	var changed_outside: Array[String] = []
	if save_scenes:
		var written := get_open_scene_paths()
		if before["unsaved_scenes"] is Array and Engine.get_version_info().hex >= 0x040500:
			written = written.filter(func(path: String) -> bool: return path in before["unsaved_scenes"])
		written.append_array(scenes_with_open_scripts())
		changed_outside = scenes_changed_outside(written)
		if not changed_outside.is_empty():
			if not optional_bool(params, "discard_outside_changes", false):
				return error_changed_outside(changed_outside)
			notes.append("Changes that were made to these files outside the editor were written over: %s" % ", ".join(changed_outside))
		var values := guard_shader_values(params, written + [""])
		if not values.is_empty():
			return values
		var files := guard_resource_files(params)
		if files.has("error"):
			return files
		if files.has("note"):
			notes.append(files["note"])

	# Register every buffer whose edits are not on disk as protected BEFORE
	# saving: Godot clears the modified flag even when the write fails, and
	# this handler awaits a frame before it can verify. A reload arriving in
	# that window (another MCP session) would otherwise see a "clean" buffer
	# and replace it. Buffers that do get saved drop out of the registry on
	# their own, since protection ends once a buffer matches disk.
	protect_script_buffers_before_save()

	# Collect the scenes Godot reports as written (EditorPlugin.scene_saved):
	# a scene that needed saving but never shows up here was not saved, even
	# if a failed write left no dirty flag behind. (File mtime/content cannot
	# tell: a same-second save of unchanged content leaves both as they were.)
	var saved_scenes: Array = []
	var on_scene_saved := func(fp: String) -> void:
		saved_scenes.append(normalize_project_path(fp))
	var can_track_saves: bool = editor_plugin != null and editor_plugin.has_signal("scene_saved")
	# scene_saved is emitted even when the write fails (verified on 4.7.2
	# with a read-only .tscn), so it only proves a MISSING save. Also check
	# up front which scene files cannot be opened for writing at all.
	var unwritable_scenes: Array = []
	var scene_md5_before := {}
	if save_scenes and before["unsaved_scenes"] is Array:
		for sp in before["unsaved_scenes"]:
			var spath := str(sp)
			if spath.is_empty() or not FileAccess.file_exists(spath):
				continue
			scene_md5_before[normalize_project_path(spath)] = FileAccess.get_md5(spath)
			var probe := FileAccess.open(spath, FileAccess.READ_WRITE)
			if probe == null:
				unwritable_scenes.append(normalize_project_path(spath))
				continue
			probe.close()
			# Godot saves through a temp file next to the scene ("safe
			# save"), so the directory must be writable too.
			var dir_probe_path := spath.get_base_dir().path_join(".mcp_write_probe_%d" % OS.get_process_id())
			var dir_probe := FileAccess.open(dir_probe_path, FileAccess.WRITE)
			if dir_probe == null:
				unwritable_scenes.append(normalize_project_path(spath))
			else:
				dir_probe.close()
				DirAccess.remove_absolute(ProjectSettings.globalize_path(dir_probe_path))
	if can_track_saves:
		editor_plugin.connect("scene_saved", on_scene_saved)

	if save_scenes:
		_prune_failed_scene_saves()
		# Untitled scenes have no path to save to; Godot skips them (and may
		# show a "could not save" warning), so point at save_scene instead.
		if before.get("untitled_open_scenes", 0) > 0:
			notes.append("%d open scene(s) have never been saved and have no path; save_all cannot save them. Use save_scene with a path." % before["untitled_open_scenes"])
		# Godot's scene save also runs the script editor's save, which formats
		# open buffers first (trim final newlines / convert indent are on by
		# default) and writes any that the formatting changed. That cannot be
		# prevented from here, so with scripts=false measure it and say so.
		var script_md5_before := {}
		if not save_scripts:
			for pair: Dictionary in get_open_script_editor_pairs():
				var sp: String = pair["path"]
				if not sp.is_empty() and not sp.contains("::") and FileAccess.file_exists(sp):
					script_md5_before[sp] = FileAccess.get_md5(sp)
		var was_playing := get_editor().is_playing_scene()
		EditorInterface.save_all_scenes()
		shader_values_saved()
		ResourceFiles.note_saved()
		# save_all_scenes() stops a running game (verified on 4.7.2).
		handle_implicit_stop(was_playing)
		if not script_md5_before.is_empty():
			var rewritten: Array = []
			for sp: String in script_md5_before:
				if FileAccess.get_md5(sp) != script_md5_before[sp]:
					rewritten.append(normalize_project_path(sp))
			if not rewritten.is_empty():
				notes.append("Godot rewrote these open scripts while saving scenes (save-time formatting such as trimming final newlines or converting indentation, per Editor Settings > Text Editor > Behavior > Files): %s" % ", ".join(PackedStringArray(rewritten)))
				script_md5_rewritten = rewritten

	var scripts_saved: Variant = false
	if save_scripts:
		if can_save_scripts:
			# The buffers are written as they are: a script whose file changed
			# on disk after its buffer was edited is overwritten by the buffer.
			# save_all_scripts() reports nothing; the flag is set from the
			# verified state below.
			if await files_settled(true):
				script_editor.call("save_all_scripts")
				scripts_saved = true
			else:
				scripts_saved = false
				notes.append("The scripts were not saved: Godot is still taking in changed files. Call save_all again in some seconds.")
		else:
			scripts_saved = null
			notes.append("Saving script-editor buffers requires Godot 4.7+ (ScriptEditor.save_all_scripts); scripts were not saved (running %s)." % get_godot_version_string())

	# Saving emits resource_saved and filesystem updates on the same frame;
	# let them settle before measuring what is still unsaved.
	await get_tree().process_frame
	await _tabs_up_to_date()
	if can_track_saves and editor_plugin.is_connected("scene_saved", on_scene_saved):
		editor_plugin.disconnect("scene_saved", on_scene_saved)
	var after := _collect_unsaved_state()

	# Derive the flags from what is actually still unsaved: Godot's save calls
	# report no status, and a read-only file or a failing saver leaves the
	# resource unsaved while the call itself "succeeds".
	var failed := {}
	var scenes_saved: Variant = save_scenes
	if save_scenes:
		# Everything still unsaved counts, not only what was unsaved before:
		# save-time formatting can dirty a built-in script (and so its scene)
		# during this very save. Scenes that were unsaved must also have been
		# rewritten on disk, since a failed write may leave no flag behind.
		var still: Array = _all_unsaved(after["unsaved_scenes"])
		# The write probes are only provisional: on Unix a read-only file in a
		# writable directory is still replaced by Godot's safe save (temp file
		# + rename). Count such a scene as failed only if its bytes did not
		# change.
		for sp: String in unwritable_scenes:
			var changed: bool = scene_md5_before.has(sp) and FileAccess.file_exists(sp) and FileAccess.get_md5(sp) != scene_md5_before[sp]
			if not changed and not still.has(sp):
				still.append(sp)
		if can_track_saves and before["unsaved_scenes"] is Array:
			for sp in before["unsaved_scenes"]:
				var spath := normalize_project_path(str(sp))
				if not spath.is_empty() and not saved_scenes.has(spath) and not still.has(spath):
					still.append(spath)
		# A scene whose save failed earlier is no longer flagged dirty (Godot
		# clears the flag either way), so a retry would skip it and look
		# successful. Keep reporting it until its file actually changes.
		_prune_failed_scene_saves()
		for sp: String in _failed_scene_saves.keys():
			if not still.has(sp):
				still.append(sp)
		if still.is_empty():
			if after["unsaved_scenes"] == null:
				scenes_saved = null
		else:
			scenes_saved = false
			failed["scenes"] = still
			for sp: String in still:
				if after["unsaved_scenes"] is Array and not after["unsaved_scenes"].has(sp):
					after["unsaved_scenes"].append(sp)
			for sp in still:
				var fp := str(sp)
				if FileAccess.file_exists(fp) and not _failed_scene_saves.has(fp):
					_failed_scene_saves[fp] = scene_md5_before.get(fp, FileAccess.get_md5(fp))
			# Closing a scene discards its unsaved edits, so its failure record
			# must go too, even if it is reopened later with the same file.
			if editor_plugin != null and editor_plugin.has_signal("scene_closed") and not editor_plugin.is_connected("scene_closed", _on_scene_closed_clear_failure):
				editor_plugin.connect("scene_closed", _on_scene_closed_clear_failure)
	if save_scripts and scripts_saved == true:
		var still_scripts: Array = _all_unsaved(after["unsaved_scripts"])
		# Built-in scripts are saved inside their scene, and Godot clears their
		# modified flag even when that scene write failed. Compare each open
		# built-in buffer with the source actually stored in the scene file.
		for pair: Dictionary in get_open_script_editor_pairs():
			var bpath: String = pair["path"]
			if not bpath.contains("::") or still_scripts.has(bpath):
				continue
			var base_editor: Control = (pair["editor"] as ScriptEditorBase).get_base_editor()
			if not base_editor is TextEdit:
				continue
			var parts := bpath.split("::", true, 1)
			var on_disk: Variant = _builtin_script_source_on_disk(parts[0], parts[1])
			if on_disk is String:
				if (on_disk as String).replace("\r\n", "\n") != (base_editor as TextEdit).text.replace("\r\n", "\n"):
					still_scripts.append(bpath)
			elif before["unsaved_scripts"] is Array and (before["unsaved_scripts"] as Array).has(bpath):
				# It had edits to save and they cannot be confirmed on disk;
				# do not report that as saved.
				still_scripts.append(bpath)
		# Godot clears a script's modified flag even when the write failed
		# (read-only file, verified on 4.7.2), and a buffer left over from an
		# earlier failed save is no longer flagged at all. So verify EVERY
		# open file-backed buffer against disk, not only the flagged ones.
		for spath: String in get_buffers_differing_from_disk():
			if not still_scripts.has(spath):
				still_scripts.append(spath)
		if after["unsaved_scripts"] == null:
			scripts_saved = null
		elif not still_scripts.is_empty():
			scripts_saved = false
			failed["scripts"] = still_scripts
			# Godot now reports these clean; remember them so a reload
			# cannot silently replace the unsaved edits with disk contents.
			record_failed_script_saves(still_scripts)

	var payload := {
		"scenes_saved": scenes_saved,
		"scripts_saved": scripts_saved,
		"scripts_rewritten_by_scene_save": script_md5_rewritten,
		"before": {
			"unsaved_scenes": before["unsaved_scenes"],
			"unsaved_scripts": before["unsaved_scripts"],
		},
		"remaining": {
			"unsaved_scenes": after["unsaved_scenes"],
			"unsaved_scripts": after["unsaved_scripts"],
		},
		"godot_version": after["godot_version"],
	}
	if after.has("notes"):
		notes.append_array(after["notes"])
	if not notes.is_empty():
		payload["notes"] = notes
	if not failed.is_empty():
		payload["failed_to_save"] = failed
		payload["suggestion"] = "Godot could not save these (read-only file, missing folder, or a saver error). Check the Output panel, fix the cause, and call save_all again."
		# The server passes on the message, not the rest.
		var names: Array = failed.get("scenes", []) + failed.get("scripts", [])
		var more := " and %d more" % (names.size() - 20) if names.size() > 20 else ""
		return error(-32000, "save_all could not save everything it was asked to. Still unsaved: %s%s" % [", ".join(PackedStringArray(names.slice(0, 20))), more], payload)
	return success(payload)


## Source of built-in GDScript `sub_id` as stored in the text scene at
## `scene_path` (the script/source string of its [sub_resource]), or null
## when it cannot be read (binary .scn, missing block). Godot writes the
## source with only \\ and \" escaped; newlines are literal.
func _builtin_script_source_on_disk(scene_path: String, sub_id: String) -> Variant:
	if not FileAccess.file_exists(scene_path):
		return null
	if not scene_path.ends_with(".tscn"):
		return _builtin_script_source_from_load(scene_path, sub_id)
	var text := FileAccess.get_file_as_string(scene_path)
	var header := '[sub_resource type="GDScript" id="%s"]' % sub_id
	var at := text.find(header)
	if at == -1:
		return null
	var next_section := text.find("\n[", at + header.length())
	var key := 'script/source = "'
	var src_at := text.find(key, at)
	if src_at == -1 or (next_section != -1 and src_at > next_section):
		return null
	var i := src_at + key.length()
	var out := ""
	while i < text.length():
		var ch := text[i]
		if ch == "\\" and i + 1 < text.length():
			out += text[i + 1]
			i += 2
			continue
		if ch == '"':
			return out
		out += ch
		i += 1
	return null


## Binary scenes (.scn) and anything the text parser cannot read: load the
## scene fresh from disk, bypassing the resource cache (which still holds
## the edited, unsaved script), and find the built-in script by its scene
## unique id among the node properties.
func _builtin_script_source_from_load(scene_path: String, sub_id: String) -> Variant:
	var ps := ResourceLoader.load(scene_path, "", ResourceLoader.CACHE_MODE_IGNORE) as PackedScene
	if ps == null:
		return null
	var state := ps.get_state()
	for n in state.get_node_count():
		for pi in state.get_node_property_count(n):
			var v: Variant = state.get_node_property_value(n, pi)
			if v is Script and (v as Resource).resource_scene_unique_id == sub_id:
				return (v as Script).source_code
	return null


## Every non-empty entry of an unsaved list (null = unknown yields []).
## Untitled scenes have no path and are reported separately.
func _all_unsaved(after_list: Variant) -> Array:
	var out: Array = []
	if after_list is Array:
		for entry in after_list:
			if not str(entry).is_empty():
				out.append(entry)
	return out


## Entries that were unsaved before and are still unsaved after. Either list
## may be null (unknown on older Godot), which yields [].
func _still_unsaved(before_list: Variant, after_list: Variant) -> Array:
	var out: Array = []
	if not before_list is Array or not after_list is Array:
		return out
	for entry in after_list:
		# Untitled scenes have no path and are reported separately.
		if str(entry).is_empty():
			continue
		if (before_list as Array).has(entry):
			out.append(entry)
	return out


func _set_auto_dismiss(params: Dictionary) -> Dictionary:
	var enabled: bool = params.get("enabled", true)
	editor_plugin.auto_dismiss_dialogs = enabled
	editor_plugin.auto_dismiss_until_ms = Time.get_ticks_msec() + AUTO_DISMISS_SEC * 1000
	var out := {
		"auto_dismiss": enabled,
		"message": "Auto-dismiss dialogs %s" % ("enabled" if enabled else "disabled"),
	}
	if enabled:
		out["turns_off_after_sec"] = AUTO_DISMISS_SEC
	if not dialogs_answered.is_empty():
		out["answered"] = dialogs_answered.duplicate()
	if not dialogs_left.is_empty():
		out["left_open"] = dialogs_left.values()
	dialogs_answered.clear()
	dialogs_left.clear()
	return success(out)


## set_auto_dismiss also ends by itself: the person goes on working in the editor.
const AUTO_DISMISS_SEC := 600
## What was done to dialogs since the last set_auto_dismiss: texts.
static var dialogs_answered: Array = []
static var dialogs_left := {}


## Answers one dialog, if it is one of those that may be answered without the
## person: a notice that has only OK, a question about files that changed outside
## the editor when no unsaved work is lost by it, and the one about missing files
## (closed). Everything else is a question of the person's own work.
func answer_dialog(dialog: AcceptDialog) -> void:
	var what := ("%s: %s" % [dialog.title, dialog.dialog_text]).trim_prefix(": ").trim_suffix(": ").replace("\n", " ").left(300)
	# Its OK button is "Open Anyway", which opens the broken scene and makes it
	# the edited scene, so later commands would land in the wrong scene.
	if dialog.is_class("DependencyErrorDialog"):
		dialog.hide()
		_answered("Closed without opening the scene", what)
		return
	var on_ok := _handlers(dialog, "confirmed")
	var why := "a question for the person"
	if on_ok.contains("::reload_scripts"):
		# Also JSON and other texts, which are not among the scripts.
		var unsaved := EditorInterface.get_script_editor().get_open_script_editors().any(func(tab: ScriptEditorBase) -> bool:
			var edit := tab.get_base_editor() as TextEdit
			return edit != null and edit.get_version() != edit.get_saved_version())
		why = "" if not unsaved else "scripts in the script editor have unsaved changes, which reloading could throw away"
	elif on_ok.contains("::_reload_modified_scenes"):
		# On OK Godot looks again at the time of every open scene's file, not only at
		# those in the list, and not at what is in them. One without a file it leaves alone.
		var lost := unsaved_or_all_open_scenes().filter(func(path: String) -> bool: return not path.is_empty() and FileAccess.get_modified_time(path) != _scene_times.get(path, -1))
		why = "" if lost.is_empty() else "reloading could throw away the unsaved changes in %s" % ", ".join(lost)
	elif dialog.get_class() == "AcceptDialog" and dialog.get_script() == null and on_ok.is_empty() and _handlers(dialog, "custom_action").is_empty() and not dialog.dialog_text.is_empty():
		why = ""
	if why.is_empty():
		dialog.get_ok_button().emit_signal("pressed")
		_answered("Pressed OK", what)
	elif not dialogs_left.has(dialog.get_instance_id()):
		dialogs_left[dialog.get_instance_id()] = "%s (%s)" % [what, why]
		push_warning("[MCP] Left a dialog open: %s" % dialogs_left[dialog.get_instance_id()])


func _answered(how: String, what: String) -> void:
	dialogs_answered.append("%s: %s" % [how, what])
	push_warning("[MCP] Auto-dismissed editor dialog. %s: %s" % [how, what])


## The names of what is connected, in any language of the editor.
func _handlers(dialog: AcceptDialog, on: String) -> String:
	return " ".join(dialog.get_signal_connection_list(on).map(func(one: Dictionary) -> String: return str(one["callable"])))


## Main screens that EditorInterface.set_main_screen_editor() accepts on every
## Godot 4 version. From 4.8 they are EditorDocks too and are found in the tree.
const _MAIN_SCREEN_NAMES := ["2D", "3D", "Script", "Game", "AssetLib"]


## Every EditorDock in the editor UI (Godot 4.6+), keyed by node name - the
## name EditorInterface.get_dock_by_name() uses on 4.8. Empty on 4.5, where
## the class does not exist.
func _collect_editor_docks() -> Dictionary:
	var docks := {}
	if not ClassDB.class_exists("EditorDock"):
		return docks
	var stack: Array = [get_editor().get_base_control()]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		if node.is_class("EditorDock"):
			docks[str(node.name)] = node
		for child in node.get_children():
			stack.append(child)
	return docks


## show_editor_dock: brings an editor dock or main screen to the front (2D, 3D,
## Script, Game, FileSystem, Inspector, Output, Animation, ...), e.g. before
## get_editor_screenshot. Without 'name' it lists what can be shown.
## Docks need Godot 4.6+; the main screens work on every version through
## set_main_screen_editor() and are ordinary docks from 4.8.
func _show_editor_dock(params: Dictionary) -> Dictionary:
	var docks := _collect_editor_docks()
	var names: Array = docks.keys()
	for screen: String in _MAIN_SCREEN_NAMES:
		if not names.has(screen) and not (screen == "AssetLib" and names.has("Asset Store")):
			names.append(screen)
	names.sort()

	var requested: String = optional_string(params, "name", "")
	if requested.is_empty():
		var listing: Array = []
		for dock_name: String in names:
			var entry := {"name": dock_name}
			if docks.has(dock_name):
				entry["visible"] = (docks[dock_name] as Control).is_visible_in_tree()
				if _is_main_screen_dock(docks[dock_name]):
					entry["main_screen"] = true
				var title: Variant = (docks[dock_name] as Object).get("title")
				if title is String and not (title as String).is_empty() and title != dock_name:
					entry["title"] = title
			else:
				entry["main_screen"] = true
			listing.append(entry)
		return success({"docks": listing, "count": listing.size(), "godot_version": get_godot_version_string()})

	# Exact name first, then case-insensitive.
	var resolved := ""
	for dock_name: String in names:
		if dock_name == requested:
			resolved = dock_name
			break
	if resolved.is_empty():
		for dock_name: String in names:
			if dock_name.to_lower() == requested.to_lower():
				resolved = dock_name
				break
	# The asset library screen is "AssetLib" up to 4.7 and "Asset Store" from 4.8.
	if resolved.is_empty():
		var squashed := requested.to_lower().replace(" ", "")
		if squashed == "assetlib" or squashed == "assetstore" or squashed == "assetlibrary":
			for candidate: String in ["Asset Store", "AssetLib"]:
				if names.has(candidate):
					resolved = candidate
					break
	if resolved.is_empty():
		return error_not_found("Editor dock '%s'" % requested, "Available: %s" % ", ".join(names))

	# Main screens switch through set_main_screen_editor() on every version:
	# on 4.8, where they are docks, make_visible() does not bring them forward
	# (measured on 4.8 beta 5).
	if docks.has(resolved) and not _is_main_screen_dock(docks[resolved]):
		var dock: Control = docks[resolved]
		dock.call("make_visible")
		return success({"name": resolved, "shown": true, "visible": dock.is_visible_in_tree(), "kind": "dock"})
	get_editor().set_main_screen_editor(resolved)
	var out := {"name": resolved, "shown": true, "kind": "main_screen"}
	if docks.has(resolved):
		out["visible"] = (docks[resolved] as Control).is_visible_in_tree()
	return success(out)


func _is_main_screen_dock(dock: Node) -> bool:
	var parent := dock.get_parent()
	return parent != null and parent.is_class("EditorMainScreen")
