@tool
extends Node

var editor_plugin: EditorPlugin


## Override in subclasses: return {"method_name": Callable}
const ValueParser := preload("res://addons/godot_mcp/utils/property_parser.gd")
const KeptReferences := preload("res://addons/godot_mcp/utils/kept_references.gd")
const ResourceFiles := preload("res://addons/godot_mcp/utils/resource_files.gd")
const ScriptRefresh := preload("res://addons/godot_mcp/utils/script_refresh.gd")


func get_commands() -> Dictionary:
	return {}


## Helper: return a success result
func success(data: Dictionary = {}) -> Dictionary:
	return {"result": data}


## Helper: return an error
func error(code: int, message: String, data: Dictionary = {}) -> Dictionary:
	var err := {"code": code, "message": message}
	if not data.is_empty():
		err["data"] = data
	return {"error": err}


## Error codes
func error_not_found(what: String, suggestion: String = "") -> Dictionary:
	var data := {}
	if suggestion:
		data["suggestion"] = suggestion
	return error(-32001, "%s not found" % what, data)


func error_invalid_params(message: String) -> Dictionary:
	return error(-32602, message)


func error_no_scene() -> Dictionary:
	return error(-32000, "No scene is currently open", {"suggestion": "Use open_scene to open a scene first"})


func error_internal(message: String) -> Dictionary:
	return error(-32603, "Internal error: %s" % message)


func error_conflict(message: String, data: Dictionary = {}) -> Dictionary:
	return error(-32009, message, data)


## Get required string param
func require_string(params: Dictionary, key: String) -> Array:
	if not params.has(key) or not params[key] is String or (params[key] as String).is_empty():
		return [null, error_invalid_params("Missing required parameter: %s" % key)]
	return [params[key] as String, null]


## Get optional string param with default
func optional_string(params: Dictionary, key: String, default: String = "") -> String:
	if params.has(key) and params[key] is String:
		return params[key] as String
	return default


## Get optional bool param with default
func optional_bool(params: Dictionary, key: String, default: bool = false) -> bool:
	if params.has(key) and params[key] is bool:
		return params[key] as bool
	return default


## Get optional int param with default.
##
## Only converts from types that have a meaningful integer value. int() raises
## on null, arrays and dictionaries — and a raise inside a command handler
## aborts the coroutine, so the caller gets no response at all and waits out
## its full timeout for what is really one bad parameter.
func optional_int(params: Dictionary, key: String, default: int = 0) -> int:
	if not params.has(key):
		return default
	var value: Variant = params[key]
	if value is int:
		return value
	if value is float:
		return int(value)
	if value is bool:
		return 1 if value else 0
	if value is String and (value as String).is_valid_int():
		return (value as String).to_int()
	return default


## Get optional float param with default. Same reasoning as optional_int:
## float() raises on null, arrays and dictionaries, and a raise inside a
## handler means the caller never gets a response.
func optional_float(params: Dictionary, key: String, default: float = 0.0) -> float:
	if not params.has(key):
		return default
	var value: Variant = params[key]
	if value is float:
		return value
	if value is int:
		return float(value)
	if value is bool:
		return 1.0 if value else 0.0
	if value is String and (value as String).is_valid_float():
		return (value as String).to_float()
	return default


## Validates that every entry of `params[key]` is a Dictionary.
##
## `for entry: Dictionary in some_array` raises on the first non-Dictionary
## element, which aborts the handler before it can answer. Returns {} when the
## array is usable, or an error dictionary naming the offending index.
func require_dictionary_array(params: Dictionary, key: String) -> Dictionary:
	if not params.has(key) or not params[key] is Array:
		return error_invalid_params("'%s' array is required" % key)
	var items: Array = params[key]
	for i in items.size():
		if not items[i] is Dictionary:
			return error_invalid_params(
				"'%s'[%d] must be an object, got %s" % [key, i, type_string(typeof(items[i]))]
			)
	return {}


## Get the game process's user data directory.
## OS.get_user_data_dir() is cached at editor startup and won't reflect
## project name changes made to project.godot while the editor is running.
## The game process reads the name from disk, so we must do the same.
func get_game_user_dir() -> String:
	var cached_dir := OS.get_user_data_dir()
	var cfg := ConfigFile.new()
	var err := cfg.load(ProjectSettings.globalize_path("res://project.godot"))
	if err != OK:
		return cached_dir
	# When use_custom_user_dir=true, editor and game share the same dir
	# (OS.get_user_data_dir() already resolves to the custom path).
	if cfg.get_value("application", "config/use_custom_user_dir", false):
		return cached_dir
	var disk_name = cfg.get_value("application", "config/name", "")
	if typeof(disk_name) != TYPE_STRING or (disk_name as String).is_empty():
		return cached_dir
	# Sanitize exactly like Godot does when computing the default user dir
	# (OS::get_user_data_dir -> OS::get_safe_dir_name). Periods are kept:
	# "MyGame_V0.04" really lives under app_userdata/MyGame_V0.04 (issue #39).
	var sanitized := get_safe_dir_name(disk_name as String)
	if sanitized.is_empty():
		return cached_dir
	var base_dir := cached_dir.get_base_dir()
	var game_dir := base_dir.path_join(sanitized)
	# Ensure the directory exists (game may not have created it yet)
	if not DirAccess.dir_exists_absolute(game_dir):
		DirAccess.make_dir_recursive_absolute(game_dir)
	return game_dir


## Port of OS::get_safe_dir_name(name, allow_paths=false) from core/os/os.cpp.
## Godot replaces each of  : * ? " < > | / \  with "-" and trims whitespace;
## nothing else is altered. String.validate_filename() is NOT equivalent: it
## substitutes "_" instead of "-" and also strips "%", so a project name such
## as "Game 100%" would resolve to a directory the running game never uses.
static func get_safe_dir_name(dir_name: String) -> String:
	var safe := dir_name.strip_edges()
	# "." and ".." are not usable directory names; Godot maps them to words
	# (so a project named ".." does not resolve to the parent directory).
	if safe == ".":
		safe = "dot"
	elif safe == "..":
		safe = "twodots"
	for invalid in [":", "*", "?", "\"", "<", ">", "|", "/", "\\"]:
		safe = safe.replace(invalid, "-")
	# Trailing periods are invalid in Windows folder names; Godot strips them
	# on every platform so the result is the same everywhere.
	return safe.rstrip(".")


## Get EditorInterface
func get_editor() -> EditorInterface:
	return editor_plugin.get_editor_interface()


## Get the edited scene root
func get_edited_root() -> Node:
	return EditorInterface.get_edited_scene_root()


## Get UndoRedo
func get_undo_redo() -> EditorUndoRedoManager:
	return editor_plugin.get_undo_redo()


func normalize_project_path(path: String) -> String:
	if path.is_empty():
		return ""
	if path.begins_with("res://") or path.begins_with("user://"):
		return path.simplify_path()
	return ProjectSettings.localize_path(path).simplify_path()


## The folder that a tool looks through. "" and "/" are what a caller means by all of it.
func folder_param(params: Dictionary) -> String:
	var path := normalize_project_path(optional_string(params, "path", "res://"))
	return "res://" if path in ["", "/", "."] else path


## Refuses a folder that cannot be searched: a misspelt one would look as if it
## were empty. {} or an error.
func guard_folder(path: String) -> Dictionary:
	if DirAccess.open(path) != null:
		return {}
	if FileAccess.file_exists(path):
		return error_invalid_params("'%s' is a file, not a folder" % path)
	return error_not_found("Folder '%s'" % path, "Use get_filesystem_tree to see the folders of the project")


## Where a path from the project's settings leads: Godot reads one without res://
## from the project folder on.
func absolute_project_path(path: String) -> String:
	if path.is_absolute_path() and not path.begins_with("res://") and not path.begins_with("user://"):
		return path
	if path.begins_with("res://") or path.begins_with("user://"):
		return ProjectSettings.globalize_path(path)
	return ProjectSettings.globalize_path("res://").path_join(path).simplify_path()


## The text of a file: {text} or an error. A binary file is refused: read as text
## it would look like an almost empty one.
func read_text_checked(path: String, kind: String) -> Dictionary:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return error_internal("Cannot read '%s': %s" % [path, error_string(FileAccess.get_open_error())])
	var bytes := file.get_buffer(file.get_length())
	file.close()
	if bytes.has(0):
		return error_invalid_params("'%s' is a binary file, not %s" % [path, kind])
	var text := bytes.get_string_from_utf8()
	if text.to_utf8_buffer() != (bytes.slice(3) if bytes.slice(0, 3) == PackedByteArray([0xEF, 0xBB, 0xBF]) else bytes):
		return error_invalid_params("'%s' is not UTF-8 text, so it cannot be shown as %s" % [path, kind])
	return {"text": text}


## The file that a project setting names. Godot 4.6 and 4.7 store some of them as
## uid://... "" when no file has that id.
func file_of_setting(setting: String, default: String = "") -> String:
	var path := str(ProjectSettings.get_setting(setting, default))
	if path.begins_with("uid://"):
		var uid := ResourceUID.text_to_id(path)
		path = ResourceUID.get_id_path(uid) if uid != ResourceUID.INVALID_ID and ResourceUID.has_id(uid) else ""
	return path


## Compares two project paths for the purpose of a protective guard.
##
## Windows and macOS have case-insensitive filesystems, so "res://Player.gd"
## and "res://player.gd" are the same file while comparing unequal. An exact
## match would let a differently-cased alias slip past the open-resource
## guards and overwrite the file the user has open. These guards are meant to
## refuse when in doubt, so the comparison is case-insensitive: at worst a
## write is refused that would have been safe, which the caller can override.
func paths_match(a: String, b: String) -> bool:
	return a.nocasecmp_to(b) == 0


## Refuses a write whose path does not carry one of the expected extensions.
##
## Without this, create_shader / create_theme / create_resource and friends
## will happily ResourceSaver.save over whatever the path points at — a
## mistyped destination silently destroys a script or an image, with no undo.
## `what` names the tool's own file kind for the message.
func guard_expected_extension(path: String, allowed: Array, what: String) -> Dictionary:
	var ext := path.get_extension().to_lower()
	if ext in allowed:
		return {}
	var pretty: Array = []
	for e: String in allowed:
		pretty.append("." + e)
	return error_invalid_params(
		"'%s' does not look like %s (expected %s). Refusing to write, since this would overwrite whatever is at that path." % [
			path, what, ", ".join(pretty)
		]
	)


func is_scene_resource_path(path: String) -> bool:
	var ext := path.get_extension().to_lower()
	return ext == "tscn" or ext == "scn"


func get_open_scene_paths() -> Array[String]:
	var paths: Array[String] = []
	var open_scenes: PackedStringArray = EditorInterface.get_open_scenes()
	for scene_path: String in open_scenes:
		var normalized := normalize_project_path(scene_path)
		if not normalized.is_empty() and normalized not in paths:
			paths.append(normalized)

	var root := get_edited_root()
	if root != null and not root.scene_file_path.is_empty():
		var active_path := normalize_project_path(root.scene_file_path)
		if active_path not in paths:
			paths.append(active_path)
	return paths


func is_scene_path_open(path: String) -> bool:
	var normalized := normalize_project_path(path)
	if normalized.is_empty():
		return false
	for open_path: String in get_open_scene_paths():
		if paths_match(open_path, normalized):
			return true
	return false


func is_active_scene_path(path: String) -> bool:
	var root := get_edited_root()
	if root == null:
		return false
	return paths_match(normalize_project_path(root.scene_file_path), normalize_project_path(path))


func guard_offline_scene_save(path: String) -> Dictionary:
	if is_scene_resource_path(path) and is_scene_path_open(path):
		return error_conflict(
			"Refusing to save open scene '%s' outside the Godot editor state" % normalize_project_path(path),
			{
				"path": normalize_project_path(path),
				"open_scenes": get_open_scene_paths(),
				"suggestion": "Use live editor changes plus save_scene, or close the scene before offline edits.",
			}
		)
	return {}


## Helper: create the parent directory of a res:// path if missing.
## Returns {} on success, an error dictionary on failure.
func ensure_parent_dir(path: String) -> Dictionary:
	var dir := path.get_base_dir()
	if dir.is_empty() or DirAccess.dir_exists_absolute(dir):
		return {}
	var derr := DirAccess.make_dir_recursive_absolute(dir)
	if derr != OK:
		return error_internal("Cannot create directory '%s': %s" % [dir, error_string(derr)])
	return {}


## Can this file be written? {} or an error. Godot writes a file next to the
## target and renames it; ResourceSaver.save() and ProjectSettings.save() return
## OK when that renaming fails (a write-protected file, as Perforce leaves them),
## so it has to be found out before.
func guard_writable(path: String) -> Dictionary:
	var file_name := path.get_file()
	if file_name.is_empty() or path.trim_prefix("res://").trim_prefix("user://").contains("//"):
		return error_invalid_params("'%s' is not the path of a file" % path)
	var inside := path.trim_prefix("res://").trim_prefix("user://")
	if path.is_absolute_path() and not path.begins_with("res://") and not path.begins_with("user://") and inside.length() > 2:
		inside = inside.substr(2) if inside[1] == ":" else inside
	for character: String in [":", "*", "?", "\"", "<", ">", "|"]:
		if inside.contains(character):
			return error_invalid_params("A file name cannot contain '%s': %s" % [character, path])
	if DirAccess.dir_exists_absolute(path):
		return error_invalid_params("'%s' is a folder" % path)
	if FileAccess.file_exists(path):
		var file := FileAccess.open(path, FileAccess.READ_WRITE)
		if file == null:
			# A virus scanner holds a file that was just written for a moment.
			OS.delay_msec(150)
			file = FileAccess.open(path, FileAccess.READ_WRITE)
		if file == null:
			return error(-32000, "'%s' cannot be written: %s. Nothing was changed." % [path, error_string(FileAccess.get_open_error())], {
				"suggestion": "The file may be write-protected (version control such as Perforce does that) or open in another program.",
			})
		file.close()
	return {}


## ResourceSaver.save() that can be believed: {} or an error. Makes the folder.
func save_resource_checked(resource: Resource, path: String) -> Dictionary:
	var blocked := guard_writable(path)
	if blocked.is_empty():
		blocked = ensure_parent_dir(path)
	if not blocked.is_empty():
		return blocked
	var err := ResourceSaver.save(resource, path)
	if err != OK or not FileAccess.file_exists(path):
		return error_internal("'%s' could not be saved: %s" % [path, error_string(err) if err != OK else "Godot wrote no file"])
	_last_written[normalize_project_path(path)] = FileAccess.get_sha256(path)
	return {}


## Do two resources hold the same? Parts with a file of their own count by path.
func same_content(a: Variant, b: Variant) -> bool:
	return ResourceFiles.same_content(a, b)


func stored_properties(resource: Resource) -> PackedStringArray:
	return ResourceFiles.stored_properties(resource)


## ── Resources with a file of their own ────────────────────────────────────

func _note_written(path: String) -> void:
	note_written(path)


## Also for the checkpoints: what they put back is no other program's work.
static func note_written(path: String) -> void:
	ResourceFiles.note_tool_wrote(path)


## Loads what is in the file, not what the editor has in memory. A script or
## shader is loaded as usual: Godot would update the one in use.
func _load_from_disk(path: String) -> Resource:
	if path.get_extension().to_lower() in ["gd", "cs", "gdshader", "gdshaderinc"]:
		return ResourceLoader.load(path)
	return ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE)


## Has the resource changes that are not saved? null: this Godot (before 4.6)
## cannot tell.
func _is_edited(resource: Resource) -> Variant:
	return EditorInterface.call("is_object_edited", resource) if EditorInterface.has_method("is_object_edited") else null


## Call before a tool changes and saves a resource that is in use. Takes over what
## another program wrote into the file since. {resource, note} or {error}.
## guard_parts: refuse when a built-in part, like a StyleBox of a theme, may hold
## changes of a person that would be lost by that. Godot marks these parts as
## edited also when it has only loaded them, so nobody can tell.
## replaced: the properties that are about to be set, as in keep_references().
func bring_up_to_date(resource: Resource, path: String, guard_parts: bool = false, replaced: Array = []) -> Dictionary:
	var out := {"resource": resource, "note": ""}
	var on_disk := _load_from_disk(path)
	if on_disk != null and (on_disk == resource or ResourceFiles.is_same(resource, on_disk)):
		return out
	if on_disk == null:
		return error_conflict("Godot cannot read '%s' as it is on disk, and saving would write an older state over it. Nothing was changed." % path, {
			"suggestion": "Correct the file (get_editor_errors names the line), then repeat the call.",
		})
	# What was noted when both were the same tells it for sure.
	var changed: Variant = ResourceFiles.was_changed_outside(resource.resource_path)
	var editor_start := Time.get_unix_time_from_system() - Time.get_ticks_msec() / 1000.0
	if changed == false or ResourceFiles.is_as_tool_wrote(path) or (changed == null and FileAccess.get_modified_time(path) <= editor_start):
		return out
	var edited: Variant = ResourceFiles.was_edited(resource.resource_path, resource, on_disk)
	guard_parts = guard_parts and edited == null
	if edited == null:
		edited = _is_edited(resource)
	if edited == true:
		ResourceFiles.note_named_in_answer([path])
		return error_conflict("'%s' was changed by another program (that can be you, with your own file tools), and the editor has changes of it that are not saved. %s. Nothing was changed." % [path, differences_text(path)], {
			"suggestion": "%s Then repeat the call." % HOW_TO_KEEP_BOTH,
		})
	# Before the editor takes anything: it would go on without what cannot be read.
	var gone := KeptReferences.lost(path, on_disk, replaced)
	if not gone.is_empty() and not ResourceFiles.missing_references(path, on_disk).is_empty():
		return error_references_lost("'%s' would lose references" % path, gone)
	if guard_parts and _has_edited_part(resource, on_disk):
		return error_conflict("'%s' was changed by another program, and a built-in part of it is different in the editor. That may be a change that was not saved, or only the older state of the file: Godot does not tell. Nothing was changed." % path, {
			"suggestion": "To keep the editor's version, save it in Godot. To take the file, close the scenes that use it and open them again, or call edit_resource on it (that takes the file over), then repeat the call.",
		})
	if resource.get_class() == on_disk.get_class():
		if not ResourceFiles.take_content(resource, on_disk):
			return error_conflict("'%s' was changed by another program, and the editor cannot take that over while the resource is in use. Nothing was changed." % path, {
				"suggestion": "Reload the project in Godot (Project > Reload Current Project), then repeat the call.",
			})
	else:
		on_disk.take_over_path(path)
		out["resource"] = on_disk
	out["note"] = "Another program had changed the file; the editor took that over before this change."
	if edited == null:
		out["note"] += " If the editor had changes of it that were not saved, they are gone: Godot before 4.6 cannot tell."
	return out


const HOW_TO_KEEP_BOTH := "To lose nothing: save_scene with discard_outside_changes=true keeps the editor's version; then set the values of the file that you want with edit_resource. Or save_scene with take_outside_changes=true takes the file, and the changes in the editor are gone."


## Where the editor's version of a resource and its file differ: {property: {editor,
## file}}, for an answer, so not all of it.
func both_versions(path: String) -> Dictionary:
	var used := ResourceLoader.load(path)
	var on_disk := _load_from_disk(path)
	var out := {}
	if used == null or on_disk == null:
		return out
	var names := stored_properties(used)
	for property in stored_properties(on_disk):
		if not property in names:
			names.append(property)
	for property in names:
		var here: Variant = used.get(property)
		var there: Variant = on_disk.get(property)
		if same_content(here, there):
			continue
		if out.size() >= 8:
			out["more"] = "other properties differ, too"
			break
		var short := func(value: Variant) -> Variant:
			var shown: Variant = ValueParser.serialize_value(value)
			var text := JSON.stringify(shown)
			return shown if text.length() <= 200 else text.left(200) + "..."
		out[property] = {"editor": short.call(here), "file": short.call(there)}
	return out


