@tool
extends "res://addons/godot_mcp/commands/base_command.gd"

## lint_gdscript: checks GDScript before it is written (code) or after (path).
##
## - Errors and analyzer warnings (UNUSED_VARIABLE, NARROWING_CONVERSION,
##   UNSAFE_*, ... as enabled in Project Settings > Debug > GDScript) come from
##   the editor's own GDScript language server, the same analysis the script
##   editor shows. The text is sent to it in memory, so code can be checked
##   without touching the file.
## - Style: indentation against the project's indent setting (issue #37),
##   mixed indentation, trailing whitespace, final newline, line endings.
## - Fixes: whitespace fixes and the safe warning fixes (prefix an unused
##   variable or parameter with "_") are returned as fixed_content; with
##   apply_fixes they are written to the file.
##
## validate_script stays the quick yes/no compile check of a file on disk.

const ScriptCommands := preload("res://addons/godot_mcp/commands/script_commands.gd")

const _LSP_DEFAULT_PORT := 6005
const _MAX_LINE_LENGTH := 100

## Warnings whose fix is a rename of the declaration to "_name" only. The
## declaration is the only use, so nothing else in the file changes.
const _UNDERSCORE_FIXABLE := ["UNUSED_VARIABLE", "UNUSED_LOCAL_CONSTANT", "UNUSED_PARAMETER"]

const _SUGGESTIONS := {
	"UNUSED_VARIABLE": "Remove the variable, or prefix it with _ if it is kept on purpose.",
	"UNUSED_LOCAL_CONSTANT": "Remove the constant, or prefix it with _.",
	"UNUSED_PARAMETER": "Prefix the parameter with _ (the signature has to stay, e.g. for a signal callback).",
	"UNUSED_PRIVATE_CLASS_VARIABLE": "Remove the member, or use it.",
	"UNUSED_SIGNAL": "Emit the signal somewhere, remove it, or add @warning_ignore(\"unused_signal\") above it.",
	"SHADOWED_VARIABLE": "Rename the local variable so it does not hide the member.",
	"SHADOWED_VARIABLE_BASE_CLASS": "Rename the variable so it does not hide the inherited member.",
	"SHADOWED_GLOBAL_IDENTIFIER": "Rename it so it does not hide the global class or function.",
	"UNREACHABLE_CODE": "Remove the code after return/break/continue, or fix the control flow.",
	"UNREACHABLE_PATTERN": "Remove the match branch that can never be reached.",
	"STANDALONE_EXPRESSION": "The expression has no effect: assign it, call something, or remove it.",
	"STANDALONE_TERNARY": "Use an if statement, or assign the result.",
	"INCOMPATIBLE_TERNARY": "Make both branches of the ternary the same type.",
	"UNTYPED_DECLARATION": "Add a type: var x: int = 0 (or := to infer).",
	"INFERRED_DECLARATION": "Write the type explicitly instead of :=.",
	"UNSAFE_PROPERTY_ACCESS": "Give the variable a static type, or cast it (as Type) before using the property.",
	"UNSAFE_METHOD_ACCESS": "Give the variable a static type, or cast it (as Type) before calling the method.",
	"UNSAFE_CAST": "The cast may fail at runtime; check with is first.",
	"UNSAFE_CALL_ARGUMENT": "Cast the argument to the expected type.",
	"UNSAFE_VOID_RETURN": "Do not return the result of a void function.",
	"RETURN_VALUE_DISCARDED": "Use the return value, or assign it to _ if it is ignored on purpose.",
	"INTEGER_DIVISION": "Use float() on one operand if a fractional result is wanted, or // is not available: wrap in int() to say it is intended.",
	"NARROWING_CONVERSION": "Convert explicitly, for example int(value), so the loss of precision is intended.",
	"INT_AS_ENUM_WITHOUT_CAST": "Cast the integer to the enum type: value as MyEnum.",
	"INT_AS_ENUM_WITHOUT_MATCH": "The integer has no matching enum value; use a named value.",
	"ENUM_VARIABLE_WITHOUT_DEFAULT": "Give the enum variable a default value.",
	"EMPTY_FILE": "The file is empty.",
	"DEPRECATED_KEYWORD": "Replace the deprecated keyword.",
	"CONFUSABLE_IDENTIFIER": "The identifier contains characters that look like others; retype it in ASCII.",
	"CONFUSABLE_LOCAL_DECLARATION": "Rename: the name is used before this declaration in the block.",
	"CONFUSABLE_LOCAL_USAGE": "Rename: the name refers to a different variable later in the block.",
	"CONFUSABLE_CAPTURE_REASSIGNMENT": "A lambda cannot reassign a captured variable; use an Array or Dictionary to share state.",
	"MISSING_TOOL": "Add @tool: the base class is a tool script.",
	"REDUNDANT_STATIC_UNLOAD": "Remove @static_unload, there is no static variable.",
	"REDUNDANT_AWAIT": "Remove await: the call is not a coroutine or signal.",
	"ASSERT_ALWAYS_TRUE": "The assert can never fail; remove it or fix the condition.",
	"ASSERT_ALWAYS_FALSE": "The assert always fails; use push_error or fix the condition.",
	"GET_NODE_DEFAULT_WITHOUT_ONREADY": "Use @onready for a get_node/$ default value.",
	"ONREADY_WITH_EXPORT": "Do not combine @onready and @export.",
	"NATIVE_METHOD_OVERRIDE": "Rename the method: it overrides a native method that will not be called.",
	"STATIC_CALLED_ON_INSTANCE": "Call the static function on the class name instead of an instance.",
	"MISSING_AWAIT": "Add await before the coroutine call.",
}


