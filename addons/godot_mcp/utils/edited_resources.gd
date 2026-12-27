@tool
extends RefCounted

## Resources with a file of their own (.tres and the like) that were changed in
## the editor and not saved. Godot writes them together with a scene, without
## saying so, and nothing tells who changed them: a person in the Inspector or a
## tool. So the content is remembered as the last tool left it.

const CheckpointStore := preload("checkpoint_store.gd")
const KeptReferences := preload("kept_references.gd")
const EXTENSIONS := ["tres", "res", "material", "theme", "anim", "mesh", "stylebox", "multimesh", "shape", "meshlib"]
## Comparing all of them may not take longer. The rest is not known.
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


## Of these, the ones with unsaved changes that are not only a tool's: {path: true}.
## Also those for which there was no time: whose work they are is not clear then.
func by_person(paths: Array) -> Dictionary:
	var out := {}
	var start := Time.get_ticks_msec()
	for path: String in paths:
		if Time.get_ticks_msec() - start > MAX_MSEC or (is_unsaved(path) and not is_only_by_tool(path)):
			out[path] = true
	return out


## All that the editor holds with unsaved changes that are not only a tool's, and
## those for which there was no time: [paths, paths].
func edited_by_person(files: Dictionary) -> Array[Array]:
	var out: Array[Array] = [[], []]
	var start := Time.get_ticks_msec()
	# Before Godot 4.6 each one is compared with its file. That may not take long.
	for path: String in loaded(files):
		if Time.get_ticks_msec() - start >= MAX_MSEC * 2:
			out[1].append(path)
		elif is_unsaved(path) and not is_only_by_tool(path):
			out[0].append(path)
	return out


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
			var one: Variant = value.get(property)
			if not is_first_value(value, property, one):
				parts.append([property, content(one, depth + 1, seen)])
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


## Is it what the script gives the field? Godot does not write that into the file, so a
## field that a script got later is no change of the resource.
static func is_first_value(resource: Resource, property: String, value: Variant) -> bool:
	var script: Script = resource.get_script()
	if script == null or property == "script":
		return false
	var first: Variant = script.get_property_default_value(property)
	return typeof(first) == typeof(value) and first == value


## Each property by itself: {name: [type, content, is it the first value]}. Only the metadata
## of one without a script or shader: it has the same properties all the time.
static func properties(resource: Resource) -> Dictionary:
	var out := {}
	if makers(resource).is_empty():
		for name in resource.get_meta_list():
			out["metadata/" + name] = [typeof(resource.get_meta(name)), content(resource.get_meta(name), 1), false]
	else:
		for property: String in _stored(resource):
			var value: Variant = resource.get(property)
			out[property] = [typeof(value), content(value, 1), value == null or is_first_value(resource, property, value) or is_shader_default(resource, property, value)]
	return out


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
static func makers(resource: Variant) -> Array:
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


## The same for a value of a resource. One with a file of its own counts by its path.
static func makers_in(value: Variant) -> Array:
	return [] if value is Resource and _has_file(value) else makers(value)


## Godot gives a material the value of the shader for each new uniform, and writes it.
static func is_shader_default(resource: Resource, property: String, value: Variant) -> bool:
	if not resource is ShaderMaterial or not property.begins_with("shader_parameter/") or (resource as ShaderMaterial).shader == null:
		return false
	var first: Variant = RenderingServer.shader_get_parameter_default((resource as ShaderMaterial).shader.get_rid(), property.trim_prefix("shader_parameter/"))
	return first != null and content(first, 1) == content(value, 1)


## The values for a shader that this version of the file has, and that the material in use
## has otherwise. given: only those that it has as the shader gives them, or not at all.
static func shader_values_apart(used: Resource, on_disk: Resource, given: bool) -> Array:
	if not used is ShaderMaterial or not on_disk is ShaderMaterial:
		return []
	return Array(_stored(on_disk)).filter(func(property: String) -> bool:
		if not property.begins_with("shader_parameter/"):
			return false
		var there: Variant = on_disk.get(property)
		var here: Variant = used.get(property)
		return there != null and content(there, 1) != content(here, 1) and (not given or here == null or is_shader_default(used, property, here)))


## The values that a material keeps while its shader does not compile, as in properties().
static func hidden_values(used: Resource, names: Array) -> Dictionary:
	var out := {}
	for field: String in names:
		var value: Variant = (used as ShaderMaterial).get_shader_parameter(field.trim_prefix("shader_parameter/")) if used is ShaderMaterial and field.begins_with("shader_parameter/") else null
		if value != null:
			out[field] = [typeof(value), content(value, 1), false]
	return out


## Without a window Godot does not compile shaders, and keeps the values.
static func is_broken_shader(maker: Resource) -> bool:
	return DisplayServer.get_name() != "headless" and maker is Shader and not maker is VisualShader and maker.get_shader_uniform_list().is_empty() and not shader_compiles(maker.code, maker.resource_path)


