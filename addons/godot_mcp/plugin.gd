@tool
extends EditorPlugin

const BaseCommand := preload("res://addons/godot_mcp/commands/base_command.gd")

const _MCP_AUTOLOADS: Array[Array] = [
	["autoload/MCPScreenshot", "res://addons/godot_mcp/mcp_screenshot_service.gd"],
	["autoload/MCPInputService", "res://addons/godot_mcp/mcp_input_service.gd"],
	["autoload/MCPGameInspector", "res://addons/godot_mcp/mcp_game_inspector_service.gd"],
]

# Project setting: when false, the plugin never adds or removes the MCP
# autoloads - the project owns them (e.g. commits them to version control).
const _MANAGE_AUTOLOADS_SETTING := "godot_mcp_pro/manage_autoloads"

# Records which autoloads this plugin injected and has not removed yet. It lives
# in the project's editor data folder (res://.godot/editor), which is not under
# version control, so a leftover marker means a crashed session - never a
# committed entry (issue #48; fix contributed by nidarian in PR #50).
const _INJECTED_MARKER_FILE := "mcp_injected_autoloads.json"

const _MCP_TEMP_FILES: Array[String] = [
	"mcp_game_request",
	"mcp_game_response",
	"mcp_input_commands",
	"mcp_screenshot_request",
]

var websocket_server: Node
var command_router: Node
var status_panel: Control
# EditorDock hosting status_panel on Godot 4.6+; null on 4.5, where the panel
# goes through the legacy add_control_to_bottom_panel path instead.
var _status_dock: Control
var auto_dismiss_dialogs: bool = false
# True inside a headless child editor started by MCP itself (export_patch_pck
# runs `godot --headless --export-patch`, which loads editor plugins). There
# the plugin must stay completely inert: connecting to the MCP server ports
# would let it steal commands meant for the real editor, injecting/removing
# autoloads would rewrite project.godot under the live editor, and cleaning
# up temp files on exit would delete the live editor's in-flight IPC files,
# which live in the same user:// directory.
var _inert := false
var _was_playing := false
## Command line arguments for the next game the editor starts (repro_record).
var extra_run_args := PackedStringArray()
# Track which autoloads THIS session injected (vs project-owned)
var _session_injected_autoloads: Array[String] = []

func _enter_tree() -> void:
	if _should_stay_inert():
		_inert = true
		# _process polls shared user:// files (debugger-continue requests);
		# an export child must not consume the live editor's.
		set_process(false)
		return
	BaseCommand.remember_project_file()
	_register_project_settings()
	# Locks held by handlers of a previous plugin instance (disabled or
	# reloaded mid-command) would otherwise stay held.
	BaseCommand.reset_session_state()
	preload("res://addons/godot_mcp/commands/export_commands.gd").reset_export_session_state()

	# Create command router
	command_router = preload("res://addons/godot_mcp/command_router.gd").new()
	command_router.name = "MCPCommandRouter"
	command_router.editor_plugin = self
	add_child(command_router)

	# Create WebSocket server
	websocket_server = preload("res://addons/godot_mcp/websocket_server.gd").new()
	websocket_server.name = "MCPWebSocketServer"
	websocket_server.command_router = command_router
	add_child(websocket_server)

	# Create status panel
	var panel_scene: PackedScene = preload("res://addons/godot_mcp/ui/status_panel.tscn")
	status_panel = panel_scene.instantiate()
	_add_status_panel()
	status_panel.call_deferred("setup", websocket_server, command_router)

	# Inject MCP autoloads into project settings
	_inject_autoloads()

	websocket_server.start_server()
	var cfg := ConfigFile.new()
	var ver := "unknown"
	if cfg.load("res://addons/godot_mcp/plugin.cfg") == OK:
		ver = cfg.get_value("plugin", "version", "unknown")
	print("[MCP] Godot MCP Pro v%s started (%s)" % [ver, websocket_server.describe_ports()])


## Called by Godot 4.6+ for every game it starts. Older versions ignore it and
## repro_commands.gd takes another way.
func _run_scene(_scene: String, args: PackedStringArray) -> PackedStringArray:
	args.append_array(extra_run_args)
	return args


