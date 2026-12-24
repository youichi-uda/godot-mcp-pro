@tool
extends RefCounted

## Resources with a file of their own (.tres and the like) that were changed in
## the editor and not saved. Godot writes them together with a scene, without
## saying so, and nothing tells who changed them: a person in the Inspector or a
## tool. So the content is remembered as the last tool left it.

const CheckpointStore := preload("checkpoint_store.gd")
const EXTENSIONS := ["tres", "res", "material", "theme", "anim", "mesh", "stylebox", "multimesh", "shape", "meshlib"]
## Comparing all of them may not take longer. The rest counts as a person's.
const MAX_MSEC := 150

var _by_tool := {}  # path -> [content, time] when a tool had edited it, and nobody else
var _without_file := {}  # edited by a person when a tool took the file away
var _paths: Array = []
var _of_files := -1


static func is_one(path: String) -> bool:
	return path.get_extension().to_lower() in EXTENSIONS


func files_changed() -> void:
	_of_files = -1


## Those that the editor has in memory. files: of the snapshot.
func loaded(files: Dictionary) -> Array:
	if _of_files != files.size():
		_of_files = files.size()
		_paths = files.keys().filter(is_one)
	return _paths.filter(func(path: String) -> bool: return ResourceLoader.has_cached(path) and FileAccess.file_exists(path))


## Those that Godot marks as edited: {path: true}. Always empty before Godot 4.6.
func marked(files: Dictionary) -> Dictionary:
	var out := {}
	if EditorInterface.has_method("is_object_edited"):
		for path: String in loaded(files):
			if EditorInterface.call("is_object_edited", ResourceLoader.load(path)):
				out[path] = true
	return out


## Does the editor hold changes of it that are not in the file? Before Godot 4.6
## also true when another program changed the file and the editor has the old one.
func is_unsaved(path: String) -> bool:
	if not is_one(path) or not ResourceLoader.has_cached(path):
		_without_file.erase(path)
		return false
	if FileAccess.file_exists(path):
		_without_file.erase(path)
	elif not EditorInterface.has_method("is_object_edited"):
		return _without_file.has(path)  # there is nothing to compare it with
	var used := ResourceLoader.load(path)
	if used == null or not may_be_edited(used):
		return false
	if not FileAccess.file_exists(path):
		return true
	var saved := ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE)
	return saved == null or content(used) != content(saved)


## Does Godot take it for edited, or a built-in part of it? It also does right after
## reading one with such parts. Always true before Godot 4.6.
static func may_be_edited(resource: Resource, depth: int = 0) -> bool:
	if not EditorInterface.has_method("is_object_edited"):
		return true
	if EditorInterface.call("is_object_edited", resource):
		return true
	if depth > 6:
		return false
	for property: String in _stored(resource):
		var value: Variant = resource.get(property)
		for part: Variant in value if value is Array else value.values() if value is Dictionary else [value]:
			if part is Resource and not _has_file(part) and may_be_edited(part, depth + 1):
				return true
	return false


## Does its file hold other resources, too?
static func has_parts(resource: Resource) -> bool:
	for property: String in _stored(resource):
		if _is_part(resource.get(property)):
			return true
	return false


static func _is_part(value: Variant) -> bool:
	if value is Array:
		return value.any(_is_part)
	if value is Dictionary:
		return value.keys().any(_is_part) or value.values().any(_is_part)
	return value is Resource and not value is Script and not _has_file(value)


func is_only_by_tool(path: String) -> bool:
	return _by_tool.has(path) and _by_tool[path][0] == content(ResourceLoader.load(path))


## Who made the content that the file has now, right after Godot saved scenes?
## Another program may have written it while the editor still has the old one.
func who_saved(path: String) -> String:
	var saved := ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE)
	var in_file := content(saved) if saved != null else 0
	var tool: bool = _by_tool.has(path) and _by_tool[path][0] == in_file
	_by_tool.erase(path)
	if tool:
		return CheckpointStore.TOOL
	return CheckpointStore.EDITOR if saved != null and in_file == content(ResourceLoader.load(path)) else CheckpointStore.OUTSIDE


