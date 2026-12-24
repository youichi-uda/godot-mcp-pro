@tool
extends "res://addons/godot_mcp/commands/base_command.gd"


func get_commands() -> Dictionary:
	return {
		"find_unused_resources": _find_unused_resources,
		"analyze_signal_flow": _analyze_signal_flow,
		"analyze_scene_complexity": _analyze_scene_complexity,
		"find_script_references": _find_script_references,
		"detect_circular_dependencies": _detect_circular_dependencies,
		"get_project_statistics": _get_project_statistics,
	}


# =============================================================================
# find_unused_resources
# =============================================================================

## Scan project for resources not referenced by any .tscn, .gd, or .tres file.
func _find_unused_resources(params: Dictionary) -> Dictionary:
	var path: String = folder_param(params)
	var include_addons: bool = optional_bool(params, "include_addons", false)

	var blocked := guard_folder(path)
	if not blocked.is_empty():
		return blocked

	# Step 1: Collect all resource files
	var resource_extensions: Array = ["tres", "tscn", "png", "jpg", "jpeg", "svg",
		"wav", "ogg", "mp3", "ttf", "otf", "gdshader", "material",
		"theme", "stylebox", "font", "anim"]
	var all_resources: Array = []
	_collect_files_by_ext(path, resource_extensions, all_resources, include_addons)

	# Step 2: Everything that can name a resource, in the whole project and the
	# add-ons: what another folder uses is in use.
	var ref_files := _files_that_name_others("res://", true)
	ref_files = ref_files.filter(func(file: String) -> bool: return not file.begins_with("res://addons/godot_mcp/"))

	# Step 3: Build a set of all referenced paths
	var referenced: Dictionary = {}  # path -> true
	for ref_file: String in ref_files:
		for used: String in _files_named_in(ref_file):
			referenced[used] = true
	# Godot takes the pictures out of a 3D file and puts them beside it. Only what it
	# made of the file names them.
	var models: Array = []
	_collect_files_by_ext("res://", ["glb", "gltf", "blend", "fbx", "dae"], models, true)
	for model: String in models:
		for dependency in ResourceLoader.get_dependencies(model):
			referenced[KeptReferences.target_of(dependency)] = true

	# Step 3b: Seed references held by the engine via ProjectSettings
	# (main scene, audio bus layout, icon, autoloads…) — these may be default
	# values that never appear as literals in project.godot
	for setting in ProjectSettings.get_property_list():
		var setting_name: String = setting["name"]
		var value: Variant = ProjectSettings.get_setting(setting_name) if ProjectSettings.has_setting(setting_name) else null
		if value is String:
			var s: String = value
			s = s.trim_prefix("*")  # autoload paths are prefixed with '*'
			if s.begins_with("res://"):
				referenced[s] = true
			elif s.begins_with("uid://"):
				var uid := ResourceUID.text_to_id(s)
				if uid != ResourceUID.INVALID_ID and ResourceUID.has_id(uid):
					referenced[ResourceUID.get_id_path(uid)] = true

	# Step 4: Find unreferenced resources
	var unused: Array = []
	for res_path in all_resources:
		var p: String = res_path
		if not referenced.has(p):
			unused.append(p)

	return success({
		"unused_resources": unused,
		"unused_count": unused.size(),
		"total_resources_scanned": all_resources.size(),
		"total_files_checked": ref_files.size(),
		"note": "Not found: paths that a script puts together at run time, and files that are read some other way. Check a file before you delete it.",
	})


const _MEDIA := ["png", "jpg", "jpeg", "svg", "wav", "ogg", "mp3", "ttf", "otf"]
const _PATH_ENDS := ["\"", "'", " ", "\n", "\r", ")", "]", "}", "[", "<", ",", ";", ":"]
## Files that are looked into whatever their size.
const _KNOWN_TEXT := ["tres", "tscn", "material", "theme", "stylebox", "font", "anim", "res", "scn", "gd", "cs", "gdshader",
	"gdshaderinc", "cfg", "godot", "json", "csv", "txt", "ini", "xml", "yaml", "yml", "toml", "gltf", "fnt", "tmx", "import"]
