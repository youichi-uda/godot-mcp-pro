@tool
extends RefCounted

## In which scene each AI works. The tools change the scene that is in front, and a
## person, or another AI, can bring another one there between two calls. Then what
## was meant for one scene would go into another, and be reported as done.
##
## One rule: an AI works in the scene that it named last with open_scene or
## create_scene, also when that did not open, or, as long as it has named none, in
## the one that was in front with its first call. What
## changes or saves the scene in front is refused while that is another one, until
## the AI names a scene with open_scene. Nothing is concluded from who may have
## switched, or from how long ago that was. In doubt it is refused.

const ToolEffects := preload("res://addons/godot_mcp/utils/tool_effects.gd")

const OPENING := ["create_scene", "open_scene"]
## These have the effect SCENE and do not care which scene is in front.
const NAME_THEIR_OWN := ["close_script", "reload_open_scripts", "reload_scene_from_path"]
## Tools that only read, but in the scene in front: their answer says when that is another one.
const READ_THE_SCENE := ["analyze_scene_complexity", "analyze_signal_flow", "find_nodes_by_type",
	"find_nodes_in_group", "find_signal_connections", "focus_node", "get_animation_info",
	"get_animation_tree_structure", "get_audio_info", "get_collision_info", "get_editor_selection",
	"get_gridmap_info", "get_navigation_info", "get_node_groups", "get_node_properties", "get_particle_info",
	"get_physics_layers", "get_scene_tree", "get_shader_params", "get_signals", "get_theme_info",
	"list_animations", "select_nodes", "tilemap_get_cell", "tilemap_get_info", "tilemap_get_used_cells"]

## who -> {path, id, root}: the scene it works in. id 0: it was not in front yet. unnamed: the id of a scene without
## a file for which it was refused; only that can be chosen with get_scene_tree.
var _works_in := {}
var _opening := {}  # who -> how many of its calls are opening a scene right now


## Whether a call changes or saves the scene that is in front.
static func writes(command: String, params: Dictionary) -> bool:
	match command:
		"save_scene":
			return true
		"execute_editor_script":
			var code := str(params.get("code", ""))
			return ["edited_scene", "save_scene", "get_selection"].any(func(part: String) -> bool: return code.contains(part))
		"set_material_3d", "set_theme_sound":
			return not str(params.get("node_path", "")).is_empty()
	return ToolEffects.of(command, params) == ToolEffects.SCENE and not command in NAME_THEIR_OWN


## Sent together with open_scene: this call has to wait until that is through.
func is_opening(who: String) -> bool:
	return _opening.get(who, 0) > 0


## The decision, right before the tool does its work. {} or the error to answer with.
func refuse(who: String, command: String, params: Dictionary) -> Dictionary:
	var front := in_front()
	if who.is_empty() or front.is_empty():
		return {}
	if not _works_in.has(who):
		_works_in[who] = front
	var own: Dictionary = _works_in[who]
	if _same(own, front):
		if not is_opening(who):  # else this is the scene from before, which it asked for again
			own.merge(front, true)  # it may have another path, or have been read again
		return {}
	if not writes(command, params):
		return {}
	var how := "Call open_scene with the path of the scene that you mean, then repeat the call: %s" % " or ".join(
		[own, front].filter(func(scene: Dictionary) -> bool: return not scene["path"].is_empty()).map(func(scene: Dictionary) -> String: return "\"%s\"" % scene["path"]))
	if front["path"].is_empty():
		own["unnamed"] = front["id"]
		how = "To work in the one that is in front now, call get_scene_tree and then repeat the call." + ("" if own["path"].is_empty() else " To go on in the other one, call open_scene with \"%s\" first." % own["path"])
	return {"error": {
		"code": -32009,
		"message": ("Nothing was changed: another scene is in front. You asked for %s, and that is not open or not in front any more; %s is." if own["id"] == 0 else
			"Nothing was changed: another scene is in front. You work in %s, and a person or another AI has brought %s to the front.") % [_name(own), _name(front)],
		"data": {"your_scene": _name(own), "scene_in_front": _name(front), "suggestion": how},
	}}


func begin(who: String, command: String, params: Dictionary) -> void:
	if not command in OPENING:
		return
	_opening[who] = _opening.get(who, 0) + 1
	var path := _full(str(params.get("path", "")))
	if not who.is_empty() and not path.is_empty() and (command == "open_scene" or params.get("open", true) != false):
		_works_in[who] = {"path": path, "id": 0, "root": ""}


## After the tool: result is what it answers, front was in_front() before it.
func after(who: String, command: String, params: Dictionary, front: Dictionary, result: Variant) -> void:
	if command in OPENING:
		_opening[who] -= 1
		if _opening[who] == 0:
			_opening.erase(who)
		return
	if not result is Dictionary or not result.get("result") is Dictionary:
		return
	var answer: Dictionary = result["result"]
	if front.is_empty():
		return
	var now := in_front()
	if writes(command, params):
		# save_scene can give it another path.
		var worked_in := now if _same(front, now) else front
		if command == "save_scene" and not str(answer.get("path", "")).is_empty():
			worked_in = {"path": _full(str(answer["path"])), "id": front["id"], "root": front["root"]}
		if _works_in.has(who) and _works_in[who]["id"] == front["id"]:  # else it asked for another one meanwhile
			_works_in[who] = worked_in
		answer["scene"] = _name(worked_in)
		if not now.is_empty() and not _same(front, now):
			answer["scene_in_front_now"] = _name(now)
	elif command in READ_THE_SCENE and _works_in.has(who) and not _same(_works_in[who], front) and str(params.get("path", "")).is_empty():
		if command == "get_scene_tree" and _works_in[who].get("unnamed") == front["id"]:
			_works_in[who] = front
		else:
			answer["scene_note"] = "This is about %s, which is in front now. You work in %s." % [_name(front), _name(_works_in[who])]


## The connection is gone, and what comes next on it may be another AI.
func forget(who: String) -> void:
	_works_in.erase(who)


static func in_front() -> Dictionary:
	var root := EditorInterface.get_edited_scene_root()
	return {} if root == null else {"path": root.scene_file_path, "id": root.get_instance_id(), "root": str(root.name)}


static func _full(path: String) -> String:
	if path.begins_with("uid://"):
		var id := ResourceUID.text_to_id(path)
		return ResourceUID.get_id_path(id) if ResourceUID.has_id(id) else path
	if path.is_empty() or path.begins_with("res://"):
		return path.simplify_path()
	return ProjectSettings.localize_path(path).simplify_path()


## A scene that is read again has another root, one that is saved under another
## name has another path.
static func _same(a: Dictionary, b: Dictionary) -> bool:
	return not a.is_empty() and not b.is_empty() and (a["id"] == b["id"] or (not a["path"].is_empty() and a["path"] == b["path"]))


static func _name(scene: Dictionary) -> String:
	return scene["path"] if not scene["path"].is_empty() else "a scene that was never saved (root node \"%s\")" % scene["root"]
