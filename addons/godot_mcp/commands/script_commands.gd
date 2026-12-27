@tool
extends "res://addons/godot_mcp/commands/base_command.gd"

const CSharp := preload("res://addons/godot_mcp/commands/csharp_commands.gd")
const LineDiff := preload("res://addons/godot_mcp/utils/line_diff.gd")

const KNOWN_TEXTS := 400

## The text of a script as an AI client last read or wrote it: "client path" -> text.
## A whole new text from it is written over what it knows, not over what it has not seen.
static var _known_texts := {}

## For who only wants to know whether a script compiles: the reasons may take
## seconds to get.
var without_reasons := false


func get_commands() -> Dictionary:
	return {
		"list_scripts": _list_scripts,
		"read_script": _read_script,
		"create_script": _create_script,
		"edit_script": _edit_script,
		"attach_script": _attach_script,
		"get_open_scripts": _get_open_scripts,
		"validate_script": _validate_script,
		"close_script": _close_script,
		"reload_open_scripts": _reload_open_scripts,
	}


func _guard_script_file_path(path: String, operation: String) -> Dictionary:
	var ext := path.get_extension().to_lower()
	if ext in ["gd", "cs"]:
		return {}
	return error(
		-32602,
		"%s only supports script files (.gd, .cs): %s" % [operation, normalize_project_path(path)],
		{
			"path": normalize_project_path(path),
			"extension": ext,
			"suggestion": "Use scene commands for .tscn/.scn files and shader commands for shader resources.",
		}
	)


func _list_scripts(params: Dictionary) -> Dictionary:
	var path: String = normalize_project_path(optional_string(params, "path", "res://"))
	var recursive: bool = optional_bool(params, "recursive", true)
	var blocked := guard_folder(path)
	if not blocked.is_empty():
		return blocked

	var scripts: Array = []
	_find_scripts(path, recursive, scripts)

	return success({"scripts": scripts, "count": scripts.size()})


func _find_scripts(path: String, recursive: bool, scripts: Array) -> void:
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
			if recursive:
				_find_scripts(full_path, recursive, scripts)
		elif file_name.get_extension() in ["gd", "cs", "gdshader"]:
			var info := {"path": full_path, "type": file_name.get_extension()}
			# Get basic file info
			var file := FileAccess.open(full_path, FileAccess.READ)
			if file:
				info["size"] = file.get_length()
				if file_name.get_extension() == "cs":
					# C#: the class declaration, wherever it is in the file.
					var m := RegEx.create_from_string("\\bclass\\s+([A-Za-z_][A-Za-z0-9_]*)\\s*(?::\\s*([A-Za-z_][A-Za-z0-9_.]*))?").search(file.get_as_text())
					if m:
						info["class_name"] = m.get_string(1)
						if not m.get_string(2).is_empty():
							info["extends"] = m.get_string(2)
					file.close()
					scripts.append(info)
					file_name = dir.get_next()
					continue
				if file_name.get_extension() == "gd":
					info.merge(_class_and_base(file.get_as_text()))
				file.close()
			scripts.append(info)

		file_name = dir.get_next()

	dir.list_dir_end()


## {class_name, extends} as far as a GDScript declares them: at its beginning,
## together or in any order, between comments and annotations such as @tool.
static func _class_and_base(code: String) -> Dictionary:
	var out := {}
	var annotation := RegEx.create_from_string("^@\\w+\\s*(?:\\((?:#[^\\n]*+|[^\"'#)]|\"[^\"]*\"|'[^']*')*\\))?\\s*")
	var declaration := RegEx.create_from_string("^(class_name|extends)\\s+((?:\"[^\"]*\"|'[^']*'|[\\w.])+)\\s*;?\\s*")
	var rest := code.replace("\\\r\n", " ").replace("\\\n", " ").strip_edges()
	while not rest.is_empty():
		if rest.begins_with("#"):
			var end := rest.find("\n")
			if end == -1:
				break
			rest = rest.substr(end).strip_edges()
			continue
		var m := annotation.search(rest)
		if m == null:
			m = declaration.search(rest)
			if m == null:
				break  # the first other statement
			if not out.has(m.get_string(1)):
				out[m.get_string(1)] = m.get_string(2)
		rest = rest.substr(m.get_end())
	return out


## `reader` comes from the MCP server, one for each AI client. Without it nothing is noted.
static func known_text(params: Dictionary, path: String) -> Variant:
	return _known_texts.get("%s %s" % [params.get("reader", ""), path])


static func remember_text(params: Dictionary, path: String, text: String) -> void:
	if str(params.get("reader", "")).is_empty():
		return
	var key := "%s %s" % [params["reader"], path]
	_known_texts.erase(key)  # so that it is the newest one
	_known_texts[key] = text
	if _known_texts.size() > KNOWN_TEXTS:
		_known_texts.erase(_known_texts.keys()[0])


func _read_script(params: Dictionary) -> Dictionary:
	var result := require_string(params, "path")
	if result[1] != null:
		return result[1]
	var path: String = result[0]

	if not FileAccess.file_exists(path):
		return error_not_found("Script '%s'" % path)

	var read := read_text_checked(path, "a script")
	if read.has("error"):
		return read
	var content: String = read["text"]
	var line_count := content.count("\n") + 1
	remember_text(params, normalize_project_path(path), content)

	var payload := {
		"path": path,
		"content": content,
		"line_count": line_count,
		"size": content.length(),
	}
	var shown: Variant = get_script_buffer_text(path)
	if shown is String and (shown as String).replace("\r\n", "\n") != content.replace("\r\n", "\n"):
		payload["editor_has_other_text"] = true
		payload["note"] = "This is the text in the file. The script editor shows another one: changes that are not saved, or an older state of the file."
	return success(payload)