const _NO_TEXT := ["uid", "translation", "bin", "glb", "blend", "fbx", "webp", "bmp", "tga", "exr", "hdr", "ktx", "dds", "woff", "woff2",
	"mp4", "ogv", "webm", "zip", "pck", "dll", "so", "dylib", "exe", "wasm", "psd", "kra", "aseprite", "ase"]
const _OTHER_TEXT_BYTES := 1024 * 1024


## Every file that can name another one. Add-ons have formats of their own, such as
## dialogues and maps, so a small file of any other kind counts when it is text.
func _files_that_name_others(path: String, include_addons: bool) -> Array:
	var out: Array = []
	var dirs: Array = [path]
	while not dirs.is_empty():
		var folder: String = dirs.pop_back()
		var dir := DirAccess.open(folder)
		if dir == null:
			continue
		for one in dir.get_directories():
			if not one.begins_with(".") and (include_addons or one != "addons"):
				dirs.append(folder.path_join(one))
		for one in dir.get_files():
			var ext := one.get_extension().to_lower()
			if one.begins_with(".") or ext in _MEDIA or ext in _NO_TEXT:
				continue
			var file := folder.path_join(one)
			if ext in _KNOWN_TEXT or _is_small_text(file):
				out.append(file)
	out.sort()
	return out


func _is_small_text(path: String) -> bool:
	var file := FileAccess.open(path, FileAccess.READ)
	return file != null and file.get_length() > 0 and file.get_length() <= _OTHER_TEXT_BYTES and not file.get_buffer(1024).has(0)


var _loads := RegEx.create_from_string(LOAD_IN_CODE)
var _csharp_loads := RegEx.create_from_string(LOAD_IN_CSHARP)
var _quoted_file := RegEx.create_from_string("(?|\"([^\":\\n]+\\.\\w+)\"|'([^':\\n]+\\.\\w+)')")
var _map_line := RegEx.create_from_string("(?m)^\\s*(?:map_\\w+|bump|disp|decal|refl|norm)\\s+(?:-(?:[ost](?:\\s+-?[\\d.]+){1,3}|mm\\s+\\S+\\s+\\S+|\\w+\\s+\\S+)\\s+)*(\\S.*?)\\s*$")


## {path: {lines}} of the files that a file names, by path, UID, or the way from
## its own folder. Line 0: a binary file.
func _files_named_in(ref_file: String) -> Dictionary:
	var out := {}
	if _is_binary_resource(ref_file):
		for dependency in ResourceLoader.get_dependencies(ref_file):
			for part in dependency.split("::"):
				_add_reference(part, ref_file, out, 0)
		return out
	var ext := ref_file.get_extension().to_lower()
	var content := _read_file_text(ref_file)
	var skipped := 0
	if ext == "import":
		# Above it stand the file itself and what Godot has made of it.
		skipped = content.find("[params]")
		if skipped < 0:
			return out
	var lines := {"at": 0, "line": 1}  # the matches of one search come in order
	var line_of := func(at: int) -> int:
		if at < lines["at"]:
			lines["at"] = 0
			lines["line"] = 1
		if at > lines["at"]:
			lines["line"] += content.count("\n", lines["at"], at)
			lines["at"] = at
		return lines["line"]
	for prefix: String in ["res://", "uid://"]:
		var found := content.find(prefix, skipped)
		while found != -1:
			# In quotes the path ends with the quote; a space or a bracket may be
			# part of the name. Without quotes it ends there.
			var before := content[found - 1] if found > 0 else ""
			if before == "*" and found > 1:
				before = content[found - 2]  # autoloads
			var line: int = line_of.call(found)
			var end := found + prefix.length()
			if before == "\"" or before == "'":
				while end < content.length() and content[end] != before and content[end] != "\n":
					end += 2 if content[end] == "\\" else 1
				var whole := content.substr(found, end - found).c_unescape()
				_add_reference(whole, ref_file, out, line)
				if whole.rfind(":") > 5:  # "res://logo_ja.png:ja", "res://a.tscn::1"
					_add_reference(whole.left(whole.find(":", 6)), ref_file, out, line)
			end = found + prefix.length()
			while end < content.length() and not content[end] in _PATH_ENDS:
				end += 1
			_add_reference(content.substr(found, end - found), ref_file, out, line)
			found = content.find(prefix, found + prefix.length())
	var folder := ref_file.get_base_dir()
	if ext in ["gd", "cs", "gdshader", "gdshaderinc"]:
		var from_root := {}  # load("near.png") means the one in res://
		var code := code_without_comments(content, "#" if ext == "gd" else "//")
		for hit: RegExMatch in (_csharp_loads if ext == "cs" else _loads).search_all(code):
			from_root[hit.get_start(1)] = true
			_add_reference("res://".path_join(path_in_code(code, hit, ext == "cs")).simplify_path(), ref_file, out, line_of.call(hit.get_start(1)))
		# preload("near.png") means the file beside the script
		for hit: RegExMatch in _quoted_file.search_all(code) if ext != "cs" else []:
			if not from_root.has(hit.get_start(1)):
				_add_reference(folder.path_join(hit.get_string(1)).simplify_path(), ref_file, out, line_of.call(hit.get_start(1)))
	elif not ext in ["tscn", "tres", "godot", "import"]:
		# A model or a map names its pictures from its own folder.
		for hit: RegExMatch in (_map_line if ext == "mtl" else _quoted_file).search_all(content):
			for written: String in [hit.get_string(1), hit.get_string(1).uri_decode()]:
				_add_reference(folder.path_join(written.replace("\\", "/")).simplify_path(), ref_file, out, line_of.call(hit.get_start(1)))
	return out


