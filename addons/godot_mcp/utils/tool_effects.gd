@tool
extends RefCounted

## What a command can do to the project's files, so that checkpoints know where
## to look before and after it. A command that is in none of the lists counts as
## ANY, and a test fails until it is listed.

const READ := "read"  # changes nothing in the project
const SCENE := "scene"  # changes what is open in the editor, writes no file
const FILES := "files"  # writes the files that its parameters or answer name
const ANY := "any"  # may write any file

const READS := [
	"analyze_scene_complexity", "analyze_signal_flow", "assert_node_state", "assert_screen_text",
	"batch_get_properties", "capture_frames", "checkpoint_create", "checkpoint_diff", "checkpoint_list",
	"checkpoint_restore", "clear_editor_selection", "clear_output", "click_button_by_text", "compare_screenshots",
	"detect_circular_dependencies", "export_project", "find_broken_references", "find_nearby_nodes", "find_node_references",
	"find_nodes_by_script", "find_nodes_by_type", "find_nodes_in_group", "find_script_references",
	"find_signal_connections", "find_ui_elements", "find_unused_resources", "focus_node",
	"get_android_preset_info", "get_animation_info", "get_animation_tree_structure", "get_audio_bus_layout",
	"get_audio_info", "get_autoload", "get_class_reference", "get_collision_info", "get_editor_camera",
	"get_editor_errors", "get_editor_performance", "get_editor_screenshot", "get_editor_selection",
	"get_export_info", "get_filesystem_tree", "get_game_node_properties", "get_game_scene_tree",
	"get_game_screenshot", "get_godot_executable", "get_gridmap_info", "get_input_actions", "get_navigation_info",
	"get_node_groups", "get_node_properties", "get_open_scripts", "get_output_log", "get_particle_info",
	"get_performance_monitors", "get_physics_layers", "get_project_info", "get_project_settings",
	"get_project_statistics", "get_resource_preview", "get_scene_dependencies", "get_scene_exports",
	"get_scene_file_content", "get_scene_tree", "get_shader_params", "get_signals", "get_test_report",
	"get_theme_info", "get_unsaved_state", "list_android_devices", "list_animations", "list_export_presets",
	"list_scripts", "monitor_properties", "move_to", "navigate_to", "open_scene", "project_path_to_uid",
	"read_resource", "read_script", "read_shader", "record_frames", "reload_plugin", "reload_project", "replay_recording",
	"repro_list", "run_stress_test", "run_test_scenario", "search_files", "search_in_files", "select_nodes",
	"set_auto_dismiss", "set_editor_camera", "set_game_node_property", "set_game_speed", "show_editor_dock",
	"simulate_action", "simulate_key", "simulate_mouse_click", "simulate_mouse_move", "simulate_sequence",
	"start_recording", "stop_recording", "tilemap_get_cell", "tilemap_get_info", "tilemap_get_used_cells",
	"uid_to_project_path", "validate_script", "wait_for_import", "wait_for_node", "watch_signals",
]

const SCENES := [
	"add_animation_track", "add_audio_player", "add_gridmap", "add_mesh_instance", "add_node", "add_raycast",
	"add_resource", "add_scene_instance", "add_state_machine_state", "add_state_machine_transition",
	"add_trail_3d", "add_virtual_joystick", "apply_particle_preset", "assign_shader_material", "attach_script",
	"bake_navigation_mesh", "batch_add_nodes", "batch_set_property", "close_script", "connect_signal",
	"create_animation", "create_animation_tree", "create_particles", "delete_node", "disconnect_signal",
	"duplicate_node", "move_node", "reload_open_scripts", "reload_scene_from_path", "remove_animation", "remove_state_machine_state",
	"remove_state_machine_transition", "rename_node", "set_anchor_preset", "set_animation_keyframe",
	"set_blend_tree_node", "set_navigation_layers", "set_node_groups", "set_particle_color_gradient",
	"set_particle_material", "set_physics_layers", "set_shader_param", "set_theme_color", "set_theme_constant", "set_theme_font_size",
	"set_theme_stylebox", "set_tree_parameter", "setup_camera_3d", "setup_collision", "setup_control",
	"setup_environment", "setup_ik_modifier", "setup_lighting", "setup_navigation_agent",
	"setup_navigation_region", "setup_physics_body", "tilemap_clear", "tilemap_fill_rect", "tilemap_set_cell",
	"update_property",
]

const WRITES := [
	"add_audio_bus", "add_audio_bus_effect", "add_autoload", "create_resource", "create_scene", "create_script",
	"create_shader", "create_theme", "delete_scene", "edit_resource", "edit_script", "edit_shader",
	"lint_gdscript", "remove_autoload", "save_scene", "set_audio_bus", "set_input_action", "set_material_3d",
	"set_project_setting", "set_theme_sound",
]

const ANYTHING := [
	"build_csharp", "cross_scene_set_property", "deploy_to_android", "execute_editor_script",
	"execute_game_script", "export_patch_pck", "play_scene",
	"repair_references", "repro_finish", "repro_record", "repro_replay", "run_gut_tests", "run_smoke_test",
	"run_headless_scene", "run_headless_script", "save_all", "stop_scene",
]

## Tools with another effect that also edit the open scene.
const EDIT_SCENE_TOO := ["cross_scene_set_property", "execute_editor_script", "set_material_3d", "set_theme_sound"]
## While these run, a save by the editor is theirs.
const SAVE_IN_EDITOR := ["execute_editor_script", "play_scene", "repro_finish", "repro_record", "repro_replay", "run_test_scenario", "save_all", "save_scene"]
## These let another process work: what changes meanwhile may be anybody's.
const IN_ANOTHER_PROCESS := ["build_csharp", "deploy_to_android", "execute_game_script", "play_scene", "repro_finish",
	"repro_record", "repro_replay", "run_gut_tests", "run_headless_scene", "run_headless_script", "run_test_scenario", "stop_scene", "validate_script"]