func _create_script(params: Dictionary) -> Dictionary:
	var result := require_string(params, "path")
	if result[1] != null:
		return result[1]
	var path: String = result[0]
	var path_guard := _guard_script_file_path(path, "create_script")
	if not path_guard.is_empty():
		return path_guard

	var content: String = optional_string(params, "content", "")
	var base_class: String = optional_string(params, "extends", "Node")
	var class_name_str: String = optional_string(params, "class_name", "")
	var force: bool = optional_bool(params, "force", false)

	var guard := guard_text_resource_write(path, force)
	if not guard.is_empty():
		return guard
	if FileAccess.file_exists(path) and not force:
		return error_conflict("'%s' exists already. Nothing was changed." % path, {
			"suggestion": "Change it with edit_script, or pass force=true to replace the whole file.",
		})
	var blocked := guard_writable(path)
	if not blocked.is_empty():
		return blocked
	# Only reachable while the file is open when force=true bypassed the guard.
	var open_in_editor := is_text_resource_open_in_script_editor(path)

	var is_csharp := path.get_extension().to_lower() == "cs"
	var csharp_class := path.get_file().get_basename()
	var csharp_warnings: Array = []
	if is_csharp:
		# Godot finds a C# script's class by the file name: the class has to be
		# called exactly like the file, so a different class_name is refused.
		if not csharp_class.is_valid_identifier():
			return error_invalid_params("A C# script's file name is its class name, so it must be a valid C# identifier: %s" % path.get_file())
		if not class_name_str.is_empty() and class_name_str != csharp_class:
			return error_invalid_params("Godot requires a C# class to have the same name as its file: class %s cannot live in %s. Name the file %s.cs, or leave class_name out." % [class_name_str, path.get_file(), class_name_str])
		if not content.is_empty():
			var re := RegEx.create_from_string("\\bpartial\\s+class\\s+%s\\b" % csharp_class)
			if re.search(content) == null:
				csharp_warnings.append("The content does not declare `public partial class %s`. Godot only finds a C# script whose class has the file's name and is partial (and derives from a Godot class)." % csharp_class)

	# Generate template if no content provided
	if content.is_empty() and is_csharp:
		content = "using Godot;\n\npublic partial class %s : %s\n{\n    public override void _Ready()\n    {\n    }\n}\n" % [csharp_class, base_class]
	elif content.is_empty():
		var lines: PackedStringArray = []
		if not class_name_str.is_empty():
			lines.append("class_name %s" % class_name_str)
		lines.append("extends %s" % base_class)
		lines.append("")
		lines.append("")
		lines.append("func _ready() -> void:")
		lines.append("\tpass")
		lines.append("")
		content = "\n".join(lines)

	# Ensure directory exists
	var dir_path := path.get_base_dir()
	if not DirAccess.dir_exists_absolute(dir_path):
		DirAccess.make_dir_recursive_absolute(dir_path)

	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return error_internal("Cannot create script: %s" % error_string(FileAccess.get_open_error()))

	file.store_string(content)
	file.close()

	# Prove the write instead of assuming it; see base_command.gd.
	var verify := verify_text_write(path, content, "create_script")
	if not verify.is_empty():
		return verify
	watch_text_persistence(path, content.md5_text(), "create_script")
	remember_text(params, normalize_project_path(path), content)

	var payload := {"path": path, "created": true}
	if is_csharp:
		var project: Dictionary = CSharp.ensure_csharp_project(self)
		if project.has("error"):
			csharp_warnings.append("%s. Create the C# solution in the editor (Project > Tools > C# > Create C# solution)." % project["error"])
		elif not (project.get("created", []) as Array).is_empty():
			payload["csharp_project_created"] = project["created"]
		payload["class_name"] = csharp_class
		payload["next_step"] = "Run build_csharp: the class only exists for Godot (attach_script, play_scene) after the project is built."
		if not CSharp.is_dotnet_editor():
			csharp_warnings.append("This editor is not a Godot .NET build: it cannot load or run C# scripts. Open the project with the .NET version of Godot.")
		if not csharp_warnings.is_empty():
			payload["warnings"] = csharp_warnings
	if open_in_editor:
		await _sync_open_editor_buffer(path, payload)

	# The compiler does not mind a class_name that two files declare; the project
	# then uses one of them.
	var taken_by := "" if is_csharp else _class_name_taken_by(path, content)
	# So that the next script can use this one's class_name right away.
	if not class_name_str.is_empty() and not is_csharp:
		var declared := str(_class_and_base(content).get("class_name", ""))
		if declared != class_name_str:
			payload["warning"] = "class_name '%s' was NOT used: the content was written as it is, and it %s. Add the line 'class_name %s' to it if the class is needed." % [class_name_str, "has no class_name" if declared.is_empty() else "says class_name %s" % declared, class_name_str]
	if taken_by.is_empty():
		# Godot would lose it during its look through the project.
		await _wait_for_scan()
		take_in_file(path)
	await _reload_script(path, false)
	if not taken_by.is_empty():
		payload["valid"] = false
		payload["message"] = "The file was written, but its class_name is taken by %s. Choose another name with edit_script, or delete the other file if this one replaces it." % taken_by
	elif not is_csharp:
		await _report_compile(path, payload, "valid", "The file was written, but the script does not compile. Correct it with edit_script, or create what it refers to.")

	return success(payload)


func _edit_script(params: Dictionary) -> Dictionary:
	var result := require_string(params, "path")
	if result[1] != null:
		return result[1]
	var path: String = result[0]
	var path_guard := _guard_script_file_path(path, "edit_script")
	if not path_guard.is_empty():
		return path_guard

	if not FileAccess.file_exists(path):
		return error_not_found("Script '%s'" % path)

	var force: bool = optional_bool(params, "force", false)
	var guard := guard_values(params, {"start_line": TYPE_INT, "end_line": TYPE_INT, "insert_at_line": TYPE_INT})
	if guard.is_empty():
		guard = guard_text_resource_write(path, force)
	if not guard.is_empty():
		return guard
	# Only reachable while the file is open when force=true bypassed the guard.
	var open_in_editor := is_text_resource_open_in_script_editor(path)

	# The read-modify-write section runs exclusively per file path: several
	# MCP sessions can ride the same editor at once (each through its own
	# server port), and two overlapping edits on one file interleave into a
	# silently lost update.
	var written: Dictionary = await run_path_serialized(path, _edit_script_write.bind(path, params))
	if written.has("error"):
		return written
	var write_result: Dictionary = written.get("result", {})

	var changes_made: int = write_result.get("changes_made", 0)
	if changes_made == 0:
		return success({"path": path, "changes_made": 0, "message": "The file has this text already, so nothing was written."})

	# The write was verified against disk before this response was built;
	# without that check a success answer only meant store_string() was
	# called, not that the file kept the content.
	var payload := {"path": path, "changes_made": changes_made, "disk_verified": true}
	if write_result.has("places_changed"):
		payload["places_changed"] = write_result["places_changed"]
	if write_result.has("inserted_at_line"):
		payload["inserted_at_line"] = write_result["inserted_at_line"]
		payload["note"] = "The file has only %d lines: the text was put at its end." % write_result["inserted_at_line"]
	if write_result.has("replaced_lines"):
		payload["replaced_lines"] = write_result["replaced_lines"]
	if write_result.get("lines_moved_by", 0) != 0:
		payload["lines_moved_by"] = write_result["lines_moved_by"]
		payload["line_numbers"] = "The lines below this edit have other numbers now: add lines_moved_by to those you read before, or read the file again."
	var indent_warning: String = write_result.get("indent_warning", "")
	if not indent_warning.is_empty():
		payload["indentation_warning"] = indent_warning

	if open_in_editor:
		await _sync_open_editor_buffer(path, payload)

	# Reload the script resource so the editor picks up changes immediately
	await _reload_script(path)

	# A C# file is checked by compiling the project, which takes seconds, so it
	# is not done on every edit.
	if path.get_extension().to_lower() == "cs":
		payload["next_step"] = "Run build_csharp (or validate_script on this file) to compile the C# project and get its errors."
		return success(payload)

	# Report immediately if the edit left the file unparseable. Writing blindly
	# is how a bad edit stays invisible until something else fails much later.
	await _report_compile(path, payload, "valid_after_edit", "The edit was written, but the file no longer parses. Review it or edit again.")

	return success(payload)


