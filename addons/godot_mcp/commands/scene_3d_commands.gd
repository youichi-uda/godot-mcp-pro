@tool
extends "res://addons/godot_mcp/commands/base_command.gd"

const PropertyParser := preload("res://addons/godot_mcp/utils/property_parser.gd")
const NodeUtils := preload("res://addons/godot_mcp/utils/node_utils.gd")
const OwnCopy := preload("res://addons/godot_mcp/utils/own_copy.gd")


func get_commands() -> Dictionary:
	return {
		"add_mesh_instance": _add_mesh_instance,
		"setup_lighting": _setup_lighting,
		"set_material_3d": _set_material_3d,
		"setup_environment": _setup_environment,
		"setup_camera_3d": _setup_camera_3d,
		"add_gridmap": _add_gridmap,
		"get_gridmap_info": _get_gridmap_info,
		"add_trail_3d": _add_trail_3d,
	}


## ─── Helpers ───────────────────────────────────────────────────────────────

## Kept as a thin alias so existing call sites are unchanged; the shared
## helper is the one that does not raise on null, arrays or dictionaries.
func _optional_float(params: Dictionary, key: String, default: float) -> float:
	return optional_float(params, key, default)


func _parse_color_param(params: Dictionary, key: String, default: Color) -> Color:
	return optional_value(params, key, TYPE_COLOR, default)


func _parse_vector3_param(params: Dictionary, key: String, default: Vector3) -> Vector3:
	return optional_value(params, key, TYPE_VECTOR3, default)


## {x: 1} means: the other numbers stay at their default.
func _fill_in(params: Dictionary, key: String, default: Variant) -> void:
	if not params.get(key) is Dictionary or params[key].has("html"):
		return
	var whole: Dictionary = PropertyParser.serialize_value(default)
	whole.erase("html")
	if (params[key] as Dictionary).keys().any(func(name: Variant) -> bool: return whole.has(name)):
		params[key] = whole.merged(params[key], true)


## Every value an object is saved with: {property: value}.
func _stored_values(object: Object) -> Dictionary:
	var out := {}
	for entry: Dictionary in object.get_property_list():
		if entry["usage"] & PROPERTY_USAGE_STORAGE:
			out[entry["name"]] = object.get(entry["name"])
	return out


## Puts back what differs from _stored_values().
func _restore_values(object: Object, before: Dictionary) -> void:
	for property: String in before:
		if object.get(property) != before[property]:
			object.set(property, before[property])


## One undo step for everything that differs from _stored_values(). True when that changes a
## file of its own, too: the one of a resource that other scenes can use.
func _record_changes(object: Object, before: Dictionary, action_name: String, more: Array = []) -> bool:
	var now := _stored_values(object)
	var changes: Array = []
	for property: String in before:
		if now.has(property) and now[property] != before[property]:
			changes.append({"target": object, "property": property, "old": before[property], "value": now[property]})
	changes.append_array(more)
	if changes.is_empty():
		return false
	record_values_with_undo(changes, action_name)
	# A resource with a file of its own has another history than the scene, but
	# it is the scene's save that writes it.
	if object is Resource and not (object as Resource).resource_path.is_empty() and not "::" in (object as Resource).resource_path:
		# Godot writes only files whose resource was changed through set().
		object.set(changes[0]["property"], changes[0]["value"])
		mark_current_scene_unsaved()
		return true
	return false


## cameras: those that are no longer the current one.
func _add_child_with_undo(node: Node, parent: Node, root: Node, action_name: String, cameras: Array = []) -> void:
	var undo_redo := get_undo_redo()
	undo_redo.create_action(action_name)
	undo_redo.add_do_method(parent, "add_child", node, true)
	undo_redo.add_do_method(node, "set_owner", root)
	undo_redo.add_do_reference(node)
	for camera: Camera3D in cameras:
		undo_redo.add_do_property(camera, "current", false)
		undo_redo.add_undo_property(camera, "current", true)
	undo_redo.add_undo_method(parent, "remove_child", node)
	undo_redo.commit_action()


## ─── 1. add_mesh_instance ──────────────────────────────────────────────────

func _add_mesh_instance(params: Dictionary) -> Dictionary:
	var root := get_edited_root()
	if root == null:
		return error_no_scene()

	var parent_path: String = optional_string(params, "parent_path", ".")
	var parent := find_node_by_path(parent_path)
	if parent == null:
		return error_not_found("Parent node '%s'" % parent_path)
	var unsaved := guard_saved_with_scene(parent)
	if not unsaved.is_empty():
		return unsaved

	var node_name: String = optional_string(params, "name", "MeshInstance3D")
	var mesh_type: String = optional_string(params, "mesh_type", "")
	var mesh_file: String = optional_string(params, "mesh_file", "")

	for key: String in ["position", "rotation", "scale"]:
		_fill_in(params, key, Vector3.ONE if key == "scale" else Vector3.ZERO)
	var bad := guard_values(params, {"position": TYPE_VECTOR3, "rotation": TYPE_VECTOR3, "scale": TYPE_VECTOR3})
	if not bad.is_empty():
		return bad
	var notes: Array = []

	if mesh_type.is_empty() and mesh_file.is_empty():
		return error_invalid_params("Either 'mesh_type' or 'mesh_file' is required")

	var mesh_instance := MeshInstance3D.new()
	mesh_instance.name = node_name
	var in_file := Transform3D.IDENTITY

	if not mesh_file.is_empty():
		# Load .glb / .gltf / .obj
		if not ResourceLoader.exists(mesh_file):
			mesh_instance.queue_free()
			return error_not_found("Mesh file '%s'" % mesh_file, "Provide a valid res:// path to .glb, .gltf, or .obj")
		var loaded: Resource = load(mesh_file)
		if loaded is Mesh:
			mesh_instance.mesh = loaded as Mesh
		elif loaded is PackedScene:
			# For .glb/.gltf we instantiate and steal the first MeshInstance3D's mesh
			var scene_instance: Node = (loaded as PackedScene).instantiate()
			var found_mesh: Mesh = null
			var found_node: Node = null
			var mesh_count := 0
			var search_nodes: Array[Node] = [scene_instance]
			while not search_nodes.is_empty():
				var n: Node = search_nodes.pop_front()
				if n is MeshInstance3D and (n as MeshInstance3D).mesh != null:
					mesh_count += 1
					if found_mesh == null:
						found_mesh = (n as MeshInstance3D).mesh
						found_node = n
				for child in n.get_children():
					search_nodes.append(child)
			# Where the file puts the mesh, and how large it is there.
			while found_node != null:
				if found_node is Node3D:
					in_file = (found_node as Node3D).transform * in_file
				found_node = found_node.get_parent()
			scene_instance.queue_free()
			if found_mesh == null:
				mesh_instance.queue_free()
				return error_invalid_params("No mesh found in '%s'" % mesh_file)
			mesh_instance.mesh = found_mesh
			notes.append("%s Skeleton and animations do not come along, and the scene gets a copy of the mesh that does not follow later changes of the file. add_scene_instance adds the whole model and stays linked to it." % \
				("Only the first of the %d meshes in the file is used." % mesh_count if mesh_count > 1 else "Only the mesh is used."))
			if not in_file.is_equal_approx(Transform3D.IDENTITY):
				notes.append("The place, rotation and size that the mesh has in the file are kept; position, rotation and scale come on top.")
		else:
			mesh_instance.queue_free()
			return error_invalid_params("'%s' is not a Mesh or PackedScene" % mesh_file)
		if not (params.get("mesh_properties", {}) as Dictionary).is_empty():
			notes.append("mesh_properties were ignored: they are for primitive meshes, not for a mesh_file.")
	else:
		# Primitive mesh
		var mesh_classes := {
			"BoxMesh": BoxMesh,
			"SphereMesh": SphereMesh,
			"CylinderMesh": CylinderMesh,
			"CapsuleMesh": CapsuleMesh,
			"PlaneMesh": PlaneMesh,
			"PrismMesh": PrismMesh,
			"TorusMesh": TorusMesh,
			"QuadMesh": QuadMesh,
		}
		if not mesh_classes.has(mesh_type):
			mesh_instance.queue_free()
			return error_invalid_params("Unknown mesh_type '%s'. Available: %s" % [mesh_type, mesh_classes.keys()])
		var mesh_res: Mesh = mesh_classes[mesh_type].new()
		# Apply mesh properties if provided
		var mesh_properties: Dictionary = params.get("mesh_properties", {})
		var set_all := PropertyParser.assign_all(mesh_res, mesh_properties)
		if not set_all["ok"]:
			mesh_instance.free()
			return error_invalid_params("Nothing was added. " + set_all["error"])
		notes.append_array(set_all["notes"])
		mesh_instance.mesh = mesh_res

	# Transform
	var position := _parse_vector3_param(params, "position", Vector3.ZERO)
	var rotation_deg := _parse_vector3_param(params, "rotation", Vector3.ZERO)
	var scale_vec := _parse_vector3_param(params, "scale", Vector3.ONE)

	mesh_instance.position = position
	mesh_instance.rotation_degrees = rotation_deg
	mesh_instance.scale = scale_vec
	if not in_file.is_equal_approx(Transform3D.IDENTITY):
		mesh_instance.transform = mesh_instance.transform * in_file

	_add_child_with_undo(mesh_instance, parent, root, "MCP: Add MeshInstance3D")

	var out := {
		"node_path": str(root.get_path_to(mesh_instance)),
		"name": str(mesh_instance.name),
		"mesh_type": mesh_type if mesh_file.is_empty() else mesh_file,
	}
	if not notes.is_empty():
		out["notes"] = notes
	return success(out)


