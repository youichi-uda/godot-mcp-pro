@tool
extends "res://addons/godot_mcp/commands/base_command.gd"

const PropertyParser := preload("res://addons/godot_mcp/utils/property_parser.gd")
const Physics := preload("res://addons/godot_mcp/commands/physics_commands.gd")
## Longer than nearly every bake, and below the 30 s after which the server gives up.
const BAKE_LIMIT_SEC := 24.0


func get_commands() -> Dictionary:
	return {
		"setup_navigation_region": _setup_navigation_region,
		"bake_navigation_mesh": _bake_navigation_mesh,
		"setup_navigation_agent": _setup_navigation_agent,
		"set_navigation_layers": _set_navigation_layers,
		"get_navigation_info": _get_navigation_info,
	}


func _is_3d_context(node: Node) -> bool:
	if node is Node3D:
		return true
	if node is Node2D:
		return false
	# Walk up to detect context
	var parent := node.get_parent()
	while parent != null:
		if parent is Node3D:
			return true
		if parent is Node2D:
			return false
		parent = parent.get_parent()
	return false


## Sets the given ones of these values: "" or what was wrong. What Godot only
## nearly took goes to notes.
func _set_given(target: Object, params: Dictionary, names: Array, notes: Array) -> String:
	var values := {}
	for key: String in names:
		if params.has(key):
			values[key] = params[key]
	if values.has("navigation_layers"):
		var mask := Physics.layer_mask(values["navigation_layers"])
		if mask.has("error"):
			return "navigation_layers: " + mask["error"]
		values["navigation_layers"] = mask["mask"]
	var done := PropertyParser.assign_all(target, values)
	notes.append_array(done["notes"])
	return done["error"]


## "2d", "3d", "auto" or nothing: {is_3d} or {error}.
func _wanted_mode(params: Dictionary, node: Node) -> Dictionary:
	match optional_string(params, "mode", "auto").to_lower():
		"2d": return {"is_3d": false}
		"3d": return {"is_3d": true}
		"auto", "": return {"is_3d": _is_3d_context(node)}
	return error_invalid_params("Nothing was added. Unknown mode '%s'. Valid: auto, 2d, 3d" % params["mode"])


func _setup_navigation_region(params: Dictionary) -> Dictionary:
	var result := require_string(params, "node_path")
	if result[1] != null:
		return result[1]
	var node_path: String = result[0]

	var node := find_node_by_path(node_path)
	if node == null:
		return error_not_found("Node at '%s'" % node_path)
	var root := get_edited_root()
	if root == null:
		return error_no_scene()

	var unsaved := guard_saved_with_scene(node)
	if not unsaved.is_empty():
		return unsaved
	var mode := _wanted_mode(params, node)
	if mode.has("error"):
		return mode
	var is_3d: bool = mode["is_3d"]
	var notes: Array = []

	if is_3d:
		var region := NavigationRegion3D.new()
		region.name = optional_string(params, "name", "NavigationRegion3D")

		var nav_mesh := NavigationMesh.new()
		nav_mesh.agent_radius = 0.5
		nav_mesh.agent_height = 1.5
		nav_mesh.agent_max_climb = 0.25
		nav_mesh.agent_max_slope = 45.0
		nav_mesh.cell_size = 0.25
		nav_mesh.cell_height = 0.25
		var wrong := _set_given(nav_mesh, params, ["agent_radius", "agent_height", "agent_max_climb", "agent_max_slope", "cell_size", "cell_height"], notes)
		region.navigation_mesh = nav_mesh

		if wrong.is_empty():
			wrong = _set_given(region, params, ["navigation_layers"], notes)
		if not wrong.is_empty():
			region.free()
			return error_invalid_params("Nothing was added. " + wrong)
		if params.has("source_geometry_mode"):
			notes.append("source_geometry_mode was ignored: it is for 2D regions.")

		add_child_with_undo(node, region, root, "MCP: Add NavigationRegion3D")

		return _with_notes(notes, {
			"node_path": str(root.get_path_to(region)),
			"type": "NavigationRegion3D",
			"agent_radius": nav_mesh.agent_radius,
			"agent_height": nav_mesh.agent_height,
			"cell_size": nav_mesh.cell_size,
			"created": true,
		})
	else:
		var region := NavigationRegion2D.new()
		region.name = optional_string(params, "name", "NavigationRegion2D")

		var nav_poly := NavigationPolygon.new()

		# Set parsed geometry source if available
		if params.has("source_geometry_mode"):
			var mode_str: String = str(params["source_geometry_mode"])
			match mode_str:
				"root_node": nav_poly.source_geometry_mode = NavigationPolygon.SOURCE_GEOMETRY_ROOT_NODE_CHILDREN
				"groups_with_children": nav_poly.source_geometry_mode = NavigationPolygon.SOURCE_GEOMETRY_GROUPS_WITH_CHILDREN
				"groups_explicit": nav_poly.source_geometry_mode = NavigationPolygon.SOURCE_GEOMETRY_GROUPS_EXPLICIT
				_:
					region.free()
					return error_invalid_params("Nothing was added. Unknown source_geometry_mode '%s'. Valid: root_node, groups_with_children, groups_explicit" % mode_str)

		region.navigation_polygon = nav_poly
		var wrong := _set_given(nav_poly, params, ["cell_size", "agent_radius"], notes)
		if wrong.is_empty():
			wrong = _set_given(region, params, ["navigation_layers"], notes)
		if not wrong.is_empty():
			region.free()
			return error_invalid_params("Nothing was added. " + wrong)
		for key: String in ["agent_height", "agent_max_climb", "agent_max_slope", "cell_height"]:
			if params.has(key):
				notes.append("%s was ignored: it is for 3D regions." % key)

		add_child_with_undo(node, region, root, "MCP: Add NavigationRegion2D")

		return _with_notes(notes, {
			"node_path": str(root.get_path_to(region)),
			"type": "NavigationRegion2D",
			"cell_size": nav_poly.cell_size,
			"created": true,
		})