## Read-modify-write part of edit_script, executed via run_path_serialized so
## concurrent edits to the same file are ordered. Returns
## success({"changes_made": int, "indent_warning": String}) or an error
## dictionary, following the same shape as every other handler.
func _edit_script_write(path: String, params: Dictionary) -> Dictionary:
	var way := _edit_way(params)
	if way.has("error"):
		return way

	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return error_internal("Cannot read script: %s" % error_string(FileAccess.get_open_error()))
	var bytes := file.get_buffer(file.get_length())
	file.close()
	var original := bytes.get_string_from_utf8()
	if way["way"] != "content":
		var without_mark := bytes.slice(3) if bytes.slice(0, 3) == PackedByteArray([0xEF, 0xBB, 0xBF]) else bytes
		if original.to_utf8_buffer() != without_mark:
			return error_invalid_params("'%s' is not UTF-8 text, so some of its letters would be destroyed. Nothing was changed. Save it as UTF-8 first, or replace the whole file with 'content'." % path)

	# Work on plain line ends and write the file's own ones back. A file that
	# mixes both kinds is left as it is.
	var windows_ends := original.count("\r\n")
	var one_kind := windows_ends == 0 or windows_ends == original.count("\n")
	var content := original.replace("\r\n", "\n") if one_kind else original

	var changes_made := 1
	var places := 1
	var inserted_at := -1
	var replaced_lines: PackedStringArray = []
	match way["way"]:
		"replacements":
			var replaced := _apply_replacements(content, params["replacements"], one_kind)
			if replaced.has("error"):
				return replaced
			content = replaced["content"]
			changes_made = (params["replacements"] as Array).size()
			places = replaced["places"]

		# 1-based inclusive line range
		"range":
			if not params.has("start_line"):
				return error_invalid_params("start_line is required when end_line is provided")
			var start_line: int = optional_int(params, "start_line")
			var end_line: int = optional_int(params, "end_line", start_line)
			var lines := content.split("\n")
			if start_line < 1:
				return error_invalid_params("start_line must be >= 1")
			if end_line < start_line:
				return error_invalid_params("end_line must be >= start_line")
			if start_line > lines.size():
				return error_invalid_params("start_line is beyond the end of the file")
			if end_line > lines.size():
				return error_invalid_params("end_line is beyond the end of the file")

			var new_lines := _with_line_ends(str(params["content"]), original, one_kind).split("\n")
			var start_index := start_line - 1
			replaced_lines = lines.slice(start_index, end_line)
			for _i in range(end_line - start_line + 1):
				lines.remove_at(start_index)
			for i in range(new_lines.size()):
				lines.insert(start_index + i, new_lines[i])
			content = "\n".join(lines)

		"insert":
			var lines := content.split("\n")
			var line_num := optional_int(params, "insert_at_line")
			if line_num < 0:
				return error_invalid_params("Nothing was changed. insert_at_line counts from 0 (before the first line), it cannot be %d" % line_num)
			if line_num > lines.size():
				inserted_at = lines.size()
				line_num = lines.size()
			lines.insert(line_num, _with_line_ends(str(params["text"]), original, one_kind))
			content = "\n".join(lines)

		"content":
			content = str(params["content"])

	if one_kind and windows_ends > 0 and way["way"] != "content":
		content = content.replace("\n", "\r\n")
	var file_path := normalize_project_path(path)
	if way["way"] == "content" and not optional_bool(params, "force", false):
		var known: Variant = known_text(params, file_path)
		var undone := _undone_changes(known, original, content) if known is String else ""
		if not undone.is_empty():
			return error_conflict("Nothing was written. '%s' was changed since you last read or wrote it with these tools: by a person, by another AI, or by you with another tool. Your text would undo that change. %s" % [path, undone], {
				"suggestion": "Read it again with read_script and put the change into your text, or change only some lines with replacements. force=true writes your text as it is.",
			})
	# After a part of the file was written, a change that the client has not seen is still unseen.
	var knows_all: bool = way["way"] == "content" or is_same(known_text(params, file_path), original)
	if content == original:
		if knows_all:
			remember_text(params, file_path, content)
		return success({"changes_made": 0, "indent_warning": ""})

	var blocked := guard_writable(path)
	if not blocked.is_empty():
		return blocked
	var indent_warning := _indentation_mismatch_warning(original, content)

	# Write back
	file = FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return error_internal("Cannot write script: %s" % error_string(FileAccess.get_open_error()))

	file.store_string(content)
	file.close()

	# Prove the write instead of assuming it: report an error, with md5
	# evidence, when the file on disk does not hold what was just written.
	var verify := verify_text_write(path, content, "edit_script")
	if not verify.is_empty():
		return verify
	watch_text_persistence(path, content.md5_text(), "edit_script")
	if knows_all:
		remember_text(params, file_path, content)

	var out := {"changes_made": changes_made, "indent_warning": indent_warning}
	if places != changes_made:
		out["places_changed"] = places
	if inserted_at >= 0:
		out["inserted_at_line"] = inserted_at
	# Line numbers come from an earlier look at the file, and after another edit they
	# may mean other lines: the caller has to see which ones are gone.
	if way["way"] == "range":
		out["replaced_lines"] = replaced_lines
	if way["way"] in ["range", "insert"]:
		out["lines_moved_by"] = content.count("\n") - original.count("\n")
	return success(out)


## What a whole new text would undo of a change that its writer has not seen: lines that
## go away, and lines that were taken out and come back. "" when the new text has the
## change in it. Empty lines and spaces at the end of a line do not count.
static func _undone_changes(known: String, now: String, wanted: String) -> String:
	if known == now:
		return ""
	var texts: Array = [known, now, wanted].map(func(text: String) -> PackedStringArray:
		var lines := PackedStringArray()
		for line in text.split("\n"):
			if not line.strip_edges().is_empty():
				lines.append(line.strip_edges(false, true))
		return lines)
	var gone := PackedStringArray()
	var back := PackedStringArray()
	var written := LineDiff.changes(texts[1], texts[2])
	for theirs: Array in LineDiff.changes(texts[0], texts[1]):
		var taken_out: PackedStringArray = texts[0].slice(theirs[0], theirs[1])
		for ours: Array in written:
			for i in range(maxi(theirs[2], ours[0]), mini(theirs[3], ours[1])):
				gone.append(texts[1][i])
			# Where they put other lines in the place, those say it.
			if theirs[2] == theirs[3] and ours[0] <= theirs[2] and theirs[2] <= ours[1]:
				for line: String in texts[2].slice(ours[2], ours[3]):
					if line in taken_out:
						back.append(line)
	var out := PackedStringArray()
	for one: Array in [["These lines would be lost", gone], ["These lines, which were taken out, would come back", back]]:
		var lines := Array(one[1]).map(func(line: String) -> String: return "'%s'" % line.strip_edges().left(100))
		if not lines.is_empty():
			out.append("%s: %s%s." % [one[0], ", ".join(PackedStringArray(lines.slice(0, 5))), " and %d more" % (lines.size() - 5) if lines.size() > 5 else ""])
	return " ".join(out)


