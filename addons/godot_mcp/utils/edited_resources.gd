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
	if used == null or not _may_be_edited(used, 0):
		return false
	if not FileAccess.file_exists(path):
		return true
	var saved := ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE)
	return saved == null or content(used) != content(saved)


func _may_be_edited(resource: Resource, depth: int) -> bool:
	if not EditorInterface.has_method("is_object_edited"):
		return true
	if EditorInterface.call("is_object_edited", resource):
		return true
	if depth > 6:
		return false
	for property: String in _stored(resource):
		var value: Variant = resource.get(property)
		for part: Variant in value if value is Array else value.values() if value is Dictionary else [value]:
			if part is Resource and not _has_file(part) and _may_be_edited(part, depth + 1):
				return true
	return false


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
static func content(value: Variant, depth: int = 0) -> int:
	if value is Resource:
		if depth > 0 and _has_file(value):
			return hash(value.resource_path)
		if depth > 12:
			return 0
		var parts: Array = [value.get_class()]
		for property: String in _stored(value):
			parts.append([property, content(value.get(property), depth + 1)])
		return hash(parts)
	if value is Object:
		return 0
	if value is Array:
		return hash(value.map(func(one: Variant) -> int: return content(one, depth + 1)))
	if value is Dictionary:
		var parts: Array = []
		for key: Variant in value:
			parts.append([content(key, depth + 1), content(value[key], depth + 1)])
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
