@tool
extends "res://addons/godot_mcp/commands/base_command.gd"

const MainLoopCheck := preload("res://addons/godot_mcp/utils/main_loop_check.gd")
const NodeUtils := preload("res://addons/godot_mcp/utils/node_utils.gd")
const PropertyParser := preload("res://addons/godot_mcp/utils/property_parser.gd")
const EditorCommandsScript := preload("res://addons/godot_mcp/commands/editor_commands.gd")
const ResourceCommands := preload("res://addons/godot_mcp/commands/resource_commands.gd")
const EditedResources := preload("res://addons/godot_mcp/utils/edited_resources.gd")
const SceneInFront := preload("res://addons/godot_mcp/utils/scene_in_front.gd")
const SceneTabs := preload("res://addons/godot_mcp/utils/scene_tabs.gd")
const ToolEffects := preload("res://addons/godot_mcp/utils/tool_effects.gd")

## How long open_scene waits for the editor to show the scene.
const OPEN_SCENE_WAIT_SEC := 5
## How long reload_scene_from_path waits for the import of what the scene uses.
const IMPORT_WAIT_SEC := 15
## These save every open scene that has changes, or all of them.
const START_A_GAME := ["play_scene", "repro_record", "run_test_scenario"]
## The client waits for 45 seconds at most.
const FOLLOW_MSEC := 15000

## Counts the scenes asked for. Commands run side by side, so an open_scene that
## is still waiting must not take the editor back from a newer one.
var _open_requests := 0
var _taking_until := 0  # one scene after the other is loaded again. A time: a script error must not block it for ever


func get_commands() -> Dictionary:
	return {
		"get_scene_tree": _get_scene_tree,
		"get_scene_file_content": _get_scene_file_content,
		"create_scene": _create_scene,
		"open_scene": _open_scene,
		"delete_scene": _delete_scene,
		"add_scene_instance": _add_scene_instance,
		"play_scene": _play_scene,
		"stop_scene": _stop_scene,
		"save_scene": _save_scene,
		"get_scene_exports": _get_scene_exports,
		"reload_scene_from_path": _reload_scene_from_path,
	}


func _ready() -> void:
	if editor_plugin == null:
		return
	# After reload_plugin what was noted still holds. While somebody else had the
	# plugin switched off, the scenes may have been saved without it.
	if not _plugin_reloads:
		_scene_files.clear()
		_noted_scenes = false
		ResourceFiles.forget_all()
	editor_plugin.connect("scene_changed", func(_root: Node) -> void:
		note_open_scenes()
		keep_unsaved_mark.call_deferred())
	editor_plugin.connect("scene_closed", func(path: String) -> void: _scene_files.erase(normalize_project_path(path)))
	editor_plugin.connect("scene_saved", _on_scene_saved)
	var files := EditorInterface.get_resource_filesystem()
	files.filesystem_changed.connect(_on_files_changed)
	files.resources_reimported.connect(_on_files_imported)
	# Godot has read these again. Before anything else happens to them:
	files.resources_reload.connect(func(_paths: PackedStringArray) -> void: _look_at_files.call_deferred())
	# With a scene Godot writes the resources after this signal.
	editor_plugin.connect("scene_saved", func(_path: String) -> void: _look_at_files.call_deferred())
	editor_plugin.connect("resource_saved", func(_resource: Resource) -> void: _look_at_files.call_deferred())


## Not files_changed() itself, and no lambda: only the connection to a function of
## this node goes with it when the plugin is switched off.
func _on_files_changed() -> void:
	ResourceFiles.files_changed()


func _on_files_imported(_paths: PackedStringArray) -> void:
	ResourceFiles.files_changed()


## Not look() itself with call_deferred(): Godot also makes such calls when it
## closes, after the editor is gone, and that is a crash. This one goes with its node.
func _look_at_files() -> void:
	if is_inside_tree():
		ResourceFiles.look(false)


## Godot also announces a save that failed. Then the file is as it was before,
## and what another program did to it is still not in the editor.
func _on_scene_saved(scene_path: String) -> void:
	var path := normalize_project_path(scene_path)
	if _scene_files.has(path) and Time.get_unix_time_from_system() - FileAccess.get_modified_time(path) > 5.0:
		var file := FileAccess.open(path, FileAccess.READ_WRITE)
		if file == null:
			return
		file.close()
	_note_scene_file(path)
	_note_saved(path)


func _process(_delta: float) -> void:
	if editor_plugin != null:
		note_open_scenes()
		keep_unsaved_mark()
		ResourceFiles.look_on()


func _get_scene_tree(params: Dictionary) -> Dictionary:
	var root := get_edited_root()
	if root == null:
		return error_no_scene()

	var max_depth: int = optional_int(params, "max_depth", -1)
	var tree := NodeUtils.get_node_tree(root, root, max_depth)
	return success({"scene_path": root.scene_file_path, "tree": tree})


func _get_scene_file_content(params: Dictionary) -> Dictionary:
	var result := require_string(params, "path")
	if result[1] != null:
		return result[1]
	var path: String = result[0]

	if not FileAccess.file_exists(path):
		return error_not_found("Scene file '%s'" % path)

	var read := read_text_checked(path, "a text scene (.tscn)")
	if read.has("error"):
		read["error"]["data"] = {"suggestion": "Open it with open_scene and use get_scene_tree and get_node_properties, or save it as .tscn."}
		return read
	var content: String = read["text"]
	return success({"path": path, "content": content, "size": content.length()})


