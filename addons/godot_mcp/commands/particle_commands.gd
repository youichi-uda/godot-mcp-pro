@tool
extends "res://addons/godot_mcp/commands/base_command.gd"

const PropertyParser := preload("res://addons/godot_mcp/utils/property_parser.gd")
const Dimension := preload("res://addons/godot_mcp/utils/dimension.gd")
const OwnCopy := preload("res://addons/godot_mcp/utils/own_copy.gd")


func get_commands() -> Dictionary:
	return {
		"create_particles": _create_particles,
		"set_particle_material": _set_particle_material,
		"set_particle_color_gradient": _set_particle_color_gradient,
		"apply_particle_preset": _apply_particle_preset,
		"get_particle_info": _get_particle_info,
	}


func _get_particles_node(node_path: String) -> GPUParticles2D:
	# Returns any GPUParticles2D or GPUParticles3D (both share similar API)
	var node := find_node_by_path(node_path)
	if node is GPUParticles2D:
		return node as GPUParticles2D
	return null


func _get_particles_node_any(node_path: String) -> Node:
	var node := find_node_by_path(node_path)
	if node is GPUParticles2D or node is GPUParticles3D:
		return node
	return null


## Names that mean something else here than in Godot's own list, or are not in it.
const _OWN_COLORS := {"orange": Color(1.0, 0.5, 0.0), "grey": Color.GRAY, "transparent": Color(0, 0, 0, 0)}


## {ok, value, error}. Hex, a name, {r, g, b, a}, [r, g, b, a] or Color(...).
func _read_color(raw: Variant) -> Dictionary:
	if raw is String and _OWN_COLORS.has((raw as String).to_lower()):
		return {"ok": true, "value": _OWN_COLORS[(raw as String).to_lower()], "error": ""}
	var one := PropertyParser.convert_value(raw, TYPE_COLOR)
	if not one["ok"] and raw is String and "(" in raw:
		var expr := Expression.new()
		if expr.parse(raw) == OK:
			var parsed: Variant = expr.execute([], null, false)
			if parsed is Color:
				return {"ok": true, "value": parsed, "error": ""}
	return one


## The frame in which a preset last sent its colors on their way: _apply_gradient() sets
## them deferred, so they come a moment after everything else.
var _ramp_frame := -1


func _wait_for_ramp() -> void:
	if _ramp_frame == Engine.get_process_frames():
		await leave_message_queue_flush()


## A copy of the particles' material to change, or a new one: {material, original} or {error}.
func _own_material(node: Node, node_path: String) -> Dictionary:
	# A preset that was sent at the same time: a copy made now would be without its colors.
	await _wait_for_ramp()
	if not is_instance_valid(node) or not node.is_inside_tree():
		return error_not_found("GPUParticles2D/3D at '%s'" % node_path)
	var current: Variant = node.get("process_material")
	if current != null and not current is ParticleProcessMaterial:
		return error_conflict("Nothing was changed. '%s' uses a %s as its process material, which has no such values. Change its shader instead, or set process_material to null first." % [node_path, current.get_class()])
	if current == null:
		return {"material": ParticleProcessMaterial.new(), "original": null}
	# Before Godot 4.5, duplicate(true) also copies what has a file of its own: a picture would be
	# saved inside of the scene, as something that reads .godot/imported.
	var copies_files: bool = Engine.get_version_info()["hex"] < 0x040500
	return {"material": OwnCopy.of(current) if copies_files else current.duplicate(true), "original": current}


