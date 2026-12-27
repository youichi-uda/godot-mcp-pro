@tool
extends RefCounted

## In which scene each AI works. The tools change the scene that is in front, and a
## person, or another AI, can bring another one there between two calls. Then what
## was meant for one scene would go into another, and be reported as done.
##
## One rule: an AI works in the scene that it named last with open_scene or
## create_scene, also when that did not open, or, as long as it has named none, in
## the first one that it looked at or changed. Before that it is the one that was in
## front with its first call, whatever that was, so that nothing is changed blindly.
## What changes or saves the scene in front is refused while that is another one, until
## the AI names a scene with open_scene. Nothing is concluded from who may have
## switched, or from how long ago that was. In doubt it is refused.
##
## The texts say what happened and what the next call can be. An AI reads "you work in
## X" as an order that goes against what the person has asked for.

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

const ASKED := "You asked for %s, and that is not open or not in front any more."
const OPENED := "You opened %s last."
const CHANGED := "Your last change was in %s."
const SAVED := "You saved %s last."
const CALLED := "Your calls before were about %s."
const GUESSED := "You have not looked at a scene yet: with your first call it was %s."

## who -> {path, id, root, did}: the scene it works in. id 0: it was not in front yet. did: how it came to that one,
## as a sentence. unnamed: the id of a scene without a file for which it was refused; only that can be chosen with
## get_scene_tree.
var _works_in := {}
var _opening := {}  # who -> how many of its calls are opening a scene right now
var _changing := {}  # who -> how many of its calls are changing the scene in front right now


## Whether a call changes or saves the scene that is in front.
static func writes(command: String, params: Dictionary) -> bool:
	match command:
		"save_scene":
			return true
		"execute_editor_script":
			var code := str(params.get("code", ""))
			return ["edited_scene", "save_scene", "save_all_scenes", "get_selection"].any(func(part: String) -> bool: return code.contains(part))
		"set_material_3d", "set_theme_sound":
			return not str(params.get("node_path", "")).is_empty()
	return ToolEffects.of(command, params) == ToolEffects.SCENE and not command in NAME_THEIR_OWN


## The names of the editor's methods that save scenes, or start a game and save before it, in
## this code of execute_editor_script. Wherever they are in it, also in a comment or a text:
## what the code does is not guessed, that is only known when it runs.
static func saves(code: String) -> Array:
	var names := {}
	for found in RegEx.create_from_string("\\b(save_all_scenes|save_all_scripts|save_scene_as|save_scene|restart_editor|play_main_scene|play_current_scene|play_custom_scene)\\b").search_all(code):
		names[found.get_string()] = true
	return names.keys()


## Whether a call shows the AI what is in the scene that is in front.
static func reads(command: String, params: Dictionary) -> bool:
	return command in READ_THE_SCENE and str(params.get("path", "")).is_empty()


## Sent together with open_scene: this call has to wait until that is through.
func is_opening(who: String) -> bool:
	return _opening.get(who, 0) > 0


## The decision, right before the tool does its work. {} or the error to answer with.
func refuse(who: String, command: String, params: Dictionary) -> Dictionary:
	var front := in_front()
	if who.is_empty() or front.is_empty():
		return {}
	if not _works_in.has(who):
		_works_in[who] = front.merged({"did": CALLED if reads(command, params) or writes(command, params) else GUESSED})
	elif _works_in[who]["did"] == GUESSED and reads(command, params):
		_works_in[who] = front.merged({"did": CALLED})  # the first one that it sees
	var own := _own(who)
	if _same(own, front):
		if not is_opening(who):  # else this is the scene from before, which it asked for again
			if own["did"] == GUESSED and writes(command, params):
				own["did"] = CALLED
			own.merge(front, true)  # it may have another path, or have been read again
		return {}
	if not writes(command, params):
		return {}
	var how := "open_scene \"%s\" to go on there, or open_scene \"%s\" to work in the one in front. Then repeat the call; both can be sent together." % [own["path"], front["path"]]
	if not _has_file(own) or not _has_file(front):
		var ways: PackedStringArray = []
		if _has_file(own):
			ways.append("open_scene \"%s\" to go on there." % own["path"])
		elif own["id"] != 0 and is_instance_id_valid(own["id"]):
			ways.append("open_scene cannot show a scene that has no file: to go on in \"%s\", ask the person to click its tab (or to save it, then open_scene can)." % own["root"])
		if _has_file(front):
			ways.append("Only if you mean the one in front: open_scene \"%s\"." % front["path"])
		else:
			own["unnamed"] = front["id"]
			ways.append("To work in the one that is in front now, call get_scene_tree.")
		how = " ".join(ways) + " Then repeat the call."
	return {"error": {
		"code": -32009,
		"message": "Nothing was changed: another scene is in front now, %s. %s" % [_name(front), own["did"] % _name(own)],
		"data": {"your_scene": _name(own), "scene_in_front": _name(front), "suggestion": how},
	}}