func _add_reference(written: String, from: String, referenced: Dictionary, line: int) -> void:
	var path := written
	if written.begins_with("uid://"):
		# .tres/.tscn headers carry the file's OWN uid, which must not count as
		# the file being referenced by someone else.
		var uid := ResourceUID.text_to_id(written)
		path = ResourceUID.get_id_path(uid) if uid != ResourceUID.INVALID_ID and ResourceUID.has_id(uid) else ""
	if path != from and path.begins_with("res://"):
		if not referenced.has(path):
			referenced[path] = {}
		referenced[path][line] = true


func _is_binary_resource(path: String) -> bool:
	var file := FileAccess.open(path, FileAccess.READ)
	return file != null and file.get_buffer(4).get_string_from_ascii() in ["RSRC", "RSCC"]


# =============================================================================
# analyze_signal_flow
# =============================================================================

## Map all signal connections in the currently edited scene.
func _analyze_signal_flow(params: Dictionary) -> Dictionary:
	var root := get_edited_root()
	if root == null:
		return error_no_scene()

	var by_node := {}
	_collect_signal_data(root, root, by_node)
	var nodes_data: Array = by_node.values().filter(func(entry: Dictionary) -> bool:
		return not entry["signals_emitted"].is_empty() or not entry["signals_connected_to"].is_empty())

	return success({
		"scene": root.scene_file_path,
		"nodes": nodes_data,
		"total_nodes": nodes_data.size(),
	})


## by_node: {node: its entry}, in the order of the scene tree.
func _collect_signal_data(node: Node, root: Node, by_node: Dictionary) -> void:
	var entry := _signal_entry(node, root, by_node)
	var node_path: String = entry["path"]

	# Get all signals this node defines
	for sig in node.get_signal_list():
		var sig_name: String = sig["name"]
		var connections := node.get_signal_connection_list(sig_name)
		var targets: Array = []
		for conn in connections:
			# Skip editor-internal bookkeeping connections — only persistent
			# (scene-serialized) connections are user-relevant
			if int(conn.get("flags", 0)) & Object.CONNECT_PERSIST == 0:
				continue
			var callable: Callable = conn["callable"]
			var target_node: Node = callable.get_object() as Node
			# Skip targets outside the edited scene (editor dock nodes)
			if target_node == null or (target_node != root and not root.is_ancestor_of(target_node)):
				continue
			targets.append({
				"target_node": str(root.get_path_to(target_node)),
				"method": callable.get_method(),
			})
			_signal_entry(target_node, root, by_node)["signals_connected_to"].append({
				"from_node": node_path,
				"signal": sig_name,
				"method": callable.get_method(),
			})
		if targets.size() > 0:
			entry["signals_emitted"].append({
				"signal": sig_name,
				"targets": targets,
			})

	for child: Node in node.get_children():
		_collect_signal_data(child, root, by_node)