func _create_particles(params: Dictionary) -> Dictionary:
	var result := require_string(params, "parent_path")
	if result[1] != null:
		return result[1]
	var parent_path: String = result[0]

	var root := get_edited_root()
	if root == null:
		return error_no_scene()

	var parent := find_node_by_path(parent_path)
	if parent == null:
		return error_not_found("Node at '%s'" % parent_path)
	var unsaved := guard_saved_with_scene(parent)
	if not unsaved.is_empty():
		return unsaved

	var node_name: String = optional_string(params, "name", "Particles")
	var around := Dimension.of(parent)
	var is_3d: bool = optional_bool(params, "is_3d", around == "3d")
	var amount: int = optional_int(params, "amount", 16)
	var lifetime: float = optional_float(params, "lifetime", 1.0)
	var one_shot: bool = optional_bool(params, "one_shot", false)
	var explosiveness: float = optional_float(params, "explosiveness", 0.0)
	var randomness: float = optional_float(params, "randomness", 0.0)
	var emitting: bool = optional_bool(params, "emitting", true)
	if amount < 1 or lifetime <= 0.0:
		return error_invalid_params("Nothing was added. 'amount' must be at least 1 and 'lifetime' greater than 0")

	var particles_node: Node
	if is_3d:
		var p := GPUParticles3D.new()
		p.name = node_name
		p.amount = amount
		p.lifetime = lifetime
		p.one_shot = one_shot
		p.explosiveness = explosiveness
		p.randomness = randomness
		p.emitting = emitting
		var mat := ParticleProcessMaterial.new()
		p.process_material = mat
		p.draw_pass_1 = _small_quad()
		particles_node = p
	else:
		var p := GPUParticles2D.new()
		p.name = node_name
		p.amount = amount
		p.lifetime = lifetime
		p.one_shot = one_shot
		p.explosiveness = explosiveness
		p.randomness = randomness
		p.emitting = emitting
		var mat := ParticleProcessMaterial.new()
		p.process_material = mat
		particles_node = p

	add_child_with_undo(parent, particles_node, root, "MCP: Create particles")

	var out := {
		"name": particles_node.name,
		"parent": parent_path,
		"is_3d": is_3d,
		"amount": amount,
		"lifetime": lifetime,
		"one_shot": one_shot,
		"created": true,
	}
	if is_3d:
		out["draw_pass_1"] = QUAD_NOTE
	var notes := PackedStringArray()
	if is_3d and around == "2d":
		notes.append("These are 3D particles below a 2D node: only a Camera3D shows them. Leave is_3d out for 2D ones.")
	elif not is_3d and around == "3d":
		notes.append("These are 2D particles below a 3D node: they are drawn on the screen and do not follow it. Leave is_3d out for 3D ones.")
	if one_shot:
		notes.append(ONE_SHOT_NOTE)
	if not notes.is_empty():
		out["note"] = " ".join(notes)
	return success(out)


const QUAD_NOTE := "A quad of 0.2 m that faces the camera and shows the colors of the particles. Without a mesh nothing would be visible. Give draw_pass_1 another mesh for another look."
const ONE_SHOT_NOTE := "It plays once and then turns emitting off, in the editor as well, and is saved like that. In the game, start it with restart()."


## What 3D particles are drawn with.
func _small_quad() -> QuadMesh:
	var material := StandardMaterial3D.new()
	material.vertex_color_use_as_albedo = true  # the colors of the particles
	material.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	material.billboard_keep_scale = true
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	var quad := QuadMesh.new()
	quad.size = Vector2(0.2, 0.2)
	quad.material = material
	return quad


func _has_mesh(particles: GPUParticles3D) -> bool:
	return range(particles.draw_passes).any(func(i: int) -> bool: return particles.get_draw_pass_mesh(i) != null)