func get_commands() -> Dictionary:
	return {
		"lint_gdscript": _lint_gdscript,
	}


func _lint_gdscript(params: Dictionary) -> Dictionary:
	var path: String = optional_string(params, "path", "").strip_edges()
	var has_code := params.has("code") and params["code"] != null
	var apply_fixes: bool = optional_bool(params, "apply_fixes", false)
	var timeout_sec: float = clampf(optional_float(params, "timeout_sec", 8.0), 1.0, 60.0)
	var lsp_port: int = optional_int(params, "lsp_port", 0)
	if path.is_empty() and not has_code:
		return error_invalid_params("Pass path (a .gd file to check after writing) or code (GDScript to check before writing; path then names where it will go)")
	if not path.is_empty():
		path = normalize_project_path(path)
		if not path.begins_with("res://"):
			path = "res://" + path.trim_prefix("/")
		if path.get_extension().to_lower() != "gd":
			if path.get_extension().to_lower() == "cs":
				return error_invalid_params("lint_gdscript checks GDScript only. For a C# file use validate_script (its errors in this file) or build_csharp (the whole project): %s" % path)
			return error_invalid_params("lint_gdscript checks .gd files only: %s" % path)
	if apply_fixes and (has_code or path.is_empty()):
		return error_invalid_params("apply_fixes writes the file at path; it cannot be combined with code. Use the returned fixed_content instead.")

	var code := ""
	var editor_has_other_text := false
	if has_code:
		code = str(params["code"])
	else:
		if not FileAccess.file_exists(path):
			return error_not_found("Script '%s'" % path)
		var buffer: Variant = get_script_buffer_text(path)
		var unsaved: Variant = is_script_unsaved_in_editor(path)
		if buffer is String and unsaved == true:
			return error_conflict("'%s' has unsaved changes in the script editor; lint_gdscript would check the file on disk, not what you see. Save it first (save_all), or pass the text as code." % path)
		var f := FileAccess.open(path, FileAccess.READ)
		if f == null:
			return error_internal("Cannot read %s: %s" % [path, error_string(FileAccess.get_open_error())])
		code = f.get_as_text()
		f.close()
		# Before Godot 4.7 nobody can say whether that is typing or an older state of the file.
		editor_has_other_text = buffer is String and (buffer as String).replace("\r\n", "\n") != code.replace("\r\n", "\n")

	var target_path := path if not path.is_empty() else "res://__mcp_lint__.gd"
	var indent_cfg := _indent_setting(params, target_path)
	var out := {
		"path": path if not path.is_empty() else null,
		"source": "code" if has_code else "file",
	}

	# 1. Analyzer: errors and warnings from the language server.
	var left := await read_changed_scripts()
	var analysis := await _analyze(code, target_path, timeout_sec, lsp_port)
	if left > 0:
		out["note"] = "%d changed scripts have not been read again yet, so this may still be about their old text. Call this again." % left
	out["analyzer"] = analysis["analyzer"]
	if analysis.has("analyzer_note"):
		out["analyzer_note"] = analysis["analyzer_note"]
	var errors: Array = analysis.get("errors", [])
	if errors.is_empty() and analysis.get("valid") == true:
		errors = missing_parts(target_path, code)
		analysis["valid"] = errors.is_empty()
	var warnings: Array = analysis.get("warnings", [])
	out["valid"] = analysis.get("valid", null)
	out["errors"] = errors
	out["warnings"] = warnings
	if editor_has_other_text:
		out["editor_has_other_text"] = true
		out["note"] = ("%s " % out["note"] if out.has("note") else "") + "The file was checked. The script editor shows another text: changes that are not saved, or an older state of the file. To check that one, save it, or pass it as code."

	# 2. Style.
	var style := _style_issues(code, indent_cfg)
	out["indentation"] = style["indentation"]
	out["style"] = style["issues"]

	# 3. Fixes.
	var fixed := _apply_whitespace_fixes(code, indent_cfg, style["plan"])
	var fixes: Array = fixed["fixes"]
	var fixed_text: String = fixed["text"]
	var warn_fix := _apply_warning_fixes(fixed_text, warnings)
	fixed_text = warn_fix["text"]
	fixes.append_array(warn_fix["fixes"])
	if fixed_text != code:
		out["fixes"] = fixes
		out["fixed_content"] = fixed_text
		# Prove the fixes did not break anything the analyzer could see.
		if analysis["analyzer"] == "language_server":
			var re := await _analyze(fixed_text, target_path, timeout_sec, lsp_port)
			if re.get("valid") == true:
				re["errors"] = missing_parts(target_path, fixed_text)
				re["valid"] = (re["errors"] as Array).is_empty()
			out["fixed_content_valid"] = re.get("valid", null)
			out["fixed_content_warnings"] = (re.get("warnings", []) as Array).size()
			if re.get("valid", null) == false and out["valid"] != false:
				out["fixed_content_errors"] = re.get("errors", [])
	else:
		out["fixes"] = []

	if apply_fixes and out.has("fixed_content"):
		if out.get("fixed_content_valid", true) == false and out["valid"] != false:
			out["applied"] = false
			out["apply_refused"] = "The fixed text would not parse while the original does, so nothing was written. This is a bug in lint_gdscript; please report it with the file."
		elif read_text_checked(path, "a script").has("error"):
			out["applied"] = false
			out["apply_refused"] = "The file is not UTF-8 text: writing it would destroy some of its letters, so nothing was written. Save it as UTF-8 in a text editor, then call again."
		else:
			var guard := guard_text_resource_write(path, false)
			if guard.is_empty():
				guard = guard_writable(path)
			if not guard.is_empty():
				return guard
			var written: Dictionary = await run_path_serialized(path, _write_fixed.bind(path, code, fixed_text))
			if written.has("error"):
				return written
			out["applied"] = true
			if is_same(ScriptCommands.known_text(params, path), code):
				ScriptCommands.remember_text(params, path, fixed_text)
			if await files_settled(true):
				take_in_file(path)
			var script := ResourceLoader.load(path) as GDScript
			# Another program may have written it again meanwhile.
			if script != null and FileAccess.get_file_as_string(path) == fixed_text:
				ScriptRefresh.read({script: fixed_text}, open_scene_roots(), true)
	elif apply_fixes:
		out["applied"] = false

	var counts := "%d error(s), %d warning(s), %d style issue(s)" % [errors.size(), warnings.size(), (style["issues"] as Array).size()]
	out["summary"] = counts + (", %d fix(es) available" % fixes.size() if not fixes.is_empty() else "")
	return success(out)