## "Different: hp (editor 50, file 3)"
func differences_text(path: String) -> String:
	var versions := both_versions(path)
	var parts: PackedStringArray = []
	for property: String in versions:
		parts.append("%s (editor %s, file %s)" % [property, JSON.stringify(versions[property]["editor"]), JSON.stringify(versions[property]["file"])] if versions[property] is Dictionary else str(versions[property]))
	return "Different: " + ", ".join(parts)


## Call after a new resource was saved over an old one, with the one that the editor
## had in memory (or null). What uses that has to get the new content, or saving it
## later would bring the old one back.
func replace_in_use(used: Resource, resource: Resource, path: String) -> void:
	note_written(path)
	if used != null and used.get_class() == resource.get_class() and ResourceFiles.take_content(used, resource):
		# It is as in the file now: no unsaved changes.
		if EditorInterface.has_method("set_object_edited"):
			EditorInterface.call("set_object_edited", used, false)
	elif used != null:
		resource.take_over_path(path)


func _has_edited_part(used: Variant, saved: Variant, depth := 0) -> bool:
	if depth > 6 or not EditorInterface.has_method("is_object_edited"):
		return false
	if used is Resource:
		if depth > 0 and (not used.resource_path.is_empty() and not used.resource_path.contains("::") or same_content(used, saved)):
			return false
		if depth > 0 and _is_edited(used):
			return true
		for property in stored_properties(used):
			if _has_edited_part(used.get(property), saved.get(property) if saved is Resource else null, depth + 1):
				return true
	elif used is Array:
		for i in used.size():
			if _has_edited_part(used[i], saved[i] if saved is Array and i < saved.size() else null, depth + 1):
				return true
	elif used is Dictionary:
		for key: Variant in used:
			if _has_edited_part(used[key], saved.get(key) if saved is Dictionary else null, depth + 1):
				return true
	return false


## Call before a resource is changed and saved: refuses when that would take
## references out of the file, because the editor could not read what they point to.
## replaced: the properties that are about to be set. {}, {note} or {error}.
func keep_references(resource: Resource, path: String, replaced: Array = []) -> Dictionary:
	var gone := KeptReferences.lost(path, resource, replaced)
	if gone.is_empty():
		return {}
	var on_disk := _load_from_disk(path)
	if on_disk == null or not KeptReferences.lost(path, on_disk, replaced).is_empty():
		return error_references_lost("'%s' would lose references" % path, gone)
	# They can be read by now, only the editor still has the state from before.
	if _is_edited(resource) != true and KeptReferences.only_lost(resource, on_disk) and ResourceFiles.take_content(resource, on_disk):
		if EditorInterface.has_method("set_object_edited"):
			EditorInterface.call("set_object_edited", resource, false)
		return {"note": "The editor had '%s' in memory without %s; it took them from the file before this change." % [path, ", ".join(gone)]}
	return error_conflict("'%s' would lose references: the file names %s, the editor's version of it does not. Nothing was changed." % [path, ", ".join(gone)], {
		"suggestion": "If they were taken out in the editor on purpose, save that first (save_scene writes it, too), then repeat the call. If not, close the scenes that use the resource and open them again.",
	})


## what: "'res://a.tres' would lose references"
func error_references_lost(what: String, files: Array) -> Dictionary:
	return error_conflict("%s: %s. Nothing was changed." % [what, lost_references_text(files)], {
		"references": files,
		"suggestion": lost_references_help(files),
	})


func lost_references_text(files: Array) -> String:
	var parts: PackedStringArray = []
	var readable := files.filter(_can_be_read)
	var unread := files.filter(func(path: String) -> bool: return FileAccess.file_exists(path) and not path in readable)
	var missing := files.filter(func(path: String) -> bool: return not FileAccess.file_exists(path))
	if not unread.is_empty():
		parts.append("Godot cannot read %s yet (not imported, or broken)" % ", ".join(unread))
	if not missing.is_empty():
		parts.append("%s not there" % (", ".join(missing) + (" is" if missing.size() == 1 else " are")))
	if not readable.is_empty():
		parts.append("the file names %s in a property that does not take it any more (renamed, removed or of another type in the script or shader)" % ", ".join(readable))
	return ", and ".join(parts)


func _can_be_read(path: String) -> bool:
	return FileAccess.file_exists(path) and ResourceLoader.exists(path) and ResourceLoader.load(path) != null


func lost_references_help(files: Array) -> String:
	var parts: PackedStringArray = []
	var readable := files.filter(_can_be_read)
	if not readable.is_empty():
		parts.append("Look at the lines of the file that name %s: write the new name of the property there, or take the line out when it is not needed, then repeat the call." % ", ".join(readable))
	if files.any(func(path: String) -> bool: return FileAccess.file_exists(path) and not path in readable):
		parts.append("Call wait_for_import with the files that Godot cannot read (without that tool: reload_project), then repeat the call. If it cannot import one, the file itself is broken.")
	if files.any(func(path: String) -> bool: return not FileAccess.file_exists(path)):
		parts.append("Put the missing files back, or correct the references: find_broken_references and repair_references do that (without these tools: edit the lines of the file that name them).")
	return " ".join(parts)


## path -> SHA-256 of what a command last wrote there. The checkpoints tell by it
## whether somebody else wrote the file while the command was still at work.
static var _last_written: Dictionary = {}

const PROJECT_FILE := "res://project.godot"

## What project.godot held when we last read or wrote it: {md5, values: {setting:
## text}}. Kept at Engine, so that it outlives a reload of the plugin.
const _PROJECT_FILE_META := "godot_mcp_project_file"
## Settings that Godot itself does not define are ordered from here on.
const _NOT_BUILT_IN := 1 << 16


## The settings in project.godot: {setting: value}, or null when it cannot be read.
## text: what the file contained at some moment; null for what it contains now.
static func _read_project_file(text: Variant = null) -> Variant:
	var disk := ConfigFile.new()
	if (disk.parse(text) if text is String else disk.load(PROJECT_FILE)) != OK:
		return null
	var values := {}
	for section in disk.get_sections():
		for key in disk.get_section_keys(section):
			if not section.is_empty():
				values[section + "/" + key] = disk.get_value(section, key)
			elif key != "config_version" and not key.begins_with("_"):
				values[key] = disk.get_value("", key)  # a setting without "/" in its name
	return values


static func _is_setting(setting: String, value: Variant) -> bool:
	return ProjectSettings.has_setting(setting) and var_to_str(ProjectSettings.get_setting(setting)) == var_to_str(value)


static func _remember_project_file(values: Dictionary) -> void:
	var texts := {}
	for setting: String in values:
		texts[setting] = var_to_str(values[setting])
	Engine.set_meta(_PROJECT_FILE_META, {"md5": FileAccess.get_md5(PROJECT_FILE), "values": texts})


## Call when the plugin starts. A file that differs from the memory already is
## not remembered, so the first change of a setting takes it over.
static func remember_project_file() -> void:
	if Engine.has_meta(_PROJECT_FILE_META):
		return
	var values: Variant = _read_project_file()
	if values != null and (values as Dictionary).keys().all(func(setting: String) -> bool: return _is_setting(setting, values[setting])):
		_remember_project_file(values)


## Godot's own dialogs save project.godot, too. Once the file holds what the
## editor has, that is what the next change by somebody else is compared with.
static func notice_saved_project_file() -> void:
	var last: Dictionary = Engine.get_meta(_PROJECT_FILE_META, {"md5": "", "values": {}})
	if FileAccess.get_md5(PROJECT_FILE) == last["md5"]:
		return
	var values: Variant = _read_project_file()
	if values == null or not (values as Dictionary).keys().all(func(setting: String) -> bool: return _is_setting(setting, values[setting])):
		return
	# A line that somebody took out is a change, too, unless the editor has none either.
	for setting: String in last["values"]:
		if not values.has(setting) and ProjectSettings.has_setting(setting) and not _is_own_autoload(setting) and not (ProjectSettings.property_can_revert(setting) \
				and _is_setting(setting, ProjectSettings.property_get_revert(setting))):
			return
	var in_file := _autoloads_of(values)
	if _autoloads_here().filter(func(setting: String) -> bool: return setting in in_file) != in_file:
		return  # another order is a change, too
	_remember_project_file(values)


## Call before changing a project setting. Refuses a file that cannot be written,
## and takes over what another program (Git, a text editor) changed in it since:
## ProjectSettings.save() writes everything from memory and would undo that.
func prepare_project_settings_write() -> Dictionary:
	var blocked := guard_writable(PROJECT_FILE)
	if not blocked.is_empty():
		return blocked
	var problem := take_over_project_file()
	return {} if problem.is_empty() else error(-32000, "Nothing was changed. " + problem)


## Brings what another program changed in project.godot into the memory. What was
## changed in the editor only stays. Returns why it is not possible, or "".
static func take_over_project_file() -> String:
	var last: Dictionary = Engine.get_meta(_PROJECT_FILE_META, {"md5": "", "values": {}})
	if FileAccess.get_md5(PROJECT_FILE) == last["md5"]:
		return ""
	var values: Variant = _read_project_file()
	if values == null:
		return "project.godot cannot be read. Look for an unfinished edit or merge marks in it."
	var todo: Array[String] = []
	var both: Array[String] = []
	for setting: String in values:
		if _is_setting(setting, values[setting]):
			continue
		if not last["md5"].is_empty():
			if last["values"].get(setting) == var_to_str(values[setting]):
				continue  # only the editor changed it
			if not _is_as_before(setting, last["values"]):
				both.append(setting)
				continue
		todo.append(setting)
	# Lines that were taken out.
	var gone: Array[String] = []
	for setting: String in last["values"]:
		if values.has(setting) or not ProjectSettings.has_setting(setting) or _is_own_autoload(setting):
			continue
		if var_to_str(ProjectSettings.get_setting(setting)) == last["values"][setting]:
			gone.append(setting)
		elif not (ProjectSettings.property_can_revert(setting) and _is_setting(setting, ProjectSettings.property_get_revert(setting))):
			both.append(setting)
	if not both.is_empty():
		return "Another program changed settings in project.godot that also have a new, unsaved value in the editor: %s. Save the project settings in Godot to keep the editor's values, or use Project > Reload Current Project there to take the file." % ", ".join(both)
	for setting in todo:
		ProjectSettings.set_setting(setting, values[setting])
	for setting in gone:
		if ProjectSettings.property_can_revert(setting):
			ProjectSettings.set_setting(setting, ProjectSettings.property_get_revert(setting))
		elif ProjectSettings.get_order(setting) >= _NOT_BUILT_IN:
			ProjectSettings.clear(setting)
	_take_over_order(values, last["values"])
	_remember_project_file(values)
	return ""


## The file of a commit does not have the autoloads that this plugin puts there itself.
## They stay, and with them the tools for the running game.
static func _is_own_autoload(setting: String) -> bool:
	return setting.begins_with("autoload/MCP") and ProjectSettings.get_setting("godot_mcp_pro/manage_autoloads", true) and str(ProjectSettings.get_setting(setting, "")).contains("res://addons/godot_mcp/")


## Autoloads are loaded in the order of the file, and a new one is the last in memory.
## before: the settings of the file when it was read last.
static func _take_over_order(values: Dictionary, before: Dictionary) -> void:
	var in_file := _autoloads_of(values)
	var earlier := _autoloads_of(before)
	if in_file == earlier:
		return  # nobody changed it there
	var here := _autoloads_here()
	if here.filter(func(setting: String) -> bool: return setting in earlier) != earlier:
		return  # somebody changed it in the editor, too, and that is not saved yet
	var places: Array = here.map(func(setting: String) -> int: return ProjectSettings.get_order(setting))
	# What only the editor has keeps its place after the one before it.
	var wanted: Array = in_file.duplicate()
	for i in here.size():
		if not here[i] in in_file:
			wanted.insert(wanted.find(here[i - 1]) + 1 if i > 0 else 0, here[i])
	for i in wanted.size():
		ProjectSettings.set_order(wanted[i], places[i])


static func _autoloads_of(values: Dictionary) -> Array:
	return values.keys().filter(func(setting: String) -> bool: return setting.begins_with("autoload/") and ProjectSettings.has_setting(setting))


static func _autoloads_here() -> Array:
	var out: Array = ProjectSettings.get_property_list().map(func(info: Dictionary) -> String: return info["name"]).filter(func(setting: String) -> bool: return setting.begins_with("autoload/"))
	out.sort_custom(func(a: String, b: String) -> bool: return ProjectSettings.get_order(a) < ProjectSettings.get_order(b))
	return out


## Has the editor still the value that the file had, or the default?
static func _is_as_before(setting: String, texts: Dictionary) -> bool:
	if not ProjectSettings.has_setting(setting):
		return not texts.has(setting)
	var before: String = texts.get(setting, var_to_str(ProjectSettings.property_get_revert(setting)))
	return var_to_str(ProjectSettings.get_setting(setting)) == before


## ProjectSettings.save() for the plugin itself, after take_over_project_file().
static func save_project_file() -> void:
	ProjectSettings.save()
	var values: Variant = _read_project_file()
	if values != null:
		_remember_project_file(values)


## Saves the project settings and reads the changed ones back from the file.
## before: {setting: the value it had, or null when it was not there}. When the
## save fails, memory goes back to that, and an error is returned; {} otherwise.
func save_project_settings_checked(before: Dictionary) -> Dictionary:
	var err := ProjectSettings.save()
	var values: Variant = _read_project_file()
	if err == OK and values == null:
		err = ERR_FILE_CANT_READ
	if err == OK:
		for setting: String in before:
			# A value that equals Godot's default is not written to the file.
			if values.has(setting) and not _is_setting(setting, values[setting]):
				err = ERR_FILE_CANT_WRITE
	if err != OK:
		for setting: String in before:
			if before[setting] == null:
				ProjectSettings.clear(setting)
			else:
				ProjectSettings.set_setting(setting, before[setting])
		return error_internal("project.godot could not be saved: %s. Nothing was changed." % error_string(err))
	_remember_project_file(values)
	return {}


## Is what is changed on this node written to the open scene? Not for nodes
## inside an instanced scene, unless that has Editable Children.
func is_saved_with_scene(node: Node) -> bool:
	var root := get_edited_root()
	while node != null and node != root and node.owner != root:
		if node.owner == null or not root.is_editable_instance(node.owner):
			return false
		node = node.owner
	return node != null


## Refuses a change on such a node: it would be gone after saving. Use it for the
## node that is changed, and for the parent of a node that is added.
func guard_saved_with_scene(node: Node) -> Dictionary:
	if is_saved_with_scene(node):
		return {}
	var instance := node
	while instance.owner != null and instance.owner != get_edited_root():
		instance = instance.owner
	if instance == node or instance.scene_file_path.is_empty():
		return error_conflict("Node '%s' is not part of the saved scene (a script made it), so the change would be lost. Nothing was changed." % get_edited_root().get_path_to(node))
	return error_conflict("Node '%s' belongs to the instanced scene '%s'. The change would be lost when this scene is saved. Nothing was changed." % [get_edited_root().get_path_to(node), instance.scene_file_path], {
		"suggestion": "Open '%s' and change it there, or turn on Editable Children for '%s' in the scene tree." % [instance.scene_file_path, get_edited_root().get_path_to(instance)],
	})


## Built-in resources of an instanced (or inherited) scene are not written when
## the open scene is saved, also not with Editable Children.
func guard_own_resource(resource: Resource) -> Dictionary:
	var owner_scene := resource.resource_path.get_slice("::", 0)
	if not "::" in resource.resource_path or owner_scene == get_edited_root().scene_file_path:
		return {}
	return error_conflict("Nothing was changed. The %s is part of '%s', so the change would be lost when this scene is saved." % [resource.get_class(), owner_scene], {
		"suggestion": "Open '%s' and change it there, or give the node a resource of its own here." % owner_scene,
	})


## The nodes of the open scene, other than `except`, that use this very resource.
## A copied node shares its material, animations and states with the original.
func users_of(resource: Resource, except: Node) -> Array[String]:
	var out: Array[String] = []
	var root := get_edited_root()
	if resource == null or root == null:
		return out
	var looked := {}
	for node: Node in [root] + root.find_children("*", "", true, false):
		if node == except or (node.owner == null and node != root):
			continue
		for info: Dictionary in node.get_property_list():
			if info["usage"] & PROPERTY_USAGE_STORAGE and info["type"] in [TYPE_OBJECT, TYPE_ARRAY, TYPE_DICTIONARY] and _reaches(node.get(info["name"]), resource, looked):
				out.append(str(root.get_path_to(node)))
				break
	return out


func _reaches(value: Variant, wanted: Resource, looked: Dictionary) -> bool:
	if value is Array:
		return (value as Array).any(func(one: Variant) -> bool: return _reaches(one, wanted, looked))
	if value is Dictionary:
		return _reaches((value as Dictionary).values(), wanted, looked)
	if not value is Resource:
		return false
	if value == wanted:
		return true
	# Large, and nothing in them that a tool changes
	if value is Image or value is Script or value is ImageTexture or value is PackedScene or (value is Animation and not wanted is Animation):
		return false
	var id := (value as Resource).get_instance_id()
	if not looked.has(id):
		looked[id] = false
		if value is ArrayMesh:
			for i in (value as ArrayMesh).get_surface_count():
				looked[id] = looked[id] or _reaches((value as ArrayMesh).surface_get_material(i), wanted, looked)
		else:
			for info: Dictionary in (value as Resource).get_property_list():
				if info["usage"] & PROPERTY_USAGE_STORAGE and info["type"] in [TYPE_OBJECT, TYPE_ARRAY, TYPE_DICTIONARY] and _reaches(value.get(info["name"]), wanted, looked):
					looked[id] = true
					break
	return looked[id]


## Adds to an answer which other nodes were changed along, because they use the
## same resource. how: the line for execute_editor_script that parts them.
func with_users(out: Dictionary, resource: Resource, node: Node, what: String, how: String) -> Dictionary:
	var others := users_of(resource, node)
	if not others.is_empty():
		out["also_changed_nodes"] = others.slice(0, 20)
		out["shared"] = "%s use%s the same %s, so this changed there, too (undo takes it back). To change '%s' alone, first give it a copy of its own (without that tool: Make Unique (Recursive) in the Inspector), with execute_editor_script: %s" % [
			"'%s'" % others[0] if others.size() == 1 else "%d other nodes" % others.size(), "s" if others.size() == 1 else "", what, get_edited_root().get_path_to(node), how]
	return out


