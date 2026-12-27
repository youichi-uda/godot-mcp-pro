@tool
extends "res://addons/godot_mcp/commands/base_command.gd"

## Broken references: files that scenes, resources, scripts and project.godot
## point to and that are not there (moved, renamed or deleted outside Godot).
##
## find_broken_references only reads. repair_references shows a diff first and
## writes only with apply: true. It never picks between several candidates:
## a UID is proof, a Git rename or an equal file name is only a hint.

const SceneTabs := preload("res://addons/godot_mcp/utils/scene_tabs.gd")
const BACKUP_ROOT := "res://.godot_mcp/backups"
const TEXT_RESOURCES := ["tscn", "tres"]
const BINARY_RESOURCES := ["scn", "res"]
const CODE := ["gd", "cs", "gdshader", "gdshaderinc"]
const MAX_FILE_BYTES := 8 * 1024 * 1024
const MAX_FILES := 20000
## Godot loads what these name when the game starts.
const LOADED_SETTINGS := ["application/run/main_scene", "application/config/icon", "application/boot_splash/image",
	"audio/buses/default_bus_layout", "gui/theme/custom", "gui/theme/custom_font",
	"display/mouse_cursor/custom_image", "rendering/environment/defaults/default_environment"]
const INCOMPLETE_NOTE := "The project has more files than are looked at (%d). Candidates may be missing, so nothing is decided by file name alone." % MAX_FILES
const GIT_HISTORY := 500  # commits searched for renames

var _not_read: Array = []  # files the last scan could not look into
var _values_not_read: Array = []  # too large: only the files they are made of were looked at
var _planned := {}  # what the running repair has decided: lower case path -> [edits of a file]
var _planned_files := 0  # how many of them are in it
var _built_on_read := {}  # see _built_on()
var _incomplete := false  # the last scan stopped at MAX_FILES
## A complete [tag ...]: a ] inside a string or of a list does not end it.
var _tag := RegEx.create_from_string("^\\s*\\[((?:[^\"\\[\\]]|\"(?:\\\\[\\s\\S]|[^\"\\\\])*+\"|\\[(?1)\\])*+)\\]")
var _attribute := RegEx.create_from_string("\\b(type|path|uid)=\"((?:[^\"\\\\]|\\\\.)*)\"")
var _loads := RegEx.create_from_string("(\\b(load|preload|Load|load_threaded_request|change_scene_to_file|ChangeSceneToFile)(<[\\w.]+>)?\\(|^\\s*(class_name\\s+\\w+\\s+)?extends|^\\s*#include)\\s*[r@]?$")
var _code_path := RegEx.create_from_string("\"((?:res|uid)://(?:[^\"\\\\\\n]|\\\\.)*)\"|'((?:res|uid)://(?:[^'\\\\\\n]|\\\\.)*)'")

## A whole string of a scene or resource file that is a path, or a path in quotes in
## a longer one, which is the source of a built-in script.
var _value_path := RegEx.create_from_string("(?<!\\\\)\"((?:res|uid)://(?:[^\"\\\\\\n]|\\\\.)*)\"|\\\\\"((?:res|uid)://[^\"\\\\\\n]*)\\\\\"|'((?:res|uid)://[^'\"\\\\\\n]*)'")
var _texts := RegEx.create_from_string("\"(?:\\\\[\\s\\S]|[^\"\\\\])*+\"|;[^\\n]*")
## Not inside of strings and remarks; also the quote of a string without an end.
var _any_tag := RegEx.create_from_string("(?:\"(?:\\\\[\\s\\S]|[^\"\\\\])*+\"|;[^\\n]*)(*SKIP)(*FAIL)|\"|(?m)^[ \\t]*\\[(?:node|connection|editable|sub_resource|ext_resource|resource)\\b")
var _extends := RegEx.create_from_string(NOT_IN_STRINGS + "(?m)^\\s*" + ANNOTATIONS + "(?:class(?:_name)?\\s+\\w+\\s+)?extends\\s+r?(?=[\"'])")  # its string is for the next match
var _parent_class := RegEx.create_from_string(NOT_IN_STRINGS + "(?m)^\\s*" + ANNOTATIONS + "(?:class_name\\s+\\w+\\s+)?extends\\s+(\\w+)")
var _ends_there := RegEx.create_from_string("^\\s*[,)]")
var _may_load := RegEx.create_from_string("\\b(?:load|preload|Load)\\b|\\bextends\\s+r?[\"']|#\\s*include\\b")
var _may_extend := RegEx.create_from_string("\\bextends\\s+r?[\"']")
## load() of something else than ResourceLoader, which may mean anything.
var _other_load := RegEx.create_from_string("(?<!\\bResourceLoader)\\s*\\.\\s*load\\(\\s*r?$")
var _preloads := RegEx.create_from_string(PRELOAD_IN_CODE)
var _csharp_loads := RegEx.create_from_string(LOAD_IN_CSHARP)
var _includes := RegEx.create_from_string("(?m)^\\s*#\\s*include\\s+\"([^\":\\n]+)\"")


func get_commands() -> Dictionary:
	return {
		"find_broken_references": _find_broken_references,
		"repair_references": _repair_references,
	}


# ── find_broken_references ───────────────────────────────────────────────────

func _find_broken_references(params: Dictionary) -> Dictionary:
	var scope := normalize_project_path(optional_string(params, "path", "res://"))
	if not (DirAccess.dir_exists_absolute(scope) or FileAccess.file_exists(scope)):
		return error_not_found("Path '%s'" % scope)
	var found := _scan(scope, optional_bool(params, "include_addons", false))
	var max_results := clampi(optional_int(params, "max_results", 100), 1, 1000)
	var broken: Array = found["broken"]
	var out := {
		"files_checked": found["files"],
		"broken_count": broken.size(),
		"broken": broken.slice(0, max_results),
	}
	if broken.size() > max_results:
		out["truncated"] = true
	if _incomplete:
		out["incomplete"] = INCOMPLETE_NOTE
	if not _not_read.is_empty():
		out["not_read"] = _not_read.slice(0, 20)
		out["not_read_means"] = "These files could not be opened, are damaged (no Godot scene or resource is in them), or are too large to look into. Nothing is known about their references."
	if not _values_not_read.is_empty():
		out["values_not_read"] = _values_not_read.slice(0, 20)
		out["values_not_read_means"] = "Too large to look through: the scenes and resources that these files are made of were checked, but not the paths in the values of their nodes."
	if broken.any(func(ref: Dictionary) -> bool: return ref["kind"] == "string"):
		out["string_means"] = "kind string: a path in a text or in the value of a property. It may name a file that is only written later. repair_references changes it only when fixes says so."
	if not (found["outdated"] as Array).is_empty():
		out["outdated_count"] = found["outdated"].size()
		out["outdated"] = found["outdated"].slice(0, 20)
		out["outdated_means"] = "Still works: the UID leads to the file, only the written path is old. Saving the file in Godot, or repair_references, updates it."
	if not broken.is_empty():
		out["next"] = "repair_references shows the changes as a diff. It decides by itself only where the evidence leaves one candidate; choose the others with fixes."
	return success(out)