func _write_fixed(path: String, expected_before: String, text: String) -> Dictionary:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return error_internal("Cannot read %s" % path)
	var now := f.get_as_text()
	f.close()
	if now != expected_before:
		return error_conflict("%s changed while it was being checked; run lint_gdscript again." % path)
	# Reading takes the byte order mark away.
	var mark := char(0xFEFF) if FileAccess.get_file_as_bytes(path).slice(0, 3) == PackedByteArray([0xEF, 0xBB, 0xBF]) else ""
	f = FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return error_internal("Cannot write %s: %s" % [path, error_string(FileAccess.get_open_error())])
	f.store_string(mark + text)
	f.close()
	var verify := verify_text_write(path, text, "lint_gdscript")
	if not verify.is_empty():
		return verify
	_last_written[normalize_project_path(path)] = FileAccess.get_sha256(path)
	return success({})


# ── analyzer (GDScript language server) ──────────────────────────────────────

func _analyze(code: String, res_path: String, timeout_sec: float, lsp_port: int) -> Dictionary:
	var lsp := await _lsp_diagnostics(code, res_path, timeout_sec, lsp_port)
	if lsp.has("diagnostics"):
		var errors: Array = []
		var warnings: Array = []
		for d: Dictionary in lsp["diagnostics"]:
			var item := _diagnostic_item(d)
			if int(d.get("severity", 1)) == 1:
				errors.append(item)
			else:
				warnings.append(item)
		return {"analyzer": "language_server", "valid": errors.is_empty(), "errors": errors, "warnings": warnings}
	# Fallback: compile only. No warnings, no messages, but a verdict.
	var gd := GDScript.new()
	gd.source_code = code
	var err := gd.reload(true)
	var result := {
		"analyzer": "compile_only",
		"analyzer_note": "The GDScript language server of this editor could not be used (%s), so only a compile check ran: warnings are not available and errors have no message." % lsp.get("reason", "unknown"),
		"valid": err == OK,
		"errors": [] if err == OK else [{"line": 0, "message": "Compilation failed (%s). class_name or preload paths can also fail here because the code is compiled without its file." % error_string(err)}],
		"warnings": [],
	}
	return result


func _diagnostic_item(d: Dictionary) -> Dictionary:
	var msg := str(d.get("message", ""))
	# Godot 4.8+ sends the warning code in the LSP "code" field; earlier
	# versions put it at the start of the message as "(CODE): ".
	var raw_code = d.get("code", "")
	var code := str(raw_code) if raw_code is String else ""
	var re := RegEx.create_from_string("^\\(([A-Z_]+)\\):\\s*")
	var m := re.search(msg)
	if m:
		code = m.get_string(1)
		msg = msg.substr(m.get_end())
	var rng: Dictionary = d.get("range", {})
	var start: Dictionary = rng.get("start", {})
	var item := {
		"line": int(start.get("line", 0)) + 1,
		"column": int(start.get("character", 0)) + 1,
		"message": msg,
	}
	if not code.is_empty():
		item["code"] = code
		if _SUGGESTIONS.has(code):
			item["suggestion"] = _SUGGESTIONS[code]
		item["ignore_with"] = "@warning_ignore(\"%s\")" % code.to_lower()
		item["fixable"] = code in _UNDERSCORE_FIXABLE
	return item


