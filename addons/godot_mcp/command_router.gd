@tool
extends Node

var editor_plugin: EditorPlugin
## Looks at the project before and after every tool (checkpoint_commands.gd).
var checkpoints: Node

var _command_handlers: Dictionary = {}  # method_name -> Callable
var _disabled_tools: Dictionary = {}  # method_name -> true
var _scenes := SceneInFront.new()

const ToolEffects := preload("res://addons/godot_mcp/utils/tool_effects.gd")
const ResourceFiles := preload("res://addons/godot_mcp/utils/resource_files.gd")
const SceneInFront := preload("res://addons/godot_mcp/utils/scene_in_front.gd")
const TOOL_CONFIG_PATH := "user://mcp_tool_config.cfg"


func _ready() -> void:
	_load_tool_config()
	_register_commands()


func forget_client(who: String) -> void:
	_scenes.forget(who)


func _register_commands() -> void:
	var command_classes := [
		preload("res://addons/godot_mcp/commands/project_commands.gd"),
		preload("res://addons/godot_mcp/commands/scene_commands.gd"),
		preload("res://addons/godot_mcp/commands/node_commands.gd"),
		preload("res://addons/godot_mcp/commands/script_commands.gd"),
		preload("res://addons/godot_mcp/commands/editor_commands.gd"),
		preload("res://addons/godot_mcp/commands/input_commands.gd"),
		preload("res://addons/godot_mcp/commands/runtime_commands.gd"),
		preload("res://addons/godot_mcp/commands/animation_commands.gd"),
		preload("res://addons/godot_mcp/commands/tilemap_commands.gd"),
		preload("res://addons/godot_mcp/commands/theme_commands.gd"),
		preload("res://addons/godot_mcp/commands/profiling_commands.gd"),
		preload("res://addons/godot_mcp/commands/batch_commands.gd"),
		preload("res://addons/godot_mcp/commands/shader_commands.gd"),
		preload("res://addons/godot_mcp/commands/export_commands.gd"),
		preload("res://addons/godot_mcp/commands/resource_commands.gd"),
		preload("res://addons/godot_mcp/commands/input_map_commands.gd"),
		preload("res://addons/godot_mcp/commands/scene_3d_commands.gd"),
		preload("res://addons/godot_mcp/commands/physics_commands.gd"),
		preload("res://addons/godot_mcp/commands/analysis_commands.gd"),
		preload("res://addons/godot_mcp/commands/animation_tree_commands.gd"),
		preload("res://addons/godot_mcp/commands/audio_commands.gd"),
		preload("res://addons/godot_mcp/commands/navigation_commands.gd"),
		preload("res://addons/godot_mcp/commands/particle_commands.gd"),
		preload("res://addons/godot_mcp/commands/test_commands.gd"),
		preload("res://addons/godot_mcp/commands/android_commands.gd"),
		preload("res://addons/godot_mcp/commands/headless_commands.gd"),
		preload("res://addons/godot_mcp/commands/class_reference_commands.gd"),
		preload("res://addons/godot_mcp/commands/gdscript_lint_commands.gd"),
		preload("res://addons/godot_mcp/commands/csharp_commands.gd"),
		preload("res://addons/godot_mcp/commands/repro_commands.gd"),
		preload("res://addons/godot_mcp/commands/smoke_commands.gd"),
		preload("res://addons/godot_mcp/commands/reference_commands.gd"),
		preload("res://addons/godot_mcp/commands/checkpoint_commands.gd"),
	]

	for cmd_class in command_classes:
		var cmd: Node = cmd_class.new()
		cmd.editor_plugin = editor_plugin
		if cmd.has_method("before") and cmd.has_method("after"):
			checkpoints = cmd
		add_child(cmd)
		var methods: Dictionary = cmd.get_commands()
		for method_name: String in methods:
			_command_handlers[method_name] = methods[method_name]

	print("[MCP] Registered %d commands" % _command_handlers.size())