func _set_particle_material(params: Dictionary) -> Dictionary:
	var result := require_string(params, "node_path")
	if result[1] != null:
		return result[1]
	var node_path: String = result[0]

	var node := _get_particles_node_any(node_path)
	if node == null:
		return error_not_found("GPUParticles2D/3D at '%s'" % node_path)

	var unsaved := guard_saved_with_scene(node)
	if not unsaved.is_empty():
		return unsaved
	var own := await _own_material(node, node_path)
	if own.has("error"):
		return own
	var mat: ParticleProcessMaterial = own["material"]

	var changes: Array = []
	var notes: Array = []
	for key: String in _VECTOR_VALUES:
		if params.has(key):
			if params[key] is Dictionary and (params[key].has("x") or params[key].has("y") or params[key].has("z")):
				params[key] = (_VECTOR_VALUES[key] as Dictionary).merged(params[key], true)
			var one := PropertyParser.assign(mat, key, params[key])
			if not one["ok"]:
				return error_invalid_params("Nothing was changed. " + one["error"])
			changes.append(key)

	# Spread
	if params.has("spread"):
		mat.spread = optional_float(params, "spread")
		changes.append("spread")

	# Initial velocity
	if params.has("initial_velocity_min"):
		mat.initial_velocity_min = optional_float(params, "initial_velocity_min")
		changes.append("initial_velocity_min")
	if params.has("initial_velocity_max"):
		mat.initial_velocity_max = optional_float(params, "initial_velocity_max")
		changes.append("initial_velocity_max")

	# Scale
	if params.has("scale_min"):
		mat.scale_min = optional_float(params, "scale_min")
		changes.append("scale_min")
	if params.has("scale_max"):
		mat.scale_max = optional_float(params, "scale_max")
		changes.append("scale_max")

	# Color
	if params.has("color"):
		var color := _read_color(params["color"])
		if not color["ok"]:
			return error_invalid_params("Nothing was changed. color: " + color["error"])
		mat.color = color["value"]
		changes.append("color")

	# Emission shape
	if params.has("emission_shape"):
		var shape_str := str(params["emission_shape"]).to_lower()
		if not _EMISSION_SHAPES.has(shape_str):
			return error_invalid_params("Nothing was changed. Unknown emission_shape '%s'. Valid: %s" % [params["emission_shape"], ", ".join(_EMISSION_SHAPES.keys())])
		mat.emission_shape = _EMISSION_SHAPES[shape_str]
		changes.append("emission_shape")
	for key: String in _EMISSION_VALUES:
		if params.has(key):
			if key != "emission_box_extents":
				mat.set(key, optional_float(params, key))
				changes.append(key)
			if not _EMISSION_SHAPES.find_key(mat.emission_shape) in _EMISSION_VALUES[key]:
				notes.append("%s is set but not used: it is for emission_shape %s." % [key, " or ".join(_EMISSION_VALUES[key])])

	# Angular velocity
	if params.has("angular_velocity_min"):
		mat.angular_velocity_min = optional_float(params, "angular_velocity_min")
		changes.append("angular_velocity_min")
	if params.has("angular_velocity_max"):
		mat.angular_velocity_max = optional_float(params, "angular_velocity_max")
		changes.append("angular_velocity_max")

	# Orbit velocity
	if params.has("orbit_velocity_min"):
		mat.orbit_velocity_min = optional_float(params, "orbit_velocity_min")
		changes.append("orbit_velocity_min")
	if params.has("orbit_velocity_max"):
		mat.orbit_velocity_max = optional_float(params, "orbit_velocity_max")
		changes.append("orbit_velocity_max")

	# Damping
	if params.has("damping_min"):
		mat.damping_min = optional_float(params, "damping_min")
		changes.append("damping_min")
	if params.has("damping_max"):
		mat.damping_max = optional_float(params, "damping_max")
		changes.append("damping_max")

	# Attractor interaction
	if params.has("attractor_interaction_enabled"):
		mat.attractor_interaction_enabled = optional_bool(params, "attractor_interaction_enabled")
		changes.append("attractor_interaction_enabled")

	# Godot 4.7+ ParticleProcessMaterial additions: per-axis 3D scale and
	# rotation, and inheriting the emitter's scale. Set through set() after a
	# property-list check so this file still parses and runs on 4.5/4.6.
	var err_47 := _apply_particle_47_params(mat, params, changes)
	if not err_47.is_empty():
		return err_47

	# Godot 4.8+: keep the colour passed to a manual emission
	# (GPUParticles3D.emit_particle) or handed down by a sub-emitter.
	if params.has("preserve_color"):
		if not _material_has_property(mat, "particle_flag_preserve_color"):
			var running_48: String = Engine.get_version_info().get("string", "unknown")
			return error(-32601, "preserve_color requires Godot 4.8+ (running %s)" % running_48, {
				"required_version": "4.8",
				"running_version": running_48,
			})
		mat.set("particle_flag_preserve_color", optional_bool(params, "preserve_color"))
		changes.append("preserve_color")

	if changes.is_empty():
		return error_invalid_params("Nothing to change: no value of the material was given")
	set_property_with_undo(node, "process_material", mat, "MCP: Set particle material")
	var out := {"node_path": node_path, "changes": changes}
	if not notes.is_empty():
		out["notes"] = notes
	OwnCopy.tell(out, [own["original"]])
	return success(out)


## What an object {x, y} without all three numbers is completed with.
const _VECTOR_VALUES := {
	"direction": {"x": 0.0, "y": 0.0, "z": 0.0},
	"gravity": {"x": 0.0, "y": 0.0, "z": 0.0},
	"emission_box_extents": {"x": 1.0, "y": 1.0, "z": 1.0},
}
const _EMISSION_SHAPES := {
	"point": ParticleProcessMaterial.EMISSION_SHAPE_POINT,
	"sphere": ParticleProcessMaterial.EMISSION_SHAPE_SPHERE,
	"sphere_surface": ParticleProcessMaterial.EMISSION_SHAPE_SPHERE_SURFACE,
	"box": ParticleProcessMaterial.EMISSION_SHAPE_BOX,
	"ring": ParticleProcessMaterial.EMISSION_SHAPE_RING,
}
## Value -> the shapes that use it.
const _EMISSION_VALUES := {
	"emission_sphere_radius": ["sphere", "sphere_surface"],
	"emission_box_extents": ["box"],
	"emission_ring_radius": ["ring"],
	"emission_ring_inner_radius": ["ring"],
	"emission_ring_height": ["ring"],
}