## Everything below `scope` that does not resolve, with candidates.
func _scan(scope: String, include_addons: bool) -> Dictionary:
	var files := _project_files(include_addons or scope.begins_with("res://addons"))
	var by_name := {}  # lower case file name -> paths
	for path: String in files:
		var key := path.get_file().to_lower()
		if not by_name.has(key):
			by_name[key] = []
		by_name[key].append(path)
	_incomplete = files.size() >= MAX_FILES
	_not_read = []
	_values_not_read = []
	var context := {"by_name": by_name, "git": null, "cache": {}}
	var broken: Array = []
	var outdated: Array = []
	var checked := 0
	for path: String in files:
		if path != scope and not path.begins_with(scope.trim_suffix("/") + "/"):
			continue
		var refs := _references_of(path)
		if path in _not_read or (refs.is_empty() and not _is_checked(path)):
			continue
		checked += 1
		for ref: Dictionary in refs:
			var status := _status(ref)
			if status == "ok":
				continue
			ref["file"] = path
			if status == "outdated":
				ref["now_at"] = _uid_path(str(ref["uid"]))
				outdated.append(ref)
				continue
			ref["problem"] = status
			if status == "missing":
				ref["candidates"] = _candidates(ref, context)
			broken.append(ref)
	if scope in ["res://", "res://project.godot"]:
		checked += 1
		for ref: Dictionary in _project_settings_references():
			var status := _status(ref)
			if status in ["missing", "not_imported"]:
				ref["file"] = "res://project.godot"
				ref["problem"] = status
				if status == "missing":
					ref["candidates"] = _candidates(ref, context)
				broken.append(ref)
	return {"files": checked, "broken": broken, "outdated": outdated}


func _is_checked(path: String) -> bool:
	var ext := path.get_extension().to_lower()
	return ext in TEXT_RESOURCES or ext in BINARY_RESOURCES or ext in CODE


func _project_files(include_addons: bool) -> Array:
	var out: Array = []
	var dirs: Array = ["res://"]
	while not dirs.is_empty() and out.size() < MAX_FILES:
		var dir_path: String = dirs.pop_back()
		var dir := DirAccess.open(dir_path)
		if dir == null or FileAccess.file_exists(dir_path.path_join(".gdignore")):
			continue
		for d in dir.get_directories():
			var sub := dir_path.path_join(d)
			if d.begins_with(".") or sub == "res://addons/godot_mcp" or (sub == "res://addons" and not include_addons):
				continue
			dirs.append(sub)
		for f in dir.get_files():
			if not f.get_extension().to_lower() in ["import", "uid"]:
				out.append(dir_path.path_join(f))
	out.sort()
	return out


## [{kind, path, uid, type, line}] of one file. `line` is 1-based.
func _references_of(path: String) -> Array:
	var ext := path.get_extension().to_lower()
	var out: Array = []
	if ext in BINARY_RESOURCES:
		if not _is_binary_resource(path):
			_not_read.append(path)
			return out
		for dep in ResourceLoader.get_dependencies(path):
			var parts := dep.split("::")
			var uid := parts[0] if parts[0].begins_with("uid://") else ""
			var target := parts[parts.size() - 1]
			out.append({"kind": "dependency", "path": target, "uid": uid, "type": parts[1] if parts.size() > 2 else ""})
		return out
	if not (ext in TEXT_RESOURCES or ext in CODE):
		return out
	var lines := _lines_to_search(path, ext in TEXT_RESOURCES)
	var quotes := {}
	var code := ""
	var parents := {}  # where the path behind an extends begins
	if ext in CODE:
		code = "\n".join(lines)
		# Most scripts name no file at all. This is much quicker than what follows.
		if not code.contains("://") and _may_load.search(code) == null:
			return out
		# What stands in a comment is not loaded. Everything else keeps its place.
		code = code_without_comments(code, "#" if ext == "gd" else "//")
		lines = code.split("\n")
		quotes = _quotes_of(code, ext)
		out.append_array(_short_references(path, code, quotes))
		for m: RegExMatch in _extends.search_all(code) if ext == "gd" and _may_extend.search(code) != null else []:
			parents[m.get_end()] = true
	var line_start := 0
	var next_start := 0
	var last_head := -1  # the last line that has been looked at
	for i in lines.size():
		var line := lines[i]
		line_start = next_start
		next_start += line.length() + 1
		if ext in TEXT_RESOURCES:
			var tag := _tag.search(line) if line.strip_edges().begins_with("[ext_resource") else null
			if tag == null:
				continue
			var ref := {"kind": "ext_resource", "path": "", "uid": "", "type": "", "line": i + 1}
			for m in _attribute.search_all(tag.get_string()):
				ref[m.get_string(1)] = m.get_string(2).c_unescape()
			out.append(ref)
			last_head = i
			continue
		if not line.contains("://"):
			continue
		for m in _code_path.search_all(line):
			var written := m.get_string(1) if not m.get_string(1).is_empty() else m.get_string(2)
			var raw := m.get_start() > 0 and line[m.get_start() - 1] in ["r", "@"]
			var target := written if raw else written.c_unescape()
			# Only what is handed to one of these is surely a file to load; a plain
			# string may be a key, or name a file the game writes later.
			var loads := _loads.search(line.left(m.get_start()))
			var parent := parents.has(line_start + m.get_start())
			var strict := parent or (quotes.has(line_start + m.get_start()) and loads != null and _other_load.search(line.left(m.get_start())) == null)
			# load("res://level%d.tscn" % i) is put together at run time; a name that
			# is all there is to it may have a % in it.
			strict = strict and (parent or not loads.get_string().contains("(") or _ends_there.search(code.substr(line_start + m.get_end(), 200)) != null)
			if target.begins_with("res://") and not (_names_a_file(target) or (strict and not target.get_extension().is_empty())):
				continue
			var ref := {"kind": "code" if strict else "string", "path": "", "uid": "", "type": "", "line": i + 1}
			ref["uid" if target.begins_with("uid://") else "path"] = target
			if parent:
				ref["as"] = "extends"
			ref["column"] = m.get_start() + 2  # of the path, after the quote
			ref["length"] = written.length()
			out.append(ref)
	if ext in TEXT_RESOURCES and not path in _not_read:
		out.append_array(_references_in_values(path, last_head))
	return out


## Paths in the properties of nodes and resources, such as those of @export_file,
## and in built-in scripts. What they are for is not known, so all are "string".
func _references_in_values(path: String, after_line: int) -> Array:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return []
	if file.get_length() > MAX_FILE_BYTES:
		_values_not_read.append(path)
		return []
	var text := file.get_as_text()
	var out: Array = []
	var line := 0
	var counted := 0
	var start := 0  # of this line
	for m: RegExMatch in _value_path.search_all(text):
		var further := text.count("\n", counted, m.get_start())
		if further > 0:
			line += further
			start = text.rfind("\n", m.get_start()) + 1
		counted = m.get_start()
		if line <= after_line:
			continue
		if text.substr(start, 4) in ["[gd_", "[ext"]:
			continue  # its own UID
		var in_script := m.get_start(1) < 0
		var group := 1 if not in_script else (2 if m.get_start(2) >= 0 else 3)
		var target := m.get_string(group).c_unescape()
		if target.begins_with("res://") and not _names_a_file(target):
			continue
		var ref := {"kind": "string", "path": "", "uid": "", "type": "", "line": line + 1}
		ref["uid" if target.begins_with("uid://") else "path"] = target
		if in_script:
			ref["by_hand"] = "This path stands in a built-in script. Change it there in Godot, and save the scene."
		else:
			ref["column"] = m.get_start(group) - start + 1
			ref["length"] = m.get_string(group).length()
		out.append(ref)
	return out


