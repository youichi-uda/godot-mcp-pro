@tool
extends "res://addons/godot_mcp/commands/base_command.gd"


const PropertyParser := preload("res://addons/godot_mcp/utils/property_parser.gd")


func get_commands() -> Dictionary:
	return {
		"find_nodes_by_type": _find_nodes_by_type,
		"find_signal_connections": _find_signal_connections,
		"batch_set_property": _batch_set_property,
		"batch_add_nodes": _batch_add_nodes,
		"find_node_references": _find_node_references,
		"get_scene_dependencies": _get_scene_dependencies,
		"cross_scene_set_property": _cross_scene_set_property,
	}


func _find_nodes_by_type(params: Dictionary) -> Dictionary:
	var result := require_string(params, "type")
	if result[1] != null:
		return result[1]
	var type_name: String = result[0]

	var root := get_edited_root()
	if root == null:
		return error_no_scene()

	var recursive: bool = optional_bool(params, "recursive", true)
	var matches: Array = []
	_search_by_type(root, type_name, recursive, matches)

	return success({"type": type_name, "matches": matches, "count": matches.size()})


func _search_by_type(node: Node, type_name: String, recursive: bool, matches: Array) -> void:
	if node.is_class(type_name) or node.get_class() == type_name:
		var root := get_edited_root()
		matches.append({
			"name": node.name,
			"path": str(root.get_path_to(node)),
			"type": node.get_class(),
		})
	if recursive:
		for child in node.get_children():
			_search_by_type(child, type_name, recursive, matches)


func _find_signal_connections(params: Dictionary) -> Dictionary:
	var root := get_edited_root()
	if root == null:
		return error_no_scene()

	var signal_filter: String = optional_string(params, "signal_name", "")
	var node_filter: String = optional_string(params, "node_path", "")

	var connections: Array = []
	_collect_signals(root, root, signal_filter, node_filter, connections)

	return success({"connections": connections, "count": connections.size()})


func _collect_signals(node: Node, root: Node, signal_filter: String, node_filter: String, connections: Array) -> void:
	var node_path := str(root.get_path_to(node))

	if node_filter.is_empty() or node_path.contains(node_filter):
		for sig_info in node.get_signal_list():
			var sig_name: String = sig_info["name"]
			if not signal_filter.is_empty() and not sig_name.contains(signal_filter):
				continue
			for conn in node.get_signal_connection_list(sig_name):
				connections.append({
					"source": node_path,
					"signal": sig_name,
					"target": str(root.get_path_to(conn["callable"].get_object())),
					"method": conn["callable"].get_method(),
				})

	for child in node.get_children():
		_collect_signals(child, root, signal_filter, node_filter, connections)


func _batch_set_property(params: Dictionary) -> Dictionary:
	var result := require_string(params, "type")
	if result[1] != null:
		return result[1]
	var type_name: String = result[0]

	var result2 := require_string(params, "property")
	if result2[1] != null:
		return result2[1]
	var property: String = result2[0]

	if not params.has("value"):
		return error_invalid_params("Missing required parameter: value")
	var value = params["value"]

	var root := get_edited_root()
	if root == null:
		return error_no_scene()

	if not ClassDB.class_exists(type_name):
		return error_invalid_params("Unknown node type: %s" % type_name)

	# All or nothing: a node that does not take the value puts the others back.
	var found := _set_on_type(root, root, type_name, property, value)
	if not found["error"].is_empty():
		_put_back(found["changes"])
		return error_invalid_params("Nothing was changed. " + found["error"])
	if not found["changes"].is_empty():
		record_values_with_undo(found["changes"], "MCP: Batch set %s" % property)

	var payload := {"property": property, "affected": found["affected"], "count": found["affected"].size()}
	if found["affected"].is_empty():
		payload["message"] = "Nothing was changed: the scene has no %s node of its own." % type_name
	if not found["inside_instances"].is_empty():
		payload["skipped_inside_instances"] = found["inside_instances"]
		payload["hint"] = "Nodes inside an instanced scene belong to that scene: open it and change them there."
	if not found["notes"].is_empty():
		payload["notes"] = found["notes"]
	return success(payload)


