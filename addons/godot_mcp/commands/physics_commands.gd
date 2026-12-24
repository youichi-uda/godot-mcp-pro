@tool
extends "res://addons/godot_mcp/commands/base_command.gd"

const PropertyParser := preload("res://addons/godot_mcp/utils/property_parser.gd")


func get_commands() -> Dictionary:
	return {
		"setup_collision": _setup_collision,
		"set_physics_layers": _set_physics_layers,
		"get_physics_layers": _get_physics_layers,
		"add_raycast": _add_raycast,
		"setup_physics_body": _setup_physics_body,
		"get_collision_info": _get_collision_info,
	}


## Determine if a node (or its ancestors) lives in a 2D or 3D context.
## Returns "2d", "3d", or "" if undetermined.
func _detect_dimension(node: Node) -> String:
	if node is Node2D or node is Control:
		return "2d"
	if node is Node3D:
		return "3d"
	# Walk up the tree
	var parent := node.get_parent()
	while parent != null:
		if parent is Node2D or parent is Control:
			return "2d"
		if parent is Node3D:
			return "3d"
		parent = parent.get_parent()
	return ""


func _setup_collision(params: Dictionary) -> Dictionary:
	var result := require_string(params, "node_path")
	if result[1] != null:
		return result[1]
	var node_path: String = result[0]

	var result2 := require_string(params, "shape")
	if result2[1] != null:
		return result2[1]
	var shape_name: String = result2[0]

	var root := get_edited_root()
	if root == null:
		return error_no_scene()

	var node := find_node_by_path(node_path)
	if node == null:
		return error_not_found("Node '%s'" % node_path, "Use get_scene_tree to see available nodes")

	var dim := _detect_dimension(node)
	if dim.is_empty():
		# Allow explicit override
		dim = optional_string(params, "dimension", "2d")

	# Validate parent can have collision children
	var valid_parents_2d := ["PhysicsBody2D", "Area2D", "StaticBody2D", "CharacterBody2D", "RigidBody2D", "AnimatableBody2D"]
	var valid_parents_3d := ["PhysicsBody3D", "Area3D", "StaticBody3D", "CharacterBody3D", "RigidBody3D", "AnimatableBody3D"]

	var is_valid_parent := false
	if dim == "2d":
		for vp: String in valid_parents_2d:
			if node.is_class(vp):
				is_valid_parent = true
				break
	else:
		for vp: String in valid_parents_3d:
			if node.is_class(vp):
				is_valid_parent = true
				break

	if not is_valid_parent:
		return error_invalid_params("Node '%s' (%s) is not a physics body or area. CollisionShape should be added to a PhysicsBody or Area node." % [node_path, node.get_class()])

	var unsaved := guard_saved_with_scene(node)
	if not unsaved.is_empty():
		return unsaved
	for key: String in ["width", "height", "depth", "radius"]:
		if optional_float(params, key, 0.0) < 0.0:
			return error_invalid_params("Nothing was added. '%s' must not be negative" % key)
	var corners := 2 if dim == "2d" else 3
	if shape_name in ["custom", "convex"]:
		var points: Variant = params.get("points", [])
		if not points is Array or points.size() < corners + 1:
			return error_invalid_params("Nothing was added. '%s' needs at least %d points" % [shape_name, corners + 1])
		for point: Variant in points:
			if not point is Array or point.size() < corners:
				return error_invalid_params("Nothing was added. Each point needs %d numbers: %s" % [corners, JSON.stringify(point)])

	# Create shape resource
	var shape: Resource = null
	var child_name := "CollisionShape"

	if dim == "2d":
		match shape_name:
			"rectangle", "rect":
				shape = RectangleShape2D.new()
				var w: float = optional_float(params, "width", 32.0)
				var h: float = optional_float(params, "height", 32.0)
				shape.size = Vector2(w, h)
			"circle":
				shape = CircleShape2D.new()
				shape.radius = optional_float(params, "radius", 16.0)
			"capsule":
				shape = CapsuleShape2D.new()
				shape.radius = optional_float(params, "radius", 16.0)
				shape.height = optional_float(params, "height", 40.0)
			"segment":
				shape = SegmentShape2D.new()
				shape.a = Vector2(optional_float(params, "ax", 0.0), optional_float(params, "ay", 0.0))
				shape.b = Vector2(optional_float(params, "bx", 32.0), optional_float(params, "by", 0.0))
			"custom":
				# ConvexPolygonShape2D — expects "points" as array of [x,y] pairs
				shape = ConvexPolygonShape2D.new()
				var points_data: Array = params.get("points", [])
				var pool: PackedVector2Array = PackedVector2Array()
				for p: Variant in points_data:
					if p is Array and p.size() >= 2:
						pool.append(Vector2(float(p[0]), float(p[1])))
				shape.points = pool
			_:
				return error_invalid_params("Unknown 2D shape: '%s'. Available: rectangle, circle, capsule, segment, custom" % shape_name)

		var collision_node := CollisionShape2D.new()
		collision_node.shape = shape
		collision_node.name = child_name

		var disabled: bool = optional_bool(params, "disabled", false)
		collision_node.disabled = disabled
		var one_way: bool = optional_bool(params, "one_way_collision", false)
		collision_node.one_way_collision = one_way

		var undo_redo := get_undo_redo()
		undo_redo.create_action("MCP: Add CollisionShape2D to %s" % node.name)
		undo_redo.add_do_method(node, "add_child", collision_node)
		undo_redo.add_do_method(collision_node, "set_owner", root)
		undo_redo.add_do_reference(collision_node)
		undo_redo.add_undo_method(node, "remove_child", collision_node)
		undo_redo.commit_action()

		return _collision_answer(params, shape_name, shape, str(root.get_path_to(collision_node)), "2D")

	else:
		# 3D shapes
		match shape_name:
			"box", "rectangle", "rect":
				shape = BoxShape3D.new()
				var sx: float = optional_float(params, "width", 1.0)
				var sy: float = optional_float(params, "height", 1.0)
				var sz: float = optional_float(params, "depth", 1.0)
				shape.size = Vector3(sx, sy, sz)
			"sphere", "circle":
				shape = SphereShape3D.new()
				shape.radius = optional_float(params, "radius", 0.5)
			"capsule":
				shape = CapsuleShape3D.new()
				shape.radius = optional_float(params, "radius", 0.5)
				shape.height = optional_float(params, "height", 2.0)
			"cylinder":
				shape = CylinderShape3D.new()
				shape.radius = optional_float(params, "radius", 0.5)
				shape.height = optional_float(params, "height", 2.0)
			"convex", "custom":
				shape = ConvexPolygonShape3D.new()
				var points_data: Array = params.get("points", [])
				var pool: PackedVector3Array = PackedVector3Array()
				for p: Variant in points_data:
					if p is Array and p.size() >= 3:
						pool.append(Vector3(float(p[0]), float(p[1]), float(p[2])))
				shape.points = pool
			_:
				return error_invalid_params("Unknown 3D shape: '%s'. Available: box, sphere, capsule, cylinder, convex" % shape_name)

		var collision_node := CollisionShape3D.new()
		collision_node.shape = shape
		collision_node.name = child_name

		var disabled: bool = optional_bool(params, "disabled", false)
		collision_node.disabled = disabled

		var undo_redo := get_undo_redo()
		undo_redo.create_action("MCP: Add CollisionShape3D to %s" % node.name)
		undo_redo.add_do_method(node, "add_child", collision_node)
		undo_redo.add_do_method(collision_node, "set_owner", root)
		undo_redo.add_do_reference(collision_node)
		undo_redo.add_undo_method(node, "remove_child", collision_node)
		undo_redo.commit_action()

		return _collision_answer(params, shape_name, shape, str(root.get_path_to(collision_node)), "3D")