## Not a folder, and not a path put together at run time.
func _names_a_file(path: String) -> bool:
	return not (path.get_extension().is_empty() or path.contains("%") or path.contains("{") or path.contains("*"))


## Where the string literals of a script begin. A path whose quote is not one of
## them stands in a longer text, such as a help text with an example, or in the {}
## of a C# string: nothing is decided about those without the caller.
func _quotes_of(code: String, ext: String) -> Dictionary:
	var out := {}
	var strings := STRINGS_IN_GDSCRIPT if ext == "gd" else "@\"(?:\"\"|[^\"])*\"|(\"{3,})[\\s\\S]*?\\1|" + STRINGS_IN_CODE
	for m: RegExMatch in RegEx.create_from_string(strings).search_all(code):
		out[m.get_start() + (1 if code[m.get_start()] == "@" else 0)] = true
	return out


## preload("beside.png") and the like, which start at the folder of the file itself,
## and load("folder/file.png"), which starts at res://. `path` is the complete one, `written` what
## stands in the file.
func _short_references(file: String, code: String, quotes: Dictionary) -> Array:
	var out: Array = []
	var ext := file.get_extension().to_lower()
	var ways: Array = []  # [matches, where the paths start]
	match ext:
		"gd": ways = [[resource_loads_in(code, true), "res://"], [_preloads.search_all(code) if code.contains("preload") or _may_extend.search(code) != null else [], file.get_base_dir()]]
		"cs": ways = [[_csharp_loads.search_all(code), "res://"]]
		_: ways = [[_includes.search_all(code), file.get_base_dir()]]
	# What a variable holds is never quite sure.
	var sure := {}
	for m: RegExMatch in resource_loads_in(code, false) if ext == "gd" else []:
		sure[m.get_start()] = true
	for way: Array in ways:
		var line := 1
		var counted := 0
		for m: RegExMatch in way[0]:
			var group := 1 if m.get_start(1) >= 0 else 2
			var written := m.get_string(group)
			if written.is_empty() or written.begins_with("/") or written.get_extension().is_empty():
				continue
			var at := m.get_start(group)
			if at > counted:
				line += code.count("\n", counted, at)
				counted = at
			out.append({
				"kind": "code" if quotes.has(at - 1) and (ext != "gd" or way != ways[0] or sure.has(m.get_start())) else "string", "uid": "", "type": "", "written": written,
				"path": str(way[1]).path_join(path_in_code(code, m, ext == "cs")).simplify_path(),
				"line": line,
				"column": at - code.rfind("\n", at - 1),
				"length": written.length(),
			})
			if group == 2:
				out[-1]["as"] = "extends"
	return out


## Godot writes its mark at the beginning and at the end, so a file that was cut
## off is found as well.
func _is_binary_resource(path: String) -> bool:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null or file.get_length() < 16:
		return false
	var mark := file.get_buffer(4).get_string_from_ascii()
	file.seek_end(-4)
	return mark in ["RSRC", "RSCC"] and file.get_buffer(4).get_string_from_ascii() == mark


func _project_settings_references() -> Array:
	var out: Array = []
	for prop in ProjectSettings.get_property_list():
		var key: String = prop["name"]
		var setting: Variant = ProjectSettings.get_setting(key) if ProjectSettings.has_setting(key) else null
		# Those of the editor name what is written later, and an override file is optional.
		if key.begins_with("editor/") or key == "application/config/project_settings_override":
			continue
		var values: Array = []
		_strings_in(setting, values)
		for written: String in values:
			var value := written.trim_prefix("*")
			if key.begins_with("internationalization/") and value.rfind(":") > 5:
				value = value.left(value.rfind(":"))  # "res://logo_ja.png:ja"
			if not (value.begins_with("res://") or value.begins_with("uid://")) or value.begins_with("res://addons/godot_mcp/"):
				continue
			if value == str(ProjectSettings.property_get_revert(key)) or (key == "audio/buses/default_bus_layout" and value == "res://default_bus_layout.tres"):
				continue  # the default, optional
			var known := key.begins_with("autoload/") or key.get_slice(".", 0) in LOADED_SETTINGS
			if value.begins_with("res://") and not known and not _names_a_file(value):
				continue
			var ref := {"kind": "setting" if known else "string", "setting": key, "type": "", "path": "" if value.begins_with("uid://") else value, "uid": value if value.begins_with("uid://") else ""}
			if not setting is String:
				ref["by_hand"] = "This setting is a list. Change it in Project > Project Settings, or with set_project_setting."
			out.append(ref)
	return out


func _strings_in(value: Variant, into: Array) -> void:
	if value is String or value is StringName:
		into.append(str(value))
	elif value is Array or value is PackedStringArray:
		for one: Variant in value:
			_strings_in(one, into)
	elif value is Dictionary:
		for key: Variant in value:
			_strings_in(key, into)
			_strings_in(value[key], into)


## "" when the UID leads nowhere.
func _uid_path(uid: String) -> String:
	if not uid.begins_with("uid://"):
		return ""
	var id := ResourceUID.text_to_id(uid)
	if id == ResourceUID.INVALID_ID or not ResourceUID.has_id(id):
		return ""
	var path := ResourceUID.get_id_path(id)
	return path if FileAccess.file_exists(path) else ""


func _uid_of(path: String) -> String:
	var id := ResourceLoader.get_resource_uid(path)
	return ResourceUID.id_to_text(id) if id != ResourceUID.INVALID_ID else ""


## ok, outdated (the UID works, the path does not), missing, not_imported
func _status(ref: Dictionary) -> String:
	var path := str(ref["path"])
	var by_uid := _uid_path(str(ref["uid"]))
	if path.contains("::"):
		return "ok"  # a resource inside another file
	if not path.is_empty() and FileAccess.file_exists(path):
		if FileAccess.file_exists(path + ".import") and (not ResourceLoader.exists(path) or _text_of(path + ".import").contains("\nvalid=false")):
			return "not_imported"
		return "ok"
	if not by_uid.is_empty():
		return "outdated" if not path.is_empty() else "ok"
	return "missing"


# ── Candidates ───────────────────────────────────────────────────────────────

func _candidates(ref: Dictionary, context: Dictionary) -> Array:
	var path := str(ref["path"])
	var key := "%s|%s" % [path, ref["uid"]]
	if context["cache"].has(key):
		return context["cache"][key]
	var out: Array = []
	var add := func(to: String, evidence: String, why: String, doubt := "") -> void:
		for c: Dictionary in out:
			if c["path"] == to:
				c["why"] += "; " + why
				if not doubt.is_empty():
					c["doubt"] = doubt
				return
		out.append({"path": to, "evidence": evidence, "why": why})
		if not doubt.is_empty():
			out[-1]["doubt"] = doubt
	if not path.is_empty():
		var git := _git_moves(context)
		var moved := _follow(path, git["renamed"])
		if moved != path and FileAccess.file_exists(moved):
			add.call(moved, "git_rename", "Git recorded this file as renamed in commit %s" % git["commit"].get(path, "?"))
		for same: String in context["by_name"].get(path.get_file().to_lower(), []):
			if same.to_lower() == path.to_lower():
				add.call(same, "letter_case", "Same path, but other upper and lower case letters")
			else:
				add.call(same, "same_name", "Same file name in another folder", _why_another_file(ref, same, git))
		if out.is_empty():
			for name: String in context["by_name"]:
				if name.get_extension() != path.get_extension().to_lower():
					continue
				var likeness := name.get_basename().similarity(path.get_file().get_basename().to_lower())
				if likeness >= 0.75:
					for p: String in context["by_name"][name]:
						add.call(p, "similar_name", "Similar file name")
			out = out.slice(0, 5)
		if git["deleted"].has(path) and out.is_empty():
			out.append({"path": "", "evidence": "git_deleted", "why": "Deleted in commit %s. To get it back: git checkout %s^ -- %s" % [git["deleted"][path], git["deleted"][path], git["prefix"] + path.trim_prefix("res://")]})
	context["cache"][key] = out
	return out


