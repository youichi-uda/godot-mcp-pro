@tool
extends "res://addons/godot_mcp/commands/base_command.gd"

const NodeUtils := preload("res://addons/godot_mcp/utils/node_utils.gd")
const PropertyParser := preload("res://addons/godot_mcp/utils/property_parser.gd")


func get_commands() -> Dictionary:
	return {
		"add_node": _add_node,
		"delete_node": _delete_node,
		"duplicate_node": _duplicate_node,
		"move_node": _move_node,
		"update_property": _update_property,
		"get_node_properties": _get_node_properties,
		"add_resource": _add_resource,
		"set_anchor_preset": _set_anchor_preset,
		"rename_node": _rename_node,
		"connect_signal": _connect_signal,
		"disconnect_signal": _disconnect_signal,
		"get_node_groups": _get_node_groups,
		"set_node_groups": _set_node_groups,
		"find_nodes_in_group": _find_nodes_in_group,
		"get_editor_selection": _get_editor_selection,
		"select_nodes": _select_nodes,
		"clear_editor_selection": _clear_editor_selection,
	}


func _find_script_by_class_name(class_name_str: String) -> Script:
	# Search project files for a script with matching class_name
	var global_classes: Array = ProjectSettings.get_global_class_list()
	for entry: Dictionary in global_classes:
		if entry.get("class", "") == class_name_str:
			var path: String = entry.get("path", "")
			if not path.is_empty():
				return load(path) as Script
	return null


func _add_node(params: Dictionary) -> Dictionary:
	var result := require_string(params, "type")
	if result[1] != null:
		return result[1]
	var type: String = result[0]

	var parent_path: String = optional_string(params, "parent_path", ".")
	var node_name: String = optional_string(params, "name", "")
	var properties: Dictionary = params.get("properties", {})

	var root := get_edited_root()
	if root == null:
		return error_no_scene()

	var parent := find_node_by_path(parent_path)
	if parent == null:
		return error_not_found("Parent node '%s'" % parent_path, "Use get_scene_tree to see available nodes")
	var blocked := guard_saved_with_scene(parent)
	if not blocked.is_empty():
		return blocked

	var node: Node
	var custom_script: Script = null

	if ClassDB.class_exists(type):
		# class_exists() is also true for Resources and abstract classes.
		# Assigning either into the typed `node` local raises, which aborts the
		# handler so the caller gets no response at all.
		if not ClassDB.is_parent_class(type, "Node"):
			return error_invalid_params("'%s' is not a Node type" % type)
		if not ClassDB.can_instantiate(type):
			return error_invalid_params("'%s' is abstract and cannot be instantiated" % type)
		node = ClassDB.instantiate(type)
	else:
		# Try to find a script with matching class_name
		custom_script = _find_script_by_class_name(type)
		if custom_script == null:
			return error_invalid_params("Unknown node type: '%s'. Not found in ClassDB or as a script class_name. Use list_scripts to see available script classes." % type)
		var base_type: String = custom_script.get_instance_base_type()
		if not ClassDB.class_exists(base_type) or not ClassDB.is_parent_class(base_type, "Node"):
			return error_invalid_params("Script '%s' extends '%s' which is not a valid node type" % [type, base_type])
		if not ClassDB.can_instantiate(base_type):
			return error_invalid_params("Script '%s' extends abstract class '%s'" % [type, base_type])
		node = ClassDB.instantiate(base_type)
		node.set_script(custom_script)
	if node == null:
		return error_internal("Could not instantiate '%s'" % type)
	node.name = node_name if not node_name.is_empty() else type

	# global_position and the like mean something only below the parent.
	var in_world := {}
	for key: String in properties:
		if key.begins_with("global_"):
			in_world[key] = properties[key]
	var local := properties.duplicate()
	for key: String in in_world:
		local.erase(key)
	var set_all := PropertyParser.assign_all(node, local, root)
	if set_all["ok"]:
		parent.add_child(node, true)
		node.owner = root
		var set_world := PropertyParser.assign_all(node, in_world, root)
		set_world["notes"] = set_all["notes"] + set_world["notes"]
		set_all = set_world
	if not set_all["ok"]:
		if node.get_parent() != null:
			parent.remove_child(node)
		node.free()
		return error_invalid_params("The node was not added. " + set_all["error"])

	var undo_redo := get_undo_redo()
	undo_redo.create_action("MCP: Add %s" % type)
	undo_redo.add_do_method(parent, "add_child", node, true)
	undo_redo.add_do_method(node, "set_owner", root)
	undo_redo.add_do_reference(node)
	undo_redo.add_undo_method(parent, "remove_child", node)
	undo_redo.commit_action(false)

	var payload := {
		"node_path": str(root.get_path_to(node)),
		"type": type,
		"name": str(node.name),
	}
	if not set_all["notes"].is_empty():
		payload["notes"] = set_all["notes"]
	return success(payload)


## The nodes of this branch that belong to the scene (and the node itself): they
## lose their owner when the branch is taken out, and a node without an owner is
## not saved.
func _owned_by_scene(node: Node, root: Node) -> Array[Node]:
	var out: Array[Node] = [node]
	for child in node.find_children("*", "", true, false):
		if child.owner == root:
			out.append(child)
	return out


## Refuses to delete, move or rename a node that comes from another scene: it
## would be there again, under its old name, when this scene is opened.
func _guard_own_node(node: Node, root: Node) -> Dictionary:
	if node == root:
		return {}
	var blocked := guard_saved_with_scene(node)
	if not blocked.is_empty():
		return blocked
	var from := ""
	if node.owner != root:
		from = node.owner.scene_file_path
	elif ResourceLoader.exists(root.scene_file_path):
		# Scenes that this one inherits from: the root of each is an instance of the next.
		var path := str(root.get_path_to(node))
		var packed := load(root.scene_file_path) as PackedScene
		while packed != null and packed.get_state().get_node_count() > 0 and from.is_empty():
			packed = packed.get_state().get_node_instance(0)
			if packed != null:
				var state := packed.get_state()
				for i in state.get_node_count():
					if str(state.get_node_path(i)).trim_prefix("./") == path:
						from = packed.resource_path
	if from.is_empty():
		return {}
	return error_conflict("Node '%s' comes from the scene '%s'. Here its properties can be changed, but it cannot be deleted, moved or renamed: it would be back when this scene is opened. Nothing was changed." % [root.get_path_to(node), from], {
		"suggestion": "Open '%s' and change it there, or hide the node here." % from,
	})