## A shader that does not compile has no parameters for Godot, and saving a scene
## then takes the values of its materials out of the file. Call before scenes are
## saved. {} or an error.
## paths: the scenes that are written.
static var _values_given_up := {}  # material: the code of its shader, when its values were lost with a save the caller asked for
static var _values_going := {}  # path of the scene or of the material: {md5: of its file before that save, materials: as above}
func guard_shader_values(params: Dictionary, paths: Array, done := "Nothing was saved.") -> Dictionary:
	_values_going.clear()
	_take_open_shaders()
	# Without a window Godot does not compile, and keeps the values.
	if DisplayServer.get_name() == "headless":
		return {}
	var broken := {}  # shader -> does not compile
	var lost := {}  # shader path -> names of the values
	var behind := {}  # scenes with such values that are not in front
	var typed: Array[String] = []
	var held_by := _materials_of_open_scenes(paths)
	held_by.merge(_materials_of_edited_files())
	for file_of: String in held_by:
		var materials: Dictionary = held_by[file_of]
		var in_file := ""
		for material: ShaderMaterial in materials:
			var shader := material.shader
			if not _has_no_parameters(shader):
				continue
			var home := material.resource_path.get_slice("::", 0)
			if not home.is_empty() and home != file_of:
				continue  # not in this file
			if not broken.has(shader):
				broken[shader] = not compiles_with_its_file(shader, typed)
			if not broken[shader] or _values_given_up.get(material.get_instance_id(), "") == shader.code.md5_text():
				continue
			if in_file.is_empty():
				in_file = FileAccess.get_file_as_string(file_of) if not file_of.is_empty() else " "
			var held := _parameter_names(shader.code, in_file).filter(func(name: String) -> bool: return material.get_shader_parameter(name) != null)
			if held.is_empty():
				continue
			if optional_bool(params, "drop_shader_values", false):
				if not _values_going.has(file_of):
					_values_going[file_of] = {"md5": FileAccess.get_md5(file_of) if not file_of.is_empty() else "", "materials": {}}
				_values_going[file_of]["materials"][material.get_instance_id()] = shader.code.md5_text()
				continue
			if is_scene_resource_path(file_of) and not is_active_scene_path(file_of):
				behind[file_of] = true
			var file := shader.resource_path if not shader.resource_path.is_empty() else "a shader without a file"
			lost[file] = lost.get(file, []) + held.filter(func(name: String) -> bool: return not name in lost.get(file, []))
	if lost.is_empty():
		return {}
	return error_conflict("%s These shaders do not compile, and as long as that is so, saving takes the values of their materials out of the scene file: %s." % [
		done, "; ".join(lost.keys().map(func(file: String) -> String: return "%s (%s)" % [file, ", ".join(PackedStringArray(lost[file]))]))], {
		"shaders": lost.keys(),
		"suggestion": "Correct the shader first, with edit_shader (it answers with the line of the error) or in its file, then repeat the call. %sTo save all the same and lose these values, call %ssave_scene with drop_shader_values=true%s." % [
			"The shader editor has text that is not saved in %s, and that counts more than the file: finish it there, or close it there without saving. " % ", ".join(typed) if not typed.is_empty() else "",
			"open_scene \"%s\", then " % "\", \"".join(behind.keys()) if not behind.is_empty() else "", ", for each of them" if behind.size() > 1 else ""],
	})


## Call after a save that guard_shader_values() let pass: what it took is gone, so
## it does not stand in the way of the next one. A scene whose file is as it was
## has not been written; sure: one that is known to be saved, under any name.
func shader_values_saved(sure: Array = []) -> void:
	for scene: String in _values_going:
		if scene in sure or (not scene.is_empty() and FileAccess.get_md5(scene) != _values_going[scene]["md5"]):
			_values_given_up.merge(_values_going[scene]["materials"], true)
	_values_going.clear()


## {scene path: {its shader materials}}
func _materials_of_open_scenes(paths: Array) -> Dictionary:
	var out := {}
	var roots: Array = EditorInterface.call("get_open_scene_roots") if EditorInterface.has_method("get_open_scene_roots") else [get_edited_root()]
	for root: Node in roots:
		var path := normalize_project_path(root.scene_file_path) if root != null and not root.scene_file_path.is_empty() else ""
		if root == null or not path in paths or (path.is_empty() and root != get_edited_root()):  # one without a file is saved only when it is in front
			continue
		var materials := {}
		var seen := {}
		for node: Node in [root] + root.find_children("*", "", true, false):
			if node == root or node.owner != null:
				_materials_of_node(node, materials, seen)
		out[path] = out.get(path, {}).merged(materials)
	# Before Godot 4.5 only the scene in front can be asked for. The roots of the
	# others were noted when they were in front.
	for id: int in _edits if not EditorInterface.has_method("get_open_scene_roots") else {}:
		var root := instance_from_id(_edits[id]["root"]) as Node
		var path := str(_edits[id]["path"])
		if root == null or root == get_edited_root() or path.is_empty() or not path in paths:
			continue
		var materials := {}
		var seen := {}
		for node: Node in [root] + root.find_children("*", "", true, false):
			if node == root or node.owner != null:
				_materials_of_node(node, materials, seen)
		out[path] = out.get(path, {}).merged(materials)
	# One that never was. It is as in its file.
	for path: String in paths:
		if out.has(path) or path.is_empty() or not ResourceLoader.exists(path):
			continue
		var packed := load(path) as PackedScene
		if packed == null:
			continue
		var materials := {}
		var seen := {}
		var state := packed.get_state()
		for i in state.get_node_count():
			for j in state.get_node_property_count(i):
				_shader_materials(state.get_node_property_value(i, j), materials, seen)
		out[path] = materials
	return out


## {path: {the material}} of the shader materials that are a file of their own and
## have changes that are not saved: Godot writes them together with any scene,
## whichever uses them. Those that are inside of other resource files are not looked for.
func _materials_of_edited_files() -> Dictionary:
	var out := {}
	for path: String in ResourceFiles.in_memory():
		var material := ResourceLoader.load(path) as ShaderMaterial
		if material == null or not _has_no_parameters(material.shader):
			continue
		var edited: Variant = _is_edited(material)
		if edited == true or (edited == null and _is_not_as_in_file(material, path)):
			out[path] = {material: true}
	return out


## For Godot before 4.6, which does not tell what is edited. While a shader is
## broken, the values are not among the properties of its material.
func _is_not_as_in_file(material: ShaderMaterial, path: String) -> bool:
	var saved := _load_from_disk(path) as ShaderMaterial
	return saved == null or not ResourceFiles.is_same(material, saved) \
		or _parameter_names(material.shader.code, FileAccess.get_file_as_string(path)).any(func(name: String) -> bool:
			return not ResourceFiles.same_content(material.get_shader_parameter(name), saved.get_shader_parameter(name)))


## So it is with one that does not compile, and with one that has none.
func _has_no_parameters(shader: Shader) -> bool:
	return shader != null and not shader is VisualShader and shader.get_shader_uniform_list().is_empty()


func _parameter_names(code: String, in_file: String) -> Array:
	var names := {}
	for found in RegEx.create_from_string("\\buniform\\s+(?:(?:lowp|mediump|highp)\\s+)?\\w+(?:\\s*\\[[^\\]]*\\])?\\s+(\\w+)").search_all(code):
		names[found.get_string(1)] = true
	for found in RegEx.create_from_string("(?m)^(?:shader_parameter|shader_param|shader_uniform|param)/(\\w+) = ").search_all(in_file):
		names[found.get_string(1)] = true
	return names.keys()


func _materials_of_node(node: Node, out: Dictionary, seen: Dictionary) -> void:
	for info: Dictionary in node.get_property_list():
		if info["usage"] & PROPERTY_USAGE_STORAGE and info["type"] in [TYPE_OBJECT, TYPE_ARRAY, TYPE_DICTIONARY]:
			_shader_materials(node.get(info["name"]), out, seen)


func _shader_materials(value: Variant, out: Dictionary, seen: Dictionary) -> void:
	if value is Array:
		for one: Variant in value:
			_shader_materials(one, out, seen)
	elif value is Dictionary:
		_shader_materials((value as Dictionary).values(), out, seen)
	elif value is Resource and not seen.has(value):
		seen[value] = true
		if value is ShaderMaterial:
			out[value] = true
		if value is ArrayMesh:
			for i in (value as ArrayMesh).get_surface_count():
				_shader_materials((value as ArrayMesh).surface_get_material(i), out, seen)
		elif not (value is Image or value is Script or value is Shader or value is Texture or value is PackedScene or value is Animation):
			for info: Dictionary in (value as Resource).get_property_list():
				if info["usage"] & PROPERTY_USAGE_STORAGE and info["type"] in [TYPE_OBJECT, TYPE_ARRAY, TYPE_DICTIONARY]:
					_shader_materials(value.get(info["name"]), out, seen)


func shader_compiles(code: String, path := "") -> bool:
	return ScriptRefresh.EditedResources.shader_compiles(code, path)


## The same for a shader in use. Godot reads one that another program corrected only
## when somebody clicks into its window, so what does not compile is read again first.
## typed: gets the paths of those that have unsaved text in the shader editor.
func compiles_with_its_file(shader: Shader, typed: Array[String] = []) -> bool:
	if not shader_compiles(shader.code, shader.resource_path):
		_read_shader_again(shader, typed, {})
		if not shader_compiles(shader.code, shader.resource_path):
			return false
	if _has_no_parameters(shader) and (shader.code.contains("uniform") or shader.code.contains("include")):
		shader.set_code(shader.code)  # it was compiled when an included file was not there yet
	return true


## Godot writes the text of every tab in the shader editor over its file with the next
## scene. So a tab where nothing was typed gets the text of its file first. The same for
## a shader whose tab was closed: Godot still takes it for "not saved".
func _take_open_shaders() -> void:
	var base := EditorInterface.get_base_control()
	if base == null:
		return
	var seen := {}
	for list: ItemList in base.find_children("*", "ItemList", true, false):
		if EditorInterface.get_file_system_dock().is_ancestor_of(list):
			continue
		for i in list.item_count:
			var path := normalize_project_path(list.get_item_tooltip(i).get_slice("\n", 0).strip_edges())
			if is_shader_resource_path(path) and path.begins_with("res://") and not seen.has(path) and ResourceLoader.has_cached(path) and FileAccess.file_exists(path):
				seen[path] = true
				var text := FileAccess.get_file_as_string(path)
				var tab := shader_editor_tab(path)
				var shown: TextEdit = tab["text"]
				if FileAccess.get_open_error() != OK or shown == null or shown.get_version() != shown.get_saved_version() or shown.text == text.replace("\r\n", "\n"):
					continue
				show_in_shader_editor(tab, text)
				ResourceLoader.load(path).call("set_code", text)  # see script_refresh.gd: "=" leaves a mark
				ResourceFiles.note_shader(path, text)
	var older := ResourceFiles.older_shaders(seen)
	for path: String in older:
		ResourceLoader.load(path).call("set_code", older[path])
		ResourceFiles.note_shader(path, older[path])


## Gives a shader, or an included file, and all that it includes the text of their files.
func _read_shader_again(one: Resource, typed: Array[String], seen: Dictionary) -> void:
	if seen.has(one):
		return
	seen[one] = true
	var path := normalize_project_path(one.resource_path)
	var is_file := is_shader_resource_path(path) and FileAccess.file_exists(path)  # else it is part of a scene
	var text := FileAccess.get_file_as_string(path) if is_file else ""
	if is_file and FileAccess.get_open_error() == OK and (not text.is_empty() or one is ShaderInclude) \
			and text.replace("\r\n", "\n") != str(one.get("code")).replace("\r\n", "\n"):
		var tab := shader_editor_tab(path)
		var shown: TextEdit = tab["text"]
		if tab["open"] and (shown == null or shown.get_version() != shown.get_saved_version()):
			typed.append(path)
		else:
			show_in_shader_editor(tab, text)
			one.call("set_code", text)
	_read_includes_again(str(one.get("code")), path, typed, seen)


## The same for the files that this text of a shader includes. path: of the shader.
func _read_includes_again(code: String, path: String, typed: Array[String], seen: Dictionary) -> void:
	for found in RegEx.create_from_string("(?m)^\\s*#\\s*include\\s*\"([^\"]+)\"").search_all(code):
		var target := found.get_string(1)
		if not target.contains("://"):
			target = path.get_slice("::", 0).get_base_dir().path_join(target)
		target = target.simplify_path()
		if ResourceLoader.has_cached(target):
			_read_shader_again(ResourceLoader.load(target), typed, seen)
		elif not seen.has(target):
			seen[target] = true
			_read_includes_again(FileAccess.get_file_as_string(target), target, typed, seen)


## Helper: unwrap the (possibly multi-)wrapped {"result": ...} envelope returned
## by the game IPC channel. The game writes its own {"result": ...} envelope and
## the transport wraps it again, so consumers must unwrap defensively.
func unwrap_game_result(result: Dictionary) -> Dictionary:
	var payload: Variant = result
	while payload is Dictionary and payload.has("result") and payload["result"] is Dictionary:
		payload = payload["result"]
	return payload if payload is Dictionary else {}


## Shared IPC helper: send a command to the running game and await its response.
## Only one game command may be in flight: the request and response files are
## shared, so two at once would overwrite each other's request and consume each
## other's reply. Static, because each command file has its own instance.
static var _game_command_busy := false
static var _game_command_seq := 0


## Called when the plugin starts. Static state outlives a plugin disable or
## reload; a lock held by a handler that was freed mid-await would otherwise
## block game commands and text writes for the rest of the editor session.
## The failed-save registry is kept: those buffers are still open and still
## hold edits that are not on disk.
static func reset_session_state() -> void:
	_game_command_busy = false
	_text_write_gates.clear()


## give_up: asked while it waits; what it returns, if not empty, is the answer,
## with "sent": "yes" when the game had taken the request by then, "no", or "unknown".
func send_game_command(command: String, params: Dictionary = {}, timeout_sec: float = 5.0, give_up := Callable()) -> Dictionary:
	var ei := get_editor()
	if not ei.is_playing_scene():
		return error(-32000, "No scene is currently playing", {"suggestion": "Use play_scene first"})

	# Wait for any in-flight game command rather than trampling it. One
	# monotonic deadline covers the wait and the command itself: the MCP
	# server's timeout is sized from timeout_sec, so a queued command must not
	# start a fresh full run the caller has already given up on.
	var deadline_ms := Time.get_ticks_msec() + int(timeout_sec * 1000.0)
	var session := _play_session_gen
	while _game_command_busy and Time.get_ticks_msec() < deadline_ms:
		await get_tree().create_timer(0.05).timeout
	var remaining_sec := (deadline_ms - Time.get_ticks_msec()) / 1000.0
	if session != _play_session_gen or not ei.is_playing_scene():
		return error(-32000, "The game stopped while this command was waiting", {"suggestion": "Nothing was sent. Start the game again and retry."})
	if _game_command_busy or remaining_sec < 0.5:
		return error(-32000, "Timed out waiting for another game command to finish", {
			"suggestion": "Retry once it finishes; game commands are serialised because they share one request channel.",
		})

	# Tell the game how long this editor will wait for it. Long-running game
	# operations that inject input (move_to) must finish inside it, or they
	# keep keys held after the caller has already received a timeout.
	var sent_params := params.duplicate()
	# Absolute expiry on the wall clock shared by editor and game: a relative
	# budget would restart whenever the game finally reads the request (a
	# stalled game can pick it up long after it was written).
	sent_params["_mcp_expires_unix"] = Time.get_unix_time_from_system() + remaining_sec
	_game_command_busy = true
	var result := await _send_game_command_locked(command, sent_params, remaining_sec, session, give_up)
	_game_command_busy = false
	return result


func _send_game_command_locked(command: String, params: Dictionary, timeout_sec: float, session: int = -1, give_up := Callable()) -> Dictionary:
	if session < 0:
		session = _play_session_gen
	var ei := get_editor()
	var user_dir := get_game_user_dir()
	var request_path := user_dir + "/mcp_game_request"
	var started := _games_started
	var response_path := user_dir + "/mcp_game_response_%d" % OS.get_process_id()

	# Clean our own stale response (another editor's may be pending there).
	remove_ipc_file_if_owned(response_path)

	# Write request, tagged so a late reply from a command that already timed
	# out is recognised and discarded instead of being read as this one's.
	_game_command_seq += 1
	var request_id := "%d-%d" % [Time.get_ticks_msec(), _game_command_seq]
	var request_data := JSON.stringify({"command": command, "params": params, "request_id": request_id, "editor_pid": OS.get_process_id()})
	var pub_err := await publish_ipc_exclusive(request_path, request_data, Time.get_ticks_msec() + 2000, true, session)
	if pub_err == ERR_UNAVAILABLE:
		return error(-32000, "The game stopped or restarted before this command could be sent", {"suggestion": "Nothing was sent. Retry against the running game."})
	if pub_err == ERR_BUSY:
		return error(-32000, "An earlier game request is still in this user:// directory: another editor's, or one that another program has open", {"suggestion": "Nothing was sent. Retry shortly."})
	if pub_err != OK:
		return error_internal("Could not create game request file: %s" % error_string(pub_err))

	# Poll for response against the monotonic clock: counting timer ticks
	# stretched the wait far past timeout_sec whenever the editor itself was
	# slow (low frame rate, a long script), keeping the command lock held.
	var deadline_ms := Time.get_ticks_msec() + int(timeout_sec * 1000.0)
	# A restart keeps is_playing_scene() true, but the game this request went
	# to is gone and will never answer; stop waiting (and release the lock)
	# as soon as the play session changes.
	var text := ""
	while Time.get_ticks_msec() < deadline_ms:
		await get_tree().create_timer(0.1).timeout
		text = _own_response(response_path, request_id) if started == _games_started else ""
		if not text.is_empty():
			break
		if session != _play_session_gen:
			remove_ipc_file_if_owned(request_path)
			return error(-32000, "The game was restarted before it answered this command")
		if not ei.is_playing_scene():
			remove_ipc_file_if_owned(request_path)
			return error(-32000, "Game stopped during command execution")
		var instead: Dictionary = give_up.call() if give_up.is_valid() else {}
		if not instead.is_empty():
			# Not taken yet: it must not be done later, when nobody waits for it.
			instead["sent"] = "yes" if not (FileAccess.file_exists(request_path) and _ipc_file_owner_pid(request_path) in [0, OS.get_process_id()]) \
				or preload("res://addons/godot_mcp/utils/request_owner.gd").is_taken(request_path, request_data) else "no"
			if instead["sent"] == "no":
				remove_ipc_file_if_owned(request_path)
				if FileAccess.file_exists(request_path):
					instead["sent"] = "unknown"  # another program has it open
			if instead["sent"] != "no":
				# Code that waits in the game would keep the next request waiting, and a
				# request that cannot be removed must not be begun later.
				var given_up := FileAccess.open(user_dir + "/mcp_game_given_up", FileAccess.WRITE)
				if given_up != null:
					given_up.store_string(request_id)
			return instead

	var halted := {}
	if text.is_empty():
		halted = where_game_is_halted()
		# Try to auto-resume the debugger (runtime error may have paused the
		# game), with a fixed 2 s of wall-clock grace.
		if ei.is_playing_scene():
			try_debugger_continue()
			var retry_deadline_ms := Time.get_ticks_msec() + 2000
			while Time.get_ticks_msec() < retry_deadline_ms:
				await get_tree().create_timer(0.1).timeout
				text = _own_response(response_path, request_id) if started == _games_started else ""
				if not text.is_empty():
					break
				if session != _play_session_gen:
					remove_ipc_file_if_owned(request_path)
					return error(-32000, "The game was restarted before it answered this command")

	if text.is_empty():
		if FileAccess.file_exists(request_path) and _ipc_file_owner_pid(request_path) in [0, OS.get_process_id()]:
			remove_ipc_file_if_owned(request_path)
		elif FileAccess.file_exists(response_path) and FileAccess.open(response_path, FileAccess.READ) == null:
			return error(-32000, "The game has answered, but its answer cannot be read: another program has the file open (%s)" % response_path, {
				"suggestion": "The game may have done what you asked already. Look at its state before you repeat the call.",
			})
		return build_timeout_error(timeout_sec, halted)
	remove_ipc_file_if_owned(response_path)

	var parsed = JSON.parse_string(text)
	if parsed == null or not parsed is Dictionary:
		return error_internal("Invalid response JSON from game")

	# Transport bookkeeping, not part of the result.
	parsed.erase("editor_pid")
	parsed.erase("request_id")

	if parsed.has("error"):
		if not halted.is_empty():
			# The answer alone ("expired") does not say why it came so late.
			return error(-32000, "%s. The debugger had stopped the game (%s). It was told to go on." % [str(parsed["error"]).trim_suffix("."), describe_stop(halted)], {
				"stopped_at": halted,
				"suggestion": "Try again. If it stops again, fix the script, then call stop_scene and play_scene.",
			})
		return error(-32000, str(parsed["error"]))

	return success(parsed)