## Many projects have a state.gd or an icon.png in several folders. What says that the
## file of this name is not the one that is gone; "" when nothing does.
func _why_another_file(ref: Dictionary, path: String, git: Dictionary) -> String:
	# One that is moved without its .uid or .import file gets a new UID. Scenes and
	# resources have theirs inside, so there another UID is another file.
	if not path.get_extension().to_lower() in ["tscn", "tres", "scn", "res"] and _follow(ref["path"], git["renamed"]) == path:
		return ""
	var id := ResourceLoader.get_resource_uid(path)
	var wanted := str(ref["uid"])
	if id != ResourceUID.INVALID_ID and not wanted.is_empty():
		return "" if ResourceUID.id_to_text(id) == wanted else "It may be another file: its UID is %s, not %s" % [ResourceUID.id_to_text(id), wanted]
	if git["deleted"].has(ref["path"]):
		return "Git recorded %s as deleted in commit %s, not as moved" % [ref["path"], git["deleted"][ref["path"]]]
	return ""


## One rename may follow another.
func _follow(path: String, renamed: Dictionary) -> String:
	var seen := {}
	while renamed.has(path) and not seen.has(path):
		seen[path] = true
		path = renamed[path]
		if FileAccess.file_exists(path):
			break
	return path


## Renames and deletions in the Git history, as hints. Nothing is changed and
## a project without Git, or without git installed, simply has none.
func _git_moves(context: Dictionary) -> Dictionary:
	if context["git"] != null:
		return context["git"]
	var out := {"renamed": {}, "deleted": {}, "commit": {}, "prefix": ""}
	context["git"] = out
	var root := ProjectSettings.globalize_path("res://")
	var head: Array = []
	if OS.execute("git", ["-C", root, "rev-parse", "--show-prefix"], head) != 0:
		return out
	out["prefix"] = str(head[0]).strip_edges()
	var log: Array = []
	if OS.execute("git", ["-C", root, "-c", "core.quotePath=false", "log", "-n", str(GIT_HISTORY), "-M", "--diff-filter=RD", "--name-status", "--format=commit %h", "--relative"], log) != 0:
		return out
	# Newest first: the first mention of a path is the one that counts. Moves
	# that are not committed yet are found by file name instead.
	var commit := ""
	for line in str(log[0]).split("\n"):
		if line.begins_with("commit "):
			commit = line.trim_prefix("commit ").strip_edges()
			continue
		var parts := line.strip_edges().split("\t")
		if parts.size() < 2:
			continue
		var from := "res://" + parts[1]
		if out["renamed"].has(from) or out["deleted"].has(from):
			continue
		if parts[0].begins_with("R") and parts.size() == 3:
			out["renamed"][from] = "res://" + parts[2]
			out["commit"][from] = commit
		elif parts[0] == "D":
			out["deleted"][from] = commit
	return out


# ── repair_references ────────────────────────────────────────────────────────