## Request key -> the use_* switch it belongs to, for the ParticleProcessMaterial
## vector properties added in Godot 4.7.
const _PARTICLE_47_VECTOR_PARAMS := {
	"scale_3d_min": "use_scale_3d",
	"scale_3d_max": "use_scale_3d",
	"rotation_3d_min": "use_rotation_3d",
	"rotation_3d_max": "use_rotation_3d",
	"rotation_velocity_3d_min": "use_rotation_velocity_3d",
	"rotation_velocity_3d_max": "use_rotation_velocity_3d",
}
const _PARTICLE_47_BOOL_PARAMS := {
	"use_scale_3d": "use_scale_3d",
	"use_rotation_3d": "use_rotation_3d",
	"use_rotation_velocity_3d": "use_rotation_velocity_3d",
	"inherit_emitter_scale": "particle_flag_inherit_emitter_scale",
}


func _material_has_property(mat: Object, prop: String) -> bool:
	for p: Dictionary in mat.get_property_list():
		if p["name"] == prop:
			return true
	return false


func _apply_particle_47_params(mat: ParticleProcessMaterial, params: Dictionary, changes: Array) -> Dictionary:
	var requested: Array = []
	for key: String in _PARTICLE_47_BOOL_PARAMS:
		if params.has(key):
			requested.append(key)
	for key: String in _PARTICLE_47_VECTOR_PARAMS:
		if params.has(key):
			requested.append(key)
	if requested.is_empty():
		return {}
	if not _material_has_property(mat, "use_scale_3d"):
		var running: String = Engine.get_version_info().get("string", "unknown")
		return error(-32601, "%s require Godot 4.7+ (running %s)" % [", ".join(requested), running], {
			"required_version": "4.7",
			"running_version": running,
		})

	var enable_flags := {}
	for key: String in _PARTICLE_47_VECTOR_PARAMS:
		if not params.has(key):
			continue
		var v: Variant = params[key]
		var vec: Vector3
		if v is Dictionary:
			vec = Vector3(float(v.get("x", 0.0)), float(v.get("y", 0.0)), float(v.get("z", 0.0)))
		elif v is Array and v.size() >= 3:
			vec = Vector3(float(v[0]), float(v[1]), float(v[2]))
		elif v is float or v is int:
			vec = Vector3.ONE * float(v)
		else:
			return error_invalid_params("'%s' must be {x, y, z}, [x, y, z] or a number" % key)
		mat.set(key, vec)
		changes.append(key)
		enable_flags[_PARTICLE_47_VECTOR_PARAMS[key]] = true
	# Giving a 3D min/max turns its use_* switch on, unless the caller set it.
	for flag: String in enable_flags:
		if not params.has(flag):
			mat.set(flag, true)
			changes.append(flag)
	for key: String in _PARTICLE_47_BOOL_PARAMS:
		if params.has(key):
			mat.set(_PARTICLE_47_BOOL_PARAMS[key], optional_bool(params, key, false))
			changes.append(key)
	return {}


