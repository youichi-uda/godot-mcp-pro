@tool
extends "res://addons/godot_mcp/commands/headless_commands.gd"

## C# support for Godot .NET projects.
##
## Godot exposes no scripting API for the editor's own C# build (the GodotSharp
## class has no methods), so the build runs the dotnet CLI on the project's
## solution or .csproj, the same files the editor's Build button uses, into
## the same output folder (.godot/mono/temp/bin/<configuration>). The .NET editor
## notices the new assembly and reloads it by itself (measured on 4.7.2 .NET).
##
## It extends headless_commands.gd only for its process helpers (runner script,
## exit code, killing a process tree); get_commands() below replaces its list.

const _BUILD_DEFAULT_TIMEOUT_SEC := 300.0
const _BUILD_MAX_TIMEOUT_SEC := 1800.0
const MAX_DIAGNOSTICS := 200
const _CSHARP_PROJECT_TYPE_GUID := "{FAE04EC0-301F-11D3-BF4B-00C04F79EFBC}"


func get_commands() -> Dictionary:
	return {
		"build_csharp": _build_csharp,
	}


## True when this editor is a Godot .NET build (it can load and run C#).
static func is_dotnet_editor() -> bool:
	return ClassDB.class_exists("CSharpScript")


## The assembly name Godot uses for this project: dotnet/project/assembly_name
## (the .NET editor fills it in), else the project name made safe for a file
## name the way Godot does it (spaces are kept), else "UnnamedProject".
static func assembly_name() -> String:
	var name := str(ProjectSettings.get_setting("dotnet/project/assembly_name", "")).strip_edges()
	if name.is_empty():
		name = get_safe_dir_name(str(ProjectSettings.get_setting("application/config/name", "")))
	if name.is_empty():
		name = "UnnamedProject"
	return name


## res:// path of the project's .csproj, or "" when there is none.
static func find_csproj() -> String:
	var preferred := "res://%s.csproj" % assembly_name()
	if FileAccess.file_exists(preferred):
		return preferred
	for f: String in DirAccess.get_files_at("res://"):
		if f.get_extension().to_lower() == "csproj":
			return "res://" + f
	return ""


## res:// path of the solution the editor builds, or "".
static func find_solution() -> String:
	var sln_dir := str(ProjectSettings.get_setting("dotnet/project/solution_directory", "")).strip_edges()
	var base := "res://" if sln_dir.is_empty() else ("res://" + sln_dir.trim_prefix("res://")).trim_suffix("/") + "/"
	for ext: String in ["sln", "slnx"]:
		var p := "%s%s.%s" % [base, assembly_name(), ext]
		if FileAccess.file_exists(p):
			return p
	return ""


## Version of the Godot.NET.Sdk package that matches this editor. Read from the
## packages shipped next to the editor when they are there; otherwise built from
## the engine version (4.7.2, 4.8.0-rc.3, ...).
static func godot_sdk_version() -> String:
	var exe_dir := OS.get_executable_path().get_base_dir()
	for dir: String in [exe_dir.path_join("GodotSharp/Tools/nupkgs"), exe_dir.path_join("../Resources/GodotSharp/Tools/nupkgs")]:
		if DirAccess.dir_exists_absolute(dir):
			for f: String in DirAccess.get_files_at(dir):
				if f.begins_with("Godot.NET.Sdk.") and f.ends_with(".nupkg"):
					return f.trim_prefix("Godot.NET.Sdk.").trim_suffix(".nupkg")
	var v := Engine.get_version_info()
	var version := "%d.%d.%d" % [v.major, v.minor, v.patch]
	var status := str(v.get("status", "stable"))
	if status != "stable":
		var re := RegEx.create_from_string("^([a-z]+)(\\d+)$")
		var m := re.search(status)
		version += "-" + (("%s.%s" % [m.get_string(1), m.get_string(2)]) if m else status)
	return version


## The TargetFramework of the editor's own template (GodotTools.ProjectEditor):
## net8.0 up to Godot 4.7, net10.0 from 4.8 (its GodotSharp package supports
## nothing older).
static func target_framework() -> String:
	var v := Engine.get_version_info()
	return "net10.0" if (v.major > 4 or (v.major == 4 and v.minor >= 8)) else "net8.0"