func _repair_references(params: Dictionary) -> Dictionary:
	if not await leave_message_queue_flush():
		return error_files_unsettled()
	if params.has("undo"):
		return await _undo(optional_string(params, "undo"))
	var apply := optional_bool(params, "apply", false)
	var only_chosen := params.has("fixes")
	var scope := normalize_project_path(optional_string(params, "path", "res://"))
	if not (DirAccess.dir_exists_absolute(scope) or FileAccess.file_exists(scope)):
		return error_not_found("Path '%s'" % scope)
	var chosen: Array = []
	if params.has("fixes"):
		var guard := require_dictionary_array(params, "fixes")
		if not guard.is_empty():
			return guard
		for fix: Dictionary in params["fixes"]:
			var from := str(fix.get("from", ""))
			var to := normalize_project_path(str(fix.get("to", "")))
			if from.is_empty() or not FileAccess.file_exists(to):
				return error_invalid_params("fixes: each needs from (the path or uid as written) and to (an existing file); got '%s' -> '%s'" % [from, fix.get("to", "")])
			var file := str(fix.get("file", ""))
			chosen.append({"from": from, "to": to, "file": "" if file.is_empty() else normalize_project_path(file), "fits": false})

	var found := _scan(scope, optional_bool(params, "include_addons", false))
	for fix: Dictionary in chosen:
		var paths: Array = []  # preload("a.png") and load("a.png") may be two files
		for ref: Dictionary in found["broken"]:
			if fix["from"] != ref.get("written", "") or not _is_meant(fix, ref) or ref["path"] in paths:
				continue
			# Where another fix names the file itself, that one counts.
			if not fix["file"].is_empty() or not chosen.any(func(other: Dictionary) -> bool: return not other["file"].is_empty() and _is_meant(other, ref)):
				paths.append(ref["path"])
		if paths.size() > 1:
			return error_invalid_params("Nothing was changed: '%s' means different files: %s. Pass one of these as from." % [fix["from"], ", ".join(PackedStringArray(paths))])
	_planned = {}
	_planned_files = 0
	_built_on_read = {}
	var edits := {}  # file -> [{ref, to}]
	var undecided: Array = []
	var utf8 := {}
	var is_utf8 := func(file: String) -> bool:
		if not utf8.has(file):
			utf8[file] = not read_text_checked(file, "text").has("error")
		return utf8[file]
	var reimport: Array = []
	for ref: Dictionary in found["broken"]:
		if ref["problem"] == "not_imported":
			if not only_chosen and not ref["path"] in reimport:
				reimport.append(ref["path"])
			continue
		var to := ""
		var meant: Array = chosen.filter(func(fix: Dictionary) -> bool: return _is_meant(fix, ref))
		if meant.any(func(fix: Dictionary) -> bool: return not fix["file"].is_empty()):  # it says more than one for all files
			for fix: Dictionary in meant:
				fix["beaten"] = true  # looked at only if it fits nowhere else
			meant = meant.filter(func(fix: Dictionary) -> bool: return not fix["file"].is_empty())
		for fix: Dictionary in meant:
			if not to.is_empty() and to != fix["to"]:
				return error_invalid_params("Nothing was changed: two fixes say something different for %s in %s, line %s: %s and %s" % [ref["path"] if not str(ref["path"]).is_empty() else ref["uid"], ref["file"], ref.get("line", "?"), to, fix["to"]])
			to = fix["to"]
			fix["fits"] = true
		if ref.has("by_hand"):
			ref["note"] = ref["by_hand"] if to.is_empty() else "%s The new one: %s" % [ref["by_hand"], to]
			ref.erase("by_hand")
			undecided.append(ref)
			continue
		if to.is_empty() and not only_chosen and ref["kind"] != "string":
			var sure: Array = ref["candidates"].filter(func(c: Dictionary) -> bool: return c["evidence"] in ["git_rename", "letter_case", "same_name"] and not c.has("doubt"))
			# Several candidates, only a vague one, or a string that may not be
			# a reference at all: that is for a person. So is one that would lead
			# a file back to itself.
			if sure.size() == 1 and ref["candidates"].size() == 1 and not _incomplete and not _makes_a_ring(ref, sure[0], edits):
				to = sure[0]["path"]
		if not to.is_empty() and _too_large(ref["file"]):
			ref["note"] = "This file is too large to rewrite here. Change the line in a text editor: %s -> %s" % [ref["path"], to]
			to = ""
		if str(ref["file"]).get_extension().to_lower() in BINARY_RESOURCES:
			ref["note"] = "This file is binary and is not rewritten here. Open it in Godot, choose %s there and save it." % ("the right file" if to.is_empty() else to)
			to = ""
		if not to.is_empty() and not is_utf8.call(ref["file"]):
			ref["note"] = "This file is not UTF-8 text: writing it here would destroy some of its letters. Save it as UTF-8 and call again, or change the line in a text editor: %s -> %s" % [ref["path"], to]
			to = ""
		if to.is_empty():
			undecided.append(ref)
		else:
			if not edits.has(ref["file"]):
				edits[ref["file"]] = []
			edits[ref["file"]].append({"ref": ref, "to": to})
	if not only_chosen:
		for ref: Dictionary in found["outdated"]:
			if ref["kind"] == "ext_resource" and _too_large(ref["file"]):
				ref["note"] = "It still works. This file is too large to rewrite here: saving the scene in Godot updates the path."
				undecided.append(ref)
			elif ref["kind"] == "ext_resource" and not is_utf8.call(ref["file"]):
				ref["note"] = "It still works. This file is not UTF-8 text, so it is not rewritten here."
				undecided.append(ref)
			elif ref["kind"] == "ext_resource":
				if not edits.has(ref["file"]):
					edits[ref["file"]] = []
				edits[ref["file"]].append({"ref": ref, "to": ref["now_at"]})

	var without: Array = chosen.filter(func(fix: Dictionary) -> bool: return not fix["fits"]).map(func(fix: Dictionary) -> Dictionary:
		var one := {"from": fix["from"], "to": fix["to"], "why": "No broken reference to this in %s" % (fix["file"] if not fix["file"].is_empty() else scope)}
		if not fix["file"].is_empty():
			one["file"] = fix["file"]
		if fix["file"] in _not_read:
			one["why"] = "This file could not be looked into: it is damaged, or too large."
		elif fix.has("beaten"):
			one["why"] = "Another fix names the file itself, and that one goes first."
		elif found["outdated"].any(func(ref: Dictionary) -> bool: return _is_meant(fix, ref)):
			one["why"] = "The reference still works by its UID. repair_references without fixes updates the path. In a binary file, opening and saving it in Godot does."
		elif found["broken"].any(func(ref: Dictionary) -> bool: return ref["problem"] == "not_imported" and _is_meant(fix, ref)):
			one["why"] = "The file is there, but its import failed. repair_references without fixes imports it again; get_editor_errors says what is wrong with it."
		return one)
	if not chosen.is_empty() and without.size() == chosen.size():
		return error(-32602, "Nothing was changed. None of the fixes fits: %s" % "; ".join(without.map(func(one: Dictionary) -> String: return "'%s' -> '%s': %s" % [one["from"], one["to"], one["why"]])), {
			"suggestion": "find_broken_references lists what is broken. from is the path or the uid as it is there." \
					+ ("" if _not_read.is_empty() else " Not looked into, because they are damaged or too large: %s." % ", ".join(PackedStringArray(_not_read.slice(0, 20)))) \
					+ (" " + INCOMPLETE_NOTE if _incomplete else ""),
		})

	var out := {"applied": false, "changes": [], "undecided": undecided}
	if not without.is_empty():
		out["fixes_without_effect"] = without
	if _incomplete:
		out["incomplete"] = INCOMPLETE_NOTE
	if not _not_read.is_empty():
		out["not_read"] = _not_read.slice(0, 20)
	var new_texts := {}
	for file: String in edits:
		var change := {"file": file}
		if file == "res://project.godot":
			change["diff"] = "\n".join(edits[file].map(func(e: Dictionary) -> String:
				return "- %s = %s\n+ %s = %s" % [e["ref"]["setting"], ProjectSettings.get_setting(e["ref"]["setting"]), e["ref"]["setting"], _setting_value(e)]))
		else:
			var old_text := _text_of(file)
			if not _still_there(old_text, edits[file]):
				return error_conflict("%s changed while it was looked at" % file, {"suggestion": "Nothing was changed. Call again."})
			new_texts[file] = _edited(old_text, edits[file])
			change["diff"] = _diff(old_text, new_texts[file])
		change["why"] = edits[file].map(func(e: Dictionary) -> String: return _reason(e))
		out["changes"].append(change)
	if not reimport.is_empty():
		out["will_reimport" if not apply else "reimported"] = reimport
	if edits.is_empty() and reimport.is_empty():
		out["next"] = "Nothing to change." if undecided.is_empty() else "Nothing can be decided without you: pass fixes with the candidate you want."
		var with_note := undecided.filter(func(ref: Dictionary) -> bool: return ref.has("note")).size()
		if with_note > 0 and (with_note == undecided.size() or not chosen.is_empty()):
			out["next"] = "Nothing was changed: see the note of each undecided one."
		return success(out)
	if not apply:
		out["next"] = "Nothing has been written. Check the diff, then call again with apply: true."
		if not undecided.is_empty():
			out["next"] += " The undecided ones need fixes: [{from, to}]."
		return success(out)

	var blocked := _blocked(edits.keys())
	if not blocked.is_empty():
		return blocked

	var settings := {}  # key -> {before, after}
	for e: Dictionary in edits.get("res://project.godot", []):
		settings[e["ref"]["setting"]] = {"before": ProjectSettings.get_setting(e["ref"]["setting"]), "after": _setting_value(e)}
	var backup := _make_backup(new_texts, settings)
	if backup.is_empty():
		return error_internal("Cannot write a backup to %s, so nothing was changed" % BACKUP_ROOT)
	for file: String in new_texts:
		# Reading takes the byte order mark away.
		var mark := char(0xFEFF) if FileAccess.get_file_as_bytes(file).slice(0, 3) == PackedByteArray([0xEF, 0xBB, 0xBF]) else ""
		var err := write_file_atomic(file, mark + str(new_texts[file]))
		if err != OK:
			return _rolled_back("Cannot write %s (%s)" % [file, error_string(err)], backup)
	if not settings.is_empty():
		var err := _save_settings(settings, "after")
		if err != OK:
			return _rolled_back("Cannot save project.godot (%s)" % error_string(err), backup)
	out["applied"] = true
	out["undo_id"] = backup
	out["verified"] = await _refresh_and_verify(edits.keys(), reimport)
	var rest: Array = _scan(scope, optional_bool(params, "include_addons", false))["broken"]
	out["still_broken"] = rest.size()
	out["next"] = "repair_references with undo: \"%s\" puts the old files back." % backup
	return success(out)