func _set_particle_color_gradient(params: Dictionary) -> Dictionary:
	var result := require_string(params, "node_path")
	if result[1] != null:
		return result[1]
	var node_path: String = result[0]

	var node := _get_particles_node_any(node_path)
	if node == null:
		return error_not_found("GPUParticles2D/3D at '%s'" % node_path)

	var unsaved := guard_saved_with_scene(node)
	if not unsaved.is_empty():
		return unsaved
	var own := await _own_material(node, node_path)
	if own.has("error"):
		return own
	var mat: ParticleProcessMaterial = own["material"]

	if not params.has("stops") or not params["stops"] is Array:
		return error_invalid_params("Missing required parameter: stops (array of {offset, color})")

	var stops: Array = params["stops"]
	if stops.is_empty():
		return error_invalid_params("stops array must not be empty")

	# Gradient.remove_point refuses to drop below 2 points, so a fresh Gradient
	# cannot be cleared point by point — assign offsets/colors wholesale instead.
	var offsets := PackedFloat32Array()
	var colors := PackedColorArray()
	for stop in stops:
		if not stop is Dictionary:
			return error_invalid_params("Nothing was changed. Each stop must be {offset, color}, not %s" % JSON.stringify(stop))
		var offset := float(stop.get("offset", 0.0))
		if offset < 0.0 or offset > 1.0:
			return error_invalid_params("Nothing was changed. 'offset' goes from 0 to 1, not %s" % offset)
		var color := _read_color(stop.get("color", "#ffffff"))
		if not color["ok"]:
			return error_invalid_params("Nothing was changed. color: " + color["error"])
		offsets.append(offset)
		colors.append(color["value"])

	var gradient := Gradient.new()
	gradient.offsets = offsets
	gradient.colors = colors

	var grad_tex := GradientTexture1D.new()
	grad_tex.gradient = gradient
	mat.color_ramp = grad_tex
	set_property_with_undo(node, "process_material", mat, "MCP: Set particle color gradient")

	var out := {"node_path": node_path, "stops_count": gradient.get_point_count()}
	OwnCopy.tell(out, [own["original"]])
	return success(out)