## What was made, and which of the given values it does not have.
func _collision_answer(params: Dictionary, shape_name: String, shape: Resource, path: String, dimension: String) -> Dictionary:
	var out := {"node_path": path, "shape_type": shape.get_class(), "dimension": dimension}
	var used: Array = []
	match shape_name:
		"rectangle", "rect", "box":
			used = ["width", "height"] if dimension == "2D" else ["width", "height", "depth"]
		"circle", "sphere":
			used = ["radius"]
		"capsule", "cylinder":
			used = ["radius", "height"]
		"segment":
			used = ["ax", "ay", "bx", "by"]
		_:
			used = ["points"]
	var notes: Array = []
	for key: String in ["radius", "height"]:
		if key in used and key in shape:
			out[key] = shape.get(key)
			if params.has(key) and not is_equal_approx(optional_float(params, key), shape.get(key)):
				notes.append("%s is %s, not %s: a capsule is at least twice as high as its radius." % [key, shape.get(key), params[key]])
	if dimension == "2D" or not optional_bool(params, "one_way_collision", false):
		used.append("one_way_collision")
	for key: String in ["width", "height", "depth", "radius", "ax", "ay", "bx", "by", "points", "one_way_collision"]:
		if params.has(key) and not key in used:
			notes.append("%s was ignored: a %s has none." % [key, shape.get_class()])
	if not notes.is_empty():
		out["notes"] = notes
	return success(out)