## Godot has no call for it. One parameter more is in the list only when all of the
## code compiles.
static func shader_compiles(code: String, path := "") -> bool:
	var probe := Shader.new()
	var extra := "mcp_compiles"
	while code.contains(extra):
		extra += "_"
	if path.begins_with("res://"):
		# The probe has no folder where "near.gdshaderinc" could be.
		code = RegEx.create_from_string("(?m)^(\\s*#\\s*include\\s*\")(?!\\w+://|/)").sub(code, "$1" + path.get_base_dir().trim_suffix("/") + "/", true).replace("\"res:/", "\"res://").replace("res:///", "res://")
	probe.code = code + "\nuniform float %s;\n" % extra
	return probe.get_shader_uniform_list().any(func(info: Dictionary) -> bool: return info["name"] == extra)


## What the text of a script or shader is, here and in its file, as a number.
static func text_of(maker: Resource) -> int:
	return hash([maker.source_code if maker is GDScript else maker.code if maker is Shader else "", FileAccess.get_md5(maker.resource_path)])


## The heads and the property names of a text resource. Strings are matched as well, so that
## no line inside of one is taken for a property.
const _PARTS := "(?m)^\\[(\\w+)( [^\\n]*)?\\]\\s*$|\"[^\"\\\\]*+(?:\\\\[\\s\\S][^\"\\\\]*+)*+\"|^([^\\s\\[\\]{}\"=][^\"=\\n]*?)[ \\t]*="


## Was the resource, which was just read from this file, made with all that the file
## says? {} or {scripts: those whose newest text the editor has not read, names: of
## lines that nothing takes, because the script, shader or type has no such property}
static func missing_of(path: String, resource: Resource) -> Dictionary:
	var out := {}
	var old: Array = []
	for maker: Resource in makers(resource):
		if not (maker is GDScript or (maker is Shader and not maker is VisualShader)) or not FileAccess.file_exists(maker.resource_path):
			continue
		var now: String = maker.source_code if maker is GDScript else maker.code
		if now.replace("\r\n", "\n") != FileAccess.get_file_as_string(maker.resource_path).replace("\r\n", "\n"):
			old.append(maker.resource_path)
	if not old.is_empty():
		out["scripts"] = old
	if not path.get_extension().to_lower() in ["tres", "tscn"]:
		return out  # that is no text
	var known := {}
	for one: Resource in _with_parts(resource):
		var names := {}
		for info: Dictionary in one.get_property_list():
			names[info["name"]] = true
		known["" if one == resource else one.resource_scene_unique_id] = names
	var names: Variant = null
	var unknown: Array = []
	for found in RegEx.create_from_string(_PARTS).search_all(FileAccess.get_file_as_string(path)):
		if not found.get_string(1).is_empty():
			var id := RegEx.create_from_string("\\sid\\s*=\\s*\"([^\"]*)\"").search(found.get_string(2))
			# A part that nothing uses is not there. Then the name of what used it is missed.
			names = known.get("") if found.get_string(1) == "resource" else known.get(id.get_string(1)) if found.get_string(1) == "sub_resource" and id != null else null
		elif names != null and not found.get_string(3).is_empty() and not names.has(found.get_string(3)) and not found.get_string(3) in unknown:
			unknown.append(found.get_string(3))
	if not unknown.is_empty():
		out["names"] = unknown
	return out


## The shader files of the materials in this file that have one of these values.
static func shaders_with(path: String, fields: Array) -> Array:
	var files := {}  # id -> path
	var out := {}
	var shader := ""
	var has_one := false
	var text := FileAccess.get_file_as_string(path)
	for found in RegEx.create_from_string(_PARTS).search_all(text):
		if not found.get_string(1).is_empty():
			if has_one and not shader.is_empty():
				out[shader] = true
			shader = ""
			has_one = false
			var about := {}
			for one in RegEx.create_from_string("\\s(id|uid|path)\\s*=\\s*\"([^\"]*)\"").search_all(found.get_string(2)):
				about[one.get_string(1)] = one.get_string(2)
			if found.get_string(1) == "ext_resource":
				files[about.get("id", "")] = KeptReferences.target_of("%s::::%s" % [about["uid"], about.get("path", "")] if about.has("uid") else about.get("path", ""))
		elif found.get_string(3) == "shader":
			var id := RegEx.create_from_string("^\\s*ExtResource\\(\\s*\"([^\"]*)\"").search(text.substr(found.get_end(), 200))
			shader = files.get(id.get_string(1), "") if id != null else ""
		elif found.get_string(3) in fields:
			has_one = true
	if has_one and not shader.is_empty():
		out[shader] = true
	return out.keys()


## Godot does not write the resource with the next scene then. Only for one that
## nobody has changed, as Godot marks those with built-in parts when it reads them, or
## (always) for one whose file was chosen, although the editor cannot take that over.
static func take_marks_off(resource: Resource, always: bool = false) -> void:
	if EditorInterface.has_method("set_object_edited"):
		for one: Resource in _with_parts(resource):
			EditorInterface.call("set_object_edited", one, false)
	elif always or has_parts(resource):
		# Before Godot 4.6 only saving does that. It can be to another place.
		var copy := EditorInterface.get_editor_paths().get_cache_dir().path_join("mcp_%d.tres" % OS.get_process_id())
		ResourceSaver.save(resource, copy)
		DirAccess.remove_absolute(copy)
