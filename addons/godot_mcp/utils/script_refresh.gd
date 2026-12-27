@tool
extends RefCounted

## Godot goes on with the old text of a script that another program has changed. A
## value for a new field, in a scene or a .tres file, is then not read, and the next
## save takes it out of the file. Reading the script again has a trap of its own: in
## what is at work with it (a @tool script, or a resource that was made with new()), a
## new field is 0, "" or null then, not its default, and that is saved. So both belong
## together: read the scripts, and give the new fields their defaults.
## Never with "script.source_code = text", nor with "shader.code = text": in Godot, a
## property that is set leaves the mark "not saved" on the script, and the next save of
## a scene that uses it writes this text into the file, over what another program may
## have written there since. set_source_code() and set_code() leave none.

const EditedResources := preload("edited_resources.gd")
const KeptReferences := preload("kept_references.gd")
const OURS := "res://addons/godot_mcp/"


## These files and all that they use, as paths. Those that are not there go into missing.
static func closure(files: Array, missing: Array = []) -> Array:
	var todo := files.duplicate()
	var seen := {}
	var gone := {"": true}
	while not todo.is_empty():
		var one: String = todo.pop_back()
		if seen.has(one) or gone.has(one):
			continue
		if not FileAccess.file_exists(one):
			gone[one] = true
			missing.append(one)
			continue
		seen[one] = true
		if one.get_extension().to_lower() in ["tscn", "scn"] or EditedResources.is_one(one):
			for dependency in ResourceLoader.get_dependencies(one):
				todo.append(KeptReferences.target_of(dependency))
	return seen.keys()


## Of these files the scripts that Godot has in memory, with what they extend. One that
## it has not read yet is read with the scene, but what that one names can be in memory.
static func scripts_in(paths: Array) -> Array:
	var out := {}
	var classes := {}
	var seen := {}
	var todo := paths.filter(func(path: String) -> bool: return path.get_extension().to_lower() == "gd")
	while not todo.is_empty():
		var path: String = todo.pop_back()
		if seen.has(path):
			continue
		seen[path] = true
		if not ResourceLoader.has_cached(path):
			if classes.is_empty():
				for info: Dictionary in ProjectSettings.get_global_class_list():
					classes[info["class"]] = info["path"]
			todo.append_array(_scripts_named_in(path, classes))
		else:
			for script: Script in _chain(ResourceLoader.load(path) as Script):
				if script is GDScript and not script.resource_path.begins_with(OURS) and not script.resource_path.contains("::") and FileAccess.file_exists(script.resource_path):
					out[script] = true
	return out.keys()


static func _scripts_named_in(path: String, classes: Dictionary) -> Array:
	var out: Array = []
	for found in RegEx.create_from_string("[\"']([^\"'\\n]+\\.gd)[\"']|\\b([A-Za-z_]\\w*)").search_all(FileAccess.get_file_as_string(path)):
		if classes.has(found.get_string(2)):
			out.append(classes[found.get_string(2)])
		elif not found.get_string(1).is_empty():
			out.append(found.get_string(1) if found.get_string(1).contains("://") else path.get_base_dir().path_join(found.get_string(1)).simplify_path())
	return out.filter(func(one: String) -> bool: return one.get_extension().to_lower() == "gd" and FileAccess.file_exists(one))


## Those of them that Godot has with another text than the file: {script: text of its file}
static func changed_in(paths: Array) -> Dictionary:
	var out := {}
	for script: GDScript in scripts_in(paths):
		var text := FileAccess.get_file_as_string(script.resource_path)
		if FileAccess.get_open_error() == OK and text.replace("\r\n", "\n") != script.source_code.replace("\r\n", "\n"):
			out[script] = text
	return out


## The scripts that Godot has in memory, as paths.
static func in_memory() -> Array:
	return _loaded().filter(func(path: String) -> bool: return path.get_extension().to_lower() == "gd")