## The plugin has nothing to do in a command-line export (the editor is only
## loaded to pack the project) and must not touch shared state there; the same
## applies to the headless child editors MCP starts, marked by an env var.
func _should_stay_inert() -> bool:
	if OS.has_environment("GODOT_MCP_HEADLESS_CHILD"):
		return true
	for arg in OS.get_cmdline_args():
		if arg in ["--export-release", "--export-debug", "--export-pack", "--export-patch"]:
			return true
	return false


func _exit_tree() -> void:
	if _inert:
		return
	# A patch export in flight loses its handler with this plugin; stop its
	# child process and remove its temp files instead of orphaning them.
	preload("res://addons/godot_mcp/commands/export_commands.gd").abort_active_export()
	# Remove MCP autoloads and clean up temp files
	_remove_autoloads()
	_cleanup_temp_files()

	if websocket_server:
		websocket_server.stop_server()

	if _status_dock:
		# remove_dock only detaches the dock; freeing it also frees the
		# status panel inside it.
		call("remove_dock", _status_dock)
		_status_dock.queue_free()
		_status_dock = null
		status_panel = null
	elif status_panel:
		remove_control_from_bottom_panel(status_panel)
		status_panel.queue_free()

	if command_router:
		command_router.queue_free()

	if websocket_server:
		websocket_server.queue_free()

	print("[MCP] Godot MCP Pro stopped")


## Adds the status panel to the editor's bottom panel.
## Godot 4.6+ has a real dock API: the panel is placed in an EditorDock whose
## default slot is the bottom panel, which also gives it a proper tab icon
## (shown when Editor Settings > Interface > Editor > Bottom Dock Tab Style
## includes icons) and lets the user float it. EditorDock and add_dock are
## reached by name through ClassDB/call(), so this file still parses on 4.5,
## where neither exists; 4.5 keeps the legacy add_control_to_bottom_panel.
func _add_status_panel() -> void:
	if ClassDB.class_exists("EditorDock") and has_method("add_dock"):
		_status_dock = ClassDB.instantiate("EditorDock")
		_status_dock.name = "MCPProDock"
		_status_dock.set("title", "MCP Pro")
		_status_dock.set("default_slot", ClassDB.class_get_integer_constant("EditorDock", "DOCK_SLOT_BOTTOM"))
		# Same layouts Godot gives a legacy bottom-panel control: the panel is
		# laid out for a wide strip, not a narrow side column.
		_status_dock.set("available_layouts",
			ClassDB.class_get_integer_constant("EditorDock", "DOCK_LAYOUT_HORIZONTAL")
			| ClassDB.class_get_integer_constant("EditorDock", "DOCK_LAYOUT_FLOATING"))
		var icon := _load_panel_icon()
		if icon != null:
			_status_dock.set("dock_icon", icon)
		_status_dock.add_child(status_panel)
		call("add_dock", _status_dock)
		return
	var panel_button: Button = add_control_to_bottom_panel(status_panel, "MCP Pro")
	_apply_panel_icon.call_deferred(panel_button)


## Gives the legacy (Godot 4.5) bottom-panel tab button an icon (issue #38).
## The SVG is rasterised at the editor scale instead of relying on the import
## pipeline, so it also works on the very first enable before the file has
## been imported.
func _apply_panel_icon(button: Button) -> void:
	var icon := _load_panel_icon()
	if icon != null and button != null and is_instance_valid(button):
		button.icon = icon


func _load_panel_icon() -> Texture2D:
	const ICON_PATH := "res://addons/godot_mcp/icons/mcp_pro.svg"
	var file := FileAccess.open(ICON_PATH, FileAccess.READ)
	if file == null:
		return null
	var svg := file.get_as_text()
	file.close()
	var img := Image.new()
	if img.load_svg_from_string(svg, EditorInterface.get_editor_scale()) != OK:
		return null
	return ImageTexture.create_from_image(img)


