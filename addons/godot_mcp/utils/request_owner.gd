extends RefCounted

## Every Godot process of a project shares user://, so also a game that was
## started by hand, by another editor or left over from an earlier session sees
## the files with which the editor asks its own game for something. Whoever
## took one first answered it: the picture of the wrong game, or none.

## In the environment of every game that the editor starts.
const EDITOR_PID := "GODOT_MCP_EDITOR_PID"
const LOOK_AGAIN_MS := 200

var _quiet_until := 0


## The request in this file, or "" when there is none for this game. One that
## belongs to another game stays where it is.
func read(path: String) -> String:
	if Time.get_ticks_msec() < _quiet_until or not FileAccess.file_exists(path):
		return ""
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return ""
	var text := file.get_as_text()
	file.close()
	if is_foreign(text, OS.get_environment(EDITOR_PID)):
		_quiet_until = Time.get_ticks_msec() + LOOK_AGAIN_MS
		return ""
	DirAccess.remove_absolute(path)
	return text if not text.is_empty() else " "


## A request that names no editor is for everybody.
static func is_foreign(text: String, own_editor: String) -> bool:
	if not text.contains("\"editor_pid\""):
		return false
	var parsed: Variant = JSON.parse_string(text)
	if not parsed is Dictionary or not (parsed.get("editor_pid") is float or parsed.get("editor_pid") is int):
		return false
	return str(int(parsed["editor_pid"])) != own_editor