func is_shader_resource_path(path: String) -> bool:
	var ext := path.get_extension().to_lower()
	return ext == "gdshader" or ext == "gdshaderinc" or ext == "shader"


func is_text_resource_open_in_script_editor(path: String) -> bool:
	var target := normalize_project_path(path)
	if target.is_empty():
		return false
	if is_shader_resource_path(target) and shader_editor_tab(target)["open"]:
		return true
	var script_editor := EditorInterface.get_script_editor()
	if script_editor == null:
		return false
	for open_resource in script_editor.get_open_scripts():
		if open_resource is Resource:
			var resource_path := normalize_project_path((open_resource as Resource).resource_path)
			if paths_match(resource_path, target):
				return true
	return false


## Is this shader open in the shader editor, and where is its text? {open, text: a
## TextEdit or null}. Godot writes that text into the file when it saves a scene.
## There is no API for it: the list beside the tabs has the paths.
func shader_editor_tab(path: String) -> Dictionary:
	var out := {"open": false, "text": null}
	var base := EditorInterface.get_base_control()
	if base == null:
		return out
	for list: ItemList in base.find_children("*", "ItemList", true, false):
		if EditorInterface.get_file_system_dock().is_ancestor_of(list):
			continue  # its files have the same tooltips
		for i in list.item_count:
			# "res://a.gdshader", perhaps with more lines below it
			var shown := list.get_item_tooltip(i).get_slice("\n", 0).strip_edges()
			var is_it := normalize_project_path(shown) == path or (OS.get_name() in ["Windows", "macOS"] and paths_match(normalize_project_path(shown), path))
			if not is_shader_resource_path(shown) or not is_it:
				continue
			var index: int = list.get_item_metadata(i) if list.get_item_metadata(i) is int else i
			var parent := list.get_parent()
			while parent != null and parent != base:
				for tabs: TabContainer in parent.find_children("*", "TabContainer", true, false):
					if tabs.find_children("*", "ShaderTextEditor", true, false).is_empty() or index >= tabs.get_tab_count():
						continue
					out["open"] = true
					var texts := tabs.get_tab_control(index).find_children("*", "CodeEdit", true, false)
					out["text"] = texts[0] if not texts.is_empty() else null
					return out
				parent = parent.get_parent()
	return out


## Replaces the text of such a tab. Godot writes it into the file with the next scene.
## Call it before the code of the shader is set: Godot gives that the text of the tab.
func show_in_shader_editor(tab: Dictionary, content: String) -> void:
	var text: TextEdit = tab["text"]
	if text == null:
		return
	var plain := content.replace("\r\n", "\n")
	if text.text != plain:
		var line := text.get_caret_line()
		text.text = plain
		text.set_caret_line(mini(line, text.get_line_count() - 1))
	text.tag_saved_version()


## Would this text of the shader editor be lost with another one in its place? Not when
## nobody typed, also when another program has written the file since.
func _is_only_in_tab(text: TextEdit, path: String) -> bool:
	var in_file := FileAccess.get_file_as_string(path)
	return FileAccess.get_open_error() != OK or (text.get_version() != text.get_saved_version() and text.text != in_file.replace("\r\n", "\n"))


func guard_text_resource_write(path: String, force: bool) -> Dictionary:
	if not force and is_shader_resource_path(path):
		var tab := shader_editor_tab(normalize_project_path(path))
		var known: bool = tab["text"] != null
		if tab["open"] and (not known or _is_only_in_tab(tab["text"], path)):
			return error_conflict("Nothing was written. '%s' is open in the shader editor, %s." % [normalize_project_path(path), "with changes that are not saved" if known else "and its text there cannot be read"], {
				"path": normalize_project_path(path),
				"unsaved_edits": true if known else null,
				"suggestion": "Ask the user to save it or to close it there, then repeat the call. Or pass force=true: %s." % (
					"the text in the shader editor is then replaced, and the unsaved changes with it (Ctrl+Z there brings them back)" if known else "what is typed there is then lost, or written over the file with the next scene"),
			})
		return {}
	if not force and is_text_resource_open_in_script_editor(path):
		return error_conflict(
			"Refusing to write open text resource '%s' outside the script editor state" % normalize_project_path(path),
			{
				"path": normalize_project_path(path),
				"suggestion": "Close the file in Godot's script editor or pass force=true to overwrite it deliberately.",
			}
		)
	return {}


## Marks the edited scene dirty after a change that bypassed undo/redo.
##
## Godot 4.6 added EditorInterface.set_object_edited()/is_object_edited(), but
## they only toggle a per-object "edited" flag: measured on 4.7.2, calling
## set_object_edited(scene_root, true) leaves get_unsaved_scenes() empty,
## while mark_scene_as_unsaved() adds the scene to it. The flag therefore does
## not make the scene savable-dirty, so this helper keeps using
## mark_scene_as_unsaved() on every version.
func mark_current_scene_unsaved() -> void:
	if EditorInterface.has_method("mark_scene_as_unsaved"):
		EditorInterface.mark_scene_as_unsaved()
	var id := _edited_history_id()
	if _edits.has(id):
		_edits[id]["saved"] = -1


## What Godot forgets: when a scene comes to the front and one that it uses was
## saved meanwhile, Godot builds the instances in it anew and clears its Undo
## history, and with that also the mark for unsaved changes. The changes are still
## in the tree, but save_all, "save before running" and closing the tab then pass
## them over. So the version of each history is noted (history id -> {path, root,
## saved: version when last saved, -1 when only Godot knows of a change, now}):
## a rebuilt scene has a new root and the same history, one that was loaded again
## from its file has a new history.
static var _edits := {}


func _edited_history_id() -> int:
	var root := get_edited_root()
	return EditorInterface.get_editor_undo_redo().get_object_history_id(root) if root != null else -1


## Notes the scene in front, and puts a lost mark back.
func keep_unsaved_mark() -> void:
	var id := _edited_history_id()
	if id <= 0:
		return
	var root := get_edited_root()
	var version := EditorInterface.get_editor_undo_redo().get_history_undo_redo(id).get_version()
	var path := normalize_project_path(root.scene_file_path) if not root.scene_file_path.is_empty() else ""
	var marked: bool = EditorInterface.has_method("get_unsaved_scenes") and path in Array(EditorInterface.call("get_unsaved_scenes")).map(func(one: String) -> String: return normalize_project_path(one))
	if not _edits.has(id):
		# A history that has something to undo is not one that was just opened.
		var fresh := not marked and not EditorInterface.get_editor_undo_redo().get_history_undo_redo(id).has_undo()
		_edits[id] = {"path": path, "root": root.get_instance_id(), "saved": version if fresh else -1, "now": version}
		return
	var noted: Dictionary = _edits[id]
	var rebuilt: bool = noted["root"] != root.get_instance_id()
	if rebuilt and noted["saved"] != noted["now"] and not marked:
		EditorInterface.mark_scene_as_unsaved()
		noted["saved"] = -1
	elif marked and noted["saved"] == version:
		noted["saved"] = -1
	elif version < noted["saved"]:
		# Undone to before the save. Another change would have the same number.
		noted["saved"] = -1
	noted["path"] = path
	noted["root"] = root.get_instance_id()
	noted["now"] = version


func _note_saved(path: String) -> void:
	keep_unsaved_mark()
	for id: int in _edits:
		if _edits[id]["path"] == path:
			_edits[id]["saved"] = _edits[id]["now"]


## ── Version-gated editor APIs ─────────────────────────────────────────────
## Several editor queries only exist on newer Godot versions. The addon must
## still parse on 4.5, so these are always reached through has_method()/call()
## rather than referenced statically: a static call to a method the running
## engine lacks is a parse error that takes down the whole command file.

func get_godot_version_string() -> String:
	return str(Engine.get_version_info().get("string", "unknown"))


## Error for a tool whose editor API is newer than the running Godot.
## -32601 matches the router's "method not found": the capability does not
## exist here, which is different from a bad parameter or a failed call.
func error_requires_godot(tool_name: String, min_version: String) -> Dictionary:
	var running := get_godot_version_string()
	return error(-32601, "%s requires Godot %s+ (running %s)" % [tool_name, min_version, running], {
		"required_version": min_version,
		"running_version": running,
	})


## Paths of open scenes with unsaved changes (EditorInterface.get_unsaved_scenes,
## Godot 4.7+). Returns null when this Godot cannot tell; null means unknown,
## never "nothing is unsaved".
func get_unsaved_scene_paths() -> Variant:
	keep_unsaved_mark()
	if not EditorInterface.has_method("get_unsaved_scenes"):
		return null
	var paths: Array = []
	for scene_path: String in EditorInterface.call("get_unsaved_scenes"):
		paths.append(normalize_project_path(scene_path) if not scene_path.is_empty() else scene_path)
	return paths


## The open scenes that have unsaved changes, or all of them when this Godot does
## not tell.
func unsaved_or_all_open_scenes() -> Array:
	var paths: Variant = get_unsaved_scene_paths()
	if paths == null:
		var editor: Node = load("res://addons/godot_mcp/commands/editor_commands.gd").new()
		paths = editor.call("_unsaved_scenes_from_tabs")
		editor.free()
	return paths if paths is Array else Array(get_open_scene_paths())


## Paths of scripts whose script-editor buffer holds unsaved edits
## (ScriptEditor.get_unsaved_files, Godot 4.7+). Returns null when this Godot
## cannot tell. Older versions have no reliable way to ask: the only signal
## is the "(*)" decoration in the script list UI, which is not an API.
func get_unsaved_script_paths() -> Variant:
	var script_editor := EditorInterface.get_script_editor()
	if script_editor == null or not script_editor.has_method("get_unsaved_files"):
		return null
	var paths: Array = []
	for file_path: String in script_editor.call("get_unsaved_files"):
		paths.append(normalize_project_path(file_path) if not file_path.is_empty() else file_path)
	return paths


## true / false when the script editor can say whether `path` has unsaved
## buffer edits (Godot 4.7+), null when it cannot.
func is_script_unsaved_in_editor(path: String) -> Variant:
	var unsaved: Variant = get_unsaved_script_paths()
	if unsaved == null:
		return null
	var target := normalize_project_path(path)
	for unsaved_path: String in unsaved:
		if paths_match(unsaved_path, target):
			return true
	return false


## Reloads the script editor's open buffers from disk
## (ScriptEditor.reload_open_files, Godot 4.7+). Returns false when the API
## is missing. Measured on 4.7.2: only buffers WITHOUT unsaved edits are
## refreshed; a modified buffer keeps its content.
## Pairs each open script tab's editor with its Script, as
## [{"editor": ScriptEditorBase, "script": Script, "path": String}].
##
## get_open_script_editors() also returns TextEditor tabs (JSON, .txt, .cfg…)
## while get_open_scripts() lists Scripts only, so pairing the two arrays by
## index shifted every script after a text tab onto the wrong editor. Only
## ScriptTextEditor tabs edit Scripts, in the same order as
## get_open_scripts(). If the counts still disagree, nothing is paired rather
## than risking a wrong attribution.
func get_open_script_editor_pairs() -> Array:
	var script_editor := EditorInterface.get_script_editor()
	if script_editor == null:
		return []
	var editors: Array = []
	for e in script_editor.get_open_script_editors():
		if e != null and e.get_class() == "ScriptTextEditor":
			editors.append(e)
	var scripts: Array = script_editor.get_open_scripts()
	if editors.size() != scripts.size():
		return []
	var pairs: Array = []
	for i in scripts.size():
		var script: Variant = scripts[i]
		var path := ""
		if script is Resource:
			path = (script as Resource).resource_path
		pairs.append({"editor": editors[i], "script": script, "path": path})
	return pairs


## Buffers whose save was verified to have FAILED, as {path: md5 of the
## buffer text at that time}. Godot clears the modified flag anyway, so from
## then on nothing in the engine protects those edits: a reload (auto reload
## on external change, reload_open_files) would replace them with the older
## disk contents. Static so every command file sees the same registry.
static var _failed_save_buffers := {}


## Scenes whose last save_all verifiably failed, with the file's md5 at the
## time: {path: md5}. An entry lasts until the file changes on disk.
static var _failed_scene_saves := {}


## Drops failed-save records that no longer apply: the scene was closed
## (its edits discarded) or its file changed on disk.
func _prune_failed_scene_saves() -> void:
	var open_now: Array = []
	for op in EditorInterface.get_open_scenes():
		open_now.append(normalize_project_path(str(op)))
	for sp: String in _failed_scene_saves.keys():
		if not open_now.has(normalize_project_path(sp)) or not FileAccess.file_exists(sp) or FileAccess.get_md5(sp) != _failed_scene_saves[sp]:
			_failed_scene_saves.erase(sp)


## The open scenes as the editor last read or wrote their files: {path: hash}.
## Static like _failed_scene_saves; scene_commands.gd keeps it up to date.
static var _scene_files := {}
static var _noted_scenes := false
static var _scene_times := {}  # path -> time of the file at that moment
## Set while reload_plugin switches the plugin off and on.
static var _plugin_reloads := false


## Notes scenes that were opened since the last look, and forgets closed ones.
func note_open_scenes() -> void:
	var open_now := get_open_scene_paths()
	# When the plugin starts, a file may have changed while its scene was edited.
	var too_late: Array = unsaved_or_all_open_scenes() if not _noted_scenes else []
	_noted_scenes = true
	for path: String in _scene_files.keys():
		if path not in open_now:
			_scene_files.erase(path)
	for path in open_now:
		if not _scene_files.has(path) and FileAccess.file_exists(path):
			_note_scene_file(path)
			if path in too_late:
				_scene_times.erase(path)


func _note_scene_file(path: String) -> void:
	var content := _scene_file_hash(path)
	if content.is_empty():
		_scene_files.erase(path)  # held by another program for a moment: looked at again
	else:
		_scene_files[path] = content
		_scene_times[path] = FileAccess.get_modified_time(path)


## Empty when the file cannot be read. Other line ends, as Git makes them, are
## no change, and neither are more or fewer of them at the end of the file.
func _scene_file_hash(path: String) -> String:
	if path.get_extension().to_lower() != "tscn":
		return FileAccess.get_md5(path)
	var text := FileAccess.get_file_as_string(path)
	return "" if FileAccess.get_open_error() != OK else text.replace("\r\n", "\n").rstrip("\n").md5_text()


static var _scene_stamps := {}  # path -> [time and size of the file, true when it is old enough to tell a change by them, its hash]


## The same, for every call of a tool: a large file is not read again while it looks
## as it did. Before a save, use _scene_file_hash().
func _scene_file_hash_now(path: String) -> String:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return ""
	var stamp := [FileAccess.get_modified_time(path), file.get_length()]
	file.close()
	var seen: Array = _scene_stamps.get(path, [])
	if not seen.is_empty() and seen[0] == stamp and seen[1]:
		return seen[2]
	var content := _scene_file_hash(path)
	# Times are whole seconds: a second change can have the same one.
	_scene_stamps[path] = [stamp, Time.get_unix_time_from_system() - stamp[0] > 2.0, content]
	return content


## Did another program change the file of this open scene since the editor read or
## wrote it? sure: read the file, whatever its time is. False when nobody can tell.
func is_scene_changed_outside(path: String, sure: bool = false) -> bool:
	if not _scene_files.has(path) or not FileAccess.file_exists(path):
		return false
	var content := _scene_file_hash(path) if sure else _scene_file_hash_now(path)
	return not content.is_empty() and content != _scene_files[path]


## With any scene Godot also saves the scripts that are open, and with a script
## that is saved inside a scene it writes that whole scene.
func scenes_with_open_scripts() -> Array[String]:
	var open_now := get_open_scene_paths()
	var paths: Array[String] = []
	for pair: Dictionary in get_open_script_editor_pairs():
		var path := normalize_project_path(str(pair["path"]).get_slice("::", 0))
		if str(pair["path"]).contains("::") and path in open_now and path not in paths:
			paths.append(path)
	return paths


## Those of these open scenes whose file another program changed since the
## editor read or wrote it. A file that is gone has nothing to lose.
func scenes_changed_outside(paths: Array) -> Array[String]:
	note_open_scenes()
	var changed: Array[String] = []
	for path: String in paths:
		if path in changed or not _scene_files.has(path) or not FileAccess.file_exists(path):
			continue
		var content := _scene_file_hash(path)
		if content.is_empty():
			# A virus scanner holds a file that was just written for a moment.
			OS.delay_msec(150)
			content = _scene_file_hash(path)
		if content != _scene_files[path]:
			changed.append(path)
	return changed


func error_changed_outside(paths: Array[String]) -> Dictionary:
	for path in paths:
		if _scene_file_hash(path).is_empty():
			return error(-32000, "'%s' cannot be read at the moment, so it is not known whether another program changed it. Nothing was saved." % path, {
				"suggestion": "Another program may hold the file. Repeat the call in a few seconds.",
			})
	return error_conflict("%s changed outside the editor since the editor loaded or saved %s. Saving would write over that change, so nothing was saved." % [
		", ".join(paths.map(func(path: String) -> String: return "'%s'" % path)) + (" was" if paths.size() == 1 else " were"), "it" if paths.size() == 1 else "them",
	], {
		"changed_outside": paths,
		"suggestion": "%s Then %srepeat the call." % [ways_for_changed_scenes(paths), "" if get_edited_root() == null or paths.all(is_active_scene_path) else "open_scene \"%s\" and " % get_edited_root().scene_file_path],
	})


static var _scenes_not_taken := {}  # scene -> [hash of the file that could not be loaded, when to try again, why, {file it uses: _stamp_of() it}]
static var _cannot_load := {}  # scene in the above without unsaved changes, and it is not because Godot is busy -> true


## What can be done about these open scenes, whose files are newer. It names
## open_scene, because every mode of the server has that, and all the scenes:
## save_scene saves only the one in front.
func ways_for_changed_scenes(paths: Array) -> String:
	var edited := unsaved_or_all_open_scenes() + _failed_scene_saves.keys()
	var out: PackedStringArray = []
	for path: String in paths:
		if path in edited:
			continue
		if _scenes_not_taken.has(path) and _scenes_not_taken[path][0] == _scene_file_hash_now(path):
			out.append("%s To lose the file instead: open_scene \"%s\", then save_scene with discard_outside_changes=true." % [_scenes_not_taken[path][2], path])
		else:
			out.append("open_scene \"%s\" loads the file again." % path)
	var rest := paths.filter(func(path: String) -> bool: return path in edited)
	if not rest.is_empty():
		var which := ", then ".join(rest.map(func(path: String) -> String: return "\"%s\"" % path))
		out.append("The changes in the editor that are not saved can be the user's: ask before you lose them. To take the file and lose them: open_scene %s with discard_unsaved=true. To keep them and lose the change in the file: %ssave_scene with discard_outside_changes=true%s." % [
			which, "" if rest.size() == 1 and is_active_scene_path(rest[0]) else "open_scene %s, then " % ("\"%s\"" % rest[0] if rest.size() == 1 else "each of them"), "" if rest.size() == 1 else ", one after the other"])
	return " ".join(out)


