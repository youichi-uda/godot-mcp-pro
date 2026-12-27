@tool
extends Node

## "Check for updates" in the MCP Pro panel, and the only place where the add-on asks the
## internet anything. It does so when the button is pressed, never by itself: one question
## to one address, with nothing in it about the project, Godot or this version. The version
## is compared here. Nothing is downloaded or installed.

const T := preload("res://addons/godot_mcp/ui/panel_text.gd")
const PLACE := "https://api.github.com/repos/youichi-uda/godot-mcp-pro/releases/latest"
## For the person. An address in the answer is not used.
const PAGE := "https://github.com/youichi-uda/godot-mcp-pro/releases/latest"
const PATIENCE_SEC := 10.0


## {"text": for the person, "newer": whether there is a newer version}. place: for tests.
func ask(place := PLACE) -> Dictionary:
	var web := HTTPRequest.new()
	web.timeout = PATIENCE_SEC
	web.max_redirects = 0
	web.body_size_limit = 1 << 20
	add_child(web)
	var settings := EditorInterface.get_editor_settings()
	var proxy := str(settings.get_setting("network/http_proxy/host")) if settings.has_setting("network/http_proxy/host") else ""
	if not proxy.is_empty() and settings.has_setting("network/http_proxy/port"):
		web.set_https_proxy(proxy, int(settings.get_setting("network/http_proxy/port")))
	# GitHub wants a User-Agent. Godot's own would tell its version and the system.
	var answer: Array = [HTTPRequest.RESULT_CANT_CONNECT, 0, PackedStringArray(), PackedByteArray()]
	if web.request(place, ["User-Agent: godot-mcp-pro", "Accept: application/json"]) == OK:
		answer = await web.request_completed
	web.queue_free()
	return read(answer[0], answer[1], answer[3], own_version())


static func own_version() -> String:
	var config := ConfigFile.new()
	return str(config.get_value("plugin", "version", "")) if config.load("res://addons/godot_mcp/plugin.cfg") == OK else ""


static func read(result: int, status: int, body: PackedByteArray, own: String) -> Dictionary:
	if status == 403 or status == 429:
		return {"text": T.t("GitHub takes no more questions from this network for now. Try again in an hour."), "newer": false}
	if status == 0 and result != HTTPRequest.RESULT_SUCCESS:
		return {"text": T.t("GitHub could not be reached, so it is not known whether there is a newer version."), "newer": false}
	var newest := _version_in(body) if result == HTTPRequest.RESULT_SUCCESS and status == 200 else []
	if newest.is_empty():
		return {"text": T.t("The answer of GitHub could not be read, so it is not known whether there is a newer version."), "newer": false}
	var name := ".".join(PackedStringArray(newest))
	var mine := numbers(own)
	if mine.is_empty():
		return {"text": T.t("The newest version is %s. The number of this one could not be read.") % name, "newer": false}
	if newest == mine:
		return {"text": T.t("This is the newest version (%s).") % own, "newer": false}
	if newest < mine:
		return {"text": T.t("This version (%s) is newer than the newest one on GitHub (%s).") % [own, name], "newer": false}
	return {"text": T.t("Version %s is out, this is %s. The page says what is new and where to get it.") % [name, own], "newer": true}


static func _version_in(body: PackedByteArray) -> Array:
	var json := JSON.new()  # parse_string() would print an error for a broken answer
	if json.parse(body.get_string_from_utf8()) != OK or not json.data is Dictionary:
		return []
	var tag: Variant = json.data.get("tag_name")
	return numbers(tag) if tag is String else []


## "v1.31.0" -> [1, 31, 0]; [] for anything else.
static func numbers(version: String) -> Array:
	var found := RegEx.create_from_string("^v?(\\d{1,6})\\.(\\d{1,6})\\.(\\d{1,6})$").search(version)
	return [int(found.get_string(1)), int(found.get_string(2)), int(found.get_string(3))] if found != null else []