func _apply_particle_preset(params: Dictionary) -> Dictionary:
	var result := require_string(params, "node_path")
	if result[1] != null:
		return result[1]
	var node_path: String = result[0]

	var result2 := require_string(params, "preset")
	if result2[1] != null:
		return result2[1]
	var preset: String = result2[0].to_lower()

	var node := _get_particles_node_any(node_path)
	if node == null:
		return error_not_found("GPUParticles2D/3D at '%s'" % node_path)

	var unsaved := guard_saved_with_scene(node)
	if not unsaved.is_empty():
		return unsaved

	var old_state := _capture_particle_state(node)
	var preset_state := {}
	var mat := ParticleProcessMaterial.new()
	var is_2d: bool = node is GPUParticles2D

	# Down is +Y in 2D and -Y in 3D.
	var gravity_down := Vector3(0, 98.0 if is_2d else -9.8, 0)
	var gravity_none := Vector3.ZERO

	match preset:
		"explosion":
			preset_state["amount"] = 32
			preset_state["lifetime"] = 0.6
			preset_state["one_shot"] = true
			preset_state["explosiveness"] = 1.0
			mat.direction = Vector3(0, -1, 0) if is_2d else Vector3(0, 1, 0)
			mat.spread = 180.0
			mat.initial_velocity_min = 100.0 if is_2d else 5.0
			mat.initial_velocity_max = 200.0 if is_2d else 10.0
			mat.gravity = gravity_down * 0.5
			mat.damping_min = 2.0
			mat.damping_max = 4.0
			mat.scale_min = 0.5
			mat.scale_max = 1.5
			mat.color = Color(1.0, 0.6, 0.1)
			_apply_gradient(mat, [
				{"offset": 0.0, "color": Color.WHITE},
				{"offset": 0.3, "color": Color(1.0, 0.8, 0.2)},
				{"offset": 0.7, "color": Color(1.0, 0.3, 0.0)},
				{"offset": 1.0, "color": Color(0.2, 0.0, 0.0, 0.0)},
			])

		"fire":
			preset_state["amount"] = 24
			preset_state["lifetime"] = 1.2
			preset_state["one_shot"] = false
			preset_state["explosiveness"] = 0.0
			mat.direction = Vector3(0, -1, 0) if is_2d else Vector3(0, 1, 0)
			mat.spread = 15.0
			mat.initial_velocity_min = 30.0 if is_2d else 1.5
			mat.initial_velocity_max = 60.0 if is_2d else 3.0
			mat.gravity = gravity_none
			mat.scale_min = 0.8
			mat.scale_max = 1.5
			_apply_gradient(mat, [
				{"offset": 0.0, "color": Color(1.0, 1.0, 0.5)},
				{"offset": 0.3, "color": Color(1.0, 0.6, 0.0)},
				{"offset": 0.7, "color": Color(0.8, 0.2, 0.0)},
				{"offset": 1.0, "color": Color(0.2, 0.0, 0.0, 0.0)},
			])

		"smoke":
			preset_state["amount"] = 16
			preset_state["lifetime"] = 3.0
			preset_state["one_shot"] = false
			preset_state["explosiveness"] = 0.0
			mat.direction = Vector3(0, -1, 0) if is_2d else Vector3(0, 1, 0)
			mat.spread = 25.0
			mat.initial_velocity_min = 10.0 if is_2d else 0.5
			mat.initial_velocity_max = 25.0 if is_2d else 1.2
			mat.gravity = gravity_none
			mat.scale_min = 1.5
			mat.scale_max = 3.0
			mat.damping_min = 1.0
			mat.damping_max = 2.0
			_apply_gradient(mat, [
				{"offset": 0.0, "color": Color(0.5, 0.5, 0.5, 0.6)},
				{"offset": 0.5, "color": Color(0.6, 0.6, 0.6, 0.3)},
				{"offset": 1.0, "color": Color(0.7, 0.7, 0.7, 0.0)},
			])

		"sparks":
			preset_state["amount"] = 48
			preset_state["lifetime"] = 0.4
			preset_state["one_shot"] = true
			preset_state["explosiveness"] = 0.95
			mat.direction = Vector3(0, -1, 0) if is_2d else Vector3(0, 1, 0)
			mat.spread = 180.0
			mat.initial_velocity_min = 200.0 if is_2d else 8.0
			mat.initial_velocity_max = 400.0 if is_2d else 16.0
			mat.gravity = gravity_down
			mat.scale_min = 0.1
			mat.scale_max = 0.3
			mat.damping_min = 1.0
			mat.damping_max = 3.0
			_apply_gradient(mat, [
				{"offset": 0.0, "color": Color(1.0, 1.0, 0.8)},
				{"offset": 0.5, "color": Color(1.0, 0.7, 0.2)},
				{"offset": 1.0, "color": Color(1.0, 0.3, 0.0, 0.0)},
			])

		"rain":
			preset_state["amount"] = 64
			preset_state["lifetime"] = 0.8
			preset_state["one_shot"] = false
			preset_state["explosiveness"] = 0.0
			mat.direction = Vector3(0, 1, 0) if is_2d else Vector3(0, -1, 0)
			mat.spread = 5.0
			mat.initial_velocity_min = 300.0 if is_2d else 12.0
			mat.initial_velocity_max = 400.0 if is_2d else 16.0
			mat.gravity = gravity_down
			mat.scale_min = 0.1
			mat.scale_max = 0.2
			mat.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_BOX
			mat.emission_box_extents = Vector3(200, 0, 0) if is_2d else Vector3(5, 0, 5)
			mat.color = Color(0.6, 0.7, 1.0, 0.7)

		"snow":
			preset_state["amount"] = 48
			preset_state["lifetime"] = 4.0
			preset_state["one_shot"] = false
			preset_state["explosiveness"] = 0.0
			mat.direction = Vector3(0, 1, 0) if is_2d else Vector3(0, -1, 0)
			mat.spread = 20.0
			mat.initial_velocity_min = 20.0 if is_2d else 0.8
			mat.initial_velocity_max = 40.0 if is_2d else 1.5
			mat.gravity = Vector3(0, 20, 0) if is_2d else Vector3(0, -0.5, 0)
			mat.scale_min = 0.3
			mat.scale_max = 0.8
			mat.angular_velocity_min = -45.0
			mat.angular_velocity_max = 45.0
			mat.damping_min = 0.5
			mat.damping_max = 1.5
			mat.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_BOX
			mat.emission_box_extents = Vector3(200, 0, 0) if is_2d else Vector3(5, 0, 5)
			mat.color = Color(1.0, 1.0, 1.0, 0.9)

		"magic":
			preset_state["amount"] = 24
			preset_state["lifetime"] = 2.0
			preset_state["one_shot"] = false
			preset_state["explosiveness"] = 0.0
			mat.direction = Vector3(0, -1, 0) if is_2d else Vector3(0, 1, 0)
			mat.spread = 180.0
			mat.initial_velocity_min = 20.0 if is_2d else 1.0
			mat.initial_velocity_max = 50.0 if is_2d else 2.5
			mat.gravity = gravity_none
			mat.orbit_velocity_min = 0.5
			mat.orbit_velocity_max = 1.5
			mat.scale_min = 0.3
			mat.scale_max = 0.8
			mat.damping_min = 1.0
			mat.damping_max = 2.0
			_apply_gradient(mat, [
				{"offset": 0.0, "color": Color(0.3, 0.5, 1.0)},
				{"offset": 0.25, "color": Color(1.0, 0.3, 0.8)},
				{"offset": 0.5, "color": Color(0.3, 1.0, 0.5)},
				{"offset": 0.75, "color": Color(1.0, 0.8, 0.2)},
				{"offset": 1.0, "color": Color(0.5, 0.3, 1.0, 0.0)},
			])

		"dust":
			preset_state["amount"] = 12
			preset_state["lifetime"] = 5.0
			preset_state["one_shot"] = false
			preset_state["explosiveness"] = 0.0
			mat.direction = Vector3(0, -1, 0) if is_2d else Vector3(0, 1, 0)
			mat.spread = 180.0
			mat.initial_velocity_min = 3.0 if is_2d else 0.1
			mat.initial_velocity_max = 8.0 if is_2d else 0.3
			mat.gravity = gravity_none
			mat.scale_min = 0.2
			mat.scale_max = 0.5
			mat.damping_min = 0.5
			mat.damping_max = 1.0
			mat.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_BOX
			mat.emission_box_extents = Vector3(100, 100, 0) if is_2d else Vector3(3, 3, 3)
			_apply_gradient(mat, [
				{"offset": 0.0, "color": Color(0.8, 0.75, 0.65, 0.0)},
				{"offset": 0.2, "color": Color(0.8, 0.75, 0.65, 0.3)},
				{"offset": 0.8, "color": Color(0.8, 0.75, 0.65, 0.3)},
				{"offset": 1.0, "color": Color(0.8, 0.75, 0.65, 0.0)},
			])

		_:
			return error_invalid_params("Unknown preset: '%s'. Valid presets: explosion, fire, smoke, sparks, rain, snow, magic, dust" % preset)

	preset_state["process_material"] = mat
	preset_state["emitting"] = true  # one that has played once is off
	var out := {"node_path": node_path, "preset": preset, "applied": true}
	if node is GPUParticles3D and not _has_mesh(node as GPUParticles3D):
		preset_state["draw_pass_1"] = _small_quad()
		out["draw_pass_1"] = QUAD_NOTE
	if preset_state["one_shot"]:
		out["note"] = ONE_SHOT_NOTE
	_register_particle_state_undo(node, old_state, preset_state, "MCP: Apply particle preset")
	await _wait_for_ramp()
	return success(out)