## Call right before Godot saves scenes, with the parameters of the tool. {} when no
## resource file loses what another program wrote into it, {error}, or {note} when
## the caller has chosen one of the two versions. done: what the error says.
func guard_resource_files(params: Dictionary, done: String = "Nothing was saved.") -> Dictionary:
	ScriptRefresh.heal(open_scene_roots())
	take_outside_files(true)
	var take := optional_bool(params, "take_outside_changes", false)
	# Both: keep the editor's scenes, and take the resource files.
	var keep := optional_bool(params, "discard_outside_changes", false) and not take
	var found := ResourceFiles.chosen(take) if take or keep else ResourceFiles.blocking()
	if found.is_empty():
		return {}
	var left := {}
	var chosen: PackedStringArray = []
	for path: String in found:
		if take and ResourceFiles.take_file(path):
			chosen.append(path)
			continue
		if keep and ResourceFiles.was_named(path):  # nobody chooses for a file unseen
			# Godot would write it, too, but does not tell when it does not.
			var failed := save_resource_checked(ResourceLoader.load(path), path)
			if not failed.is_empty():
				return failed
			note_written(path)
			ResourceFiles.note_written(path)
			chosen.append(path)
			continue
		if ResourceFiles.blocking().has(path):
			left[path] = ResourceFiles.blocking()[path]
	ResourceFiles.note_named_in_answer(left.keys().slice(0, 20))  # those that the error lists
	if left.is_empty():
		return {"note": ("The editor took what another program had written into %s; the changes in the editor are gone." if take else "What another program had written into %s was replaced by the editor's version.") % ResourceFiles.names(Array(chosen))} if not chosen.is_empty() else {}
	var parts: PackedStringArray = []
	var of := func(reason: String) -> Array: return left.keys().filter(func(path: String) -> bool: return left[path] == reason)
	var broken: Array = of.call(ResourceFiles.UNREADABLE)
	if not broken.is_empty():
		parts.append("Godot cannot read %s as another program left it" % ResourceFiles.names(broken))
	var unread: Array = of.call(ResourceFiles.REFERENCES)
	if not unread.is_empty():
		var missing: Array = []
		for path: String in unread.slice(0, 20):
			for file: String in ResourceFiles.missing_references(path, _load_from_disk(path)):
				if not file in missing:
					missing.append(file)
		parts.append("another program changed %s, and there it names %s, which Godot cannot read" % [ResourceFiles.names(unread), ResourceFiles.names(missing)])
	var both: Array = of.call(ResourceFiles.BOTH)
	if not both.is_empty():
		parts.append("%s changed both in the editor and by another program (that can be you, with your own file tools)" % (ResourceFiles.names(both) + (" was" if both.size() == 1 else " were")))
	var differences: PackedStringArray = []
	for path: String in both.slice(0, 3):
		differences.append("%s: %s" % [path, differences_text(path)])
	var help: PackedStringArray = []
	var why := left.values()
	if ResourceFiles.UNREADABLE in why:
		help.append("Correct the file (get_editor_errors names the line).")
	if ResourceFiles.REFERENCES in why:
		help.append("Put the missing files there, or call wait_for_import for new ones (without that tool: reload_project).")
	help.append("Then repeat the call. Or save_scene with discard_outside_changes=true writes the editor's version over the file." if not ResourceFiles.BOTH in why else HOW_TO_KEEP_BOTH)
	var data := {
		"changed_outside": left.keys().slice(0, 20),
		"suggestion": " ".join(help),
	}
	if left.size() > 20:
		data["changed_outside_count"] = left.size()
	return error_conflict("%s Godot writes changed resource files together with the scenes, and that would destroy what is in the file: %s. %s" % [done, "; ".join(parts), "; ".join(differences)], data)


## Gives the editor what only another program has changed, in resource files and in the
## scripts that these need. Returns the resource files.
func take_outside_files(before_save: bool = false) -> Array[String]:
	var taken := ResourceFiles.look(true, before_save)
	var waiting := ResourceFiles.waiting_for_scripts()
	if not waiting.is_empty() and not refresh_scripts(waiting)["read"].is_empty():
		taken.append_array(ResourceFiles.look(true, before_save))
	return taken


## Reads the scripts again that these files (scenes, resources, scripts) use and that
## another program has changed. {read: [paths], not_read: {path: why}}
func refresh_scripts(files: Array) -> Dictionary:
	var out := {"read": [], "not_read": {}}
	var used := ScriptRefresh.closure(files)
	for path: String in used:
		if is_shader_resource_path(path) and ResourceLoader.has_cached(path):
			var why := _read_shader_of_file(ResourceLoader.load(path) as Shader)
			if why == "read":
				out["read"].append(path)
			elif not why.is_empty():
				out["not_read"][path] = why
	var changed := ScriptRefresh.changed_in(used)
	for script: GDScript in ScriptRefresh.scripts_in(used):
		if not changed.has(script) and _may_be_broken(script):
			changed[script] = script.source_code
	if changed.is_empty():
		return out
	var typing := scripts_with_typing()
	var roots := open_scene_roots()
	var unseen := _scripts_at_work_unseen()
	for all: bool in [false, true]:
		for script: GDScript in changed.keys():
			var path := script.resource_path
			if path in typing:
				out["not_read"][path] = "the script editor has changes of it that are not saved"
			elif script.is_tool() and path in unseen:
				out["not_read"][path] = "it is a @tool script, and a scene that uses it is open in a tab that has not been in front yet"
			else:
				continue
			changed.erase(script)
		var mark := _output_lines()
		var failed := ScriptRefresh.read(changed, roots)
		# Not changed themselves, but they do not compile with what was read.
		var others := failed.filter(func(script: GDScript) -> bool: return not changed.has(script))
		for script: GDScript in others:
			if script.resource_path in used:
				out["not_read"][script.resource_path] = "it does not compile"
				note_compiled(script.resource_path, false, [])
		for script: GDScript in changed:
			var path := script.resource_path
			if script in failed:
				out["not_read"][path] = "it does not compile"
				note_compiled(path, false, [])
			else:
				out["not_read"].erase(path)
				out["read"].append(path)
				note_compiled(path, true, mark)
		if all or failed.is_empty():
			break
		# They may need another one that was changed, too.
		var more := ScriptRefresh.changed_in(ScriptRefresh.in_memory())
		if more.size() <= failed.size() - others.size():
			break
		changed = more
		for script: GDScript in others:
			if not changed.has(script):
				changed[script] = script.source_code
	return out


## The same for a shader: "read" when Godot has the new text now, "" when it had it, or
## why not.
func _read_shader_of_file(shader: Shader) -> String:
	if shader == null:
		return ""
	var path := normalize_project_path(shader.resource_path)
	var before := shader.code
	var text := FileAccess.get_file_as_string(path)
	var typed: Array[String] = []
	if FileAccess.get_open_error() == OK and text.replace("\r\n", "\n") != before.replace("\r\n", "\n"):
		_read_includes_again(text, path, typed, {})  # the new text can need the new text of these
		if not shader_compiles(text, path):
			return "it does not compile"
	elif DisplayServer.get_name() != "headless" and _has_no_parameters(shader) and (before.contains("uniform") or before.contains("include")) and not compiles_with_its_file(shader, typed) and typed.is_empty():
		return "it does not compile"  # Godot has read the text of the file by itself
	_read_shader_again(shader, typed, {})
	return "the shader editor has changes of %s that are not saved" % ("it" if path in typed else ", ".join(typed)) if not typed.is_empty() else "read" if shader.code != before else ""


func _has_text_of_file(path: String) -> bool:
	var shader := ResourceLoader.load(path) as Shader if ResourceLoader.has_cached(path) else null
	return shader != null and shader.code.replace("\r\n", "\n") == FileAccess.get_file_as_string(path).replace("\r\n", "\n")


## Godot does not know the parameters of such a shader, whoever broke it. Only for the
## materials that are written with this file.
func _broken_shaders_of(resource: Resource, path: String) -> Array:
	var materials := {}
	_shader_materials(resource, materials, {})
	var shaders := {}
	for material: ShaderMaterial in materials:
		var home := material.resource_path.get_slice("::", 0)
		if material.shader != null and not material.shader is VisualShader and (home.is_empty() or normalize_project_path(home) == normalize_project_path(path)):
			shaders[material.shader] = true
	return shaders.keys().filter(func(shader: Shader) -> bool: return not compiles_with_its_file(shader))


## Godot has the text of the file, but does it compile? It may have read that by itself.
func _may_be_broken(script: GDScript) -> bool:
	var path := script.resource_path
	if _broken_scripts.has(path):
		return true
	var editor_start := Time.get_unix_time_from_system() - Time.get_ticks_msec() / 1000.0
	# An @abstract one cannot be instantiated either.
	return (not script.can_instantiate() if script.is_tool() else FileAccess.get_modified_time(path) >= editor_start) and _compiled_texts.get(path, "") != FileAccess.get_md5(path)


## "res://a.gd (it does not compile)"
func scripts_not_read_text(not_read: Dictionary) -> String:
	return ", ".join(PackedStringArray(not_read.keys().slice(0, 5).map(func(path: String) -> String: return "%s (%s)" % [path, not_read[path]])))


const HOW_TO_READ_SCRIPTS := "Correct that file: get_editor_errors names the line, validate_script checks a script, and edit_shader answers with the first mistake in a shader. If the script editor or the shader editor has changes of it, save them there or close it. Then repeat the call."


## Call before a scene is opened or read again. Godot leaves out the values of fields
## that it does not know, and the next save takes them out of the file. {} or {error},
## or {note} when a script is not up to date, but no value depends on it. only_shown: the
## scene has a tab, and Godot shows that without reading the file.
func guard_scene_scripts(path: String, done: String, only_shown := false) -> Dictionary:
	var not_read: Dictionary = refresh_scripts([path])["not_read"]
	if only_shown:
		for file: String in not_read.keys():
			if is_shader_resource_path(file) and _has_text_of_file(file):
				not_read.erase(file)
	if not_read.is_empty():
		return {}
	var values := ScriptRefresh.values_without_field(path, not_read.keys())
	if values.is_empty() or _not_read_for(values, not_read, path).is_empty():
		return {"note": "Godot does not use the text that is in the file now: %s." % scripts_not_read_text(not_read)}
	not_read = _not_read_for(values, not_read, path)
	return error_conflict("%s Godot has no field for these values of '%s': %s. The reason is %s. The next save would take them out of the file." % [done, path, ResourceFiles.names(values), scripts_not_read_text(not_read)], {
		"suggestion": HOW_TO_READ_SCRIPTS,
	})


## Tells later whether a file is another one, without reading it each time. Times are
## whole seconds: only for a file that has just been written its text counts, too.
func _stamp_of(path: String) -> Array:
	var file := FileAccess.open(path, FileAccess.READ) if FileAccess.file_exists(path) else null
	if file == null:
		return []
	var time := FileAccess.get_modified_time(path)
	return [time, file.get_length(), FileAccess.get_md5(path) if absf(Time.get_unix_time_from_system() - time) < 3.0 else ""]


func _is_as_stamped(path: String, stamp: Array) -> bool:
	var file := FileAccess.open(path, FileAccess.READ) if FileAccess.file_exists(path) else null
	if file == null or stamp.is_empty():
		return file == null and stamp.is_empty()
	return stamp[0] == FileAccess.get_modified_time(path) and stamp[1] == file.get_length() and (stamp[2] == "" or stamp[2] == FileAccess.get_md5(path))


## The files that this text of a shader includes, and what those include.
func included_by(code: String, path: String, seen := {}) -> Array:
	for found in RegEx.create_from_string("(?m)^\\s*#\\s*include\\s*\"([^\"]+)\"").search_all(code):
		var target := found.get_string(1)
		if not target.contains("://"):
			target = path.get_slice("::", 0).get_base_dir().path_join(target)
		target = target.simplify_path()
		if not seen.has(target):
			seen[target] = true
			if FileAccess.file_exists(target):
				included_by(FileAccess.get_file_as_string(target), target, seen)
	return seen.keys()


## A value for a shader. Godot reads the names of older versions, too: param/,
## shader_param/ and shader_uniform/.
func is_shader_value(field: String) -> bool:
	return ["shader_parameter/", "param/", "shader_uniform/"].any(func(part: String) -> bool: return field.contains(part))


## Those of the files that were not read that can be why these values of `path` are not
## known. A shader gives only shader values, and only to its own material.
func _not_read_for(values: Array, not_read: Dictionary, path: String) -> Dictionary:
	var own: Array = ScriptRefresh.EditedResources.shaders_with(path, values.filter(is_shader_value))
	var out := {}
	for file: String in not_read:
		if not is_shader_resource_path(file) or file in own:
			out[file] = not_read[file]
	return out


## The roots of the open scenes. Before Godot 4.5 only of those that were in front.
func open_scene_roots() -> Array:
	if EditorInterface.has_method("get_open_scene_roots"):
		return Array(EditorInterface.call("get_open_scene_roots")).filter(func(root: Variant) -> bool: return is_instance_valid(root))
	var out: Array = [get_edited_root()] if get_edited_root() != null else []
	for id: int in _edits:
		var root := instance_from_id(_edits[id]["root"]) as Node
		if root != null and not root in out:
			out.append(root)
	return out


## The scripts of open scenes that open_scene_roots() does not have.
func _scripts_at_work_unseen() -> Array:
	if EditorInterface.has_method("get_open_scene_roots"):
		return []
	var known := open_scene_roots().map(func(root: Node) -> String: return normalize_project_path(root.scene_file_path) if not root.scene_file_path.is_empty() else "")
	return ScriptRefresh.closure(get_open_scene_paths().filter(func(path: String) -> bool: return not path in known)).filter(func(path: String) -> bool: return path.get_extension().to_lower() == "gd")


## The scripts whose tab has typing that is not on the disk. Godot lists them from
## 4.7 on; the text field itself knows in every version.
func scripts_with_typing() -> Array:
	var out: Array = get_protected_unsaved_buffers()
	var listed: Variant = get_unsaved_script_paths()
	if listed is Array:
		out = out + listed
	for pair: Dictionary in get_open_script_editor_pairs():
		var field: Control = (pair["editor"] as ScriptEditorBase).get_base_editor()
		if field is TextEdit and (field as TextEdit).get_version() != (field as TextEdit).get_saved_version():
			out.append(normalize_project_path(pair["path"]))
	return out


func _saves_before_play() -> bool:
	var setting := "run/auto_save/save_before_running"
	var settings := EditorInterface.get_editor_settings()
	return not settings.has_setting(setting) or bool(settings.get_setting(setting))


## The scenes that Godot writes before it starts a game. None when the user has switched it off.
func scenes_saved_before_play() -> Array:
	if not _saves_before_play():
		return []
	# Before Godot 4.5 all open scenes are written, also those without a change, and
	# before 4.7 the one in front.
	var written := unsaved_or_all_open_scenes() if Engine.get_version_info().hex >= 0x040500 else get_open_scene_paths()
	if Engine.get_version_info().hex < 0x040700 and get_edited_root() != null:
		written.append(normalize_project_path(get_edited_root().scene_file_path))
	return written


## The same for a game that is about to start.
func guard_save_before_play() -> Dictionary:
	if not _saves_before_play():
		return {}
	var written := scenes_saved_before_play()
	var changed := scenes_changed_outside(written)
	if not changed.is_empty():
		return error_conflict("The game was not started: Godot saves the open scenes before that, and %s changed outside the editor since the editor loaded or saved %s. That change would be lost." % [
			", ".join(changed.map(func(path: String) -> String: return "'%s'" % path)), "it" if changed.size() == 1 else "them",
		], {
			"changed_outside": changed,
			"suggestion": ways_for_changed_scenes(changed) + " Then start the game again.",
		})
	var values := guard_shader_values({}, written + [""], "The game was not started, because Godot saves the scenes before that.")
	return values if not values.is_empty() else guard_resource_files({}, "The game was not started.")


## Remembers that saving these scripts failed while their buffers held the
## current text (see _failed_save_buffers).
func record_failed_script_saves(paths: Array) -> void:
	for p in paths:
		var path := normalize_project_path(str(p))
		var buffer: Variant = get_script_buffer_text(path)
		if buffer is String:
			_failed_save_buffers[path] = (buffer as String).md5_text()


## Call right before any save that may also write script buffers (including
## starting a game, which saves first when "save before running" is on)
## (Godot's
## scene save runs the script editor's save): registers every buffer whose
## edits are not on disk as protected, because a failed write clears
## Godot's modified flag and a later reload would then replace the edits.
## Buffers that do get written drop out of the registry on their own.
func protect_script_buffers_before_save() -> void:
	var to_protect: Array = get_buffers_differing_from_disk()
	var unsaved: Variant = get_unsaved_script_paths()
	if unsaved is Array:
		for s in unsaved:
			if not str(s).contains("::") and not to_protect.has(s):
				to_protect.append(s)
	record_failed_script_saves(to_protect)


## Scripts whose buffers still hold edits from a failed save. Protection
## lasts until the buffer matches disk (the edits were saved) or the script
## is closed. Further edits do not end it: undo can return the buffer to the
## text Godot wrongly marked as saved, and edits on top are just as unsaved.
func get_protected_unsaved_buffers() -> Array:
	var out: Array = []
	var differing := get_buffers_differing_from_disk()
	for path: String in _failed_save_buffers.keys():
		var buffer: Variant = get_script_buffer_text(path)
		if buffer is String and differing.has(path):
			out.append(path)
		else:
			_failed_save_buffers.erase(path)
	return out


## File-backed scripts open in the script editor whose buffer text differs
## from the file on disk (line endings ignored). Godot's own modified flag is
## not enough: it is cleared even when a save fails (read-only file, verified
## on 4.7.2), leaving edits that exist only in the buffer. Built-in scripts
## ("scene.tscn::GDScript_x") are skipped; they live inside their scene.
func get_buffers_differing_from_disk() -> Array:
	var out: Array = []
	for pair: Dictionary in get_open_script_editor_pairs():
		var path: String = pair["path"]
		if path.is_empty() or path.contains("::"):
			continue
		var base_editor: Control = (pair["editor"] as ScriptEditorBase).get_base_editor()
		if not base_editor is TextEdit:
			continue
		var buffer := (base_editor as TextEdit).text.replace("\r\n", "\n")
		var disk := FileAccess.get_file_as_string(path).replace("\r\n", "\n") if FileAccess.file_exists(path) else ""
		if buffer != disk:
			out.append(normalize_project_path(path))
	return out


## The script editor's buffer text for `path`, or null when the script is not
## open (or its tab cannot be identified).
func get_script_buffer_text(path: String) -> Variant:
	var target := normalize_project_path(path)
	var pairs := get_open_script_editor_pairs()
	# On Linux Player.gd and player.gd are two files: the same spelling first.
	var exact := pairs.filter(func(pair: Dictionary) -> bool: return not (pair["path"] as String).is_empty() and normalize_project_path(pair["path"]) == target)
	for pair: Dictionary in pairs if exact.is_empty() else exact:
		if (pair["path"] as String).is_empty() or not paths_match(normalize_project_path(pair["path"]), target):
			continue
		var base_editor: Control = (pair["editor"] as ScriptEditorBase).get_base_editor()
		if base_editor is TextEdit:
			return (base_editor as TextEdit).text
		return null
	return null


func reload_script_editor_buffers() -> bool:
	var script_editor := EditorInterface.get_script_editor()
	if script_editor == null or not script_editor.has_method("reload_open_files"):
		return false
	script_editor.call("reload_open_files")
	return true


func add_child_with_undo(parent: Node, child: Node, root: Node, action_name: String) -> void:
	var undo_redo := get_undo_redo()
	undo_redo.create_action(action_name)
	undo_redo.add_do_method(parent, "add_child", child, true)
	undo_redo.add_do_method(child, "set_owner", root)
	undo_redo.add_do_reference(child)
	undo_redo.add_undo_method(parent, "remove_child", child)
	undo_redo.commit_action()


## Sets a property to what the caller sent, as one undo step. Nothing changes and
## no undo step is made when the value cannot be read or the object does not take
## it. {error} (a response to return), or {old, value, note}.
func set_value_with_undo(target: Object, property: String, raw: Variant, action_name: String) -> Dictionary:
	# A field that another program has just added.
	if not property.get_slice(":", 0) in target and target.get_script() is GDScript:
		refresh_scripts([(target.get_script() as Script).resource_path])
	var before := values_before(target)
	var done := ValueParser.assign(target, property, raw, get_edited_root())
	if not done["ok"]:
		put_back_values(target, before, property)
		return {"error": error_invalid_params("Nothing was changed. " + done["error"])}
	done["along"] = changed_along(target, before, property)
	record_values_with_undo([{"target": target, "property": property, "old": done["old"], "value": done["value"], "along": done["along"]}], action_name)
	return done