## Writes the .csproj and .sln the editor's "Create C# solution" would write,
## when the project has none. Returns the paths it created (empty when both
## already existed) or {"error": message}. command: any command object; it saves
## the project setting.
static func ensure_csharp_project(command: Node) -> Dictionary:
	var created: Array = []
	var name := assembly_name()
	var csproj := find_csproj()
	if csproj.is_empty():
		csproj = "res://%s.csproj" % name
		var text := "<Project Sdk=\"Godot.NET.Sdk/%s\">\n  <PropertyGroup>\n    <TargetFramework>%s</TargetFramework>\n    <EnableDynamicLoading>true</EnableDynamicLoading>\n  </PropertyGroup>\n</Project>\n" % [godot_sdk_version(), target_framework()]
		if write_file_atomic(csproj, text, false) != OK:
			return {"error": "Could not write %s" % csproj}
		created.append(csproj)
	if find_solution().is_empty() and str(ProjectSettings.get_setting("dotnet/project/solution_directory", "")).strip_edges().is_empty():
		var sln := "res://%s.sln" % name
		var guid := _guid()
		var proj_file := csproj.get_file()
		var lines := PackedStringArray([
			"Microsoft Visual Studio Solution File, Format Version 12.00",
			"# Visual Studio 2012",
			"Project(\"%s\") = \"%s\", \"%s\", \"%s\"" % [_CSHARP_PROJECT_TYPE_GUID, proj_file.get_basename(), proj_file, guid],
			"EndProject",
			"Global",
			"\tGlobalSection(SolutionConfigurationPlatforms) = preSolution",
			"\tDebug|Any CPU = Debug|Any CPU",
			"\tExportDebug|Any CPU = ExportDebug|Any CPU",
			"\tExportRelease|Any CPU = ExportRelease|Any CPU",
			"\tEndGlobalSection",
			"\tGlobalSection(ProjectConfigurationPlatforms) = postSolution",
		])
		for cfg: String in ["Debug", "ExportDebug", "ExportRelease"]:
			lines.append("\t\t%s.%s|Any CPU.ActiveCfg = %s|Any CPU" % [guid, cfg, cfg])
			lines.append("\t\t%s.%s|Any CPU.Build.0 = %s|Any CPU" % [guid, cfg, cfg])
		lines.append("\tEndGlobalSection")
		lines.append("EndGlobal")
		# With a byte order mark, as Visual Studio writes it: without one, MSBuild
		# reads the file in the code page of the system and does not find a
		# project whose name is not ASCII (MSB5013).
		if write_file_atomic(sln, char(0xFEFF) + "\n".join(lines) + "\n", false) != OK:
			return {"error": "Could not write %s" % sln}
		created.append(sln)
	if str(ProjectSettings.get_setting("dotnet/project/assembly_name", "")).strip_edges().is_empty():
		var failed: Dictionary = command.prepare_project_settings_write()
		if failed.is_empty():
			var before := {"dotnet/project/assembly_name": ProjectSettings.get_setting("dotnet/project/assembly_name", null)}
			ProjectSettings.set_setting("dotnet/project/assembly_name", name)
			failed = command.save_project_settings_checked(before)
		if not failed.is_empty():
			return {"error": "The project setting dotnet/project/assembly_name was not saved: %s" % failed["error"]["message"]}
	return {"created": created, "csproj": csproj}


static func _guid() -> String:
	var hex := ""
	for i in 16:
		hex += "%02X" % (randi() % 256)
	return "{%s-%s-%s-%s-%s}" % [hex.substr(0, 8), hex.substr(8, 4), hex.substr(12, 4), hex.substr(16, 4), hex.substr(20, 12)]


## The dotnet executable: the parameter, else DOTNET_ROOT, else the usual install
## locations, else "dotnet" from PATH. A GUI editor on macOS does not inherit the
## shell's PATH, which is why the fixed locations are tried first.
static func find_dotnet(explicit: String = "") -> String:
	if not explicit.is_empty():
		return explicit
	var exe := "dotnet.exe" if OS.get_name() == "Windows" else "dotnet"
	var candidates: Array = []
	var root := OS.get_environment("DOTNET_ROOT")
	if not root.is_empty():
		candidates.append(root.path_join(exe))
	if OS.get_name() == "Windows":
		for env: String in ["ProgramFiles", "ProgramW6432"]:
			var pf := OS.get_environment(env)
			if not pf.is_empty():
				candidates.append(pf.replace("\\", "/").path_join("dotnet").path_join(exe))
	else:
		candidates.append_array(["/usr/local/share/dotnet/dotnet", "/opt/homebrew/bin/dotnet", "/usr/local/bin/dotnet", "/usr/share/dotnet/dotnet", "/usr/lib/dotnet/dotnet", "/usr/bin/dotnet", "/snap/bin/dotnet"])
	var home := OS.get_environment("USERPROFILE" if OS.get_name() == "Windows" else "HOME")
	if not home.is_empty():
		candidates.append(home.replace("\\", "/").path_join(".dotnet").path_join(exe))
	for c: String in candidates:
		if FileAccess.file_exists(c):
			return c
	return "dotnet"