## Talks to the editor's GDScript language server over TCP. Returns
## {"diagnostics": [...]} or {"reason": "..."}.
func _lsp_diagnostics(code: String, res_path: String, timeout_sec: float, lsp_port: int) -> Dictionary:
	var settings := EditorInterface.get_editor_settings()
	var host := "127.0.0.1"
	var port := _LSP_DEFAULT_PORT
	if settings.has_setting("network/language_server/remote_port"):
		port = int(settings.get_setting("network/language_server/remote_port"))
	if settings.has_setting("network/language_server/remote_host"):
		var h := str(settings.get_setting("network/language_server/remote_host"))
		if not h.is_empty():
			host = h
	# An editor started with --lsp-port listens there, but scripts cannot see
	# that flag (OS.get_cmdline_args() drops engine options), so it has to be
	# passed in: the lsp_port parameter, else GODOT_MCP_LSP_PORT.
	var env_port := OS.get_environment("GODOT_MCP_LSP_PORT")
	if env_port.is_valid_int():
		port = int(env_port)
	if lsp_port > 0:
		port = lsp_port

	var tcp := StreamPeerTCP.new()
	if tcp.connect_to_host(host, port) != OK:
		return {"reason": "cannot connect to %s:%d" % [host, port]}
	var deadline := Time.get_ticks_msec() + int(timeout_sec * 1000.0)
	while tcp.get_status() == StreamPeerTCP.STATUS_CONNECTING and Time.get_ticks_msec() < deadline:
		await get_tree().process_frame
		tcp.poll()
	if tcp.get_status() != StreamPeerTCP.STATUS_CONNECTED:
		return {"reason": "no language server on %s:%d" % [host, port]}

	var abs_path := ProjectSettings.globalize_path(res_path)
	var uri := _file_uri(abs_path)
	var root_uri := _file_uri(ProjectSettings.globalize_path("res://").trim_suffix("/"))
	var reader := {"buf": PackedByteArray()}
	_lsp_send(tcp, {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"processId": OS.get_process_id(), "rootUri": root_uri, "capabilities": {}}})
	# The server announces gdscript_client/changeWorkspace when our rootUri is
	# not its project: that language server belongs to another editor (two
	# editors cannot both listen on the same port, so the second one's
	# requests land on the first). Its analysis would use the wrong project's
	# classes and warning settings, so it is not used.
	var seen := {"workspace": ""}
	var init := await _lsp_wait(tcp, reader, deadline, func(m: Dictionary) -> bool:
		if m.get("method", "") == "gdscript_client/changeWorkspace":
			seen["workspace"] = str(m.get("params", {}).get("path", ""))
		return m.get("id", null) is float and int(m["id"]) == 1)
	if init.is_empty():
		tcp.disconnect_from_host()
		return {"reason": "the language server on %s:%d did not answer initialize" % [host, port]}
	var other := str(seen["workspace"])
	if not other.is_empty() and _norm_dir(other) != _norm_dir(ProjectSettings.globalize_path("res://")):
		tcp.disconnect_from_host()
		return {"reason": "the language server on %s:%d belongs to another editor (project %s). Two editors cannot share the port: set a different Network > Language Server > Remote Port per editor, or pass lsp_port" % [host, port, other]}
	_lsp_send(tcp, {"jsonrpc": "2.0", "method": "initialized", "params": {}})
	_lsp_send(tcp, {"jsonrpc": "2.0", "method": "textDocument/didOpen", "params": {"textDocument": {"uri": uri, "languageId": "gdscript", "version": 1, "text": code}}})
	var want := _uri_key(uri)
	var diag := await _lsp_wait(tcp, reader, deadline, func(m: Dictionary) -> bool:
		return m.get("method", "") == "textDocument/publishDiagnostics" and _uri_key(str(m.get("params", {}).get("uri", ""))) == want)
	_lsp_send(tcp, {"jsonrpc": "2.0", "method": "textDocument/didClose", "params": {"textDocument": {"uri": uri}}})
	_lsp_send(tcp, {"jsonrpc": "2.0", "id": 2, "method": "shutdown", "params": null})
	await get_tree().process_frame
	tcp.poll()
	tcp.disconnect_from_host()
	if diag.is_empty():
		return {"reason": "no diagnostics within %.0fs" % timeout_sec}
	return {"diagnostics": diag.get("params", {}).get("diagnostics", [])}


func _norm_dir(p: String) -> String:
	var d := p.replace("\\", "/").trim_suffix("/")
	return d.to_lower() if OS.get_name() == "Windows" or OS.get_name() == "macOS" else d


func _file_uri(abs_path: String) -> String:
	var p := abs_path.replace("\\", "/")
	if not p.begins_with("/"):
		p = "/" + p
	return "file://" + p


func _uri_key(uri: String) -> String:
	return uri.uri_decode().replace("\\", "/").to_lower().trim_prefix("file://").trim_prefix("/")


func _lsp_send(tcp: StreamPeerTCP, msg: Dictionary) -> void:
	var body := JSON.stringify(msg).to_utf8_buffer()
	tcp.put_data(("Content-Length: %d\r\n\r\n" % body.size()).to_utf8_buffer())
	tcp.put_data(body)


func _lsp_wait(tcp: StreamPeerTCP, reader: Dictionary, deadline: int, accept: Callable) -> Dictionary:
	while Time.get_ticks_msec() < deadline:
		tcp.poll()
		if tcp.get_status() != StreamPeerTCP.STATUS_CONNECTED:
			return {}
		var avail := tcp.get_available_bytes()
		if avail > 0:
			var got: Array = tcp.get_partial_data(avail)
			if got[0] == OK:
				reader["buf"] = (reader["buf"] as PackedByteArray) + (got[1] as PackedByteArray)
		while true:
			var msg: Variant = _lsp_take(reader)
			if msg == null:
				break
			if msg is Dictionary and accept.call(msg):
				return msg
		if avail == 0:
			await get_tree().process_frame
	return {}