## An open scene or script with unsaved edits would lose them, or overwrite the
## repair with its next save. Before Godot 4.7 the editor cannot say whether
## there are any, so an open file counts as edited. {} when all is well.
func _blocked(files: Array) -> Dictionary:
	var unsaved: Array = []
	var maybe: Array = []
	var scenes: Variant = get_unsaved_scene_paths()
	var scripts: Variant = get_unsaved_script_paths()
	# Edits whose save failed count as saved in Godot's eyes.
	_prune_failed_scene_saves()
	for file: String in get_protected_unsaved_buffers() + _failed_scene_saves.keys().map(normalize_project_path):
		if file in files:
			unsaved.append(file)
	for file: String in files:
		if file in unsaved:
			continue
		if is_shader_resource_path(file):
			# A tab that only shows an older state of the file gets the new text.
			var shown: TextEdit = shader_editor_tab(file)["text"]
			if shown != null:
				if shown.get_version() != shown.get_saved_version() and shown.text != _text_of(file).replace("\r\n", "\n"):
					unsaved.append(file)
				continue
		var known: Variant = scenes if is_scene_resource_path(file) else scripts
		var open := is_scene_path_open(file) if is_scene_resource_path(file) else is_text_resource_open_in_script_editor(file)
		if known is Array and file in known:
			unsaved.append(file)
		elif open and not known is Array:
			maybe.append(file)
	if not unsaved.is_empty():
		# save_all leaves the shader editor alone while no scene has changes.
		var shaders := " Godot saves a shader of the shader editor when it saves a scene: use save_scene." if unsaved.any(is_shader_resource_path) else ""
		return error_conflict("Unsaved changes in the editor: %s" % ", ".join(unsaved), {"suggestion": "Save them (save_all) or close them, then try again. Nothing was changed.%s" % shaders})
	if not maybe.is_empty():
		return error_conflict("Open in the editor: %s" % ", ".join(maybe), {"suggestion": "This Godot version cannot tell whether they have unsaved changes. Save and close them, then try again. Nothing was changed."})
	return {}


## Would a script become its own parent, a scene part of itself, a shader include
## itself, directly or through others? `edits` are the changes decided so far.
func _makes_a_ring(ref: Dictionary, candidate: Dictionary, edits: Dictionary) -> bool:
	if not _is_built_on(ref):
		# Loading itself is fine when it has been renamed; a name alone says little.
		return candidate["path"] == ref["file"] and candidate["evidence"] == "same_name"
	# Upper and lower case are one on Windows and macOS; on Linux this asks a
	# person once too often.
	for file: String in edits.keys().slice(_planned_files):
		_planned[file.to_lower()] = _planned.get(file.to_lower(), []) + [edits[file]]
	_planned_files = edits.size()
	var seen := {}
	var next: Array = [candidate["path"]]
	while not next.is_empty():
		var file: String = next.pop_back()
		if file.to_lower() == str(ref["file"]).to_lower():
			return true
		if seen.has(file) or not FileAccess.file_exists(file):
			continue
		seen[file] = true
		var built_on: Variant = _built_on(file)
		if built_on == null:
			return true  # nobody knows
		for other: Dictionary in built_on:
			var to: String = other["to"]
			for of_file: Array in [edits[file]] if edits.has(file) else _planned.get(file.to_lower(), []):
				for edit: Dictionary in of_file:
					if str(edit["ref"]["path"]).to_lower() == str(other["path"]).to_lower() and edit["ref"].get("line") == other["line"] and edit["ref"].get("column") == other["column"]:
						if not edits.has(file):  # perhaps another file: follow both
							next.append(to.simplify_path())
						to = edit["to"]
			next.append(to.simplify_path())
	return false


## [{path, to, line, column}] of the files that one is made of, or null when it cannot
## be read. Kept for the whole repair: many files may use the same one.
func _built_on(file: String) -> Variant:
	if _built_on_read.has(file):
		return _built_on_read[file]
	var unread := _not_read.duplicate()
	var references := _references_of(file)
	var readable := _not_read.size() == unread.size()
	_not_read = unread
	var out: Array = []
	for ref: Dictionary in references:
		ref["file"] = file
		if _is_built_on(ref):
			var by_uid := _uid_path(str(ref["uid"]))
			out.append({"path": ref["path"], "to": str(ref["path"]) if by_uid.is_empty() else by_uid, "line": ref.get("line"), "column": ref.get("column")})
	if readable and file.get_extension().to_lower() == "gd":
		var base := _parent_class.search(code_without_comments(_text_of(file), "#"))
		for entry: Dictionary in ProjectSettings.get_global_class_list() if base != null else []:
			if entry["class"] == base.get_string(1):
				out.append({"path": "", "to": entry["path"], "line": null, "column": null})
	_built_on_read[file] = out if readable else null
	return _built_on_read[file]


## Is the file made of what it refers to here: parent script, scene, include?
func _is_built_on(ref: Dictionary) -> bool:
	match str(ref["file"]).get_extension().to_lower():
		"tscn", "scn":
			if ref["kind"] == "string":
				return false  # a door names the next level
			# A binary file may not say the type.
			var path := _uid_path(str(ref["uid"]))
			return ref["type"] == "PackedScene" or (path if not path.is_empty() else str(ref["path"])).get_extension().to_lower() in ["tscn", "scn"]
		"gdshader", "gdshaderinc": return ref["kind"] == "code"
		"gd": return ref.get("as") == "extends"
	return false


## Does a fix of the caller mean this reference?
func _is_meant(fix: Dictionary, ref: Dictionary) -> bool:
	return fix["from"] in [ref["path"], ref["uid"], ref.get("written", "")] and (fix["file"].is_empty() or fix["file"] == ref["file"])


func _reason(e: Dictionary) -> String:
	var ref: Dictionary = e["ref"]
	var from := str(ref["path"]) if not str(ref["path"]).is_empty() else str(ref["uid"])
	if ref.has("now_at"):
		return "%s -> %s: the UID leads there" % [from, e["to"]]
	for c: Dictionary in ref.get("candidates", []):
		if c["path"] == e["to"]:
			return "%s -> %s: %s" % [from, e["to"], c["why"]]
	return "%s -> %s: chosen by you" % [from, e["to"]]


func _setting_value(e: Dictionary) -> String:
	var old := str(ProjectSettings.get_setting(e["ref"]["setting"], ""))
	var uid := _uid_of(e["to"])
	var target: String = uid if old.trim_prefix("*").begins_with("uid://") and not uid.is_empty() else e["to"]
	return ("*" if old.begins_with("*") else "") + target


## Whether every path in a script is still where the scan found it.
func _still_there(text: String, edits: Array) -> bool:
	var lines := text.split("\n")
	for e: Dictionary in edits:
		var ref: Dictionary = e["ref"]
		if not ref.has("column"):
			continue
		if int(ref["line"]) > lines.size():
			return false
		var line := lines[int(ref["line"]) - 1]
		var at := int(ref["column"]) - 1
		var end := at + int(ref["length"])
		if end >= line.length() or not line[at - 1] in ['"', "'"] or line[end] != line[at - 1]:
			return false
		var now := line.substr(at, int(ref["length"]))
		if not now in [ref["path"], ref.get("written", "")] and not now.c_unescape() in [ref["path"], ref["uid"], str(ref.get("written", "")).c_unescape()]:
			return false
	return true


