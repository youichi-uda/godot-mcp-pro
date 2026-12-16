@tool
extends RefCounted

## Finds out before Godot is started whether it would stop with a message box
## instead of running. Godot shows one, with --headless too, and waits until
## somebody clicks OK:
##   - for --script, when the script loads but is no SceneTree or MainLoop
##   - for a scene, when application/run/main_loop_type names a class that does
##     not exist, does not load or is no MainLoop
## Everything here reads the files, as the new process will: what the editor has
## in memory can be older. In doubt the answer is "" and Godot decides; it ends
## by itself, without a message box, when a script does not compile.

const _MAX_DEPTH := 64


## Why Godot would not run with these arguments, and what to do. "" if it would.
static func problem(args: Array) -> String:
	for i: int in args.size():
		match str(args[i]):
			"--", "++":
				break
			"-s", "--script":
				return script_problem(str(args[i + 1])) if i + 1 < args.size() else ""
			"--export-release", "--export-debug", "--export-pack", "--export-patch":
				return "" # runs as an editor, which has its own main loop
			"--main-loop":
				return "" # counts instead of the project's setting
	return project_problem()


## The same for a scene that the editor starts. commands: any of the command
## nodes, for the script editor's text: the editor may save that first.
static func play_problem(commands: Node) -> String:
	var args := str(ProjectSettings.get_setting("editor/run/main_run_args", ""))
	# What follows belongs to the game.
	var own := RegEx.create_from_string("(^|\\s)(--|\\+\\+)(\\s|$)").search(args)
	if own != null:
		args = args.left(own.get_start())
	if RegEx.create_from_string("(^|\\s)[\"']?(--main-loop|--script|-s)\\b").search(args) != null:
		return ""
	var problem := project_problem()
	if problem.is_empty():
		return ""
	var name := _main_loop_type()
	var path := _class_path(name)
	var chain: Array = base_of(path)["chain"] if not path.is_empty() else []
	for unsaved: String in commands.get_buffers_differing_from_disk():
		if unsaved in chain or RegEx.create_from_string("\\bclass_name\\s+%s\\b" % name).search(str(commands.get_script_buffer_text(unsaved))) != null:
			return "" # it may be right once it is saved
	return problem


static func script_problem(path: String) -> String:
	var extension := path.get_extension().to_lower()
	if extension in ["tscn", "scn"]:
		return "'%s' is a scene, not a script. Run it with run_headless_scene." % path
	if extension == "cs" and not ClassDB.class_exists("CSharpScript"):
		return "This editor is not a Godot .NET build, so it cannot run C# scripts: %s. Open the project with the .NET version of Godot, or write the script in GDScript." % path
	if extension != "gd":
		# By its name: to load a .tres file could run a script that is attached to it.
		if extension in ["tres", "res"] or not extension in ResourceLoader.get_recognized_extensions_for_type("Script"):
			return "'%s' is not a script that Godot can run with --script." % path
		return _other_language_problem(path)
	if FileAccess.open(path, FileAccess.READ) == null:
		return "The script '%s' cannot be read: %s." % [path, error_string(FileAccess.get_open_error())]
	var found := base_of(path)
	if found["abstract"]:
		return "'%s' is @abstract, so Godot cannot run it. Run a script that extends it, or remove @abstract." % path
	var native := native_of(path)
	if native.is_empty() or ClassDB.is_parent_class(native, "MainLoop"):
		return ""
	var chain: Array = found["chain"]
	var via := " (through %s)" % ", ".join(PackedStringArray(chain.slice(1))) if chain.size() > 1 else ""
	var text := "'%s' extends %s%s, but Godot can only run a script on its own when it extends SceneTree or MainLoop." % [path, native, via]
	if found["implicit"]:
		text = "'%s' has no 'extends' line at its top%s, so it is a RefCounted, but Godot can only run a script on its own when it extends SceneTree or MainLoop." % [chain.back(), " and '%s' extends it" % path if chain.size() > 1 else ""]
	if ClassDB.is_parent_class(native, "Node"):
		return text + " Nothing was started. To run a Node script, attach it to a node in a scene and use run_headless_scene; or write a script that extends SceneTree and adds the node to root in _initialize()."
	return text + " Nothing was started. Change it to 'extends SceneTree', put the code in _initialize() and call quit() at the end."


static func _other_language_problem(path: String) -> String:
	var native := native_of(path)
	if native.is_empty() or ClassDB.is_parent_class(native, "MainLoop"):
		return ""
	if path.get_extension().to_lower() == "cs":
		# The editor may still have the class as it was before the last build.
		var written := RegEx.create_from_string("\\bclass\\s+%s\\s*:\\s*(?:global::)?(?:Godot\\.)?(\\w+)" % path.get_file().get_basename()).search(FileAccess.get_file_as_string(path))
		if written != null and ClassDB.class_exists(written.get_string(1)) and ClassDB.is_parent_class(written.get_string(1), "MainLoop"):
			if FileAccess.get_modified_time(path) <= assembly_time():
				return ""
			return "The class in '%s' extends %s now, but it was %s when the project was built. Run build_csharp first. Nothing was started." % [path, written.get_string(1), native]
	return "The class in '%s' derives from %s, but Godot can only run a script on its own when it derives from SceneTree or MainLoop. Nothing was started.%s" % [path, native, " If you have changed the class since the last build, run build_csharp first." if path.get_extension().to_lower() == "cs" else ""]


