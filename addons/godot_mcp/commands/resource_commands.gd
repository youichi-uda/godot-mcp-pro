@tool
extends "res://addons/godot_mcp/commands/base_command.gd"

const PropertyParser := preload("res://addons/godot_mcp/utils/property_parser.gd")


func get_commands() -> Dictionary:
	return {
		"read_resource": _read_resource,
		"edit_resource": _edit_resource,
		"create_resource": _create_resource,
		"get_resource_preview": _get_resource_preview,
		"wait_for_import": _wait_for_import,
	}


## What the editor itself wrote: path -> MD5. A file that differs from this, and is
## younger than this editor, was changed by another program.
static var _written := {}


func _ready() -> void:
	if editor_plugin != null and editor_plugin.has_signal("resource_saved"):
		editor_plugin.connect("resource_saved", func(resource: Resource) -> void: _note_written(resource.resource_path))
	# With a scene the editor also writes the changed resources of the open scenes,
	# after this signal and without one for them.
	if editor_plugin != null and editor_plugin.has_signal("scene_saved"):
		editor_plugin.connect("scene_saved", func(_path: String) -> void: _note_written_with_scene.call_deferred(int(Time.get_unix_time_from_system())))


func _note_written_with_scene(since: int) -> void:
	var todo: Array = Array(EditorInterface.get_open_scenes())
	var seen := {}
	while not todo.is_empty():
		for dependency in ResourceLoader.get_dependencies(todo.pop_back()):
			# "path", "path::type" or "uid::type::path"
			var path := ""
			for part in dependency.split("::"):
				if part.begins_with("res://"):
					path = part
			if seen.has(path) or not path.get_extension() in ["tres", "res"] or not FileAccess.file_exists(path):
				continue
			seen[path] = true
			todo.append(path)
			# Only when both are the same: else another program wrote it just now.
			if FileAccess.get_modified_time(path) >= since and ResourceLoader.has_cached(path) and same_content(ResourceLoader.load(path), _load_from_disk(path)):
				_note_written(path)


func _note_written(path: String) -> void:
	note_written(path)


## Also for the checkpoints: what they put back is no other program's work.
static func note_written(path: String) -> void:
	_written[path] = FileAccess.get_md5(path)


## Loads what is in the file, not what the editor has in memory. A script or
## shader is loaded as usual: Godot would update the one in use.
func _load_from_disk(path: String) -> Resource:
	if path.get_extension().to_lower() in ["gd", "cs", "gdshader", "gdshaderinc"]:
		return ResourceLoader.load(path)
	return ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE)


## Gives the resource that is in use the content of another one, as Godot does
## when a file has changed: whatever uses it shows the new content. False, and
## nothing changed, when this kind of resource cannot be made the same.
func _take_content(used: Resource, from: Resource) -> bool:
	if not _same_names(stored_properties(used), stored_properties(from)):
		var trial := used.duplicate()
		if trial == null:
			return false
		_copy_content(trial, from)
		if not same_content(trial, from):
			return false
	_copy_content(used, from)
	return true


func _copy_content(to: Resource, from: Resource) -> void:
	if to.get_script() != from.get_script():
		to.set_script(from.get_script())
	var wanted := stored_properties(from)
	if not _same_names(stored_properties(to), wanted):
		# Properties that the other one does not have: start empty.
		if to is Theme:
			(to as Theme).clear()
		elif to.has_method("reset_state"):
			to.call("reset_state")
	for property in wanted:
		if property != "script":
			to.set(property, from.get(property))
	to.emit_changed()


func _values_of(resource: Resource) -> Dictionary:
	var out := {}
	for property in stored_properties(resource):
		var value: Variant = resource.get(property)
		out[property] = value.duplicate() if value is Array or value is Dictionary else value
	return out


## Twice: one property may limit another, whichever comes first.
func _put_values_back(resource: Resource, values: Dictionary) -> void:
	for _round in 2:
		for property: String in values:
			if not PropertyParser.is_same_value(resource.get(property), values[property]):
				resource.set(property, values[property])