## Every NodePath that the scene saves and that leads to a node: properties
## (RemoteTransform2D, exported paths, also in lists and dictionaries), animation
## tracks, the filters of an AnimationTree, and what a MultiplayerSynchronizer
## replicates.
## [{holder, what, path, start, target, object, set}]: `path` is read from `start`
## on; `object` is what holds it and `set` how it is written. A resource that
## several nodes use is there once for every node it is read from, also where the
## path leads nowhere now ("target" is null): it may where this scene is used.
## deleted: also the fields that hold a node itself, and not what this branch has.
func _node_paths(root: Node, deleted: Node = null) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var seen := {}
	var pictures := {}  # the resources that were looked through
	# With Editable Children also the nodes of an instance are saved here.
	var holders: Array = [root] + root.find_children("*", "", true, false).filter(is_saved_with_scene)
	if deleted != null:
		holders = holders.filter(func(node: Node) -> bool: return not _is_inside(node, deleted))
	# An AnimationTree has the animations of its AnimationPlayer: the player first,
	# wherever it stands.
	for holder: Node in holders.filter(func(node: Node) -> bool: return not node is AnimationTree) + holders.filter(func(node: Node) -> bool: return node is AnimationTree):
		for info: Dictionary in holder.get_property_list():
			if info["type"] < TYPE_NODE_PATH:
				continue  # most of them: numbers, texts, vectors
			if info["type"] in [TYPE_NODE_PATH, TYPE_ARRAY, TYPE_DICTIONARY] and info["usage"] & PROPERTY_USAGE_STORAGE:
				var inside := _paths_in(holder.get(info["name"]))
				var start: Node = holder
				if holder is AnimationMixer and info["name"] == "root_motion_track":
					start = holder.get_node_or_null((holder as AnimationMixer).root_node)  # it names a track
				for i: int in inside.size():
					out.append({"holder": holder, "what": info["name"], "path": inside[i], "start": start, "object": holder, "set": "property", "at": i})
			if deleted != null and info["type"] in [TYPE_OBJECT, TYPE_ARRAY, TYPE_DICTIONARY] and info["usage"] & PROPERTY_USAGE_STORAGE:
				var held := {}
				_nodes_in(holder.get(info["name"]), info["name"], root, held)
				for where: String in held:
					out.append({"holder": holder, "what": where, "path": str(holder.get_path_to(held[where])), "start": holder, "object": holder, "set": "node"})
			if info["type"] in [TYPE_OBJECT, TYPE_ARRAY, TYPE_DICTIONARY] and info["usage"] & PROPERTY_USAGE_STORAGE:
				var textures := {}
				_viewport_textures(holder.get(info["name"]), info["name"], root, pictures, textures)
				for texture: ViewportTexture in textures:
					# It is read from the root of the scene that the texture comes with.
					var from: Node = texture.get_local_scene()
					if from == null:
						# One that was just made is saved with the edited scene.
						from = root if holder == root or holder.owner == root or _is_part_of_scene(texture, root) else holder.owner
					out.append({"holder": holder, "what": textures[texture], "path": str(texture.viewport_path), "start": from, "object": texture, "set": "viewport"})
		if holder is AnimationMixer:
			var start := (holder as AnimationMixer).get_node_or_null((holder as AnimationMixer).root_node)
			var player := (holder as AnimationTree).get_node_or_null((holder as AnimationTree).anim_player) if holder is AnimationTree else null
			var names: PackedStringArray = holder.get_animation_list()
			if deleted != null and player != null and _is_inside(player, deleted):
				names = []  # they go with the player
			for animation_name: String in names:
				var animation: Animation = holder.get_animation(animation_name)
				if seen.has([animation, start]):
					continue  # an AnimationTree has those of its AnimationPlayer
				seen[[animation, start]] = true
				for i: int in animation.get_track_count():
					out.append({"holder": holder, "what": "animation '%s', track %d" % [animation_name, i], "path": str(animation.track_get_path(i)), "start": start, "object": animation, "set": "track", "track": i})
			if holder is AnimationTree:
				for node: AnimationNode in _animation_nodes((holder as AnimationTree).tree_root):
					for path: NodePath in node.get("filters"):
						out.append({"holder": holder, "what": "a filter of %s in tree_root" % node.get_class(), "path": str(path), "start": start, "object": node, "set": "filter", "track": str(path)})
		elif holder is MultiplayerSynchronizer and (holder as MultiplayerSynchronizer).replication_config != null:
			var config := (holder as MultiplayerSynchronizer).replication_config
			for i: int in config.get_properties().size():
				out.append({"holder": holder, "what": "replication_config, property %d" % i, "path": str(config.get_properties()[i]), "start": holder.get_node_or_null((holder as MultiplayerSynchronizer).root_path), "object": config, "set": "replicated", "track": i})
	for entry: Dictionary in out:
		entry["target"] = _follow(entry["start"], entry["path"])
		if entry["target"] != null and not (_is_inside(entry["start"], root) and _is_inside(entry["target"], root)):
			entry["outside"] = true  # meant for where this scene is used; here it leads into the editor
			entry["why"] = "It leads out of this scene."
	return out.filter(func(entry: Dictionary) -> bool:
		# An AnimationTree plays the animations of its AnimationPlayer.
		return entry["target"] != null or not (entry["set"] == "property" or (entry["set"] == "track" and entry["holder"] is AnimationTree and not (entry["holder"] as AnimationTree).anim_player.is_empty())))


## The nodes of the scene that a field holds: itself, in a list or in a dictionary.
## {where: node}
func _nodes_in(value: Variant, where: String, root: Node, out: Dictionary) -> void:
	match typeof(value):
		TYPE_ARRAY:
			for i: int in value.size():
				_nodes_in(value[i], "%s[%d]" % [where, i], root, out)
		TYPE_DICTIONARY:
			var number := 0
			for key: Variant in value:
				number += 1
				_nodes_in(key, "%s, key %d" % [where, number], root, out)
				_nodes_in(value[key], "%s[%s]" % [where, key], root, out)
		TYPE_OBJECT:
			if is_instance_valid(value) and value is Node and _is_inside(value, root):
				out[where] = value


## The ViewportTextures in a value: itself, in a list, in a material or in what
## that holds, as far as it belongs to this scene. {texture: where}
func _viewport_textures(value: Variant, where: String, root: Node, seen: Dictionary, out: Dictionary) -> void:
	if value is Array:
		for i: int in value.size():
			if value[i] is Resource or value[i] is Array or value[i] is Dictionary:
				_viewport_textures(value[i], "%s[%d]" % [where, i], root, seen, out)
	elif value is Dictionary:
		for key: Variant in value:
			if value[key] is Resource or value[key] is Array or value[key] is Dictionary:
				_viewport_textures(value[key], "%s[%s]" % [where, key], root, seen, out)
	elif value is Resource and not seen.has(value) and not (value is Image or value is ImageTexture):
		seen[value] = true
		if value is ViewportTexture:
			out[value] = where
		elif _is_part_of_scene(value, root):
			# The lists of a mesh hold its corners, which are slow to read.
			var kinds := [TYPE_OBJECT] if value is Mesh else [TYPE_OBJECT, TYPE_ARRAY, TYPE_DICTIONARY]
			for info: Dictionary in value.get_property_list():
				if info["type"] in kinds and info["usage"] & PROPERTY_USAGE_STORAGE:
					_viewport_textures(value.get(info["name"]), "%s/%s" % [where, info["name"]], root, seen, out)


## An animation node with all that are inside it.
func _animation_nodes(from: AnimationNode) -> Array[AnimationNode]:
	var out: Array[AnimationNode] = []
	var queue: Array = [from]
	while not queue.is_empty():
		var node: AnimationNode = queue.pop_back()
		if node == null or node in out:
			continue
		out.append(node)
		for info: Dictionary in node.get_property_list():
			if info["type"] == TYPE_OBJECT and node.get(info["name"]) is AnimationNode:
				queue.append(node.get(info["name"]))
	return out


func _is_inside(node: Node, root: Node) -> bool:
	return node == root or root.is_ancestor_of(node)


func _paths_in(value: Variant) -> PackedStringArray:
	var out: PackedStringArray = []
	if value is NodePath:
		out.append(str(value))
	elif value is Array:
		for item: Variant in value:
			out.append_array(_paths_in(item))
	elif value is Dictionary:
		for key: Variant in value:
			out.append_array(_paths_in(key))
			out.append_array(_paths_in(value[key]))
	return out


func _follow(start: Node, path: String) -> Node:
	var to := path.get_slice(":", 0)
	return null if start == null or to.is_empty() else start.get_node_or_null(to)


## Does the change to this object reach the disk with this scene? An animation in
## a file of its own does not: other scenes may use it with the old names.
func _is_part_of_scene(object: Object, root: Node) -> bool:
	if object is Node:
		return true
	var path := (object as Resource).resource_path
	return path.is_empty() or ("::" in path and path.get_slice("::", 0) == root.scene_file_path)


## Where each node will be: the names from the scene's root on, after the change.
func _names_to(node: Node, root: Node, moved: Node, new_parent: Node, new_name: String) -> PackedStringArray:
	var out: PackedStringArray = []
	while node != null and node != root:
		out.append(new_name if node == moved else str(node.name))
		node = new_parent if node == moved else node.get_parent()
	out.reverse()
	return out


func _way(from: PackedStringArray, to: PackedStringArray) -> String:
	var shared := 0
	while shared < mini(from.size(), to.size()) and from[shared] == to[shared]:
		shared += 1
	var parts: PackedStringArray = []
	for _i: int in from.size() - shared:
		parts.append("..")
	parts.append_array(to.slice(shared))
	return "." if parts.is_empty() else "/".join(parts)