## One undo step for values that are set already: [{target, property, old, value,
## along}], in the order in which they were set. along: from changed_along().
func record_values_with_undo(changes: Array, action_name: String) -> void:
	var undo_redo := get_undo_redo()
	undo_redo.create_action(action_name)
	for change: Dictionary in changes:
		undo_redo.add_do_property(change["target"], change["property"], change["value"])
		if change["value"] is Resource:
			undo_redo.add_do_reference(change["value"])
	# From the last to the first: each one was set on what the one before had left.
	for i: int in range(changes.size() - 1, -1, -1):
		var change: Dictionary = changes[i]
		undo_redo.add_undo_property(change["target"], change["property"], change["old"])
		if change["old"] is Resource:
			undo_redo.add_undo_reference(change["old"])
		var along: Dictionary = change.get("along", {})
		for property: String in along:
			undo_redo.add_undo_property(change["target"], property, along[property]["old"])
			if along[property]["old"] is Resource:
				undo_redo.add_undo_reference(along[property]["old"])
	undo_redo.commit_action(false)


## Setting one value changes others: the value of a ProgressBar with its max_value,
## all anchors with anchors_preset, the exported values with the script. Undo has to
## bring them back as well. All that is saved of the object, to be taken before.
func values_before(target: Object) -> Dictionary:
	var out := {}
	# These hold large lists, which are slow to read, and nothing that hangs together.
	if target is Image or target is Texture or (target is Mesh and not target is PrimitiveMesh):
		return out
	for info: Dictionary in target.get_property_list():
		if info["usage"] & PROPERTY_USAGE_STORAGE:
			var value: Variant = target.get(info["name"])
			out[info["name"]] = {"value": value.duplicate(true) if value is Array or value is Dictionary else value, "shown": info["usage"] & PROPERTY_USAGE_EDITOR != 0}
	return out


## Each of these also moves others of them, so that they are only put back together.
const LAYOUT := ["layout_mode", "anchors_preset", "anchor_left", "anchor_top", "anchor_right", "anchor_bottom", "offset_left", "offset_top", "offset_right", "offset_bottom", "grow_horizontal", "grow_vertical"]


## What is not as values_before() found it: {property: {old, new, shown}}, in the
## order in which Godot sets them when it opens a scene. When the place of a Control is
## another one: all that says where it is.
func changed_along(target: Object, before: Dictionary, except: String) -> Dictionary:
	var out := {}
	for property: String in before:
		if property == except:
			continue
		var old: Variant = before[property]["value"]
		var now: Variant = target.get(property)
		if typeof(now) != typeof(old) or now != old:
			out[property] = {"old": old, "new": now, "shown": before[property]["shown"]}
	if target is Control and (except in LAYOUT or LAYOUT.any(func(property: String) -> bool: return out.has(property))):
		for property: String in LAYOUT:
			if before.has(property):
				out.erase(property)
				out[property] = {"old": before[property]["value"], "new": target.get(property), "shown": before[property]["shown"]}
	return out


## After a value that was refused: a setter may have changed others by then.
func put_back_values(target: Object, before: Dictionary, except: String) -> void:
	var along := changed_along(target, before, except)
	for property: String in along:
		target.set(property, along[property]["old"])


## For the answer: {property: {old, new}} of what the Inspector shows, too.
func also_changed(along: Dictionary, prefix := "") -> Dictionary:
	var out := {}
	for property: String in along:
		# Another script can have the same name with another type, and Godot does not compare those.
		if along[property]["shown"] and (typeof(along[property]["old"]) != typeof(along[property]["new"]) or along[property]["old"] != along[property]["new"]):
			out[prefix + property] = {"old": ValueParser.serialize_value(along[property]["old"]), "new": ValueParser.serialize_value(along[property]["new"])}
	return out


## Refuses parameters that cannot be read: {name: type}. Returns {} when all the
## given ones can. Call it before anything is made.
func guard_values(params: Dictionary, types: Dictionary) -> Dictionary:
	for key: String in types:
		if params.has(key):
			var one := ValueParser.convert_value(params[key], types[key])
			if not one["ok"]:
				return error_invalid_params("Nothing was changed. %s: %s" % [key, one["error"]])
	return {}


## String literals of C# and shaders, for a regular expression.
const STRINGS_IN_CODE := "\"\"\"[\\s\\S]*?\"\"\"|'''[\\s\\S]*?'''|\"(?:\\\\[\\s\\S]|[^\"\\\\\\n])*\"|'(?:\\\\[\\s\\S]|[^'\\\\\\n])*'"
## The same for GDScript, where a string may go over several lines.
const STRINGS_IN_GDSCRIPT := "\"\"\"(?:[^\"\\\\]++|\\\\[\\s\\S]|\"(?!\"\"))*+\"\"\"|'''(?:[^'\\\\]++|\\\\[\\s\\S]|'(?!''))*+'''|\"(?:[^\"\\\\]++|\\\\[\\s\\S])*+\"|'(?:[^'\\\\]++|\\\\[\\s\\S])*+'"
## Put before a pattern for GDScript: what stands inside a string is no code.
const NOT_IN_STRINGS := "(?:" + STRINGS_IN_GDSCRIPT + ")(*SKIP)(*FAIL)|"
## @tool, @icon("res://a.svg") and others, before class_name or extends.
const ANNOTATIONS := "(?:@\\w+\\s*(?:\\((?:[^\"')]|\"[^\"]*\"|'[^']*')*\\))?\\s*)*"
## A complete path in load(): it starts at res://. In preload() and extends it
## starts at the folder of the script. The load() of any object is found:
## see resource_loads_in().
const LOAD_IN_CODE := NOT_IN_STRINGS + "\\bload\\s*\\(\\s*r?(?|\"((?:\\\\.|[^\"\\\\:\\n])+)\"|'((?:\\\\.|[^'\\\\:\\n])+)')\\s*[,)]"
## Godot's two ways to load in C#; they start at res:// as well. Inside a string
## the quotes are written as \" or "", so this does not match there.
const LOAD_IN_CSHARP := "\\b(?:GD|ResourceLoader)\\s*\\.\\s*Load\\s*(?:<[^()\";]*>)?\\s*\\(\\s*@?\"((?:\\\\.|[^\"\\\\:\\n])+)\"\\s*[,)]"
const PRELOAD_IN_CODE := NOT_IN_STRINGS + "(?m)(?:\\bpreload\\s*\\(\\s*r?(?|\"((?:\\\\.|[^\"\\\\:\\n])+)\"|'((?:\\\\.|[^'\\\\:\\n])+)')\\s*\\)|^\\s*" + ANNOTATIONS + "(?:class(?:_name)?\\s+\\w+\\s+)?extends\\s+r?(?|\"((?:\\\\.|[^\"\\\\:\\n])+)\"|'((?:\\\\.|[^'\\\\:\\n])+)'))"


## The matches of LOAD_IN_CODE that load a resource: load() and ResourceLoader.load();
## with_aliases: also that of a variable that was given ResourceLoader before.
## The load() of another object, such as a ConfigFile or an Image, reads from
## somewhere else. `code` is without its comments.
static func resource_loads_in(code: String, with_aliases: bool) -> Array:
	var object := RegEx.create_from_string("(?:\\b(self)\\s*\\.\\s*)?(\\w*)\\s*\\.\\s*$")
	var known := {}  # what is read once for all calls
	var out: Array = []
	for hit: RegExMatch in RegEx.create_from_string(LOAD_IN_CODE).search_all(code):
		var start := maxi(hit.get_start() - 100, 0)
		var of := object.search(code.substr(start, hit.get_start() - start))
		if of == null or of.get_string(2) == "ResourceLoader" or (with_aliases and _is_resource_loader(of.get_string(2), not of.get_string(1).is_empty(), code, hit.get_start(), known)):
			out.append(hit)
	return out


## Goes by what the variable was given last in the same function above `at`, else
## by what the member of this name is given anywhere.
static func _is_resource_loader(variable: String, of_self: bool, code: String, at: int, known: Dictionary) -> bool:
	if variable.is_empty():
		return false
	var value := "\\s*(?::\\s*[\\w.]*\\s*)?=(?!=)\\s*([^;\\n]*)"
	if not known.has("functions"):
		known["functions"] = RegEx.create_from_string(NOT_IN_STRINGS + "(?m)^[ \\t]*(?:static\\s+)?func\\b").search_all(code).map(func(m: RegExMatch) -> int: return m.get_start())
	var functions: Array = known["functions"]
	var index := functions.bsearch(at) - 1
	if index >= 0 and not of_self:
		var here := "%d %s" % [index, variable]
		if not known.has(here):
			var end: int = functions[index + 1] if index + 1 < functions.size() else code.length()
			known[here] = RegEx.create_from_string(NOT_IN_STRINGS + ("(?<![.\\w])%s" + value + "|\\bfunc\\b[^\\n]*[(,]\\s*%s\\s*[:,)]") % [variable, variable]).search_all(code.substr(functions[index], end - functions[index]))
		var last: RegExMatch = null
		for given: RegExMatch in known[here]:
			if given.get_start() + int(functions[index]) > at:
				break
			last = given
		if last != null:
			return last.get_string(1).strip_edges() == "ResourceLoader"
	if not known.has("." + variable):
		known["." + variable] = false
		for given: RegExMatch in RegEx.create_from_string(NOT_IN_STRINGS + ("(?m)(?:^([ \\t]*)(?:@\\w+\\s+)*(?:static\\s+)?(?:var|const)\\s+|(?<!\\bvar )(?<!\\bconst )(?<![.\\w])|\\bself\\s*\\.\\s*)%s" + value) % variable).search_all(code):
			if given.get_string(2).strip_edges() != "ResourceLoader":
				continue
			# An indented var is a member of an inner class, or only known in its function.
			var before := functions.bsearch(given.get_start()) - 1
			if given.get_string(1).is_empty() or before < 0 or not _is_line_of_function(code, functions[before], given.get_start(), given.get_string(1)):
				known["." + variable] = true
	return known["." + variable]


## Does a line with this indentation belong to the function that starts at `from`?
static func _is_line_of_function(code: String, from: int, at: int, indent: String) -> bool:
	var between := code.substr(from, at - from)
	var own := between.length() - between.lstrip(" \t").length()
	return indent.length() > own and RegEx.create_from_string(NOT_IN_STRINGS + "(?m)^[ \\t]{0,%d}class\\b" % own).search(between) == null


## The path that one of the patterns above has found. r"..." and @"..." mean what
## stands in them.
static func path_in_code(code: String, hit: RegExMatch, csharp := false) -> String:
	var group := 1 if hit.get_start(1) >= 0 else 2  # extends has its own in PRELOAD_IN_CODE
	var raw := hit.get_start(group) >= 2 and code[hit.get_start(group) - 2] in ["r", "@"]
	return hit.get_string(group) if raw else unescaped(hit.get_string(group), 8 if csharp else 6)


## As GDScript reads what is between the quotes (C#: \\U has 8 digits); c_unescape() leaves \u00e9 alone.
static func unescaped(text: String, digits := 6) -> String:
	var out := ""
	var at := 0
	for hit: RegExMatch in RegEx.create_from_string("\\\\(?:u([0-9a-fA-F]{4})|U([0-9a-fA-F]{%d})|[\\s\\S])" % digits).search_all(text):
		var code := hit.get_string(1) + hit.get_string(2)
		out += text.substr(at, hit.get_start() - at) + (hit.get_string().c_unescape() if code.is_empty() else char(code.hex_to_int()))
		at = hit.get_end()
	return out + text.substr(at)


## Code without its comments; everything else stays where it is. sign: "#" for GDScript,
## "//" for C# and shaders, which have /* */ as well. The // of res:// is no
## comment, also where the strings cannot be told: $"{GD.Load("res://a.tres")}".
static func code_without_comments(code: String, sign: String) -> String:
	# Strings are matched first: what looks like a comment in them is none.
	var strings := STRINGS_IN_GDSCRIPT if sign == "#" else STRINGS_IN_CODE
	if sign == "//":
		strings = "@\"(?:\"\"|[^\"])*\"|" + strings
	var comments := "#[^\\n]*" if sign == "#" else "(?<!\"res:)(?<!\"uid:)(?<!\"user:)(?<!\"http:)(?<!\"https:)//[^\\n]*|/\\*[\\s\\S]*?(?:\\*/|\\z)"
	var out: PackedStringArray = []
	var done := 0
	var letters := RegEx.create_from_string("[^\\n]")
	for hit: RegExMatch in RegEx.create_from_string(strings + "|(" + comments + ")").search_all(code):
		if hit.get_start(1) < 0:
			continue
		out.append(code.substr(done, hit.get_start() - done))
		out.append(letters.sub(hit.get_string(), " ", true))
		done = hit.get_end()
	out.append(code.substr(done))
	return "".join(out)


## Refuses a parameter that is not a whole number of at least `least`.
func guard_whole(params: Dictionary, key: String, least: int) -> Dictionary:
	var blocked := guard_values(params, {key: TYPE_INT})
	if blocked.is_empty() and params.has(key) and int(optional_value(params, key, TYPE_INT, least)) < least:
		return error_invalid_params("Nothing was changed. %s must be %d or more, not %s" % [key, least, str(params[key])])
	return blocked


## The value of a parameter as a Godot type; guard_values() refuses bad ones first.
func optional_value(params: Dictionary, key: String, type: int, default: Variant) -> Variant:
	if not params.has(key):
		return default
	var one := ValueParser.convert_value(params[key], type)
	return one["value"] if one["ok"] else default


func set_property_with_undo(target: Object, property: String, new_value: Variant, action_name: String) -> void:
	var old_value: Variant = target.get(property)
	var before := values_before(target)
	target.set(property, new_value)
	record_values_with_undo([{"target": target, "property": property, "old": old_value, "value": new_value, "along": changed_along(target, before, property)}], action_name)


## ── Game-command timeout diagnostics ──────────────────────────────────────────
## Shared by the file-IPC `_send_game_command` helpers (runtime/test commands).
## The goal is to never tell the agent "the game isn't running / autoload missing"
## when the game IS running and merely paused by a runtime error.

## Locate the editor's ScriptEditorDebugger node (BFS from base control).
func _find_script_editor_debugger() -> Node:
	var base := EditorInterface.get_base_control()
	if base == null:
		return null
	var queue: Array[Node] = [base]
	while not queue.is_empty():
		var node := queue.pop_front()
		if node.get_class() == "ScriptEditorDebugger":
			return node
		for child in node.get_children():
			queue.append(child)
	return null


## Look up an editor theme icon by name (locale-independent), or null.
func _get_editor_icon(icon_name: String) -> Texture2D:
	var base := EditorInterface.get_base_control()
	if base != null and base.has_theme_icon(icon_name, "EditorIcons"):
		return base.get_theme_icon(icon_name, "EditorIcons")
	return null


## Find the debugger "Continue" button without relying on UI text.
## The editor is translated, so matching tooltip/label text breaks for
## non-English editors (issue #34: Italian → "Continua"). Match by the editor
## theme icon "DebugContinue" first, falling back to the English text only if
## the icon can't be resolved.
func _find_debugger_continue_button() -> Button:
	var dbg := _find_script_editor_debugger()
	if dbg == null:
		return null
	var continue_icon := _get_editor_icon("DebugContinue")
	var fallback: Button = null
	var inner: Array[Node] = [dbg]
	while not inner.is_empty():
		var n := inner.pop_front()
		if n is Button:
			var b := n as Button
			if continue_icon != null and b.icon == continue_icon:
				return b
			if b.tooltip_text == "Continue":
				fallback = b
		for c in n.get_children():
			inner.append(c)
	return fallback


## True when the running game is halted at a breakpoint or runtime error
## (the debugger's "Continue" button is present and enabled).
func is_debugger_paused() -> bool:
	var btn := _find_debugger_continue_button()
	return btn != null and not btn.disabled


## Recent runtime errors from the debugger's list, so a timeout caused by a
## script error can report the actual cause inline.
func collect_debugger_errors(max_errors: int = 10) -> Array:
	var out: Array = []
	# Not preloaded: that script extends this one.
	var tree: Tree = load("res://addons/godot_mcp/commands/runtime_commands.gd").debugger_error_tree(_find_script_editor_debugger())
	var root_item := tree.get_root() if tree != null else null
	for item: TreeItem in (root_item.get_children() if root_item != null else []):
		var msg := ("%s %s" % [item.get_text(0).strip_edges(), item.get_text(1).strip_edges()]).strip_edges()
		if not msg.is_empty() and out.size() < max_errors:
			out.append(msg)
	return out


## Where the debugger holds the game: {reason, file, function, line}, {} while it
## runs. "reason" alone when the place is not known (yet).
func where_game_is_halted() -> Dictionary:
	if not is_debugger_paused():
		return {}
	# Not preloaded: that script extends this one.
	var stop: Dictionary = load("res://addons/godot_mcp/commands/runtime_commands.gd").read_stop(_find_script_editor_debugger())
	stop.erase("frames")
	if str(stop.get("reason", "")).is_empty():
		stop["reason"] = "a script error or a breakpoint"
	return stop


func describe_stop(stop: Dictionary) -> String:
	var text := str(stop["reason"]).trim_suffix(".")
	if not str(stop.get("file", "")).is_empty():
		text += ", at %s:%d" % [stop["file"], stop["line"]]
		if not str(stop.get("function", "")).is_empty():
			text += " in %s()" % stop["function"]
	return text


## The answer when the debugger holds the game, so that it cannot do `what`.
func error_game_halted(what: String, stop: Dictionary) -> Dictionary:
	var data := {"game_running": true, "debugger_paused": true, "stopped_at": stop}
	var runtime_errors := collect_debugger_errors(10)
	if not runtime_errors.is_empty():
		data["runtime_errors"] = runtime_errors
	data["suggestion"] = "This is not a connection problem. Fix the script, then call stop_scene and play_scene. get_editor_errors has the full list. At a breakpoint, the person at the editor can press Continue."
	return error(-32000, "%s: the debugger has stopped the game (%s)" % [what, describe_stop(stop)], data)


## Press the debugger "Continue" button to resume a paused game process.
func try_debugger_continue() -> void:
	var btn := _find_debugger_continue_button()
	if btn != null and not btn.disabled:
		btn.emit_signal("pressed")
		push_warning("[MCP] Auto-resumed debugger after runtime error")


## Build an accurate error for a file-IPC game-command timeout.
## Distinguishes "game not running" from "game running but unresponsive
## (likely paused by a runtime error / breakpoint)" so callers aren't misled
## into thinking the MCP connection is dead or the autoload is missing.
## halted: where the debugger held it before it was told to go on.
func build_timeout_error(timeout_sec: float, halted: Dictionary = {}) -> Dictionary:
	# Re-check play state at the moment we give up.
	if not get_editor().is_playing_scene():
		return error(
			-32000,
			"Game command timed out after %.1fs and the game process is no longer running." % timeout_sec,
			{
				"game_running": false,
				"suggestion": "The scene stopped. Call play_scene to start it again before sending runtime commands.",
			}
		)

	# The game IS running. Figure out *why* it didn't answer.
	var paused := is_debugger_paused()
	var runtime_errors := collect_debugger_errors(10)
	var data := {
		"game_running": true,
		"debugger_paused": paused,
	}
	if not runtime_errors.is_empty():
		data["runtime_errors"] = runtime_errors
	if not halted.is_empty():
		data["stopped_at"] = halted

	var msg: String
	if paused or not halted.is_empty():
		msg = ("Game command timed out after %.1fs, but the game IS running. " % timeout_sec) \
			+ ("A runtime/script error paused the scene, so it could not respond to the command." if halted.is_empty() else "The debugger had stopped it (%s), so it could not respond to the command." % describe_stop(halted))
		data["suggestion"] = "This is NOT a connection or autoload problem. Fix the error in 'runtime_errors' " \
			+ "(or call get_editor_errors for the full list), then retry. The debugger was auto-resumed; " \
			+ "if errors persist, call stop_scene then play_scene to restart cleanly."
	else:
		msg = "Game command timed out after %.1fs. The game is running, and the debugger has not stopped it, but it did not respond in time." % timeout_sec
		data["suggestion"] = "The MCP server connection is fine. The command may be slow, or the game may be busy, " \
			+ "for example in a long loop: try again in a few seconds, or with a longer timeout. "
		if runtime_errors.is_empty():
			data["suggestion"] += "Call get_editor_errors to check for runtime errors. "
		else:
			data["suggestion"] += "'runtime_errors' is what the game has reported since it started, warnings too: that need not be the reason. "
		data["suggestion"] += "In rare cases (custom projects) verify the MCPGameInspector autoload is active."
	return error(-32000, msg, data)


