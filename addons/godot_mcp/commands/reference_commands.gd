@tool
extends "res://addons/godot_mcp/commands/base_command.gd"

## Broken references: files that scenes, resources, scripts and project.godot
## point to and that are not there (moved, renamed or deleted outside Godot).
##
## find_broken_references only reads. repair_references shows a diff first and
## writes only with apply: true. It never picks between several candidates:
## a UID is proof, a Git rename or an equal file name is only a hint.

const BACKUP_ROOT := "res://.godot_mcp/backups"
const TEXT_RESOURCES := ["tscn", "tres"]
const BINARY_RESOURCES := ["scn", "res"]
const CODE := ["gd", "cs", "gdshader", "gdshaderinc"]
const MAX_FILE_BYTES := 8 * 1024 * 1024
const MAX_FILES := 20000
const INCOMPLETE_NOTE := "The project has more files than are looked at (%d). Candidates may be missing, so nothing is decided by file name alone." % MAX_FILES
const GIT_HISTORY := 500  # commits searched for renames

var _not_read: Array = []  # files the last scan could not look into
var _incomplete := false  # the last scan stopped at MAX_FILES
var _header := RegEx.create_from_string("^\\[ext_resource\\b.*\\]\\s*$")
var _attribute := RegEx.create_from_string("\\b(type|path|uid)=\"((?:[^\"\\\\]|\\\\.)*)\"")
var _loads := RegEx.create_from_string("(\\b(load|preload|Load|load_threaded_request|change_scene_to_file|ChangeSceneToFile)(<[\\w.]+>)?\\(|^\\s*(class_name\\s+\\w+\\s+)?extends|^\\s*#include)\\s*$")
var _code_path := RegEx.create_from_string("\"((?:res|uid)://(?:[^\"\\\\\\n]|\\\\.)*)\"|'((?:res|uid)://(?:[^'\\\\\\n]|\\\\.)*)'")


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
		out["not_read_means"] = "These files could not be opened, or are too large to look into. Nothing is known about their references."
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
		for dep in ResourceLoader.get_dependencies(path):
			var parts := dep.split("::")
			var uid := parts[0] if parts[0].begins_with("uid://") else ""
			var target := parts[parts.size() - 1]
			out.append({"kind": "dependency", "path": target, "uid": uid, "type": parts[1] if parts.size() > 2 else ""})
		return out
	if not (ext in TEXT_RESOURCES or ext in CODE):
		return out
	var lines := _lines_to_search(path, ext in TEXT_RESOURCES)
	var comment := "#" if ext == "gd" else "//"
	for i in lines.size():
		var line := lines[i]
		if ext in TEXT_RESOURCES:
			if _header.search(line) == null:
				continue
			var ref := {"kind": "ext_resource", "path": "", "uid": "", "type": "", "line": i + 1}
			for m in _attribute.search_all(line):
				ref[m.get_string(1)] = m.get_string(2).c_unescape()
			out.append(ref)
			continue
		if not line.contains("://") or line.strip_edges().begins_with(comment):
			continue
		for m in _code_path.search_all(line):
			var written := m.get_string(1) if not m.get_string(1).is_empty() else m.get_string(2)
			var target := written.c_unescape()
			# A folder, or a path put together at run time, is not a file.
			if target.begins_with("res://") and (target.get_extension().is_empty() or target.contains("%") or target.contains("{") or target.contains("*")):
				continue
			# Only what is handed to one of these is surely a file to load; a plain
			# string may be a key, or name a file the game writes later.
			var strict := _loads.search(line.left(m.get_start())) != null
			var ref := {"kind": "code" if strict else "string", "path": "", "uid": "", "type": "", "line": i + 1}
			ref["uid" if target.begins_with("uid://") else "path"] = target
			ref["column"] = m.get_start() + 2  # of the path, after the quote
			ref["length"] = written.length()
			out.append(ref)
	return out