func _with_notes(notes: Array, answer: Dictionary) -> Dictionary:
	if not notes.is_empty():
		answer["notes"] = notes
	return success(answer)


func _bake_navigation_mesh(params: Dictionary) -> Dictionary:
	var result := require_string(params, "node_path")
	if result[1] != null:
		return result[1]
	var node_path: String = result[0]

	var node := find_node_by_path(node_path)
	if node == null:
		return error_not_found("Node at '%s'" % node_path)
	if not node is NavigationRegion2D and not node is NavigationRegion3D:
		return error_invalid_params("Node '%s' is not a NavigationRegion2D or NavigationRegion3D" % node_path)
	var unsaved := guard_saved_with_scene(node)
	if not unsaved.is_empty():
		return unsaved

	if node is NavigationRegion3D:
		if (node as NavigationRegion3D).navigation_mesh == null:
			return error_invalid_params("NavigationRegion3D has no NavigationMesh resource")
	elif params.has("outline"):
		return _bake_outline(node as NavigationRegion2D, node_path, params["outline"])
	return await _bake_region(node, node_path, params.has("outline"))


## Polygons from the given corners.
func _bake_outline(region: NavigationRegion2D, node_path: String, corners: Variant) -> Dictionary:
	if not corners is Array or corners.size() < 3:
		return error_invalid_params("Nothing was changed. 'outline' must be an array of at least 3 points")
	var outline := PackedVector2Array()
	for point: Variant in corners:
		if point is Array and point.size() >= 2:
			outline.append(Vector2(float(point[0]), float(point[1])))
		elif point is Dictionary and (point.has("x") or point.has("y")):
			outline.append(Vector2(float(point.get("x", 0)), float(point.get("y", 0))))
		else:
			return error_invalid_params("Nothing was changed. 'outline' has a point that is not [x, y]: %s" % JSON.stringify(point))

	# Build the polygons on a resource that no region uses yet, then assign it.
	# Calling make_polygons_from_outlines() on the polygon a NavigationRegion2D
	# in the tree already holds freezes the editor (reproduced on Godot 4.7.2
	# and 4.8 beta 5).
	var built: NavigationPolygon
	if region.navigation_polygon != null:
		built = region.navigation_polygon.duplicate() as NavigationPolygon
	else:
		built = NavigationPolygon.new()
	built.clear_outlines()
	built.clear_polygons()
	built.add_outline(outline)
	# Walls are cut out, as in a bake without an outline. Only their colliders count
	# unless something else was chosen: a picture of the floor would leave nothing.
	var probe := built.duplicate() as NavigationPolygon
	match probe.parsed_geometry_type:
		NavigationPolygon.PARSED_GEOMETRY_BOTH: probe.parsed_geometry_type = NavigationPolygon.PARSED_GEOMETRY_STATIC_COLLIDERS
		NavigationPolygon.PARSED_GEOMETRY_MESH_INSTANCES: probe.parsed_geometry_type = NavigationPolygon.PARSED_GEOMETRY_BOTH
	var geometry := NavigationMeshSourceGeometryData2D.new()
	NavigationServer2D.parse_source_geometry_data(probe, geometry, region)
	# Godot keeps agent_radius from every edge, also from the outline, and regions that
	# touch are not connected then. So the walls are made larger instead.
	var walls := _with_margin(geometry, built.agent_radius)
	probe.agent_radius = 0.0
	if walls > 0:
		NavigationServer2D.bake_from_source_geometry_data(probe, geometry)
	var is_baked := walls > 0 and probe.get_polygon_count() > 0
	if is_baked:
		built.vertices = probe.vertices
		for i in probe.get_polygon_count():
			built.add_polygon(probe.get_polygon(i))
	else:
		built.make_polygons_from_outlines()
	if built.get_polygon_count() == 0:
		return error_invalid_params("Nothing was changed. Godot made no polygon from this outline: its lines must not cross and it must enclose an area.")
	set_property_with_undo(region, "navigation_polygon", built, "MCP: Bake navigation polygon from outline")
	var out := {
		"node_path": node_path,
		"type": "NavigationRegion2D",
		"outline_vertices": outline.size(),
		"polygon_count": built.get_polygon_count(),
		"baked": true,
	}
	var place := "below the region" if built.source_geometry_mode == NavigationPolygon.SOURCE_GEOMETRY_ROOT_NODE_CHILDREN else "of the group '%s'" % built.source_geometry_group_name
	if is_baked:
		out["note"] = "Static colliders %s were cut out, with agent_radius (%s) around them. The outline itself is as given, so that regions which touch are connected. Walls elsewhere in the scene are not seen." % [place, built.agent_radius]
	elif walls > 0:
		out["warning"] = "This is the plain outline: walls were NOT cut out. With agent_radius %s kept from every wall, nothing was left. Make the outline larger or agent_radius smaller." % built.agent_radius
	else:
		out["note"] = "This is the plain outline: there are no static colliders %s. Walls elsewhere in the scene are not seen." % place
	return success(out)