func _capture_particle_state(node: Node) -> Dictionary:
	var state := {}
	for property: String in ["amount", "lifetime", "one_shot", "explosiveness", "randomness", "emitting", "process_material"]:
		if property in node:
			state[property] = node.get(property)
	return state


func _register_particle_state_undo(node: Node, old_state: Dictionary, new_state: Dictionary, action_name: String) -> void:
	var undo_redo := get_undo_redo()
	undo_redo.create_action(action_name)
	for property: String in new_state:
		undo_redo.add_do_property(node, property, new_state[property])
		if new_state[property] is Resource:
			undo_redo.add_do_reference(new_state[property])
		undo_redo.add_undo_property(node, property, old_state.get(property, null))
		if old_state.get(property, null) is Resource:
			undo_redo.add_undo_reference(old_state[property])
	undo_redo.commit_action()


func _apply_gradient(mat: ParticleProcessMaterial, stops: Array) -> void:
	# Assign offsets/colors wholesale: Gradient.remove_point cannot drop below
	# 2 points, so clearing the default points one by one leaves a stray stop.
	var offsets := PackedFloat32Array()
	var colors := PackedColorArray()
	for stop in stops:
		offsets.append(stop["offset"])
		colors.append(stop["color"])
	var gradient := Gradient.new()
	gradient.offsets = offsets
	gradient.colors = colors
	var grad_tex := GradientTexture1D.new()
	grad_tex.width = 64  # Smaller texture to avoid GPU issues in compatibility mode
	grad_tex.gradient = gradient
	# Defer color_ramp assignment to avoid editor crash during rendering
	mat.set_deferred("color_ramp", grad_tex)
	_ramp_frame = Engine.get_process_frames()