func _get_layer_name(dim: String, layer_index: int) -> String:
	var setting_key := "layer_names/%s_physics/layer_%d" % [dim, layer_index]
	if ProjectSettings.has_setting(setting_key):
		var name_val: Variant = ProjectSettings.get_setting(setting_key)
		if name_val is String and not (name_val as String).is_empty():
			return name_val as String
	return ""


func _layer_bitmask_to_info(bitmask: int, dim: String) -> Array:
	var layers: Array = []
	for i in range(1, 33):
		if bitmask & (1 << (i - 1)):
			var layer_name := _get_layer_name(dim, i)
			var entry: Dictionary = {"layer": i}
			if not layer_name.is_empty():
				entry["name"] = layer_name
			layers.append(entry)
	return layers


func _set_physics_layers(params: Dictionary) -> Dictionary:
	var result := require_string(params, "node_path")
	if result[1] != null:
		return result[1]
	var node_path: String = result[0]

	var root := get_edited_root()
	if root == null:
		return error_no_scene()

	var node := find_node_by_path(node_path)
	if node == null:
		return error_not_found("Node '%s'" % node_path, "Use get_scene_tree to see available nodes")

	# Check node has collision_layer/collision_mask properties
	if not "collision_layer" in node:
		return error_invalid_params("Node '%s' (%s) does not have collision_layer property" % [node_path, node.get_class()])

	var unsaved := guard_saved_with_scene(node)
	if not unsaved.is_empty():
		return unsaved

	var changes: Dictionary = {}
	for key: String in ["collision_layer", "collision_mask"]:
		if params.has(key):
			var mask := layer_mask(params[key])
			if mask.has("error"):
				return error_invalid_params("Nothing was changed. %s: %s" % [key, mask["error"]])
			changes[key] = mask["mask"]
	if changes.is_empty():
		return error_invalid_params("Must provide collision_layer and/or collision_mask")

	var undo_redo := get_undo_redo()
	undo_redo.create_action("MCP: Set physics layers on %s" % node.name)
	for key: String in changes:
		undo_redo.add_do_property(node, key, changes[key])
		undo_redo.add_undo_property(node, key, node.get(key))
	undo_redo.commit_action()

	var dim := _detect_dimension(node)
	if dim.is_empty():
		dim = "2d"

	var result_data: Dictionary = {
		"node_path": str(root.get_path_to(node)),
	}
	if changes.has("collision_layer"):
		result_data["collision_layer"] = changes["collision_layer"]
		result_data["collision_layer_info"] = _layer_bitmask_to_info(changes["collision_layer"], dim)
	if changes.has("collision_mask"):
		result_data["collision_mask"] = changes["collision_mask"]
		result_data["collision_mask_info"] = _layer_bitmask_to_info(changes["collision_mask"], dim)

	return success(result_data)