## ─── 2. setup_lighting ────────────────────────────────────────────────────

func _setup_lighting(params: Dictionary) -> Dictionary:
	var root := get_edited_root()
	if root == null:
		return error_no_scene()

	var parent_path: String = optional_string(params, "parent_path", ".")
	var parent := find_node_by_path(parent_path)
	if parent == null:
		return error_not_found("Parent node '%s'" % parent_path)
	var unsaved := guard_saved_with_scene(parent)
	if not unsaved.is_empty():
		return unsaved

	_fill_in(params, "position", Vector3.ZERO)
	_fill_in(params, "rotation", Vector3(-45, -30, 0) if params.get("preset") == "sun" else Vector3.ZERO)
	_fill_in(params, "color", Color.WHITE)
	var bad := guard_values(params, {"color": TYPE_COLOR, "position": TYPE_VECTOR3, "rotation": TYPE_VECTOR3})
	if not bad.is_empty():
		return bad

	var light_type: String = optional_string(params, "light_type", "")
	var preset: String = optional_string(params, "preset", "")
	var node_name: String = optional_string(params, "name", "")
	var asked_type := light_type
	var notes: Array = []

	# Preset configurations
	if not preset.is_empty():
		match preset:
			"sun":
				light_type = "DirectionalLight3D"
				if node_name.is_empty():
					node_name = "SunLight"
			"indoor":
				light_type = "OmniLight3D"
				if node_name.is_empty():
					node_name = "IndoorLight"
			"dramatic":
				light_type = "SpotLight3D"
				if node_name.is_empty():
					node_name = "DramaticLight"
			_:
				return error_invalid_params("Unknown preset '%s'. Available: sun, indoor, dramatic" % preset)

	if light_type.is_empty():
		return error_invalid_params("Either 'light_type' or 'preset' is required")

	var light: Light3D
	match light_type:
		"DirectionalLight3D":
			light = DirectionalLight3D.new()
		"OmniLight3D":
			light = OmniLight3D.new()
		"SpotLight3D":
			light = SpotLight3D.new()
		"AreaLight3D":
			# Godot 4.7+. Never referenced statically so this file still parses on 4.5/4.6.
			if not ClassDB.class_exists("AreaLight3D"):
				return _error_requires_version("light_type 'AreaLight3D'", "4.7")
			light = ClassDB.instantiate("AreaLight3D") as Light3D
		_:
			return error_invalid_params("Unknown light_type '%s'. Available: DirectionalLight3D, OmniLight3D, SpotLight3D, AreaLight3D (Godot 4.7+)" % light_type)

	if node_name.is_empty():
		node_name = light_type
	light.name = node_name
	if not asked_type.is_empty() and asked_type != light_type:
		notes.append("light_type '%s' was ignored: the preset '%s' is a %s." % [asked_type, preset, light_type])
	for key: String in _LIGHT_VALUES:
		if params.has(key) and not light_type in _LIGHT_VALUES[key]:
			notes.append("%s was ignored: a %s has none." % [key, light_type])

	# Common properties
	light.light_color = _parse_color_param(params, "color", Color.WHITE)
	light.light_energy = _optional_float(params, "energy", 1.0)
	light.shadow_enabled = optional_bool(params, "shadows", false)

	# Type-specific properties
	if light is OmniLight3D:
		var omni: OmniLight3D = light as OmniLight3D
		omni.omni_range = _optional_float(params, "range", 5.0)
		omni.omni_attenuation = _optional_float(params, "attenuation", 1.0)
	elif light is SpotLight3D:
		var spot: SpotLight3D = light as SpotLight3D
		spot.spot_range = _optional_float(params, "range", 5.0)
		spot.spot_attenuation = _optional_float(params, "attenuation", 1.0)
		spot.spot_angle = _optional_float(params, "spot_angle", 45.0)
		spot.spot_angle_attenuation = _optional_float(params, "spot_angle_attenuation", 1.0)
	elif light.get_class() == "AreaLight3D":
		var area_err := _apply_area_light_params(light, params)
		if not area_err.is_empty():
			light.free()
			return area_err

	# Apply preset defaults after type creation
	if not preset.is_empty():
		match preset:
			"sun":
				light.light_energy = _optional_float(params, "energy", 1.0)
				light.shadow_enabled = optional_bool(params, "shadows", true)
				light.rotation_degrees = _parse_vector3_param(params, "rotation", Vector3(-45, -30, 0))
			"indoor":
				light.light_energy = _optional_float(params, "energy", 0.8)
				light.light_color = _parse_color_param(params, "color", Color(1.0, 0.95, 0.85))
				if light is OmniLight3D:
					(light as OmniLight3D).omni_range = _optional_float(params, "range", 8.0)
			"dramatic":
				light.light_energy = _optional_float(params, "energy", 2.0)
				light.shadow_enabled = optional_bool(params, "shadows", true)
				if light is SpotLight3D:
					(light as SpotLight3D).spot_angle = _optional_float(params, "spot_angle", 25.0)
					(light as SpotLight3D).spot_range = _optional_float(params, "range", 10.0)

	# Screen-space contact shadows (Godot 4.8+): the per-light switch and blur.
	# Set through set() after a property check so this file still parses and
	# runs on older versions.
	var contact_set := params.has("contact_shadows") or params.has("contact_shadows_blur")
	if contact_set:
		if not _object_has_property(light, "shadow_contact_shadows_allow"):
			light.free()
			return _error_requires_version("contact_shadows", "4.8")
		if params.has("contact_shadows_blur"):
			var blur := _optional_float(params, "contact_shadows_blur", 1.0)
			if blur < 0.0:
				light.free()
				return error_invalid_params("'contact_shadows_blur' must be >= 0")
			light.set("shadow_contact_shadows_blur", blur)
		# A blur value alone implies the feature is wanted; contact_shadows=false still wins.
		light.set("shadow_contact_shadows_allow", optional_bool(params, "contact_shadows", true))

	# Position / rotation
	light.position = _parse_vector3_param(params, "position", Vector3.ZERO)
	if params.has("rotation"):
		light.rotation_degrees = _parse_vector3_param(params, "rotation", light.rotation_degrees)

	_add_child_with_undo(light, parent, root, "MCP: Add %s" % light_type)

	var out := {
		"node_path": str(root.get_path_to(light)),
		"name": str(light.name),
		"light_type": light_type,
		"preset": preset,
	}
	if contact_set:
		out["contact_shadows"] = light.get("shadow_contact_shadows_allow")
		out["contact_shadows_blur"] = light.get("shadow_contact_shadows_blur")
		# The per-light switch is only half of it: Godot draws contact shadows
		# for DirectionalLight3D with shadows on, in the Forward+ renderer, and
		# only while the project-wide setting is enabled (it defaults to off).
		var project_enabled: bool = ProjectSettings.get_setting(_CONTACT_SHADOW_SETTING, false)
		out["contact_shadows_project_setting"] = project_enabled
		if out["contact_shadows"]:
			if not project_enabled:
				notes.append("Contact shadows stay invisible until the project setting '%s' is true (set_project_setting); it is off by default." % _CONTACT_SHADOW_SETTING)
			if not light is DirectionalLight3D:
				notes.append("Godot only draws contact shadows for DirectionalLight3D; on %s the setting is stored but has no visible effect." % light_type)
			elif not light.shadow_enabled:
				notes.append("Contact shadows need the light to cast shadows; pass shadows=true.")
			var renderer := str(ProjectSettings.get_setting("rendering/renderer/rendering_method", "forward_plus"))
			if renderer != "forward_plus":
				notes.append("Contact shadows are only supported by the Forward+ renderer (project uses '%s')." % renderer)
	if not notes.is_empty():
		out["notes"] = notes
	if light_type == "AreaLight3D":
		var area_size: Vector2 = light.get("area_size")
		out["area_size"] = {"x": area_size.x, "y": area_size.y}
		out["area_range"] = light.get("area_range")
		out["area_attenuation"] = light.get("area_attenuation")
		out["area_normalize_energy"] = light.get("area_normalize_energy")
		var area_tex: Variant = light.get("area_texture")
		out["area_texture"] = (area_tex as Resource).resource_path if area_tex is Resource else ""
	return success(out)