## who: the client that calls, so that each one has a scene of its own to work in.
func execute(method: String, params: Dictionary, who := "") -> Dictionary:
	if not _command_handlers.has(method):
		return {
			"error": {
				"code": -32601,
				"message": "Method not found: %s" % method,
				"data": {"available_methods": _command_handlers.keys()}
			}
		}

	if _disabled_tools.has(method):
		return {
			"error": {
				"code": -32603,
				"message": "Tool '%s' is disabled in MCP Server settings" % method
			}
		}

	while _scenes.is_opening(who) and (_scenes.writes(method, params) or method in SceneInFront.READ_THE_SCENE):
		await get_tree().process_frame
	var elsewhere := _scenes.refuse(who, method, params)
	if not elsewhere.is_empty():
		return elsewhere
	var handler: Callable = _command_handlers[method]
	# Before anything here waits: what comes after it has to know.
	_scenes.begin(who, method, params)
	# Not typed as Dictionary on assignment: a handler that returns something
	# else would raise here, aborting the coroutine so no response is ever
	# sent and the caller waits out its whole timeout instead of being told
	# what went wrong.
	var effect := ToolEffects.of(method, params)
	var changes := effect != ToolEffects.READ
	# Tools that write files, save or start a game do not begin while Godot takes in changed
	# files, see files_settled(). The checkpoint is made after that wait: a tool begins
	# right after its checks. When that began while copies were made, once more.
	# Pictures and the like are written without Godot's file system.
	var touches_files := method != "stop_scene" and (effect == ToolEffects.ANY or (effect == ToolEffects.FILES and not method in ToolEffects.READS))
	var give_up := Time.get_ticks_msec() + 15000
	var ticket := {}
	while true:
		if touches_files and not await checkpoints.files_settled(true, maxi(give_up - Time.get_ticks_msec(), 1)):
			var not_now: Dictionary = checkpoints.error_files_unsettled()
			_scenes.after(who, method, params, {}, not_now)
			return not_now
		ticket = await checkpoints.before(method, params)
		if ticket.has("error"):
			_scenes.after(who, method, params, {}, ticket)
			return ticket
		if not touches_files or not checkpoints.files_unsettled():
			break
		checkpoints.not_begun(ticket)
	# Before every tool that changes something, not in each of them: so all of them,
	# and every save, start from what is in the resource files now.
	var taken: Array[String] = []
	if changes:
		taken = ResourceFiles.look(true)
	# Once more: copies for a checkpoint take time.
	elsewhere = _scenes.refuse(who, method, params)
	if not elsewhere.is_empty():
		_scenes.after(who, method, params, {}, elsewhere)
		await checkpoints.after(ticket, elsewhere)
		return elsewhere
	var front := SceneInFront.in_front()
	var result: Variant = await handler.call(params)
	_scenes.after(who, method, params, front, result)
	ResourceFiles.note_named(params)
	ResourceFiles.look(false)
	if changes and result is Dictionary and result.get("result") is Dictionary:
		_tell_about_files(result["result"], taken)
	await checkpoints.after(ticket, result)
	if not result is Dictionary:
		return {
			"error": {
				"code": -32603,
				"message": "Handler for '%s' returned %s instead of a result dictionary" % [
					method, type_string(typeof(result))
				],
			}
		}
	# A script error ends the handler, and Godot then returns an empty
	# Dictionary: passed on, that would read as success.
	if not result.has("result") and not result.has("error"):
		return {
			"error": {
				"code": -32603,
				"message": "'%s' stopped with an internal error, so it may have done only a part, or nothing." % method,
				"data": {"suggestion": "See get_editor_errors for the script error, and check the state before trying again."},
			}
		}
	return result


func _tell_about_files(result: Dictionary, taken: Array[String]) -> void:
	if not taken.is_empty():
		result["files_taken_over"] = "Another program had changed %s. The editor took that over before this tool did its work." % ", ".join(taken)
	var both := ResourceFiles.blocking()
	if not both.is_empty():
		ResourceFiles.note_named_in_answer(both.keys())
		result["files_changed_outside"] = "The next save will stop: the editor and another program have different versions of %s." % ", ".join(both.keys())
	var other := ResourceFiles.untold()
	if not other.is_empty():
		result["files_not_compared"] = "The editor goes on with what it has of %s, without comparing it to the file: a script or shader of it was changed and Godot has not read that yet, or this kind cannot be exchanged while it is in use. Nothing stops the next save because of that. If another program wrote the file, look at it before you edit it here." % ", ".join(other)


func get_available_methods() -> Array:
	return _command_handlers.keys()


func is_tool_disabled(method: String) -> bool:
	return _disabled_tools.has(method)


func set_tool_disabled(method: String, disabled: bool) -> void:
	if disabled:
		_disabled_tools[method] = true
	else:
		_disabled_tools.erase(method)
	_save_tool_config()


func set_all_tools_disabled(disabled: bool) -> void:
	if disabled:
		for method: String in _command_handlers:
			_disabled_tools[method] = true
	else:
		_disabled_tools.clear()
	_save_tool_config()


func _load_tool_config() -> void:
	var cfg := ConfigFile.new()
	if cfg.load(TOOL_CONFIG_PATH) != OK:
		return
	if not cfg.has_section("disabled_tools"):
		return
	for method: String in cfg.get_section_keys("disabled_tools"):
		if cfg.get_value("disabled_tools", method, false):
			_disabled_tools[method] = true


func _save_tool_config() -> void:
	var cfg := ConfigFile.new()
	for method: String in _disabled_tools:
		cfg.set_value("disabled_tools", method, true)
	cfg.save(TOOL_CONFIG_PATH)