## When the project's C# code was built last, 0 if never.
static func assembly_time() -> int:
	const FOLDER := "res://.godot/mono/temp/bin/Debug"
	var built := 0
	if DirAccess.dir_exists_absolute(FOLDER):
		for file: String in DirAccess.get_files_at(FOLDER):
			if file.get_extension() == "dll":
				built = maxi(built, FileAccess.get_modified_time(FOLDER.path_join(file)))
	return built


static func project_problem() -> String:
	var name := _main_loop_type()
	if name.is_empty() or (ClassDB.class_exists(name) and ClassDB.is_parent_class(name, "MainLoop")):
		return ""
	var what := "The project setting application/run/main_loop_type is '%s', " % name
	var todo := " Godot cannot start any scene of this project. Nothing was started. Set it to SceneTree (the default), or to a class_name that extends SceneTree."
	if ClassDB.class_exists(name):
		return what + "which is no MainLoop." + todo
	for entry: Dictionary in ProjectSettings.get_global_class_list():
		if entry["class"] != name:
			continue
		var path := str(entry["path"])
		if not FileAccess.file_exists(path):
			return what + "but its script %s does not exist." % path + todo
		var found := base_of(path)
		var native := native_of(path)
		if not native.is_empty() and not ClassDB.is_parent_class(native, "MainLoop"):
			return what + "whose script %s extends %s." % [path, native] + todo
		if path.get_extension() == "gd" and not found["runs"] and _does_not_load(path):
			return what + "but its script %s does not compile. Godot cannot start any scene of this project. Nothing was started. Correct the script (validate_script shows the errors)." % path
		return ""
	return what + "but there is no class with that name." + todo


## The setting as a new process reads it, or "" when more than one value is
## there and the process decides which one counts.
static func _main_loop_type() -> String:
	const KEY := "run/main_loop_type"
	var project := ConfigFile.new()
	if project.load("res://project.godot") != OK:
		return ""
	if _has_variant(project, KEY):
		return ""
	var value := str(project.get_value("application", KEY, "SceneTree"))
	var overridden := ""
	for file: String in ["res://override.cfg", str(project.get_value("application", "config/project_settings_override", ""))]:
		if file.is_empty() or not FileAccess.file_exists(file):
			continue
		var config := ConfigFile.new()
		if config.load(file) != OK or _has_variant(config, KEY):
			return ""
		if not config.has_section_key("application", KEY):
			continue
		var other := str(config.get_value("application", KEY))
		if not overridden.is_empty() and other != overridden:
			return ""
		overridden = other
	if not overridden.is_empty() and overridden != value:
		# Godot 4.6 has a setting that turns override files off.
		return "" if project.has_section_key("application", "config/disable_project_settings_override") else overridden
	return value


## Is there a value for a feature ("key.windows")?
static func _has_variant(config: ConfigFile, key: String) -> bool:
	if config.has_section("application"):
		for found: String in config.get_section_keys("application"):
			if found.begins_with(key + "."):
				return true
	return false


## The class of Godot that a script ends up with, "" when that cannot be told.
## GDScript is only read, never loaded: that could run parts of it in the editor.
static func native_of(path: String) -> String:
	if path.get_extension().to_lower() == "gd":
		return base_of(path)["native"]
	var script := load(path) as Script
	return str(script.get_instance_base_type()) if script != null else ""


static func _does_not_load(path: String) -> bool:
	var script := ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE) as Script
	return script == null or str(script.get_instance_base_type()).is_empty()


## Follows 'extends' from file to file. native: the class of Godot at the end,
## "" when that cannot be told. chain: the files. implicit: the last one has no
## 'extends'. abstract: the first one is @abstract. runs: loading it
## could run something, because a file is a @tool script or preloads others.
static func base_of(path: String) -> Dictionary:
	var out := {"native": "", "chain": [], "implicit": false, "abstract": false, "runs": false}
	var at := path
	var inner := ""
	while (not at in out["chain"] or not inner.is_empty()) and out["chain"].size() < _MAX_DEPTH:
		out["chain"].append(at)
		if at.get_extension().to_lower() != "gd" or not FileAccess.file_exists(at):
			return out
		var text := FileAccess.get_file_as_string(at)
		if text.is_empty() and not FileAccess.get_file_as_bytes(at).is_empty():
			return out # no UTF-8
		out["runs"] = out["runs"] or text.contains("@tool") or text.contains("preload")
		var head := header(text) if inner.is_empty() else inner_header(text, inner)
		inner = head["inner"]
		if at == path:
			out["abstract"] = head["abstract"]
		var base: String = head["extends"]
		if head["unclear"]:
			return out
		if base.is_empty():
			out["native"] = "RefCounted"
			out["implicit"] = true
			return out
		# As Godot looks for it: a class of the project cannot have the name of one of its own.
		if not head["is_path"] and ClassDB.class_exists(base):
			out["native"] = base if inner.is_empty() else ""
			return out
		at = _path_of(base, at) if head["is_path"] else _class_path(base)
		if at.is_empty():
			break
	return out