func _edited(text: String, edits: Array) -> String:
	var lines := text.split("\n")
	# From right to left, so that the columns stay true within a line.
	edits = edits.duplicate()
	edits.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return int(a["ref"].get("column", 0)) > int(b["ref"].get("column", 0)))
	for e: Dictionary in edits:
		var ref: Dictionary = e["ref"]
		var i := int(ref["line"]) - 1
		var line := lines[i]
		var to: String = e["to"]
		var uid := _uid_of(to)
		if ref["kind"] == "ext_resource":
			# What stands behind the tag is a remark.
			var tag := _tag.search(line)
			var rest := line.substr(tag.get_end())
			line = tag.get_string()
			if not str(ref["path"]).is_empty():
				line = line.replace('path="%s"' % str(ref["path"]).c_escape(), 'path="%s"' % to.c_escape())
			if not str(ref["uid"]).is_empty():
				# A UID of the lost file would be wrong for the new one.
				line = line.replace(' uid="%s"' % ref["uid"], "" if uid.is_empty() else ' uid="%s"' % uid)
			line += rest
		else:
			var into := to if not str(ref["path"]).is_empty() or uid.is_empty() else uid
			# Only this one: the same text elsewhere on the line may be a key.
			var at := int(ref["column"]) - 1
			var quote := line[at - 1]
			var before := line.left(at)
			var prefix := line[at - 2] if at >= 2 else ""
			if prefix == "@":  # C#: @"..."
				into = into.replace("\"", "\"\"")
			elif prefix != "r" or into.contains(quote) or into.contains("\\"):
				if prefix == "r":  # r"..." cannot hold these
					before = line.left(at - 2) + quote
				into = into.replace("\\", "\\\\").replace(quote, "\\" + quote)
			line = before + into + line.substr(at + int(ref["length"]))
		lines[i] = line
	return "\n".join(lines)


## The changed lines only, with their numbers. Lines are replaced one by one.
func _diff(old_text: String, new_text: String) -> String:
	var a := old_text.split("\n")
	var b := new_text.split("\n")
	var out := PackedStringArray()
	for i in a.size():
		if a[i] != b[i]:
			out.append("@@ line %d @@\n- %s\n+ %s" % [i + 1, a[i].strip_edges(false, true), b[i].strip_edges(false, true)])
	return "\n".join(out)


## Godot reads the changed files again, imports what is new, and every changed
## scene or resource is loaded once to see whether it works now.
func _refresh_and_verify(files: Array, reimport: Array) -> Array:
	await wait_until_files_settled()
	var fs := EditorInterface.get_resource_filesystem()
	for file: String in files:
		if is_shader_resource_path(file):
			show_in_shader_editor(shader_editor_tab(file), _text_of(file))
		if file != "res://project.godot":
			take_in_file(file)
	if not fs.is_scanning():
		fs.scan()
	await wait_for_editor_idle(60.0)
	if not reimport.is_empty():
		await wait_until_files_settled()
		fs.reimport_files(PackedStringArray(reimport))
		await wait_for_editor_idle(60.0)
	var out: Array = []
	for file: String in files + reimport:
		if file == "res://project.godot":
			continue
		var r := {"file": file}
		if file.get_extension().to_lower() == "gd":
			var script := ResourceLoader.load(file, "", ResourceLoader.CACHE_MODE_IGNORE) as GDScript
			# load() returns a script that does not compile as well.
			r["loads"] = script != null and script.reload(true) == OK
		elif file.get_extension().to_lower() == "cs":
			r["loads"] = null
			r["note"] = "Run build_csharp to check it"
		elif _status({"path": file, "uid": ""}) != "ok":
			r["loads"] = false
			r["note"] = "The import failed: see get_editor_errors. The file itself may be damaged."
		else:
			var missing := _references_of(file).filter(func(ref: Dictionary) -> bool: return ref["kind"] != "string" and _status(ref) in ["missing", "not_imported"])
			var resource := ResourceLoader.load(file, "", ResourceLoader.CACHE_MODE_IGNORE) if missing.is_empty() else null
			r["loads"] = resource != null and (not resource is PackedScene or (resource as PackedScene).can_instantiate())
			if not missing.is_empty():
				r["still_missing"] = missing.map(func(ref: Dictionary) -> String: return ref["path"])
		if is_scene_path_open(file):
			# The import took a while: somebody may have gone on working in it.
			var unsaved: Variant = get_unsaved_scene_paths()
			r["reloaded_in_editor"] = unsaved is Array and not file in unsaved
			if r["reloaded_in_editor"]:
				var not_reloaded := await SceneTabs.reload(file, editor_plugin)
				r["reloaded_in_editor"] = not_reloaded.is_empty()
				if not r["reloaded_in_editor"]:
					r["note"] = "The editor still has the scene from before. %s. Open any other scene, then call reload_scene_from_path with this one." % not_reloaded
			else:
				r["note"] = "The scene is open in the editor, perhaps with new changes, so it was not reloaded there. Saving it would overwrite the file: close the tab and open it again."
		elif is_shader_resource_path(file):
			var tab := shader_editor_tab(file)
			if tab["open"]:
				r["reloaded_in_editor"] = tab["text"] != null and (tab["text"] as TextEdit).text == _text_of(file).replace("\r\n", "\n")
				if not r["reloaded_in_editor"]:
					r["note"] = "The shader editor shows another text. Saving a scene would write that into the file: close the shader there without saving."
		elif is_text_resource_open_in_script_editor(file):
			# The reload is for every open script, also for one whose save failed
			# and whose text is nowhere but in the editor.
			var protected := get_protected_unsaved_buffers()
			r["reloaded_in_editor"] = protected.is_empty() and reload_script_editor_buffers()
			if not protected.is_empty():
				r["note"] = "The editor still shows the old text: a reload would lose the unsaved edits in %s. Save them, then call reload_open_scripts." % ", ".join(PackedStringArray(protected))
		out.append(r)
	return out


# ── Backup ───────────────────────────────────────────────────────────────────

## Copies the files as they are. project.godot is kept as single settings, so
## an undo does not take back what else has changed there since.
func _make_backup(new_texts: Dictionary, settings: Dictionary) -> String:
	var id := Time.get_datetime_string_from_system(true).replace(":", "").replace("-", "")
	while DirAccess.dir_exists_absolute(BACKUP_ROOT.path_join(id)):
		id += "b"
	var dir := BACKUP_ROOT.path_join(id)
	if DirAccess.make_dir_recursive_absolute(dir) != OK:
		return ""
	if not FileAccess.file_exists(BACKUP_ROOT.path_join(".gitignore")):
		write_file_atomic(BACKUP_ROOT.path_join(".gitignore"), "*\n")
	var files: Array = []
	for file: String in new_texts:
		if DirAccess.copy_absolute(file, dir.path_join("%d.bak" % files.size())) != OK:
			return ""
		files.append({"path": file, "repaired_md5": str(new_texts[file]).md5_text()})
	if write_file_atomic(dir.path_join("backup.json"), JSON.stringify({"files": files, "settings": settings}, "\t")) != OK:
		return ""
	return id


func _read_backup(id: String) -> Dictionary:
	if not id.is_valid_filename():
		return {}
	var data: Variant = JSON.parse_string(_text_of(BACKUP_ROOT.path_join(id).path_join("backup.json")))
	return data if data is Dictionary else {}


## Sets one side of {key: {before, after}} and saves; on failure everything is
## as it was.
func _save_settings(settings: Dictionary, to: String) -> Error:
	var now := {}
	for key: String in settings:
		now[key] = ProjectSettings.get_setting(key)
		ProjectSettings.set_setting(key, settings[key][to])
	var err := ProjectSettings.save()
	# save() says OK for a read-only file as well: look at what is there.
	var written := ConfigFile.new()
	if err == OK:
		err = written.load("res://project.godot")
	if err == OK:
		for key: String in settings:
			if str(written.get_value(key.get_slice("/", 0), key.substr(key.find("/") + 1), "")) != str(settings[key][to]):
				err = ERR_FILE_CANT_WRITE
	for key: String in settings:
		if err != OK:
			ProjectSettings.set_setting(key, now[key])
		else:
			_last_written["res://project.godot#" + key] = var_to_str(ProjectSettings.get_setting(key))
	return err