## Which way of editing the parameters ask for: {way} or an error. Two ways in
## one call are refused: one of them would be dropped. Empty values count as not
## given, because some clients fill in every parameter.
func _edit_way(params: Dictionary) -> Dictionary:
	var given := func(key: String) -> bool: return not str(params.get(key, "") if params.get(key) != null else "").is_empty()
	var ranged: bool = optional_int(params, "start_line") > 0 or optional_int(params, "end_line") > 0
	var replacements: Variant = params.get("replacements")
	if replacements is Array and not (replacements as Array).is_empty():
		if given.call("content") or given.call("text") or ranged:
			return error_invalid_params("Nothing was changed. 'replacements' work on the whole file and cannot be combined with content, text, start_line or end_line. Make two calls, or put more of the surrounding text into 'search'.")
		return {"way": "replacements"}
	if given.call("content") and params.has("insert_at_line"):
		return error_invalid_params("Nothing was changed. insert_at_line takes the new lines in 'text'; 'content' replaces the whole file (or the lines start_line to end_line).")
	if given.call("content") and given.call("text"):
		return error_invalid_params("Nothing was changed. Pass 'content' (replaces) or insert_at_line with 'text' (inserts), not both.")
	if params.has("insert_at_line") and params.has("text"):
		if ranged:
			return error_invalid_params("Nothing was changed. insert_at_line inserts and start_line/end_line replace. Pass one of them.")
		return {"way": "insert"}
	if params.has("content") and not params.has("insert_at_line") and not replacements is Array or given.call("content"):
		if given.call("text"):
			return error_invalid_params("Nothing was changed. 'text' belongs to insert_at_line.")
		return {"way": "range" if params.has("start_line") or params.has("end_line") else "content"}
	if given.call("text"):
		return error_invalid_params("Nothing was changed. 'text' needs insert_at_line. To replace lines, pass start_line and end_line with 'content'.")
	if params.has("insert_at_line"):
		return error_invalid_params("Nothing was changed. insert_at_line needs the new lines in 'text'.")
	if ranged:
		return error_invalid_params("Nothing was changed. start_line and end_line need the new lines in 'content'.")
	return error_invalid_params("Nothing was changed. Pass replacements (a list of {search, replace}), content (the whole file, or with start_line and end_line the new lines), or insert_at_line with text.")


## New text with the line ends the file has: plain ones while we work on it, or,
## in a file that mixes both kinds, the Windows ones.
func _with_line_ends(text: String, original: String, one_kind: bool) -> String:
	var plain := text.replace("\r\n", "\n")
	return plain if one_kind or not original.contains("\r\n") else plain.replace("\n", "\r\n")


## All replacements, one after the other, or an error that names every one that
## cannot be made. {content, places}
func _apply_replacements(content: String, replacements: Array, one_kind: bool) -> Dictionary:
	var problems: Array[String] = []
	var places := 0
	for i in replacements.size():
		var entry: Dictionary = replacements[i] if replacements[i] is Dictionary else {}
		var search := str(entry.get("search", ""))
		var replace := str(entry.get("replace", ""))
		var name := "Replacement %d: " % (i + 1)
		if search.is_empty():
			problems.append(name + "'search' is empty")
			continue
		if entry.get("regex", false):
			var regex := RegEx.new()
			if one_kind:
				search = search.replace("\r\n", "\n")
			if regex.compile(search) != OK:
				problems.append(name + "the regular expression '%s' cannot be read" % search.left(200))
				continue
			var found := regex.search_all(content).size()
			if found == 0:
				problems.append(name + "the regular expression '%s' matches nothing" % search.left(200))
				continue
			var template := _regex_template(replace.replace("\r\n", "\n") if one_kind else replace, regex)
			if template["error"] != "":
				problems.append(name + template["error"])
				continue
			var after := regex.sub(content, template["text"], true)
			# Godot returns nothing when it cannot do the replacement.
			if after.is_empty() and not content.is_empty():
				problems.append(name + "it would leave the file empty")
				continue
			content = after
			places += found
			continue
		if one_kind:
			search = search.replace("\r\n", "\n")
			replace = replace.replace("\r\n", "\n")
		elif not content.contains(search):
			search = search.replace("\r\n", "\n").replace("\n", "\r\n")
			replace = replace.replace("\r\n", "\n").replace("\n", "\r\n")
		var lines := _lines_with(content, search)
		if lines.is_empty():
			problems.append(name + "'%s' is not in the file%s" % [search.left(200), _similar_line(content, search)])
			continue
		if lines.size() > 1 and not entry.get("replace_all", false):
			problems.append(name + "'%s' is in the file %d times (line %s). Put more of the surrounding text into 'search', or pass replace_all=true in this replacement" % [
				search.left(200), lines.size(), ", ".join(PackedStringArray(lines.slice(0, 20)))])
			continue
		content = content.replace(search, replace)
		places += lines.size()
	if not problems.is_empty():
		return error_invalid_params("Nothing was changed. %s." % ". ".join(PackedStringArray(problems)))
	return {"content": content, "places": places}


## The replacement as RegEx.sub() wants it. In GDScript a "$" mostly means a node
## ($Player, $"UI/Bar"), and one that is not understood there would empty the whole
## text. So only $1, ${1}, and a name that the expression has are references, "$$"
## is a "$" as before, and any other "$" stands for itself. {text, error}
func _regex_template(replace: String, regex: RegEx) -> Dictionary:
	var reference := RegEx.create_from_string("\\$(?:\\$|(\\d+)|\\{(\\w+)\\}|(\\w+))?")
	var names := regex.get_names()
	var text := ""
	var at := 0
	for found in reference.search_all(replace):
		text += replace.substr(at, found.get_start() - at)
		at = found.get_end()
		var key := found.get_string(1) + found.get_string(2) + found.get_string(3)
		if key.is_valid_int():
			if int(key) > regex.get_group_count():
				return {"text": "", "error": "'replace' uses %s, but the regular expression has %d groups. Write $$ for a dollar sign" % [found.get_string(), regex.get_group_count()]}
			text += found.get_string()
		elif found.get_string() == "$$" or key in names:
			text += found.get_string()
		else:
			text += "$" + found.get_string()
	return {"text": text + replace.substr(at), "error": ""}


## The line numbers at which a text begins.
func _lines_with(content: String, search: String) -> Array[String]:
	var out: Array[String] = []
	var at := content.find(search)
	var line := 1
	var counted := 0
	while at >= 0:
		if at > counted:
			line += content.count("\n", counted, at)
			counted = at
		out.append(str(line))
		at = content.find(search, at + search.length())
	return out