## A bitmask, or an array of layer numbers [1, 3, 5]: {mask} or {error}.
static func layer_mask(value: Variant) -> Dictionary:
	if value is Array:
		var mask := 0
		for number: Variant in value:
			if int(number) < 1 or int(number) > 32:
				return {"error": "there is no layer %s, only 1 to 32" % str(number)}
			mask |= 1 << (int(number) - 1)
		return {"mask": mask}
	var bits := int(value)
	if bits < 0 and bits >= -0x80000000:
		bits &= 0xFFFFFFFF
	if bits < 0 or bits > 0xFFFFFFFF:
		return {"error": "a bitmask has 32 layers, so at most 4294967295; not %s" % str(value)}
	return {"mask": bits}


func _get_physics_layers(params: Dictionary) -> Dictionary:
	var result := require_string(params, "node_path")
	if result[1] != null:
		return result[1]
	var node_path: String = result[0]

	var root := get_edited_root()
	if root == null:
		return error_no_scene()

	var node := find_node_by_path(node_path)
	if node == null:
		return error_not_found("Node '%s'" % node_path, "Use get_scene_tree to see available nodes")

	if not "collision_layer" in node:
		return error_invalid_params("Node '%s' (%s) does not have collision_layer property" % [node_path, node.get_class()])

	var layer: int = node.get("collision_layer")
	var mask: int = node.get("collision_mask")

	var dim := _detect_dimension(node)
	if dim.is_empty():
		dim = "2d"

	return success({
		"node_path": str(root.get_path_to(node)),
		"type": node.get_class(),
		"collision_layer": layer,
		"collision_layer_info": _layer_bitmask_to_info(layer, dim),
		"collision_mask": mask,
		"collision_mask_info": _layer_bitmask_to_info(mask, dim),
	})


func _add_raycast(params: Dictionary) -> Dictionary:
	var result := require_string(params, "node_path")
	if result[1] != null:
		return result[1]
	var node_path: String = result[0]

	var root := get_edited_root()
	if root == null:
		return error_no_scene()

	var node := find_node_by_path(node_path)
	if node == null:
		return error_not_found("Node '%s'" % node_path, "Use get_scene_tree to see available nodes")

	var dim := _detect_dimension(node)
	if dim.is_empty():
		dim = optional_string(params, "dimension", "2d")

	var unsaved := guard_saved_with_scene(node)
	if not unsaved.is_empty():
		return unsaved
	var mask := layer_mask(params.get("collision_mask", 1))
	if mask.has("error"):
		return error_invalid_params("Nothing was added. collision_mask: " + mask["error"])

	var ray_name: String = optional_string(params, "name", "RayCast")
	var enabled: bool = optional_bool(params, "enabled", true)
	var collision_mask: int = mask["mask"]
	var collide_with_areas: bool = optional_bool(params, "collide_with_areas", false)
	var collide_with_bodies: bool = optional_bool(params, "collide_with_bodies", true)
	var hit_from_inside: bool = optional_bool(params, "hit_from_inside", false)

	var undo_redo := get_undo_redo()

	if dim == "2d":
		var ray := RayCast2D.new()
		ray.name = ray_name
		ray.enabled = enabled
		ray.collision_mask = collision_mask
		ray.collide_with_areas = collide_with_areas
		ray.collide_with_bodies = collide_with_bodies
		ray.hit_from_inside = hit_from_inside

		var tx: float = optional_float(params, "target_x", 0.0)
		var ty: float = optional_float(params, "target_y", 50.0)
		ray.target_position = Vector2(tx, ty)

		undo_redo.create_action("MCP: Add RayCast2D to %s" % node.name)
		undo_redo.add_do_method(node, "add_child", ray)
		undo_redo.add_do_method(ray, "set_owner", root)
		undo_redo.add_do_reference(ray)
		undo_redo.add_undo_method(node, "remove_child", ray)
		undo_redo.commit_action()

		var out := {
			"node_path": str(root.get_path_to(ray)),
			"type": "RayCast2D",
			"target_position": "Vector2(%s, %s)" % [tx, ty],
			"collision_mask": collision_mask,
		}
		if params.has("target_z"):
			out["note"] = "target_z was ignored: this ray is 2D."
		return success(out)

	else:
		var ray := RayCast3D.new()
		ray.name = ray_name
		ray.enabled = enabled
		ray.collision_mask = collision_mask
		ray.collide_with_areas = collide_with_areas
		ray.collide_with_bodies = collide_with_bodies
		ray.hit_from_inside = hit_from_inside

		var tx: float = optional_float(params, "target_x", 0.0)
		var ty: float = optional_float(params, "target_y", -1.0)
		var tz: float = optional_float(params, "target_z", 0.0)
		ray.target_position = Vector3(tx, ty, tz)

		undo_redo.create_action("MCP: Add RayCast3D to %s" % node.name)
		undo_redo.add_do_method(node, "add_child", ray)
		undo_redo.add_do_method(ray, "set_owner", root)
		undo_redo.add_do_reference(ray)
		undo_redo.add_undo_method(node, "remove_child", ray)
		undo_redo.commit_action()

		return success({
			"node_path": str(root.get_path_to(ray)),
			"type": "RayCast3D",
			"target_position": "Vector3(%s, %s, %s)" % [tx, ty, tz],
			"collision_mask": collision_mask,
		})