## Makes what is cut out larger by the radius of the agent. Returns how many there are.
func _with_margin(geometry: NavigationMeshSourceGeometryData2D, radius: float) -> int:
	var walls := geometry.get_obstruction_outlines()
	var carved: Array = []
	for obstacle: Dictionary in geometry.get_projected_obstructions():
		if obstacle.get("carve", false):
			carved.append(obstacle)  # Godot keeps no distance from these
			continue
		var shape := PackedVector2Array()
		for i in range(0, obstacle["vertices"].size() - 1, 2):
			shape.append(Vector2(obstacle["vertices"][i], obstacle["vertices"][i + 1]))
		walls.append(shape)
	var grown: Array[PackedVector2Array] = []
	for wall: PackedVector2Array in walls:
		if Geometry2D.is_polygon_clockwise(wall):
			wall.reverse()
		if radius > 0.0:
			grown.append_array(Geometry2D.offset_polygon(wall, radius, Geometry2D.JOIN_MITER))
		else:
			grown.append(wall)
	geometry.set_obstruction_outlines(grown)
	geometry.set_projected_obstructions(carved)
	return walls.size() + carved.size()


## Bakes from the geometry below the region and waits until the mesh is there.
func _bake_region(region: Node, node_path: String, outline_given: bool) -> Dictionary:
	var property := "navigation_mesh" if region is NavigationRegion3D else "navigation_polygon"
	var was_empty: bool = region.get(property) == null
	if was_empty:
		region.set(property, NavigationPolygon.new())
	var mesh: Resource = region.get(property)
	var foreign := guard_own_resource(mesh)
	if not foreign.is_empty():
		return foreign
	var before := {"vertices": mesh.get("vertices"), "polygons": mesh.get("polygons").duplicate(true)}

	region.call("bake_" + property)
	var started := Time.get_ticks_msec()
	while is_instance_valid(region) and region.call("is_baking") and Time.get_ticks_msec() - started < BAKE_LIMIT_SEC * 1000.0:
		await get_tree().process_frame
	if not is_instance_valid(region) or region.get(property) != mesh:
		return error_conflict("The bake of '%s' did not end: the region or its mesh was replaced meanwhile." % node_path)
	var out := {"node_path": node_path, "type": "NavigationRegion3D" if region is NavigationRegion3D else "NavigationRegion2D"}
	if region.call("is_baking"):
		mark_current_scene_unsaved()
		out["baked"] = false
		out["warning"] = "Still baking after %d s. Do not save yet: get_navigation_info shows polygon_count once it is done." % int(BAKE_LIMIT_SEC)
		return success(out)
	await get_tree().process_frame

	var polygons: int = mesh.call("get_polygon_count")
	if polygons == 0:
		for key: String in before:
			mesh.set(key, before[key])
		if was_empty:
			region.set(property, null)
		return error_invalid_params("Nothing was changed: the bake of '%s' gave no polygon. %s" % [node_path,
			"It uses the meshes or static colliders (see geometry_parsed_geometry_type) below the region; the floor must be larger than the agent." if region is NavigationRegion3D
			else "A 2D region needs an outline: pass 'outline' with at least 3 points."])
	if was_empty:
		record_values_with_undo([{"target": region, "property": property, "old": null, "value": mesh}], "MCP: Bake navigation")
	else:
		record_values_with_undo(before.keys().map(func(key: String) -> Dictionary:
			return {"target": mesh, "property": key, "old": before[key], "value": mesh.get(key)}), "MCP: Bake navigation")
		# Godot writes a mesh with a file of its own only after a set().
		for key: String in before:
			mesh.set(key, mesh.get(key))
		mark_current_scene_unsaved()
	out["baked"] = true
	out["polygon_count"] = polygons
	var others := users_of(mesh, region)
	if not others.is_empty():
		out["also_changed_nodes"] = others.slice(0, 20)
		out["warning"] = "These regions use the same %s, so they have the new polygons as well. Give one of them a copy of its own (Make Unique) and bake again if they are different places." % mesh.get_class()
	if outline_given:
		out["note"] = "outline was ignored: it is for 2D regions."
	return success(out)