## ── Verified text-file writes ──────────────────────────────────────────────
## edit_script / create_script / edit_shader / create_shader used to report
## success from having *called* store_string() without ever looking at the
## file again. When something else overwrote the file right after the write
## (a second MCP session talking to the same editor through another server
## port, a stale duplicate tool call, an editor-side buffer save), the edit
## silently vanished even though the caller had been told it landed. These
## helpers turn that silent loss into a loud error or a logged diagnosis.

## One gate per normalized path: while a gate exists and is not done, other
## writers wait. Static so the script and shader command instances share it.
static var _text_write_gates: Dictionary = {}
## Last md5 this addon wrote per normalized path, so a delayed persistence
## check knows whether a newer MCP write has already replaced its content.
static var _last_text_write_md5: Dictionary = {}


## Runs `op` (a Callable returning a result Dictionary) exclusively per file
## path. Several MCP sessions can be attached to one editor at once — each
## through its own server port — and their commands run as overlapping
## coroutines, so two read-modify-write cycles on the same file can
## interleave into a lost update. Awaiting this lets one caller's
## read-to-write section finish before the next one starts.
func run_path_serialized(path: String, op: Callable) -> Dictionary:
	var key := normalize_project_path(path).to_lower()
	var lock_waited := 0.0
	while _text_write_gates.has(key) and not _text_write_gates[key]["done"]:
		# A handler that dies mid-run would leave its gate closed forever;
		# time out and proceed loudly rather than queueing every future
		# write of this file behind a dead gate.
		if lock_waited >= 10.0:
			push_warning("[MCP] Waited %.0fs for the previous write to '%s' to finish; proceeding anyway." % [lock_waited, key])
			break
		await get_tree().create_timer(0.05).timeout
		lock_waited += 0.05
	var gate := {"done": false}
	_text_write_gates[key] = gate
	var result: Dictionary = await op.call()
	gate["done"] = true
	if _text_write_gates.get(key) == gate:
		_text_write_gates.erase(key)
	return result


## Reads the file back and compares it against the content that was just
## written. Returns {} when the bytes on disk match, or an error dictionary
## carrying the md5 evidence when they do not. by_us: false when the content was
## only read and written again, so it may be somebody else's.
func verify_text_write(path: String, expected: String, what: String, by_us: bool = true) -> Dictionary:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return error_internal(
			"%s: the file cannot be read back after writing it: %s" % [what, error_string(FileAccess.get_open_error())]
		)
	var on_disk := file.get_as_text()
	file.close()
	if on_disk == expected:
		if by_us:
			_last_written[normalize_project_path(path)] = expected.sha256_text()
		return {}
	return error(
		-32003,
		"%s: what is on disk does not match what was just written — the edit did not persist." % what,
		{
			"path": normalize_project_path(path),
			"md5_expected": expected.md5_text(),
			"md5_on_disk": on_disk.md5_text(),
			"suggestion": "Another writer overwrote the file immediately (a parallel MCP session on a second server port, a stale duplicate tool call, or an editor buffer save). Re-read the file, reapply the edit once, and check again.",
		}
	)


## Fire-and-forget delayed re-check: reads the file again ~5s after the edit
## was reported and, when it no longer matches, logs the md5 evidence to the
## editor Output so a late overwrite still leaves a trace. Call it without
## await; the tool response must not wait on it.
func watch_text_persistence(path: String, expected_md5: String, what: String) -> void:
	var key := normalize_project_path(path).to_lower()
	_last_text_write_md5[key] = expected_md5
	await get_tree().create_timer(5.0).timeout
	# A later MCP write to the same file supersedes this check; the normal
	# create_script -> edit_script sequence must not be reported as a lost edit.
	if _last_text_write_md5.get(key, "") != expected_md5:
		return
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		push_warning("[MCP] %s: '%s' can no longer be read ~5s after writing it." % [what, normalize_project_path(path)])
		return
	var disk_md5 := file.get_as_text().md5_text()
	file.close()
	if disk_md5 != expected_md5:
		# A warning, not an error: the file legitimately changes whenever the
		# user or a later tool call edits it within these 5s. The md5 pair is
		# what makes a genuinely lost edit diagnosable after the fact.
		push_warning(
			"[MCP] %s: '%s' changed within ~5s of the edit being reported as written (md5 %s -> %s). If nothing else was supposed to touch it, look for a second writer: a parallel MCP session on another server port, a stale duplicate tool call, or an editor buffer save." % [what, normalize_project_path(path), expected_md5, disk_md5]
		)


## Writes `text` to an IPC file so the reader can never see it half-written:
## the content goes to a uniquely named temp file first and is then renamed
## onto `path`. A reader polling `path` (the game, or the editor for
## responses) otherwise could open it between open() and store_string()
## and consume empty or partial JSON.
static func write_file_atomic(path: String, text: String, clobber: bool = true) -> Error:
	var tmp := "%s.tmp_%d_%d" % [path, OS.get_process_id(), Time.get_ticks_usec()]
	var f := FileAccess.open(tmp, FileAccess.WRITE)
	if f == null:
		return FileAccess.get_open_error()
	f.store_string(text)
	f.close()
	if FileAccess.file_exists(path):
		if not clobber:
			DirAccess.remove_absolute(ProjectSettings.globalize_path(tmp))
			return ERR_ALREADY_EXISTS
	# On Windows, a virus scanner can have one of the two files open for a moment, and
	# renaming onto a file that exists does not work: the old one is put aside, and comes
	# back when the new one cannot take its place.
	var give_up := Time.get_ticks_msec() + 1000
	var err := FAILED
	var from := ProjectSettings.globalize_path(tmp)
	var to := ProjectSettings.globalize_path(path)
	var old := from + ".old"
	while true:
		var aside := clobber and OS.get_name() == "Windows" and FileAccess.file_exists(path)
		if not aside or DirAccess.rename_absolute(to, old) == OK:
			err = DirAccess.rename_absolute(from, to)
			if aside and err != OK:
				var back := false
				for _again in 100:
					back = DirAccess.rename_absolute(old, to) == OK
					if back:
						break
					OS.delay_msec(10)
				# What keeps it from being renamed mostly lets others read it.
				if not back and (FileAccess.file_exists(path) or DirAccess.copy_absolute(old, to) != OK):
					push_error("[MCP] %s could not be written, because another program has it open. What was in it before is now in %s: compare the two when that program is closed." % [path, old])
		if err == OK or Time.get_ticks_msec() > give_up or (not clobber and FileAccess.file_exists(path)):
			break
		OS.delay_msec(10)
	if err != OK:
		DirAccess.remove_absolute(from)
	for _again in 20:
		if err != OK or not FileAccess.file_exists(old) or DirAccess.remove_absolute(old) == OK:
			break
		OS.delay_msec(10)
	if err == OK and path.begins_with("res://"):
		_last_written[path.simplify_path()] = text.sha256_text()
	return err


## Cross-process lock for one IPC channel, shared by every editor using this
## user:// directory. Directory creation is the only atomic "create if
## absent" Godot offers (make_dir fails with ERR_ALREADY_EXISTS), so the lock
## is a directory holding an owner file. A lock whose owner file is older
## than 5 s is left over from a crashed writer and is broken.
static func _try_acquire_ipc_lock(lock_path: String) -> bool:
	var g := ProjectSettings.globalize_path(lock_path)
	var owner := lock_path + "/owner"
	if DirAccess.make_dir_absolute(g) == OK:
		var f := FileAccess.open(owner, FileAccess.WRITE)
		if f == null:
			# Cannot mark ownership: give the lock back rather than holding
			# one another writer could not tell from an abandoned one.
			DirAccess.remove_absolute(g)
			return false
		f.store_string(_ipc_lock_token())
		f.close()
		return true
	# Held by someone. Break it only when clearly abandoned: an owner file,
	# or (while a writer is still creating it) the directory itself, not
	# touched for more than 5 s.
	var stamp_path := owner if FileAccess.file_exists(owner) else lock_path
	var modified := FileAccess.get_modified_time(stamp_path)
	if modified <= 0 or int(Time.get_unix_time_from_system()) - modified <= 5:
		return false
	DirAccess.remove_absolute(ProjectSettings.globalize_path(owner))
	DirAccess.remove_absolute(g)
	return false


## Identifies this process as a lock owner.
static func _ipc_lock_token() -> String:
	return str(OS.get_process_id())


static func _release_ipc_lock(lock_path: String) -> void:
	# Only release a lock this process owns; a broken-and-retaken lock
	# belongs to someone else now.
	var owner := lock_path + "/owner"
	if FileAccess.file_exists(owner) and FileAccess.get_file_as_string(owner) != _ipc_lock_token():
		return
	DirAccess.remove_absolute(ProjectSettings.globalize_path(owner))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(lock_path))


## Publishes `text` at `path` without ever replacing an unread file another
## writer (another editor sharing user://) published in the meantime: the
## absence check and the rename happen under the channel's cross-process
## lock. `own_is_stale`: an existing file written by THIS editor is left over
## (true for game requests, which this editor serialises) rather than
## pending (false for input, where our own unread payload must survive).
## Returns OK, ERR_BUSY (a foreign/pending file is still unread at the
## deadline) or another error.
func publish_ipc_exclusive(path: String, text: String, deadline_ms: int, own_is_stale: bool, session: int = -1) -> Error:
	var lock_path := path + ".lock"
	while Time.get_ticks_msec() < deadline_ms:
		# The game this was meant for may be gone (stopped or restarted
		# while we waited): never publish into a different session.
		if session >= 0 and (session != _play_session_gen or not get_editor().is_playing_scene()):
			return ERR_UNAVAILABLE
		if FileAccess.file_exists(path):
			if own_is_stale and _ipc_file_owner_pid(path) == OS.get_process_id():
				# When another program has it open for a moment: again after the wait below.
				if DirAccess.remove_absolute(ProjectSettings.globalize_path(path)) == OK:
					continue
		elif _try_acquire_ipc_lock(lock_path):
			var err := OK
			# Re-check everything under the lock: time may have passed.
			if Time.get_ticks_msec() >= deadline_ms:
				err = ERR_BUSY
			elif session >= 0 and (session != _play_session_gen or not get_editor().is_playing_scene()):
				err = ERR_UNAVAILABLE
			elif FileAccess.file_exists(path):
				err = ERR_ALREADY_EXISTS
			else:
				err = write_file_atomic(path, text, false)
			_release_ipc_lock(lock_path)
			if err == OK or err == ERR_UNAVAILABLE or (err != ERR_BUSY and err != ERR_ALREADY_EXISTS):
				return err
		await get_tree().create_timer(0.02).timeout
	return ERR_BUSY


## Puts `text` in the place of a request that is left over. ERR_BUSY, and nothing is done, when
## what is there is no longer `left_over`: another editor was faster, and its request is new.
func replace_left_over_ipc(path: String, left_over: String, text: String, deadline_ms: int) -> Error:
	var lock_path := path + ".lock"
	while Time.get_ticks_msec() < deadline_ms:
		if not FileAccess.file_exists(path) or FileAccess.get_file_as_string(path) != left_over:
			return ERR_BUSY
		if _try_acquire_ipc_lock(lock_path):
			var err := ERR_BUSY
			if FileAccess.file_exists(path) and FileAccess.get_file_as_string(path) == left_over:
				err = write_file_atomic(path, text)
			_release_ipc_lock(lock_path)
			return err
		await get_tree().create_timer(0.02).timeout
	return ERR_BUSY


## The text of the game's response to this request, or "" while there is none that can
## be read. A virus scanner can have the new file open for a moment: that is no answer
## yet, and no error either, because the game has done its work by then. One for another
## editor that shares user:// stays where it is, and so does one of an earlier request that
## nobody waits for any more: the game may be putting the new one in its place right now.
static func _own_response(path: String, request_id: String) -> String:
	var file := FileAccess.open(path, FileAccess.READ) if FileAccess.file_exists(path) else null
	if file == null:
		return ""
	var text := file.get_as_text()
	file.close()
	var parsed: Variant = JSON.parse_string(text)
	if not parsed is Dictionary:
		return text
	var owner: Variant = parsed.get("editor_pid", 0)
	if (owner is float or owner is int) and int(owner) != 0 and int(owner) != OS.get_process_id():
		return ""
	return text if str(parsed.get("request_id", "")) in ["", request_id] else ""


## editor_pid recorded in an IPC file, or 0 when it has none.
static func _ipc_file_owner_pid(path: String) -> int:
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	if parsed is Dictionary and (parsed.get("editor_pid") is int or parsed.get("editor_pid") is float):
		return int(parsed["editor_pid"])
	return 0


const INPUT_COMMANDS_PATH := "user://mcp_input_commands"

## The requests whose input is looked at or handed to the game, the first one
## first: {"host": the command object}. See find_problem() in input_commands.gd.
static var _input_line: Array[Dictionary] = []


static func _leave_input_line(me: Dictionary) -> void:
	for i: int in range(_input_line.size() - 1, -1, -1):
		if is_same(_input_line[i], me):
			_input_line.remove_at(i)


## Removes an IPC file this editor wrote (or one that names no writer).
## Another editor sharing the user:// directory may have a pending payload
## there; its file is left alone.
static func remove_ipc_file_if_owned(path: String) -> void:
	if not FileAccess.file_exists(path):
		return
	# Inspect and delete under the channel's lock: otherwise the game could
	# consume our file and another editor publish a new one between the
	# ownership check and the deletion, and we would delete theirs. Publishers
	# hold the lock only for a write+rename, so a short wait suffices.
	var lock_path := path + ".lock"
	var locked := false
	for _i in 40:
		if _try_acquire_ipc_lock(lock_path):
			locked = true
			break
		OS.delay_msec(5)
	if not locked:
		return  # busy: leave it; an unread file of ours is dropped next time
	if FileAccess.file_exists(path):
		var owner := _ipc_file_owner_pid(path)
		if owner == 0 or owner == OS.get_process_id():
			DirAccess.remove_absolute(ProjectSettings.globalize_path(path) if path.begins_with("user://") or path.begins_with("res://") else path)
	_release_ipc_lock(lock_path)


## What a game left for this editor in user://: answers and pictures that nobody read. They have
## the process id of the editor in their name, so two editors never take each other's. Those of
## an editor that crashed go after a day.
static func remove_own_answers(user_dir: String) -> void:
	var ours := RegEx.create_from_string("^(?:mcp_game_response_(\\d+)(?:\\.tmp_\\d+)?|mcp_picture_(\\d+)_\\d+_\\d+\\.(?:png|view)|mcp_game_response|mcp_screenshot_view|mcp_screenshot\\.png)$")
	for name: String in DirAccess.get_files_at(user_dir):
		var found := ours.search(name)
		if found == null:
			continue
		# Without a number: of an older version, which may be at work in another editor.
		var editor := (found.get_string(1) + found.get_string(2)).to_int()
		if editor == OS.get_process_id() or Time.get_unix_time_from_system() - FileAccess.get_modified_time(user_dir.path_join(name)) > 86400.0:
			DirAccess.remove_absolute(user_dir.path_join(name))


## Some editor operations stop a running game on their own (saving all
## scenes does). Call with the playing state from before the operation: if
## the game is gone now, end its session exactly like stop_scene does, so
## writers waiting to publish into it give up and its unread input and
## requests cannot reach the next game.
func handle_implicit_stop(was_playing: bool) -> void:
	if not was_playing or get_editor().is_playing_scene():
		return
	bump_play_session()
	var dirs: Array = [OS.get_user_data_dir()]
	var game_dir := get_game_user_dir()
	if not dirs.has(game_dir):
		dirs.append(game_dir)
	for d: String in dirs:
		remove_ipc_file_if_owned(d.path_join("mcp_input_commands"))
		remove_ipc_file_if_owned(d.path_join("mcp_game_request"))
		DirAccess.remove_absolute(d.path_join("mcp_game_view_%d" % OS.get_process_id()))  # see mcp_input_service.gd
		remove_own_answers(d)

## Commands are dispatched with call_deferred (see websocket_server.gd), so a
## handler starts while Godot is flushing the message queue. Editor calls that
## show a progress dialog (saving a scene, starting a game, which may save
## first) then log "Do not use progress dialog (task) while flushing the
## message queue or using call_deferred()!" and 'Condition
## "!tasks.has(p_task)"'. Await this before such calls: process_frame is
## emitted from SceneTree::process outside the flush, so the rest of the
## handler runs there. The handler still returns only after the call is done.
## Also not while Godot looks at the files, see files_settled().
## False: that still goes on, so neither save nor start a game (error_files_unsettled).
func leave_message_queue_flush() -> bool:
	if not is_inside_tree():
		return false
	await get_tree().process_frame
	return await files_settled()


## Incremented by the plugin each time a game stops, and before one starts. A writer that waited
## across a stop must not publish into the next session: the stop cleanup
## has already run, so nothing would remove what it writes.
static var _play_session_gen := 0


static func bump_play_session() -> void:
	_play_session_gen += 1


## Only the starts. An answer that is there when the game has stopped is still that game's;
## after another start it can be the new game's.
static var _games_started := 0


static func count_game_start() -> void:
	_games_started += 1
	bump_play_session()


## The one way to hand input to the running game (simulate_*, test
## scenarios, stress tests). Refuses rather than overwriting input the game
## has not read yet, stamps the payload with its write time (the game drops
## payloads older than its own start, i.e. left over from an earlier play
## session), and publishes it atomically.
func write_input_payload(payload: Variant) -> Dictionary:
	# Input is only ever written while a game runs; the plugin clears what a
	# stopped game left unread (see plugin.gd), so nothing stale can reach
	# the next play session.
	if not get_editor().is_playing_scene():
		return error(-32000, "No scene is currently playing", {"suggestion": "Use play_scene first"})
	var session := _play_session_gen
	var doc: Dictionary = (payload as Dictionary).duplicate() if payload is Dictionary else {"events": payload}
	doc["written_unix"] = Time.get_unix_time_from_system()
	# Lets cleanup tell this editor's pending input from another editor's
	# when several share one user:// directory.
	doc["editor_pid"] = OS.get_process_id()
	# Wait (1 s) for the channel to be free, then publish without ever
	# replacing unread input, ours or another editor's.
	var me := {"host": self}
	_input_line.push_front(me)
	var err := await publish_ipc_exclusive(INPUT_COMMANDS_PATH, JSON.stringify(doc), Time.get_ticks_msec() + 1000, false, session)
	_leave_input_line(me)
	if err == ERR_UNAVAILABLE:
		return error(-32000, "The game stopped before this input could be sent", {"suggestion": "Nothing was sent. Start the game again and retry."})
	if err == ERR_BUSY:
		return error(-32000, "The game has not read the previous input yet", {
			"suggestion": "The game may be paused, stalled or not running. Retry once it is responsive; the earlier input is still pending and will be delivered first.",
		})
	if err != OK:
		return error_internal("Failed to write input commands: %s" % error_string(err))
	return {}