const _CHARACTER_VALUES: Array[String] = [
	"floor_stop_on_slope", "floor_max_angle", "floor_snap_length", "wall_min_slide_angle", "motion_mode", "max_slides", "slide_on_ceiling",
]
const _RIGID_VALUES: Array[String] = [
	"mass", "gravity_scale", "linear_damp", "angular_damp", "freeze", "freeze_mode", "continuous_cd", "contact_monitor", "max_contacts_reported",
]


func _setup_physics_body(params: Dictionary) -> Dictionary:
	var result := require_string(params, "node_path")
	if result[1] != null:
		return result[1]
	var node_path: String = result[0]

	var root := get_edited_root()
	if root == null:
		return error_no_scene()

	var node := find_node_by_path(node_path)
	if node == null:
		return error_not_found("Node '%s'" % node_path, "Use get_scene_tree to see available nodes")

	var names: Array[String] = []
	if node is CharacterBody2D or node is CharacterBody3D:
		names = _CHARACTER_VALUES
	elif node is RigidBody2D or node is RigidBody3D:
		names = _RIGID_VALUES
	elif node is StaticBody2D or node is StaticBody3D:
		if params.has("physics_material_override"):
			return error_invalid_params("Use add_resource to set physics_material_override")
	else:
		return error_invalid_params("Node '%s' (%s) is not a recognized physics body type. Supported: CharacterBody2D/3D, RigidBody2D/3D, StaticBody2D/3D, AnimatableBody2D/3D" % [node_path, node.get_class()])
	var unsaved := guard_saved_with_scene(node)
	if not unsaved.is_empty():
		return unsaved

	var applied: Dictionary = {}
	var changes: Array = []
	for key: String in names:
		if not params.has(key):
			continue
		var raw: Variant = params[key]
		if raw is bool and node.get(key) is int:
			raw = int(raw)
		var before := values_before(node)
		var one := PropertyParser.assign(node, key, raw)
		if not one["ok"]:
			for change: Dictionary in changes:
				node.set(change["property"], change["old"])
			return error_invalid_params("Nothing was changed. " + one["error"])
		changes.append({"target": node, "property": key, "old": one["old"], "value": one["value"], "along": changed_along(node, before, key)})
		applied[key] = raw if raw is String and not one["value"] is bool else one["value"]
	if applied.is_empty():
		return error_invalid_params("No valid properties provided for %s" % node.get_class())
	record_values_with_undo(changes, "MCP: Setup physics body %s" % node.name)

	var out := {
		"node_path": str(root.get_path_to(node)),
		"type": node.get_class(),
		"applied": applied,
	}
	var ignored := (_CHARACTER_VALUES + _RIGID_VALUES).filter(func(key: String) -> bool: return params.has(key) and not applied.has(key))
	if not ignored.is_empty():
		out["ignored"] = ignored
		out["note"] = "A %s does not have: %s" % [node.get_class(), ", ".join(ignored)]
	return success(out)
	return success({
		"node_path": str(root.get_path_to(node)),
		"type": node.get_class(),
		"applied": applied,
	})