func works_in(who: String) -> Dictionary:
	return _works_in.get(who, {}).duplicate()


## Once more after the call had to wait. The same AI can have opened another scene
## meanwhile, and what was meant for the one would go into the other. meant: works_in()
## from before.
func refuse_later(who: String, command: String, params: Dictionary, meant: Dictionary) -> Dictionary:
	var now := works_in(who)
	if writes(command, params) and not meant.is_empty() and not now.is_empty() and not _same(meant, now):
		return {"error": {
			"code": -32009,
			"message": "Nothing was changed: this call was about %s, and while it waited, you opened %s." % [_name(meant), _name(now)],
			"data": {"your_scene": _name(now), "suggestion": "Send it again after open_scene for the scene that you mean, not both at once."},
		}}
	return refuse(who, command, params)


## Sent before open_scene: that has to wait until this call is through.
func is_changing(who: String) -> bool:
	return _changing.get(who, 0) > 0


func begin(who: String, command: String, params: Dictionary) -> void:
	if command in OPENING:
		_opening[who] = _opening.get(who, 0) + 1
	elif writes(command, params):
		_changing[who] = _changing.get(who, 0) + 1


## From now on it works in the scene that it opens.
func ask(who: String, command: String, params: Dictionary) -> void:
	var path := _full(str(params.get("path", "")))
	if command in OPENING and not who.is_empty() and not path.is_empty() and (command == "open_scene" or params.get("open", true) != false):
		_works_in[who] = {"path": path, "id": 0, "root": "", "did": ASKED}


## After the tool: result is what it answers, front was in_front() before it.
func after(who: String, command: String, params: Dictionary, front: Dictionary, result: Variant) -> void:
	var done: bool = result is Dictionary and result.get("result") is Dictionary
	var now := in_front()
	var own: Dictionary = {} if who.is_empty() or not _works_in.has(who) else _own(who)
	if command in OPENING:
		_opening[who] -= 1
		if _opening[who] == 0:
			_opening.erase(who)
		# It is there. Another scene that is in front later came after it.
		if done and not own.is_empty() and own["id"] == 0 and own["path"] == now.get("path"):
			_works_in[who] = now.merged({"did": OPENED})
		return
	if writes(command, params):
		_changing[who] = _changing.get(who, 0) - 1
		if _changing[who] <= 0:
			_changing.erase(who)
	if not done or front.is_empty():
		return
	var answer: Dictionary = result["result"]
	if command == "execute_editor_script" and not own.is_empty() and not now.is_empty() and not _same(front, now):
		var code := str(params.get("code", ""))
		if code.contains("open_scene_from_path") and _has_file(now) and code.contains(now["path"]):
			_works_in[who] = now.merged({"did": OPENED})  # its code names the scene, as open_scene does
	if writes(command, params):
		# save_scene can give it another path.
		var worked_in := (now if _same(front, now) else front).duplicate()
		if command == "save_scene" and not str(answer.get("path", "")).is_empty():
			worked_in = {"path": _full(str(answer["path"])), "id": front["id"], "root": front["root"]}
		answer["scene"] = _name(worked_in)
		if not now.is_empty() and not _same(front, now):
			answer["scene_in_front_now"] = _name(now)
		if not own.is_empty() and own["id"] == front["id"] and _works_in[who] == own:  # else it asked for another one meanwhile
			worked_in["did"] = SAVED if command == "save_scene" else own["did"] if command == "execute_editor_script" else CHANGED
			_works_in[who] = worked_in
	elif reads(command, params) and not own.is_empty() and not _same(own, front):
		if command == "get_scene_tree" and own.get("unnamed") == front["id"]:
			_works_in[who] = front.merged({"did": CALLED})
		else:
			answer["scene_note"] = "This is about %s, which is in front now. %s%s" % [_name(front), own["did"] % _name(own),
				" Before you change something, call open_scene for the one that you mean." if _has_file(front) else ""]
	elif command == "play_scene" and answer.has("scene") and not own.is_empty() and own["path"] != answer["scene"]:
		answer["scene_note"] = "This plays the scene that is in front now. %s To play another one, give its path as mode." % (own["did"] % _name(own))


## The connection is gone, and what comes next on it may be another AI.
func forget(who: String) -> void:
	_works_in.erase(who)


## While it was behind, a person can have saved it, or given it another name.
func _own(who: String) -> Dictionary:
	var own: Dictionary = _works_in[who]
	var root := instance_from_id(own["id"]) as Node if own["id"] != 0 and is_instance_id_valid(own["id"]) else null
	if root != null and not root.scene_file_path.is_empty():
		own["path"] = root.scene_file_path
	return own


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


## Can open_scene show it?
static func _has_file(scene: Dictionary) -> bool:
	return not scene["path"].is_empty() and FileAccess.file_exists(scene["path"])


static func _name(scene: Dictionary) -> String:
	return scene["path"] if not scene["path"].is_empty() else "a scene that was never saved (root node \"%s\")" % scene["root"]