## Declares the opt-in connection token setting so it is discoverable in
## Project Settings. Defaults to false, so nothing changes unless a user turns
## it on — see SECURITY.md for what it does and does not protect against.
func _register_project_settings() -> void:
	const KEY := "godot_mcp_pro/require_connection_token"
	if not ProjectSettings.has_setting(KEY):
		ProjectSettings.set_setting(KEY, false)
	ProjectSettings.set_initial_value(KEY, false)
	ProjectSettings.add_property_info({
		"name": KEY,
		"type": TYPE_BOOL,
		"hint": PROPERTY_HINT_NONE,
		"hint_string": "Require MCP servers to present the token in user://mcp_auth_token before accepting commands.",
	})
	ProjectSettings.set_as_basic(KEY, true)

	# Empty (the default) keeps the usual behaviour: talk to every server.
	const PORTS_KEY := "godot_mcp_pro/allowed_ports"
	if not ProjectSettings.has_setting(PORTS_KEY):
		ProjectSettings.set_setting(PORTS_KEY, "")
	ProjectSettings.set_initial_value(PORTS_KEY, "")
	ProjectSettings.add_property_info({
		"name": PORTS_KEY,
		"type": TYPE_STRING,
		"hint": PROPERTY_HINT_PLACEHOLDER_TEXT,
		"hint_string": "e.g. 6506 — only connect to these MCP server ports (comma-separated). Empty: all.",
	})
	ProjectSettings.set_as_basic(PORTS_KEY, true)

	if not ProjectSettings.has_setting(_MANAGE_AUTOLOADS_SETTING):
		ProjectSettings.set_setting(_MANAGE_AUTOLOADS_SETTING, true)
	ProjectSettings.set_initial_value(_MANAGE_AUTOLOADS_SETTING, true)
	ProjectSettings.add_property_info({
		"name": _MANAGE_AUTOLOADS_SETTING,
		"type": TYPE_BOOL,
		"hint": PROPERTY_HINT_NONE,
		"hint_string": "Add the MCP autoloads when the editor opens and remove them when it closes. Turn off if your project commits them; turning it off mid-session keeps the ones already added.",
	})
	ProjectSettings.set_as_basic(_MANAGE_AUTOLOADS_SETTING, true)


func _inject_autoloads() -> void:
	_session_injected_autoloads.clear()
	if not _manages_autoloads():
		return
	# Saving writes the whole file: what Git or a text editor changed stays.
	var problem := BaseCommand.take_over_project_file()
	if not problem.is_empty():
		push_warning("[MCP] The MCP autoloads were not added. " + problem)
		return
	var previously_injected := _read_injected_marker()
	var unmarked: Array[String] = []
	var changed := false
	for entry: Array in _MCP_AUTOLOADS:
		var key: String = entry[0]
		var script: String = entry[1]
		var wanted := "*" + script
		if not ProjectSettings.has_setting(key):
			ProjectSettings.set_setting(key, wanted)
			_session_injected_autoloads.append(key)
			changed = true
			continue

		var existing := str(ProjectSettings.get_setting(key))
		if existing == wanted or existing == script:
			if key in previously_injected:
				# Left behind by a previous session that crashed or was killed
				# before _exit_tree ran. Reclaim it, or it stays in project.godot
				# forever and logs "Can't autoload" once the addon is gone.
				_session_injected_autoloads.append(key)
			else:
				# Not added by this plugin: committed on purpose (leave it alone,
				# as #17 promised), or left by a crash whose marker is gone (for
				# example the .godot folder was deleted). Keep it, but say so.
				unmarked.append(key)
		else:
			# A different script owns this name. Injecting would clobber the
			# project's own autoload, and not injecting leaves the matching
			# MCP service unavailable — so say which it is.
			push_warning(
				"[MCP] Autoload '%s' already points at '%s', not the MCP service. Leaving it alone; the features backed by %s will not work." % [
					key, existing, script.get_file()
				]
			)
	if not unmarked.is_empty():
		push_warning(
			"[MCP] project.godot already has MCP autoload(s) this plugin did not add: %s. They are left alone. If they are leftovers from a crashed session, remove them from project.godot. If your project commits them on purpose, set %s = false to silence this message." % [
				", ".join(unmarked), _MANAGE_AUTOLOADS_SETTING
			]
		)
	_write_injected_marker(_session_injected_autoloads)
	if changed:
		BaseCommand.save_project_file()