## Sets the property on every node of the type below `node`.
## {affected: [paths], changes: [{target, property, old, value}], notes, error}
## preview: setters of @tool scripts do not run, they may do anything.
func _set_on_type(node: Node, root: Node, type_name: String, property: String, value: Variant, preview := false) -> Dictionary:
	var out := {"affected": [], "changes": [], "notes": [], "inside_instances": [], "error": ""}
	var without := ""
	var nodes: Array = [node]
	while not nodes.is_empty():
		# From the end, so the first child goes there last.
		var current: Node = nodes.pop_back()
		var children := current.get_children()
		children.reverse()
		nodes.append_array(children)
		if not current.is_class(type_name):
			continue
		var path := str(root.get_path_to(current))
		# Other scripts on nodes of the same type do not have the property.
		if not property in current:
			without = PropertyParser.assign(current, property, value, root)["error"]
			continue
		# What is set inside an instance is not saved with this scene.
		if not _is_saved_with(current, root):
			out["inside_instances"].append(path)
			continue
		var script := current.get_script() as Script
		var done := PropertyParser.assign(current, property, value, root, preview and script != null and script.is_tool())
		if not done["ok"]:
			out["error"] = "%s: %s" % [path, done["error"]]
			return out
		out["affected"].append(path)
		out["changes"].append({"target": current, "property": property, "old": done["old"], "value": done["value"]})
		if not done["note"].is_empty():
			out["notes"].append("%s: %s" % [path, done["note"]])
	if out["affected"].is_empty() and out["inside_instances"].is_empty():
		out["error"] = without
	return out


func _is_saved_with(node: Node, root: Node) -> bool:
	while node != null and node != root and node.owner != root:
		if node.owner == null or not root.is_editable_instance(node.owner):
			return false
		node = node.owner
	return node != null


func _put_back(changes: Array) -> void:
	for change: Dictionary in changes:
		(change["target"] as Object).set(change["property"], change["old"])


func _batch_add_nodes(params: Dictionary) -> Dictionary:
	if not params.has("nodes") or not params["nodes"] is Array:
		return error_invalid_params("Missing required parameter: nodes (Array)")

	var nodes_data: Array = params["nodes"]
	if nodes_data.is_empty():
		return error_invalid_params("nodes array is empty")

	var root := get_edited_root()
	if root == null:
		return error_no_scene()

	var created: Array = []
	var errors: Array = []

	for i: int in nodes_data.size():
		if not nodes_data[i] is Dictionary:
			errors.append({"index": i, "error": "Not an object with type, name, parent_path, properties"})
			continue
		var entry: Dictionary = nodes_data[i]

		if not entry.has("type") or not entry["type"] is String:
			errors.append({"index": i, "error": "Missing or invalid 'type'"})
			continue

		var type: String = entry["type"]
		if not ClassDB.class_exists(type):
			errors.append({"index": i, "error": "Unknown node type: %s" % type})
			continue

		var parent_path: String = entry.get("parent_path", ".") if entry.has("parent_path") and entry["parent_path"] is String else "."
		var node_name: String = entry.get("name", "") if entry.has("name") and entry["name"] is String else ""
		var properties: Dictionary = entry.get("properties", {}) if entry.has("properties") and entry["properties"] is Dictionary else {}

		var parent := find_node_by_path(parent_path)
		if parent == null:
			errors.append({"index": i, "error": "Parent node '%s' not found" % parent_path})
			continue
		var blocked := guard_saved_with_scene(parent)
		if not blocked.is_empty():
			errors.append({"index": i, "error": blocked["error"]["message"]})
			continue

		if not ClassDB.is_parent_class(type, "Node") or not ClassDB.can_instantiate(type):
			errors.append({"index": i, "error": "'%s' is not a node type that can be created" % type})
			continue
		var node: Node = ClassDB.instantiate(type)
		if not node_name.is_empty():
			node.name = node_name

		# global_position and the like mean something only below the parent.
		var in_world := {}
		for key: String in properties.keys():
			if key.begins_with("global_"):
				in_world[key] = properties[key]
		var local := properties.duplicate()
		for key: String in in_world:
			local.erase(key)
		var set_all := PropertyParser.assign_all(node, local, root)
		if not set_all["ok"]:
			node.free()
			errors.append({"index": i, "error": "The node was not added. " + set_all["error"]})
			continue

		add_child_with_undo(parent, node, root, "MCP: Batch add %s" % type)
		var set_world := PropertyParser.assign_all(node, in_world, root)
		set_all["notes"] += set_world["notes"]
		if not set_world["ok"]:
			errors.append({"index": i, "error": "The node was added, but " + set_world["error"]})

		created.append({
			"index": i,
			"type": type,
			"name": str(node.name),
			"parent": parent_path,
			"node_path": str(root.get_path_to(node)),
		})
		if not set_all["notes"].is_empty():
			created[-1]["notes"] = set_all["notes"]

	if created.is_empty():
		return error_invalid_params("No node was added. " + "; ".join(PackedStringArray(errors.map(func(e: Dictionary) -> String: return "%d: %s" % [e["index"], e["error"]]))))
	var result := {"created": created, "count": created.size()}
	if not errors.is_empty():
		result["errors"] = errors
		result["message"] = "%d of %d nodes were added, not all as asked; see errors." % [created.size(), nodes_data.size()]
	return success(result)