## Values that only some lights have.
const _LIGHT_VALUES := {
	"range": ["OmniLight3D", "SpotLight3D", "AreaLight3D"],
	"attenuation": ["OmniLight3D", "SpotLight3D", "AreaLight3D"],
	"spot_angle": ["SpotLight3D"],
	"spot_angle_attenuation": ["SpotLight3D"],
	"area_size": ["AreaLight3D"],
	"area_range": ["AreaLight3D"],
	"area_attenuation": ["AreaLight3D"],
	"area_normalize_energy": ["AreaLight3D"],
	"area_texture": ["AreaLight3D"],
}
const _CONTACT_SHADOW_SETTING := "rendering/lights_and_shadows/contact_shadow/enabled"


func _object_has_property(obj: Object, property: String) -> bool:
	for p: Dictionary in obj.get_property_list():
		if p["name"] == property:
			return true
	return false


## Error for a feature that the running Godot does not have (-32601, the same
## code base_command uses for version-gated tools). Names both the
## required and the running version so the caller can tell the difference
## between a typo and an older editor.
func _error_requires_version(feature: String, required: String) -> Dictionary:
	var running: String = Engine.get_version_info().get("string", "unknown")
	return error(-32601, "%s requires Godot %s+ (running %s)" % [feature, required, running], {
		"required_version": required,
		"running_version": running,
	})


## AreaLight3D (4.7+) properties: area_size, area_range, area_attenuation,
## area_normalize_energy, area_texture. `range`/`attenuation` are accepted as
## aliases for area_range/area_attenuation so the generic params keep working.
## Everything goes through set() so nothing here is resolved at parse time.
func _apply_area_light_params(light: Light3D, params: Dictionary) -> Dictionary:
	if params.has("area_size"):
		var bad := guard_values(params, {"area_size": TYPE_VECTOR2})
		if not bad.is_empty():
			return bad
		var size: Vector2 = optional_value(params, "area_size", TYPE_VECTOR2, Vector2.ONE)
		if size.x <= 0.0 or size.y <= 0.0:
			return error_invalid_params("'area_size' components must be > 0")
		light.set("area_size", size)
	if params.has("area_range") or params.has("range"):
		light.set("area_range", _optional_float(params, "area_range", _optional_float(params, "range", 5.0)))
	if params.has("area_attenuation") or params.has("attenuation"):
		light.set("area_attenuation", _optional_float(params, "area_attenuation", _optional_float(params, "attenuation", 1.0)))
	if params.has("area_normalize_energy"):
		light.set("area_normalize_energy", optional_bool(params, "area_normalize_energy", true))
	var tex_path := optional_string(params, "area_texture", "")
	if not tex_path.is_empty():
		if not ResourceLoader.exists(tex_path):
			return error_not_found("Texture '%s'" % tex_path)
		var tex: Resource = load(tex_path)
		if not tex is Texture2D:
			return error_invalid_params("'%s' is not a Texture2D" % tex_path)
		light.set("area_texture", tex)
	return {}


## ─── 3. set_material_3d ───────────────────────────────────────────────────

func _set_material_3d(params: Dictionary) -> Dictionary:
	var result := require_string(params, "node_path")
	if result[1] != null:
		return result[1]
	var node_path: String = result[0]

	var root := get_edited_root()
	if root == null:
		return error_no_scene()

	var node := find_node_by_path(node_path)
	if node == null:
		return error_not_found("Node '%s'" % node_path)

	if not node is MeshInstance3D:
		return error_invalid_params("Node '%s' is not a MeshInstance3D (is %s)" % [node_path, node.get_class()])

	var mesh_inst: MeshInstance3D = node as MeshInstance3D
	var surface_index: int = optional_int(params, "surface_index", 0)
	var unsaved := guard_saved_with_scene(mesh_inst)
	if not unsaved.is_empty():
		return unsaved
	var surfaces := mesh_inst.get_surface_override_material_count()
	if optional_string(params, "target", "surface").to_lower() != "override" and (surface_index < 0 or surface_index >= surfaces):
		return error_invalid_params("Nothing was changed. '%s' has no surface %d: %s" % [node_path, surface_index,
			"it has no mesh yet" if mesh_inst.mesh == null else "its mesh has %d surface(s), counted from 0" % surfaces])

	_fill_in(params, "albedo_color", Color.WHITE)
	_fill_in(params, "emission", Color.BLACK)
	_fill_in(params, "emission_color", Color.BLACK)
	var bad := guard_values(params, {"albedo_color": TYPE_COLOR, "emission": TYPE_COLOR, "emission_color": TYPE_COLOR})
	if not bad.is_empty():
		return bad
	for key: String in _MATERIAL_MODES:
		if params.has(key) and not (_MATERIAL_MODES[key] as Dictionary).has(str(params[key]).to_upper()):
			return error_invalid_params("Nothing was changed. Unknown %s '%s'. Valid: %s" % [key, params[key], ", ".join(_mode_names(_MATERIAL_MODES[key]))])

	# Validate channel names and the save path before building anything.
	var channels := {}
	for key: String in ["metallic_texture_channel", "roughness_texture_channel", "ao_texture_channel"]:
		if params.has(key):
			var ch := _parse_texture_channel(params[key])
			if ch < 0:
				return error_invalid_params("%s must be one of RED, GREEN, BLUE, ALPHA, GRAYSCALE (got '%s')" % [key, params[key]])
			channels[key] = ch
	var save_path := optional_string(params, "save_path", "")
	if not save_path.is_empty():
		save_path = normalize_project_path(save_path)
		var ext_guard := guard_expected_extension(save_path, ["tres", "res", "material"], "a material resource")
		if not ext_guard.is_empty():
			return ext_guard
		if ResourceLoader.exists(save_path):
			var there: Resource = load(save_path)
			if there != null and not there is Material:
				return error_conflict("Nothing was changed. '%s' holds a %s; saving the material would overwrite it." % [save_path, there.get_class()])
		if FileAccess.file_exists(save_path):
			return error_conflict("Nothing was changed. '%s' exists already, and this tool makes a new material: all other values in the file would be lost, for everything that uses it." % save_path, {
				"suggestion": "To change that material for all that use it, call edit_resource. To give it to this mesh, call update_property with surface_material_override/%d (or material_override) = \"%s\". For a new material, pass another save_path." % [surface_index, save_path],
			})

	var mat := StandardMaterial3D.new()
	var missing_textures: Array = []

	# Albedo
	mat.albedo_color = _parse_color_param(params, "albedo_color", Color.WHITE)
	if params.has("albedo_texture"):
		mat.albedo_texture = _load_texture_param(params, "albedo_texture", missing_textures)

	# PBR
	# Godot multiplies the metallic value by the metallic texture, so with the
	# default metallic of 0 a metallic map would have no effect. When a map is
	# given and no value is, use 1.0 (as Godot's glTF import does).
	var has_metallic_map := params.has("metallic_texture") or params.has("orm_texture")
	mat.metallic = _optional_float(params, "metallic", 1.0 if has_metallic_map else 0.0)
	mat.roughness = _optional_float(params, "roughness", 1.0)

	# Packed ORM texture (glTF convention): R = ambient occlusion,
	# G = roughness, B = metallic. Separate *_texture params below override
	# the corresponding slot.
	if params.has("orm_texture"):
		var orm := _load_texture_param(params, "orm_texture", missing_textures)
		if orm != null:
			mat.ao_enabled = true
			mat.ao_texture = orm
			mat.ao_texture_channel = BaseMaterial3D.TEXTURE_CHANNEL_RED
			mat.roughness_texture = orm
			mat.roughness_texture_channel = BaseMaterial3D.TEXTURE_CHANNEL_GREEN
			mat.metallic_texture = orm
			mat.metallic_texture_channel = BaseMaterial3D.TEXTURE_CHANNEL_BLUE
	if params.has("metallic_texture"):
		mat.metallic_texture = _load_texture_param(params, "metallic_texture", missing_textures)
	if params.has("roughness_texture"):
		mat.roughness_texture = _load_texture_param(params, "roughness_texture", missing_textures)
	if params.has("ao_texture"):
		var ao := _load_texture_param(params, "ao_texture", missing_textures)
		mat.ao_texture = ao
		mat.ao_enabled = ao != null
	if channels.has("metallic_texture_channel"):
		mat.metallic_texture_channel = channels["metallic_texture_channel"]
	if channels.has("roughness_texture_channel"):
		mat.roughness_texture_channel = channels["roughness_texture_channel"]
	if channels.has("ao_texture_channel"):
		mat.ao_texture_channel = channels["ao_texture_channel"]
	if params.has("ao_light_affect"):
		mat.ao_light_affect = clampf(_optional_float(params, "ao_light_affect", 0.0), 0.0, 1.0)
	if params.has("normal_texture"):
		mat.normal_enabled = true
		mat.normal_texture = _load_texture_param(params, "normal_texture", missing_textures)
	if params.has("normal_scale"):
		mat.normal_scale = _optional_float(params, "normal_scale", 1.0)

	# Emission
	if params.has("emission") or params.has("emission_color"):
		mat.emission_enabled = true
		mat.emission = _parse_color_param(params, "emission", _parse_color_param(params, "emission_color", Color.BLACK))
	if params.has("emission_texture"):
		mat.emission_enabled = true
		mat.emission_texture = _load_texture_param(params, "emission_texture", missing_textures)
	if params.has("emission_energy"):
		mat.emission_energy_multiplier = _optional_float(params, "emission_energy", 1.0)

	for key: String in _MATERIAL_MODES:
		if params.has(key):
			mat.set(key, _MATERIAL_MODES[key][str(params[key]).to_upper()])

	# Optionally keep the material as its own resource file, so the scene
	# references it instead of embedding a copy.
	var applied: Material = mat
	if not save_path.is_empty():
		var save_err := save_resource_checked(mat, save_path)
		if not save_err.is_empty():
			return save_err
		mat.take_over_path(save_path)
		take_in_file(save_path)

	# Apply. material_override covers every surface (and glTF scenes whose
	# meshes have several); a surface override covers one surface.
	var target := optional_string(params, "target", "surface").to_lower()
	var before: Material = mesh_inst.material_override
	if target != "override":
		before = mesh_inst.get_surface_override_material(surface_index)
		if before == null:
			before = mesh_inst.mesh.surface_get_material(surface_index)
	var undo_redo := get_undo_redo()
	undo_redo.create_action("MCP: Set material on %s" % mesh_inst.name)
	if target == "override":
		undo_redo.add_do_property(mesh_inst, "material_override", applied)
		undo_redo.add_undo_property(mesh_inst, "material_override", mesh_inst.material_override)
	else:
		var old_mat: Material = mesh_inst.get_surface_override_material(surface_index)
		undo_redo.add_do_method(mesh_inst, "set_surface_override_material", surface_index, applied)
		undo_redo.add_undo_method(mesh_inst, "set_surface_override_material", surface_index, old_mat)
	undo_redo.commit_action()

	var payload := {
		"node_path": str(root.get_path_to(mesh_inst)),
		"surface_index": surface_index,
		"target": "override" if target == "override" else "surface",
		"albedo_color": str(mat.albedo_color),
		"metallic": mat.metallic,
		"roughness": mat.roughness,
		"ao_enabled": mat.ao_enabled,
	}
	if params.has("orm_texture"):
		payload["orm_channels"] = {"ao": "RED", "roughness": "GREEN", "metallic": "BLUE"}
	if not save_path.is_empty():
		payload["saved_path"] = save_path
	if not missing_textures.is_empty():
		payload["missing_textures"] = missing_textures
		payload["warning"] = "Some textures could not be loaded and were left unset. Import them first (wait_for_import)."
	var notes := PackedStringArray()
	if params.has("emission_energy") and not mat.emission_enabled:
		notes.append("emission_energy has no effect: give emission (a color) or emission_texture too.")
	if mat.albedo_color.a < 1.0 and mat.transparency == BaseMaterial3D.TRANSPARENCY_DISABLED:
		notes.append("The alpha of albedo_color has no effect: transparency is DISABLED, so nothing is seen through it. Give transparency (ALPHA) too.")
	if target != "override" and mesh_inst.material_override != null:
		notes.append("Nothing of this is seen: the material_override of this node (%s) covers every surface. Give target 'override' to replace that one, or set material_override to null." % mesh_inst.material_override.get_class())
	var not_kept := _not_kept(before, mat, params)
	if not not_kept.is_empty():
		payload["not_kept"] = not_kept
		notes.append("This tool makes a new material. not_kept is what the one before had and this one has not. To keep it, call again with those values, too; what this tool has no parameter for can be set with execute_editor_script.")
	elif before is ShaderMaterial:
		notes.append("It takes the place of a ShaderMaterial%s." % ("" if before.resource_path.is_empty() or "::" in before.resource_path else " (%s)" % before.resource_path))
	if not notes.is_empty():
		payload["note"] = " ".join(notes)
	return success(payload)