## Pops one framed message off the buffer, or returns null.
func _lsp_take(reader: Dictionary) -> Variant:
	var buf: PackedByteArray = reader["buf"]
	var sep := PackedByteArray([13, 10, 13, 10])
	var head_end := -1
	for i in range(0, buf.size() - 3):
		if buf[i] == 13 and buf[i + 1] == 10 and buf[i + 2] == 13 and buf[i + 3] == 10:
			head_end = i
			break
	if head_end < 0:
		return null
	var header := buf.slice(0, head_end).get_string_from_utf8()
	var length := -1
	for line in header.split("\r\n"):
		if line.to_lower().begins_with("content-length:"):
			length = int(line.substr(15).strip_edges())
	if length < 0:
		reader["buf"] = buf.slice(head_end + 4)
		return {}
	if buf.size() < head_end + 4 + length:
		return null
	var body := buf.slice(head_end + 4, head_end + 4 + length).get_string_from_utf8()
	reader["buf"] = buf.slice(head_end + 4 + length)
	var parsed: Variant = JSON.parse_string(body)
	return parsed if parsed is Dictionary else {}


# ── indentation setting ──────────────────────────────────────────────────────

## Expected indentation: the indent / indent_size parameters, else the
## project's .editorconfig ([*.gd] or [*]), else the editor's
## text_editor/behavior/indent settings (what the script editor itself uses).
func _indent_setting(params: Dictionary, res_path: String) -> Dictionary:
	var style := optional_string(params, "indent", "").strip_edges().to_lower()
	var size := optional_int(params, "indent_size", 0)
	if style in ["tabs", "tab", "spaces", "space"]:
		return {"style": "tabs" if style.begins_with("tab") else "spaces", "size": size if size > 0 else 4, "source": "parameter"}
	var ec := _editorconfig_indent(res_path)
	if not ec.is_empty():
		return ec
	var settings := EditorInterface.get_editor_settings()
	var t := int(settings.get_setting("text_editor/behavior/indent/type")) if settings.has_setting("text_editor/behavior/indent/type") else 0
	var s := int(settings.get_setting("text_editor/behavior/indent/size")) if settings.has_setting("text_editor/behavior/indent/size") else 4
	return {"style": "spaces" if t == 1 else "tabs", "size": s, "source": "editor_settings"}


func _editorconfig_indent(res_path: String) -> Dictionary:
	var path := "res://.editorconfig"
	if not FileAccess.file_exists(path):
		return {}
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return {}
	var text := f.get_as_text()
	f.close()
	var section := ""
	var found := {}
	var fname := res_path.get_file()
	for raw in text.split("\n"):
		var line := raw.strip_edges()
		if line.is_empty() or line.begins_with("#") or line.begins_with(";"):
			continue
		if line.begins_with("[") and line.ends_with("]"):
			section = line.substr(1, line.length() - 2)
			continue
		if not _editorconfig_section_matches(section, fname):
			continue
		var kv := line.split("=", true, 1)
		if kv.size() != 2:
			continue
		var k := kv[0].strip_edges().to_lower()
		var v := kv[1].strip_edges().to_lower()
		if k == "indent_style":
			found["style"] = "tabs" if v == "tab" else "spaces"
		elif k == "indent_size" and v.is_valid_int():
			found["size"] = int(v)
	if not found.has("style"):
		return {}
	if not found.has("size"):
		found["size"] = 4
	found["source"] = ".editorconfig"
	return found


func _editorconfig_section_matches(section: String, fname: String) -> bool:
	if section.is_empty():
		return false
	if section == "*":
		return true
	if section.begins_with("*.{") and section.ends_with("}"):
		for ext in section.substr(3, section.length() - 4).split(","):
			if fname.ends_with("." + ext.strip_edges()):
				return true
		return false
	return fname.match(section) or ("**/" + fname).match(section)


# ── style ────────────────────────────────────────────────────────────────────

## One byte per character: 1 when it belongs to a string, its quotes included.
## Strings in one pair of quotes may run over several lines as well. In raw
## strings (r"...") a backslash keeps the next quote in the string too.
func _string_mask(code: String) -> PackedByteArray:
	var mask := PackedByteArray()
	mask.resize(code.length())
	var i := 0
	while i < code.length():
		var c := code[i]
		if c == "#":
			i = code.find("\n", i)
			if i < 0:
				break
		if c != "\"" and c != "'":
			i += 1
			continue
		var quote := c.repeat(3) if code.substr(i, 3) == c.repeat(3) else c
		var start := i
		i += quote.length()
		while i < code.length() and code.substr(i, quote.length()) != quote:
			i += 2 if code[i] == "\\" else 1
		i = mini(i + quote.length(), code.length())
		for at in range(start, i):
			mask[at] = 1
	return mask


## The lines of a text, for checks and fixes that leave strings alone:
## begins[i] / ends[i]: the line begins / its line break is inside a string.
## The "\r" of Windows line ends is taken off, except inside strings, where it
## is part of the value.
func _split_lines(code: String) -> Dictionary:
	var mask := _string_mask(code)
	var lines := code.split("\n")
	var begins: Array[bool] = []
	var ends: Array[bool] = []
	var crlf := false
	var inside := false
	var at := 0
	for i: int in lines.size():
		begins.append(inside)
		at += lines[i].length()
		# The end of the text: inside only when a string was never closed.
		inside = mask[at] == 1 if at < mask.size() else false
		ends.append(inside)
		if not inside and lines[i].ends_with("\r") and at < mask.size():
			lines[i] = lines[i].left(-1)
			crlf = true
		at += 1
	return {"lines": lines, "begins": begins, "ends": ends, "crlf": crlf}