## Has the resource changes that are not saved? null: this Godot (before 4.6)
## cannot tell.
func _is_edited(resource: Resource) -> Variant:
	return EditorInterface.call("is_object_edited", resource) if EditorInterface.has_method("is_object_edited") else null


func _read_resource(params: Dictionary) -> Dictionary:
	var result := require_string(params, "path")
	if result[1] != null:
		return result[1]
	var path: String = result[0]

	if not FileAccess.file_exists(path):
		return error_not_found("Resource '%s'" % path)

	if is_scene_resource_path(path):
		return error_invalid_params("'%s' is a scene: it has nodes, not properties. Use open_scene with get_scene_tree and get_node_properties, get_scene_exports, or get_scene_file_content." % path)

	var resource := _load_from_disk(path)
	if resource == null:
		return error_internal("Failed to load resource: %s" % path)

	var props: Dictionary = {}
	for prop_info in resource.get_property_list():
		var prop_name: String = prop_info["name"]
		var usage: int = prop_info["usage"]
		if not (usage & PROPERTY_USAGE_EDITOR):
			continue
		if prop_name.begins_with("_") or prop_name == "script" or prop_name == "resource_local_to_scene" or prop_name == "resource_name" or prop_name == "resource_path":
			continue
		props[prop_name] = PropertyParser.serialize_value(resource.get(prop_name))

	var payload := {
		"path": path,
		"type": resource.get_class(),
		"resource_name": resource.resource_name,
		"properties": props,
	}
	if ResourceLoader.has_cached(path) and not same_content(ResourceLoader.load(path), resource):
		payload["note"] = "These are the values in the file. The editor has other ones in memory: changes that are not saved, or an older state of the file."
	return success(payload)


func _edit_resource(params: Dictionary) -> Dictionary:
	var result := require_string(params, "path")
	if result[1] != null:
		return result[1]
	var path: String = result[0]

	if not params.has("properties") or not params["properties"] is Dictionary:
		return error_invalid_params("'properties' dictionary is required")
	var new_props: Dictionary = params["properties"]

	if not FileAccess.file_exists(path):
		return error_not_found("Resource '%s'" % path)

	var guard := guard_offline_scene_save(path)
	if not guard.is_empty():
		return guard

	# A script also loads as a Resource, so without this the resource tool could
	# rewrite a file the user has open in the script editor: the exact case
	# guard_text_resource_write exists to prevent. Not for shaders: that guard
	# cannot tell one that is open from one that a scene uses.
	if not is_shader_resource_path(path):
		var text_guard := guard_text_resource_write(path, false)
		if not text_guard.is_empty():
			text_guard["error"]["data"]["suggestion"] = "Use edit_script, or close the file in Godot's script editor."
			return text_guard
	var blocked := guard_writable(path)
	if not blocked.is_empty():
		return blocked

	var resource: Resource = ResourceLoader.load(path)
	if resource == null:
		return error_internal("Failed to load resource: %s" % path)

	# Saving writes the whole resource from memory. When another program changed
	# the file since, take that over first.
	var reloaded := ""
	var on_disk := _load_from_disk(path)
	if on_disk != null and on_disk != resource and not same_content(resource, on_disk):
		var editor_start := Time.get_unix_time_from_system() - Time.get_ticks_msec() / 1000.0
		var changed_outside: bool = FileAccess.get_modified_time(path) > editor_start and FileAccess.get_md5(path) != _written.get(resource.resource_path, "")
		if changed_outside:
			var edited: Variant = _is_edited(resource)
			if edited == true:
				return error_conflict("'%s' was changed by another program, and the editor has changes of it that are not saved. Nothing was changed." % path, {
					"suggestion": "Save the resource in Godot to keep the editor's changes, or close the scenes that use it and open them again to take the file.",
				})
			if resource.get_class() == on_disk.get_class():
				if not _take_content(resource, on_disk):
					return error_conflict("'%s' was changed by another program, and the editor cannot take that over while the resource is in use. Nothing was changed." % path, {
						"suggestion": "Reload the project in Godot (Project > Reload Current Project), then repeat the call.",
					})
			else:
				on_disk.take_over_path(path)
				resource = on_disk
			reloaded = "Another program had changed the file; the editor took that over before this change."
			if edited == null:
				reloaded += " If the editor had changes of it that were not saved, they are gone: Godot before 4.6 cannot tell."

	# All or nothing: the resource is shared with whatever uses it, so one value
	# that cannot be set puts the others back.
	var changed: Dictionary = {}
	var before := _values_of(resource)
	for prop_name: String in new_props:
		var done := PropertyParser.assign(resource, prop_name, new_props[prop_name])
		if not done["ok"]:
			_put_values_back(resource, before)
			return error_invalid_params("Nothing was changed. " + done["error"])
		if not before.has(prop_name):
			before[prop_name] = done["old"]
		changed[prop_name] = {
			"old": PropertyParser.serialize_value(done["old"]),
			"new": PropertyParser.serialize_value(done["value"]),
		}
		if not done["note"].is_empty():
			changed[prop_name]["note"] = done["note"]

	if changed.is_empty():
		return success({"path": path, "changed": {}, "message": "No properties were changed"})

	var not_saved := save_resource_checked(resource, path)
	if not not_saved.is_empty():
		_put_values_back(resource, before)
		return not_saved
	_note_written(resource.resource_path)

	var payload := {
		"path": path,
		"type": resource.get_class(),
		"changed": changed,
	}
	if not reloaded.is_empty():
		payload["note"] = reloaded
	return success(payload)