func _get_particle_info(params: Dictionary) -> Dictionary:
	var result := require_string(params, "node_path")
	if result[1] != null:
		return result[1]
	var node_path: String = result[0]

	await _wait_for_ramp()
	var node := _get_particles_node_any(node_path)
	if node == null:
		return error_not_found("GPUParticles2D/3D at '%s'" % node_path)

	var info: Dictionary = {
		"node_path": node_path,
		"type": node.get_class(),
		"amount": node.get("amount"),
		"lifetime": node.get("lifetime"),
		"one_shot": node.get("one_shot"),
		"explosiveness": node.get("explosiveness"),
		"randomness": node.get("randomness"),
		"emitting": node.get("emitting"),
	}
	if node is GPUParticles3D:
		var particles := node as GPUParticles3D
		info["draw_passes"] = range(particles.draw_passes).map(func(i: int) -> Variant:
			var mesh := particles.get_draw_pass_mesh(i)
			return null if mesh == null else (mesh.get_class() if mesh.resource_path.is_empty() else mesh.resource_path))
	var why: Array = []
	if node is GPUParticles3D and not _has_mesh(node as GPUParticles3D):
		why.append("no mesh in draw_pass_1 (create_resource a QuadMesh, or apply_particle_preset adds one)")
	if node.get("process_material") == null:
		why.append("no process_material")
	if not node.get("emitting"):
		why.append("emitting is off%s" % (": it has played once, start it with restart()" if node.get("one_shot") else ""))
	if not node.is_visible_in_tree():
		why.append("the node or one above it is hidden")
	if not why.is_empty():
		info["not_visible_because"] = "; ".join(PackedStringArray(why))

	var any_material: Material = node.get("process_material")
	var mat := any_material as ParticleProcessMaterial
	if mat != null:
		var mat_info: Dictionary = {
			"direction": str(mat.direction),
			"spread": mat.spread,
			"initial_velocity_min": mat.initial_velocity_min,
			"initial_velocity_max": mat.initial_velocity_max,
			"gravity": str(mat.gravity),
			"scale_min": mat.scale_min,
			"scale_max": mat.scale_max,
			"color": str(mat.color),
			"angular_velocity_min": mat.angular_velocity_min,
			"angular_velocity_max": mat.angular_velocity_max,
			"orbit_velocity_min": mat.orbit_velocity_min,
			"orbit_velocity_max": mat.orbit_velocity_max,
			"damping_min": mat.damping_min,
			"damping_max": mat.damping_max,
			"attractor_interaction_enabled": mat.attractor_interaction_enabled,
		}

		# Emission shape
		var shape_name: String
		match mat.emission_shape:
			ParticleProcessMaterial.EMISSION_SHAPE_POINT: shape_name = "point"
			ParticleProcessMaterial.EMISSION_SHAPE_SPHERE: shape_name = "sphere"
			ParticleProcessMaterial.EMISSION_SHAPE_SPHERE_SURFACE: shape_name = "sphere_surface"
			ParticleProcessMaterial.EMISSION_SHAPE_BOX: shape_name = "box"
			ParticleProcessMaterial.EMISSION_SHAPE_RING: shape_name = "ring"
			_: shape_name = "unknown(%d)" % mat.emission_shape

		mat_info["emission_shape"] = shape_name

		match mat.emission_shape:
			ParticleProcessMaterial.EMISSION_SHAPE_SPHERE, ParticleProcessMaterial.EMISSION_SHAPE_SPHERE_SURFACE:
				mat_info["emission_sphere_radius"] = mat.emission_sphere_radius
			ParticleProcessMaterial.EMISSION_SHAPE_BOX:
				mat_info["emission_box_extents"] = str(mat.emission_box_extents)
			ParticleProcessMaterial.EMISSION_SHAPE_RING:
				mat_info["emission_ring_radius"] = mat.emission_ring_radius
				mat_info["emission_ring_inner_radius"] = mat.emission_ring_inner_radius
				mat_info["emission_ring_height"] = mat.emission_ring_height

		# Color gradient
		if mat.color_ramp != null and mat.color_ramp is GradientTexture1D:
			var grad_tex: GradientTexture1D = mat.color_ramp
			if grad_tex.gradient != null:
				var gradient_stops: Array = []
				var grad: Gradient = grad_tex.gradient
				for i in grad.get_point_count():
					gradient_stops.append({
						"offset": grad.get_offset(i),
						"color": str(grad.get_color(i)),
					})
				mat_info["color_ramp"] = gradient_stops

		info["material"] = mat_info
	elif any_material is ShaderMaterial:
		var shader: Shader = (any_material as ShaderMaterial).shader
		info["material"] = {"type": "ShaderMaterial", "shader": shader.resource_path if shader != null else ""}
	else:
		info["material"] = null

	return success(info)