## What the material before had set and the new one has not, without what the caller
## has given: {property: value}.
func _not_kept(before: Material, now: BaseMaterial3D, given: Dictionary) -> Dictionary:
	var out := {}
	if not before is BaseMaterial3D:
		return out
	var plain := StandardMaterial3D.new()
	for info: Dictionary in before.get_property_list():
		var key: String = info["name"]
		if not int(info["usage"]) & PROPERTY_USAGE_STORAGE or given.has(key) or key.begins_with("resource_") or not key in plain:
			continue
		var value: Variant = before.get(key)
		if value == plain.get(key) or now.get(key) != plain.get(key):
			continue
		if value is Object:
			var path := str((value as Resource).resource_path) if value is Resource else ""
			value = value.get_class() if path.is_empty() or "::" in path else path
		elif value is Color:
			value = var_to_str(value)  # "#rrggbb" has no place for more than 1 (HDR)
		elif key.ends_with("_texture_channel"):
			value = ["RED", "GREEN", "BLUE", "ALPHA", "GRAYSCALE"][value]
		elif _MATERIAL_MODES.has(key) and _MATERIAL_MODES[key].find_key(value) != null:
			value = _MATERIAL_MODES[key].find_key(value)
		elif not (value is bool or value is int or value is float):
			value = str(value)
		out[key] = value
	return out


const _MATERIAL_MODES := {
	"transparency": {
		"DISABLED": BaseMaterial3D.TRANSPARENCY_DISABLED, "0": BaseMaterial3D.TRANSPARENCY_DISABLED,
		"ALPHA": BaseMaterial3D.TRANSPARENCY_ALPHA, "1": BaseMaterial3D.TRANSPARENCY_ALPHA,
		"ALPHA_SCISSOR": BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR, "2": BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR,
		"ALPHA_HASH": BaseMaterial3D.TRANSPARENCY_ALPHA_HASH, "3": BaseMaterial3D.TRANSPARENCY_ALPHA_HASH,
		"ALPHA_DEPTH_PRE_PASS": BaseMaterial3D.TRANSPARENCY_ALPHA_DEPTH_PRE_PASS, "4": BaseMaterial3D.TRANSPARENCY_ALPHA_DEPTH_PRE_PASS,
	},
	"cull_mode": {
		"BACK": BaseMaterial3D.CULL_BACK, "0": BaseMaterial3D.CULL_BACK,
		"FRONT": BaseMaterial3D.CULL_FRONT, "1": BaseMaterial3D.CULL_FRONT,
		"DISABLED": BaseMaterial3D.CULL_DISABLED, "2": BaseMaterial3D.CULL_DISABLED,
	},
}


## The names of a table like the one above, without the numbers.
func _mode_names(modes: Dictionary) -> PackedStringArray:
	return PackedStringArray(modes.keys().filter(func(name: String) -> bool: return not name.is_valid_int()))


## Loads a texture param; records the path in `missing` when it cannot.
func _load_texture_param(params: Dictionary, key: String, missing: Array) -> Texture2D:
	var tex_path := str(params.get(key, ""))
	if tex_path.is_empty():
		return null
	if not ResourceLoader.exists(tex_path):
		missing.append({"param": key, "path": tex_path})
		return null
	var tex := load(tex_path) as Texture2D
	if tex == null:
		missing.append({"param": key, "path": tex_path, "reason": "not a Texture2D"})
	return tex


## "RED"/"r"/0 ... -> BaseMaterial3D.TextureChannel, or -1 when unknown.
func _parse_texture_channel(value: Variant) -> int:
	# JSON numbers arrive as floats; compare them as whole numbers.
	var v := str(int(value)) if (value is float or value is int) else str(value).strip_edges().to_upper()
	match v:
		"RED", "R", "0":
			return BaseMaterial3D.TEXTURE_CHANNEL_RED
		"GREEN", "G", "1":
			return BaseMaterial3D.TEXTURE_CHANNEL_GREEN
		"BLUE", "B", "2":
			return BaseMaterial3D.TEXTURE_CHANNEL_BLUE
		"ALPHA", "A", "3":
			return BaseMaterial3D.TEXTURE_CHANNEL_ALPHA
		"GRAYSCALE", "GREYSCALE", "GRAY", "4":
			return BaseMaterial3D.TEXTURE_CHANNEL_GRAYSCALE
	return -1


## ─── 4. setup_environment ─────────────────────────────────────────────────