## The path that leads to the same node once `moved` has this name and parent; the
## same text when it goes on working.
func _path_after(entry: Dictionary, root: Node, moved: Node, new_parent: Node, new_name: String) -> String:
	var path: String = entry["path"]
	var nodes := path.get_slice(":", 0)
	var rest := path.substr(nodes.length())
	var start: Node = entry["start"]
	var target: Node = entry["target"]
	if "%" in nodes:
		# %Name is found wherever the node is; its name can be a new one.
		var parts := nodes.split("/")
		var at := start
		var cut := false  # does a step between a node and its parent break?
		for i: int in parts.size():
			var before := at
			at = at.get_node_or_null(parts[i]) if at != null else null
			if not parts[i].begins_with("%") and parts[i] != ".":
				cut = cut or (before if parts[i] == ".." else at) == moved
			if at == moved and parts[i].trim_prefix("%") == str(moved.name):
				parts[i] = ("%" if parts[i].begins_with("%") else "") + new_name
		if new_parent == moved.get_parent() or not cut:
			return "/".join(parts) + rest
	elif start.get_path_to(target) != NodePath(nodes) and not (moved == start or moved == target or moved.is_ancestor_of(start) or moved.is_ancestor_of(target)):
		return path  # a way round that the user wrote; looked at again afterwards
	var old := _way(_names_to(start, root, null, null, ""), _names_to(target, root, null, null, ""))
	var new := _way(_names_to(start, root, moved, new_parent, new_name), _names_to(target, root, moved, new_parent, new_name))
	return path if old == new else new + rest


## Refuses a name that another %Name of the scene has: Godot would take the mark off
## one of them, and the paths with %Name would lead to the other.
func _guard_unique_name(node: Node, name: String) -> Dictionary:
	if not node.unique_name_in_owner or node.owner == null:
		return {}
	var other := node.owner.get_node_or_null("%" + name)
	if other == null or other == node or other.owner != node.owner:
		return {}
	return error_conflict("'%s' would be called '%s' there, and '%%%s' is the unique name of '%s' already. Nothing was changed." % [node.name, name, name, get_edited_root().get_path_to(other)], {
		"suggestion": "Use another name, or turn off unique_name_in_owner of one of the two with update_property.",
	})


## The name that Godot will give the node there: another one when it is taken.
func _name_there(parent: Node, node: Node, wanted: String) -> String:
	var stand_in := Node.new()
	for sibling: Node in parent.get_children(true):
		if sibling != node:
			var one := Node.new()
			one.name = sibling.name
			stand_in.add_child(one)
	var same := Node.new()
	same.name = wanted
	stand_in.add_child(same, true)
	var name := str(same.name)
	stand_in.free()
	return name


## Adds to the open undo action what keeps the paths working, as Godot's Scene
## dock does. Returns the entries that it corrects, with the new path as "to".
func _correct_paths(undo_redo: EditorUndoRedoManager, paths: Array[Dictionary], root: Node, moved: Node, new_parent: Node, new_name: String) -> Array:
	var corrected: Array = []
	var properties := {}  # [object, property] -> its entries
	var shared := {}  # [object, track] -> the entries of all the nodes that use it
	for entry: Dictionary in paths:
		if not _is_part_of_scene(entry["object"], root):
			continue
		entry["to"] = entry["path"] if entry.has("outside") or entry["target"] == null else _path_after(entry, root, moved, new_parent, new_name)
		if entry["set"] == "property":
			properties.get_or_add([entry["object"], entry["what"]], []).append(entry)
		else:
			shared.get_or_add([entry["object"], entry.get("track", 0)], []).append(entry)
	for key: Array in properties:
		var changed: Array = properties[key].filter(func(entry: Dictionary) -> bool: return entry["to"] != entry["path"])
		if changed.is_empty():
			continue
		var renamed := {}
		for entry: Dictionary in changed:
			renamed[entry["path"]] = entry["to"]
		# A copy: a setter may change the list that it has in place.
		var old: Variant = _with_paths(key[0].get(key[1]), {})
		var new: Variant = _with_paths(old, renamed)
		if _paths_in(new).size() != _paths_in(old).size():
			for entry: Dictionary in changed:
				entry["why"] = "Two keys of a dictionary would become the same one."
			continue
		undo_redo.add_do_property(key[0], key[1], new)
		undo_redo.add_undo_property(key[0], key[1], old)
		corrected.append_array(changed)
	var replicated := {}  # [config, new path]
	for key: Array in shared:
		var entry: Dictionary = shared[key][0]
		var path: String = entry["to"]
		if shared[key].any(func(other: Dictionary) -> bool: return other["to"] != path):
			for other: Dictionary in shared[key]:
				other["why"] = "Another node uses the same resource and needs the path as it is. Make the resource unique for this node, then correct it."
			continue
		if path == entry["path"]:
			continue
		if entry["set"] == "filter" and (entry["object"] as AnimationNode).is_path_filtered(NodePath(path)):
			entry["why"] = "The same filter has '%s' already." % path
			continue
		if entry["set"] == "replicated":
			# Godot refuses the same property twice.
			var config: SceneReplicationConfig = entry["object"]
			if config.has_property(NodePath(path)) or replicated.has([config, path]):
				entry["why"] = "The same replication_config has '%s' already." % path
				continue
			replicated[[config, path]] = true
		corrected.append(entry)
		var object: Object = entry["object"]
		match entry["set"]:
			"viewport":
				undo_redo.add_do_property(object, "viewport_path", NodePath(path))
				undo_redo.add_undo_property(object, "viewport_path", NodePath(entry["path"]))
			"filter":
				for step: Array in [["add_do_method", entry["path"], path], ["add_undo_method", path, entry["path"]]]:
					undo_redo.call(step[0], object, "set_filter_path", NodePath(step[1]), false)
					undo_redo.call(step[0], object, "set_filter_path", NodePath(step[2]), true)
			"track":
				undo_redo.add_do_method(object, "track_set_path", entry["track"], NodePath(path))
				undo_redo.add_undo_method(object, "track_set_path", entry["track"], NodePath(entry["path"]))
			"replicated":
				# The path of a replicated property cannot be set: it is taken out
				# and put back in the same place, with what was set for it.
				var config := object as SceneReplicationConfig
				var spawn := config.property_get_spawn(NodePath(entry["path"]))
				var mode := config.property_get_replication_mode(NodePath(entry["path"]))
				for step: Array in [["add_do_method", entry["path"], path], ["add_undo_method", path, entry["path"]]]:
					undo_redo.call(step[0], object, "remove_property", NodePath(step[1]))
					undo_redo.call(step[0], object, "add_property", NodePath(step[2]), entry["track"])
					undo_redo.call(step[0], object, "property_set_spawn", NodePath(step[2]), spawn)
					undo_redo.call(step[0], object, "property_set_replication_mode", NodePath(step[2]), mode)
	return corrected


## A copy of the value with other paths in it: {old: new}.
func _with_paths(value: Variant, changed: Dictionary) -> Variant:
	if value is NodePath:
		return NodePath(changed.get(str(value), str(value)))
	if value is Array:
		var copy: Array = value.duplicate()
		for i: int in copy.size():
			copy[i] = _with_paths(copy[i], changed)
		return copy
	if value is Dictionary:
		var copy: Dictionary = value.duplicate()
		copy.clear()  # keeps its types
		for key: Variant in value:
			copy[_with_paths(key, changed)] = _with_paths(value[key], changed)
		return copy
	return value


## Adds to an answer which paths were corrected, and which do not lead to their
## node any more.
func _name_changed_paths(payload: Dictionary, corrected: Array, paths: Array[Dictionary], root: Node) -> void:
	var lost: Array = []
	var inside := {}  # [object, property] -> the paths in it now
	for entry: Dictionary in paths:
		if entry["target"] == null:
			continue
		# What is there now, not what was meant to be.
		var path := ""
		match entry["set"]:
			"viewport":
				path = str((entry["object"] as ViewportTexture).viewport_path)
			"filter":
				path = entry["path"]
				if entry.has("to") and not (entry["object"] as AnimationNode).is_path_filtered(NodePath(path)):
					path = entry["to"]
			"track":
				path = str((entry["object"] as Animation).track_get_path(entry["track"]))
			"replicated":
				path = str((entry["object"] as SceneReplicationConfig).get_properties()[entry["track"]])
			"property":
				var key := [entry["object"], entry["what"]]
				if not inside.has(key):
					inside[key] = _paths_in(entry["object"].get(entry["what"]))
				path = inside[key][entry["at"]] if entry["at"] < inside[key].size() else ""
		if _follow(entry["start"], path) == entry["target"]:
			continue
		corrected.erase(entry)
		var one := {"node": str(root.get_path_to(entry["holder"])), "where": entry["what"], "path": path, "target_is_now": "(outside)" if entry.has("outside") else str(root.get_path_to(entry["target"]))}
		if not _is_part_of_scene(entry["object"], root):
			one["file"] = (entry["object"] as Resource).resource_path
		elif entry.has("why"):
			one["why"] = entry["why"]
		lost.append(one)
	if not corrected.is_empty():
		payload["paths_corrected"] = corrected.slice(0, 50).map(func(entry: Dictionary) -> Dictionary:
			return {"node": str(root.get_path_to(entry["holder"])), "where": entry["what"], "from": entry["path"], "to": entry["to"]})
		payload["paths_corrected_count"] = corrected.size()
	if not lost.is_empty():
		payload["warning"] = "%d node paths led to a node that has another path now. They were NOT changed and lead nowhere, see lost_paths: those with a 'file' are stored in that file, which other scenes may use; 'why' gives another reason. Correct them, or undo." % lost.size()
		payload["lost_paths"] = lost.slice(0, 50)
	if not corrected.is_empty() or not lost.is_empty():
		payload["note"] = "Paths in scripts ($Name, get_node) were not looked at."