## Parameters that name a file to write.
const OUTPUTS := ["save_path", "output_path", "output_dir", "save_dir"]
## These put a new resource in the place of the one that is in use.
const REPLACE_RESOURCE := ["create_resource", "create_theme", "set_material_3d"]
## With this parameter they throw away unsaved edits of the file that is open. open_scene
## with discard_unsaved is not here: once the scene is in front, it does what
## reload_scene_from_path does, with the copies for that.
const DISCARDS := {"close_script": "discard_unsaved", "reload_open_scripts": "discard_unsaved", "reload_scene_from_path": "discard_unsaved", "create_scene": "force", "create_script": "force", "edit_script": "force",
	"create_shader": "force", "edit_shader": "force"}
## These save resources themselves, or run code that may. Godot takes in every saved resource
## at once, so they wait for its look at the files, see files_settled().
const SAVE_RESOURCES := ["add_audio_bus", "add_audio_bus_effect", "create_resource", "create_scene", "create_theme",
	"cross_scene_set_property", "edit_resource", "execute_editor_script", "set_audio_bus", "set_material_3d", "set_theme_sound"]
const SETTINGS_TOOLS := ["add_autoload", "remove_autoload", "set_input_action", "set_project_setting"]
const AUDIO_TOOLS := ["add_audio_bus", "add_audio_bus_effect", "set_audio_bus"]


static func is_listed(command: String) -> bool:
	return command in READS or command in SCENES or command in WRITES or command in ANYTHING


static func of(command: String, params: Dictionary) -> String:
	if command == "run_test_scenario" and not str(params.get("scene_path", "")).is_empty():
		return ANY  # starts the game, and Godot may save before that
	if command == "validate_script" and str(params.get("path", "")).to_lower().ends_with(".cs"):
		return ANY  # builds the C# project
	if command in READS:
		# Pictures and the like can be saved into the project.
		return FILES if params.keys().any(func(key: String) -> bool: return key in OUTPUTS and not str(params[key]).is_empty()) else READ
	if command in SCENES:
		return SCENE
	if command == "lint_gdscript" and params.get("apply_fixes", false) in [null, false, "", "false"]:
		return READ
	# The first C# script also makes the project's .csproj and .sln.
	if command == "repair_references" and not params.has("undo") and params.get("apply", false) in [null, false, "", "false"]:
		return READ
	if command == "cross_scene_set_property":  # without force=true it only tells what it would do
		var dry: Variant = params.get("dry_run")
		if (params.get("force", false) if dry == null else not dry in [false, "", "false"]) in ([null, false, "", "false"] if dry == null else [true]):
			return READ
	if command in WRITES and not str(params.get("path", "")).to_lower().ends_with(".cs"):
		return FILES
	return ANY


## The parameters that name a file which the command writes, not one that it reads.
static func written_by(command: String) -> Array:
	if command in WRITES:
		return {
			"add_autoload": [], "set_material_3d": ["save_path"], "set_theme_sound": ["theme_path"],
		}.get(command, ["path"])
	return OUTPUTS


## The project settings that a command changed.
static func settings_of(command: String, params: Dictionary, result: Variant) -> Array:
	match command:
		"set_project_setting":
			return [str(params.get("key", ""))]
		"add_autoload", "remove_autoload":
			return ["autoload/" + str(params.get("name", ""))]
		"set_input_action":
			return ["input/" + str(params.get("action", ""))]
		"add_audio_bus", "add_audio_bus_effect", "set_audio_bus":
			return ["audio/buses/default_bus_layout"]
		"create_script":  # the first C# script
			return ["dotnet/project/assembly_name"] if str(params.get("path", "")).to_lower().ends_with(".cs") else []
		"repair_references":
			var out: Array = []
			for change: Variant in result.get("changes", []) if result is Dictionary else []:
				if change is Dictionary and change.get("file") == "res://project.godot":
					for line: String in str(change.get("diff", "")).split("\n"):
						if line.begins_with("+ ") and line.contains(" = "):
							out.append(line.trim_prefix("+ ").get_slice(" = ", 0))
			for one: Variant in result.get("restored", []) if result is Dictionary else []:
				if str(one).begins_with("project.godot: "):  # with undo
					out.append(str(one).trim_prefix("project.godot: "))
			return out
	return []


## What an answer says that the command wrote. Other paths in it can be files
## that it read or left out.
static func written_in(command: String, answer: Dictionary) -> Array:
	var result: Variant = answer.get("result")
	var out: Array = []
	if not result is Dictionary:
		return out
	if command == "cross_scene_set_property":
		for scene: Variant in result.get("scenes_affected", []):
			if scene is Dictionary and scene.get("mode") == "offline_saved":
				out.append(str(scene.get("scene", "")))
	elif command == "create_script":
		for path: Variant in result.get("csharp_project_created", []):
			out.append(str(path))
	elif command == "repair_references" and result.has("restored"):
		for path: Variant in result["restored"]:
			out.append(str(path) if str(path).begins_with("res://") else "res://project.godot")
	elif command == "repair_references" and result.get("applied") == true:
		for change: Variant in result.get("changes", []):
			if change is Dictionary and change.has("file"):
				out.append(str(change["file"]))
	return out