const _AGENT_VALUES := [
	"path_desired_distance", "target_desired_distance", "radius", "neighbor_distance", "max_neighbors", "max_speed", "avoidance_enabled", "navigation_layers",
]


func _setup_navigation_agent(params: Dictionary) -> Dictionary:
	var result := require_string(params, "node_path")
	if result[1] != null:
		return result[1]
	var node_path: String = result[0]

	var node := find_node_by_path(node_path)
	if node == null:
		return error_not_found("Node at '%s'" % node_path)
	var root := get_edited_root()
	if root == null:
		return error_no_scene()

	var unsaved := guard_saved_with_scene(node)
	if not unsaved.is_empty():
		return unsaved
	var mode := _wanted_mode(params, node)
	if mode.has("error"):
		return mode
	var is_3d: bool = mode["is_3d"]
	var notes: Array = []
	if optional_float(params, "neighbor_distance", 0.0) < 0.0:
		return error_invalid_params("Nothing was added. 'neighbor_distance' must not be negative")

	var agent_name: String = optional_string(params, "name", "NavigationAgent3D" if is_3d else "NavigationAgent2D")

	if is_3d:
		var agent := NavigationAgent3D.new()
		agent.name = agent_name
		var wrong := _set_given(agent, params, _AGENT_VALUES, notes)
		if not wrong.is_empty():
			agent.free()
			return error_invalid_params("Nothing was added. " + wrong)

		add_child_with_undo(node, agent, root, "MCP: Add NavigationAgent3D")

		return _with_notes(notes, {
			"node_path": str(root.get_path_to(agent)),
			"type": "NavigationAgent3D",
			"radius": agent.radius,
			"max_speed": agent.max_speed,
			"avoidance_enabled": agent.avoidance_enabled,
			"navigation_layers": agent.navigation_layers,
			"created": true,
		})
	else:
		var agent := NavigationAgent2D.new()
		agent.name = agent_name
		var wrong := _set_given(agent, params, _AGENT_VALUES, notes)
		if not wrong.is_empty():
			agent.free()
			return error_invalid_params("Nothing was added. " + wrong)

		add_child_with_undo(node, agent, root, "MCP: Add NavigationAgent2D")

		return _with_notes(notes, {
			"node_path": str(root.get_path_to(agent)),
			"type": "NavigationAgent2D",
			"radius": agent.radius,
			"max_speed": agent.max_speed,
			"avoidance_enabled": agent.avoidance_enabled,
			"navigation_layers": agent.navigation_layers,
			"created": true,
		})