func _setup_environment(params: Dictionary) -> Dictionary:
	var root := get_edited_root()
	if root == null:
		return error_no_scene()

	var parent_path: String = optional_string(params, "parent_path", ".")
	var parent := find_node_by_path(parent_path)
	if parent == null:
		return error_not_found("Parent node '%s'" % parent_path)
	var unsaved := guard_saved_with_scene(parent)
	if not unsaved.is_empty():
		return unsaved

	var node_name: String = optional_string(params, "name", "WorldEnvironment")

	# Everything is checked before anything is made or changed.
	for key: String in _ENVIRONMENT_MODES:
		if params.has(key) and not (_ENVIRONMENT_MODES[key] as Dictionary).has(str(params[key]).to_upper()):
			return error_invalid_params("Nothing was changed. Unknown %s '%s'. Valid: %s" % [key, params[key], ", ".join(_mode_names(_ENVIRONMENT_MODES[key]))])
	var node_path: String = optional_string(params, "node_path", "")
	var world_env: WorldEnvironment = null
	if not node_path.is_empty():
		world_env = find_node_by_path(node_path) as WorldEnvironment
		if world_env == null:
			return error_not_found("WorldEnvironment '%s'" % node_path, "Leave node_path out to add a new one.")
		unsaved = guard_saved_with_scene(world_env)
		if not unsaved.is_empty():
			return unsaved
	var is_existing := world_env != null
	var without_effect: Array[String] = []
	if not is_existing and parent.get_viewport() != null:
		# Godot uses only the first one of a world that has an environment. The new one
		# becomes the last child of its parent.
		var world := parent.get_viewport().find_world_3d()
		for other: WorldEnvironment in root.find_children("*", "WorldEnvironment", true, false) + ([root] if root is WorldEnvironment else []):
			if other.environment != null and other.get_viewport() != null and other.get_viewport().find_world_3d() == world:
				if other != parent and not parent.is_ancestor_of(other) and other.is_greater_than(parent):
					without_effect.append(str(root.get_path_to(other)))
					continue
				var way := "Pass node_path '%s' to change that one, or delete it first." % root.get_path_to(other)
				if other.owner != null and not is_saved_with_scene(other):
					way = "It belongs to the instanced scene '%s'. Open that and change it there, or give a parent_path that stands before '%s' in the scene tree: the new one is then the first." % [other.owner.scene_file_path, root.get_path_to(other.owner)]
				return error_conflict("Nothing was added. The scene already has the WorldEnvironment '%s', and only the first one has an effect." % root.get_path_to(other), {"suggestion": way})
	var env: Environment = world_env.environment if is_existing else null
	var has_own_env := env != null
	if env == null:
		env = Environment.new()
	unsaved = guard_own_resource(env)
	if not unsaved.is_empty():
		return unsaved

	for key: String in ["background_color", "ambient_light_color", "fog_light_color"]:
		_fill_in(params, key, env.get(key))
	var bad := guard_values(params, {"background_color": TYPE_COLOR, "ambient_light_color": TYPE_COLOR, "fog_light_color": TYPE_COLOR})
	if not bad.is_empty():
		return bad

	# Procedural sky: a copy of the one that is there, with the given values.
	var sky: Sky = null
	var replaced_sky := ""
	var copied: Array = []
	var sky_params: Dictionary = params["sky"] if params.get("sky") is Dictionary else {}
	if params.get("sky") is Dictionary or (env.sky == null and str(params.get("background_mode", "" if has_own_env else "sky")).to_lower() == "sky"):
		var sky_mat := ProceduralSkyMaterial.new()
		if env.sky != null:
			sky = env.sky.duplicate()
			copied.append(env.sky)
			var there := env.sky.sky_material
			if there is ProceduralSkyMaterial:
				sky_mat = there.duplicate()
				copied.append(there)
			elif there != null:
				if not optional_bool(params, "replace_sky", false):
					return error_conflict("Nothing was changed. The sky of '%s' is drawn by a %s, which has no such values: a ProceduralSkyMaterial would take its place." % [root.get_path_to(world_env), there.get_class()], {
						"suggestion": "To keep it, leave 'sky' out; its own values are in environment.sky.sky_material. To have the new sky instead, pass replace_sky: true.",
					})
				replaced_sky = there.get_class()
		else:
			sky = Sky.new()
		for key: String in sky_params:
			if key.ends_with("_color"):
				_fill_in(sky_params, key, sky_mat.get(key))
		var set_sky := PropertyParser.assign_all(sky_mat, sky_params)
		if not set_sky["ok"]:
			return error_invalid_params("Nothing was changed. sky: " + set_sky["error"])
		sky.sky_material = sky_mat

	var before := _stored_values(env)
	var notes: Array = []
	if params.has("background_mode"):
		env.background_mode = _ENVIRONMENT_MODES["background_mode"][str(params["background_mode"]).to_upper()]
	elif not has_own_env:
		env.background_mode = Environment.BG_SKY
	if env.background_mode == Environment.BG_COLOR and not has_own_env and not params.has("background_color"):
		env.background_color = Color(0.3, 0.3, 0.3)
	if sky != null:
		env.sky = sky
		if params.get("sky") is Dictionary and env.background_mode != Environment.BG_SKY:
			if params.has("background_mode"):
				notes.append("background_mode is 'sky' because sky values were given.")
			env.background_mode = Environment.BG_SKY
	for key: String in ["ambient_light_source", "tonemap_mode"]:
		if params.has(key):
			env.set(key, _ENVIRONMENT_MODES[key][str(params[key]).to_upper()])
	for key: String in _ENVIRONMENT_VALUES:
		if params.has(key):
			var one := PropertyParser.assign(env, key, params[key])
			if not one["ok"]:
				_restore_values(env, before)
				return error_invalid_params("Nothing was changed. " + one["error"])
			if not (one["note"] as String).is_empty():
				notes.append(one["note"])
	for effect: String in ["fog", "glow", "ssao", "ssr"]:
		if not env.get(effect + "_enabled") and params.keys().any(func(key: String) -> bool: return key.begins_with(effect + "_") and key != effect + "_enabled"):
			notes.append("The %s values are set but not visible: %s_enabled is false." % [effect, effect])
	if params.has("background_color") and env.background_mode != Environment.BG_COLOR:
		notes.append("background_color is set but not visible: it needs background_mode 'color'.")
	var ambient := _ambient_without_effect(env, params)
	if not ambient.is_empty():
		notes.append(ambient)

	var in_file := false
	if not is_existing:
		world_env = WorldEnvironment.new()
		world_env.name = node_name
		world_env.environment = env
	elif has_own_env:
		in_file = _record_changes(env, before, "MCP: Change environment")
	else:
		set_property_with_undo(world_env, "environment", env, "MCP: Set environment")

	if not is_existing:
		_add_child_with_undo(world_env, parent, root, "MCP: Add WorldEnvironment")

	var features: Array = []
	if env.fog_enabled: features.append("fog")
	if env.glow_enabled: features.append("glow")
	if env.ssao_enabled: features.append("ssao")
	if env.ssr_enabled: features.append("ssr")
	if env.sdfgi_enabled: features.append("sdfgi")

	var modes: Dictionary = _ENVIRONMENT_MODES["background_mode"]
	var mode_name: Variant = modes.find_key(env.background_mode)
	var out := {
		"node_path": str(root.get_path_to(world_env)),
		"name": str(world_env.name),
		"background_mode": str(mode_name).to_lower() if mode_name != null else str(env.background_mode),
		"features": features,
		"is_existing": is_existing,
	}
	if not replaced_sky.is_empty():
		out["replaced_sky"] = replaced_sky
	if in_file:
		out["also_changes_file"] = env.resource_path
		out["shared"] = "This environment is a file, so everything else that uses it changes, too, once this scene is saved (undo takes it back)."
	OwnCopy.tell(out, copied)
	if not without_effect.is_empty():
		notes.append("Only the first WorldEnvironment in the scene tree has an effect. That is the new one now, and no longer: %s." % ", ".join(without_effect))
	if not notes.is_empty():
		out["notes"] = notes
	return success(out)


## Why the ambient light that was given is not seen, or "". Its color counts with the source
## COLOR, and where the light comes from a sky: when there is none, or for the share that
## ambient_light_sky_contribution leaves to it.
func _ambient_without_effect(env: Environment, params: Dictionary) -> String:
	var given := PackedStringArray(["ambient_light_color", "ambient_light_energy"].filter(func(key: String) -> bool: return params.has(key)))
	if given.is_empty():
		return ""
	var source := env.ambient_light_source
	var from_sky := source == Environment.AMBIENT_SOURCE_SKY or (source == Environment.AMBIENT_SOURCE_BG and env.background_mode == Environment.BG_SKY)
	var is_black := Color(env.ambient_light_color, 1.0) == Color.BLACK
	var why := ""
	if source != Environment.AMBIENT_SOURCE_COLOR and not (from_sky and (env.sky == null or env.ambient_light_sky_contribution < 1.0)):
		why = "ambient_light_source has to be 'COLOR', not '%s'" % (_ENVIRONMENT_MODES["ambient_light_source"] as Dictionary).find_key(source)
		if is_black and not params.has("ambient_light_color"):
			why += ", and ambient_light_color is black"
	elif is_black and not params.has("ambient_light_color"):
		why = "ambient_light_color is black"
	elif env.ambient_light_energy == 0.0 and not params.has("ambient_light_energy"):
		why = "ambient_light_energy is 0"
	else:
		return ""
	return "%s %s set but not visible: %s." % [" and ".join(given), "is" if given.size() == 1 else "are", why]