func _leading_ws(line: String) -> String:
	var n := 0
	while n < line.length() and (line[n] == "\t" or line[n] == " "):
		n += 1
	return line.substr(0, n)


func _style_issues(code: String, cfg: Dictionary) -> Dictionary:
	var issues: Array = []
	var split := _split_lines(code)
	var lines: PackedStringArray = split["lines"]
	var text := "\n".join(lines)
	var in_string: Array[bool] = split["begins"]
	var ends_in_string: Array[bool] = split["ends"]
	var tab_lines := 0
	var space_lines := 0
	var plan := _indent_plan(code, split, cfg)
	for i: int in lines.size():
		if in_string[i]:
			continue
		var line: String = lines[i]
		if line.strip_edges().is_empty():
			if line.length() > 0:
				issues.append({"line": i + 1, "rule": "trailing_whitespace", "message": "Whitespace-only line.", "fixable": true})
			continue
		var ws := _leading_ws(line)
		if ws.contains("\t") and ws.contains(" "):
			# A tab indent followed by spaces is alignment inside a
			# continuation, which Godot accepts; spaces before a tab are not.
			if ws.find(" ") < ws.rfind("\t"):
				issues.append({"line": i + 1, "rule": "mixed_indentation", "message": "Spaces before a tab in the indentation.", "fixable": true})
		if ws.begins_with("\t"):
			tab_lines += 1
		elif ws.begins_with(" "):
			space_lines += 1
		if not ends_in_string[i] and line != line.strip_edges(false, true):
			issues.append({"line": i + 1, "rule": "trailing_whitespace", "message": "Trailing whitespace.", "fixable": true})
		if line.replace("\t", "    ").length() > _MAX_LINE_LENGTH:
			issues.append({"line": i + 1, "rule": "line_length", "message": "Line is longer than %d characters (GDScript style guide)." % _MAX_LINE_LENGTH, "fixable": false})

	var file_style := ""
	if tab_lines > 0 and space_lines > 0:
		file_style = "mixed (%d lines with tabs, %d with spaces)" % [tab_lines, space_lines]
	elif tab_lines > 0:
		file_style = "tabs"
	elif space_lines > 0:
		file_style = "%d spaces" % plan["unit"] if plan["widths"].size() < 2 else "spaces of different width per level (%s)" % ", ".join(plan["widths"])
	var expected: String = "tabs" if cfg["style"] == "tabs" else "%d spaces" % int(cfg["size"])
	var mismatch: bool = not plan["undecided"].is_empty() or not plan["changed"].is_empty()
	var indentation := {
		"expected": expected,
		"expected_source": cfg["source"],
		"file": file_style if not file_style.is_empty() else "none",
		"space_unit": plan["unit"],
		"matches": not mismatch,
	}
	if not plan["undecided"].is_empty():
		indentation["undecided_lines"] = plan["undecided"].slice(0, 20)
		issues.append({
			"line": plan["undecided"][0],
			"rule": "indent_style",
			"message": "How deep these lines are meant to be cannot be told from their indentation, so no line was re-indented: %s. Correct them, then run this again." % ", ".join(plan["undecided"].slice(0, 20)),
			"fixable": false,
		})
	elif mismatch:
		issues.append({
			"line": 0,
			"rule": "indent_style",
			"message": "%d line(s), the first one line %d, are not indented as the project wants it: %s (%s). The file has: %s." % [plan["changed"].size(), plan["changed"][0], expected, cfg["source"], indentation["file"]],
			"fixable": true,
		})
	if split["crlf"]:
		issues.append({"line": 0, "rule": "line_endings", "message": "CRLF line endings; Godot writes LF.", "fixable": true})
	if not text.is_empty() and not text.ends_with("\n"):
		issues.append({"line": lines.size(), "rule": "final_newline", "message": "No newline at the end of the file.", "fixable": true})
	elif text.ends_with("\n\n"):
		issues.append({"line": lines.size(), "rule": "final_newline", "message": "More than one blank line at the end of the file.", "fixable": true})
	return {"issues": issues, "indentation": indentation, "plan": plan}