func _set_navigation_layers(params: Dictionary) -> Dictionary:
	var result := require_string(params, "node_path")
	if result[1] != null:
		return result[1]
	var node_path: String = result[0]

	var node := find_node_by_path(node_path)
	if node == null:
		return error_not_found("Node at '%s'" % node_path)

	if not (node is NavigationRegion2D or node is NavigationRegion3D or node is NavigationAgent2D or node is NavigationAgent3D):
		return error_invalid_params("Node '%s' is not a navigation region or agent" % node_path)
	var unsaved := guard_saved_with_scene(node)
	if not unsaved.is_empty():
		return unsaved

	# A bitmask, layer numbers, or names from the project settings.
	var masks := {}
	for key: String in ["layers", "layer_bits"]:
		if params.has(key):
			var mask := Physics.layer_mask(params[key])
			if mask.has("error"):
				return error_invalid_params("Nothing was changed. %s: %s" % [key, mask["error"]])
			masks[key] = mask["mask"]
	if params.has("layer_names"):
		var prefix: String = "layer_names/%s_navigation/layer_" % ("2d" if node is NavigationRegion2D or node is NavigationAgent2D else "3d")
		var known := {}
		for i in range(1, 33):
			var layer_name := str(ProjectSettings.get_setting(prefix + str(i), ""))
			if not layer_name.is_empty():
				known[layer_name] = known.get(layer_name, 0) | (1 << (i - 1))
		masks["layer_names"] = 0
		for layer_name: Variant in params["layer_names"]:
			if not known.has(str(layer_name)):
				return error_invalid_params("Nothing was changed. No navigation layer is called '%s'. Names in the project settings (%s*): %s" % [layer_name, prefix, ", ".join(known.keys()) if not known.is_empty() else "none"])
			masks["layer_names"] |= known[str(layer_name)]
	if masks.is_empty():
		return error_invalid_params("Must provide 'layers' (bitmask), 'layer_bits' (array of layer numbers), or 'layer_names' (array of named layers)")
	for key: String in masks:
		if masks[key] != masks.values()[0]:
			return error_invalid_params("Nothing was changed. %s and %s name different layers; give one of them" % [masks.keys()[0], key])

	var layers: int = masks.values()[0]
	set_property_with_undo(node, "navigation_layers", layers, "MCP: Set navigation layers")
	var out := {"node_path": node_path, "navigation_layers": layers, "updated": true}
	for key: String in ["layer_bits", "layer_names"]:
		if params.has(key):
			out[key] = params[key]
	return success(out)