const _ENVIRONMENT_MODES := {
	"background_mode": {
		"SKY": Environment.BG_SKY, "COLOR": Environment.BG_COLOR,
		"CANVAS": Environment.BG_CANVAS, "CLEAR_COLOR": Environment.BG_CLEAR_COLOR,
	},
	"ambient_light_source": {
		"BACKGROUND": Environment.AMBIENT_SOURCE_BG, "0": Environment.AMBIENT_SOURCE_BG,
		"DISABLED": Environment.AMBIENT_SOURCE_DISABLED, "1": Environment.AMBIENT_SOURCE_DISABLED,
		"COLOR": Environment.AMBIENT_SOURCE_COLOR, "2": Environment.AMBIENT_SOURCE_COLOR,
		"SKY": Environment.AMBIENT_SOURCE_SKY, "3": Environment.AMBIENT_SOURCE_SKY,
	},
	"tonemap_mode": {
		"LINEAR": 0, "0": 0, "REINHARD": 1, "REINHARDT": 1, "1": 1, "FILMIC": 2, "2": 2, "ACES": 3, "3": 3, "AGX": 4, "4": 4,
	},
}
## The switches first: Godot shows some values only while they are on.
const _ENVIRONMENT_VALUES: Array[String] = [
	"background_color", "ambient_light_color", "ambient_light_energy", "tonemap_exposure", "tonemap_white",
	"fog_enabled", "fog_light_color", "fog_density", "fog_light_energy",
	"glow_enabled", "glow_intensity", "glow_strength", "glow_bloom",
	"ssao_enabled", "ssao_radius", "ssao_intensity",
	"ssr_enabled", "ssr_max_steps", "ssr_fade_in", "ssr_fade_out", "sdfgi_enabled",
]


## ─── 5. setup_camera_3d ──────────────────────────────────────────────────

func _setup_camera_3d(params: Dictionary) -> Dictionary:
	var root := get_edited_root()
	if root == null:
		return error_no_scene()

	var parent_path: String = optional_string(params, "parent_path", ".")
	var parent := find_node_by_path(parent_path)
	if parent == null:
		return error_not_found("Parent node '%s'" % parent_path)
	var unsaved := guard_saved_with_scene(parent)
	if not unsaved.is_empty():
		return unsaved

	# Check if we're configuring an existing camera
	var node_path: String = optional_string(params, "node_path", "")
	var camera: Camera3D = null
	if not node_path.is_empty():
		var existing := find_node_by_path(node_path)
		if existing == null:
			return error_not_found("Camera3D '%s'" % node_path, "Leave node_path out to add a new one.")
		if not existing is Camera3D:
			return error_invalid_params("Node '%s' is not a Camera3D (is %s)" % [node_path, existing.get_class()])
		camera = existing as Camera3D
		unsaved = guard_saved_with_scene(camera)
		if not unsaved.is_empty():
			return unsaved
	var is_existing := camera != null

	var projection_str: String = optional_string(params, "projection", "").to_lower()
	if not projection_str.is_empty() and not _PROJECTIONS.has(projection_str):
		return error_invalid_params("Nothing was changed. Unknown projection '%s'. Valid: perspective, orthogonal, frustum" % projection_str)
	_fill_in(params, "position", camera.position if is_existing else Vector3(0, 1, 3))
	_fill_in(params, "rotation", camera.rotation_degrees if is_existing else Vector3.ZERO)
	_fill_in(params, "look_at", Vector3.ZERO)
	var bad := guard_values(params, {"position": TYPE_VECTOR3, "rotation": TYPE_VECTOR3, "look_at": TYPE_VECTOR3})
	if not bad.is_empty():
		return bad
	var environment: Environment = null
	if params.has("environment_path"):
		var env_path := str(params["environment_path"])
		if ResourceLoader.exists(env_path):
			environment = load(env_path) as Environment
		if environment == null:
			return error_invalid_params("Nothing was changed. '%s' is not an Environment resource that loads" % env_path)

	if not is_existing:
		camera = Camera3D.new()
		camera.name = optional_string(params, "name", "Camera3D")
	var before := _stored_values(camera)
	if not projection_str.is_empty():
		camera.projection = _PROJECTIONS[projection_str]
	for key: String in ["fov", "size", "near", "far", "cull_mask"]:
		if params.has(key):
			var one := PropertyParser.assign(camera, key, params[key])
			if not one["ok"]:
				return _camera_refused(camera, before if is_existing else {}, one["error"])
	# Only when asked: the camera that is current stays so.
	if params.has("current"):
		camera.current = optional_bool(params, "current", false)

	# Transform
	camera.position = _parse_vector3_param(params, "position", camera.position if is_existing else Vector3(0, 1, 3))
	if params.has("rotation"):
		camera.rotation_degrees = _parse_vector3_param(params, "rotation", camera.rotation_degrees)
	if params.has("look_at"):
		# A new camera is not in the tree yet, where look_at() fails: bring the
		# global target into the parent's space and build the basis by hand.
		var target := _parse_vector3_param(params, "look_at", Vector3.ZERO)
		var space := parent as Node3D if not is_existing else camera.get_parent() as Node3D
		var to_local := Transform3D.IDENTITY
		if space != null and space.is_inside_tree() and not camera.top_level:
			to_local = space.global_transform.affine_inverse()
			target = to_local * target
		var direction := target - camera.position
		if direction.is_zero_approx():
			return _camera_refused(camera, before if is_existing else {}, "look_at is the place of the camera itself")
		# Up in the world, also below a parent that is tilted.
		var up := (to_local.basis * Vector3.UP).normalized()
		if absf(direction.normalized().dot(up)) >= 0.999:
			up = (to_local.basis * Vector3.FORWARD).normalized()
		var size := camera.scale
		camera.basis = Basis.looking_at(direction, up)
		camera.scale = size

	if environment != null:
		camera.environment = environment

	# With two current ones the game shows the one that comes last in the tree.
	var others: Array = []
	if camera.current and params.has("current"):
		var viewport := camera.get_viewport() if is_existing else parent.get_viewport()
		for other: Camera3D in root.find_children("*", "Camera3D", true, false) + ([root] if root is Camera3D else []):
			if other != camera and other.current and other.get_viewport() == viewport:
				others.append(other)
	if is_existing:
		for other: Camera3D in others:
			other.current = false
		_record_changes(camera, before, "MCP: Change Camera3D", others.map(func(other: Camera3D) -> Dictionary:
			return {"target": other, "property": "current", "old": true, "value": false}))
	else:
		_add_child_with_undo(camera, parent, root, "MCP: Add Camera3D", others)

	var out := {
		"node_path": str(root.get_path_to(camera)),
		"name": str(camera.name),
		"projection": ["perspective", "orthogonal", "frustum"][camera.projection],
		"fov": camera.fov,
		"current": camera.current,
		"position": str(camera.position),
		"is_existing": is_existing,
	}
	if not others.is_empty():
		out["current_removed_from"] = others.map(func(other: Camera3D) -> String: return str(root.get_path_to(other)))
		var inside := others.filter(func(other: Camera3D) -> bool: return other.owner != root and other != root and not root.is_editable_instance(other.owner))
		if not inside.is_empty():
			out["warning"] = "%s is part of an instanced scene, where this change is not saved: turn current off in that scene." % ", ".join(PackedStringArray(inside.map(func(other: Camera3D) -> String: return str(root.get_path_to(other)))))
	return success(out)


const _PROJECTIONS := {
	"perspective": Camera3D.PROJECTION_PERSPECTIVE, "0": Camera3D.PROJECTION_PERSPECTIVE,
	"orthogonal": Camera3D.PROJECTION_ORTHOGONAL, "orthographic": Camera3D.PROJECTION_ORTHOGONAL, "1": Camera3D.PROJECTION_ORTHOGONAL,
	"frustum": Camera3D.PROJECTION_FRUSTUM, "2": Camera3D.PROJECTION_FRUSTUM,
}


## before: what an existing camera had; {} for a new one, which is thrown away.
func _camera_refused(camera: Camera3D, before: Dictionary, reason: String) -> Dictionary:
	if before.is_empty():
		camera.free()
	else:
		_restore_values(camera, before)
	return error_invalid_params("Nothing was changed. " + reason)


## ─── 6. add_gridmap ──────────────────────────────────────────────────────