func _signal_entry(node: Node, root: Node, by_node: Dictionary) -> Dictionary:
	if not by_node.has(node):
		by_node[node] = {
			"name": node.name,
			"path": str(root.get_path_to(node)),
			"type": node.get_class(),
			"signals_emitted": [],
			"signals_connected_to": [],
		}
	return by_node[node]


# =============================================================================
# analyze_scene_complexity
# =============================================================================

## Analyze a scene's complexity: node count, depth, types, scripts, potential issues.
func _analyze_scene_complexity(params: Dictionary) -> Dictionary:
	var scene_path: String = normalize_project_path(optional_string(params, "path", ""))

	var root: Node = null
	if scene_path.is_empty():
		root = get_edited_root()
		if root == null:
			return error_no_scene()
		scene_path = root.scene_file_path
	else:
		if not ResourceLoader.exists(scene_path):
			return error_not_found("Scene '%s'" % scene_path)
		# From the file: what the editor has in memory may be older.
		var packed := ResourceLoader.load(scene_path, "", ResourceLoader.CACHE_MODE_IGNORE) as PackedScene
		if packed == null:
			return error_internal("Failed to load scene: %s" % scene_path)
		root = packed.instantiate()
		if root == null:
			return error_internal("Failed to instantiate scene: %s" % scene_path)

	var total_nodes := 0
	var max_depth := 0
	var types: Dictionary = {}  # class_name -> count
	var scripts_attached: Array = []
	var resources_used: Dictionary = {}  # resource -> count
	var issues: Array = []

	_analyze_node(root, root, 0, total_nodes, max_depth, types, scripts_attached, resources_used)

	# Count totals from recursive walk
	total_nodes = _count_nodes_recursive(root)
	max_depth = _get_max_depth(root, 0)

	# Detect potential issues
	if total_nodes > 1000:
		issues.append({"severity": "warning", "message": "Scene has %d nodes (>1000). Consider splitting into sub-scenes." % total_nodes})
	elif total_nodes > 500:
		issues.append({"severity": "info", "message": "Scene has %d nodes (>500). Monitor performance." % total_nodes})

	if max_depth > 15:
		issues.append({"severity": "warning", "message": "Max nesting depth is %d (>15). Deep hierarchies can be hard to maintain." % max_depth})
	elif max_depth > 10:
		issues.append({"severity": "info", "message": "Max nesting depth is %d (>10)." % max_depth})

	# If we instantiated the scene ourselves, free it
	if not scene_path.is_empty() and root != get_edited_root():
		root.queue_free()

	return success({
		"scene_path": scene_path,
		"total_nodes": total_nodes,
		"max_depth": max_depth,
		"nodes_by_type": types,
		"scripts_attached": scripts_attached,
		"unique_resource_count": resources_used.size(),
		"issues": issues,
	})


func _analyze_node(node: Node, root: Node, depth: int,
		total_nodes: int, max_depth: int,
		types: Dictionary, scripts: Array, resources: Dictionary) -> void:
	var type_name := node.get_class()
	types[type_name] = types.get(type_name, 0) + 1

	if node.get_script() != null:
		var script: Script = node.get_script()
		var script_path := script.resource_path
		if not script_path.is_empty():
			scripts.append({
				"node": str(root.get_path_to(node)),
				"script": script_path,
			})

	for info in node.get_property_list():
		if info["type"] == TYPE_OBJECT and info["usage"] & PROPERTY_USAGE_STORAGE:
			var resource := node.get(info["name"]) as Resource
			if resource != null:
				resources[resource] = resources.get(resource, 0) + 1

	for child: Node in node.get_children():
		_analyze_node(child, root, depth + 1, total_nodes, max_depth, types, scripts, resources)