func _create_resource(params: Dictionary) -> Dictionary:
	var result := require_string(params, "path")
	if result[1] != null:
		return result[1]
	var path: String = result[0]

	var result2 := require_string(params, "type")
	if result2[1] != null:
		return result2[1]
	var resource_type: String = result2[0]

	if not ClassDB.class_exists(resource_type):
		return error_invalid_params("Unknown resource type: %s" % resource_type)
	if not ClassDB.is_parent_class(resource_type, "Resource"):
		return error_invalid_params("'%s' is not a Resource type" % resource_type)

	var overwrite: bool = optional_bool(params, "overwrite", false)
	if FileAccess.file_exists(path) and not overwrite:
		return error(-32000, "Resource already exists: %s" % path, {"suggestion": "Set overwrite=true to replace"})

	var ext_guard := guard_expected_extension(path, ["tres", "res"], "a resource file")
	if not ext_guard.is_empty():
		return ext_guard

	var guard := guard_offline_scene_save(path)
	if not guard.is_empty():
		return guard

	if not ClassDB.can_instantiate(resource_type):
		return error_invalid_params("'%s' is abstract and cannot be instantiated" % resource_type)
	var resource: Resource = ClassDB.instantiate(resource_type)
	if resource == null:
		return error_internal("Failed to instantiate: %s" % resource_type)

	# Apply properties
	var properties: Dictionary = params.get("properties", {})
	var set_all := PropertyParser.assign_all(resource, properties)
	if not set_all["ok"]:
		return error_invalid_params("The resource was not created. " + set_all["error"])

	var replaced: Resource = ResourceLoader.load(path) if ResourceLoader.has_cached(path) else null
	var not_saved := save_resource_checked(resource, path)
	if not not_saved.is_empty():
		return not_saved
	_note_written(path)
	# What uses the old resource has to get the new one, or saving it later would
	# bring the old content back.
	if replaced != null and replaced.get_class() == resource.get_class() and _take_content(replaced, resource):
		# It is as in the file now: no unsaved changes.
		if EditorInterface.has_method("set_object_edited"):
			EditorInterface.call("set_object_edited", replaced, false)
	elif replaced != null:
		resource.take_over_path(path)

	# Rescan filesystem
	EditorInterface.get_resource_filesystem().scan()

	var payload := {
		"path": path,
		"type": resource_type,
		"properties_set": properties.keys(),
	}
	if not set_all["notes"].is_empty():
		payload["notes"] = set_all["notes"]
	return success(payload)