## Where the searched text may be meant: ". Similar: line 12: ..."
func _similar_line(content: String, search: String) -> String:
	var wanted := ""
	for line in search.split("\n"):
		wanted = line.strip_edges()
		if not wanted.is_empty():
			break
	var best := ""
	var best_score := 0.6
	var lines := content.split("\n")
	for i in lines.size():
		var score := lines[i].strip_edges().similarity(wanted)
		if score > best_score:
			best_score = score
			best = ". Similar: line %d: '%s'" % [i + 1, lines[i].rstrip("\r").left(200)]
	return best


## Flags an edit whose indentation style differs from the file's own.
##
## edit_script writes content verbatim — it never reindents — so when a caller
## supplies a snippet indented differently from the surrounding file, the file
## silently ends up mixed or wrongly nested. Reported as a warning rather than
## a refusal, since a deliberate reindent is legitimate.
func _indentation_mismatch_warning(before: String, after: String) -> String:
	var before_style := _detect_indent_style(before)
	var after_style := _detect_indent_style(after)
	if before_style.is_empty() or after_style.is_empty() or before_style == after_style:
		return ""
	return "This file was indented with %s but the new content uses %s. edit_script writes content verbatim and never reindents, so mixed indentation here is what the caller supplied." % [
		before_style, after_style
	]


## Returns "tabs", "N spaces", or "" when there is nothing to go on.
func _detect_indent_style(text: String) -> String:
	var tab_lines := 0
	var smallest_space_indent := 0
	var space_lines := 0
	for line in text.split("\n"):
		if line.is_empty() or line.strip_edges().is_empty():
			continue
		if line.begins_with("\t"):
			tab_lines += 1
			continue
		var spaces := 0
		while spaces < line.length() and line[spaces] == " ":
			spaces += 1
		if spaces > 0:
			space_lines += 1
			if smallest_space_indent == 0 or spaces < smallest_space_indent:
				smallest_space_indent = spaces
	if tab_lines == 0 and space_lines == 0:
		return ""
	if tab_lines >= space_lines:
		return "tabs"
	return "%d spaces" % smallest_space_indent


## After a verified force-write to a script that is open in the script editor,
## brings the editor buffer back in line with disk (ScriptEditor
## .reload_open_files, Godot 4.7+) so the stale buffer does not linger and
## trigger a "files changed on disk" prompt. Adds editor_buffer_reloaded to
## `payload`, based on comparing the buffer text with the file, not on having
## asked for a reload. Older versions cannot reload it: the payload gets a
## warning when the tab shows something else than the file.
##
## Two cases measured on 4.7.2 need care:
## - A buffer with unsaved edits is never reloaded. Saving it later would
##   overwrite what was just written, so that is reported, not hidden.
## - Godot notices a changed file by its modification time, which has
##   one-second resolution. A second write within the same second as the
##   previous one (edit_script twice in a row) is not picked up. In that case
##   wait for the clock to pass the file's timestamp, rewrite the identical
##   bytes so the timestamp moves, and reload again.
func _sync_open_editor_buffer(path: String, payload: Dictionary) -> void:
	# reload_open_files() reloads EVERY open script, and a buffer holding edits
	# from a failed save is reported clean by Godot, so any such buffer (this
	# file's or another's) would be reloaded over. Skip the reload entirely.
	var protected := get_protected_unsaved_buffers()
	if not protected.is_empty():
		payload["editor_buffer_reloaded"] = false
		if protected.has(normalize_project_path(path)):
			payload["editor_buffer_unsaved"] = true
		payload["editor_buffer_warning"] = "Script editor buffers were not reloaded because these still hold edits from a failed save, and a reload would discard them: %s. Save them (save_all) or discard them (close_script with discard_unsaved=true), then call reload_open_scripts." % ", ".join(PackedStringArray(protected))
		return
	if not reload_script_editor_buffers():
		# Before Godot 4.7 a tab cannot be reloaded from here.
		if not _editor_buffer_matches_disk(path):
			payload["editor_buffer_reloaded"] = false
			payload["editor_buffer_warning"] = "The script editor still shows the old text of this file, and saving it there would undo this change. Close its tab without saving and open the script again."
		return
	var still_unsaved: Variant = is_script_unsaved_in_editor(path)
	if still_unsaved is bool and still_unsaved:
		payload["editor_buffer_reloaded"] = false
		payload["editor_buffer_unsaved"] = true
		payload["editor_buffer_warning"] = "The script editor holds unsaved edits for this file, so Godot kept that buffer instead of reloading it. Saving it in the editor (or save_all) will overwrite what was just written to disk. Use close_script with discard_unsaved=true to drop the buffer, then reopen the file."
		return
	if _editor_buffer_matches_disk(path):
		payload["editor_buffer_reloaded"] = true
		return

	# Same-second rewrite: let the timestamp advance, then touch the file.
	var waited := 0.0
	while int(Time.get_unix_time_from_system()) <= FileAccess.get_modified_time(path) and waited < 1.5:
		await get_tree().create_timer(0.1).timeout
		waited += 0.1
	var touched: Dictionary = await run_path_serialized(path, _rewrite_same_content.bind(path))
	# Re-check after the awaits above: another session may have hit a failed
	# save meanwhile, and this reload is global.
	var protected_now := get_protected_unsaved_buffers()
	if not protected_now.is_empty():
		payload["editor_buffer_reloaded"] = false
		payload["editor_buffer_warning"] = "Script editor buffers were not reloaded because these still hold edits from a failed save, and a reload would discard them: %s." % ", ".join(PackedStringArray(protected_now))
		return
	if not touched.has("error"):
		reload_script_editor_buffers()
	var synced := _editor_buffer_matches_disk(path)
	payload["editor_buffer_reloaded"] = synced
	if not synced:
		payload["editor_buffer_warning"] = "The file on disk is correct, but the script editor still shows older text for it. Call reload_open_scripts, or close_script and reopen the file, before editing it in the editor."


## Rewrites a file with exactly the bytes it already holds, only to move its
## modification time forward. Runs under run_path_serialized; skips (and
## reports an error) if the file cannot be read or written.
func _rewrite_same_content(path: String) -> Dictionary:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return error_internal("Cannot read '%s'" % path)
	var content := file.get_as_text()
	file.close()
	file = FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return error_internal("Cannot write '%s'" % path)
	file.store_string(content)
	file.close()
	var verify := verify_text_write(path, content, "editor buffer sync", false)
	if not verify.is_empty():
		return verify
	return success({})


## True when the script editor's buffer for `path` holds the same text as the
## file on disk (line endings ignored). False when it differs or the script
## is not open.
func _editor_buffer_matches_disk(path: String) -> bool:
	var buffer: Variant = get_script_buffer_text(path)
	if buffer == null:
		return false
	var disk_text := FileAccess.get_file_as_string(path).replace("\r\n", "\n")
	return (buffer as String).replace("\r\n", "\n") == disk_text