func _build_csharp(params: Dictionary) -> Dictionary:
	var payload := await build(params)
	if payload.has("error_response"):
		return payload["error_response"]
	for key: String in ["errors", "warnings"]:
		payload[key] = (payload[key] as Array).slice(0, MAX_DIAGNOSTICS)
	return success(payload)


## Runs the build and returns the result payload, with all errors and warnings, or {"error_response": ...}.
## Used by build_csharp and by validate_script for .cs files.
func build(params: Dictionary) -> Dictionary:
	var csproj := find_csproj()
	if csproj.is_empty():
		return {"error_response": error_not_found(
			"C# project (.csproj)",
			"This project has no .csproj yet. create_script with a .cs path creates one (the same files as the editor's Project > Tools > C# > Create C# solution)."
		)}
	var target := find_solution()
	if target.is_empty():
		target = csproj
	var configuration := optional_string(params, "configuration", "Debug")
	if not configuration.is_valid_identifier():
		return {"error_response": error_invalid_params("configuration must be a plain name such as Debug, ExportDebug or ExportRelease")}
	var timeout_sec := clampf(optional_float(params, "timeout_sec", _BUILD_DEFAULT_TIMEOUT_SEC), 5.0, _BUILD_MAX_TIMEOUT_SEC)
	var dotnet := find_dotnet(optional_string(params, "dotnet_path", ""))
	var is_windows := OS.get_name() == "Windows"
	if (dotnet.contains("/") or dotnet.contains("\\")) and not FileAccess.file_exists(dotnet):
		return {
			"success": false, "project": csproj, "errors": [], "warnings": [], "error_count": 0, "warning_count": 0,
			"message": "The dotnet CLI was not found (%s does not exist). Install the .NET SDK (this Godot needs .NET %s or later) or pass dotnet_path." % [dotnet, target_framework().trim_prefix("net")],
		}

	var target_abs := ProjectSettings.globalize_path(target)
	var args: Array = ["build", target_abs, "-c", configuration, "-nologo", "-v", "q", "-clp:NoSummary", "-nodeReuse:false"]
	for a: Variant in [dotnet, target_abs]:
		if str(a).contains("\"") or str(a).contains("\n") or (is_windows and str(a).contains("%")):
			return {"error_response": error_invalid_params("Path %s contains a character the build runner cannot pass safely" % str(a))}

	_run_counter += 1
	var paths := RunPaths.new("user://mcp_dotnet_%d_%d" % [OS.get_process_id(), _run_counter], is_windows)
	paths.cleanup()
	var shell := _shell_invocation(dotnet, args, paths, is_windows)
	if shell.is_empty():
		paths.cleanup()
		return {"error_response": error_internal("Could not prepare the build runner script under user://")}
	var started := Time.get_ticks_msec()
	var pid := OS.create_process(shell[0], shell[1])
	if pid <= 0:
		paths.cleanup()
		return {"error_response": error_internal("Failed to start the dotnet build")}
	var timed_out := false
	while OS.is_process_running(pid):
		await get_tree().create_timer(_POLL_INTERVAL_SEC).timeout
		if (Time.get_ticks_msec() - started) / 1000.0 >= timeout_sec and OS.is_process_running(pid):
			timed_out = true
			_kill_process_tree(pid)
			await _await_process_exit(pid, _KILL_CONFIRM_SEC)
			break
	await get_tree().create_timer(0.2).timeout
	var read: Variant = await _read_log(paths.log_path)
	var output: String = read if read != null else ""
	var exit_text := _read_text(paths.exit_path).strip_edges()
	var exit_code := exit_text.to_int() if exit_text.is_valid_int() else -1
	paths.cleanup()
	var duration := snappedf((Time.get_ticks_msec() - started) / 1000.0, 0.01)

	var parsed := parse_build_output(output)
	var errors: Array = parsed.errors
	var warnings: Array = parsed.warnings
	for item: Dictionary in errors + warnings:
		if str(item.get("project", "")).to_lower() == csproj.to_lower():
			item.erase("project")  # only of others
	var ok := exit_code == 0 and not timed_out and errors.is_empty()
	var result := {
		"success": ok,
		"project": csproj,
		"built": target,
		"configuration": configuration,
		"exit_code": exit_code,
		"duration_sec": duration,
		"error_count": errors.size(),
		"warning_count": warnings.size(),
		"errors": errors,
		"warnings": warnings,
		"command": "%s %s" % [dotnet, " ".join(PackedStringArray(args.map(func(x): return str(x))))],
	}
	for e: Dictionary in errors:
		var code := str(e.get("code", ""))
		if code == "NETSDK1045" or code == "NU1202":
			var tfm := target_framework()
			var sdk_ver := tfm.trim_prefix("net")
			result["message"] = "The project targets a .NET version that the installed .NET SDK or the Godot packages do not match. This Godot needs the .NET %s SDK or newer (https://dotnet.microsoft.com/download/dotnet/%s), and <TargetFramework>%s</TargetFramework> in the .csproj." % [sdk_ver, sdk_ver, tfm]
			break
	if not is_dotnet_editor():
		result["note"] = "This editor is not a Godot .NET build, so it cannot load or run the assembly; the build itself still checks the C# code."
	if timed_out:
		result["timed_out"] = true
		result["message"] = "The build exceeded timeout_sec=%s and was stopped.%s" % [str(timeout_sec), " What it had printed is not known: the file with its output could not be opened." if read == null else ""]
	elif read == null and not ok:
		result["message"] = "The build ended with code %d, but what it printed is not known: the file with its output could not be opened. Errors and warnings are missing here." % exit_code
	elif not ok and errors.is_empty():
		# dotnet missing, restore failure without a parsable line, ...
		var tail := output.substr(maxi(0, output.length() - 4000)).strip_edges()
		result["output"] = tail
		if exit_code == 9009 or exit_code == 127 or tail.contains("is not recognized") or tail.contains("not found"):
			result["message"] = "The dotnet CLI was not found (%s). Install the .NET SDK (this Godot needs .NET %s or later) or pass dotnet_path." % [dotnet, target_framework().trim_prefix("net")]
		else:
			result["message"] = "The build failed without a compiler error; see output."
	elif ok:
		if read == null:
			result["message"] = "The build ended with code 0. Its warnings are not known: the file with its output could not be opened."
		# Give the .NET editor a moment to see the new assembly and reload it.
		for i in 3:
			await get_tree().process_frame
	return result