func _count_nodes_recursive(node: Node) -> int:
	var count := 1
	for child: Node in node.get_children():
		count += _count_nodes_recursive(child)
	return count


func _get_max_depth(node: Node, current_depth: int) -> int:
	var max_d := current_depth
	for child: Node in node.get_children():
		var child_depth := _get_max_depth(child, current_depth + 1)
		if child_depth > max_d:
			max_d = child_depth
	return max_d


# =============================================================================
# find_script_references
# =============================================================================

## Find all places where a given script, class_name, or resource path is used.
func _find_script_references(params: Dictionary) -> Dictionary:
	var result := require_string(params, "query")
	if result[1] != null:
		return result[1]
	var query: String = result[0]

	var path: String = folder_param(params)
	var include_addons: bool = optional_bool(params, "include_addons", false)

	var blocked := guard_folder(path)
	if not blocked.is_empty():
		return blocked

	# Godot names a file by its UID as well as by its path.
	var searched: Array = [query]
	var file_itself := ""
	if query.begins_with("uid://"):
		var id := ResourceUID.text_to_id(query)
		if id != ResourceUID.INVALID_ID and ResourceUID.has_id(id):
			file_itself = ResourceUID.get_id_path(id)
			searched.append(file_itself)
	elif query.begins_with("res://") and FileAccess.file_exists(query):
		file_itself = query
		var id := ResourceLoader.get_resource_uid(query)
		if id != ResourceUID.INVALID_ID:
			searched.append(ResourceUID.id_to_text(id))
	var search_files := _files_that_name_others(path, include_addons)
	var references: Array = []
	for fp: String in search_files:
		var used: Dictionary = _files_named_in(fp).get(file_itself, {}) if not file_itself.is_empty() else {}
		if _is_binary_resource(fp):
			if not used.is_empty():
				references.append({"file": fp, "line": 0, "content": "(a binary file)"})
			continue
		var content := _read_file_text(fp)
		if content.is_empty() or (used.is_empty() and not searched.any(func(text: String) -> bool: return content.contains(text))):
			continue
		var is_import := fp.get_extension() == "import"
		var in_params := not is_import
		var line_num := 0
		for l: String in content.split("\n"):
			line_num += 1
			in_params = in_params or l.begins_with("[params]")
			# A scene and a resource carry their own UID in the first line.
			var own_header := fp == file_itself and line_num == 1 and l.begins_with("[gd_")
			var hit := in_params and not own_header and searched.any(func(text: String) -> bool: return l.contains(text))
			if hit or line_num in used:
				var shown := l.strip_edges()
				references.append({
					"file": fp,
					"line": line_num,
					"content": shown if shown.length() <= 500 else shown.left(500) + "…",
				})

	var payload := {
		"query": query,
		"references": references,
		"reference_count": references.size(),
		"files_searched": search_files.size(),
	}
	if searched.size() > 1:
		payload["also_searched"] = searched[1]
	for entry: Dictionary in ProjectSettings.get_global_class_list():
		if not file_itself.is_empty() and entry["path"] == file_itself:
			payload["note"] = "Other files can use this script by its class name without naming the file. Search for '%s' to see them." % entry["class"]
	return success(payload)


# =============================================================================
# detect_circular_dependencies
# =============================================================================