## How every line is to be indented, taken from the blocks as Godot sees them: a
## line is one level deeper than the one before it when that one ends with ":",
## whatever the number of its spaces. {indents: Array of String, or null for "as
## it is"; changed, undecided: line numbers; unit: spaces of the first level;
## widths: all the widths that one level has}
##
## A file that mixes tabs and spaces does not say how many spaces a tab stands
## for. Every usual number is tried, the likely ones first; when those that fit
## disagree about a line, that line is undecided and nothing is re-indented.
func _indent_plan(code: String, split: Dictionary, cfg: Dictionary) -> Dictionary:
	var lines: PackedStringArray = split["lines"]
	var bare := _bare_lines(code)
	var size := maxi(1, int(cfg["size"]))
	var read := _read_blocks(lines, bare, split["begins"], size)
	var spaces := 0  # the greatest number that all of them are a multiple of
	var tabs := false
	for i: int in read["depths"]:
		var ws := _leading_ws(lines[i])
		tabs = tabs or ws.contains("\t")
		var rest := ws.count(" ")
		while rest > 0:
			var left := spaces % rest
			spaces = rest
			rest = left
	var tab := size
	if tabs and spaces > 0:
		var fits: Array = []
		var likely := range(4 if spaces % 4 == 0 else mini(spaces, 2), spaces + 1).filter(func(width: int) -> bool: return spaces % width == 0)
		var tried := {}
		for width: int in likely + range(2, 9) + [size]:
			if tried.has(width):
				continue
			tried[width] = true
			var one := _read_blocks(lines, bare, split["begins"], width)
			one["tab"] = width
			if one["bad"].is_empty():
				fits.append(one)
			if fits.is_empty() and (not read.has("tab") or one["bad"].size() < read["bad"].size()):
				read = one
		if not fits.is_empty():
			read = fits[0]
			for other: Dictionary in fits.slice(1):
				for i: int in read["depths"]:
					if other["depths"].get(i) != read["depths"][i] and i + 1 not in read["bad"]:
						read["bad"].append(i + 1)
		tab = read["tab"]
	var widths: Array = read["widths"].keys()
	widths.sort()
	var plan := {"indents": [], "changed": [], "undecided": read["bad"], "unit": widths[0] if not widths.is_empty() else 0, "widths": widths}
	if not read["bad"].is_empty():
		plan["undecided"].sort()
		return plan
	var want_tabs: bool = cfg["style"] == "tabs"
	var after := {}  # the next statement: {column, depth}
	plan["indents"].resize(lines.size())
	for i: int in range(lines.size() - 1, -1, -1):
		if split["begins"][i] or lines[i].strip_edges().is_empty():
			continue
		var ws := _leading_ws(lines[i])
		var column := _column(ws, tab)
		var depth := 0
		var rest := 0
		if read["depths"].has(i):
			depth = read["depths"][i]
			after = {"column": column, "depth": depth}
		elif read["levels"].has(i):
			# The rest of a statement, or a comment: its place next to the line it
			# belongs to is kept.
			depth = read["levels"][i][0]
			rest = read["levels"][i][1]
			if bare[i].strip_edges().is_empty() and after.get("column", -1) == column:
				depth = after["depth"]
				rest = 0
		var new_ws := ("\t".repeat(depth) if want_tabs else " ".repeat(depth * size)) + " ".repeat(rest)
		if new_ws == ws:
			continue
		if not read["depths"].has(i):
			# Any indentation is right there, as long as it is of the right kind.
			var right_kind := not ws.contains(" \t") and (ws.contains("\t") or ws.length() < size) if want_tabs else not ws.contains("\t")
			if right_kind and not _will_change(lines, read, read["levels"][i][2], want_tabs, size):
				continue
		plan["indents"][i] = new_ws
		plan["changed"].append(i + 1)
	plan["changed"].reverse()
	return plan


## Does the statement that begins in this line get another indentation?
func _will_change(lines: PackedStringArray, read: Dictionary, line: int, want_tabs: bool, size: int) -> bool:
	if line < 0:
		return false
	var depth: int = read["depths"].get(line, 0)
	return _leading_ws(lines[line]) != ("\t".repeat(depth) if want_tabs else " ".repeat(depth * size))


func _column(ws: String, tab: int) -> int:
	return ws.count("\t") * tab + ws.count(" ")


## The lines without their comments, every character of a string as "_".
func _bare_lines(code: String) -> PackedStringArray:
	var mask := _string_mask(code)
	var out: PackedStringArray = []
	var at := 0
	for line: String in code.split("\n"):
		var from := 0
		var bare := ""
		for i: int in line.length():
			if mask[at + i] == 1:
				bare += line.substr(from, i - from) + "_"
				from = i + 1
			elif line[i] == "#":
				bare += line.substr(from, i - from)
				from = line.length()
				break
		out.append(bare + line.substr(from))
		at += line.length() + 1
	return out


## Goes through the blocks. {depths: {line: depth} of the lines that begin a
## statement; levels: {line: [depth, further spaces, line of the statement]} of
## the others; bad: numbers of the lines that fit nowhere; widths: {columns of one
## level: true}}
func _read_blocks(lines: PackedStringArray, bare: PackedStringArray, in_string: Array[bool], tab: int) -> Dictionary:
	var depths := {}
	var levels := {}
	var bad: Array = []
	var widths := {}
	# The blocks around a line; a new set for a function inside brackets.
	var sets: Array = [{"brackets": 0, "columns": [0], "depths": [0], "statement": -1}]
	var brackets := 0
	var continued := false
	var opened := false
	var statement := -1
	var function := RegEx.create_from_string("\\bfunc\\b|^\\)")
	for i: int in lines.size():
		var text := bare[i].strip_edges()
		var column := _column(_leading_ws(lines[i]), tab)
		var here: Dictionary = sets[-1]
		if text.is_empty() and not in_string[i]:
			levels[i] = _level_there(here, column, tab, -1)
			continue
		var begins: bool = not in_string[i] and not continued and brackets == here["brackets"]
		if begins and sets.size() > 1 and (column <= here["columns"][0] or text[0] in [")", "]", "}", ","]):
			# The function inside the brackets is over, its call goes on.
			statement = here["statement"]
			sets.pop_back()
			here = sets[-1]
			begins = false
		if begins:
			statement = i
			var columns: Array = here["columns"]
			if opened and column > columns[-1]:
				widths[column - columns[-1]] = true
				columns.append(column)
				here["depths"].append(here["depths"][-1] + 1)
			else:
				while columns.size() > 1 and columns[-1] > column:
					columns.pop_back()
					here["depths"].pop_back()
				if opened or columns[-1] != column:
					bad.append(i + 1)
			depths[i] = here["depths"][-1]
		elif not in_string[i]:
			levels[i] = _level_there(here, column, tab, statement)
		for character: String in text:
			if character in ["(", "[", "{"]:
				brackets += 1
			elif character in [")", "]", "}"]:
				brackets -= 1
				while sets.size() > 1 and brackets < sets[-1]["brackets"]:
					statement = sets[-1]["statement"]
					sets.pop_back()
		continued = text.ends_with("\\")
		opened = text.ends_with(":") and brackets == sets[-1]["brackets"]
		if text.ends_with(":") and brackets > sets[-1]["brackets"] and function.search(text) != null:
			opened = true
			var level: Array = levels.get(i, [depths.get(i, 0), 0])
			if level[1] > 0:
				bad.append(i + 1)
			sets.append({"brackets": brackets, "columns": [column], "depths": [level[0]], "statement": statement})
	if brackets != 0 and statement >= 0:
		bad.append(statement + 1)
	return {"depths": depths, "levels": levels, "bad": bad, "widths": widths}


