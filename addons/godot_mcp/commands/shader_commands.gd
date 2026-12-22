@tool
extends "res://addons/godot_mcp/commands/base_command.gd"

const PropertyParser := preload("res://addons/godot_mcp/utils/property_parser.gd")


func get_commands() -> Dictionary:
	return {
		"create_shader": _create_shader,
		"read_shader": _read_shader,
		"edit_shader": _edit_shader,
		"assign_shader_material": _assign_shader_material,
		"set_shader_param": _set_shader_param,
		"get_shader_params": _get_shader_params,
	}


func _create_shader(params: Dictionary) -> Dictionary:
	var result := require_string(params, "path")
	if result[1] != null:
		return result[1]
	var path: String = result[0]

	var content: String = optional_string(params, "content", "")
	var shader_type: String = optional_string(params, "shader_type", "spatial")
	var force: bool = optional_bool(params, "force", false)

	var guard := guard_text_resource_write(path, force)
	if not guard.is_empty():
		return guard

	if content.is_empty():
		match shader_type:
			"spatial":
				content = "shader_type spatial;\n\nvoid vertex() {\n\t// Called for every vertex\n}\n\nvoid fragment() {\n\t// Called for every pixel\n\tALBEDO = vec3(1.0);\n}\n"
			"canvas_item":
				content = "shader_type canvas_item;\n\nvoid vertex() {\n\t// Called for every vertex\n}\n\nvoid fragment() {\n\t// Called for every pixel\n\tCOLOR = vec4(1.0);\n}\n"
			"particles":
				content = "shader_type particles;\n\nvoid start() {\n\t// Called when particle spawns\n}\n\nvoid process() {\n\t// Called every frame per particle\n}\n"
			"sky":
				content = "shader_type sky;\n\nvoid sky() {\n\tCOLOR = vec3(0.3, 0.5, 0.8);\n}\n"
			"fog":
				content = "shader_type fog;\n\nvoid fog() {\n\tDENSITY = 1.0;\n\tALBEDO = vec3(1.0);\n}\n"
			_:
				return error_invalid_params("Nothing was written. Unknown shader_type '%s'. Valid: spatial, canvas_item, particles, sky, fog" % shader_type)

	var ext_guard := guard_expected_extension(path, ["gdshader", "gdshaderinc"], "a shader")
	if not ext_guard.is_empty():
		return ext_guard

	if FileAccess.file_exists(path) and not force:
		return error_conflict("'%s' exists already. Nothing was written." % path, {
			"suggestion": "Use edit_shader to change it, or force=true to replace it.",
		})

	var blocked := guard_writable(path)
	if blocked.is_empty():
		blocked = ensure_parent_dir(path)
	if not blocked.is_empty():
		return blocked

	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return error_internal("Cannot create shader: %s" % error_string(FileAccess.get_open_error()))

	file.store_string(content)
	file.close()

	# Prove the write instead of assuming it; see base_command.gd.
	var verify := verify_text_write(path, content, "create_shader")
	if not verify.is_empty():
		return verify
	watch_text_persistence(path, content.md5_text(), "create_shader")

	_refresh_loaded_shader(path, content)

	# The type that the code itself names.
	var out := {"path": path, "shader_type": shader_type, "created": true}
	var named := RegEx.create_from_string("(?m)^\\s*shader_type\\s+(\\w+)").search(content)
	if named != null and named.get_string(1) != shader_type:
		out["shader_type"] = named.get_string(1)
		if params.has("shader_type"):
			out["warning"] = "The code is of the type '%s', not '%s'. It was written as it is." % [named.get_string(1), shader_type]
	return success(out)


func _read_shader(params: Dictionary) -> Dictionary:
	var result := require_string(params, "path")
	if result[1] != null:
		return result[1]
	var path: String = result[0]

	if not FileAccess.file_exists(path):
		return error_not_found("Shader '%s'" % path)

	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return error_internal("Cannot read shader: %s" % error_string(FileAccess.get_open_error()))

	var content := file.get_as_text()
	file.close()

	return success({"path": path, "content": content, "size": content.length()})


func _refresh_loaded_shader(path: String, content: String) -> void:
	var normalized := normalize_project_path(path)
	if normalized.is_empty():
		return
	if ResourceLoader.has_cached(normalized):
		# The same object, so that every material that uses it shows the new code.
		var shared: Resource = ResourceLoader.load(normalized)
		if shared is Shader or shared is ShaderInclude:
			shared.set("code", content)
	EditorInterface.get_resource_filesystem().update_file(normalized)