## The file that 'extends "..."' in the script `from` means.
static func _path_of(path: String, from: String) -> String:
	if path.begins_with("uid://"):
		var id := ResourceUID.text_to_id(path)
		return ResourceUID.get_id_path(id) if ResourceUID.has_id(id) else ""
	return from.get_base_dir().path_join(path).simplify_path() if path.is_relative_path() else path


## The script behind the name of a class or autoload of the project, or "".
static func _class_path(name: String) -> String:
	for entry: Dictionary in ProjectSettings.get_global_class_list():
		if entry["class"] == name:
			return str(entry["path"])
	return _path_of(str(ProjectSettings.get_setting("autoload/" + name, "")).trim_prefix("*"), "res://")


## The 'extends' of a class inside a script, in the form of header(). When that
## is a class beside it, that one counts. One that is deeper inside is unclear.
static func inner_header(text: String, inner: String, depth := 0) -> Dictionary:
	var found := RegEx.create_from_string("(?m)^class[ \\t]+%s\\b[ \\t]*(extends\\b[^:#\"'\\n]*(?:\"[^\"\\n]*\"|'[^'\\n]*')?[^:#\\n]*)?:" % inner).search_all(text)
	if found.size() != 1 or depth > _MAX_DEPTH:
		return {"extends": "", "is_path": false, "inner": "", "abstract": false, "unclear": true}
	var out := header(found[0].get_string(1))
	if out["extends"].is_empty():
		# It can also be the first line of the class.
		var body := header(text.substr(found[0].get_end()))
		if not body["extends"].is_empty():
			out = body
	if not out["is_path"] and RegEx.create_from_string("(?m)^class[ \\t]+%s\\b" % out["extends"]).search(text) != null and not out["extends"].is_empty():
		return inner_header(text, out["extends"], depth + 1) if out["inner"].is_empty() else {"extends": "", "is_path": false, "inner": "", "abstract": false, "unclear": true}
	return out


## What stands before the first statement of a script: {extends, is_path, inner,
## abstract, unclear}. inner: the class inside that script, for "a.gd".Inner.
## unclear: there is something this does not know.
static func header(text: String) -> Dictionary:
	var out := {"extends": "", "is_path": false, "inner": "", "abstract": false, "unclear": false}
	const STRING := "(?:\"\"\"[\\s\\S]*?\"\"\"|\'\'\'[\\s\\S]*?\'\'\'|\"(?:\\\\[\\s\\S]|[^\"\\\\])*\"|\'(?:\\\\[\\s\\S]|[^\'\\\\])*\')"
	const GAP := "(?:[ \\t]|\\\\\\r?\\n)*"
	var skip := RegEx.create_from_string("\\G(?:[\\s;\\x{FEFF}]|\\\\\\r?\\n|#[^\\n]*|" + STRING + ")+")
	var annotation := RegEx.create_from_string("\\G@" + GAP + "(\\w+)" + GAP + "(\\((?:" + STRING + "|[^()\"\'])*\\))?")
	var named := RegEx.create_from_string("\\Gclass_name\\b" + GAP + "\\w+")
	var base := RegEx.create_from_string("\\Gextends\\b" + GAP + "(?:(" + STRING + ")|(\\w+))(?:" + GAP + "\\." + GAP + "(\\w+))?(" + GAP + "\\.)?")
	var statement := RegEx.create_from_string("\\G(?:var|const|func|static|signal|enum|class)\\b")
	var abstract := false
	var at := 0
	while at < text.length():
		var hit := skip.search(text, at)
		if hit == null:
			hit = annotation.search(text, at)
			if hit != null and hit.get_string(1) == "abstract":
				abstract = true
		if hit == null:
			hit = named.search(text, at)
		if hit == null:
			hit = base.search(text, at)
			if hit == null:
				out["unclear"] = statement.search(text, at) == null
				break
			var quoted := hit.get_string(1)
			out["is_path"] = not quoted.is_empty()
			var marks := 3 if quoted.length() >= 6 and quoted[0] == quoted[1] else 1
			out["extends"] = quoted.substr(marks, quoted.length() - 2 * marks) if out["is_path"] else hit.get_string(2)
			out["inner"] = hit.get_string(3)
			out["unclear"] = not hit.get_string(4).is_empty()
			out["abstract"] = abstract
			break
		at = hit.get_end()
	return out