func _create_scene(params: Dictionary) -> Dictionary:
	var result := require_string(params, "path")
	if result[1] != null:
		return result[1]
	var path: String = result[0]

	var force: bool = optional_bool(params, "force", false)
	# Open the new scene in the editor (default), so that node tools such as
	# add_node work on it right away without a separate open_scene.
	var open_after: bool = optional_bool(params, "open", true)
	# An open scene is only overwritten with force=true; the editor tab is then
	# reloaded from the new file below, discarding its unsaved edits. Without
	# force the guard keeps refusing, as before.
	var was_open := is_scene_path_open(path)
	if not force:
		var guard := guard_offline_scene_save(path)
		if not guard.is_empty():
			guard["error"]["data"]["suggestion"] = "Choose another path. Or pass force=true: the open scene is then replaced by the new one, and changes in it that are not saved are lost."
			return guard

	var root_type: String = optional_string(params, "root_type", "Node2D")
	var root_name: String = optional_string(params, "root_name", "")

	# Validate root type exists
	if not ClassDB.class_exists(root_type):
		return error_invalid_params("Unknown node type: %s" % root_type)
	# class_exists() is true for Resources and abstract classes too. Assigning
	# either into a typed Node local raises — which aborts the handler and
	# leaves the caller with no response at all.
	if not ClassDB.is_parent_class(root_type, "Node"):
		return error_invalid_params("'%s' is not a Node type, so it cannot be a scene root" % root_type)
	if not ClassDB.can_instantiate(root_type):
		return error_invalid_params("'%s' is abstract and cannot be instantiated" % root_type)

	if not force and FileAccess.file_exists(path):
		return error_conflict(
			"Scene '%s' already exists" % path,
			{"path": path, "suggestion": "Pass force=true to overwrite it, or choose another path."}
		)

	if was_open and not SceneTabs.can_reload(normalize_project_path(path)):
		return error_conflict("Nothing was created. %s." % SceneTabs.WHY, {"suggestion": SceneTabs.HOW})

	# Create the scene
	var root: Node = ClassDB.instantiate(root_type)
	if root == null:
		return error_internal("Could not instantiate '%s'" % root_type)
	if root_name.is_empty():
		root_name = path.get_file().get_basename()
	root.name = root_name
	root_name = str(root.name)  # Godot replaces characters such as /

	var scene := PackedScene.new()
	var err := scene.pack(root)
	root.queue_free()

	if err != OK:
		return error_internal("Failed to pack scene: %s" % error_string(err))

	var not_saved := save_resource_checked(scene, path)
	if not not_saved.is_empty():
		return not_saved

	# Refresh filesystem
	EditorInterface.get_resource_filesystem().scan()

	var payload := {"path": path, "root_type": root_type, "root_name": root_name}
	if was_open:
		# The editor still holds the old tree for this path; saving it later
		# would write the old scene back over the new file. Reload the tab
		# from disk so the editor shows (and saves) the new scene.
		# Replace the cached PackedScene first, so the reload cannot pick up
		# the old tree from the resource cache.
		ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_REPLACE)
		var not_reloaded := await SceneTabs.reload(normalize_project_path(path), editor_plugin)
		payload["reloaded_open_scene"] = not_reloaded.is_empty()
		payload["note"] = "The scene was open in the editor; its tab was reloaded from the new file and any unsaved edits in it were discarded." if payload["reloaded_open_scene"] \
			else "The file is written, but the editor still has the scene from before. %s. Call reload_scene_from_path with discard_unsaved=true; it says what to do." % not_reloaded
	if open_after and is_scene_resource_path(path):
		# Opening shows the scene's tab (an already-open one is switched to).
		await leave_message_queue_flush()
		_open_requests += 1
		EditorInterface.open_scene_from_path(path)
		if not is_active_scene_path(path):
			payload["open_note"] = "The scene was created but the editor did not switch to it; call open_scene before editing it."
	payload["opened"] = is_active_scene_path(path)
	return success(payload)


func _open_scene(params: Dictionary) -> Dictionary:
	var result := require_string(params, "path")
	if result[1] != null:
		return result[1]
	var path: String = result[0]

	if not FileAccess.file_exists(path):
		return error_not_found("Scene file '%s'" % path)

	# The scene tabs know res:// paths only.
	var target := path
	if path.begins_with("uid://"):
		var uid := ResourceUID.text_to_id(path)
		if uid != ResourceUID.INVALID_ID and ResourceUID.has_id(uid):
			target = ResourceUID.get_id_path(uid)
	target = normalize_project_path(target)
	var scripts := guard_scene_scripts(target, "The scene was not opened.", target in get_open_scene_paths() and not is_scene_changed_outside(target, true))
	if scripts.has("error"):
		return scripts

	# open_scene_from_path() returns nothing: when a file is missing or damaged
	# the editor shows a dialog, or nothing at all, and stays on another scene.
	# Reporting success then sends the next edits into that scene.
	await leave_message_queue_flush()
	_open_requests += 1
	var request := _open_requests
	var earlier_dialogs := _blocking_dialogs()
	var was_open := target in get_open_scene_paths()
	EditorInterface.open_scene_from_path(target)
	var deadline := Time.get_ticks_msec() + OPEN_SCENE_WAIT_SEC * 1000
	var dialogs: Array[Dictionary] = []
	var asked_again := false
	while not _editor_shows(target):
		# Looked at all the time: auto-dismiss may close a dialog meanwhile.
		for dialog: Dictionary in _blocking_dialogs():
			dialog["already_open"] = dialog in earlier_dialogs
			if dialog not in dialogs:
				dialogs.append(dialog)
		if Time.get_ticks_msec() >= deadline:
			return _scene_not_opened(path, dialogs)
		await get_tree().create_timer(0.1).timeout
		# The editor ignores the call without a word while it is still changing
		# to another scene (seen on 4.4).
		if dialogs.is_empty() and not asked_again and request == _open_requests and not _editor_shows(target):
			asked_again = true
			EditorInterface.open_scene_from_path(target)
	note_open_scenes()  # not only with the next frame: the caller can write the file as soon as it has the answer
	var out := {"path": path, "opened": true}.merged(scripts)
	if not was_open:
		return success(out)
	# Godot only shows its tab then, with the scene as it was read before.
	if optional_bool(params, "discard_unsaved", false):
		if is_scene_changed_outside(target, true) or await _scene_has_unsaved_edits(target) != false:
			var again := await _load_with_copies(target, true)
			if again.has("error"):
				return again
			out.merge(again["result"])
		return success(out)
	var why := await _take_over(target, true)
	if why == TAKEN:
		out["reloaded"] = true
		out["scenes_taken_over"] = _taken_text([target])
	elif not why.is_empty():
		out["scene_changed_outside"] = why
	return success(out)


# ── Scenes whose file another program changed ────────────────────────────────

const TAKEN := "taken"


func _taken_text(paths: Array) -> String:
	return "Another program had changed %s. The editor took that over before this tool did its work." % ", ".join(paths)


