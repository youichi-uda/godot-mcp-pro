@tool
extends RefCounted
## The tabs of the open scenes, and how one is loaded again without Godot crashing.
##
## Godot (4.4 to 4.8) closes the scene for that, loads it, and moves the new tab to the old
## place. When an empty tab ("+" in the editor) is in front in between, the scene is loaded
## into that one, and there is a tab less than Godot counts on: with the last one it crashes,
## with others the tabs change places. That is so when the empty tab is in front, or comes
## there because it stands before the scene that is closed. Another scene in front prevents it.

const WHY := "Godot would crash now, because there is an empty tab among the open scenes"
const BUSY := "Godot did not do it: it is busy with another scene, or somebody is editing"
const HOW := "Call open_scene with any other scene (Godot shows that one meanwhile), or ask the user to close the empty tab. Then repeat the call."


## The tabs of the scenes, or null.
static func bar() -> TabBar:
	var base := EditorInterface.get_base_control()
	var holders: Array = base.find_children("*", "EditorSceneTabs", true, false) if base != null else []
	var bars: Array = holders[0].find_children("*", "TabBar", true, false) if not holders.is_empty() else []
	return bars[0] as TabBar if not bars.is_empty() else null


## A tab without a scene has no icon: that is the one of the root node.
static func is_empty_tab(tabs: TabBar, i: int) -> bool:
	return i >= 0 and i < tabs.tab_count and tabs.get_tab_icon(i) == null


static func can_crash(path: String) -> bool:
	var tabs := bar()
	if tabs == null:
		return false
	var used := tabs.current_tab
	if not is_empty_tab(tabs, used):
		if _in_front() != path:
			return false
		used -= 1
	return is_empty_tab(tabs, used) and range(used + 1, tabs.tab_count).any(func(i: int) -> bool: return not is_empty_tab(tabs, i))


## Can reload() do it? Ask before the file is written.
static func can_reload(path: String) -> bool:
	return not can_crash(path) or not _others(path).is_empty()


## Loads a scene that is open again, whatever the state of its tab. "", or why nothing was
## done: WHY or BUSY.
static func reload(path: String, plugin: EditorPlugin) -> String:
	var aside := can_crash(path)
	if aside and not await show_other(path):
		return WHY
	var done := await load_again(path, plugin)
	if aside:
		await show(path)
	return "" if done else BUSY


## EditorInterface.reload_scene_from_path(), and did it? Godot 4.4 ignores the call without
## a word while it still changes to another scene. It is not repeated when somebody edits or
## closes the scene meanwhile, or brings it to the front.
static func load_again(path: String, plugin: EditorPlugin) -> bool:
	var closed: Array[String] = []
	var on_closed := func(one: String) -> void: closed.append(one)
	plugin.connect("scene_closed", on_closed)
	var version := _version_of(path)
	for i in 40:
		closed.clear()
		EditorInterface.reload_scene_from_path(path)
		if path in closed:
			break
		await (Engine.get_main_loop() as SceneTree).create_timer(0.05).timeout
		var now := _version_of(path)
		if now != version or not path in EditorInterface.get_open_scenes() or can_crash(path):
			closed.clear()
			break
	plugin.disconnect("scene_closed", on_closed)
	return path in closed


## Changes with every edit of a scene. -1: it is not in front, so nobody edits it.
static func _version_of(path: String) -> int:
	var root := EditorInterface.get_edited_scene_root()
	if root == null or root.scene_file_path != path:
		return -1
	var undo := EditorInterface.get_editor_undo_redo()
	return undo.get_history_undo_redo(undo.get_object_history_id(root)).get_version()


## Brings another open scene to the front, so that this one can be loaded again.
static func show_other(path: String) -> bool:
	for other: String in _others(path):
		if await show(other) and not can_crash(path):
			return true
	return false


## Godot 4.4 ignores the call without a word while it still changes to another scene.
static func show(path: String) -> bool:
	var tree := Engine.get_main_loop() as SceneTree
	for i in 60:
		if _in_front() != path:
			EditorInterface.open_scene_from_path(path)
		for frame in 3:
			await tree.process_frame
		if _in_front() == path:
			return true
	return false


static func _in_front() -> String:
	var root := EditorInterface.get_edited_scene_root()
	return root.scene_file_path if root != null else ""


static func _others(path: String) -> Array:
	return Array(EditorInterface.get_open_scenes()).filter(func(one: String) -> bool: return not one.is_empty() and one != path and FileAccess.file_exists(one))