func _delete_node(params: Dictionary) -> Dictionary:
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

	if node == root:
		return error_invalid_params("Cannot delete the root node")
	# A node without an owner is not in the file: deleting it loses nothing.
	if node.owner != null:
		var blocked := _guard_own_node(node, root)
		if not blocked.is_empty():
			return blocked

	var parent := node.get_parent()
	var node_name := str(node.name)
	var index := node.get_index()
	var owned := _owned_by_scene(node, root)
	var paths := _node_paths(root, node)
	var cut := _connections_across(node, root)

	var undo_redo := get_undo_redo()
	undo_redo.create_action("MCP: Delete %s" % node_name)
	undo_redo.add_do_method(parent, "remove_child", node)
	undo_redo.add_undo_method(parent, "add_child", node)
	undo_redo.add_undo_method(parent, "move_child", node, index)
	if node is Control:
		undo_redo.add_undo_property(node, "visible", node.visible)  # a TabContainer hides what is added
	for one in owned:
		undo_redo.add_undo_method(one, "set_owner", one.owner)
	undo_redo.add_undo_reference(node)
	undo_redo.commit_action()

	var payload := {"deleted": node_name}
	var lost := paths.filter(func(entry: Dictionary) -> bool:
		return entry["target"] != null and (_is_inside(entry["start"], node) or _follow(entry["start"], entry["path"]) != entry["target"]))
	var told: PackedStringArray = []
	if not lost.is_empty():
		payload["lost_paths"] = lost.slice(0, MOST_NAMED).map(func(entry: Dictionary) -> Dictionary:
			var one := {"node": str(root.get_path_to(entry["holder"])), "where": entry["what"], "path": entry["path"]}
			if not _is_part_of_scene(entry["object"], root):
				one["file"] = (entry["object"] as Resource).resource_path
			return one)
		payload["lost_paths_count"] = lost.size()
		told.append("%d fields or paths of other nodes led to what was deleted and lead nowhere now (a field that held a node is saved empty), see lost_paths%s." % [lost.size(), _how_many_named(lost)])
	if not cut.is_empty():
		payload["lost_connections"] = cut.slice(0, MOST_NAMED)
		payload["lost_connections_count"] = cut.size()
		told.append("%d signal connections with other nodes are gone, see lost_connections%s." % [cut.size(), _how_many_named(cut)])
	if not told.is_empty():
		payload["warning"] = " ".join(told) + " Set them anew where they are needed, or undo: that brings all of it back."
		payload["note"] = "Paths in scripts ($Name, get_node) were not looked at."
	return success(payload)


## An answer with hundreds of names helps nobody.
const MOST_NAMED := 20


func _how_many_named(all: Array) -> String:
	return "" if all.size() <= MOST_NAMED else " (the first %d; %d more are not listed)" % [MOST_NAMED, all.size() - MOST_NAMED]


## The saved connections between this branch and the rest of the scene, in both
## directions: [{from, signal, to, method}].
func _connections_across(branch: Node, root: Node) -> Array:
	var out: Array = []
	for node: Node in [branch] + branch.find_children("*", "", true, false):
		var all: Array = node.get_incoming_connections()
		for info: Dictionary in node.get_signal_list():
			all.append_array(node.get_signal_connection_list(info["name"]))
		for connection: Dictionary in all:
			if not connection["flags"] & CONNECT_PERSIST:
				continue
			var from := (connection["signal"] as Signal).get_object() as Node
			var to := (connection["callable"] as Callable).get_object() as Node
			if from == null or to == null or not (_is_inside(from, root) and _is_inside(to, root)) or _is_inside(from, branch) == _is_inside(to, branch):
				continue
			out.append({"from": str(root.get_path_to(from)), "signal": str((connection["signal"] as Signal).get_name()), "to": str(root.get_path_to(to)), "method": str((connection["callable"] as Callable).get_method())})
	return out


func _duplicate_node(params: Dictionary) -> Dictionary:
	var result := require_string(params, "node_path")
	if result[1] != null:
		return result[1]
	var node_path: String = result[0]

	var new_name: String = optional_string(params, "name", "")

	var root := get_edited_root()
	if root == null:
		return error_no_scene()

	var node := find_node_by_path(node_path)
	if node == null:
		return error_not_found("Node '%s'" % node_path, "Use get_scene_tree to see available nodes")

	if new_name.is_empty():
		new_name = str(node.name) + "_copy"

	# The edited scene root does have a parent — an editor-internal node — so a
	# copy attached there lands OUTSIDE the scene and is silently discarded on
	# save. Verified: duplicating "." produced "../Main_copy", absent from
	# get_scene_tree. Refuse instead of producing an orphan.
	if node == root:
		return error_invalid_params(
			"Cannot duplicate the scene root '%s'. A copy would be attached outside the scene and lost on save; duplicate a child instead." % node.name
		)
	var parent := node.get_parent()
	if parent == null:
		return error_invalid_params(
			"Node '%s' has no parent to attach the copy to." % node.name
		)
	var blocked := guard_saved_with_scene(parent)
	if not blocked.is_empty():
		return blocked

	# As Godot's Scene dock copies: an instance in the copy knows what its scene says.
	# Without that, all of it is saved as a change made here, and what is changed in
	# that scene later does not reach the copy. ClassDB does not have this flag; its bit
	# moved when Godot 4.6 put another one in its place.
	var from_editor := 32 if ClassDB.class_has_integer_constant("Node", "DUPLICATE_INTERNAL_STATE") else 16
	var dup := node.duplicate(DUPLICATE_SIGNALS | DUPLICATE_GROUPS | DUPLICATE_SCRIPTS | DUPLICATE_USE_INSTANTIATION | from_editor)
	dup.name = new_name
	var copies: Array[Node] = [dup]
	_collect_copies(node, dup, copies)

	var undo_redo := get_undo_redo()
	undo_redo.create_action("MCP: Duplicate %s" % node.name)
	undo_redo.add_do_method(parent, "add_child", dup, true)
	for copy in copies:
		undo_redo.add_do_method(copy, "set_owner", root)
	undo_redo.add_do_reference(dup)
	undo_redo.add_undo_method(parent, "remove_child", dup)
	undo_redo.commit_action()
	_copy_groups_inside(node, dup, root)

	return success({
		"original": str(root.get_path_to(node)),
		"duplicate": str(root.get_path_to(dup)),
		"name": str(dup.name),
	})


## The nodes below a copy that the scene has to own. Not those that come with an
## instance inside the copied branch, and not those that a script made.
func _collect_copies(node: Node, copy: Node, out: Array[Node]) -> void:
	for original in node.find_children("*", "", true, false):
		if original.owner == null or original.owner == node or node.is_ancestor_of(original.owner):
			continue
		var twin := copy.get_node_or_null(node.get_path_to(original))
		if twin != null:
			out.append(twin)