## The router calls this before a tool that works in open scenes, and adds what it
## returns to the answer. Without it the tool would work in an older scene than the
## file, and the next save could only choose between the two.
func follow_files(command: String, params: Dictionary) -> Dictionary:
	var root := get_edited_root()
	var front := normalize_project_path(root.scene_file_path) if root != null and not root.scene_file_path.is_empty() else ""
	if SceneInFront.reads(command, params):
		return {} if not is_scene_changed_outside(front) else {
			"scene_changed_outside": "Another program changed %s, and this is still the older scene in the editor. open_scene with that path loads it again, or says why it cannot." % front}
	var paths: Array = []
	var starts := command in START_A_GAME and not (command == "run_test_scenario" and str(params.get("scene_path", "")).is_empty())
	if command == "save_all" and optional_bool(params, "scenes", true) and not optional_bool(params, "discard_outside_changes", false):
		starts = true  # it saves all of them, too, before Godot 4.5 also those without changes
	if starts:
		paths = get_open_scene_paths()
	elif command == "cross_scene_set_property":
		# Only when it looks at that scene, too.
		var wanted := normalize_project_path(optional_string(params, "path_filter", "res://")).to_lower()
		var below := front.substr(wanted.trim_suffix("/").length() + 1) if front.to_lower().begins_with(wanted.trim_suffix("/") + "/") else ""
		var left_out := optional_bool(params, "exclude_addons", true) and "addons" in below.get_base_dir().split("/")
		if ToolEffects.of(command, params) != ToolEffects.READ and (front.to_lower() == wanted or (not below.is_empty() and not left_out)):
			paths = [front]
	elif SceneInFront.writes(command, params) and not optional_bool(params, "discard_outside_changes", false):
		paths = [front]
	var saved := _saved_by_code(command, params)
	if not saved.is_empty():
		await leave_message_queue_flush()
		paths = _saved_by_code(command, params)
	var out := {}
	var taken: Array = []
	var older: PackedStringArray = []
	var give_up := Time.get_ticks_msec() + FOLLOW_MSEC
	for path: String in paths:
		if Time.get_ticks_msec() > give_up:
			break  # each one can wait for an import, and so does the caller
		var why := await _take_over(path, starts or command == "save_scene" or not saved.is_empty())
		if why == TAKEN:
			taken.append(path)
		elif not why.is_empty() and not saved.is_empty():
			older.append(why)
		elif not why.is_empty() and not starts and command != "save_scene":  # those refuse, and say it themselves
			# Nothing is lost by waiting now. After this change, only one of the two could stay.
			if _cannot_load.has(path) and command != "execute_editor_script":
				return error_conflict("Nothing was changed. " + why, {
					"suggestion": "Correct the file or what it uses, then repeat the call. To go on with the older scene and lose what the other program changed, call save_scene with discard_outside_changes=true first."})
			out["scene_changed_outside"] = why
	if not taken.is_empty():
		out["scenes_taken_over"] = _taken_text(taken)
	var refused := refuse_code(command, params, older)
	return out if refused.is_empty() else refused


## The scenes that the code of execute_editor_script can write when it saves: every open one. It
## can bring another one to the front first, and Godot saves the scene of an open built-in script
## along. That costs little: a call is only refused when one of them was changed outside and has
## changes in the editor as well.
func _saved_by_code(command: String, params: Dictionary) -> Array:
	if command != "execute_editor_script":
		return []
	# Also when Godot is told not to save before a game starts: the code can change that setting.
	return [] if SceneInFront.saves(str(params.get("code", ""))).is_empty() else get_open_scene_paths()


## {} or the error, when that would write over what another program changed. The router asks
## once more right before the code runs. older: what is known about these scenes.
func refuse_code(command: String, params: Dictionary, older: PackedStringArray = []) -> Dictionary:
	var paths := _saved_by_code(command, params)
	var changed := scenes_changed_outside(paths) if not paths.is_empty() else ([] as Array[String])
	if changed.is_empty():
		return {}
	var names := PackedStringArray(SceneInFront.saves(str(params["code"])))
	return error_conflict(("The script was not run: it has %s in it, and that can write over what another program changed in %s. %s" % [
			" and ".join(names), ", ".join(changed), " ".join(older)]).strip_edges(), {
		"changed_outside": changed,
		"suggestion": "%s Then repeat the call. To save the scene in front as a new file, use the tool save_scene with path. If the script saves nothing, leave %s out of it, also out of its comments." % [ways_for_changed_scenes(changed), " and ".join(names)],
	})


## Loads an open scene again when another program changed its file and nothing in
## the editor is lost by that. "" when the file is not another one, TAKEN, or why
## the editor still has the older scene, and what to do.
func _take_over(path: String, sure: bool = false) -> String:
	while Time.get_ticks_msec() < _taking_until and is_inside_tree():
		await get_tree().process_frame
	if not is_inside_tree() or not is_scene_changed_outside(path, sure):
		return ""
	var content := _scene_file_hash_now(path)
	var earlier: Array = _scenes_not_taken.get(path, [])
	# Loading a large one takes a while, and every tool would try it. But who corrects a
	# script or a shader of it repeats the call at once.
	if not sure and not earlier.is_empty() and Time.get_ticks_msec() < earlier[1] and earlier[0] == content \
			and (earlier[3] as Dictionary).keys().all(func(file: String) -> bool: return _is_as_stamped(file, earlier[3][file])):
		return earlier[2]
	# From before it is loaded: what is corrected meanwhile was not looked at.
	var used := _texts_used_by(path)
	_cannot_load.erase(path)
	var start := Time.get_ticks_msec()
	_taking_until = start + (IMPORT_WAIT_SEC + 15) * 1000
	var unsaved: Variant = await _scene_has_unsaved_edits(path, false)
	if unsaved == null:
		unsaved = await _scene_has_unsaved_edits(path)
	var why := "Another program changed %s, and this is still the older scene in the editor" % path
	if unsaved == false:
		var answer := await _load_with_copies(path, false)
		if answer.has("error"):
			var message: String = answer["error"]["message"]
			why += ". %s %s" % [message, answer["error"].get("data", {}).get("suggestion", "")]
			if not message.contains(SceneTabs.WHY) and not message.contains(SceneTabs.BUSY):
				_cannot_load[path] = true
			_scenes_not_taken[path] = [content, Time.get_ticks_msec() + clampi(20 * (Time.get_ticks_msec() - start), 2000, 30000), why, used]
		else:
			why = TAKEN if answer["result"].get("reloaded") == true else ""
			_scenes_not_taken.erase(path)
	else:
		why += ": %s. open_scene with discard_unsaved=true takes the file and loses them; save_scene with discard_outside_changes=true keeps them and loses the change in the file." % (
			"it has changes that are not saved, and they can be the user's" if unsaved == true else "this Godot cannot tell whether it has changes that are not saved")
	_taking_until = 0
	return why