func _find_node_references(params: Dictionary) -> Dictionary:
	var result := require_string(params, "pattern")
	if result[1] != null:
		return result[1]
	var pattern: String = result[0]

	# Search through all .tscn and .gd files for references
	var matches: Array = []
	_search_files_for_pattern("res://", pattern, matches, 100)

	return success({"pattern": pattern, "matches": matches, "count": matches.size()})


func _search_files_for_pattern(path: String, pattern: String, matches: Array, max_results: int) -> void:
	if matches.size() >= max_results:
		return

	var dir := DirAccess.open(path)
	if dir == null:
		return

	dir.list_dir_begin()
	var file_name := dir.get_next()

	while not file_name.is_empty() and matches.size() < max_results:
		if file_name.begins_with("."):
			file_name = dir.get_next()
			continue

		var full_path := path.path_join(file_name)

		if dir.current_is_dir():
			_search_files_for_pattern(full_path, pattern, matches, max_results)
		elif file_name.get_extension() in ["tscn", "gd", "cs", "tres", "gdshader"]:
			var file := FileAccess.open(full_path, FileAccess.READ)
			if file:
				var content := file.get_as_text()
				file.close()
				if content.contains(pattern):
					# Find line numbers
					var lines := content.split("\n")
					var line_matches: Array = []
					for i in lines.size():
						if lines[i].contains(pattern):
							line_matches.append(i + 1)
							if line_matches.size() >= 5:
								break
					matches.append({
						"file": full_path,
						"lines": line_matches,
					})

		file_name = dir.get_next()
	dir.list_dir_end()