func _remove_autoloads() -> void:
	# Only remove autoloads that THIS session injected or reclaimed.
	# Pre-existing project-owned autoloads are preserved.
	if not _manages_autoloads():
		# Switched off (possibly mid-session): whatever is in project.godot now
		# belongs to the project, including what this session added.
		_session_injected_autoloads.clear()
		_write_injected_marker([])
		return
	# As above. Not possible: the file and the marker stay, the next start removes
	# the autoloads.
	if not BaseCommand.take_over_project_file().is_empty():
		return
	var changed := false
	var wanted_by_key := {}
	for entry: Array in _MCP_AUTOLOADS:
		wanted_by_key[entry[0]] = entry[1]

	# Before 4.6 Godot crashes when it hears of this while SceneTree.quit() or
	# --quit-after ends it: its windows are already out of the tree. The timer only runs when the editor stays open
	# (the plugin was switched off), and then it is told.
	var settings := Engine.get_singleton("ProjectSettings")
	var silence := not settings.is_blocking_signals()
	if silence:
		settings.set_block_signals(true)
		get_tree().create_timer(0.01).timeout.connect(settings.emit_signal.bind("settings_changed"))

	for key: String in _session_injected_autoloads:
		if not ProjectSettings.has_setting(key):
			continue
		var script: String = wanted_by_key.get(key, "")
		var current := str(ProjectSettings.get_setting(key))
		# The user may have repointed it at their own script mid-session;
		# removing that would delete their work rather than ours.
		if current != "*" + script and current != script:
			continue
		ProjectSettings.set_setting(key, null)
		changed = true
	_session_injected_autoloads.clear()
	_write_injected_marker([])
	if changed:
		BaseCommand.save_project_file()
	if silence:
		settings.set_block_signals.call_deferred(false)  # after what is waiting to be sent


func _manages_autoloads() -> bool:
	return bool(ProjectSettings.get_setting(_MANAGE_AUTOLOADS_SETTING, true))


func _injected_marker_path() -> String:
	return EditorInterface.get_editor_paths().get_project_settings_dir().path_join(_INJECTED_MARKER_FILE)


func _read_injected_marker() -> Array:
	var path := _injected_marker_path()
	if not FileAccess.file_exists(path):
		return []
	var data: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	return data if data is Array else []


## Writes the keys this session injected; an empty list deletes the marker.
func _write_injected_marker(keys: Array) -> void:
	var path := _injected_marker_path()
	if keys.is_empty():
		if FileAccess.file_exists(path):
			DirAccess.remove_absolute(path)
		return
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		push_warning("[MCP] Could not write %s: crash leftovers may not be reclaimed" % path)
		return
	f.store_string(JSON.stringify(keys))
	f.close()


var _dialog_check_timer: float = 0.0
const _DIALOG_CHECK_INTERVAL: float = 0.5  # Check every 0.5 seconds

func _process(delta: float) -> void:
	if _inert:
		return
	# When a game stops (MCP stop_scene, the editor's Stop button, a crash),
	# anything it left unread belongs to that session: remove it so the next
	# play session cannot pick it up.
	var playing := EditorInterface.is_playing_scene()
	if _was_playing and not playing:
		preload("res://addons/godot_mcp/commands/base_command.gd").bump_play_session()
		_clear_session_ipc_files()
	_was_playing = playing
	# Check if game inspector requested debugger continue
	var flag_path := OS.get_user_data_dir() + "/mcp_debugger_continue"
	if FileAccess.file_exists(flag_path):
		DirAccess.remove_absolute(flag_path)
		_try_debugger_continue()

	# Periodically check for blocking editor dialogs (only when enabled by AI)
	if auto_dismiss_dialogs:
		_dialog_check_timer += delta
		if _dialog_check_timer >= _DIALOG_CHECK_INTERVAL:
			_dialog_check_timer = 0.0
			_auto_dismiss_dialogs()


func _try_debugger_continue() -> void:
	# Last resort: find and press the debugger Continue button to unstick the game
	var base: Node = EditorInterface.get_base_control()
	var continue_btn := _find_debugger_continue_button(base)
	if continue_btn and continue_btn.visible and not continue_btn.disabled:
		continue_btn.emit_signal("pressed")
		push_warning("[MCP] Auto-pressed debugger Continue button")
	else:
		push_warning("[MCP] Could not find debugger Continue button")


func _find_debugger_continue_button(node: Node) -> Button:
	# Search for the Continue button in ScriptEditorDebugger.
	# The editor UI is translated, so matching tooltip/label text fails for
	# non-English editors (issue #34: Italian → "Continua"). Match by the editor
	# theme icon "DebugContinue" first, falling back to English text.
	var continue_icon: Texture2D = null
	var base: Control = EditorInterface.get_base_control()
	if base != null and base.has_theme_icon("DebugContinue", "EditorIcons"):
		continue_icon = base.get_theme_icon("DebugContinue", "EditorIcons")
	return _find_continue_button_recursive(node, continue_icon)


