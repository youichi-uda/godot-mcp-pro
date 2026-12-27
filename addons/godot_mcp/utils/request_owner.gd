extends RefCounted

## Every Godot process of a project shares user://, so also a game that was
## started by hand, by another editor or left over from an earlier session sees
## the files with which the editor asks its own game for something. Whoever
## took one first answered it: the picture of the wrong game, or none.

## In the environment of every game that the editor starts.
const EDITOR_PID := "GODOT_MCP_EDITOR_PID"
const LOOK_AGAIN_MS := 200
const TAKEN := "_taken"  # behind the path: the hash of a request that was read and could not be removed

var _quiet_until := 0
## The last request, while its file cannot be removed: it must not be done twice.
var _taken := ""


## The request in this file, or "" when there is none for this game. One that
## belongs to another game stays where it is.
func read(path: String) -> String:
	if not FileAccess.file_exists(path):
		_forget(path)
		return ""
	if Time.get_ticks_msec() < _quiet_until:
		return ""
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return ""
	var text := file.get_as_text()
	file.close()
	if not _taken.is_empty() and text == _taken:
		if DirAccess.remove_absolute(path) == OK:
			_forget(path)
		return ""
	if is_foreign(text, OS.get_environment(EDITOR_PID)):
		_quiet_until = Time.get_ticks_msec() + LOOK_AGAIN_MS
		return ""
	if DirAccess.remove_absolute(path) != OK:
		# The file stays there, but the work begins: the editor has to know. If it
		# cannot be told, it does not begin yet.
		var note := FileAccess.open(path + TAKEN, FileAccess.WRITE)
		if note == null:
			return ""
		note.store_string(text.sha256_text())
		note.close()
		_taken = text
	return text if not text.is_empty() else " "


func _forget(path: String) -> void:
	if not _taken.is_empty():
		_taken = ""
		DirAccess.remove_absolute(path + TAKEN)


## Has the game begun with this request, although its file is still there?
static func is_taken(path: String, text: String) -> bool:
	return FileAccess.file_exists(path + TAKEN) and FileAccess.get_file_as_string(path + TAKEN) == text.sha256_text()


## A request that names no editor is for everybody.
static func is_foreign(text: String, own_editor: String) -> bool:
	if not text.contains("\"editor_pid\""):
		return false
	var parsed: Variant = JSON.parse_string(text)
	if not parsed is Dictionary or not (parsed.get("editor_pid") is float or parsed.get("editor_pid") is int):
		return false
	return str(int(parsed["editor_pid"])) != own_editor
