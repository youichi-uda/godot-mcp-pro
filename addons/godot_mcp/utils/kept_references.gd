@tool
extends RefCounted

## A resource or scene that was read while a file it uses was missing, not imported
## yet or broken has nothing in that place, and saving it takes the reference out of
## the file. Whether a file exists says too little: Godot can have an older state in
## memory, and a moved file is still found by its UID. So the references that the
## file names are compared with those that the thing to be saved really has.


## The files that `path` names and that `held` does not have: saving it would drop
## them. Call this before the change is made. replaced: the properties that are
## about to be set; what only they used may go. In a scene, with the node: "Body/Pic:texture".
static func lost(path: String, held: Resource, replaced: Array = []) -> Array[String]:
	var have := {}
	_collect(held, have, {}, true)
	var gone: Array[String] = []
	for dependency in ResourceLoader.get_dependencies(path):
		var target := target_of(dependency)
		if not have.has(target) and not target.contains("::") and target not in gone:
			gone.append(target)
	if gone.is_empty() or not path.get_extension().to_lower() in ["tres", "tscn"]:
		return gone
	var used := _used_in_text(FileAccess.get_file_as_string(path), replaced)
	return gone.filter(func(target: String) -> bool: return used.get(target, true))


## The same for a scene and for all resource files that it uses: {path: files}.
static func lost_below(path: String, held: Resource) -> Dictionary:
	var out := {}
	var todo := {path: held}
	var seen := {}
	while not todo.is_empty():
		var one: String = todo.keys()[0]
		var resource: Resource = todo[one]
		todo.erase(one)
		seen[one] = true
		var gone := lost(one, resource)
		if not gone.is_empty():
			out[one] = gone
		var files := {}
		_collect(resource, files, {}, true)
		for file: String in files:
			if not seen.has(file) and file.get_extension().to_lower() == "tres" and FileAccess.file_exists(file):
				todo[file] = files[file]
	return out


## Do two states of a resource differ only in references that `used` has lost?
static func only_lost(used: Variant, saved: Variant, depth: int = 0) -> bool:
	if depth > 12:
		return false
	if depth > 0 and saved is Resource and _has_file(saved):
		return used == null or (used is Resource and (used.resource_path == saved.resource_path or used.has_meta("__load_path__")))
	if typeof(used) != typeof(saved):
		return false
	if saved is Resource:
		if used == null or used.get_class() != saved.get_class() or (depth > 0 and _has_file(used)):
			return false
		var names := _stored(saved)
		if names != _stored(used):
			return false
		return Array(names).all(func(property: String) -> bool: return only_lost(used.get(property), saved.get(property), depth + 1))
	if saved is Array:
		return used.size() == saved.size() and range(saved.size()).all(func(i: int) -> bool: return only_lost(used[i], saved[i], depth + 1))
	if saved is Dictionary:
		return used.size() == saved.size() and saved.keys().all(func(key: Variant) -> bool: return used.has(key) and only_lost(used[key], saved[key], depth + 1))
	return used == saved


## "path", or "uid://..::type::path". A file that was moved is found by its UID.
static func target_of(dependency: String) -> String:
	if not dependency.begins_with("uid://"):
		return dependency
	var id := ResourceUID.text_to_id(dependency.get_slice("::", 0))
	if id != ResourceUID.INVALID_ID and ResourceUID.has_id(id):
		return ResourceUID.get_id_path(id)
	var at := dependency.find("::::")
	return dependency.substr(at + 4) if at >= 0 else dependency


## Which of the files that the text names does it use? Not those that are only
## listed at its beginning, or only used by what is replaced. {path: bool}
## In doubt it is used: of a replaced property only its first line is left out, so
## that nothing of the next one can be taken for a part of it.
static func _used_in_text(text: String, replaced: Array) -> Dictionary:
	var attribute := RegEx.create_from_string("(\\w+)=\"([^\"]*)\"")
	var property := RegEx.create_from_string("^\\s*([^\\s=\"]+|\"[^\"]*\")\\s*=")
	var ids := {}
	# The text of each built-in resource by its id, all the rest as "".
	var texts := {"": []}
	var built_in := ""
	var owner := ""
	var replaceable := false
	for line in text.replace("\r\n", "\n").split("\n"):
		if line.begins_with("["):
			var values := {}
			for found in attribute.search_all(line):
				values[found.get_string(1)] = found.get_string(2)
			if line.begins_with("[ext_resource"):
				var file := str(values.get("path", ""))
				var target := target_of("%s::::%s" % [values["uid"], file]) if values.has("uid") else file
				ids[target] = ids.get(target, []) + [str(values.get("id", ""))]
				continue
			built_in = str(values.get("id", "")) if line.begins_with("[sub_resource") else ""
			if not texts.has(built_in):
				texts[built_in] = []
			replaceable = line.begins_with("[resource]") or line.begins_with("[node ")
			owner = ""
			if line.begins_with("[node "):
				owner = "." if not values.has("parent") else str(values.get("name", "")) if values["parent"] == "." else "%s/%s" % [values["parent"], values.get("name", "")]
				owner += ":"
		elif replaceable:
			var found := property.search(line)
			if found != null and owner + found.get_string(1).trim_prefix("\"").trim_suffix("\"") in replaced:
				continue
		texts[built_in].append(line)
	var reference := RegEx.create_from_string("(Ext|Sub)Resource\\s*\\(\\s*\"?([^\"\\s)]*)\"?\\s*\\)")
	var used := {}
	var todo := [""]
	while not todo.is_empty():
		var id: String = todo.pop_back()
		var section := "\n".join(PackedStringArray(texts.get(id, [])))
		texts.erase(id)
		for found in reference.search_all(section):
			if found.get_string(1) == "Ext":
				used[found.get_string(2)] = true
			elif texts.has(found.get_string(2)):
				todo.append(found.get_string(2))
	var out := {}
	# Without an id that can be read here (id=1, id = "1") nobody can say it is not used.
	for target: String in ids:
		out[target] = ids[target].any(func(id: String) -> bool: return id.is_empty() or used.has(id))
	return out


## The files of all resources in a value: {path: resource}. Godot saves a resource
## that has a file of its own only as a reference, so nothing below it counts.
static func _collect(value: Variant, out: Dictionary, seen: Dictionary, top: bool = false) -> void:
	if value is Resource:
		if not top and _has_file(value):
			out[value.resource_path] = value
			return
		if seen.has(value.get_instance_id()):
			return
		seen[value.get_instance_id()] = true
		for property in _stored(value):
			_collect(value.get(property), out, seen)
	elif value is Array:
		# The class of the items is named in the file, too.
		_collect(value.get_typed_script(), out, seen)
		for one: Variant in value:
			_collect(one, out, seen)
	elif value is Dictionary:
		_collect(value.get_typed_key_script(), out, seen)
		_collect(value.get_typed_value_script(), out, seen)
		for key: Variant in value:
			_collect(key, out, seen)
			_collect(value[key], out, seen)


static func _has_file(resource: Resource) -> bool:
	return not resource.resource_path.is_empty() and not resource.resource_path.contains("::")


static func _stored(resource: Resource) -> PackedStringArray:
	var out: PackedStringArray = []
	for info: Dictionary in resource.get_property_list():
		if info["usage"] & PROPERTY_USAGE_STORAGE and not info["name"] in ["resource_path", "resource_scene_unique_id"]:
			out.append(info["name"])
	return out