## Does the file hold what the last tool made of it? Not when another program wrote
## it, or somebody changed it in the Inspector before it was saved.
func is_as_tool_left(path: String) -> bool:
	if not _by_tool.has(path):
		return false
	var saved := ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE)
	return saved != null and content(saved) == _by_tool[path][0]


## Of these, the ones with unsaved changes that are not only a tool's: {path: true}
func by_person(paths: Array) -> Dictionary:
	var out := {}
	var start := Time.get_ticks_msec()
	for path: String in paths:
		if Time.get_ticks_msec() - start > MAX_MSEC or (is_unsaved(path) and not is_only_by_tool(path)):
			out[path] = true
	return out


## All that the editor holds with unsaved changes that are not only a tool's.
func edited_by_person(files: Dictionary) -> Array:
	var start := Time.get_ticks_msec()
	# Before Godot 4.6 each one is compared with its file. That may not take long.
	return loaded(files).filter(func(path: String) -> bool: return Time.get_ticks_msec() - start < MAX_MSEC * 2 and is_unsaved(path) and not is_only_by_tool(path))


## Call after a tool, with what by_person() returned before it.
func note_files_gone(edited: Dictionary) -> void:
	for path: String in edited:
		if not FileAccess.file_exists(path):
			_without_file[path] = true


## Call before a tool that edits what is open, and pass the result to after_tool().
func before_tool(files: Dictionary) -> Dictionary:
	var out := marked(files)
	for path: String in out.keys():
		if is_only_by_tool(path):
			out.erase(path)
	return out


func after_tool(before: Dictionary, files: Dictionary) -> void:
	for path: String in marked(files):
		if not before.has(path):
			_by_tool[path] = [content(ResourceLoader.load(path)), Time.get_unix_time_from_system()]


## A checkpoint has no copy of what tools changed in them and did not save. So what
## is saved later is not only the work of the tools after it.
func forget_tools() -> void:
	_by_tool = {}


## What tools have changed since then and nobody has saved.
func unsaved_by_tool(since: float) -> Array:
	for path: String in _by_tool.keys():
		if not is_unsaved(path):
			_by_tool.erase(path)
	return _by_tool.keys().filter(func(path: String) -> bool: return _by_tool[path][1] >= since)


## What a file of this resource would hold, as a number. Not by saving it to
## another place: that takes the mark from the resource that is in use.
## seen: the parts so far, with a number and the depth. One part used twice is not the same as two equal ones.
static func content(value: Variant, depth: int = 0, seen: Dictionary = {}) -> int:
	if value is Resource:
		if depth > 0 and _has_file(value):
			return hash(value.resource_path)
		if depth > 12:
			return 0
		# Seen further down, its own parts may have been too deep.
		if seen.has(value) and seen[value][1] <= depth:
			return hash(["again", seen[value][0]])
		var parts: Array = [value.get_class(), seen[value][0] if seen.has(value) else -1]
		seen[value] = [seen[value][0] if seen.has(value) else seen.size(), depth]
		for property: String in _stored(value):
			parts.append([property, content(value.get(property), depth + 1, seen)])
		return hash(parts)
	if value is Object:
		return 0
	if value is Array:
		return hash([TYPE_ARRAY, value.map(func(one: Variant) -> int: return content(one, depth + 1, seen))])
	if value is Dictionary:
		var parts: Array = [TYPE_DICTIONARY]
		for key: Variant in value:
			parts.append([content(key, depth + 1, seen), content(value[key], depth + 1, seen)])
		return hash(parts)
	return hash(value)


static func _has_file(resource: Resource) -> bool:
	return not resource.resource_path.is_empty() and not resource.resource_path.contains("::")


static func _stored(resource: Resource) -> PackedStringArray:
	var out: PackedStringArray = []
	for info: Dictionary in resource.get_property_list():
		if info["usage"] & PROPERTY_USAGE_STORAGE and not info["name"] in ["resource_path", "resource_scene_unique_id"]:
			out.append(info["name"])
	return out