## An id for an input payload whose delivery somebody waits for.
func new_input_ack_id() -> String:
	return "%d_%d" % [OS.get_process_id(), Time.get_ticks_usec()]


## Waits until the game has confirmed the input sent with `ack_id`. False when
## it did not in time, stopped, or was replaced by another one.
func await_input_ack(ack_id: String, limit_sec: float) -> bool:
	var ack_path := "user://mcp_input_ack_%s" % ack_id
	var session := _play_session_gen
	# Monotonic deadline: counting timer ticks stretched this wait to minutes
	# in a slow editor, far past the server's own timeout.
	var deadline_ms := Time.get_ticks_msec() + int(limit_sec * 1000.0)
	while not FileAccess.file_exists(ack_path) and Time.get_ticks_msec() < deadline_ms:
		if session != _play_session_gen or not get_editor().is_playing_scene():
			break
		await get_tree().create_timer(0.02).timeout
	if not FileAccess.file_exists(ack_path):
		return false
	DirAccess.remove_absolute(ProjectSettings.globalize_path(ack_path))
	return true


## Waits (up to timeout_sec) until the running game's MCPInputService has
## consumed the previous input payload at `path`. The game reads and deletes
## that single file once per frame, so writing a new payload before it has
## been read silently replaced — and dropped — the previous input. Returns
## false on timeout; callers then overwrite as before so a stale file left by
## a stopped or paused game cannot block input forever.
func await_input_payload_consumed(path: String, timeout_sec: float = 1.0) -> bool:
	# Monotonic deadline: in a slow editor, counting timer ticks turned the
	# 1 s wait into close to a minute, so input could be published long
	# after its caller had timed out.
	var deadline_ms := Time.get_ticks_msec() + int(timeout_sec * 1000.0)
	while FileAccess.file_exists(path):
		if Time.get_ticks_msec() >= deadline_ms:
			return false
		await get_tree().create_timer(0.02).timeout
	# The file may have gone while this editor was blocked past the deadline;
	# the caller has given up by then, so do not report success.
	return Time.get_ticks_msec() < deadline_ms


## ── Editor busy state (filesystem scan / import progress) ─────────────────
## Import and other long editor tasks show Godot's ProgressDialog ("(Re)Importing
## Assets"). While it is up the editor still runs frames (the dialog pumps the
## main loop), so MCP commands keep executing — and a screenshot taken then
## captures the dialog. These helpers let commands wait for it to go away.

static var _progress_dialog_cache: Array = []
static var _progress_dialog_searched_ms := -1000000


func _progress_dialog_nodes() -> Array:
	var alive: Array = []
	for n: Variant in _progress_dialog_cache:
		if is_instance_valid(n):
			alive.append(n)
	# Walking the whole editor tree is not free, so when no dialog was found
	# the search is repeated at most every 10 seconds.
	if alive.is_empty() and is_inside_tree() and Time.get_ticks_msec() - _progress_dialog_searched_ms > 10000:
		_progress_dialog_searched_ms = Time.get_ticks_msec()
		# ProgressDialog is an internal editor class; find_children matches it
		# by class name whatever it derives from (a popup window or an embedded
		# control, depending on the Godot version). It is created once per
		# editor session, so it is cached.
		for n in get_tree().root.find_children("*", "ProgressDialog", true, false):
			alive.append(n)
	_progress_dialog_cache = alive
	return alive


static var _look_ends_since := -1


## Has Godot looked at all files, and only has to take in what it found? From then on
## is_scanning() is false already, but the scripts it found are not registered yet. That is
## done with the next frame, so a longer time means something else.
static func _look_ends() -> bool:
	var fs := EditorInterface.get_resource_filesystem()
	if fs == null or fs.is_scanning() or not fs.is_processing():
		_look_ends_since = -1
		return false
	if _look_ends_since < 0:
		_look_ends_since = Time.get_ticks_msec()
	return Time.get_ticks_msec() - _look_ends_since < 2000


## update_file(), but not for a file in a folder that Godot leaves out: that would register the
## file, its class_name too, until the next look at all files.
func take_in_file(path: String) -> void:
	path = normalize_project_path(path)
	if not path.begins_with("res://"):
		return
	var folder := path.get_base_dir()
	while folder.length() > "res://".length():
		if folder.get_file().begins_with(".") or FileAccess.file_exists(folder.path_join(".gdignore")):
			return
		folder = folder.get_base_dir()
	# The look runs in a thread and can end at any moment, also after the check that the
	# tool began with. From then on update_file() registers what was found, and with the
	# next frame Godot does that too, inside of the first. So nothing is given to it now.
	if get_editor_busy_state()["busy"]:
		_take_in_later(path)
	else:
		EditorInterface.get_resource_filesystem().update_file(path)


var _later := {}


func _take_in_later(path: String) -> void:
	if _later.has(path):
		return
	_later[path] = true
	await wait_until_files_settled()
	_later.erase(path)
	if is_inside_tree() and FileAccess.file_exists(path):
		take_in_file(path)


## Is Godot in the middle of taking in what it found? See files_settled().
func files_unsettled() -> bool:
	return _look_ends() or get_editor_busy_state()["progress_dialog_visible"]


## Waits until nothing is left of Godot's look at the files; at once when there is none.
## Call it before a save, update_file(), scan() or the start of a game, with no other wait
## between them, and before the checks for them: what was checked may change meanwhile.
## Godot registers the scripts it found (update_scripts_classes) and shows its progress with
## frames in between, in which tools go on. When one of them makes it do the same again, the
## list is emptied while the first one still goes through it, and Godot crashes
## (godotengine/godot#115460; seen with 4.4 to 4.8).
## False: that still goes on, so do none of these. When only a look still runs after that
## time, the answer is true: it does not matter, and takes long in a large project.
## only_the_end: do not wait for a look at all. Not enough before a save or update_file():
## the look can end right after this.
func files_settled(only_the_end := false, longest_ms := 8000) -> bool:
	var give_up := Time.get_ticks_msec() + longest_ms
	while is_inside_tree() and Time.get_ticks_msec() < give_up:
		if not (files_unsettled() if only_the_end else get_editor_busy_state()["busy"]):
			return true
		await get_tree().process_frame
	return not files_unsettled()


## For what has to be done, because the files are written already: waits as long as it takes.
func wait_until_files_settled() -> void:
	while is_inside_tree() and get_editor_busy_state()["busy"]:
		await get_tree().process_frame


func error_files_unsettled(done := "nothing was done") -> Dictionary:
	return error_conflict("Godot is still taking in changed files (its progress window is open), so %s. A save now could crash it." % done, {"suggestion": "Try again in some seconds. wait_for_editor tells when Godot is ready."})


## {busy, scanning, progress_dialog_visible}. busy is true while the
## filesystem is being scanned or a progress dialog (import, etc.) is shown.
func get_editor_busy_state() -> Dictionary:
	var fs := EditorInterface.get_resource_filesystem()
	var scanning := fs != null and (fs.is_scanning() or _look_ends())
	var dialog_visible := false
	for n: Variant in _progress_dialog_nodes():
		if is_instance_valid(n) and bool((n as Object).get("visible")):
			dialog_visible = true
			break
	return {
		"busy": scanning or dialog_visible,
		"scanning": scanning,
		"progress_dialog_visible": dialog_visible,
	}


## Waits until the editor has not been busy for `settle_sec`, or until
## `timeout_sec` passes. Returns {idle: bool, waited_ms: int, last_state}.
## After any wait, two frames are let through so the next capture no longer
## shows the dialog.
func wait_for_editor_idle(timeout_sec: float, settle_sec: float = 0.3) -> Dictionary:
	var start := Time.get_ticks_msec()
	var deadline := start + int(timeout_sec * 1000.0)
	var state := get_editor_busy_state()
	if not state["busy"] and settle_sec <= 0.0:
		return {"idle": true, "waited_ms": 0, "last_state": state}
	var idle_since := start if not state["busy"] else -1
	var waited := false
	while true:
		var now := Time.get_ticks_msec()
		if idle_since >= 0 and now - idle_since >= int(settle_sec * 1000.0):
			break
		if now >= deadline:
			break
		waited = true
		await get_tree().create_timer(0.1).timeout
		state = get_editor_busy_state()
		if state["busy"]:
			idle_since = -1
		elif idle_since < 0:
			idle_since = Time.get_ticks_msec()
	if waited:
		await get_tree().process_frame
		await get_tree().process_frame
	return {
		"idle": not state["busy"],
		"waited_ms": Time.get_ticks_msec() - start,
		"last_state": state,
	}


## Find node by path in edited scene
func find_node_by_path(node_path: String) -> Node:
	var root := get_edited_root()
	if root == null:
		return null
	if node_path == ".":
		return root
	# A child may have the name of the root, and get_scene_tree names it like this.
	if node_path == root.name:
		return root.get_node(node_path) if root.has_node(node_path) else root
	# As the running game names it: /root/Main/Player
	if node_path == "/root/" + root.name:
		return root
	if node_path.begins_with("/root/" + root.name + "/"):
		return root.get_node_or_null(node_path.trim_prefix("/root/" + root.name + "/"))
	# Try relative from root
	if root.has_node(node_path):
		return root.get_node(node_path)
	# Try with root name prefix stripped
	if node_path.begins_with(root.name + "/"):
		var rel := node_path.substr(root.name.length() + 1)
		if root.has_node(rel):
			return root.get_node(rel)
	return null


## Puts a Control where an anchor preset has it. In the way it had no size of its own
## in, it keeps the one it has: Godot's own preset makes a Panel 0 x 0. A text gets
## its smallest size, so that the text itself is where the preset says.
func place_by_preset(control: Control, preset: int) -> void:
	var smallest := control.get_combined_minimum_size()
	# With the size set like this, because Godot 4.4 forgets the minimum size.
	control.size = Vector2(smallest.x if smallest.x > 0.0 else control.size.x, smallest.y if smallest.y > 0.0 else control.size.y)
	control.set_anchors_and_offsets_preset(preset, Control.PRESET_MODE_KEEP_SIZE)


# ── What the tools know about the scripts they compiled ──────────────────────
# The Output panel keeps every message, so get_editor_errors would go on
# reporting errors that were corrected long ago.

## Scripts that did not compile at the last look: path -> true
static var _broken_scripts := {}
## path -> [number of the last line in the Output panel, its text] at the moment
## when the script compiled again.
static var _good_scripts := {}
## path -> MD5 of the file when it was last compiled, with whatever result.
static var _compiled_texts := {}
## Something was written since the broken scripts were looked at.
static var _scripts_changed := false


static func note_compiled(path: String, compiles: bool, lines: PackedStringArray) -> void:
	_compiled_texts[path] = FileAccess.get_md5(path) if FileAccess.file_exists(path) else ""
	if not compiles:
		_broken_scripts[path] = true
		_good_scripts.erase(path)
		return
	if _broken_scripts.erase(path) or _good_scripts.has(path):
		var last := lines.size() - 1
		while last > 0 and lines[last].is_empty():
			last -= 1
		_good_scripts[path] = [last, lines[last] if last >= 0 else ""]


## Files that a script cannot be without, and that are gone: [{line, message}].
## Before Godot 4.8 a script still compiles after such a file was deleted, until the
## editor is opened again.
static func missing_parts(path: String, code: String) -> Array:
	if not (code.contains("preload") or code.contains("extends")):
		return []
	code = code_without_comments(code, "#")
	var out: Array = []
	var complete := RegEx.create_from_string(NOT_IN_STRINGS + "(?m)(?|\\bpreload\\s*\\(\\s*r?(?|\"((?:res|uid)://[^\"\\n]+)\"|'((?:res|uid)://[^'\\n]+)')\\s*,?\\s*\\)|^\\s*" + ANNOTATIONS + "(?:class(?:_name)?\\s+\\w+\\s+)?extends\\s+r?(?|\"((?:res|uid)://[^\"\\n]+)\"|'((?:res|uid)://[^'\\n]+)'))")
	var found: Array = []
	for hit: RegExMatch in complete.search_all(code):
		found.append([hit.get_start(1), unescaped(hit.get_string(1))])
	var one_string := RegEx.create_from_string("(r?)(?|\"((?:\\\\.|[^\"\\\\\\n])*)\"|'((?:\\\\.|[^'\\\\\\n])*)')")
	var strings := "r?(?:\"(?:\\\\.|[^\"\\\\\\n])*\"|'(?:\\\\.|[^'\\\\\\n])*')"
	for hit: RegExMatch in RegEx.create_from_string(NOT_IN_STRINGS + "\\bpreload\\s*\\(\\s*(" + strings + "(?:\\s*\\+\\s*" + strings + ")+)\\s*,?\\s*\\)").search_all(code):
		var whole := ""
		for piece: RegExMatch in one_string.search_all(hit.get_string(1)):
			whole += piece.get_string(2) if piece.get_string(1) == "r" else unescaped(piece.get_string(2))
		found.append([hit.get_start(1), whole if whole.contains("://") else path.get_base_dir().path_join(whole).simplify_path()])
	for hit: RegExMatch in RegEx.create_from_string(PRELOAD_IN_CODE).search_all(code):
		found.append([maxi(hit.get_start(1), hit.get_start(2)), path.get_base_dir().path_join(path_in_code(code, hit)).simplify_path()])
	for one: Array in found:
		var file := str(one[1])
		if file.begins_with("uid://"):
			var id := ResourceUID.text_to_id(file)
			file = ResourceUID.get_id_path(id) if id != ResourceUID.INVALID_ID and ResourceUID.has_id(id) else ""
		if file.is_empty() or not FileAccess.file_exists(file):  # ResourceLoader still knows it
			out.append({"line": code.count("\n", 0, one[0]) + 1, "message": "The file \"%s\" does not exist." % one[1]})
	return out


## path -> [time of the file, hash of its text] when Godot last read it for a check.
static var _checked_scripts := {}
static var _checked_at := 0  # when that was, in seconds
const REFRESH_MSEC := 8000


## A check of one script uses what Godot has read of those it calls, and Godot does
## not read them again when something else than the editor has written them. Reads
## those that have changed since the last check. Returns how many are left.
func read_changed_scripts(except := "") -> int:
	var first := _checked_at == 0
	# The time of a file is in seconds, so a file of the last ones may change unseen.
	var unsure := (int(Time.get_unix_time_from_system() - Time.get_ticks_msec() / 1000.0) if first else _checked_at) - 2
	_checked_at = int(Time.get_unix_time_from_system())
	var changed: Array = []
	var in_memory: Array = []
	var dirs: Array = ["res://"]
	var pause_at := Time.get_ticks_msec() + 50
	while not dirs.is_empty():
		if Time.get_ticks_msec() > pause_at:
			await get_tree().process_frame
			pause_at = Time.get_ticks_msec() + 50
		var folder: String = dirs.pop_back()
		var dir := DirAccess.open(folder)
		if dir == null or dir.file_exists(".gdignore"):
			continue
		for one in dir.get_directories():
			if not one.begins_with(".") and folder.path_join(one) != "res://addons/godot_mcp":
				dirs.append(folder.path_join(one))
		for one in dir.get_files():
			if one.get_extension() != "gd":
				continue
			var path := folder.path_join(one)
			if ResourceLoader.has_cached(path):
				in_memory.append(path)
			var time := FileAccess.get_modified_time(path)
			var known: Array = _checked_scripts.get(path, [])
			if not known.is_empty() and known[0] == time and time < unsure:
				continue
			var text := FileAccess.get_file_as_string(path)
			var now := [time, text.hash()]
			var is_new: bool = known.is_empty() and time >= unsure  # written since the editor started, or since the last check
			if known.is_empty() and not is_new and ResourceLoader.has_cached(path):
				var script := load(path) as GDScript
				is_new = script != null and script.source_code != text
			_checked_scripts[path] = now
			if is_new or (not known.is_empty() and known[1] != now[1]):
				changed.append(path)
	changed.erase(except)
	if not changed.is_empty():
		var at_work := _scripts_at_work(in_memory)
		changed = changed.filter(func(path: String) -> bool:
			return not at_work.has(path) or (_broken_scripts.has(path) and at_work[path] == FileAccess.get_file_as_string(path)))
	var give_up := Time.get_ticks_msec() + REFRESH_MSEC
	var again: Array = []
	var loaded := changed.filter(func(path: String) -> bool: return ResourceLoader.has_cached(path))
	var fields := {}
	for path: String in loaded:
		fields[path] = ScriptRefresh.fields(load(path))
	# One may need another that comes later: those that fail get a second turn.
	for todo: Array in [changed, again]:
		while not todo.is_empty():
			if Time.get_ticks_msec() > give_up:
				for path: String in changed + again:
					_checked_scripts[path] = [0, 0]  # next time
				ScriptRefresh.heal(open_scene_roots())
				return changed.size() + again.size()
			var path: String = todo.pop_front()
			var script := ResourceLoader.load(path, "GDScript", ResourceLoader.CACHE_MODE_IGNORE) as GDScript
			var works := script != null and script.reload(true) == OK
			if works:
				# What was made with new() is at work without @tool.
				if fields.has(path) and ScriptRefresh.fields(script).any(func(field: String) -> bool: return not field in fields[path]):
					ScriptRefresh.fill({script: fields[path]}, open_scene_roots())
				note_compiled(path, true, _output_lines())
			elif todo == changed and changed.size() + again.size() > 0:
				again.append(path)
			else:
				note_compiled(path, false, [])
			await get_tree().process_frame
	if not loaded.is_empty():
		ScriptRefresh.heal(open_scene_roots())
	return 0


## The @tool scripts among these, and what they extend: path -> the text that Godot has.
## They can be running in the editor. Reading one again ends every function of it that
## waits, and a new variable is then 0, "" or false in what is there already, not its
## default: the next save would write that.
func _scripts_at_work(paths: Array) -> Dictionary:
	var out := {}
	for path: String in paths:
		var script := load(path) as GDScript if ResourceLoader.has_cached(path) else null
		if script == null or not script.is_tool():
			continue
		while script != null:
			out[script.resource_path] = script.source_code
			script = script.get_base_script() as GDScript
	return out


## Is this line about a script that compiled after the line was written?
static func is_corrected_error(lines: PackedStringArray, i: int) -> bool:
	if _good_scripts.is_empty() or not (lines[i].contains("Parse Error") or lines[i].contains("Compile Error") or lines[i].contains("Failed to load script")):
		return false
	for path: String in _good_scripts:
		if not (lines[i].contains(" %s:" % path) or lines[i].contains("\"%s\"" % path)):
			continue
		var mark: Array = _good_scripts[path]
		# The panel may have been cleared since: then the place says nothing.
		return i <= int(mark[0]) and int(mark[0]) < lines.size() and lines[mark[0]] == mark[1]
	return false


# ── The Output panel ─────────────────────────────────────────────────────────

func _output_lines() -> PackedStringArray:
	var rtl := _output_label()
	return rtl.get_parsed_text().split("\n") if rtl != null else PackedStringArray()


func _output_label() -> RichTextLabel:
	var base: Control = get_editor().get_base_control()
	if base == null:
		return null
	# By class: the node is only named "Output" in newer versions of Godot.
	for panel in base.find_children("*", "EditorLog", true, false):
		return _find_rtl_node(panel)
	return null


## Index where the next appended line will land. Output entries end with a
## newline, so split() leaves a trailing empty element — counting elements
## would point one past the new line and skip it.
func _output_line_count() -> int:
	var rtl := _output_label()
	if rtl == null:
		return 0
	var text := rtl.get_parsed_text()
	var count := text.split("\n").size()
	if text.ends_with("\n"):
		count -= 1
	return maxi(0, count)


func _find_rtl_node(node: Node) -> RichTextLabel:
	if node is RichTextLabel:
		return node
	for child in node.get_children():
		var found := _find_rtl_node(child)
		if found:
			return found
	return null