func _get_resource_preview(params: Dictionary) -> Dictionary:
	var result := require_string(params, "path")
	if result[1] != null:
		return result[1]
	var path: String = result[0]

	if not FileAccess.file_exists(path):
		return error_not_found("Resource '%s'" % path)

	var max_size: int = optional_int(params, "max_size", 256)
	if max_size < 1:
		return error_invalid_params("max_size has to be at least 1, got %s" % params["max_size"])
	var image: Image = null

	# Try loading as image file directly
	var ext := path.get_extension().to_lower()
	if ext in ["png", "jpg", "jpeg", "bmp", "webp", "svg"]:
		image = Image.new()
		var err := image.load(path)
		if err != OK:
			return error_internal("Failed to load image: %s" % error_string(err))
	else:
		# Try loading as resource and extracting image
		var resource: Resource = ResourceLoader.load(path)
		if resource == null:
			return error_internal("Failed to load resource: %s" % path)

		if resource is Texture2D:
			image = (resource as Texture2D).get_image()
		elif resource is Image:
			image = resource as Image
		else:
			return error_invalid_params("Resource type '%s' does not have an image preview" % resource.get_class())

		# A copy: what is made smaller below would otherwise be the picture that the
		# editor has in memory, and saves.
		if image != null:
			image = image.duplicate()

	if image == null:
		return error_internal("Could not extract image from resource")

	# Resize if needed
	if image.get_width() > max_size or image.get_height() > max_size:
		var scale_x := float(max_size) / float(image.get_width())
		var scale_y := float(max_size) / float(image.get_height())
		var scale := minf(scale_x, scale_y)
		var new_w := maxi(1, int(image.get_width() * scale))
		var new_h := maxi(1, int(image.get_height() * scale))
		image.resize(new_w, new_h, Image.INTERPOLATE_LANCZOS)

	var png_buffer := image.save_png_to_buffer()
	var base64 := Marshalls.raw_to_base64(png_buffer)

	return success({
		"image_base64": base64,
		"width": image.get_width(),
		"height": image.get_height(),
		"format": "png",
		"path": path,
	})


## ── wait_for_import ───────────────────────────────────────────────────────
## Files Godot loads directly, with no import step and no .import file.
const _NATIVE_EXTENSIONS := [
	"tres", "res", "tscn", "scn", "gd", "gdshader", "gdshaderinc", "cs",
	"json", "cfg", "txt", "md", "godot", "uid", "gdextension", "translation",
]


## Triggers a filesystem scan and waits until every given file is imported
## (its .import exists, the imported files exist, and the source md5 recorded
## in .godot/imported/<file>-<hash>.md5 matches the file on disk) and the
## editor is idle (no scan, no progress dialog). If the editor goes idle with
## files still pending, it rescans once, then asks for those files to be
## imported directly.
func _wait_for_import(params: Dictionary) -> Dictionary:
	var raw: Variant = params.get("paths", [])
	if raw is String:
		raw = [raw]
	if not raw is Array or (raw as Array).is_empty():
		return error_invalid_params("paths must be a non-empty array of res:// file paths")
	var paths: Array[String] = []
	for item: Variant in raw:
		if not item is String or (item as String).is_empty():
			return error_invalid_params("paths must contain only non-empty strings")
		var np := normalize_project_path(item as String)
		if not np.begins_with("res://"):
			return error_invalid_params("'%s' is not inside the project (res://)" % item)
		if np not in paths:
			paths.append(np)

	var timeout_sec := clampf(optional_float(params, "timeout_sec", 60.0), 1.0, 600.0)
	var fs := EditorInterface.get_resource_filesystem()
	var start := Time.get_ticks_msec()
	var deadline := start + int(timeout_sec * 1000.0)
	if optional_bool(params, "scan", true) and not fs.is_scanning():
		fs.scan()

	var rescanned := false
	var reimport_requested := false
	var idle_since := -1
	var files := {}
	var all_done := false
	var busy := {}
	while true:
		files = {}
		all_done = true
		for path in paths:
			var status := _import_status(path)
			files[path] = status
			if status["state"] != "imported" and status["state"] != "ready":
				all_done = false
		busy = get_editor_busy_state()
		var now := Time.get_ticks_msec()
		if busy["busy"]:
			idle_since = -1
		elif idle_since < 0:
			idle_since = now
		# Require a short idle spell: a scan finishing and the import it
		# triggers starting are not always the same frame.
		if all_done and idle_since >= 0 and now - idle_since >= 300:
			break
		if now >= deadline:
			break
		if not all_done and idle_since >= 0 and now - idle_since > 1500:
			if not rescanned:
				rescanned = true
				idle_since = -1
				fs.scan()
			elif not reimport_requested:
				reimport_requested = true
				idle_since = -1
				var pending := PackedStringArray()
				for path in paths:
					if files[path]["state"] in ["pending", "stale"]:
						pending.append(path)
				if not pending.is_empty():
					fs.reimport_files(pending)
		await get_tree().create_timer(0.1).timeout

	var done: bool = all_done and not bool(busy.get("busy", false))
	var result := {
		"all_imported": done,
		"timed_out": not done,
		"waited_ms": Time.get_ticks_msec() - start,
		"files": files,
		"rescanned": rescanned,
		"reimport_requested": reimport_requested,
		"editor_busy": busy,
	}
	if not done:
		result["suggestion"] = "Check the paths exist inside the project, look at get_editor_errors for import errors, or raise timeout_sec."
	return success(result)