## Closes a script tab in the script editor (ScriptEditor.close_file, Godot
## 4.7+). close_file discards unsaved buffer edits without asking (measured on
## 4.7.2), so a modified buffer is refused unless discard_unsaved=true.
func _close_script(params: Dictionary) -> Dictionary:
	var result := require_string(params, "path")
	if result[1] != null:
		return result[1]
	var path := normalize_project_path(result[0])
	var path_guard := _guard_script_file_path(path, "close_script")
	if not path_guard.is_empty():
		return path_guard
	var discard_unsaved: bool = optional_bool(params, "discard_unsaved", false)

	var script_editor := EditorInterface.get_script_editor()
	if script_editor == null or not script_editor.has_method("close_file"):
		return error_requires_godot("close_script", "4.7")

	# Resolve the path the editor itself uses, so a differently-cased alias
	# on a case-insensitive filesystem still names the open tab.
	var editor_path := ""
	var open_paths: Array = []
	for open_resource in script_editor.get_open_scripts():
		if open_resource is Resource:
			var open_path := normalize_project_path((open_resource as Resource).resource_path)
			open_paths.append(open_path)
			if editor_path.is_empty() and paths_match(open_path, path):
				editor_path = (open_resource as Resource).resource_path
	if editor_path.is_empty():
		return error_not_found(
			"Script '%s' in the script editor" % path,
			"It is not open. Use get_open_scripts to list open scripts. Open: %s" % [", ".join(open_paths)]
		)

	var unsaved_state: Variant = is_script_unsaved_in_editor(editor_path)
	# Also compare the buffer with disk: after a failed save Godot reports
	# the script clean while its edits exist only in this buffer.
	var was_unsaved: bool = (unsaved_state is bool and unsaved_state) or get_buffers_differing_from_disk().has(normalize_project_path(editor_path))
	if was_unsaved and not discard_unsaved:
		return error_conflict(
			"Refusing to close '%s': its script editor buffer has unsaved changes" % path,
			{
				"path": path,
				"unsaved_scripts": get_unsaved_script_paths(),
				"suggestion": "Call save_all (scripts=true) to keep the changes first, or pass discard_unsaved=true to close and lose them.",
			}
		)

	var err: int = script_editor.call("close_file", editor_path)
	if err != OK:
		return error_internal("close_file('%s') failed: %s" % [editor_path, error_string(err)])
	return success({"path": path, "closed": true, "discarded_unsaved": was_unsaved})


## Reloads the script editor's open buffers from disk (ScriptEditor
## .reload_open_files, Godot 4.7+). Buffers with unsaved edits are kept as
## they are, which the response lists so nothing is silently assumed synced.
func _reload_open_scripts(params: Dictionary) -> Dictionary:
	var unsaved_before: Variant = get_unsaved_script_paths()
	var script_editor := EditorInterface.get_script_editor()
	if script_editor == null or not script_editor.has_method("reload_open_files"):
		return error_requires_godot("reload_open_scripts", "4.7")
	# Edits left behind by a failed save are no longer flagged as modified,
	# so Godot would reload over them. Refuse unless the caller opts in.
	var protected := get_protected_unsaved_buffers()
	if not protected.is_empty() and not optional_bool(params, "discard_unsaved", false):
		return error_conflict(
			"Refusing to reload: these buffers hold edits whose save failed, and reloading would replace them with the older disk contents",
			{
				"unsaved_after_failed_save": protected,
				"suggestion": "Fix the save problem (e.g. a read-only file) and call save_all, or pass discard_unsaved=true to reload anyway and lose those edits.",
			}
		)
	if not reload_script_editor_buffers():
		return error_requires_godot("reload_open_scripts", "4.7")
	var open_scripts: Array = []
	for open_resource in EditorInterface.get_script_editor().get_open_scripts():
		if open_resource is Resource and not (open_resource as Resource).resource_path.is_empty():
			open_scripts.append(normalize_project_path((open_resource as Resource).resource_path))
	# reload_open_files() only starts Godot's own disk check: with
	# "auto reload scripts on external change" off it opens a confirmation
	# dialog and keeps the old buffer. Measure the result instead of assuming.
	await get_tree().process_frame
	var kept_unsaved: Array = unsaved_before if unsaved_before is Array else []
	var not_reloaded: Array = []
	for pair: Dictionary in get_open_script_editor_pairs():
		var p: String = pair["path"]
		if p.is_empty() or p.contains("::") or kept_unsaved.has(normalize_project_path(p)) or kept_unsaved.has(p):
			continue
		if not _editor_buffer_matches_disk(p):
			not_reloaded.append(normalize_project_path(p))
	var payload := {"reloaded": not_reloaded.is_empty(), "open_scripts": open_scripts}
	if not kept_unsaved.is_empty():
		payload["kept_unsaved"] = kept_unsaved
		payload["note"] = "Buffers listed in kept_unsaved have unsaved edits, so Godot did not reload them from disk."
	if not not_reloaded.is_empty():
		payload["not_reloaded"] = not_reloaded
		payload["suggestion"] = "These buffers still differ from disk. Godot may be showing a reload confirmation dialog (Editor Settings > Text Editor > Behavior > Files > Auto Reload Scripts on External Change is off); answer it or enable that setting."
	return success(payload)


## Force-reload a script so the editor reflects disk changes immediately.
func _reload_script(path: String, take_in := true) -> void:
	# First, trigger a filesystem scan so Godot knows the file changed
	var settled := await files_settled(true)
	if take_in and get_editor_busy_state()["busy"]:
		_take_in_later(path)  # a look that runs already may have passed it
	elif settled:
		EditorInterface.get_resource_filesystem().scan()

	# A script that is in memory already keeps its old text unless it is told.
	if ResourceLoader.exists(path):
		var script = load(path)
		if script is GDScript:
			ScriptRefresh.read({script: FileAccess.get_file_as_string(path)}, open_scene_roots(), true)
		elif script is Script:
			script.reload(true)

	# If the script is open in the script editor, the reload above updates it.
	# But we also need to notify the editor to refresh its error indicators.
	EditorInterface.get_script_editor().notification(Control.NOTIFICATION_VISIBILITY_CHANGED)


## The other script that declares the class_name of this text, or "".
func _class_name_taken_by(path: String, content: String) -> String:
	var found := RegEx.create_from_string("(?m)^[ \\t]*class_name[ \\t]+(\\w+)").search(content)
	if found == null:
		return ""
	for global_class: Dictionary in ProjectSettings.get_global_class_list():
		var other := str(global_class.get("path", ""))
		if global_class.get("class", "") == found.get_string(1) and not paths_match(other, path) and FileAccess.file_exists(other):
			return other
	return ""


func _wait_for_scan() -> void:
	await files_settled()
	await get_tree().process_frame
	await files_settled(true, 2000)