## Parses MSBuild console lines:
##   C:\p\Player.cs(8,26): error CS1002: ; expected [C:\p\Game.csproj]
##   C:\p\Game.csproj : error NU1101: Unable to find package ...
## Returns {"errors": [...], "warnings": [...]}, each item
## {file, line, column, code, message}; duplicates (a solution build repeats
## them) are dropped.
static func parse_build_output(output: String) -> Dictionary:
	var located := RegEx.create_from_string("^\\s*(.+?)\\((\\d+),(\\d+)(?:,\\d+,\\d+)?\\)\\s*:\\s*(error|warning)\\s+([A-Za-z]+\\d+)\\s*:\\s*(.*?)(?:\\s+\\[([^\\]]+)\\])?\\s*$")
	var general := RegEx.create_from_string("^\\s*(.*?)\\s*:\\s*(error|warning)\\s+([A-Za-z]+\\d+)\\s*:\\s*(.*?)(?:\\s+\\[([^\\]]+)\\])?\\s*$")
	var errors: Array = []
	var warnings: Array = []
	var seen := {}
	for raw: String in output.split("\n"):
		var line := raw.strip_edges(false, true)
		if line.is_empty():
			continue
		var item := {}
		var severity := ""
		var project := ""
		var m := located.search(line)
		if m:
			severity = m.get_string(4)
			item = {
				"file": _to_res_path(m.get_string(1)),
				"line": m.get_string(2).to_int(),
				"column": m.get_string(3).to_int(),
				"code": m.get_string(5),
				"message": m.get_string(6),
			}
			project = m.get_string(7)
		else:
			m = general.search(line)
			if m == null:
				continue
			severity = m.get_string(2)
			item = {"code": m.get_string(3), "message": m.get_string(4)}
			project = m.get_string(5)
			var where := m.get_string(1)
			if not where.is_empty():
				item["file"] = _to_res_path(where)
		if not project.is_empty():
			item["project"] = _to_res_path(project.get_slice("::", 0))
		var key := "%s|%s|%s|%s|%s" % [severity, item.get("file", ""), item.get("line", 0), item.get("column", 0), item.code + item.message]
		if seen.has(key):
			continue
		seen[key] = true
		if severity == "error":
			errors.append(item)
		else:
			warnings.append(item)
	return {"errors": errors, "warnings": warnings}


static func _to_res_path(native: String) -> String:
	var p := native.strip_edges().replace("\\", "/")
	var root := ProjectSettings.globalize_path("res://").replace("\\", "/")
	if p.to_lower().begins_with(root.to_lower()):
		return "res://" + p.substr(root.length())
	return p