func _add_gridmap(params: Dictionary) -> Dictionary:
	var root := get_edited_root()
	if root == null:
		return error_no_scene()

	var parent_path: String = optional_string(params, "parent_path", ".")
	var parent := find_node_by_path(parent_path)
	if parent == null:
		return error_not_found("Parent node '%s'" % parent_path)
	var unsaved := guard_saved_with_scene(parent)
	if not unsaved.is_empty():
		return unsaved

	var node_name: String = optional_string(params, "name", "GridMap")

	# Check for existing GridMap to configure
	var node_path: String = optional_string(params, "node_path", "")
	var gridmap: GridMap = null
	var is_existing := false

	if not node_path.is_empty():
		var existing := find_node_by_path(node_path)
		if existing != null and existing is GridMap:
			gridmap = existing as GridMap
			is_existing = true
			unsaved = guard_saved_with_scene(gridmap)
			if not unsaved.is_empty():
				return unsaved
		elif existing != null:
			return error_invalid_params("Node '%s' is not a GridMap (is %s)" % [node_path, existing.get_class()])
		else:
			return error_not_found("GridMap '%s'" % node_path, "Leave node_path out to add a new one.")

	_fill_in(params, "cell_size", Vector3(2, 2, 2))
	_fill_in(params, "position", gridmap.position if is_existing else Vector3.ZERO)
	var bad := guard_values(params, {"cell_size": TYPE_VECTOR3, "position": TYPE_VECTOR3})
	if not bad.is_empty():
		return bad
	var library: MeshLibrary = gridmap.mesh_library if is_existing else null
	if params.has("mesh_library_path"):
		var lib_path := str(params["mesh_library_path"])
		if not ResourceLoader.exists(lib_path):
			return error_not_found("MeshLibrary '%s'" % lib_path, "Provide a valid res:// path to a .meshlib or .tres file")
		library = load(lib_path) as MeshLibrary
		if library == null:
			return error_invalid_params("'%s' is not a MeshLibrary" % lib_path)
	var cells: Array = params.get("cells", [])
	for cell: Variant in cells:
		if not cell is Dictionary:
			return error_invalid_params("Nothing was changed. A cell must be {x, y, z, item, orientation}, not %s" % JSON.stringify(cell))
		var item := int(cell.get("item", 0))
		if library != null and item != GridMap.INVALID_CELL_ITEM and not item in library.get_item_list():
			return error_invalid_params("Nothing was changed. The mesh library has no item %d. Items: %s" % [item, ", ".join(Array(library.get_item_list()).slice(0, 40).map(func(id: int) -> String: return "%d (%s)" % [id, library.get_item_name(id)]))])
		if int(cell.get("orientation", 0)) < 0 or int(cell.get("orientation", 0)) > 23:
			return error_invalid_params("Nothing was changed. 'orientation' must be 0 to 23, not %s" % cell["orientation"])

	if gridmap == null:
		gridmap = GridMap.new()
		gridmap.name = node_name

	var before := _stored_values(gridmap) if is_existing else {}
	if params.has("mesh_library_path"):
		gridmap.mesh_library = library

	# Cell size
	if params.has("cell_size"):
		gridmap.cell_size = _parse_vector3_param(params, "cell_size", Vector3(2, 2, 2))

	# Position
	gridmap.position = _parse_vector3_param(params, "position", gridmap.position if is_existing else Vector3.ZERO)

	if not is_existing:
		_add_child_with_undo(gridmap, parent, root, "MCP: Add GridMap")

	# Set cells. Godot refuses one that is too far away.
	var cells_set: int = 0
	for cell: Dictionary in cells:
		var place := Vector3i(int(cell.get("x", 0)), int(cell.get("y", 0)), int(cell.get("z", 0)))
		gridmap.set_cell_item(place, int(cell.get("item", 0)), int(cell.get("orientation", 0)))
		if gridmap.get_cell_item(place) == int(cell.get("item", 0)):
			cells_set += 1
	if is_existing:
		_record_changes(gridmap, before, "MCP: Change GridMap")

	var out := {
		"node_path": str(root.get_path_to(gridmap)),
		"name": str(gridmap.name),
		"cells_set": cells_set,
		"is_existing": is_existing,
		"has_mesh_library": gridmap.mesh_library != null,
	}
	if cells_set < cells.size():
		out["warning"] = "Godot did not take %d of the cells: they are too far away." % (cells.size() - cells_set)
	elif cells_set > 0 and gridmap.mesh_library == null:
		out["warning"] = "The cells are stored but nothing is drawn: the GridMap has no mesh library (mesh_library_path)."
	return success(out)


## ─── 7. get_gridmap_info ─────────────────────────────────────────────────

## Parses cell bounds given as {min, max} (both corners inclusive) or
## {position, size} (half-open like Godot's AABB: size cells from position,
## so size (1,1,1) is exactly one cell). Returned as an AABB whose end is the
## inclusive last cell, which is what _cell_in_bounds expects. Returns
## [aabb_or_null, error_or_null].
func _parse_cell_bounds(value: Variant) -> Array:
	if not value is Dictionary:
		return [null, error_invalid_params("'bounds' must be {position:{x,y,z}, size:{x,y,z}} or {min:{x,y,z}, max:{x,y,z}} in cell coordinates")]
	var d: Dictionary = value
	var zero := Vector3.ZERO
	if d.has("min") and d.has("max"):
		var mn := _parse_vector3_param(d, "min", zero)
		var mx := _parse_vector3_param(d, "max", zero)
		return [AABB(mn, mx - mn).abs(), null]
	if d.has("position") and d.has("size"):
		var pos := _parse_vector3_param(d, "position", zero)
		var size := _parse_vector3_param(d, "size", zero)
		if size.x < 1 or size.y < 1 or size.z < 1:
			return [null, error_invalid_params("'bounds.size' must be at least 1 cell on every axis")]
		return [AABB(pos, size - Vector3.ONE), null]
	return [null, error_invalid_params("'bounds' needs either position+size or min+max")]


## Inclusive integer containment: a bounds of min (0,0,0) max (3,0,0) holds
## cells x = 0..3.
func _cell_in_bounds(cell: Vector3i, bounds: AABB) -> bool:
	var mn := bounds.position
	var mx := bounds.end
	return cell.x >= mn.x and cell.x <= mx.x \
		and cell.y >= mn.y and cell.y <= mx.y \
		and cell.z >= mn.z and cell.z <= mx.z


func _vec3i_dict(v: Vector3i) -> Dictionary:
	return {"x": v.x, "y": v.y, "z": v.z}


func _get_gridmap_info(params: Dictionary) -> Dictionary:
	var result := require_string(params, "node_path")
	if result[1] != null:
		return result[1]
	var node_path: String = result[0]

	var root := get_edited_root()
	if root == null:
		return error_no_scene()

	var node := find_node_by_path(node_path)
	if node == null:
		return error_not_found("Node '%s'" % node_path, "Use find_nodes_by_type with type 'GridMap'")
	if not node is GridMap:
		return error_invalid_params("Node '%s' is not a GridMap (is %s)" % [node_path, node.get_class()])
	var gridmap := node as GridMap

	var has_item_filter := params.has("item")
	var item_filter: int = optional_int(params, "item", -1)
	var has_bounds := params.has("bounds")
	var bounds := AABB()
	if has_bounds:
		var b := _parse_cell_bounds(params["bounds"])
		if b[1] != null:
			return b[1]
		bounds = b[0]
	var list_cells: bool = optional_bool(params, "list_cells", has_item_filter or has_bounds)
	var max_cells: int = maxi(optional_int(params, "max_cells", 500), 0)
	var include_octants: bool = optional_bool(params, "include_octants", true)
	var max_octants: int = maxi(optional_int(params, "max_octants", 200), 0)

	var lib := gridmap.mesh_library
	var info := {
		"node_path": str(root.get_path_to(gridmap)),
		"godot_version": Engine.get_version_info().get("string", ""),
		"mesh_library": (lib.resource_path if not lib.resource_path.is_empty() else "<embedded>") if lib != null else null,
		"cell_size": {"x": gridmap.cell_size.x, "y": gridmap.cell_size.y, "z": gridmap.cell_size.z},
		"cell_center": {"x": gridmap.cell_center_x, "y": gridmap.cell_center_y, "z": gridmap.cell_center_z},
		"octant_size": gridmap.cell_octant_size,
	}

	var used: Array[Vector3i] = gridmap.get_used_cells()
	info["used_cell_count"] = used.size()

	# Bounds of all used cells (cell coordinates, inclusive) and per-item counts.
	var item_counts := {}
	var has_any := false
	var mn := Vector3i.ZERO
	var mx := Vector3i.ZERO
	for cell: Vector3i in used:
		var item := gridmap.get_cell_item(cell)
		item_counts[item] = int(item_counts.get(item, 0)) + 1
		if not has_any:
			mn = cell
			mx = cell
			has_any = true
		else:
			mn = mn.min(cell)
			mx = mx.max(cell)
	if has_any:
		info["bounds"] = {
			"min": _vec3i_dict(mn),
			"max": _vec3i_dict(mx),
			"size": _vec3i_dict(mx - mn + Vector3i.ONE),
		}
	else:
		info["bounds"] = null

	var items: Array = []
	var item_ids := item_counts.keys()
	item_ids.sort()
	for item_id: int in item_ids:
		var entry := {"item": item_id, "count": item_counts[item_id]}
		if lib != null and lib.get_item_list().has(item_id):
			entry["name"] = lib.get_item_name(item_id)
		items.append(entry)
	info["items"] = items

	# Cell listing, filtered and capped so the response stays small.
	if list_cells:
		var cells: Array = []
		var matched := 0
		for cell: Vector3i in used:
			var item := gridmap.get_cell_item(cell)
			if has_item_filter and item != item_filter:
				continue
			if has_bounds and not _cell_in_bounds(cell, bounds):
				continue
			matched += 1
			if cells.size() < max_cells:
				cells.append({
					"x": cell.x, "y": cell.y, "z": cell.z,
					"item": item,
					"orientation": gridmap.get_cell_item_orientation(cell),
				})
		info["cells"] = cells
		info["matched_cell_count"] = matched
		info["cells_truncated"] = matched > cells.size()
		if has_item_filter:
			info["item_filter"] = item_filter
		if has_bounds:
			info["bounds_filter"] = {
				"min": {"x": bounds.position.x, "y": bounds.position.y, "z": bounds.position.z},
				"max": {"x": bounds.end.x, "y": bounds.end.y, "z": bounds.end.z},
			}

	# Octant summary: the octant query API only exists on Godot 4.7+.
	if include_octants:
		if gridmap.has_method("get_used_octants") and gridmap.has_method("get_octant_coords_from_cell_coords"):
			var octants: Array = gridmap.call("get_used_octants_by_item", item_filter) if has_item_filter \
				else gridmap.call("get_used_octants")
			# Cell counts per octant are grouped from the used cells through the
			# engine's own cell->octant mapping.
			var per_octant := {}
			for cell: Vector3i in used:
				if has_item_filter and gridmap.get_cell_item(cell) != item_filter:
					continue
				var oc: Vector3i = gridmap.call("get_octant_coords_from_cell_coords", cell)
				per_octant[oc] = int(per_octant.get(oc, 0)) + 1
			var octant_list: Array = []
			for oc: Vector3i in octants:
				if octant_list.size() >= max_octants:
					break
				octant_list.append({"x": oc.x, "y": oc.y, "z": oc.z, "cell_count": int(per_octant.get(oc, 0))})
			var octant_info := {
				"available": true,
				"used_octant_count": octants.size(),
				"octants": octant_list,
				"octants_truncated": octants.size() > octant_list.size(),
			}
			if has_bounds:
				# Filter the used octants here instead of calling the engine's
				# get_used_octants_in_bounds(): that walks every octant
				# coordinate inside the bounds volume, so a huge box froze the
				# editor even on an empty map. Octant o covers cells
				# o*size .. o*size+size-1 on each axis.
				var osz := int(gridmap.cell_octant_size)
				var bmin := Vector3i(bounds.position)
				var bmax := Vector3i(bounds.position + bounds.size)
				var ib: Array = []
				for oc: Vector3i in octants:
					var lo := oc * osz
					var hi := lo + Vector3i(osz - 1, osz - 1, osz - 1)
					if hi.x < bmin.x or lo.x > bmax.x or hi.y < bmin.y or lo.y > bmax.y or hi.z < bmin.z or lo.z > bmax.z:
						continue
					if ib.size() >= max_octants:
						break
					ib.append(_vec3i_dict(oc))
				octant_info["used_octants_in_bounds"] = ib
			info["octants"] = octant_info
		else:
			info["octants"] = {
				"available": false,
				"reason": "Octant queries (get_used_octants etc.) require Godot 4.7+; running %s" % Engine.get_version_info().get("string", "unknown"),
			}

	return success(info)