func _get_collision_info(params: Dictionary) -> Dictionary:
	var result := require_string(params, "node_path")
	if result[1] != null:
		return result[1]
	var node_path: String = result[0]

	var root := get_edited_root()
	if root == null:
		return error_no_scene()

	var node := find_node_by_path(node_path)
	if node == null:
		return error_not_found("Node '%s'" % node_path, "Use get_scene_tree to see available nodes")

	var include_children: bool = optional_bool(params, "include_children", true)

	var info: Dictionary = {
		"node_path": str(root.get_path_to(node)),
		"type": node.get_class(),
	}

	# Collect physics body properties
	if "collision_layer" in node:
		var dim := _detect_dimension(node)
		if dim.is_empty():
			dim = "2d"
		info["collision_layer"] = node.get("collision_layer")
		info["collision_layer_info"] = _layer_bitmask_to_info(int(node.get("collision_layer")), dim)
		info["collision_mask"] = node.get("collision_mask")
		info["collision_mask_info"] = _layer_bitmask_to_info(int(node.get("collision_mask")), dim)

	# Collect body-specific properties
	if node is CharacterBody2D or node is CharacterBody3D:
		info["body_settings"] = {
			"motion_mode": node.motion_mode,
			"floor_stop_on_slope": node.floor_stop_on_slope,
			"floor_max_angle": node.floor_max_angle,
			"floor_snap_length": node.floor_snap_length,
			"wall_min_slide_angle": node.wall_min_slide_angle,
			"max_slides": node.max_slides,
			"slide_on_ceiling": node.slide_on_ceiling,
		}
	elif node is RigidBody2D or node is RigidBody3D:
		info["body_settings"] = {
			"mass": node.mass,
			"gravity_scale": node.gravity_scale,
			"linear_damp": node.linear_damp,
			"angular_damp": node.angular_damp,
			"freeze": node.freeze,
			"freeze_mode": node.freeze_mode,
			"contact_monitor": node.contact_monitor,
			"max_contacts_reported": node.max_contacts_reported,
		}

	# Collect collision shapes
	var shapes: Array = []
	var raycasts: Array = []
	var nodes_to_check: Array = [node]

	if include_children:
		var queue: Array = [node]
		while queue.size() > 0:
			var current: Node = queue.pop_front()
			for child_idx in current.get_child_count():
				var child := current.get_child(child_idx)
				nodes_to_check.append(child)
				queue.append(child)

	for check_node: Node in nodes_to_check:
		if check_node is CollisionShape2D:
			var shape_info: Dictionary = {
				"node_path": str(root.get_path_to(check_node)),
				"disabled": check_node.disabled,
				"one_way_collision": check_node.one_way_collision,
			}
			if check_node.shape != null:
				shape_info["shape_type"] = check_node.shape.get_class()
				if check_node.shape is RectangleShape2D:
					shape_info["size"] = "Vector2(%s, %s)" % [check_node.shape.size.x, check_node.shape.size.y]
				elif check_node.shape is CircleShape2D:
					shape_info["radius"] = check_node.shape.radius
				elif check_node.shape is CapsuleShape2D:
					shape_info["radius"] = check_node.shape.radius
					shape_info["height"] = check_node.shape.height
			shapes.append(shape_info)

		elif check_node is CollisionShape3D:
			var shape_info: Dictionary = {
				"node_path": str(root.get_path_to(check_node)),
				"disabled": check_node.disabled,
			}
			if check_node.shape != null:
				shape_info["shape_type"] = check_node.shape.get_class()
				if check_node.shape is BoxShape3D:
					shape_info["size"] = "Vector3(%s, %s, %s)" % [check_node.shape.size.x, check_node.shape.size.y, check_node.shape.size.z]
				elif check_node.shape is SphereShape3D:
					shape_info["radius"] = check_node.shape.radius
				elif check_node.shape is CapsuleShape3D:
					shape_info["radius"] = check_node.shape.radius
					shape_info["height"] = check_node.shape.height
				elif check_node.shape is CylinderShape3D:
					shape_info["radius"] = check_node.shape.radius
					shape_info["height"] = check_node.shape.height
			shapes.append(shape_info)

		elif check_node is CollisionPolygon2D:
			shapes.append({
				"node_path": str(root.get_path_to(check_node)),
				"shape_type": "CollisionPolygon2D",
				"disabled": check_node.disabled,
				"one_way_collision": check_node.one_way_collision,
				"polygon_points": check_node.polygon.size(),
			})

		elif check_node is CollisionPolygon3D:
			shapes.append({
				"node_path": str(root.get_path_to(check_node)),
				"shape_type": "CollisionPolygon3D",
				"disabled": check_node.disabled,
				"polygon_points": check_node.polygon.size(),
			})

		elif check_node is RayCast2D:
			raycasts.append({
				"node_path": str(root.get_path_to(check_node)),
				"type": "RayCast2D",
				"enabled": check_node.enabled,
				"target_position": "Vector2(%s, %s)" % [check_node.target_position.x, check_node.target_position.y],
				"collision_mask": check_node.collision_mask,
				"collide_with_areas": check_node.collide_with_areas,
				"collide_with_bodies": check_node.collide_with_bodies,
			})

		elif check_node is RayCast3D:
			raycasts.append({
				"node_path": str(root.get_path_to(check_node)),
				"type": "RayCast3D",
				"enabled": check_node.enabled,
				"target_position": "Vector3(%s, %s, %s)" % [check_node.target_position.x, check_node.target_position.y, check_node.target_position.z],
				"collision_mask": check_node.collision_mask,
				"collide_with_areas": check_node.collide_with_areas,
				"collide_with_bodies": check_node.collide_with_bodies,
			})

	info["collision_shapes"] = shapes
	info["raycasts"] = raycasts
	info["physics_engine"] = _get_physics_engine_info(_detect_dimension(node))

	return success(info)