func _edit_shader(params: Dictionary) -> Dictionary:
	var result := require_string(params, "path")
	if result[1] != null:
		return result[1]
	var path: String = result[0]

	if not FileAccess.file_exists(path):
		return error_not_found("Shader '%s'" % path)
	var ext_guard := guard_expected_extension(path, ["gdshader", "gdshaderinc"], "a shader")
	if not ext_guard.is_empty():
		return ext_guard

	var force: bool = optional_bool(params, "force", false)
	var guard := guard_text_resource_write(path, force)
	if not guard.is_empty():
		return guard

	# Serialized per path so concurrent sessions cannot interleave two
	# read-modify-write cycles on one shader file; see base_command.gd.
	return await run_path_serialized(path, _edit_shader_write.bind(path, params))


func _edit_shader_write(path: String, params: Dictionary) -> Dictionary:
	var changes_made := 0
	var content := ""
	var not_found: Array = []

	if params.has("content"):
		content = str(params["content"])
		changes_made = 1
	elif params.has("replacements") and params["replacements"] is Array:
		# Read current
		var file := FileAccess.open(path, FileAccess.READ)
		if file == null:
			return error_internal("Cannot read shader")
		content = file.get_as_text()
		file.close()

		for replacement in params["replacements"]:
			if replacement is Dictionary:
				var search: String = replacement.get("search", "")
				var replace: String = replacement.get("replace", "")
				if not search.is_empty() and content.contains(search):
					content = content.replace(search, replace)
					changes_made += 1
				else:
					not_found.append(search)

	if changes_made == 0:
		if not_found.is_empty():
			return error_invalid_params("Nothing to change: give 'content' or 'replacements'")
		return error_invalid_params("Nothing was changed. Not in '%s': %s" % [path, JSON.stringify(not_found)])
	else:
		var blocked := guard_writable(path)
		if not blocked.is_empty():
			return blocked
		var file := FileAccess.open(path, FileAccess.WRITE)
		if file == null:
			return error_internal("Cannot write shader: %s" % error_string(FileAccess.get_open_error()))
		file.store_string(content)
		file.close()

		# Prove the write instead of assuming it; see base_command.gd.
		var verify := verify_text_write(path, content, "edit_shader")
		if not verify.is_empty():
			return verify
		watch_text_persistence(path, content.md5_text(), "edit_shader")

		_refresh_loaded_shader(path, content)

	var out := {"path": path, "changes_made": changes_made}
	if not not_found.is_empty():
		out["not_found"] = not_found
		out["warning"] = "Some texts were not in the shader, so nothing was replaced for them. The other replacements are written."
	return success(out)


func _assign_shader_material(params: Dictionary) -> Dictionary:
	var result := require_string(params, "node_path")
	if result[1] != null:
		return result[1]
	var node_path: String = result[0]

	var result2 := require_string(params, "shader_path")
	if result2[1] != null:
		return result2[1]
	var shader_path: String = result2[0]

	var node := find_node_by_path(node_path)
	if node == null:
		return error_not_found("Node at '%s'" % node_path)

	var unsaved := guard_saved_with_scene(node)
	if not unsaved.is_empty():
		return unsaved

	if not ResourceLoader.exists(shader_path):
		return error_not_found("Shader '%s'" % shader_path)

	var shader := load(shader_path) as Shader
	if shader == null:
		return error_invalid_params("Nothing was changed. '%s' is not a shader that loads" % shader_path)

	var material := ShaderMaterial.new()
	material.shader = shader

	if node is CanvasItem:
		set_property_with_undo(node, "material", material, "MCP: Assign shader material")
	elif node is MeshInstance3D:
		set_property_with_undo(node, "material_override", material, "MCP: Assign shader material")
	else:
		# Try generic material property
		if "material" in node:
			set_property_with_undo(node, "material", material, "MCP: Assign shader material")
		else:
			return error_invalid_params("Node '%s' (%s) does not support materials" % [node_path, node.get_class()])

	var out := {"node_path": node_path, "shader_path": shader_path, "assigned": true}
	var fitting := Shader.MODE_CANVAS_ITEM if node is CanvasItem else Shader.MODE_SPATIAL
	if (node is CanvasItem or node is MeshInstance3D) and shader.get_mode() != fitting:
		out["warning"] = "A %s needs a shader of the type %s; this one draws nothing on it." % [node.get_class(), "canvas_item" if node is CanvasItem else "spatial"]
	return success(out)