## Godot copies the values of the nodes inside an instance, but not the groups that
## they were given in this scene.
func _copy_groups_inside(node: Node, copy: Node, root: Node) -> void:
	var twins := {}  # path of the original: its copy
	for original in node.find_children("*", "", true, false):
		var twin := copy.get_node_or_null(node.get_path_to(original))
		if twin != null and original.get_groups().any(func(group: StringName) -> bool: return not str(group).begins_with("_") and not twin.is_in_group(group)):
			twins[str(root.get_path_to(original))] = twin
	if twins.is_empty():
		return
	# Which of them are saved, and not only there because a script runs in the editor?
	var packed := PackedScene.new()
	packed.pack(root)
	var state := packed.get_state()
	for i: int in state.get_node_count():
		var twin: Node = twins.get(str(state.get_node_path(i)).trim_prefix("./"))
		if twin != null:
			for group: String in state.get_node_groups(i):
				twin.add_to_group(group, true)


func _move_node(params: Dictionary) -> Dictionary:
	var result := require_string(params, "node_path")
	if result[1] != null:
		return result[1]
	var node_path: String = result[0]

	var result2 := require_string(params, "new_parent_path")
	if result2[1] != null:
		return result2[1]
	var new_parent_path: String = result2[0]

	var root := get_edited_root()
	if root == null:
		return error_no_scene()

	var node := find_node_by_path(node_path)
	if node == null:
		return error_not_found("Node '%s'" % node_path, "Use get_scene_tree to see available nodes")

	if node == root:
		return error_invalid_params("Cannot move the root node")

	var new_parent := find_node_by_path(new_parent_path)
	if new_parent == null:
		return error_not_found("Target parent '%s'" % new_parent_path, "Use get_scene_tree to see available nodes")

	# Check we're not moving a node into its own subtree
	if new_parent == node or node.is_ancestor_of(new_parent):
		return error_invalid_params("Cannot move a node into its own subtree")

	var blocked := guard_saved_with_scene(new_parent)
	if blocked.is_empty() and node.owner != null:
		blocked = _guard_own_node(node, root)
	if not blocked.is_empty():
		return blocked

	var old_parent := node.get_parent()
	var old_name := node.name
	var index := node.get_index()
	var owned := _owned_by_scene(node, root)
	var paths := _node_paths(root)
	var before := values_before(node) if node is Control else {}
	var name_there := _name_there(new_parent, node, str(node.name)) if new_parent != old_parent else str(node.name)
	blocked = _guard_unique_name(node, name_there)
	if not blocked.is_empty():
		return blocked

	var undo_redo := get_undo_redo()
	# root: an animation would otherwise count as belonging to another history.
	undo_redo.create_action("MCP: Move %s" % node.name, UndoRedo.MERGE_DISABLE, root)
	undo_redo.add_do_method(old_parent, "remove_child", node)
	undo_redo.add_do_method(new_parent, "add_child", node, true)
	undo_redo.add_undo_method(new_parent, "remove_child", node)
	undo_redo.add_undo_method(old_parent, "add_child", node)
	undo_redo.add_undo_method(old_parent, "move_child", node, index)
	undo_redo.add_undo_property(node, "name", old_name)
	# A container has put it somewhere else by then, without its rotation and scale, and
	# a TabContainer has hidden it.
	for property: String in LAYOUT + ["rotation", "scale", "visible"]:
		if before.has(property):
			undo_redo.add_undo_property(node, property, before[property]["value"])
	for one in owned:
		undo_redo.add_do_method(one, "set_owner", root)
		undo_redo.add_undo_method(one, "set_owner", one.owner)
	var corrected := _correct_paths(undo_redo, paths, root, node, new_parent, name_there)
	undo_redo.commit_action()

	var payload := {
		"node": str(node.name),
		"old_parent": str(root.get_path_to(old_parent)),
		"new_parent": str(root.get_path_to(new_parent)),
		"new_path": str(root.get_path_to(node)),
	}
	_name_changed_paths(payload, corrected, paths, root)
	return success(payload)


func _update_property(params: Dictionary) -> Dictionary:
	var result := require_string(params, "node_path")
	if result[1] != null:
		return result[1]
	var node_path: String = result[0]

	var result2 := require_string(params, "property")
	if result2[1] != null:
		return result2[1]
	var property: String = result2[0]

	if not params.has("value"):
		return error_invalid_params("Missing required parameter: value")
	var value: Variant = params["value"]

	var root := get_edited_root()
	if root == null:
		return error_no_scene()

	var node := find_node_by_path(node_path)
	if node == null:
		return error_not_found("Node '%s'" % node_path, "Use get_scene_tree to see available nodes")

	var blocked := guard_saved_with_scene(node)
	if not blocked.is_empty():
		return blocked

	if property == "script" and value is String and not (value as String).is_empty():
		# With what attach_script knows: values that both scripts have are kept.
		var path: String = value
		if path.begins_with("uid://") and ResourceUID.has_id(ResourceUID.text_to_id(path)):
			path = ResourceUID.get_id_path(ResourceUID.text_to_id(path))
		return await get_parent().get("_command_handlers")["attach_script"].call({"node_path": node_path, "script_path": path})

	var done := set_value_with_undo(node, property, value, "MCP: Set %s.%s" % [node.name, property])
	if done.has("error") and done["error"] is Dictionary:
		return done["error"]
	var payload := {
		"node": str(root.get_path_to(node)),
		"property": property,
		"old_value": PropertyParser.serialize_value(done["old"]),
		"new_value": PropertyParser.serialize_value(done["value"]),
	}
	if not done["note"].is_empty():
		payload["note"] = done["note"]
	var also := also_changed(done["along"])
	if not also.is_empty():
		payload["also_changed"] = also
	return success(payload)


func _get_node_properties(params: Dictionary) -> Dictionary:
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

	var category: String = optional_string(params, "category", "")
	var props := NodeUtils.get_node_properties_dict(node)

	# Filter by category if specified
	if not category.is_empty():
		var known: PackedStringArray = []
		var members := _inspector_category(node, category, known)
		var filtered: Dictionary = {}
		for key: String in props:
			if key.begins_with(category) or key in members:
				filtered[key] = props[key]
		if filtered.is_empty() and not _plain(category) in Array(known).map(_plain):
			return error_invalid_params("'%s' has no category '%s', and no property begins with that. Categories: %s" % [node_path, category, ", ".join(known)])
		props = filtered

	return success({
		"node_path": str(root.get_path_to(node)),
		"type": node.get_class(),
		"properties": props,
	})


func _plain(text: String) -> String:
	return text.to_lower().replace(" ", "").replace("_", "")


## The properties under this heading of the Inspector: a class (Node2D), a group
## (Transform) or a group in it. `known` gets all the headings.
func _inspector_category(node: Node, category: String, known: PackedStringArray) -> PackedStringArray:
	var out: PackedStringArray = []
	var headings := {"category": "", "group": "", "subgroup": ""}
	var prefix := {"group": "", "subgroup": ""}
	for info: Dictionary in node.get_property_list():
		var level := ""
		if info["usage"] & PROPERTY_USAGE_CATEGORY:
			level = "category"
			headings["group"] = ""
		elif info["usage"] & PROPERTY_USAGE_GROUP:
			level = "group"
		elif info["usage"] & PROPERTY_USAGE_SUBGROUP:
			level = "subgroup"
		var name: String = info["name"]
		if not level.is_empty():
			headings[level] = name
			if level != "subgroup":
				headings["subgroup"] = ""
			if level != "category":
				prefix[level] = str(info["hint_string"]).get_slice(",", 0)
			if not name.is_empty() and not name in known:
				known.append(name)
			continue
		# A group with a prefix ends where the names begin with something else.
		for one: String in prefix:
			if not prefix[one].is_empty() and not name.begins_with(prefix[one]) and not prefix[one].begins_with(name):
				headings[one] = ""
		if headings.values().any(func(heading: String) -> bool: return _plain(heading) == _plain(category)):
			out.append(name)
	return out


func _get_editor_selection(params: Dictionary) -> Dictionary:
	var root := get_edited_root()
	if root == null:
		return error_no_scene()

	var selection := EditorInterface.get_selection()
	var include_top_only: bool = optional_bool(params, "top_only", false)
	var selected_nodes: Array = selection.get_selected_nodes()
	if include_top_only:
		# EditorSelection.get_top_selected_nodes() exists only from Godot 4.5 on.
		var all := selected_nodes
		selected_nodes = all.filter(func(node: Node) -> bool:
			return not all.any(func(other: Node) -> bool: return other.is_ancestor_of(node)))

	return success({
		"nodes": _serialize_selection_nodes(root, selected_nodes),
		"count": selected_nodes.size(),
		"top_only": include_top_only,
	})