## ─── 8. add_trail_3d (Godot 4.8+) ────────────────────────────────────────

## Trail3D / LineBase3D enum values by request name. The classes do not exist
## before Godot 4.8, so they are never referenced statically: the constants
## are resolved by name at runtime (verified on 4.8 beta 5: LIMIT_MODE_LIFETIME=0,
## LIMIT_MODE_MAX_LENGTH=1; MESH_ALIGNMENT_LOCAL=0, _BILLBOARD=1;
## MATERIAL_MODE_MIX=0, _ADD=1; TILING_MODE_STRETCH=0, _TILE=1).
const _TRAIL_ENUMS := {
	"limit_mode": {"class": "Trail3D", "values": {"lifetime": "LIMIT_MODE_LIFETIME", "max_length": "LIMIT_MODE_MAX_LENGTH"}},
	"alignment": {"class": "LineBase3D", "property": "mesh_alignment", "values": {"local": "MESH_ALIGNMENT_LOCAL", "billboard": "MESH_ALIGNMENT_BILLBOARD"}},
	"material_mode": {"class": "LineBase3D", "values": {"mix": "MATERIAL_MODE_MIX", "add": "MATERIAL_MODE_ADD"}},
	"tiling_mode": {"class": "LineBase3D", "values": {"stretch": "TILING_MODE_STRETCH", "tile": "TILING_MODE_TILE"}},
}
## Numeric Trail3D properties -> [request key, minimum (exclusive when the
## third entry is true)].
const _TRAIL_FLOATS := {
	"lifetime": ["lifetime", 0.0, true],
	"max_length": ["max_length", 0.0, true],
	"width": ["width", 0.0, true],
	"tiling_multiplier": ["tiling_multiplier", 0.0, true],
	"min_section_length": ["min_section_length", 0.0, false],
}


## Adds a Trail3D: a ribbon that follows the node as it moves. Parent it to
## the moving object (a sword tip, a projectile, a wheel).
func _add_trail_3d(params: Dictionary) -> Dictionary:
	var root := get_edited_root()
	if root == null:
		return error_no_scene()
	if not ClassDB.class_exists("Trail3D"):
		return _error_requires_version("add_trail_3d", "4.8")

	var parent_path: String = optional_string(params, "parent_path", ".")
	var parent := find_node_by_path(parent_path)
	if parent == null:
		return error_not_found("Parent node '%s'" % parent_path)
	var unsaved := guard_saved_with_scene(parent)
	if not unsaved.is_empty():
		return unsaved

	# Validate everything before the node exists, so a bad value leaves nothing behind.
	_fill_in(params, "position", Vector3.ZERO)
	_fill_in(params, "color", Color.WHITE)
	var bad := guard_values(params, {"position": TYPE_VECTOR3, "color": TYPE_COLOR})
	if not bad.is_empty():
		return bad
	var values := {}
	for key: String in _TRAIL_ENUMS:
		if not params.has(key):
			continue
		var spec: Dictionary = _TRAIL_ENUMS[key]
		var requested := str(params[key]).to_lower()
		if not (spec["values"] as Dictionary).has(requested):
			return error_invalid_params("Unknown %s '%s'. Valid: %s" % [key, params[key], ", ".join((spec["values"] as Dictionary).keys())])
		values[spec.get("property", key)] = ClassDB.class_get_integer_constant(spec["class"], spec["values"][requested])
	for key: String in _TRAIL_FLOATS:
		if not params.has(key):
			continue
		if not (params[key] is int or params[key] is float):
			return error_invalid_params("'%s' must be a number" % key)
		var number := float(params[key])
		var limit: Array = _TRAIL_FLOATS[key]
		if number < limit[1] or (limit[2] and number == limit[1]):
			return error_invalid_params("'%s' must be %s %s" % [key, ">" if limit[2] else ">=", limit[1]])
		values[limit[0]] = number
	if params.has("color"):
		values["color"] = _parse_color_param(params, "color", Color.WHITE)
	if params.has("emitting"):
		values["emitting"] = optional_bool(params, "emitting", true)
	if params.has("pin_uv"):
		values["pin_uv"] = optional_bool(params, "pin_uv", false)

	if params.has("color_gradient"):
		if not params["color_gradient"] is Array or (params["color_gradient"] as Array).size() < 2:
			return error_invalid_params("'color_gradient' must be an array of at least two {offset, color} stops")
		var offsets := PackedFloat32Array()
		var colors := PackedColorArray()
		for stop: Variant in params["color_gradient"]:
			if not stop is Dictionary or not stop.has("offset") or not stop.has("color"):
				return error_invalid_params("Each color_gradient stop must be {offset, color}")
			_fill_in(stop, "color", Color.WHITE)
			bad = guard_values(stop, {"color": TYPE_COLOR})
			if not bad.is_empty():
				return bad
			if float(stop["offset"]) < 0.0 or float(stop["offset"]) > 1.0:
				return error_invalid_params("Nothing was added. 'offset' goes from 0 to 1, not %s" % stop["offset"])
			offsets.append(float(stop["offset"]))
			colors.append(_parse_color_param(stop, "color", Color.WHITE))
		var gradient := Gradient.new()
		gradient.offsets = offsets
		gradient.colors = colors
		values["color_gradient"] = gradient

	var trail: Node3D = ClassDB.instantiate("Trail3D") as Node3D
	if trail == null:
		return error_internal("Could not instantiate Trail3D")
	trail.name = optional_string(params, "name", "Trail3D")
	for property: String in values:
		trail.set(property, values[property])
	trail.position = _parse_vector3_param(params, "position", Vector3.ZERO)

	_add_child_with_undo(trail, parent, root, "MCP: Add Trail3D")

	var limit_mode_names := {}
	for mode_name: String in _TRAIL_ENUMS["limit_mode"]["values"]:
		limit_mode_names[ClassDB.class_get_integer_constant("Trail3D", _TRAIL_ENUMS["limit_mode"]["values"][mode_name])] = mode_name
	return success({
		"node_path": str(root.get_path_to(trail)),
		"name": str(trail.name),
		"limit_mode": limit_mode_names.get(trail.get("limit_mode"), str(trail.get("limit_mode"))),
		"lifetime": trail.get("lifetime"),
		"max_length": trail.get("max_length"),
		"width": trail.get("width"),
		"emitting": trail.get("emitting"),
		"has_color_gradient": trail.get("color_gradient") != null,
		"note": "The trail is drawn as the node moves: parent it to the moving object. It stays empty while the node is still.",
	})