func _set_shader_param(params: Dictionary) -> Dictionary:
	var result := require_string(params, "node_path")
	if result[1] != null:
		return result[1]
	var node_path: String = result[0]

	var result2 := require_string(params, "param")
	if result2[1] != null:
		return result2[1]
	var param_name: String = result2[0]

	var node := find_node_by_path(node_path)
	if node == null:
		return error_not_found("Node at '%s'" % node_path)

	var material: ShaderMaterial = null
	if node is CanvasItem and (node as CanvasItem).material is ShaderMaterial:
		material = (node as CanvasItem).material
	elif node is MeshInstance3D and (node as MeshInstance3D).material_override is ShaderMaterial:
		material = (node as MeshInstance3D).material_override

	if material == null:
		return error(-32000, "Node has no ShaderMaterial")

	var unsaved := guard_saved_with_scene(node)
	if not unsaved.is_empty():
		return unsaved

	unsaved = guard_own_resource(material)
	if not unsaved.is_empty():
		return unsaved

	# The shader says which parameters there are and of which type.
	var property := "shader_parameter/" + param_name
	var names: Array = []
	for entry: Dictionary in material.get_property_list():
		if entry["name"].begins_with("shader_parameter/"):
			names.append(entry["name"].trim_prefix("shader_parameter/"))
	if not param_name in names:
		return error_invalid_params("Nothing was changed. The shader has no parameter '%s'. It has: %s" % [param_name, ", ".join(names) if not names.is_empty() else "none, or it does not compile (see get_output_log)"])

	var raw: Variant = params.get("value")
	var old: Variant = material.get(property)
	if raw == null:
		# Back to the default of the shader.
		material.set(property, null)
	else:
		var one := PropertyParser.assign(material, property, raw)
		if not one["ok"] and raw is String:
			# A calculation such as "Vector2(1, 2) * 3".
			var expr := Expression.new()
			if expr.parse(raw) == OK:
				var parsed: Variant = expr.execute([], null, false)
				if parsed != null and not expr.has_execute_failed():
					var again := PropertyParser.assign(material, property, parsed)
					one = again if again["ok"] else one
		if one["ok"] and one["value"] is Resource and not one["value"] is Texture:
			material.set(property, old)
			one = {"ok": false, "error": "'%s' is not a texture" % str(raw)}
		if not one["ok"]:
			return error_invalid_params("Nothing was changed. " + str(one["error"]).replace("shader_parameter/", ""))
	record_values_with_undo([{"target": material, "property": property, "old": old, "value": material.get(property)}], "MCP: Set shader parameter")
	# A material with a file of its own is written when the scene is saved.
	mark_current_scene_unsaved()

	return success({"node_path": node_path, "param": param_name, "value": str(material.get_shader_parameter(param_name))})


func _get_shader_params(params: Dictionary) -> Dictionary:
	var result := require_string(params, "node_path")
	if result[1] != null:
		return result[1]
	var node_path: String = result[0]

	var node := find_node_by_path(node_path)
	if node == null:
		return error_not_found("Node at '%s'" % node_path)

	var material: ShaderMaterial = null
	if node is CanvasItem and (node as CanvasItem).material is ShaderMaterial:
		material = (node as CanvasItem).material
	elif node is MeshInstance3D and (node as MeshInstance3D).material_override is ShaderMaterial:
		material = (node as MeshInstance3D).material_override

	if material == null:
		return error(-32000, "Node has no ShaderMaterial")

	var shader_params: Dictionary = {}
	for prop in material.get_property_list():
		var pname: String = prop["name"]
		if pname.begins_with("shader_parameter/"):
			var key := pname.substr(17)
			var value: Variant = material.get_shader_parameter(key)
			if value == null and material.shader != null:
				shader_params[key] = "%s (default)" % str(RenderingServer.shader_get_parameter_default(material.shader.get_rid(), key))
			else:
				shader_params[key] = str(value)

	return success({"node_path": node_path, "params": shader_params})