func _get_navigation_info(params: Dictionary) -> Dictionary:
	var result := require_string(params, "node_path")
	if result[1] != null:
		return result[1]
	var node_path: String = result[0]

	var node := find_node_by_path(node_path)
	if node == null:
		return error_not_found("Node at '%s'" % node_path)

	var regions: Array = []
	var agents: Array = []

	_collect_navigation_nodes(node, regions, agents)

	# Collect named layers from ProjectSettings
	var layer_names_2d: Dictionary = {}
	var layer_names_3d: Dictionary = {}
	for i in range(1, 33):
		var key_2d: String = "layer_names/2d_navigation/layer_" + str(i)
		var key_3d: String = "layer_names/3d_navigation/layer_" + str(i)
		if ProjectSettings.has_setting(key_2d):
			var name_2d: String = str(ProjectSettings.get_setting(key_2d))
			if not name_2d.is_empty():
				layer_names_2d[i] = name_2d
		if ProjectSettings.has_setting(key_3d):
			var name_3d: String = str(ProjectSettings.get_setting(key_3d))
			if not name_3d.is_empty():
				layer_names_3d[i] = name_3d

	return success({
		"node_path": node_path,
		"regions": regions,
		"agents": agents,
		"region_count": regions.size(),
		"agent_count": agents.size(),
		"layer_names_2d": layer_names_2d,
		"layer_names_3d": layer_names_3d,
	})


func _collect_navigation_nodes(node: Node, regions: Array, agents: Array) -> void:
	if node is NavigationRegion2D:
		var region: NavigationRegion2D = node as NavigationRegion2D
		var region_info := {
			"path": str(get_edited_root().get_path_to(region)),
			"type": "NavigationRegion2D",
			"enabled": region.enabled,
			"navigation_layers": region.navigation_layers,
			"has_polygon": region.navigation_polygon != null,
		}
		if region.navigation_polygon != null:
			var nav_poly: NavigationPolygon = region.navigation_polygon
			region_info["outline_count"] = nav_poly.get_outline_count()
			region_info["polygon_count"] = nav_poly.get_polygon_count()
			region_info["cell_size"] = nav_poly.cell_size
			region_info["agent_radius"] = nav_poly.agent_radius
		regions.append(region_info)

	elif node is NavigationRegion3D:
		var region: NavigationRegion3D = node as NavigationRegion3D
		var region_info := {
			"path": str(get_edited_root().get_path_to(region)),
			"type": "NavigationRegion3D",
			"enabled": region.enabled,
			"navigation_layers": region.navigation_layers,
			"has_mesh": region.navigation_mesh != null,
		}
		if region.navigation_mesh != null:
			var nav_mesh: NavigationMesh = region.navigation_mesh
			region_info["polygon_count"] = nav_mesh.get_polygon_count()
			region_info["agent_radius"] = nav_mesh.agent_radius
			region_info["agent_height"] = nav_mesh.agent_height
			region_info["agent_max_climb"] = nav_mesh.agent_max_climb
			region_info["agent_max_slope"] = nav_mesh.agent_max_slope
			region_info["cell_size"] = nav_mesh.cell_size
			region_info["cell_height"] = nav_mesh.cell_height
		regions.append(region_info)

	if node is NavigationAgent2D:
		var agent: NavigationAgent2D = node as NavigationAgent2D
		agents.append({
			"path": str(get_edited_root().get_path_to(agent)),
			"type": "NavigationAgent2D",
			"radius": agent.radius,
			"max_speed": agent.max_speed,
			"path_desired_distance": agent.path_desired_distance,
			"target_desired_distance": agent.target_desired_distance,
			"neighbor_distance": agent.neighbor_distance,
			"max_neighbors": agent.max_neighbors,
			"avoidance_enabled": agent.avoidance_enabled,
			"navigation_layers": agent.navigation_layers,
		})

	elif node is NavigationAgent3D:
		var agent: NavigationAgent3D = node as NavigationAgent3D
		agents.append({
			"path": str(get_edited_root().get_path_to(agent)),
			"type": "NavigationAgent3D",
			"radius": agent.radius,
			"max_speed": agent.max_speed,
			"path_desired_distance": agent.path_desired_distance,
			"target_desired_distance": agent.target_desired_distance,
			"neighbor_distance": agent.neighbor_distance,
			"max_neighbors": agent.max_neighbors,
			"avoidance_enabled": agent.avoidance_enabled,
			"navigation_layers": agent.navigation_layers,
		})

	for child in node.get_children():
		_collect_navigation_nodes(child, regions, agents)