func _select_nodes(params: Dictionary) -> Dictionary:
	var root := get_edited_root()
	if root == null:
		return error_no_scene()

	var node_paths_result := _get_selection_node_paths(params)
	if node_paths_result[1] != null:
		return node_paths_result[1]
	var node_paths: Array = node_paths_result[0]

	var mode: String = optional_string(params, "mode", "replace")
	if mode != "replace" and mode != "add" and mode != "remove":
		return error_invalid_params("mode must be one of: replace, add, remove")

	var inspect: bool = optional_bool(params, "inspect", true)
	var focus: bool = optional_bool(params, "focus", inspect)
	var inspector_only: bool = optional_bool(params, "inspector_only", false)
	var for_property: String = optional_string(params, "for_property", "")
	if not for_property.is_empty() and (node_paths.size() != 1 or mode == "remove" or not inspect):
		return error_invalid_params("for_property needs one node that is shown in the Inspector (inspect is true and mode is not remove). The selection was not changed.")

	var resolved_nodes: Array[Node] = []
	for node_path_variant: Variant in node_paths:
		var node_path := str(node_path_variant)
		if node_path.is_empty():
			return error_invalid_params("node_paths cannot contain empty values")
		var node := find_node_by_path(node_path)
		if node == null:
			return error_not_found("Node '%s'" % node_path, "Use get_scene_tree to see available nodes")
		if not for_property.is_empty() and not node.get_property_list().any(func(info: Dictionary) -> bool: return info["name"] == for_property):
			return error_invalid_params("'%s' (%s) has no property '%s'. The selection was not changed." % [node_path, node.get_class(), for_property])
		resolved_nodes.append(node)

	var selection := EditorInterface.get_selection()
	if not for_property.is_empty() and mode == "add" and selection.get_selected_nodes().any(func(node: Node) -> bool: return node != resolved_nodes[0]):
		return error_invalid_params("for_property needs one node, and others are selected already. Use mode 'replace'. The selection was not changed.")
	if mode == "replace":
		selection.clear()

	for node: Node in resolved_nodes:
		if mode == "remove":
			selection.remove_node(node)
		else:
			selection.add_node(node)

	# edit_node() and inspect_object() both reset EditorSelection to a single
	# node, which would collapse a multi-node selection down to the last node.
	# Only focus/inspect when exactly one node is selected now.
	if mode != "remove" and resolved_nodes.size() == 1 and selection.get_selected_nodes().size() == 1:
		var edited_node: Node = resolved_nodes[0]
		if focus:
			EditorInterface.edit_node(edited_node)
		if inspect:
			EditorInterface.inspect_object(edited_node, for_property, inspector_only)

	var selected_nodes: Array = selection.get_selected_nodes()
	return success({
		"mode": mode,
		"selected": _serialize_selection_nodes(root, selected_nodes),
		"count": selected_nodes.size(),
	})


func _clear_editor_selection(_params: Dictionary) -> Dictionary:
	var root := get_edited_root()
	if root == null:
		return error_no_scene()

	var selection := EditorInterface.get_selection()
	var before_count := selection.get_selected_nodes().size()
	selection.clear()

	return success({
		"cleared": before_count,
		"selected": [],
		"count": 0,
	})


func _get_selection_node_paths(params: Dictionary) -> Array:
	var one := optional_string(params, "node_path")
	if params.has("node_paths"):
		if not params["node_paths"] is Array:
			return [[], error_invalid_params("node_paths must be an array of node paths")]
		var several: Array = params["node_paths"]
		# Some clients fill in every parameter, with an empty list too.
		if one.is_empty() or several == [one]:
			return [several, null]
		if not several.is_empty():
			return [[], error_invalid_params("Pass node_path or node_paths, not both. The selection was not changed.")]

	var result := require_string(params, "node_path")
	if result[1] != null:
		return [[], result[1]]
	return [[result[0]], null]


func _serialize_selection_nodes(root: Node, nodes: Array) -> Array:
	var serialized: Array = []
	for node: Node in nodes:
		if node == null:
			continue
		if node != root and not root.is_ancestor_of(node):
			continue
		serialized.append({
			"name": node.name,
			"path": str(root.get_path_to(node)) if node != root else ".",
			"type": node.get_class(),
		})
	return serialized


func _add_resource(params: Dictionary) -> Dictionary:
	var result := require_string(params, "node_path")
	if result[1] != null:
		return result[1]
	var node_path: String = result[0]

	var result2 := require_string(params, "property")
	if result2[1] != null:
		return result2[1]
	var property: String = result2[0]

	var result3 := require_string(params, "resource_type")
	if result3[1] != null:
		return result3[1]
	var resource_type: String = result3[0]

	var root := get_edited_root()
	if root == null:
		return error_no_scene()

	var node := find_node_by_path(node_path)
	if node == null:
		return error_not_found("Node '%s'" % node_path, "Use get_scene_tree to see available nodes")

	var blocked := guard_saved_with_scene(node)
	if not blocked.is_empty():
		return blocked

	if not ClassDB.class_exists(resource_type):
		return error_invalid_params("Unknown resource type: %s" % resource_type)

	if not ClassDB.is_parent_class(resource_type, "Resource"):
		return error_invalid_params("'%s' is not a Resource type" % resource_type)

	if not ClassDB.can_instantiate(resource_type):
		return error_invalid_params("'%s' is abstract and cannot be instantiated" % resource_type)
	var resource: Resource = ClassDB.instantiate(resource_type)
	if resource == null:
		return error_internal("Failed to create resource: %s" % resource_type)

	# Apply resource properties if provided
	var resource_props: Dictionary = params.get("resource_properties", {})
	var set_all := PropertyParser.assign_all(resource, resource_props)
	if not set_all["ok"]:
		return error_invalid_params("Nothing was changed. " + set_all["error"])

	var done := set_value_with_undo(node, property, resource, "MCP: Add %s to %s" % [resource_type, node.name])
	if done.has("error") and done["error"] is Dictionary:
		return done["error"]

	var payload := {
		"node_path": str(root.get_path_to(node)),
		"property": property,
		"resource_type": resource_type,
	}
	if not set_all["notes"].is_empty():
		payload["notes"] = set_all["notes"]
	return success(payload)


func _set_anchor_preset(params: Dictionary) -> Dictionary:
	var result := require_string(params, "node_path")
	if result[1] != null:
		return result[1]
	var node_path: String = result[0]

	var result2 := require_string(params, "preset")
	if result2[1] != null:
		return result2[1]
	var preset_name: String = result2[0]

	var root := get_edited_root()
	if root == null:
		return error_no_scene()

	var node := find_node_by_path(node_path)
	if node == null:
		return error_not_found("Node '%s'" % node_path, "Use get_scene_tree to see available nodes")

	if not node is Control:
		return error_invalid_params("Node '%s' is not a Control (is %s)" % [node_path, node.get_class()])
	var blocked := guard_saved_with_scene(node)
	if not blocked.is_empty():
		return blocked

	var control: Control = node
	var presets := {
		"top_left": Control.PRESET_TOP_LEFT,
		"top_right": Control.PRESET_TOP_RIGHT,
		"bottom_left": Control.PRESET_BOTTOM_LEFT,
		"bottom_right": Control.PRESET_BOTTOM_RIGHT,
		"center_left": Control.PRESET_CENTER_LEFT,
		"center_top": Control.PRESET_CENTER_TOP,
		"center_right": Control.PRESET_CENTER_RIGHT,
		"center_bottom": Control.PRESET_CENTER_BOTTOM,
		"center": Control.PRESET_CENTER,
		"left_wide": Control.PRESET_LEFT_WIDE,
		"top_wide": Control.PRESET_TOP_WIDE,
		"right_wide": Control.PRESET_RIGHT_WIDE,
		"bottom_wide": Control.PRESET_BOTTOM_WIDE,
		"vcenter_wide": Control.PRESET_VCENTER_WIDE,
		"hcenter_wide": Control.PRESET_HCENTER_WIDE,
		"full_rect": Control.PRESET_FULL_RECT,
	}

	if not presets.has(preset_name):
		return error_invalid_params("Unknown preset: '%s'. Available: %s" % [preset_name, presets.keys()])

	if control.get_parent() is Container and not control.top_level:
		return success({
			"node_path": str(root.get_path_to(control)),
			"preset": preset_name,
			"applied": false,
			"warning": "Nothing was changed: '%s' is a %s, a container that places its children itself, so anchors have no effect there. Use the size flags (setup_control) or the container's own properties." % [root.get_path_to(control.get_parent()), control.get_parent().get_class()],
		})

	var keep_offsets: bool = optional_bool(params, "keep_offsets", false)

	# On the node itself, not on a copy: outside the scene a text has no size on Godot 4.8.
	var old_size := control.size
	var before := values_before(control)
	if keep_offsets:
		control.set_anchors_and_offsets_preset(presets[preset_name], Control.PRESET_MODE_KEEP_SIZE)
	else:
		place_by_preset(control, presets[preset_name])
	var changes: Array = []
	for group: String in ["anchor_", "offset_"]:
		for side: String in ["left", "top", "right", "bottom"]:
			changes.append({"target": control, "property": group + side, "old": before[group + side]["value"], "value": control.get(group + side)})
	changes[0]["along"] = changed_along(control, before, "anchor_left")
	var new_size := control.size
	record_values_with_undo(changes, "MCP: Set anchor preset on %s" % node.name)

	var payload := {"node_path": str(root.get_path_to(control)), "preset": preset_name}
	if not new_size.is_equal_approx(old_size):
		payload["size_changed"] = {"old": ValueParser.serialize_value(old_size), "new": ValueParser.serialize_value(new_size)}
	return success(payload)