## The scripts, shaders, scenes and resource files that can be why a scene does not load, with
## their stamps. Also all those that are missing, at any depth, and what is not imported yet.
func _texts_used_by(path: String) -> Dictionary:
	var missing: Array = []
	var files := ScriptRefresh.closure([path], missing)
	var out := {}
	for one: String in missing:
		out[one] = []
	for one: String in files + missing:
		if one != path and one.get_extension().to_lower() in ["gd", "tres", "tscn", "scn"] or is_shader_resource_path(one):
			out[one] = []
		elif one != path:
			out[one + ".import"] = []  # a picture or a sound: it can be loaded after that is there
		if is_shader_resource_path(one) and FileAccess.file_exists(one):
			for included: String in included_by(FileAccess.get_file_as_string(one), one):
				out[included] = []
	for script: GDScript in ScriptRefresh.scripts_in(files):
		out[script.resource_path] = []  # with what they extend
	for one: String in out:
		out[one] = _stamp_of(one)
	return out


## reload_scene_from_path, for the other tools: the checkpoints get the same copies
## before it, and know the same afterwards.
func _load_with_copies(path: String, discard: bool) -> Dictionary:
	var params := {"path": path, "discard_unsaved": discard}
	var checkpoints := _checkpoints()
	var ticket: Dictionary = await checkpoints.before("reload_scene_from_path", params) if checkpoints != null else {}
	if ticket.has("error"):
		return ticket
	var result := await _load_again(path, discard)
	if checkpoints != null:
		await checkpoints.after(ticket, result)
	return result


func _checkpoints() -> Node:
	return get_parent().get("checkpoints") if get_parent() != null else null


## Unlike is_active_scene_path(), which guards writes, this tells letter case
## apart: Level.tscn and level.tscn are two files on Linux.
func _editor_shows(path: String) -> bool:
	var root := get_edited_root()
	return root != null and normalize_project_path(root.scene_file_path) == path


func _scene_not_opened(path: String, dialogs: Array[Dictionary]) -> Dictionary:
	var root := get_edited_root()
	var current := "" if root == null else root.scene_file_path
	var active := "'%s' is the active scene" % current
	if root == null:
		active = "no scene is active"
	elif current.is_empty():
		active = "a new scene that has not been saved is active"
	var message := "The editor did not open '%s' within %d seconds; %s." % [path, OPEN_SCENE_WAIT_SEC, active]
	var suggestion := "Check that the file is a scene and see get_editor_errors. Do not edit nodes before open_scene succeeds: the changes would go into the active scene."
	for dialog in dialogs:
		var words := "%s: %s" % [dialog["title"], dialog["text"]]
		message += " %s: \"%s\"." % ["A dialog was open already" if dialog["already_open"] else "The editor showed a dialog", words.trim_prefix(": ").trim_suffix(": ")]
		if not dialog["already_open"] and dialog["class"] == "DependencyErrorDialog":
			var waiting: Array[String] = []  # there, but Godot has not imported them yet
			var gone := false
			for dependency in ResourceLoader.get_dependencies(path):
				var file := KeptReferences.target_of(dependency)
				if not FileAccess.file_exists(file):
					gone = true
				elif not ResourceLoader.exists(file):
					waiting.append(file)
			suggestion = "" if waiting.is_empty() else "Godot has not imported %s yet: call wait_for_import (without that tool: reload_project), then repeat the call. " % ", ".join(waiting)
			if gone or waiting.is_empty():
				suggestion += "A file that the scene uses is missing: find_broken_references with this path names it. "
			suggestion += "Do not edit nodes before open_scene succeeds: the changes would go into the active scene."
	return error_conflict(message, {"path": path, "current_scene": current, "dialogs": dialogs, "suggestion": suggestion})


## The modal dialogs on screen: {class, title, text}.
func _blocking_dialogs() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for node: Node in get_tree().root.find_children("*", "AcceptDialog", true, false):
		var dialog := node as AcceptDialog
		if dialog.visible and dialog.exclusive:
			out.append({"class": dialog.get_class(), "title": dialog.title, "text": dialog.dialog_text.strip_edges().left(300)})
	return out


func _delete_scene(params: Dictionary) -> Dictionary:
	var result := require_string(params, "path")
	if result[1] != null:
		return result[1]
	var path: String = result[0]

	if not FileAccess.file_exists(path):
		return error_not_found("Scene file '%s'" % path)

	# The tool is delete_scene, but nothing checked that the target was one —
	# a mistyped path would permanently delete a script, an image, or
	# project.godot, with no undo.
	if not is_scene_resource_path(path):
		return error_invalid_params(
			"'%s' is not a scene file (.tscn or .scn). delete_scene will not delete other files." % path
		)

	var was_open := is_scene_path_open(path)
	if was_open:
		var refused := await _close_saved_scene(normalize_project_path(path))
		if not refused.is_empty():
			return refused

	var err := DirAccess.remove_absolute(path)
	if err != OK:
		return error_internal("Failed to delete scene: %s%s" % [error_string(err), ". Its tab was closed" if was_open else ""])

	# Also remove .import file if exists
	var import_path := path + ".import"
	if FileAccess.file_exists(import_path):
		DirAccess.remove_absolute(import_path)

	EditorInterface.get_resource_filesystem().scan()
	var out := {"path": path, "deleted": true}
	if was_open:
		var front := get_edited_root()
		out["closed_tab"] = true
		out["scene_in_front_now"] = front.scene_file_path if front != null else ""
	return success(out)


## Closes the tab of the scene in front when nothing would be lost with it. {} or the
## error to answer with. Godot itself asks nobody here.
func _close_saved_scene(path: String) -> Dictionary:
	var message := "Nothing was deleted: '%s' is open in the editor" % path
	if not EditorInterface.has_method("close_scene"):  # before Godot 4.5
		return error_conflict(message + ".", {"suggestion": "Ask the user to close the tab of this scene (this Godot has no call for it), then repeat the call."})
	if not _editor_shows(path):
		return error_conflict(message + ", but not in front.", {"suggestion": "Call open_scene with this path, then repeat the call: the tab in front is closed when all in it is saved."})
	await leave_message_queue_flush()
	var unsaved: Variant = await _scene_has_unsaved_edits(path)
	if unsaved == null:
		return error_conflict(message + ", and this Godot cannot tell whether it has unsaved changes.", {"suggestion": "Ask the user to close the tab of this scene, then repeat the call."})
	# What is only in memory can go with the last scene that uses it.
	var edited := EditedResources.new()
	var files := _resource_files_in_memory(path).keys().filter(edited.is_unsaved)
	if unsaved or not files.is_empty():
		return error_conflict("%s with changes that are not saved%s." % [message, " (%s)" % ", ".join(files) if not files.is_empty() else ""], {
			"suggestion": "They may be the user's. When they may go as well, call save_scene, then repeat the call.",
		})
	if not _editor_shows(path):
		return error_conflict("Nothing was deleted: another scene came to the front.", {"suggestion": "Call open_scene with this path, then repeat the call."})
	EditorInterface.call("close_scene")
	await get_tree().process_frame
	if is_scene_path_open(path):
		return error_conflict(message + ", and Godot did not close it.", {"suggestion": "Ask the user to close the tab of this scene, then repeat the call."})
	return {}