func _level_there(blocks: Dictionary, column: int, tab: int, statement: int) -> Array:
	var columns: Array = blocks["columns"]
	var at := columns.size() - 1
	while at > 0 and columns[at] > column:
		at -= 1
	var step: int = columns[at] - columns[at - 1] if at > 0 else (columns[1] - columns[0] if columns.size() > 1 else tab)
	if columns[at] > column:  # further left than the line with the function
		return [column / tab, column % tab, statement]
	return [blocks["depths"][at] + (column - columns[at]) / step, (column - columns[at]) % step, statement]


func _apply_whitespace_fixes(code: String, cfg: Dictionary, plan: Dictionary) -> Dictionary:
	var fixes: Array = []
	var split := _split_lines(code)
	var lines: PackedStringArray = split["lines"]
	if split["crlf"]:
		fixes.append("Converted CRLF line endings to LF (not inside strings, where they are part of the value).")
	var in_string: Array[bool] = split["begins"]
	var ends_in_string: Array[bool] = split["ends"]
	var want_tabs: bool = cfg["style"] == "tabs"
	var size: int = maxi(1, int(cfg["size"]))
	var reindented := 0
	var trimmed := 0
	for i: int in lines.size():
		if in_string[i]:
			continue
		var line: String = lines[i]
		if line.strip_edges().is_empty():
			if not line.is_empty():
				lines[i] = ""
				trimmed += 1
			continue
		var stripped := line if ends_in_string[i] else line.strip_edges(false, true)
		if stripped != line:
			trimmed += 1
			line = stripped
		if not plan["indents"].is_empty() and plan["indents"][i] != null:
			line = plan["indents"][i] + line.substr(_leading_ws(line).length())
			reindented += 1
		lines[i] = line
	var text := "\n".join(lines)
	if reindented > 0:
		fixes.append("Re-indented %d line(s) to %s." % [reindented, "tabs" if want_tabs else "%d spaces" % size])
	if trimmed > 0:
		fixes.append("Removed trailing whitespace on %d line(s)." % trimmed)
	if not text.is_empty() and not ends_in_string[-1]:
		var before := text
		text = text.rstrip("\n") + "\n"
		if text != before:
			fixes.append("Normalised the end of the file to one newline.")
	return {"text": text, "fixes": fixes}


## Renames an unused variable, constant or parameter to "_name" on its
## declaration line. Line numbers survive the whitespace fixes, which never
## add or remove lines.
func _apply_warning_fixes(text: String, warnings: Array) -> Dictionary:
	var lines := text.split("\n")
	var fixes: Array = []
	var mask := _string_mask(text) if not warnings.is_empty() else PackedByteArray()
	var starts := PackedInt32Array([0])
	for line in lines:
		starts.append(starts[-1] + line.length() + 1)
	for w: Dictionary in warnings:
		var code := str(w.get("code", ""))
		if code not in _UNDERSCORE_FIXABLE:
			continue
		var m := RegEx.create_from_string("\"([A-Za-z0-9_]+)\"").search(str(w.get("message", "")))
		if m == null:
			continue
		var name := m.get_string(1)
		if name.begins_with("_"):
			continue
		var idx := int(w.get("line", 0)) - 1
		if idx < 0 or idx >= lines.size():
			continue
		var line: String = lines[idx]
		var pattern := ""
		var replacement := ""
		if code == "UNUSED_PARAMETER":
			pattern = "(?<![A-Za-z0-9_.])%s(?=\\s*(:|=|,|\\)))" % name
			replacement = "_" + name
		else:
			pattern = "\\b(var|const)(\\s+)%s\\b" % name
			replacement = "$1$2_" + name
		var re := RegEx.create_from_string(pattern)
		var hits := re.search_all(line)
		if hits.size() != 1 or mask[starts[idx] + hits[0].get_start()] == 1:
			continue
		lines[idx] = re.sub(line, replacement)
		fixes.append("Line %d: renamed unused %s '%s' to '_%s' (%s)." % [idx + 1, "parameter" if code == "UNUSED_PARAMETER" else "declaration", name, name, code])
	return {"text": "\n".join(lines), "fixes": fixes}