func _rename_node(params: Dictionary) -> Dictionary:
	var result := require_string(params, "node_path")
	if result[1] != null:
		return result[1]
	var node_path: String = result[0]

	var result2 := require_string(params, "new_name")
	if result2[1] != null:
		return result2[1]
	var new_name: String = result2[0]

	var root := get_edited_root()
	if root == null:
		return error_no_scene()

	var node := find_node_by_path(node_path)
	if node == null:
		return error_not_found("Node '%s'" % node_path, "Use get_scene_tree to see available nodes")

	var blocked := _guard_own_node(node, root)
	if not blocked.is_empty():
		return blocked

	var old_name: String = node.name
	var paths := _node_paths(root)
	new_name = new_name.validate_node_name() if node == root else _name_there(node.get_parent(), node, new_name)
	blocked = _guard_unique_name(node, new_name)
	if not blocked.is_empty():
		return blocked
	var undo_redo := get_undo_redo()
	undo_redo.create_action("MCP: Rename %s to %s" % [old_name, new_name], UndoRedo.MERGE_DISABLE, root)
	undo_redo.add_do_property(node, "name", new_name)
	undo_redo.add_undo_property(node, "name", old_name)
	var corrected := _correct_paths(undo_redo, paths, root, node, node.get_parent(), new_name)
	undo_redo.commit_action()

	var payload := {"old_name": old_name, "new_name": str(node.name), "node_path": str(root.get_path_to(node))}
	_name_changed_paths(payload, corrected, paths, root)
	return success(payload)


func _connect_signal(params: Dictionary) -> Dictionary:
	var result := require_string(params, "source_path")
	if result[1] != null:
		return result[1]
	var source_path: String = result[0]

	var result2 := require_string(params, "signal_name")
	if result2[1] != null:
		return result2[1]
	var signal_name: String = result2[0]

	var result3 := require_string(params, "target_path")
	if result3[1] != null:
		return result3[1]
	var target_path: String = result3[0]

	var result4 := require_string(params, "method_name")
	if result4[1] != null:
		return result4[1]
	var method_name: String = result4[0]

	var root := get_edited_root()
	if root == null:
		return error_no_scene()

	var source := find_node_by_path(source_path)
	if source == null:
		return error_not_found("Source node '%s'" % source_path)

	var target := find_node_by_path(target_path)
	if target == null:
		return error_not_found("Target node '%s'" % target_path)

	# The connection is saved with the node that sends.
	var blocked := guard_saved_with_scene(source)
	if not blocked.is_empty():
		return blocked

	if not source.has_signal(signal_name):
		return error_invalid_params("Signal '%s' not found on %s" % [signal_name, source.get_class()])

	# CONNECT_PERSIST is required for PackedScene.pack() to serialize the
	# connection into the .tscn — without it the connection is editor-memory only.
	var flags: int = Object.CONNECT_PERSIST
	if optional_bool(params, "deferred", false):
		flags |= Object.CONNECT_DEFERRED
	if optional_bool(params, "one_shot", false):
		flags |= Object.CONNECT_ONE_SHOT

	var callable := Callable(target, method_name)
	var undo_redo := get_undo_redo()
	if source.is_connected(signal_name, callable):
		var old_flags: int = Object.CONNECT_PERSIST
		for connection: Dictionary in source.get_signal_connection_list(signal_name):
			var one: Callable = connection["callable"]
			if one.get_object() == target and one.get_method() == method_name:
				callable = one
				old_flags = connection["flags"]
		# Only what the caller asks for is changed; and a connection that some
		# script made, which would not be saved, becomes one that is.
		for option: Array in [["deferred", Object.CONNECT_DEFERRED], ["one_shot", Object.CONNECT_ONE_SHOT]]:
			if not params.get(option[0]) is bool:
				flags = flags & ~int(option[1]) | old_flags & int(option[1])
		flags |= old_flags & ~(Object.CONNECT_DEFERRED | Object.CONNECT_ONE_SHOT)
		var again := {"already_connected": true, "signal": signal_name, "flags": flags}
		if flags != old_flags:
			blocked = _guard_own_connection(source, signal_name, target, method_name)
			if not blocked.is_empty():
				return blocked
		if flags != old_flags and old_flags & Object.CONNECT_REFERENCE_COUNTED:
			return error_conflict("'%s' is connected to '%s' with CONNECT_REFERENCE_COUNTED, so its flags cannot be changed from here. Nothing was changed." % [signal_name, method_name], {"flags": old_flags})
		if flags != old_flags:
			undo_redo.create_action("MCP: Change signal connection")
			undo_redo.add_do_method(source, "disconnect", signal_name, callable)
			undo_redo.add_do_method(source, "connect", signal_name, callable, flags)
			undo_redo.add_undo_method(source, "disconnect", signal_name, callable)
			undo_redo.add_undo_method(source, "connect", signal_name, callable, old_flags)
			undo_redo.commit_action()
			again["flags_changed"] = true
			again["old_flags"] = old_flags
		return success(again)

	undo_redo.create_action("MCP: Connect signal")
	undo_redo.add_do_method(source, "connect", signal_name, callable, flags)
	undo_redo.add_undo_method(source, "disconnect", signal_name, callable)
	undo_redo.commit_action()

	var payload := {
		"source": str(root.get_path_to(source)),
		"signal": signal_name,
		"target": str(root.get_path_to(target)),
		"method": method_name,
		"connected": true,
		"flags": flags,
		"persistent": true,
	}
	if not _has_method(target, method_name):
		payload["warning"] = "'%s' has no method '%s' yet. The signal calls nothing, and the game reports an error, until its script has one." % [payload["target"], method_name]
	return success(payload)


## Of the class or the script; a script in the editor is often a placeholder that
## does not know its methods, so the script itself is asked.
func _has_method(target: Node, method_name: String) -> bool:
	if target.has_method(method_name):
		return true
	var script: Script = target.get_script()
	while script != null:
		for info in script.get_script_method_list():
			if info["name"] == method_name:
				return true
		script = script.get_base_script()
	return false