func _add_scene_instance(params: Dictionary) -> Dictionary:
	var result := require_string(params, "scene_path")
	if result[1] != null:
		return result[1]
	var scene_path: String = result[0]

	var parent_path: String = optional_string(params, "parent_path", ".")
	var instance_name: String = optional_string(params, "name", "")

	var root := get_edited_root()
	if root == null:
		return error_no_scene()

	if not FileAccess.file_exists(scene_path):
		return error_not_found("Scene file '%s'" % scene_path)

	var parent := find_node_by_path(parent_path)
	if parent == null:
		return error_not_found("Parent node '%s'" % parent_path, "Use get_scene_tree to see available nodes")
	var blocked := guard_saved_with_scene(parent)
	if not blocked.is_empty():
		return blocked

	# load() happily returns whatever the file actually is; assigning a Script
	# or a Texture into a typed PackedScene local raises rather than erroring.
	var loaded: Variant = load(scene_path)
	if loaded == null:
		return error_internal("Failed to load scene: %s" % scene_path)
	if not loaded is PackedScene:
		return error_invalid_params(
			"'%s' is a %s, not a PackedScene" % [scene_path, loaded.get_class() if loaded is Object else type_string(typeof(loaded))]
		)
	var packed: PackedScene = loaded
	# The editor cannot save a scene that contains itself.
	if not root.scene_file_path.is_empty() and _contains_scene(packed, normalize_project_path(root.scene_file_path), {}):
		return error_invalid_params("'%s' is the open scene '%s', or contains it. A scene cannot contain itself. Nothing was changed." % [scene_path, root.scene_file_path])

	# GEN_EDIT_STATE_INSTANCE is what the editor's own "Instantiate Child Scene"
	# uses: it records the sub-scene's base state so pack() saves only real
	# overrides. With the default (DISABLED) the instance node is saved with a
	# redundant type= and script = override pinned to the current script.
	var instance := packed.instantiate(PackedScene.GEN_EDIT_STATE_INSTANCE)
	if not instance_name.is_empty():
		instance.name = instance_name

	var undo_redo := get_undo_redo()
	undo_redo.create_action("MCP: Add scene instance")
	undo_redo.add_do_method(parent, "add_child", instance, true)
	undo_redo.add_do_method(instance, "set_owner", root)
	undo_redo.add_do_reference(instance)
	undo_redo.add_undo_method(parent, "remove_child", instance)
	undo_redo.commit_action()

	# Only the instance root is owned by the edited scene. Its children keep the
	# owner instantiate() gave them (the instance root); re-owning them would
	# save them as local duplicates of the sub-scene's nodes.

	return success({
		"node_path": str(root.get_path_to(instance)),
		"scene_path": scene_path,
		"name": instance.name,
	})


## Is `packed` the scene at `path`, or does it contain it: as an instance, as an
## instance of an instance, or as the scene it inherits from?
func _contains_scene(packed: PackedScene, path: String, seen: Dictionary) -> bool:
	if packed.resource_path in seen:
		return false
	seen[packed.resource_path] = true
	if normalize_project_path(packed.resource_path) == path:
		return true
	var state := packed.get_state()
	for i in state.get_node_count():
		var inner := state.get_node_instance(i)
		if inner != null and _contains_scene(inner, path, seen):
			return true
		if normalize_project_path(state.get_node_instance_placeholder(i)) == path:
			return true
	return false


func _play_scene(params: Dictionary) -> Dictionary:
	# Starting a game may save first, which shows a progress dialog; that must
	# not happen inside the message-queue flush this handler starts in.
	if not await leave_message_queue_flush():
		return error_files_unsettled()
	var mode: String = optional_string(params, "mode", "main")  # "main", "current", or path

	# Validate first: a bad request must not touch the running game's
	# pending input.
	if mode != "main" and mode != "current":
		if not FileAccess.file_exists(mode):
			return error_not_found("Scene file '%s'" % mode)
		var ext := mode.get_extension().to_lower()
		if ext != "tscn" and ext != "scn":
			return error_invalid_params("'%s' is not a scene file (.tscn/.scn)" % mode)
		# The game would start, find no scene and quit at once.
		if not ResourceLoader.load(mode) is PackedScene:
			return error(-32000, "The scene '%s' cannot be loaded, so it was not started" % mode, {"suggestion": "See get_editor_errors and find_broken_references with this path."})

	var problem := MainLoopCheck.play_problem(self)
	if not problem.is_empty():
		return error(-32000, problem)

	var blocked := guard_save_before_play()
	if not blocked.is_empty():
		return blocked

	# Playing while a game runs restarts it synchronously, so the plugin never
	# sees a stop. End the old session here: invalidate waiting writers and
	# remove the input/requests it left unread.
	if EditorInterface.is_playing_scene():
		bump_play_session()
		_cleanup_input_files()
		_cleanup_inspector_files()

	# Starting a game can save scenes and scripts first ("save before
	# running"); protect buffers against a failed implicit save.
	protect_script_buffers_before_save()
	match mode:
		"main":
			EditorInterface.play_main_scene()
		"current":
			EditorInterface.play_current_scene()
		_:
			# Treat as scene path
			if not FileAccess.file_exists(mode):
				return error_not_found("Scene file '%s'" % mode)
			EditorInterface.play_custom_scene(mode)

	# Report what actually happened: a scene that fails to launch leaves
	# nothing playing.
	var playing := EditorInterface.is_playing_scene()
	if not playing:
		return error(-32000, "The scene did not start", {"mode": mode, "suggestion": "Check the Output panel for the reason (e.g. no main scene set, or a script error)."})
	var payload := {"playing": true, "mode": mode}
	if mode == "current":
		payload["scene"] = normalize_project_path(EditorInterface.get_playing_scene())
	return success(payload)


func _stop_scene(_params: Dictionary) -> Dictionary:
	if not EditorInterface.is_playing_scene():
		return success({"stopped": false, "message": "No scene is currently playing"})

	# Invalidate waiting writers now: a play_scene queued right behind this
	# call would otherwise start a new game before the plugin's next frame
	# notices the stop, and they would publish into it.
	bump_play_session()
	EditorInterface.stop_playing_scene()

	# Clean up temp files
	_cleanup_screenshot_files()
	_cleanup_input_files()
	_cleanup_inspector_files()

	return success({"stopped": true})