## Check for circular scene dependencies (.tscn files referencing each other).
func _detect_circular_dependencies(params: Dictionary) -> Dictionary:
	var path: String = folder_param(params)
	var include_addons: bool = optional_bool(params, "include_addons", false)

	var blocked := guard_folder(path)
	if not blocked.is_empty():
		return blocked

	# Step 1: Collect all .tscn files. A ring can lead out of the folder and back,
	# so the graph is made of the whole project.
	var tscn_files: Array = []
	_collect_files_by_ext(path, ["tscn"], tscn_files, include_addons)
	var all_files: Array = []
	_collect_files_by_ext("res://", ["tscn"], all_files, include_addons)

	# Step 2: Build dependency graph: scene_path -> [referenced_scene_paths]
	var dep_graph: Dictionary = {}  # String -> Array[String]
	for scene: String in all_files + tscn_files:
		if not dep_graph.has(scene):
			dep_graph[scene] = _scenes_used_by(scene)

	# Step 3: A scene is on a ring when it leads back to itself. Scenes that use
	# each other crosswise can have very many rings; for every use that is part of
	# one, the shortest ring with it is listed.
	var on_ring := _without_dead_ends(dep_graph)
	var cycles: Array = []
	var seen: Dictionary = {}
	var asked := {}
	for scene: String in tscn_files:
		asked[scene] = true
	for scene: String in tscn_files + on_ring.keys().filter(func(other: String) -> bool: return not asked.has(other)):
		for used: String in on_ring.get(scene, []):
			if not (asked.has(scene) or asked.has(used)):
				continue
			var way := _way_to(used, scene, on_ring)
			if way.is_empty():
				continue
			# The same ring may begin anywhere.
			var first := way.find(way.min())
			var same := way.slice(first) + way.slice(0, first)
			if not seen.has(same):
				seen[same] = true
				cycles.append([scene] + way)

	var shown := {}
	for scene: String in tscn_files:
		shown[scene] = dep_graph[scene]
	return success({
		"scenes_checked": tscn_files.size(),
		"circular_dependencies": cycles,
		"has_circular": cycles.size() > 0,
		"dependency_graph": shown,
	})


## The scenes that a scene file names. The UID counts, as in Godot; the path beside
## it may be an old one.
func _scenes_used_by(scene: String) -> Array:
	var out: Array = []
	for line: String in _read_file_text(scene).split("\n"):
		if not line.begins_with("[ext_resource"):
			continue
		var used := _attribute_of(line, "path")
		var uid := _attribute_of(line, "uid")
		if not uid.is_empty():
			var id := ResourceUID.text_to_id(uid)
			if id != ResourceUID.INVALID_ID and ResourceUID.has_id(id) and FileAccess.file_exists(ResourceUID.get_id_path(id)):
				used = ResourceUID.get_id_path(id)
		if used.ends_with(".tscn") and not used in out:
			out.append(used)
	return out


func _attribute_of(line: String, attribute: String) -> String:
	var found := RegEx.create_from_string("\\s%s\\s*=\\s*\"([^\"]*)\"" % attribute).search(line)
	return found.get_string(1).c_unescape() if found != null else ""


## The graph without the scenes that cannot be on a ring: those that use no other
## one that is left, again and again.
func _without_dead_ends(graph: Dictionary) -> Dictionary:
	var left := graph.duplicate(true)
	var users := {}
	for scene: String in left:
		left[scene] = left[scene].filter(func(used: String) -> bool: return graph.has(used))
		for used: String in left[scene]:
			users.get_or_add(used, []).append(scene)
	var open_ends: Array = left.keys().filter(func(scene: String) -> bool: return left[scene].is_empty())
	while not open_ends.is_empty():
		var scene: String = open_ends.pop_back()
		left.erase(scene)
		for user: String in users.get(scene, []):
			if left.has(user):
				left[user].erase(scene)
				if left[user].is_empty():
					open_ends.append(user)
	return left


## The shortest way from one scene to another, [from, ..., to], or [].
func _way_to(from: String, to: String, graph: Dictionary) -> Array:
	var came_from := {from: ""}
	var queue: Array = [from]
	while not queue.is_empty():
		var current: String = queue.pop_front()
		if current == to:
			var way: Array = []
			while not current.is_empty():
				way.push_front(current)
				current = came_from[current]
			return way
		for used: String in graph.get(current, []):
			if not came_from.has(used):
				came_from[used] = current
				queue.append(used)
	return []


# =============================================================================
# get_project_statistics
# =============================================================================