## The files that could not be put back.
func _restore(backup: Dictionary, id: String) -> Array:
	var failed: Array = []
	for i in (backup["files"] as Array).size():
		var path: String = backup["files"][i]["path"]
		var saved := BACKUP_ROOT.path_join(id).path_join("%d.bak" % i)
		if FileAccess.file_exists(path) and FileAccess.get_md5(path) == FileAccess.get_md5(saved):
			continue
		# The file as it is steps aside until the old one is in its place: a full
		# disk or a locked file must not leave half a file, or none.
		var mark := "%d_%d" % [OS.get_process_id(), Time.get_ticks_usec()]
		var copy := "%s.mcp_old_%s" % [path, mark]
		var aside := "%s.mcp_aside_%s" % [path, mark]
		if DirAccess.copy_absolute(saved, copy) == OK and FileAccess.get_md5(copy) == FileAccess.get_md5(saved):
			if not FileAccess.file_exists(path) or DirAccess.rename_absolute(path, aside) == OK:
				if DirAccess.rename_absolute(copy, path) == OK:
					if FileAccess.file_exists(aside):
						DirAccess.remove_absolute(aside)
				elif FileAccess.file_exists(aside):
					DirAccess.rename_absolute(aside, path)
		if FileAccess.file_exists(copy):
			DirAccess.remove_absolute(copy)
		if FileAccess.get_md5(path) != FileAccess.get_md5(saved):
			failed.append(path)
	return failed


func _rolled_back(what: String, id: String) -> Dictionary:
	var failed := _restore(_read_backup(id), id)
	if failed.is_empty():
		return error_internal("%s. Everything was put back." % what)
	return error_internal("%s. These files could not be put back: %s. Their old text is in %s (backup.json says which is which)." % [what, ", ".join(PackedStringArray(failed)), BACKUP_ROOT.path_join(id)])


func _undo(id: String) -> Dictionary:
	var backup := _read_backup(id)
	if backup.is_empty():
		return error_not_found("Backup '%s'" % id, "Backups are the folders in %s." % BACKUP_ROOT)
	var files: Array = backup["files"].map(func(f: Dictionary) -> String: return f["path"])
	var lost: Array = range(files.size()).filter(func(i: int) -> bool: return not FileAccess.file_exists(BACKUP_ROOT.path_join(id).path_join("%d.bak" % i)))
	if not lost.is_empty():
		return error_internal("The backup is incomplete (no copy of %s), so nothing was changed." % ", ".join(lost.map(func(i: int) -> String: return files[i])))
	var edited: Array = []
	for i in files.size():
		# A file that is as before already: from an undo that stopped half-way.
		if _text_of(files[i]).md5_text() != backup["files"][i]["repaired_md5"] and FileAccess.get_md5(files[i]) != FileAccess.get_md5(BACKUP_ROOT.path_join(id).path_join("%d.bak" % i)):
			edited.append(files[i])
	if not edited.is_empty():
		return error_conflict("Changed since the repair: %s" % ", ".join(PackedStringArray(edited)), {"suggestion": "An undo would take back those changes too, so nothing was changed. The old files are in %s." % BACKUP_ROOT.path_join(id)})
	var settings: Dictionary = backup["settings"]
	var set_since: Array = settings.keys().filter(func(key: String) -> bool: return not str(ProjectSettings.get_setting(key, "")) in [str(settings[key]["after"]), str(settings[key]["before"])])
	if not set_since.is_empty():
		return error_conflict("Project settings changed since the repair: %s" % ", ".join(set_since), {"suggestion": "An undo would take back those changes too, so nothing was changed. The old values are in %s." % BACKUP_ROOT.path_join(id).path_join("backup.json")})
	var blocked := _blocked(files)
	if not blocked.is_empty():
		return blocked
	if not settings.is_empty():
		var err := _save_settings(settings, "before")
		if err != OK:
			return error_internal("Cannot save project.godot (%s). Nothing was changed." % error_string(err))
	var failed := _restore(backup, id)
	if not failed.is_empty():
		return error_internal("Could not put back: %s. The others are as before. Their old text is in %s; this undo can be repeated." % [", ".join(PackedStringArray(failed)), BACKUP_ROOT.path_join(id)])
	for path: String in files:
		_last_written[path] = FileAccess.get_sha256(path)
	var restored := files.duplicate()
	for key: String in settings:
		restored.append("project.godot: " + key)
	return success({"restored": restored, "verified": await _refresh_and_verify(files, [])})


## Does every bracket and every "name = " have its other side?
func _is_complete(properties: String) -> bool:
	var bare := _texts.sub(properties, "0", true).strip_edges()
	return bare.count("(") == bare.count(")") and bare.count("[") == bare.count("]") and bare.count("{") == bare.count("}") and not bare.ends_with("=") and not bare.ends_with(",")


func _text_of(path: String) -> String:
	var file := FileAccess.open(path, FileAccess.READ)
	return file.get_as_text() if file != null else ""


func _too_large(path: String) -> bool:
	if path == "res://project.godot":
		return false  # written by Godot, not line by line
	var file := FileAccess.open(path, FileAccess.READ)
	return file != null and file.get_length() > MAX_FILE_BYTES


## What to look at in one file: all of a script, and of a scene or resource the
## part before its own content, which is where the external resources are.
func _lines_to_search(path: String, only_head: bool) -> PackedStringArray:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null or (not only_head and file.get_length() > MAX_FILE_BYTES):
		_not_read.append(path)
		return PackedStringArray()
	if not only_head:
		return file.get_as_text().split("\n")
	var out := PackedStringArray()
	var head := ""  # the first tag, which says what the file is
	var whole := true
	while not file.eof_reached():
		var line := file.get_line()
		out.append(line)
		if not line.strip_edges().begins_with("["):
			if head.is_empty() and not (line.strip_edges().is_empty() or line.strip_edges().begins_with(";")):
				break
			continue
		var tag := line.strip_edges(true, false)
		var more := 0
		while _tag.search(tag) == null and not file.eof_reached() and more < 100:
			line = file.get_line()
			out.append(line)
			tag += "\n" + line
			more += 1
		# A reference over several lines is not read here.
		if _tag.search(tag) == null or (more > 0 and tag.begins_with("[ext_resource")):
			whole = false
			break
		if head.is_empty():
			head = tag
			if not (tag.begins_with("[gd_scene") or tag.begins_with("[gd_resource")):
				whole = false
				break
		elif not tag.begins_with("[ext_resource"):
			break
	# The rest is not read. A file that was cut off may end within a tag or a string.
	# A resource has its own section behind those of the others it uses.
	if whole and file.get_length() <= MAX_FILE_BYTES:
		var text := FileAccess.get_file_as_string(path)
		var tags := _any_tag.search_all(text)
		if not tags.is_empty():
			var end := text.substr((tags[-1] as RegExMatch).get_start())
			whole = not end.begins_with("\"") and _tag.search(end) != null and _is_complete(end)
		if head.begins_with("[gd_resource"):
			whole = whole and tags.any(func(m: RegExMatch) -> bool: return m.get_string().strip_edges() == "[resource")
	if not whole or head.is_empty():
		_not_read.append(path)
		return PackedStringArray()
	return out