func _project_settings_references() -> Array:
	var out: Array = []
	for prop in ProjectSettings.get_property_list():
		var key: String = prop["name"]
		if not (key.begins_with("autoload/") or key in ["application/run/main_scene", "application/config/icon", "audio/buses/default_bus_layout", "gui/theme/custom"]):
			continue
		var value := str(ProjectSettings.get_setting(key, "")).trim_prefix("*")
		if not (value.begins_with("res://") or value.begins_with("uid://")) or value.begins_with("res://addons/godot_mcp/"):
			continue
		if key == "audio/buses/default_bus_layout" and value == "res://default_bus_layout.tres":
			continue  # the default, optional
		out.append({"kind": "setting", "setting": key, "type": "", "path": "" if value.begins_with("uid://") else value, "uid": value if value.begins_with("uid://") else ""})
	return out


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
	var add := func(to: String, evidence: String, why: String) -> void:
		for c: Dictionary in out:
			if c["path"] == to:
				c["why"] += "; " + why
				return
		out.append({"path": to, "evidence": evidence, "why": why})
	if not path.is_empty():
		var git := _git_moves(context)
		var moved := _follow(path, git["renamed"])
		if moved != path and FileAccess.file_exists(moved):
			add.call(moved, "git_rename", "Git recorded this file as renamed in commit %s" % git["commit"].get(path, "?"))
		for same: String in context["by_name"].get(path.get_file().to_lower(), []):
			if same.to_lower() == path.to_lower():
				add.call(same, "letter_case", "Same path, but other upper and lower case letters")
			else:
				add.call(same, "same_name", "Same file name in another folder")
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
	await leave_message_queue_flush()
	if params.has("undo"):
		return await _undo(optional_string(params, "undo"))
	var apply := optional_bool(params, "apply", false)
	var only_chosen := params.has("fixes")
	var scope := normalize_project_path(optional_string(params, "path", "res://"))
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
			chosen.append({"from": from, "to": to, "file": str(fix.get("file", ""))})

	var found := _scan(scope, optional_bool(params, "include_addons", false))
	var edits := {}  # file -> [{ref, to}]
	var undecided: Array = []
	var reimport: Array = []
	for ref: Dictionary in found["broken"]:
		if ref["problem"] == "not_imported":
			if not only_chosen and not ref["path"] in reimport:
				reimport.append(ref["path"])
			continue
		var to := ""
		for fix: Dictionary in chosen:
			if fix["from"] in [ref["path"], ref["uid"]] and (fix["file"].is_empty() or fix["file"] == ref["file"]):
				to = fix["to"]
		if to.is_empty() and not only_chosen and ref["kind"] != "string":
			var sure: Array = ref["candidates"].filter(func(c: Dictionary) -> bool: return c["evidence"] in ["git_rename", "letter_case", "same_name"])
			# Several candidates, only a vague one, or a string that may not be
			# a reference at all: that is for a person.
			if sure.size() == 1 and ref["candidates"].size() == 1 and not _incomplete:
				to = sure[0]["path"]
		if not to.is_empty() and _too_large(ref["file"]):
			ref["note"] = "This file is too large to rewrite here. Change the line in a text editor: %s -> %s" % [ref["path"], to]
			to = ""
		if to.is_empty() or str(ref["file"]).get_extension().to_lower() in BINARY_RESOURCES:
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
			elif ref["kind"] == "ext_resource":
				if not edits.has(ref["file"]):
					edits[ref["file"]] = []
				edits[ref["file"]].append({"ref": ref, "to": ref["now_at"]})

	var out := {"applied": false, "changes": [], "undecided": undecided}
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
		var err := write_file_atomic(file, new_texts[file])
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
		var known: Variant = scenes if is_scene_resource_path(file) else scripts
		var open := is_scene_path_open(file) if is_scene_resource_path(file) else is_text_resource_open_in_script_editor(file)
		if known is Array and file in known:
			unsaved.append(file)
		elif open and not known is Array:
			maybe.append(file)
	if not unsaved.is_empty():
		return error_conflict("Unsaved changes in the editor: %s" % ", ".join(unsaved), {"suggestion": "Save them (save_all) or close them, then try again. Nothing was changed."})
	if not maybe.is_empty():
		return error_conflict("Open in the editor: %s" % ", ".join(maybe), {"suggestion": "This Godot version cannot tell whether they have unsaved changes. Save and close them, then try again. Nothing was changed."})
	return {}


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
		if not line.substr(at, int(ref["length"])).c_unescape() in [ref["path"], ref["uid"]]:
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
			if not str(ref["path"]).is_empty():
				line = line.replace('path="%s"' % str(ref["path"]).c_escape(), 'path="%s"' % to.c_escape())
			if not str(ref["uid"]).is_empty():
				# A UID of the lost file would be wrong for the new one.
				line = line.replace(' uid="%s"' % ref["uid"], "" if uid.is_empty() else ' uid="%s"' % uid)
		else:
			var into := to if not str(ref["path"]).is_empty() or uid.is_empty() else uid
			# Only this one: the same text elsewhere on the line may be a key.
			var at := int(ref["column"]) - 1
			var quote := line[at - 1]
			line = line.left(at) + into.replace("\\", "\\\\").replace(quote, "\\" + quote) + line.substr(at + int(ref["length"]))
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
	var fs := EditorInterface.get_resource_filesystem()
	for file: String in files:
		if file != "res://project.godot":
			fs.update_file(file)
	if not fs.is_scanning():
		fs.scan()
	await wait_for_editor_idle(60.0)
	if not reimport.is_empty():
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
			var missing := _references_of(file).filter(func(ref: Dictionary) -> bool: return _status(ref) in ["missing", "not_imported"])
			var resource := ResourceLoader.load(file, "", ResourceLoader.CACHE_MODE_IGNORE) if missing.is_empty() else null
			r["loads"] = resource != null and (not resource is PackedScene or (resource as PackedScene).can_instantiate())
			if not missing.is_empty():
				r["still_missing"] = missing.map(func(ref: Dictionary) -> String: return ref["path"])
		if is_scene_path_open(file):
			# The import took a while: somebody may have gone on working in it.
			var unsaved: Variant = get_unsaved_scene_paths()
			r["reloaded_in_editor"] = unsaved is Array and not file in unsaved
			if r["reloaded_in_editor"]:
				EditorInterface.reload_scene_from_path(file)
			else:
				r["note"] = "The scene is open in the editor, perhaps with new changes, so it was not reloaded there. Saving it would overwrite the file: close the tab and open it again."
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
	if err != OK:
		for key: String in settings:
			ProjectSettings.set_setting(key, now[key])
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
	var restored := files.duplicate()
	for key: String in settings:
		restored.append("project.godot: " + key)
	return success({"restored": restored, "verified": await _refresh_and_verify(files, [])})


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
	while not file.eof_reached():
		var line := file.get_line()
		if line.begins_with("[node") or line.begins_with("[sub_resource") or line.begins_with("[resource"):
			break
		out.append(line)
	return out