# ── Scripts and shaders, which say what a resource can hold ──────────────────

## The resource and its built-in parts, each one once.
static func _with_parts(value: Variant, out: Dictionary = {}, depth: int = 0) -> Dictionary:
	if value is Array:
		for one: Variant in value:
			_with_parts(one, out, depth)
	elif value is Dictionary:
		_with_parts(value.keys(), out, depth)
		_with_parts(value.values(), out, depth)
	elif value is Resource and not value is Script and not out.has(value) and depth <= 12 and (depth == 0 or not _has_file(value)):
		out[value] = true
		for property: String in _stored(value):
			_with_parts(value.get(property), out, depth + 1)
	return out


## The scripts and shaders with a file of their own that these are made with.
static func makers(resource: Resource) -> Array:
	var out := {}
	for one: Resource in _with_parts(resource):
		var script: Script = one.get_script()
		while script != null:
			if _has_file(script):
				out[script] = true
			script = script.get_base_script()
		if one is ShaderMaterial and one.shader != null and _has_file(one.shader):
			out[one.shader] = true
	return out.keys()


## The fields that a script or shader has, with their types and first values.
static func fields_of(maker: Resource) -> int:
	if maker is Shader:
		return hash([maker.code, maker.get_shader_uniform_list()])
	if not maker is Script:
		return 0
	var out: Array = []
	for info: Dictionary in maker.get_script_property_list():
		out.append([info["name"], info["type"], content(maker.get_property_default_value(info["name"]), 1)])
	return hash(out)


## Was the resource, which was just read from this file, made with all that the file
## says? Not when a line has a name that its script or shader does not know (yet), or
## when the editor has not read the newest text of these.
static func has_all_of(path: String, resource: Resource) -> bool:
	for maker: Resource in makers(resource):
		if not (maker is GDScript or (maker is Shader and not maker is VisualShader)) or not FileAccess.file_exists(maker.resource_path):
			continue
		var now: String = maker.source_code if maker is GDScript else maker.code
		if now.replace("\r\n", "\n") != FileAccess.get_file_as_string(maker.resource_path).replace("\r\n", "\n"):
			return false
	if path.get_extension().to_lower() != "tres":
		return true  # that is no text
	var known := {}
	for one: Resource in _with_parts(resource):
		var names := {}
		for info: Dictionary in one.get_property_list():
			names[info["name"]] = true
		known["" if one == resource else one.resource_scene_unique_id] = names
	var names: Variant = null
	# Strings are matched as well, so that no line inside of one is taken for a property.
	for found in RegEx.create_from_string("(?m)^\\[(\\w+)( [^\\n]*)?\\]\\s*$|\"[^\"\\\\]*+(?:\\\\[\\s\\S][^\"\\\\]*+)*+\"|^([^\\s\\[\\]{}\"=][^\"=\\n]*?) = ").search_all(FileAccess.get_file_as_string(path)):
		if not found.get_string(1).is_empty():
			var id := RegEx.create_from_string(" id=\"([^\"]*)\"").search(found.get_string(2))
			# A part that nothing uses is not there. Then the name of what used it is missed.
			names = known.get("") if found.get_string(1) == "resource" else known.get(id.get_string(1)) if found.get_string(1) == "sub_resource" and id != null else null
		elif names != null and not found.get_string(3).is_empty() and not names.has(found.get_string(3)):
			return false
	return true


## Godot does not write the resource with the next scene then. Only for one that
## nobody has changed: Godot marks those with built-in parts when it reads them.
static func take_marks_off(resource: Resource) -> void:
	if EditorInterface.has_method("set_object_edited"):
		for one: Resource in _with_parts(resource):
			EditorInterface.call("set_object_edited", one, false)
	elif has_parts(resource):
		# Before Godot 4.6 only saving does that. It can be to another place.
		var copy := EditorInterface.get_editor_paths().get_cache_dir().path_join("mcp_%d.tres" % OS.get_process_id())
		ResourceSaver.save(resource, copy)
		DirAccess.remove_absolute(copy)