func _cross_scene_set_property(params: Dictionary) -> Dictionary:
	var result := require_string(params, "type")
	if result[1] != null:
		return result[1]
	var type_name: String = result[0]

	var result2 := require_string(params, "property")
	if result2[1] != null:
		return result2[1]
	var property: String = result2[0]

	if not params.has("value"):
		return error_invalid_params("Missing required parameter: value")
	var value = params["value"]

	if not ClassDB.class_exists(type_name):
		return error_invalid_params("Unknown node type: %s" % type_name)

	var path_filter: String = optional_string(params, "path_filter", "res://")
	var exclude_addons: bool = optional_bool(params, "exclude_addons", true)
	var force: bool = optional_bool(params, "force", false)
	var dry_run: bool = optional_bool(params, "dry_run", not force)
	if not dry_run and not force:
		return error_invalid_params("cross_scene_set_property requires force=true when dry_run=false")

	var scenes_affected: Array = []
	var skipped_open_scenes: Array = []
	var errors: Array = []
	var total_nodes: int = 0
	var scene_files: Array = []
	if FileAccess.file_exists(path_filter):
		if path_filter.get_extension() != "tscn":
			return error_invalid_params("path_filter is a folder or one .tscn file, not '%s'" % path_filter)
		scene_files.append(path_filter)
	elif DirAccess.open(path_filter) == null:
		return error_not_found("Folder '%s'" % path_filter)
	else:
		_collect_scene_files(path_filter, scene_files, exclude_addons)

	for scene_path: String in scene_files:
		var normalized_scene_path := normalize_project_path(scene_path)

		if is_scene_path_open(normalized_scene_path):
			if is_active_scene_path(normalized_scene_path) and force and not dry_run:
				var root := get_edited_root()
				var live := _set_on_type(root, root, type_name, property, value)
				var live_affected_nodes: Array = live["affected"]
				if not live["error"].is_empty():
					_put_back(live["changes"])
					errors.append({"scene": normalized_scene_path, "error": live["error"]})
				elif not live["changes"].is_empty():
					record_values_with_undo(live["changes"], "MCP: Cross-scene set %s" % property)
					scenes_affected.append({
						"scene": normalized_scene_path,
						"nodes": live_affected_nodes,
						"count": live_affected_nodes.size(),
						"mode": "live_open_scene",
					})
					total_nodes += live_affected_nodes.size()
			else:
				var reason := "open scene skipped during dry_run" if dry_run else "open scene is not the active editor scene"
				skipped_open_scenes.append({"scene": normalized_scene_path, "reason": reason})
			continue

		# From the file: the editor may have an older one in memory, and saving
		# that would undo what another program wrote.
		var packed := ResourceLoader.load(scene_path, "", ResourceLoader.CACHE_MODE_IGNORE) as PackedScene
		# The state the editor opens a scene with: without it, what the scene
		# changes inside its instances is lost when it is packed again.
		var instance: Node = null if packed == null else packed.instantiate(PackedScene.GEN_EDIT_STATE_MAIN)
		if instance == null:
			errors.append({"scene": normalized_scene_path, "error": "The scene could not be loaded"})
			continue

		var found := _set_on_type(instance, instance, type_name, property, value, dry_run)
		var affected_nodes: Array = found["affected"]
		if not found["error"].is_empty():
			errors.append({"scene": normalized_scene_path, "error": found["error"]})
		elif not affected_nodes.is_empty():
			if not dry_run:
				var failed := _pack_and_save(instance, normalized_scene_path)
				if not failed.is_empty():
					errors.append({"scene": normalized_scene_path, "error": failed})
					instance.free()
					continue
			scenes_affected.append({
				"scene": normalized_scene_path,
				"nodes": affected_nodes,
				"count": affected_nodes.size(),
				"mode": "dry_run" if dry_run else "offline_saved",
			})
			total_nodes += affected_nodes.size()

		instance.free()

	# Rescan filesystem so editor picks up changes
	if not scenes_affected.is_empty():
		EditorInterface.get_resource_filesystem().scan()

	if scenes_affected.is_empty() and not errors.is_empty():
		return error_invalid_params("No scene was changed. " + "; ".join(PackedStringArray(errors.map(func(e: Dictionary) -> String: return "%s: %s" % [e["scene"], e["error"]]))).left(1500))
	var message := "Dry run only. Re-run with force=true and dry_run=false to write closed scenes and live-edit the active open scene."
	if not dry_run:
		message = "Nothing was changed: no closed scene and not the active one has such a node." if scenes_affected.is_empty() else "Changes applied."
	if not errors.is_empty():
		message += " Not possible in %d scenes; see errors." % errors.size()
	var payload := {
		"type": type_name,
		"property": property,
		"dry_run": dry_run,
		"force": force,
		"scenes_affected": scenes_affected,
		"skipped_open_scenes": skipped_open_scenes,
		"total_scenes": scenes_affected.size(),
		"total_nodes": total_nodes,
		"message": message,
	}
	if not errors.is_empty():
		payload["errors"] = errors
	return success(payload)


## Writes the scene; "" when that worked.
func _pack_and_save(instance: Node, path: String) -> String:
	var packed := PackedScene.new()
	var err := packed.pack(instance)
	if err != OK:
		return "could not be packed: %s" % error_string(err)
	var failed := save_resource_checked(packed, path)
	if not failed.is_empty():
		return failed["error"]["message"]
	if ResourceLoader.has_cached(path):
		ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_REPLACE)
	return ""


func _collect_scene_files(path: String, files: Array, exclude_addons: bool) -> void:
	var dir := DirAccess.open(path)
	if dir == null:
		return
	dir.list_dir_begin()
	var file_name := dir.get_next()
	while not file_name.is_empty():
		if file_name.begins_with("."):
			file_name = dir.get_next()
			continue
		var full_path := path.path_join(file_name)
		if dir.current_is_dir():
			if exclude_addons and file_name == "addons":
				file_name = dir.get_next()
				continue
			_collect_scene_files(full_path, files, exclude_addons)
		elif file_name.get_extension() == "tscn":
			files.append(full_path)
		file_name = dir.get_next()
	dir.list_dir_end()


func _get_scene_dependencies(params: Dictionary) -> Dictionary:
	var result := require_string(params, "path")
	if result[1] != null:
		return result[1]
	var path: String = result[0]

	if not FileAccess.file_exists(path):
		return error_not_found("File '%s'" % path)

	var deps := ResourceLoader.get_dependencies(path)
	var dependencies: Array = []
	for dep: String in deps:
		# Format: "path::type"
		var parts := dep.split("::")
		dependencies.append({
			"path": parts[0] if parts.size() > 0 else dep,
			"type": parts[2] if parts.size() > 2 else "",
		})

	return success({"path": path, "dependencies": dependencies, "count": dependencies.size()})