## Refuses to change or remove a connection that an instanced or inherited scene
## brings along: the open scene cannot save that, it would be back as it was.
func _guard_own_connection(source: Node, signal_name: String, target: Node, method_name: String) -> Dictionary:
	var root := get_edited_root()
	var around := source
	while around != null:
		var packed: PackedScene = null
		if ResourceLoader.exists(around.scene_file_path):
			packed = load(around.scene_file_path) as PackedScene
			if around == root and packed != null:  # what the open scene itself has does not count
				packed = packed.get_state().get_node_instance(0) if packed.get_state().get_node_count() > 0 else null
		while packed != null:
			var state := packed.get_state()
			for i: int in state.get_connection_count():
				if state.get_connection_signal(i) == signal_name and state.get_connection_method(i) == method_name \
						and around.get_node_or_null(state.get_connection_source(i)) == source and around.get_node_or_null(state.get_connection_target(i)) == target:
					return error_conflict("The connection of '%s' to '%s' comes from the scene '%s'. A change here would be lost when this scene is saved. Nothing was changed." % [signal_name, method_name, packed.resource_path], {
						"suggestion": "Open '%s' and change it there." % packed.resource_path,
					})
			packed = state.get_node_instance(0) if state.get_node_count() > 0 else null
		around = around.owner if around != root else null
	# A new inherited scene has no file yet. Godot marks these connections, with a
	# bit that moved when Godot 4.5 put another one in its place.
	var inherited := 32 if ClassDB.class_has_integer_constant("Object", "CONNECT_APPEND_SOURCE_OBJECT") else 16
	for connection: Dictionary in source.get_signal_connection_list(signal_name):
		var callable: Callable = connection["callable"]
		if callable.get_object() == target and callable.get_method() == method_name and int(connection["flags"]) & inherited:
			return error_conflict("The connection of '%s' to '%s' comes from another scene that this one uses or inherits. A change here would be lost when this scene is saved. Nothing was changed." % [signal_name, method_name])
	return {}


func _disconnect_signal(params: Dictionary) -> Dictionary:
	var result := require_string(params, "source_path")
	if result[1] != null:
		return result[1]
	var source_path: String = result[0]

	var result2 := require_string(params, "signal_name")
	if result2[1] != null:
		return result2[1]
	var signal_name: String = result2[0]

	var result3 := require_string(params, "target_path")
	if result3[1] != null:
		return result3[1]
	var target_path: String = result3[0]

	var result4 := require_string(params, "method_name")
	if result4[1] != null:
		return result4[1]
	var method_name: String = result4[0]

	var root := get_edited_root()
	if root == null:
		return error_no_scene()

	var source := find_node_by_path(source_path)
	if source == null:
		return error_not_found("Source node '%s'" % source_path)

	var target := find_node_by_path(target_path)
	if target == null:
		return error_not_found("Target node '%s'" % target_path)

	if not source.has_signal(signal_name):
		return error_invalid_params("Signal '%s' not found on %s" % [signal_name, source.get_class()])
	if not source.is_connected(signal_name, Callable(target, method_name)):
		return success({"was_connected": false})
	var blocked := guard_saved_with_scene(source)
	if blocked.is_empty():
		blocked = _guard_own_connection(source, signal_name, target, method_name)
	if not blocked.is_empty():
		return blocked

	# As it was made: undo has to give back its flags (without CONNECT_PERSIST it
	# would not be saved) and the arguments bound to it.
	var callable := Callable(target, method_name)
	var flags: int = Object.CONNECT_PERSIST
	for connection: Dictionary in source.get_signal_connection_list(signal_name):
		var one: Callable = connection["callable"]
		if one.get_object() == target and one.get_method() == method_name:
			callable = one
			flags = connection["flags"]
	var undo_redo := get_undo_redo()
	undo_redo.create_action("MCP: Disconnect signal")
	undo_redo.add_do_method(source, "disconnect", signal_name, callable)
	undo_redo.add_undo_method(source, "connect", signal_name, callable, flags)
	undo_redo.commit_action()

	return success({
		"source": str(root.get_path_to(source)),
		"signal": signal_name,
		"target": str(root.get_path_to(target)),
		"method": method_name,
		"disconnected": true,
	})


func _get_node_groups(params: Dictionary) -> Dictionary:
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

	var groups: Array = []
	for group: StringName in node.get_groups():
		var g := str(group)
		# Filter out internal groups (start with _)
		if not g.begins_with("_"):
			groups.append(g)

	return success({
		"node_path": str(root.get_path_to(node)),
		"groups": groups,
		"count": groups.size(),
	})


func _set_node_groups(params: Dictionary) -> Dictionary:
	var result := require_string(params, "node_path")
	if result[1] != null:
		return result[1]
	var node_path: String = result[0]

	if not params.has("groups") or not params["groups"] is Array:
		return error_invalid_params("'groups' array is required")
	var desired_groups: Array = []
	for group: Variant in params["groups"]:
		if not (group is String or group is StringName) or str(group).strip_edges().is_empty():
			return error_invalid_params("Nothing was changed. A group needs a name that is not empty; got %s" % JSON.stringify(group))
		if not str(group) in desired_groups:
			desired_groups.append(str(group))

	var root := get_edited_root()
	if root == null:
		return error_no_scene()

	var node := find_node_by_path(node_path)
	if node == null:
		return error_not_found("Node '%s'" % node_path, "Use get_scene_tree to see available nodes")

	var blocked := guard_saved_with_scene(node)
	if not blocked.is_empty():
		return blocked

	# Get current non-internal groups
	var current_groups: Array = []
	for group: StringName in node.get_groups():
		var g := str(group)
		if not g.begins_with("_"):
			current_groups.append(g)

	var added: Array = []
	var removed: Array = []

	for group: String in current_groups:
		if group not in desired_groups:
			removed.append(group)

	for group in desired_groups:
		var g: String = str(group)
		if g not in current_groups:
			added.append(g)

	var from_scenes := {} if removed.is_empty() else _groups_from_scenes(node, root)
	for group: String in removed:
		if from_scenes.has(group):
			return error_conflict("The group '%s' of '%s' comes from the scene '%s'. It cannot be removed here: it would be back when this scene is opened. Nothing was changed." % [group, root.get_path_to(node), from_scenes[group]], {
				"suggestion": "Keep '%s' in groups, or open '%s' and remove it there." % [group, from_scenes[group]],
			})

	if not added.is_empty() or not removed.is_empty():
		var undo_redo := get_undo_redo()
		undo_redo.create_action("MCP: Set node groups")
		for group: String in removed:
			undo_redo.add_do_method(node, "remove_from_group", group)
			undo_redo.add_undo_method(node, "add_to_group", group, true)
		for group: String in added:
			undo_redo.add_do_method(node, "add_to_group", group, true)
			undo_redo.add_undo_method(node, "remove_from_group", group)
		undo_redo.commit_action()

	var groups_now := node.get_groups().map(func(group: StringName) -> String: return str(group))
	return success({
		"node_path": str(root.get_path_to(node)),
		"groups": groups_now.filter(func(group: String) -> bool: return not group.begins_with("_") or group in desired_groups),
		"added": added,
		"removed": removed,
	})


## The groups that a node has from other scenes: from the one that it is an instance
## or a part of, and from all that this one or the open scene inherits. {group: scene}
func _groups_from_scenes(node: Node, root: Node) -> Dictionary:
	var out := {}
	var around := node
	while around != null:
		var packed: PackedScene = null
		if ResourceLoader.exists(around.scene_file_path):
			packed = load(around.scene_file_path) as PackedScene
		elif around == root:
			packed = PackedScene.new()  # a new scene has no file yet, but it can inherit
			packed.pack(root)
		if around == root and packed != null:  # what the open scene itself has does not count
			packed = packed.get_state().get_node_instance(0) if packed.get_state().get_node_count() > 0 else null
		var path := str(around.get_path_to(node))
		while packed != null:
			var state := packed.get_state()
			for i: int in state.get_node_count():
				if str(state.get_node_path(i)).trim_prefix("./") == path:
					for group: String in state.get_node_groups(i):
						out[group] = packed.resource_path
			packed = state.get_node_instance(0) if state.get_node_count() > 0 else null
		around = around.owner if around != root else null
	return out


func _find_nodes_in_group(params: Dictionary) -> Dictionary:
	var result := require_string(params, "group")
	if result[1] != null:
		return result[1]
	var group_name: String = result[0]

	var root := get_edited_root()
	if root == null:
		return error_no_scene()

	var matches: Array = []
	_find_in_group_recursive(root, root, group_name, matches)

	return success({
		"group": group_name,
		"nodes": matches,
		"count": matches.size(),
	})


func _find_in_group_recursive(node: Node, root: Node, group_name: String, matches: Array) -> void:
	if node.is_in_group(group_name):
		matches.append({
			"name": node.name,
			"path": str(root.get_path_to(node)),
			"type": node.get_class(),
		})
	for child in node.get_children():
		_find_in_group_recursive(child, root, group_name, matches)
