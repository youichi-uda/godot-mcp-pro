@tool
extends RefCounted

## The words of the MCP Pro panel in the language of the editor (Editor Settings >
## Interface > Editor > Editor Language). The English text is the key. A language
## without a table, and a text that its table does not have, stay English.
##
## Another language: a file like text_ja.gd with the same keys, named in TABLES
## under the start of its locale ("de", "pt_BR"...). The panel does not use
## Godot's own translations (auto_translate is off): Godot would translate the
## few words that its editor uses as well, "History" even into the name of its
## own dock, and leave the rest English.
##
## What the plugin answers to tools (errors, notes) stays English: AI clients read
## it, and the panel shows some of it as it is.

const TABLES := {
	"ja": preload("res://addons/godot_mcp/ui/text_ja.gd"),
}

static var _table: Variant = null


## GODOT_MCP_PANEL_LANGUAGE (for example "en") wins over the editor's language.
static func language() -> String:
	if not OS.get_environment("GODOT_MCP_PANEL_LANGUAGE").is_empty():
		return OS.get_environment("GODOT_MCP_PANEL_LANGUAGE")
	# Since Godot 4.6 the setting is "auto" until somebody chooses a language, and 4.7
	# gave it another name. Called by name: 4.4 and 4.5 do not have the method.
	if EditorInterface.has_method("get_editor_language"):
		return str(EditorInterface.call("get_editor_language"))
	var settings := EditorInterface.get_editor_settings()
	var locale := str(settings.get_setting("interface/editor/editor_language")) if settings != null and settings.has_setting("interface/editor/editor_language") else "en"
	return locale


static func table() -> Dictionary:
	if _table == null:
		var locale := language()
		_table = {}
		for start: String in TABLES:
			if locale == start or locale.begins_with(start + "_") or locale.begins_with(start + "-"):
				_table = TABLES[start].TEXT
	return _table


static func t(text: String) -> String:
	return str(table().get(text, text))


## "3 changes", "1 file". what: "change" or "file".
static func count(number: int, what: String) -> String:
	var key := ("%d " + what) if number == 1 else ("%d " + what + "s")
	var own: Dictionary = table()
	if own.has(key):
		return own[key] % number
	return key % number


## For tests: as if the editor had this language. "" goes back to the editor's.
static func use(locale: String) -> void:
	_table = null
	if locale.is_empty():
		return
	_table = {}
	for start: String in TABLES:
		if locale == start or locale.begins_with(start + "_"):
			_table = TABLES[start].TEXT