## Reads these again, {script: its new text}, with all that extend them, and gives
## what is at work with them the defaults of the new fields. Returns those that do not
## compile: they are as before, or with keep_text what the file is. roots: of the open
## scenes.
static func read(changed: Dictionary, roots: Array, keep_text: bool = false) -> Array:
	if changed.is_empty():
		return []
	var loaded := _loaded()
	var todo: Array = changed.keys()
	for path: String in loaded:
		var script := ResourceLoader.load(path) as GDScript if path.get_extension().to_lower() == "gd" else null
		if script != null and not changed.has(script) and _chain(script).any(func(one: Script) -> bool: return changed.has(one)):
			todo.append(script)
	var depth := {}
	for script: GDScript in todo:
		depth[script] = _chain(script).size()
	todo.sort_custom(func(a: GDScript, b: GDScript) -> bool: return depth[a] < depth[b])
	var before := {}
	for script: GDScript in todo:
		before[script] = [script.source_code, fields(script)]
	for script: GDScript in changed:
		script.set_source_code(changed[script])
	var failed := todo
	# One may need another that comes later: those that fail get a second turn.
	for _round in 2:
		failed = failed.filter(func(script: GDScript) -> bool: return script.reload(true) != OK)
	for script: GDScript in failed:
		if changed.has(script) and not keep_text:
			script.set_source_code(before[script][0])
	for script: GDScript in failed:
		if not keep_text or not changed.has(script):
			script.reload(true)
	var old := {}
	for script: GDScript in todo:
		old[script] = before[script][1]
	fill(old, roots, loaded)
	return failed


## Call right after scripts were read again, before anything can be saved: gives what is
## at work with them the defaults of the new fields. before: {script: its fields() until
## then}
static func fill(before: Dictionary, roots: Array, loaded: Array = []) -> void:
	var fresh := {}
	for script: Script in before:
		var names := fields(script).filter(func(field: String) -> bool: return not field in before[script])
		if not names.is_empty() or makes_null():
			fresh[script] = names
	if fresh.is_empty():
		return  # to look for what is at work takes a while in a large scene
	var at_work := instances(fresh.keys(), roots, loaded)
	for script: Script in at_work:
		_fill(fresh[script], at_work[script])
		if makes_null():
			_replace_null(script, at_work[script])


## Godot 4.4 reads a changed script again by itself, and new fields are null then, also
## those that cannot be. Call before a save.
static func heal(roots: Array) -> void:
	if not makes_null():
		return
	var loaded := _loaded()
	var before := {}
	for path: String in loaded:
		var script := ResourceLoader.load(path) as GDScript if path.get_extension().to_lower() == "gd" else null
		if script != null:
			before[script] = fields(script)
	if not before.is_empty():
		fill(before, roots, loaded)


static func makes_null() -> bool:
	return Engine.get_version_info().hex < 0x040500


static func _replace_null(script: Script, objects: Array) -> void:
	for info: Dictionary in script.get_script_property_list():
		if not (info["usage"] & PROPERTY_USAGE_SCRIPT_VARIABLE and info["usage"] & PROPERTY_USAGE_STORAGE) or info["type"] in [TYPE_NIL, TYPE_OBJECT]:
			continue
		_fill([info["name"]], objects.filter(func(object: Variant) -> bool: return is_instance_valid(object) and object.get(info["name"]) == null))


## The names of the fields that are saved.
static func fields(script: Script) -> Array:
	var out: Array = []
	for info: Dictionary in script.get_script_property_list():
		if info["usage"] & PROPERTY_USAGE_SCRIPT_VARIABLE and info["usage"] & PROPERTY_USAGE_STORAGE:
			out.append(info["name"])
	return out


static func _fill(fresh: Array, objects: Array) -> void:
	for object: Variant in objects:
		if not is_instance_valid(object) or not object.get_script() is Script:
			continue
		var marked: Variant = EditorInterface.call("is_object_edited", object) if EditorInterface.has_method("is_object_edited") else null
		for field: String in fresh:
			var first: Variant = (object.get_script() as Script).get_property_default_value(field)
			var now: Variant = object.get(field)
			if now:
				continue  # that is not a value that Godot made up: it has another one from before
			if typeof(now) != typeof(first) or now != first:
				object.set(field, first.duplicate(true) if first is Array or first is Dictionary else first)
		if marked == false:
			EditorInterface.call("set_object_edited", object, false)