## {state, reason?, importer?} for one file. state is one of:
## imported (import done and up to date), ready (needs no import),
## pending, stale (imported from an older version of the file),
## failed (Godot marked the import invalid), missing (no such file).
func _import_status(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {"state": "missing", "reason": "file does not exist"}
	var import_path := path + ".import"
	if not FileAccess.file_exists(import_path):
		if path.get_extension().to_lower() in _NATIVE_EXTENSIONS:
			var known := not EditorInterface.get_resource_filesystem().get_file_type(path).is_empty()
			if known:
				return {"state": "ready"}
			return {"state": "pending", "reason": "not yet in the editor filesystem"}
		return {"state": "pending", "reason": "no .import file yet"}

	var cfg := ConfigFile.new()
	if cfg.load(import_path) != OK:
		return {"state": "pending", "reason": ".import file not readable yet"}
	var importer := str(cfg.get_value("remap", "importer", ""))
	if importer == "keep" or importer == "skip":
		return {"state": "ready", "importer": importer}
	if cfg.has_section_key("remap", "valid") and not bool(cfg.get_value("remap", "valid", true)):
		return {"state": "failed", "importer": importer, "reason": "Godot marked the import invalid (see get_editor_errors)"}

	var dest_files: Variant = cfg.get_value("deps", "dest_files", [])
	if dest_files is Array or dest_files is PackedStringArray:
		for dest: Variant in dest_files:
			if not FileAccess.file_exists(str(dest)):
				return {"state": "pending", "importer": importer, "reason": "imported file %s not written yet" % dest}

	var md5_path := _import_md5_path(path, dest_files)
	if md5_path.is_empty() or not FileAccess.file_exists(md5_path):
		return {"state": "pending", "importer": importer, "reason": "no import md5 record yet"}
	var recorded := ""
	var text := FileAccess.get_file_as_string(md5_path)
	var re := RegEx.new()
	re.compile("source_md5\\s*=\\s*\"([0-9a-fA-F]+)\"")
	var m := re.search(text)
	if m != null:
		recorded = m.get_string(1).to_lower()
	if recorded.is_empty():
		return {"state": "pending", "importer": importer, "reason": "import md5 record has no source_md5"}
	if recorded != FileAccess.get_md5(path).to_lower():
		return {"state": "stale", "importer": importer, "reason": "file changed since it was last imported"}
	return {"state": "imported", "importer": importer}


## .godot/imported/<file>-<md5 of res path>.md5, as Godot's import base
## path. Falls back to the prefix of the first imported file.
func _import_md5_path(path: String, dest_files: Variant) -> String:
	var computed := "res://.godot/imported/%s-%s.md5" % [path.get_file(), path.md5_text()]
	if FileAccess.file_exists(computed):
		return computed
	if (dest_files is Array or dest_files is PackedStringArray) and dest_files.size() > 0:
		var first := str(dest_files[0])
		var prefix_len := path.get_file().length() + 1 + 32
		var file_name := first.get_file()
		if file_name.length() >= prefix_len:
			return first.get_base_dir().path_join(file_name.substr(0, prefix_len) + ".md5")
	return computed