## Overall project stats: file counts, script lines, scenes, resources, autoloads, plugins.
func _get_project_statistics(params: Dictionary) -> Dictionary:
	var path: String = folder_param(params)
	var include_addons: bool = optional_bool(params, "include_addons", false)

	var blocked := guard_folder(path)
	if not blocked.is_empty():
		return blocked

	var file_counts: Dictionary = {}  # extension -> count
	var total_script_lines := 0
	var scene_count := 0
	var resource_count := 0
	var total_files := 0

	_collect_statistics(path, include_addons, file_counts)

	# Extract internal counters and remove them from the visible dict
	total_script_lines = int(file_counts.get("_total_script_lines", 0))
	scene_count = int(file_counts.get("_scene_count", 0))
	resource_count = int(file_counts.get("_resource_count", 0))
	total_files = int(file_counts.get("_total_files", 0))
	file_counts.erase("_total_script_lines")
	file_counts.erase("_scene_count")
	file_counts.erase("_resource_count")
	file_counts.erase("_total_files")

	# Autoloads
	var autoloads: Dictionary = {}
	for prop in ProjectSettings.get_property_list():
		var prop_name: String = prop["name"]
		if prop_name.begins_with("autoload/"):
			autoloads[prop_name.substr(9)] = str(ProjectSettings.get_setting(prop_name))

	# Enabled plugins
	var plugins: Array = []
	var plugin_cfg_path := "res://addons"
	var enabled_plugins: PackedStringArray = ProjectSettings.get_setting(
		"editor_plugins/enabled", PackedStringArray()
	)
	var plugin_dir := DirAccess.open(plugin_cfg_path)
	if plugin_dir != null:
		plugin_dir.list_dir_begin()
		var dir_name := plugin_dir.get_next()
		while not dir_name.is_empty():
			if plugin_dir.current_is_dir() and not dir_name.begins_with("."):
				var cfg_path := plugin_cfg_path.path_join(dir_name).path_join("plugin.cfg")
				if FileAccess.file_exists(cfg_path):
					var plugin_path := "res://addons/%s/plugin.cfg" % dir_name
					plugins.append({
						"name": dir_name,
						"enabled": plugin_path in enabled_plugins,
					})
			dir_name = plugin_dir.get_next()
		plugin_dir.list_dir_end()

	return success({
		"file_counts_by_extension": file_counts,
		"total_files": total_files,
		"total_script_lines": total_script_lines,
		"scene_count": scene_count,
		"resource_count": resource_count,
		"autoloads": autoloads,
		"plugins": plugins,
	})


func _collect_statistics(path: String, include_addons: bool,
		file_counts: Dictionary) -> void:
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
			if file_name == "addons" and not include_addons:
				file_name = dir.get_next()
				continue
			_collect_statistics(full_path, include_addons, file_counts)
		else:
			var ext := file_name.get_extension().to_lower()
			file_counts[ext] = file_counts.get(ext, 0) + 1

			if ext == "gd" or ext == "cs":
				var content := _read_file_text(full_path)
				# The line break at the end of the file does not begin another line.
				var line_count := content.count("\n") + (0 if content.is_empty() or content.ends_with("\n") else 1)
				# We can't modify int params, so we store in the dict
				file_counts["_total_script_lines"] = file_counts.get("_total_script_lines", 0) + line_count

			if ext == "tscn":
				file_counts["_scene_count"] = file_counts.get("_scene_count", 0) + 1

			if ext in ["tres", "material", "theme", "stylebox", "font"]:
				file_counts["_resource_count"] = file_counts.get("_resource_count", 0) + 1

			file_counts["_total_files"] = file_counts.get("_total_files", 0) + 1

		file_name = dir.get_next()

	dir.list_dir_end()


# =============================================================================
# Shared helpers
# =============================================================================

## Recursively collect files matching given extensions.
func _collect_files_by_ext(path: String, extensions: Array, out: Array, include_addons: bool) -> void:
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
			if file_name == "addons" and not include_addons:
				file_name = dir.get_next()
				continue
			_collect_files_by_ext(full_path, extensions, out, include_addons)
		else:
			var ext := file_name.get_extension().to_lower()
			if ext in extensions:
				out.append(full_path)

		file_name = dir.get_next()

	dir.list_dir_end()


## Read a file's text content. Returns empty string on failure.
func _read_file_text(file_path: String) -> String:
	var file := FileAccess.open(file_path, FileAccess.READ)
	if file == null:
		return ""
	var content := file.get_as_text()
	file.close()
	return content