## Puts into an answer whether the script compiles, and its errors if not.
func _report_compile(path: String, payload: Dictionary, key: String, message: String) -> void:
	var check := await _validate_script({"path": path})
	var result: Dictionary = check.get("result", {})
	# While Godot looks through the project, a class_name that has just been
	# written is not known yet.
	var files := EditorInterface.get_resource_filesystem()
	if result.get("valid") == false and files.is_scanning():
		await _wait_for_scan()
		check = await _validate_script({"path": path})
		result = check.get("result", {})
	if result.get("valid") is bool:
		payload[key] = result["valid"]
		if result["valid"]:
			_scripts_changed = true  # scripts that needed it may compile now
	if result.get("valid") == false:
		payload["message"] = message
		if result.has("parse_errors"):
			payload["parse_errors"] = result["parse_errors"]


func _attach_script(params: Dictionary) -> Dictionary:
	var result := require_string(params, "node_path")
	if result[1] != null:
		return result[1]
	var node_path: String = result[0]

	var result2 := require_string(params, "script_path")
	if result2[1] != null:
		return result2[1]
	var script_path: String = result2[0]

	var root := get_edited_root()
	if root == null:
		return error_no_scene()

	var node := find_node_by_path(node_path)
	if node == null:
		return error_not_found("Node '%s'" % node_path, "Use get_scene_tree to see available nodes")

	if not FileAccess.file_exists(script_path):
		return error_not_found("Script '%s'" % script_path)

	if script_path.get_extension().to_lower() == "cs" and not CSharp.is_dotnet_editor():
		return error(-32602, "This editor is not a Godot .NET build, so it cannot attach or run C# scripts: %s. Open the project with the .NET version of Godot." % script_path)

	var blocked := guard_saved_with_scene(node)
	if not blocked.is_empty():
		return blocked

	var script := load(script_path) as Script
	if script == null:
		return error_invalid_params("'%s' is not a script that Godot can load" % script_path)
	if script is GDScript and (script as GDScript).source_code != FileAccess.get_file_as_string(script_path):
		await _reload_script(script_path)
		if not is_instance_valid(node) or not node.is_inside_tree():
			return error_conflict("Nothing was attached: the node was removed, or its scene closed, while Godot read the script again.")

	var base_type := script.get_instance_base_type()
	if script_path.get_extension().to_lower() == "cs" and str(base_type).is_empty():
		# A C# script only gets its class (and base type) once the project's
		# assembly contains it. Attached before that, the node keeps a script
		# that does nothing and the game reports it missing.
		return error(-32602, "The C# class in %s is not in the built assembly yet (or its class name differs from the file name, or it does not derive from a Godot class). Run build_csharp, fix any errors, then attach again." % script_path, {
			"script_path": script_path,
			"suggestion": "build_csharp",
		})
	if not str(base_type).is_empty() and not node.is_class(base_type):
		return error(-32602, "%s extends %s, but node %s is a %s. Attach it to a %s (or a subclass), or change the script's base class." % [script_path, base_type, node.name, node.get_class(), base_type])

	var old_script: Variant = node.get_script()

	var undo_redo := get_undo_redo()
	undo_redo.create_action("MCP: Attach script to %s" % node.name)
	undo_redo.add_do_method(node, "set_script", script)
	undo_redo.add_undo_method(node, "set_script", old_script)
	# set_script() forgets the values of the exported variables. As when a script is
	# dropped on the node in Godot, those that the new one has, too, are kept.
	var dropped := {}
	if old_script is Script and old_script != script:
		var wanted := {}
		for info in script.get_script_property_list():
			wanted[info["name"]] = info
		# Not the node's list: that has no mark for them while the game does not run.
		for info in (old_script as Script).get_script_property_list():
			if not (info["usage"] & PROPERTY_USAGE_SCRIPT_VARIABLE and info["usage"] & PROPERTY_USAGE_STORAGE):
				continue
			var variable: String = info["name"]
			var value: Variant = node.get(variable)
			if ValueParser.is_same_value(value, (old_script as Script).get_property_default_value(variable)):
				continue
			# Lists of their own: a setter may change the one that it gets.
			var copy := func(of: Variant) -> Variant:
				if of is Array or of is Dictionary:
					return of.duplicate(true)
				return of.duplicate() if typeof(of) > TYPE_ARRAY else of
			undo_redo.add_undo_property(node, variable, copy.call(value))
			var there: Dictionary = wanted.get(variable, {})
			if there.get("type") == info["type"] and (not info["type"] in [TYPE_OBJECT, TYPE_ARRAY, TYPE_DICTIONARY] or there["hint_string"] == info["hint_string"]):
				undo_redo.add_do_property(node, variable, copy.call(value))
			else:
				dropped[variable] = ValueParser.serialize_value(value)
	undo_redo.commit_action()

	var payload := {
		"node_path": str(root.get_path_to(node)),
		"script_path": script_path,
		"attached": true,
	}
	if not dropped.is_empty():
		payload["values_dropped"] = dropped
		payload["note"] = "The new script has no exported variable of the same name and type for these values. Undo brings them back."
	if script is GDScript:
		await _report_compile(script_path, payload, "valid", "The script is attached, but it does not compile, so it will not run. Correct it with edit_script.")
	return success(payload)


func _validate_script(params: Dictionary) -> Dictionary:
	var result := require_string(params, "path")
	if result[1] != null:
		return result[1]
	var path: String = result[0]
	var path_guard := _guard_script_file_path(path, "validate_script")
	if not path_guard.is_empty():
		return path_guard

	if not FileAccess.file_exists(path):
		return error_not_found("Script '%s'" % path)

	if path.get_extension().to_lower() == "cs":
		return await _validate_csharp(path, params)

	var left := await read_changed_scripts(path)
	var checked := await _validate_gdscript(path)
	if left > 0 and checked.has("result"):
		checked["result"]["note"] = "%d other changed scripts have not been read again yet, so this may still be about their old text. Call this again." % left
	return checked