func _save_scene(params: Dictionary) -> Dictionary:
	# Saving shows a progress dialog; leave the message-queue flush first (see
	# leave_message_queue_flush). Done before any check so the state checked
	# is the state saved.
	var meant := get_edited_root()
	if not await leave_message_queue_flush():
		return error_files_unsettled()
	var root := get_edited_root()
	if root == null:
		return error_no_scene()
	if root != meant:
		return error_conflict("Nothing was saved: another scene came to the front at this moment (%s)." % (root.scene_file_path if not root.scene_file_path.is_empty() else "one that was never saved"), {"suggestion": "Send save_scene on its own, after the answer to open_scene. To save another scene than this one, call open_scene for it first."})

	var path: String = optional_string(params, "path", "")
	if path.is_empty():
		path = root.scene_file_path

	if path.is_empty():
		return error_invalid_params("No save path specified and scene has no existing path")

	var normalized_path := normalize_project_path(path)
	if is_scene_path_open(normalized_path) and not is_active_scene_path(normalized_path):
		return error_conflict(
			"Refusing to save inactive open scene '%s' from the active editor scene" % normalized_path,
			{
				"path": normalized_path,
				"active_scene": normalize_project_path(root.scene_file_path),
				"open_scenes": get_open_scene_paths(),
				"suggestion": "Open the target scene tab before saving it, or close it before offline edits.",
			}
		)

	var existed := FileAccess.file_exists(normalized_path)
	if existed and not is_scene_resource_path(normalized_path):
		return error_invalid_params("'%s' is a file that is not a scene (.tscn or .scn). Nothing was saved." % normalized_path)
	var blocked := guard_writable(normalized_path)
	if blocked.is_empty():
		blocked = ensure_parent_dir(normalized_path)
	if not blocked.is_empty():
		return blocked

	var same_file := paths_match(normalize_project_path(root.scene_file_path), normalized_path)
	var written := scenes_with_open_scripts()
	if same_file:
		written.push_front(normalize_project_path(root.scene_file_path))
	var changed_outside := scenes_changed_outside(written)
	if not changed_outside.is_empty() and not optional_bool(params, "discard_outside_changes", false):
		return error_changed_outside(changed_outside)
	var front := normalize_project_path(root.scene_file_path) if not root.scene_file_path.is_empty() else ""
	var values := guard_shader_values(params, written + [front])
	if not values.is_empty():
		return values
	var files := guard_resource_files(params)
	if files.has("error"):
		return files

	# The editor reports OK also when it did not save: see _was_saved().
	var md5 := FileAccess.get_md5(normalized_path) if existed else ""
	var time := FileAccess.get_modified_time(normalized_path) if existed else 0
	var earlier_dialogs := _blocking_dialogs()
	var announced: Array[String] = []
	var on_saved := func(file_path: String) -> void: announced.append(normalize_project_path(file_path))
	editor_plugin.connect("scene_saved", on_saved)

	var replaced := false
	var save_method: String
	# Saving a scene also saves modified script buffers; protect them in case
	# that write fails (see protect_script_buffers_before_save).
	protect_script_buffers_before_save()
	var was_playing := EditorInterface.is_playing_scene()
	var file_before: Variant = _scene_files.get(normalized_path)
	if root.scene_file_path.is_empty() or not same_file:
		EditorInterface.save_scene_as(normalized_path)
		save_method = "EditorInterface.save_scene_as"
		replaced = existed
	else:
		EditorInterface.save_scene()
		save_method = "EditorInterface.save_scene"
	editor_plugin.disconnect("scene_saved", on_saved)
	ResourceFiles.note_saved()
	# If saving stopped a running game, end its session (see handle_implicit_stop).
	handle_implicit_stop(was_playing)
	var dialogs := _blocking_dialogs().filter(func(dialog: Dictionary) -> bool: return dialog not in earlier_dialogs)
	if not _was_saved(normalized_path, md5, time, normalized_path in announced and dialogs.is_empty()):
		var message := "The editor did not save '%s'; the changes are only in the editor." % normalized_path
		for dialog: Dictionary in dialogs:
			message += " It showed a dialog: \"%s\"." % ("%s: %s" % [dialog["title"], dialog["text"]]).trim_prefix(": ").trim_suffix(": ")
		if existed:
			_failed_scene_saves[normalized_path] = md5
			if file_before != null:
				_scene_files[normalized_path] = file_before
		return error(-32000, message, {"path": normalized_path, "dialogs": dialogs, "suggestion": "See get_editor_errors. A scene that contains itself cannot be saved, and neither can a file that another program holds open."})

	_failed_scene_saves.erase(normalized_path)
	shader_values_saved([front])
	var payload := {"path": normalized_path, "saved": true, "method": save_method}
	if replaced:
		payload["replaced"] = true
		payload["note"] = "Another scene was at this path; it was replaced."
	elif not changed_outside.is_empty():
		payload["note"] = "Changes that were made to these files outside the editor were written over: %s" % ", ".join(changed_outside)
	if files.has("note"):
		payload["note"] = " ".join(PackedStringArray([payload.get("note", ""), files["note"]])).strip_edges()
	return success(payload)


## Saving a scene that did not change leaves the same text, and file times count
## in seconds. So a file that looks untouched was saved only if it is that young,
## and the editor announced the save without a complaint.
func _was_saved(path: String, md5: String, time: int, announced: bool) -> bool:
	if not FileAccess.file_exists(path):
		return false
	if FileAccess.get_md5(path) != md5 or FileAccess.get_modified_time(path) != time:
		return true
	return announced and Time.get_unix_time_from_system() - time < 3.0


## Loads an open scene again from its file, after the file was changed outside
## the editor (by hand, by Git, by an AI's own file tools). Without it the
## editor and get_scene_tree keep the old tree. Godot's reload_scene_from_path()
## throws unsaved edits of that scene away without asking, so this refuses then
## unless discard_unsaved is true. Contributed by Vektor8298 (GitHub PR #45).
func _reload_scene_from_path(params: Dictionary) -> Dictionary:
	var result := require_string(params, "path")
	if result[1] != null:
		return result[1]
	var path := normalize_project_path(result[0])
	# Is it there at all, then is it a scene: as play_scene and open_scene do.
	if not FileAccess.file_exists(path):
		return error_not_found("Scene file '%s'" % path, "Check the path with search_files.")
	if not is_scene_resource_path(path):
		return error_invalid_params("'%s' is not a scene file (.tscn or .scn)." % path)
	# On a scene that is not open, Godot's call does nothing: it neither opens
	# nor shows it.
	if not path in get_open_scene_paths():
		var out := {
			"path": path,
			"reloaded": false,
			"note": "This scene is not open in the editor, so there is nothing to reload. open_scene loads it from the file.",
		}
		# Another spelling may be another file: this tool does not guess.
		for one: String in get_open_scene_paths():
			if paths_match(one, path):
				out["note"] = "A scene is open as '%s', in other letters. Nothing was reloaded: give that path if it is the same file." % one
		return success(out)
	return await _load_again(path, optional_bool(params, "discard_unsaved", false))