## What is made with these scripts, or with one that extends them, and can be saved:
## {script: [nodes and resources]}. In the open scenes, in their resources, and in the
## files that Godot has in memory.
static func instances(scripts: Array, roots: Array, loaded: Array = []) -> Dictionary:
	var out := {}
	if scripts.is_empty():
		return out
	var wanted := {}
	for script: Script in scripts:
		wanted[script] = true
	var todo: Array = []
	for root: Variant in roots:
		if is_instance_valid(root):
			todo.append(root)
			todo.append_array((root as Node).find_children("*", "", true, false))
	for path: String in loaded if not loaded.is_empty() else _loaded():
		if path.get_extension().to_lower() != "gd":
			todo.append(ResourceLoader.load(path))
	var seen := {}
	while not todo.is_empty():
		var one: Variant = todo.pop_back()
		# These hold large lists, which are slow to read, and nothing that has a script.
		if not (one is Node or one is Resource) or one is Script or one is Image or one is Animation or (one is Mesh and not one is PrimitiveMesh) or seen.has(one):
			continue
		seen[one] = true
		for script: Script in _chain(one.get_script() as Script):
			if wanted.has(script):
				if not out.has(script):
					out[script] = []
				out[script].append(one)
		for info: Dictionary in one.get_property_list():
			if info["usage"] & PROPERTY_USAGE_STORAGE and info["type"] in [TYPE_OBJECT, TYPE_ARRAY, TYPE_DICTIONARY, TYPE_NIL] and info["name"] != "script":
				resources_in(one.get(info["name"]), todo)
	return out


## Adds the resource, or those in a list and in the lists in it. inside: the lists around
## it, because one can hold itself.
static func resources_in(value: Variant, out: Array, inside: Array = []) -> void:
	if value is Resource:
		out.append(value)
		return
	if not (value is Array or value is Dictionary) or inside.size() > 8 or inside.any(func(one: Variant) -> bool: return is_same(one, value)):
		return
	inside = inside + [value]
	if value is Array:
		if not value.is_typed() or value.get_typed_builtin() in [TYPE_OBJECT, TYPE_ARRAY, TYPE_DICTIONARY]:
			for one: Variant in value:
				resources_in(one, out, inside)
	else:
		for key: Variant in value:
			resources_in(key, out, inside)
			resources_in(value[key], out, inside)


## Values in a scene file that would not be there after the next save, because these
## scripts (paths), as Godot has them, have no field for them: ["Player:speed"]
static func values_without_field(path: String, scripts: Array) -> Array:
	var out: Array = []
	var packed := ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE) as PackedScene
	if packed == null:
		return out
	out.append_array(EditedResources.missing_of(path, packed).get("names", []))
	var root := packed.instantiate()
	if root == null:
		return out
	var state := packed.get_state()
	for i in state.get_node_count():
		var node := root.get_node_or_null(state.get_node_path(i))
		if node == null or not _chain(node.get_script() as Script).any(func(script: Script) -> bool: return script.resource_path in scripts):
			continue
		var known := {}
		for info: Dictionary in node.get_property_list():
			known[info["name"]] = true
		for j in state.get_node_property_count(i):
			var property := str(state.get_node_property_name(i, j))
			if not known.has(property) and not property.contains("/"):
				out.append("%s:%s" % [node.name, property])
	root.free()
	return out


## A script and what it extends.
static func _chain(script: Script) -> Array:
	var out: Array = []
	while script != null:
		out.append(script)
		script = script.get_base_script()
	return out


## The scripts, scenes and resource files that Godot has in memory.
static func _loaded() -> Array:
	var out := {}
	var todo: Array = [EditorInterface.get_resource_filesystem().get_filesystem()]
	while not todo.is_empty():
		var folder: EditorFileSystemDirectory = todo.pop_back()
		if folder == null or (folder.get_path().trim_suffix("/") + "/").begins_with(OURS):
			continue
		for i in folder.get_subdir_count():
			todo.append(folder.get_subdir(i))
		for i in folder.get_file_count():
			out[folder.get_file_path(i)] = true
	# What the open scenes use can be newer than Godot's list.
	for path: String in closure(Array(EditorInterface.get_open_scenes())):
		out[path] = true
	return out.keys().filter(func(path: String) -> bool:
		return (path.get_extension().to_lower() in ["gd", "tscn", "scn"] or EditedResources.is_one(path)) and not path.begins_with(OURS) and ResourceLoader.has_cached(path) and FileAccess.file_exists(path))