## Reports which physics engine the project runs. Verified against the engine
## source for 4.5.1, 4.6.2 and 4.7.2: "DEFAULT" resolves to the server
## registered with the highest default priority, which is GodotPhysics3D /
## GodotPhysics2D in all three versions. What changed in 4.6 is that the editor
## writes physics/3d/physics_engine="Jolt Physics" into the project.godot of
## newly created projects (EditorNode::get_initial_settings), so a 4.6+
## project usually carries the explicit Jolt value, while "DEFAULT" still
## means Godot Physics. Only the raw setting and this mapping are reported;
## the engine exposes no API naming the server instance that is running.
func _get_physics_engine_info(dim: String) -> Dictionary:
	var version: Dictionary = Engine.get_version_info()
	var raw_3d := str(ProjectSettings.get_setting("physics/3d/physics_engine", "DEFAULT"))
	var raw_2d := str(ProjectSettings.get_setting("physics/2d/physics_engine", "DEFAULT"))
	# get_setting() ignores feature overrides such as physics_engine.windows;
	# the engine picks the value with overrides applied for this platform.
	var over_3d := str(ProjectSettings.get_setting_with_override("physics/3d/physics_engine"))
	var over_2d := str(ProjectSettings.get_setting_with_override("physics/2d/physics_engine"))
	var effective_3d := over_3d
	if over_3d == "DEFAULT" or over_3d.is_empty() or over_3d == "<null>":
		effective_3d = "GodotPhysics3D"
	var effective_2d := over_2d
	if over_2d == "DEFAULT" or over_2d.is_empty() or over_2d == "<null>":
		effective_2d = "GodotPhysics2D"
	var info := {
		"godot_version": version.get("string", ""),
		"3d_setting": raw_3d,
		"3d_effective": effective_3d,
		"2d_setting": raw_2d,
		"2d_effective": effective_2d,
		"platform": OS.get_name(),
		"note": "Changing physics/*/physics_engine only takes effect after restarting the editor and the game. DEFAULT resolves to Godot Physics on 4.5-4.7; projects created by the 4.6+ editor store 'Jolt Physics' explicitly. *_effective applies feature overrides (e.g. physics_engine.windows) for the platform the editor runs on; an export for another platform may differ.",
	}
	if not dim.is_empty():
		info["node_dimension"] = dim
		info["node_engine"] = effective_3d if dim == "3d" else effective_2d
	return info