## The one place where a tab gets the scene from its file, for every tool. path is open.
func _load_again(path: String, discard: bool) -> Dictionary:
	var scripts := guard_scene_scripts(path, "'%s' was not loaded again; the editor keeps its tree." % path)
	if scripts.has("error"):
		return scripts
	var in_memory := _resource_files_in_memory(path)
	# A file that does not load would leave the tab empty, and the edits gone.
	var looked_at := _scene_file_hash(path)
	var packed := ResourceLoader.load(path, "PackedScene", ResourceLoader.CACHE_MODE_IGNORE) as PackedScene
	if packed == null or not packed.can_instantiate():
		return error(-32602, "'%s' cannot be loaded as a scene now (a broken text or a missing file it uses). Nothing was done: the editor keeps its tree." % path, {
			"suggestion": "Fix the file, then call this again. get_editor_errors names what is wrong.",
		})
	# What Godot cannot read (a picture that was just put there) would be empty in the
	# tree, and the next save would take it out of the file.
	var gone := _references_lost(path, packed, in_memory)
	if gone.any(func(file: String) -> bool: return FileAccess.file_exists(file)):
		packed = null
		await _import_and_wait(gone)
		packed = ResourceLoader.load(path, "PackedScene", ResourceLoader.CACHE_MODE_IGNORE) as PackedScene
		gone = _references_lost(path, packed, in_memory) if packed != null else gone
	if not gone.is_empty():
		return error_conflict("'%s' was not loaded again: %s. The editor keeps its tree." % [path, lost_references_text(gone)], {
			"path": path,
			"references": gone,
			"suggestion": lost_references_help(gone) + " Do not save the scene until then: that would write the editor's older tree over the file.",
		})
	# With discard_unsaved, nothing waits: what is edited meanwhile would not be in the checkpoint.
	var unsaved: Variant = await _scene_has_unsaved_edits(path, not discard)
	if unsaved != false and not discard:
		var known := unsaved != null
		return error_conflict(
			("'%s' has unsaved changes in the editor. Reloading it from the file throws them away without asking, so nothing was done." % path) if known
			else ("This Godot cannot tell whether '%s' has unsaved changes in the editor. Reloading it from the file would throw them away without asking, so nothing was done." % path),
			{
				"path": path,
				"unsaved_known": known,
				"suggestion": "These changes can be the user's. Save the scene first (%ssave_scene), or pass discard_unsaved=true to reload it anyway and lose them." % ("" if is_active_scene_path(path) else "open_scene \"%s\", then " % path) if scenes_changed_outside([path]).is_empty()
					else "The file was changed outside the editor, too, so only one of the two can stay. " + ways_for_changed_scenes([path]),
			}
		)
	var front := get_edited_root()
	var front_path := front.scene_file_path if front != null else ""
	var aside := SceneTabs.can_crash(path)
	if aside and not await SceneTabs.show_other(path):
		return error_conflict("Nothing was loaded. %s." % SceneTabs.WHY, {"suggestion": SceneTabs.HOW})
	# Before Godot reads it: what is written from now on is a change from outside.
	var content := _scene_file_hash(path)
	if content != looked_at:
		return error_conflict("'%s' was not loaded again: another program is writing it just now. The editor keeps its tree." % path, {"suggestion": "Try again in a moment."})
	var time := FileAccess.get_modified_time(path)
	var done := await SceneTabs.load_again(path, editor_plugin)
	if aside:
		await SceneTabs.show(path)
	if not done:
		return error_conflict("'%s' was not loaded again. %s. The editor keeps its tree." % [path, SceneTabs.BUSY], {"suggestion": "Try again in a moment."})
	if not content.is_empty():
		_scene_files[path] = content
		_scene_times[path] = time
	# Godot 4.4 to 4.6 bring a tab that was behind to the front some frames later.
	# It goes back only when that tab is the one in front then.
	if not front_path.is_empty() and front_path != path:
		for i in 3:
			await get_tree().process_frame
		var now := get_edited_root()
		if now != null and now.scene_file_path == path and front_path in get_open_scene_paths():
			EditorInterface.open_scene_from_path(front_path)
			for i in 2:
				await get_tree().process_frame
	if not path in get_open_scene_paths():
		return error(-32603, "Godot did not load '%s' again: the scene is not open now." % path, {"suggestion": "open_scene loads it from the file."})
	_failed_scene_saves.erase(path)  # what could not be saved is not in the editor any more
	# Values that a save was allowed to lose can be in the file again. Godot takes the same materials for them.
	for material: ShaderMaterial in _materials_of_open_scenes([path]).get(path, {}) if not _values_given_up.is_empty() else {}:
		_values_given_up.erase(material.get_instance_id())
	var out := {"path": path, "reloaded": true, "discarded_unsaved": unsaved == true}
	if unsaved == null:
		out["unsaved_known"] = false
	if unsaved != false:
		var checkpoints := _checkpoints()
		out["note"] = ("The changes that were not saved are gone from the editor. " if unsaved == true else "This Godot could not tell whether the scene had unsaved changes. If it had, they are gone from the editor. ") \
			+ ("A checkpoint has a copy of them, which the user can put back (MCP Pro panel, tab History). checkpoint_diff shows it, if you have that tool." if checkpoints != null and checkpoints.has_unsaved_of(path)
			else "No checkpoint has a copy of them." if unsaved == true else "")
		scripts["note"] = "%s %s" % [out["note"].strip_edges(), scripts.get("note", "")]
	if scripts.has("note"):
		out["note"] = str(scripts["note"]).strip_edges()
	return success(out)


## The .tres files that a scene uses, also through each other, and that the editor
## has in memory already: {path: true}
func _resource_files_in_memory(path: String) -> Dictionary:
	var out := {}
	var todo := [path]
	while not todo.is_empty():
		for dependency in ResourceLoader.get_dependencies(todo.pop_back()):
			var file := KeptReferences.target_of(dependency)
			if file.get_extension().to_lower() == "tres" and not out.has(file) and ResourceLoader.has_cached(file):
				out[file] = true
				todo.append(file)
	return out