func _validate_gdscript(path: String) -> Dictionary:
	# Load the real path with the cache bypassed. Compiling an anonymous
	# GDScript.new() copy instead would give it no resource_path, so any
	# class_name it declares collides with the already-registered global class
	# and every class_name script reports a bogus "Parse error".
	# CACHE_MODE_IGNORE keeps the live cached script untouched.
	# Note where the Output panel ends before anything in this validation runs,
	# so stale failures of the same file are not re-reported as current. The
	# load below already emits the parser message, so the mark has to precede
	# it, not just the reload.
	var log_mark := _output_line_count()

	var script: GDScript = ResourceLoader.load(path, "GDScript", ResourceLoader.CACHE_MODE_IGNORE)
	if script == null:
		return success({
			"path": path,
			"valid": false,
			"message": "Could not load script as GDScript",
		})

	# load() alone is not a validity check — it returns a non-null GDScript even
	# for a file that does not compile. reload() is what actually parses.
	#
	# keep_state=true matters: without it, reload() returns ERR_ALREADY_IN_USE
	# *before compiling* for any script that has live instances in the editor —
	# @tool scripts, autoloads, plugin code — and a perfectly valid script would
	# be reported invalid. It still returns a parse error for broken source.
	var err := script.reload(true)

	var missing := missing_parts(path, script.source_code) if err == OK else []
	if not missing.is_empty():
		note_compiled(path, false, [])
		return success({"path": path, "valid": false, "message": "The script needs files that are not there.", "parse_errors": missing.map(func(one: Dictionary) -> String: return "line %d: %s" % [one["line"], one["message"]])})

	if err == OK:
		if _broken_scripts.has(path):
			_scripts_changed = true  # others may have waited for it
			await get_tree().process_frame  # its last messages reach the panel late
		note_compiled(path, true, _output_lines())
		return success({"path": path, "valid": true, "message": "Script compiles successfully"})

	if err == ERR_ALREADY_IN_USE:
		# Godot skipped the reload, so nothing was compiled. That is not
		# evidence of a parse error — but it is not evidence of validity
		# either, so claim neither.
		return success({
			"path": path,
			"valid": null,
			"indeterminate": true,
			"error_code": err,
			"error_string": error_string(err),
			"message": "Godot skipped the reload because the script is in use by live instances, so no compilation verdict was produced. Nothing here says the script is broken, and nothing says it is valid. Re-check after closing scenes that instance it, or inspect get_editor_errors.",
		})

	# The Output panel is appended to on a deferred call, so the parser message
	# is not there yet on the frame the reload failed.
	await get_tree().process_frame

	note_compiled(path, false, [])
	var parse_errors := _collect_parse_errors(path, log_mark)
	if parse_errors.is_empty() and not without_reasons:
		parse_errors = await _ask_language_server(path)
	var result_payload := {
		"path": path,
		"valid": false,
		"error_code": err,
		"error_string": error_string(err),
		"message": "Compilation failed. Use get_output_log or get_editor_errors for details.",
	}
	if not parse_errors.is_empty():
		result_payload["message"] = "The script does not compile, see parse_errors."
		result_payload["parse_errors"] = parse_errors
	return success(result_payload)


## The reasons, from the editor's own analyser: Godot 4.4 prints them without
## the file, so they cannot be found in the Output panel.
func _ask_language_server(path: String) -> Array:
	var lint: Node = load("res://addons/godot_mcp/commands/gdscript_lint_commands.gd").new()
	add_child(lint)
	var read: Dictionary = await lint._lsp_diagnostics(FileAccess.get_file_as_string(path), path, 5.0, 0)
	if is_instance_valid(lint):
		lint.queue_free()
	var found: Array = []
	for one: Dictionary in read.get("diagnostics", []):
		if int(one.get("severity", 1)) == 1:
			found.append("%s:%d - %s" % [path, int((one.get("range", {}) as Dictionary).get("start", {}).get("line", -1)) + 1, one.get("message", "")])
	return found


## validate_script for a .cs file: compiles the C# project (build_csharp) and
## reports this file's errors. Other files' errors are counted, not listed, so
## the verdict is about the file that was asked for.
func _validate_csharp(path: String, params: Dictionary) -> Dictionary:
	var builder: Node = null
	for sibling: Node in get_parent().get_children() if get_parent() else []:
		if sibling.get_script() == CSharp:
			builder = sibling
			break
	if builder == null:
		return error_internal("The C# build command is not loaded")
	var build_params := {}
	for key: String in ["timeout_sec", "dotnet_path"]:
		if params.has(key):
			build_params[key] = params[key]
	var built: Dictionary = await builder.build(build_params)
	if built.has("error_response"):
		return built["error_response"]
	var res_path := normalize_project_path(path)
	var mine: Array = []
	var others := 0
	for e: Dictionary in built.get("errors", []):
		if paths_match(str(e.get("file", "")), res_path):
			mine.append(e)
		else:
			others += 1
	var my_warnings: Array = (built.get("warnings", []) as Array).filter(func(w: Dictionary) -> bool: return paths_match(str(w.get("file", "")), res_path))
	# The project file or the packages can stop the build before that, and so can an error
	# in another project that this one needs.
	var compiled := (built.get("errors", []) as Array).any(func(e: Dictionary) -> bool:
		return not e.has("project") and (str(e.get("code", "")).begins_with("CS") or str(e.get("file", "")).get_extension().to_lower() == "cs"))
	var payload := {"path": path, "language": "csharp", "build_success": built.get("success", false), "duration_sec": built.get("duration_sec", 0.0)}
	if not mine.is_empty():
		payload["valid"] = false
		payload["errors"] = mine.slice(0, CSharp.MAX_DIAGNOSTICS)
		payload["message"] = "The C# compiler reports %d error(s) in this file." % mine.size()
	elif built.get("success", false) or compiled:
		payload["valid"] = true
		payload["message"] = "No compiler errors in this file."
	else:
		# The build failed before compiling (dotnet missing, restore failure).
		payload["valid"] = null
		payload["indeterminate"] = true
		payload["message"] = str(built.get("message", "The build failed before the compiler ran."))
		if others > 0 and not built.has("message"):
			payload["message"] = "The build stopped before the compiler ran, so nothing is known about this file. %s: %s" % [built["errors"][0]["code"], built["errors"][0]["message"]]
		if built.has("output"):
			payload["output"] = built["output"]
	if others > 0:
		payload["errors_in_other_files"] = others
		payload["note"] = "The project does not build: other files have %d error(s). build_csharp lists them." % others
	if not my_warnings.is_empty():
		payload["warnings"] = my_warnings.slice(0, CSharp.MAX_DIAGNOSTICS)
	return success(payload)


## Scrapes the editor Output panel for parser messages naming this script, so a
## failed validation says *what* is wrong instead of only "Parse error".
## `since_line` is where the Output panel ended before the reload, so stale
## failures of the same file are not re-reported as if they were current.
func _collect_parse_errors(path: String, since_line: int) -> Array:
	var found: Array = []
	var lines := _output_lines()
	# The panel can be cleared between the mark and now, which would leave the
	# mark past the end; fall back to scanning the tail in that case.
	var start: int = since_line if since_line <= lines.size() else maxi(0, lines.size() - 40)
	for i in range(start, lines.size()):
		var line: String = lines[i].strip_edges()
		if line.is_empty():
			continue
		# Match the full res:// path, not the basename — a project can hold
		# several player.gd. CACHE_MODE_IGNORE preserves resource_path, so
		# genuine messages for this script always carry it in full.
		if line.contains(path) and not found.has(line):
			found.append(line)
	# That it could not be loaded is no news next to the reason.
	var reasons := found.filter(func(line: String) -> bool: return not line.contains("Failed to load script"))
	return reasons if not reasons.is_empty() else found


func _get_open_scripts(_params: Dictionary) -> Dictionary:
	var script_editor := EditorInterface.get_script_editor()
	var open_scripts: Array = []

	for script_base in script_editor.get_open_scripts():
		var info := {
			"path": script_base.resource_path,
			"type": script_base.get_class(),
		}
		open_scripts.append(info)

	return success({"scripts": open_scripts, "count": open_scripts.size()})