func _find_continue_button_recursive(node: Node, continue_icon: Texture2D) -> Button:
	if node is Button:
		var btn: Button = node
		if continue_icon != null and btn.icon == continue_icon:
			return btn
		if btn.tooltip_text.contains("Continue") or btn.text == "Continue":
			return btn
	for child in node.get_children():
		var found: Button = _find_continue_button_recursive(child, continue_icon)
		if found:
			return found
	return null


func _auto_dismiss_dialogs() -> void:
	var base: Node = EditorInterface.get_base_control()
	if not base:
		return
	_find_and_dismiss_dialogs(base)


func _find_and_dismiss_dialogs(node: Node) -> void:
	if node is AcceptDialog and node.visible:
		var dialog: AcceptDialog = node
		# Never dismiss file dialogs or non-modal popups
		if dialog is FileDialog:
			return
		if not dialog.exclusive:
			return
		# A question that only the user may answer (the History tab of the panel).
		if dialog.has_meta("mcp_ask_user"):
			return
		# Get dialog title/text for logging
		var title := dialog.title
		var text := dialog.dialog_text
		# The "Error loading" dependency dialog is the exception to "accept":
		# its OK button is "Open Anyway", which opens the broken scene and makes
		# it the edited scene, so later commands would land in the wrong scene.
		# It appears whenever a scene with a missing dependency is loaded, even
		# by a read-only tool. Close it instead.
		if dialog.is_class("DependencyErrorDialog"):
			dialog.hide()
			push_warning("[MCP] Auto-closed dependency error dialog without opening the scene: '%s'" % title)
			return
		# Accept the dialog (presses OK / confirms)
		dialog.get_ok_button().emit_signal("pressed")
		push_warning("[MCP] Auto-dismissed editor dialog: '%s' — %s" % [title, text])
		return  # One dialog per check cycle to avoid side effects

	for child in node.get_children():
		# Only search visible Windows to keep the scan lightweight
		if child is Window and not child.visible:
			continue
		_find_and_dismiss_dialogs(child)


func _clear_session_ipc_files() -> void:
	var dirs: Array = [OS.get_user_data_dir()]
	var helper: Node = preload("res://addons/godot_mcp/commands/base_command.gd").new()
	var game_dir: String = helper.call("get_game_user_dir")
	helper.free()
	if not dirs.has(game_dir):
		dirs.append(game_dir)
	var base_script := preload("res://addons/godot_mcp/commands/base_command.gd")
	var own_tmp := ".tmp_%d_" % OS.get_process_id()
	for d: String in dirs:
		var dir := DirAccess.open(d)
		if dir == null:
			continue
		for f in dir.get_files():
			if f == "mcp_input_commands" or f == "mcp_game_request":
				# Only this editor's own: another editor sharing user:// may
				# have input pending for its still-running game.
				base_script.remove_ipc_file_if_owned(d.path_join(f))
			elif (f.begins_with("mcp_input_commands.tmp_") or f.begins_with("mcp_game_request.tmp_")) and f.contains(own_tmp):
				dir.remove(f)
			elif f == "mcp_game_view_%d" % OS.get_process_id():
				dir.remove(f)  # the size of the game that is gone


func _cleanup_temp_files() -> void:
	var user_dir := OS.get_user_data_dir()
	var base_script := preload("res://addons/godot_mcp/commands/base_command.gd")
	for filename: String in _MCP_TEMP_FILES:
		# Only this editor's own (or unowned legacy) files: another editor
		# sharing user:// may have input or a request pending right now.
		base_script.remove_ipc_file_if_owned(user_dir + "/" + filename)
	# Release acknowledgements the editor stopped waiting for (see
	# input_commands.gd) are never read; drop any that are left.
	# Only this editor's own: another editor sharing user:// may be waiting on
	# its ack right now. Ack ids start with the waiting editor's process id.
	var dir := DirAccess.open(user_dir)
	if dir != null:
		var own_prefix := "mcp_input_ack_%d_" % OS.get_process_id()
		for f in dir.get_files():
			if f.begins_with(own_prefix):
				dir.remove(f)
	# Also clean up screenshot image
	var screenshot_path := user_dir + "/mcp_screenshot.png"
	if FileAccess.file_exists(screenshot_path):
		DirAccess.remove_absolute(screenshot_path)