## What the editor would not have after loading this scene, in the scene itself or in
## a resource file that comes into the memory with it. One that was there before
## gets no worse; when only the editor's state of it is too old, it is renewed.
func _references_lost(path: String, packed: PackedScene, known: Dictionary) -> Array[String]:
	var out: Array[String] = []
	var lost := KeptReferences.lost_below(path, packed)
	for file: String in lost:
		if file != path and (not keep_references(ResourceLoader.load(file), file).has("error") or known.has(file)):
			continue
		for reference: String in lost[file]:
			if reference not in out:
				out.append(reference)
	return out


## Not for those that Godot has tried to import and could not.
func _import_and_wait(files: Array[String]) -> void:
	var resources := ResourceCommands.new()
	add_child(resources)
	var waiting := files.filter(func(file: String) -> bool: return resources._import_status(file)["state"] in ["pending", "stale"])
	if not waiting.is_empty():
		await resources._wait_for_import({"paths": waiting, "timeout_sec": IMPORT_WAIT_SEC})
	resources.queue_free()


## true / false, or null when this Godot cannot tell. Also an edited script
## that is saved inside the scene counts, and a scene whose last save failed.
func _scene_has_unsaved_edits(path: String, wait: bool = true) -> Variant:
	for failed: String in _failed_scene_saves:
		if paths_match(failed, path):
			return true
	for pair: Dictionary in get_open_script_editor_pairs():
		var script_path := str(pair["path"])
		var edit := (pair["editor"] as ScriptEditorBase).get_base_editor() as TextEdit
		if script_path.contains("::") and paths_match(script_path.get_slice("::", 0), path) and edit != null \
				and (edit.get_version() != edit.get_saved_version() or edit.text != (pair["script"] as Script).source_code):
			return true
	var scenes: Variant = get_unsaved_scene_paths()
	if scenes == null:
		# Before Godot 4.7, the "(*)" in the title of the scene's tab. It comes
		# some frames after an edit.
		var version := _version_in_front()
		for i in 3 if wait else 0:
			await get_tree().process_frame
		if _version_in_front() != version:
			return null  # edited, or another scene came to the front: the titles may not show it yet
		var editor := EditorCommandsScript.new()
		scenes = editor._unsaved_scenes_from_tabs()
		editor.free()
	if scenes == null:
		return null
	var found := (scenes as Array).any(func(one: String) -> bool: return paths_match(one, path))
	# Without the wait, a tab that looks clean may not show an edit yet.
	return true if found else (false if wait or get_unsaved_scene_paths() != null else null)


## Changes with every edit of the scene in front, and when that is another one.
func _version_in_front() -> Array:
	var id := _edited_history_id()
	return [id, EditorInterface.get_editor_undo_redo().get_history_undo_redo(id).get_version() if id > 0 else 0]


func _get_scene_exports(params: Dictionary) -> Dictionary:
	var result := require_string(params, "path")
	if result[1] != null:
		return result[1]
	var path: String = result[0]

	if not FileAccess.file_exists(path):
		return error_not_found("Scene file '%s'" % path)

	# From the file: what the editor has in memory may be older.
	var packed := ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE) as PackedScene
	if packed == null:
		return error_internal("Failed to load scene: %s" % path)

	var instance: Node = packed.instantiate()
	if instance == null:
		return error_internal("Failed to instantiate scene: %s" % path)

	var nodes_data: Array = []
	_collect_exports_recursive(instance, instance, nodes_data)

	# A script with an error is not on its node: its values are in the file, but
	# nothing tells which of its variables are exported.
	var broken: Array = []
	var state := packed.get_state()
	for i in state.get_node_count():
		var node := instance.get_node_or_null(state.get_node_path(i))
		for j in state.get_node_property_count(i):
			if state.get_node_property_name(i, j) == "script" and node != null:
				var script: Script = node.get_script()
				if script == null or str(script.get_instance_base_type()).is_empty():
					broken.append(str(state.get_node_path(i)))
	instance.queue_free()

	var payload := {
		"path": path,
		"nodes": nodes_data,
		"count": nodes_data.size(),
	}
	if not broken.is_empty():
		payload["warning"] = "The scripts of these nodes could not be loaded, so their export variables are missing here: %s" % ", ".join(PackedStringArray(broken))
	return success(payload)


func _collect_exports_recursive(node: Node, root: Node, nodes_data: Array) -> void:
	var script: Script = node.get_script()
	if script != null:
		var exports: Dictionary = {}
		for prop_info in script.get_script_property_list():
			var usage: int = prop_info["usage"]
			if (usage & PROPERTY_USAGE_EDITOR) and (usage & PROPERTY_USAGE_SCRIPT_VARIABLE):
				var prop_name: String = prop_info["name"]
				exports[prop_name] = {
					"value": PropertyParser.serialize_value(node.get(prop_name)),
					"type": prop_info["type"],
					"hint": prop_info.get("hint", 0),
					"hint_string": prop_info.get("hint_string", ""),
				}
		if not exports.is_empty():
			var node_path := "." if node == root else str(root.get_path_to(node))
			nodes_data.append({
				"node_path": node_path,
				"node_name": node.name,
				"node_type": node.get_class(),
				"script_path": script.resource_path,
				"exports": exports,
			})

	for child in node.get_children():
		_collect_exports_recursive(child, root, nodes_data)


func _cleanup_screenshot_files() -> void:
	var user_dir := get_game_user_dir()
	var request_path := user_dir + "/mcp_screenshot_request"
	remove_ipc_file_if_owned(request_path)
	remove_own_answers(user_dir)


func _cleanup_input_files() -> void:
	var user_dir := get_game_user_dir()
	# The input writer uses this editor's user:// (see write_input_payload);
	# check both it and the game's directory, removing only our own payload.
	remove_ipc_file_if_owned(INPUT_COMMANDS_PATH)
	remove_ipc_file_if_owned(user_dir + "/mcp_input_commands")
	for folder: String in [user_dir, OS.get_user_data_dir()]:
		DirAccess.remove_absolute(folder.path_join("mcp_game_view_%d" % OS.get_process_id()))  # of the last game


func _cleanup_inspector_files() -> void:
	var user_dir := get_game_user_dir()
	var request_path := user_dir + "/mcp_game_request"
	remove_ipc_file_if_owned(request_path)
	remove_own_answers(user_dir)
