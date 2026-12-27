@tool
extends "res://addons/godot_mcp/commands/reference_commands.gd"

## Checkpoints: what the project held before the AI changed it, what changed
## since and by whom, and putting it back (docs/drafts/undo-design-v1.25.md).
##
## The router calls before() and after() around every tool. The History tab of
## the panel uses the same functions as the four tools, but may do more: a tool
## call only ever puts back what tools changed and nobody else touched since.
## There is no parameter for more, because the server cannot check whether the
## user really allowed it.
##
## Extends the reference commands for their backup checks and load tests.

const CheckpointStore := preload("res://addons/godot_mcp/utils/checkpoint_store.gd")
const Snapshot := preload("res://addons/godot_mcp/utils/project_snapshot.gd")
const FileStore := preload("res://addons/godot_mcp/utils/file_store.gd")
const ToolEffects := preload("res://addons/godot_mcp/utils/tool_effects.gd")
const LineDiff := preload("res://addons/godot_mcp/utils/line_diff.gd")
const EditedResources := preload("res://addons/godot_mcp/utils/edited_resources.gd")
const ResourceCommands := preload("res://addons/godot_mcp/commands/resource_commands.gd")
const EditorCommands := preload("res://addons/godot_mcp/commands/editor_commands.gd")

const ROOT := CheckpointStore.ROOT
const ASIDE := ROOT + "/aside"
const JOURNAL := ROOT + "/restore.json"
const UNSAVED_RESOURCE := "it was changed in the editor and is not saved. Save it first (save_all, or Ctrl+S in Godot), then it can be put back"
const LAYOUT_SETTING := "audio/buses/default_bus_layout"
const DEFAULT_LAYOUT := "res://default_bus_layout.tres"
const PLACING := ASIDE + "/placing"  # all old files are aside, new ones are coming
const OPTIONS := ROOT + "/options.json"

const END_AFTER_SEC := 600
const LONGEST_TOOL_SEC := 2100  # builds and exports may take 1800
const WAIT_FOR_COPIES_SEC := 10.0
## A tool that ran longer than this may not be the only one who wrote meanwhile.
const WAIT_FOR_TOOL_SEC := 15.0
const MAX_LOADED := 200  # files that are loaded to see whether they still work
const MAX_SETTING_TEXT := 2000  # characters that a difference shows
const LONG_TOOL_SEC := 1.0
const MAX_DIFF_BYTES := 2 * 1024 * 1024

## Something in the list of checkpoints or in the state changed (for the panel).
signal changed
## A tool that can change something has ended (for the list in the panel).
signal tool_ended

var store := CheckpointStore.new()
var index := Snapshot.new(store.files)
## Start a checkpoint when a tool is about to change something.
var auto := true
## The checkpoint that is open, "" if none.
var current := ""
## Why no checkpoint could be made: {message, files}. Tools that change something
## are refused until there is one, or until the person says to go on without.
var blocked := {}
## The person chose to go on without copies (until the editor closes).
var without := false
## A restore that did not end (the editor stopped in the middle): its journal.
var interrupted := {}
var restoring := false
## Files are being replaced right now: nobody else looks at them until the log
## says who did it.
var _placing := false

var _warm := false  # every file was looked at in this session
var _started := false
var _looking := false
var _thread: Thread = null
var _running: Array = []  # tickets of the tools that are running
var _last_tool := 0.0
var _last_signed := 0.0
var _index_changed := false
var _index_saved := 0.0
var _settings := {}  # setting -> value as text, when project.godot was last read
var _saved_in_editor := {}  # path -> {who, ids}: saved by Godot, not yet looked at. ids: the content then
var _earlier := {}  # path -> {id: true}: what files had in them before, since the editor was started
var _generated := {}  # .import file -> true: Godot made it, nobody else
var _adding := 0  # how many checkpoints are being written
var _beginning := false
var _preparing := 0  # tools that are between before() and their work
var _project_file_seen := 0.0
var _wanted := false  # a tool waits for the first copies
var _edited_by_person := {}  # scene path -> true: edited, not yet saved
var _edited_by_tool := {}
var _hooked := {}
var _opened := false
var _warming := false
var _edits_meanwhile := {}  # scene path -> true: edited while files are put back
var _person_before := {}  # scene path -> true: a checkpoint has the person's edits, the file has not
var _tool_before := {}  # the same for a tool's edits
var _resources := EditedResources.new()
var _edit_count := {}  # scene path -> how often it was edited
var _owed := {}  # path -> {sha, stamp, who, ask, tool}: a tool wrote it, and it could not be copied yet
var _not_logged: Array = []  # versions of a person that the log does not have yet, with "who"
var _layout := DEFAULT_LAYOUT  # the audio buses, when files were put back
var _buses: Variant = null  # what the buses in the editor were then, when they are put back as well
var _as_written := {}  # path -> content in the editor when files were put back (resources)
var _shader_editors: Node = null  # the TabContainer of the shader editor
var _throws_scenes_away := RegEx.create_from_string("reload_scene|close_scene|restart_editor")
var _throws_scripts_away := RegEx.create_from_string("reload_open|close_file|restart_editor")
var _throws_text_away := RegEx.create_from_string("reload_open|close_file|restart_editor|get_base_editor|set_text|\\.text\\b")
var _restoring_from := ""  # this checkpoint must not be deleted to make room
var _left_by_tool := {}  # scene path -> hash of it when the tools had paused; 0 when that is not known
var _looker: Snapshot = null  # looks at the files in a thread
var _classes := {}  # class_name -> the script that Godot takes for it
var _mending := false
var _just_edited := {}  # scene path -> [ticks, frame]: the title of its tab may not show it yet


func get_commands() -> Dictionary:
	return {
		"checkpoint_create": _checkpoint_create,
		"checkpoint_list": _checkpoint_list,
		"checkpoint_diff": _checkpoint_diff,
		"checkpoint_restore": _checkpoint_restore,
	}


func _ready() -> void:
	if editor_plugin == null:
		return
	editor_plugin.scene_saved.connect(_on_scene_saved)
	editor_plugin.resource_saved.connect(_on_resource_saved)
	editor_plugin.scene_changed.connect(_on_scene_changed)
	editor_plugin.scene_closed.connect(_on_scene_closed)
	EditorInterface.get_resource_filesystem().resources_reimported.connect(_on_reimported)
	EditorInterface.get_resource_filesystem().resources_reimporting.connect(_on_reimporting)
	EditorInterface.get_resource_filesystem().filesystem_changed.connect(_mend_classes)
	_start.call_deferred()


func _exit_tree() -> void:
	index.cancelled = true
	if _looker != null:
		_looker.cancelled = true
	if _thread != null and _thread.is_started():
		_thread.wait_to_finish()
	if _started:
		if _index_changed and _warm:
			index.save(ROOT.path_join("index.json"))
		if not current.is_empty():
			store.update(current, {"ended": Time.get_unix_time_from_system()})
		store.sign_out()


func _process(_delta: float) -> void:
	var now := Time.get_unix_time_from_system()
	if editor_plugin != null and not restoring and now - _project_file_seen > 1.0:
		_project_file_seen = now
		notice_saved_project_file()
	if not _started:
		return
	if now - _last_signed > 15.0:
		_last_signed = now
		store.sign_in()  # also while files are put back, or another editor takes the lock
		if not restoring:
			_check_journal()
	if restoring:
		return
	if _index_changed and not _looking and now - _index_saved > 30.0:
		_save_index()
	if now - _last_tool > 0.5 and _busy().is_empty():
		_note_tool_scenes()
	if not current.is_empty() and _busy().is_empty() and now - _last_tool > END_AFTER_SEC:
		_last_tool = now  # not again while this one is ending
		_end_by_itself()


## Reads what is on the disk and makes the first copies, in the background.
func _start() -> void:
	var options := FileStore.read_json(OPTIONS)
	auto = options.get("auto", true) != false
	if not auto and not DirAccess.dir_exists_absolute(ROOT):
		return
	await get_tree().create_timer(1.0).timeout
	var deadline := Time.get_ticks_msec() + 120000
	while is_inside_tree() and not _wanted and EditorInterface.get_resource_filesystem().is_scanning() and Time.get_ticks_msec() < deadline:
		await get_tree().create_timer(0.25).timeout
	if not is_inside_tree():
		return
	_hook_scenes()
	await _open_store()
	if auto and is_inside_tree():
		await _look_at_everything()
	if auto and is_inside_tree() and _warm and OS.get_environment("GODOT_MCP_CHECKPOINT_AT_START") != "0":
		await _begin_at_start()


## The first checkpoint as soon as the first copies are there, not only before
## the first tool: what an AI writes with its own file tools before it calls one
## is after it then, and can be undone. The copies are made anyway, so it costs
## the time of a checkpoint (0.8 s with 10,000 files, in the background) and
## hardly any room. One that no tool and no undo used goes away when it ends,
## and at the next start: an editor that is opened often without AI keeps none.
func _begin_at_start() -> void:
	_drop_unused_from_start()
	# A tool that waited for the copies goes first, and makes its own.
	for i in 10:
		await get_tree().process_frame
	while is_inside_tree() and (_beginning or _preparing > 0 or not _busy().is_empty()):
		await get_tree().process_frame
	if not is_inside_tree() or not current.is_empty() or restoring or not interrupted.is_empty() or not blocked.is_empty() or without or not auto:
		return
	_beginning = true
	var made := await begin("", "auto")
	_beginning = false
	if made.has("id") and current == made["id"]:
		store.update(current, {"at_start": true})
		changed.emit()


## Marks the open checkpoint as one that is needed: a tool changed something
## since it, or a person undid something with it.
func _note_used(id: String = current) -> void:
	if store.infos.has(id) and store.infos[id].get("at_start", false) and not store.infos[id].get("used", false):
		store.update(id, {"used": true})


## Checkpoints made at the start that nothing used, and that no editor has open.
func _drop_unused_from_start() -> void:
	var removed := false
	for id: String in store.ids():
		var info: Dictionary = store.infos.get(id, {})
		if id != current and info.get("at_start", false) and not info.get("used", false) and id != _restoring_from \
				and (info.has("ended") or not store.is_editor_open(int(info.get("pid", 0)))) and not id in [interrupted.get("before", ""), interrupted.get("of", "")]:
			removed = store.remove(id).is_empty() or removed
	if removed:
		store.prune(_needed(), index.files)


## Ten minutes without tools: the open checkpoint ends. One from the start that
## nothing used is not kept.
func _end_by_itself() -> void:
	var id := current
	var started := _last_tool
	await end_checkpoint()
	# A tool that came while it ended may go on in it: then it stays.
	if not id.is_empty() and current != id and store.infos.has(id) and store.infos[id].get("at_start", false) and not store.infos[id].get("used", false) \
			and not restoring and not _beginning and _adding == 0 and not _looking and _preparing == 0 and _busy().is_empty() and _last_tool == started:
		store.remove(id)
		store.prune(_needed(), index.files)
		changed.emit()


func _open_store() -> void:
	if _started:
		while not _opened and is_inside_tree():
			await get_tree().process_frame
		return
	_started = true
	store.sign_in()
	await _in_background(func() -> void:
		# Another editor may be deleting copies that it does not need.
		var locked := false
		for i in 50:
			locked = store.take_lock().is_empty()
			if locked:
				break
			OS.delay_msec(100)
		store.open()
		index.load_from(ROOT.path_join("index.json"))
		if locked:
			store.drop_lock())
	if not is_inside_tree():
		return
	# index.json is saved now and then, the log at once: after a crash the log
	# knows better. Such an entry has no time, so the file is read again.
	for id: String in store.ids():
		var lines: Variant = store.lines_since(id)
		if lines is Dictionary:
			for path: String in lines:
				_replay(path, str(lines[path][-1]["o"]))
		if not store.infos[id].has("ended") and not store.is_editor_open(int(store.infos[id].get("pid", 0))):
			store.update(id, {"ended": store.infos[id]["created"]})
	_opened = true
	_check_journal()
	changed.emit()


## Reads the list of checkpoints, if there is one, or waits until it is read.
func _open_store_if_any() -> void:
	if not _opened and (_started or DirAccess.dir_exists_absolute(ROOT)):
		await _open_store()
	else:
		refresh_list()


## Another editor of this project may have made or deleted checkpoints.
func refresh_list() -> void:
	if _opened and not restoring and not _looking and not _beginning and _adding == 0:
		store._refresh()


## Looks for a restore that did not end. Returns true while another editor of
## this project is putting files back right now.
func _check_journal() -> bool:
	if not interrupted.is_empty() and not restoring and not FileAccess.file_exists(JOURNAL) and not FileAccess.file_exists(JOURNAL + ".new"):
		interrupted = {}  # the person decided it in another editor
		store.held = {}
		changed.emit()
	if restoring or not interrupted.is_empty() or not (FileAccess.file_exists(JOURNAL) or FileAccess.file_exists(JOURNAL + ".new")):
		return false
	var journal := FileStore.read_json(JOURNAL)
	if journal.is_empty():
		return false  # it stopped while writing the journal, before any file
	if int(journal.get("pid", 0)) != OS.get_process_id() and store.is_editor_open(int(journal.get("pid", 0))):
		return true
	interrupted = journal
	_hold(journal.get("items", []))
	push_warning("[MCP] Godot stopped while files were being put back. Open MCP Pro > History to finish it or to go back.")
	changed.emit()
	return false


func _hold(items: Array) -> void:
	for item: Dictionary in items:
		for id: String in [item["from"], item["to"]]:
			store.held[id] = true


func _replay(path: String, id: String) -> void:
	if path.contains("#"):
		_settings[path.get_slice("#", 1)] = id
	elif id.is_empty():
		index.files.erase(path)
	elif index.id_at(path) != id:
		index.files[path] = [id, 0, 0, 0, index.kind_by_name(path)]


# ── Looking at the files ─────────────────────────────────────────────────────

## Runs a job in a thread and waits without stopping the editor.
func _in_background(job: Callable) -> Variant:
	while _thread != null:
		await get_tree().process_frame
		if not is_inside_tree():
			return null
	_thread = Thread.new()
	if _thread.start(job) != OK:
		_thread = null
		return job.call()
	# Most looks are over in a moment; a frame of an editor in the background
	# can take 100 ms.
	var soon := Time.get_ticks_msec() + 40
	while _thread.is_alive():
		if Time.get_ticks_msec() < soon:
			OS.delay_msec(1)
			continue
		await get_tree().process_frame
		if not is_inside_tree():
			return null  # _exit_tree() has ended the thread
	var result: Variant = _thread.wait_to_finish()
	_thread = null
	return result


func _save_index() -> void:
	_index_saved = Time.get_unix_time_from_system()
	_index_changed = false
	_looking = true
	await _in_background(Snapshot.save_files.bind(ROOT.path_join("index.json"), index.files.duplicate()))
	_looking = false


## Looks at the project and writes the log. list: find new files in every folder
## and compare the sizes too; without it only in the folders that changed.
## who: a function (change) -> who, for the changes found.
## Returns the files that could not be read or copied: [{path, why}].
func _look(list: bool, who: Callable, tool: String = "") -> Array:
	while _looking or _placing:
		await get_tree().process_frame
		if not is_inside_tree():
			return []
	_looking = true
	var saved := _saved_in_editor.keys()
	index.outputs = Snapshot.export_outputs()
	# The thread has an index of its own: this one is read all the time.
	_looker = index.copy()
	var result: Variant = await _in_background(_looker.look.bind(list))
	index.take(_looker)
	_looker = null
	_looking = false
	if result == null:
		return []
	_stage("looked")
	_write_log(result["changes"], who, tool)
	_forget_saves(saved)
	return result["failed"]


## The same for these files, at once.
func _look_at(paths: Array, force: bool, who: Callable, tool: String = "") -> Array:
	while _looking or _placing:
		await get_tree().process_frame
		if not is_inside_tree():
			return []
	var without_copy: Array = paths.filter(func(path: String) -> bool: return force and index.files.has(path) and not Snapshot.is_real(index.id_at(path)))
	var result := index.look_at(paths, force)
	for path: String in without_copy:
		if index.is_kept(index.id_at(path)):
			store.add_copy(path, index.files[path])
	_write_log(result["changes"], who, tool)
	_forget_saves(paths)
	return result["failed"]


## These files were looked at. A save that changed nothing must not name the
## author of what another program does to the file later.
func _forget_saves(paths: Array) -> void:
	for path: String in paths:
		_saved_in_editor.erase(path)


## journal: of the restore that made these changes.
## False when it could not be written.
func _write_log(changes: Array, who: Callable, tool: String, journal: Dictionary = {}) -> bool:
	if changes.is_empty():
		return true
	_index_changed = true
	var lines: Array = []
	var gone := {}
	for change: Dictionary in changes:
		if Snapshot.is_real(change["from"]):
			_earlier.get_or_add(change["path"], {})[change["from"]] = true
		if change["to"] == "":
			gone[change["from"]] = true
		if change["to"] == "" or change["from"] == "":
			_resources.files_changed()
	for change: Dictionary in changes:
		var path: String = change["path"]
		change["moved"] = change["from"] == "" and gone.has(change["to"])
		var asked := who
		var by_tool := tool
		var owed: Dictionary = _owed.get(path, {})
		_owed.erase(path)
		if not owed.is_empty():
			by_tool = owed["tool"]
			var same: bool = change["to"] in [owed["sha"], owed["stamp"]]
			asked = func(one: Dictionary) -> String: return CheckpointStore.UNCLEAR if not same else owed["ask"].call(one) if one.has("setting") else owed["who"]
		if path == PROJECT_FILE:
			lines.append_array(_settings_lines(func(setting: String) -> String: return asked.call(change.merged({"setting": setting})), by_tool, change["to"]))
		var by: String = CheckpointStore.GODOT if _is_automatic(change) else asked.call(change)
		lines.append({"p": path, "f": change["from"], "o": change["to"], "w": by, "n": by_tool})
		_saved_in_editor.erase(path)
	if not journal.is_empty():
		# Another program may have set the same setting again: a step of its own.
		for one: Dictionary in journal["settings"]:
			for line: Dictionary in lines.duplicate():
				if line["p"] == PROJECT_FILE + "#" + one["key"] and line["o"] != one["to"]:
					var last: String = line["o"]
					line["o"] = one["to"]
					lines.append({"p": line["p"], "f": one["to"], "o": last, "w": CheckpointStore.OUTSIDE, "n": ""})
		for line: Dictionary in lines:
			var setting: String = (line["p"] as String).trim_prefix(PROJECT_FILE + "#")
			if setting == line["p"] or journal["settings"].any(func(one: Dictionary) -> bool: return one["key"] == setting):
				line["r"] = journal["before"]
	if not store.infos.is_empty() and not store.append(lines):
		push_warning("[MCP] The log of the checkpoints cannot be written. Changes that are missing in it count as made outside Godot.")
		return false
	return true


## Who changed this, when no tool was running?
func _who_without_tool(change: Dictionary) -> String:
	if not _busy().is_empty():
		return CheckpointStore.UNCLEAR
	if not _saved_in_editor.has(change["path"]):
		return CheckpointStore.OUTSIDE
	if not _is_as_saved(change):
		return CheckpointStore.OUTSIDE if change["to"] == "" else CheckpointStore.UNCLEAR
	return _saved_in_editor[change["path"]]["who"]


## Is this the content that Godot saved? Another program may have written since.
func _is_as_saved(change: Dictionary) -> bool:
	var ids: Array = _saved_in_editor[change["path"]]["ids"]
	return ids.is_empty() or change["to"] in ids


## Godot writes .uid and .import files by itself, some time after a file
## appeared. Other import settings are somebody's work, and so is an .import file
## that was there before Godot imported anything.
func _is_automatic(change: Dictionary) -> bool:
	var path: String = change["path"]
	var extension := path.get_extension()
	if not extension in ["uid", "import"]:
		return false
	if change["from"] == "":
		# One that was there before its file was put there by somebody.
		return (extension == "uid" and (index.files.has(path.get_basename()) or FileAccess.file_exists(path.get_basename()))) or _generated.has(path)
	if change["to"] == "":
		return not FileAccess.file_exists(path.get_basename())
	if extension == "uid":
		return false
	return _has_same_options(change["from"], change["to"])


## Two versions of an .import file.
func _has_same_options(one: String, other: String) -> bool:
	var before: Variant = store.files.get_bytes(one)
	var after: Variant = store.files.get_bytes(other)
	return before is PackedByteArray and after is PackedByteArray and _import_options(before) == _import_options(after)


func _import_options(bytes: PackedByteArray) -> Array:
	var config := ConfigFile.new()
	if config.parse(bytes.get_string_from_utf8()) != OK:
		return [bytes]
	var out: Array = [config.get_value("remap", "importer", ""), config.get_value("remap", "uid", "")]
	if config.has_section("params"):
		for key: String in config.get_section_keys("params"):
			out.append([key, var_to_str(config.get_value("params", key))])
	return out


## The settings in project.godot as text: {setting: value}. What this plugin
## itself adds while the editor is open is left out. null when it cannot be read.
func _read_settings(text: Variant = null) -> Variant:
	var values: Variant = _read_project_file(text)
	if not values is Dictionary:
		return null
	# Godot reads over the marks of an unfinished merge, and takes both sides.
	var lines := (text if text is String else FileAccess.get_file_as_string(PROJECT_FILE) as String).split("\n")
	if Array(lines).any(func(line: String) -> bool: return line.begins_with("<<<<<<< ") or line.begins_with(">>>>>>> ")):
		return null
	var out := {}
	for setting: String in values:
		if setting.begins_with("autoload/MCP") and str(values[setting]).contains("res://addons/godot_mcp/"):
			continue
		out[setting] = var_to_str(values[setting])
	return out


## who: a function (setting) -> who
## version: the one that this is about. The file may be a newer one by now, and
## that one's changes are somebody else's.
func _settings_lines(who: Callable, tool: String, version: String) -> Array:
	var bytes: Variant = store.files.get_bytes(version) if index.is_kept(version) else null
	var now: Variant = _read_settings((bytes as PackedByteArray).get_string_from_utf8() if bytes is PackedByteArray else null)
	var lines: Array = []
	if now == null:
		return lines  # half an edit, or merge marks: nothing is known until it can be read
	for setting: String in _settings.merged(now):
		var before: String = _settings.get(setting, "")
		var after: String = now.get(setting, "")
		if before != after:
			lines.append({"p": PROJECT_FILE + "#" + setting, "f": before, "o": after, "w": who.call(setting), "n": tool})
	_settings = now
	return lines


## Settings that the editor holds with another value than the file: {setting: true}.
## Saving any setting writes them, too.
func _pending_settings() -> Dictionary:
	var out := {}
	var read: Variant = _read_settings()
	if not read is Dictionary:
		return out
	for info: Dictionary in ProjectSettings.get_property_list():
		var key: String = info["name"]
		if not info["usage"] & PROPERTY_USAGE_STORAGE or (not key.contains("/") and (key.begins_with("_") or not ProjectSettings.has_setting(key))):
			continue
		var value: Variant = ProjectSettings.get_setting(key)
		if read.has(key):
			if var_to_str(value) != read[key]:
				out[key] = true
		elif not ProjectSettings.property_can_revert(key) or ProjectSettings.property_get_revert(key) != value:
			out[key] = true
	for key: String in read:
		if not ProjectSettings.has_setting(key):
			out[key] = true
	return out


## The tools that are running. One that never came back does not count for ever.
func _busy() -> Array:
	_running = _running.filter(func(ticket: Dictionary) -> bool:
		var limit := END_AFTER_SEC
		if ticket["command"] in ToolEffects.IN_ANOTHER_PROCESS or ticket["command"].begins_with("export_"):
			limit = LONGEST_TOOL_SEC
		return Time.get_ticks_msec() - int(ticket["ticks"]) < limit * 1000)
	return _running


func _look_at_everything() -> void:
	if not _warm:
		# What changed while the editor was closed, or before the copies were made.
		# After _open_store(), _settings holds the ones that the log knows.
		var logged := _settings
		var there: Variant = _read_settings()
		_settings = there if there != null else {}
		var lines: Array = []
		for setting: String in logged:
			if there != null and logged[setting] != _settings.get(setting, ""):
				lines.append({"p": PROJECT_FILE + "#" + setting, "f": logged[setting], "o": _settings.get(setting, ""), "w": CheckpointStore.OUTSIDE, "n": ""})
		if not store.infos.is_empty():
			store.append(lines)
		_note_not_copied(await _look(true, _who_without_tool))
		_warm = is_inside_tree()
		_index_changed = true
		if _warm:
			await _save_index()
		changed.emit()


# ── Around every tool (command_router.gd) ────────────────────────────────────

## Call before a tool. {error} refuses it; otherwise pass the result to after().
func before(command: String, params: Dictionary) -> Dictionary:
	_preparing += 1
	var back_to := await _show_for_copy(command, params)
	var out := await _before(command, params)
	_preparing -= 1
	if not back_to.is_empty():
		if out.has("ticket"):
			out["ticket"]["back_to"] = back_to
		else:
			await _bring_to_front(back_to)
	return out


## Before Godot 4.5 only the scene in front can be copied. So one behind it that is
## about to lose its unsaved edits comes to the front until that is done. Returns the
## scene that was there, or "" when nothing was changed.
func _show_for_copy(command: String, params: Dictionary) -> String:
	if command != "reload_scene_from_path" or EditorInterface.has_method("get_open_scene_roots") or without or (not auto and current.is_empty()) or get_edited_root() == null:
		return ""
	var path := _path_of(str(params.get("path", "")))
	var front := get_edited_root().scene_file_path
	if front.is_empty() or _path_of(front) == path or not _would_lose_edits(command, params):
		return ""  # nothing can bring a scene without a file back to the front
	return front if await _bring_to_front(path) else ""


## Does the open checkpoint have what was in this scene and not in its file?
func has_unsaved_of(path: String) -> bool:
	return not without and not current.is_empty() and store.detail(current).get("editor", {}).has(path)


## Waits while another checkpoint is being made. False when the plugin stops.
func _wait_until_begun() -> bool:
	_preparing -= 1
	while _beginning and is_inside_tree():
		await get_tree().process_frame
	_preparing += 1
	return is_inside_tree()


func _before(command: String, params: Dictionary) -> Dictionary:
	var effect := ToolEffects.of(command, params)
	if effect == ToolEffects.FILES and command in ToolEffects.READS and not _written(command, params).any(index.covers):
		effect = ToolEffects.READ  # a screenshot that is saved outside the project
	if command == "reload_plugin" and editor_plugin != null:
		# It ends this plugin, and saves project.godot.
		if restoring or _beginning or _adding > 0 or _check_journal():
			return error_conflict("Files are being put back or copied right now, so the plugin was not reloaded. Try again in a few seconds.")
		if not interrupted.is_empty():
			return _refusal_interrupted()
	if effect == ToolEffects.READ or editor_plugin == null:
		return {}
	_last_tool = Time.get_unix_time_from_system()
	if not without and not auto and current.is_empty() and _beginning:
		if not await _wait_until_begun():  # somebody asked for this one: it has to know the tool
			return error_internal("The plugin was stopped")
	if restoring:
		return error_conflict("Files are being put back right now, so nothing was changed. Try again in a few seconds.")
	if _check_journal():
		return error_conflict("Another editor of this project is putting files back right now, so nothing was changed. Try again in a few seconds.")
	if not interrupted.is_empty():
		return _refusal_interrupted()
	if without or (not auto and current.is_empty()):
		# Nothing is copied, but files may not be put back while it works.
		var untracked := {"untracked": true, "command": command, "effect": effect, "scene": "", "frame": -1, "ticks": Time.get_ticks_msec()}
		_running.append(untracked)
		return {"ticket": untracked}
	var front_then := get_edited_root()
	var front_path := front_then.scene_file_path if front_then != null else ""
	var waiting := await _wait_for_copies()
	if not waiting.is_empty():
		return waiting
	if _check_journal():
		return error_conflict("Another editor of this project is putting files back right now, so nothing was changed. Try again in a few seconds.")
	if not interrupted.is_empty():
		return _refusal_interrupted()
	# Files that could not be copied stop every tool until there is a copy.
	if not blocked.is_empty() and not _note_not_copied(await _look(true, _who_without_tool)):
		return _refusal()
	if not is_inside_tree():
		return error_internal("The plugin was stopped")

	var targets := _targets(command, params) if effect == ToolEffects.FILES else []
	for path: String in targets:
		_last_written.erase(_written_as(path))
	if _busy().is_empty():
		_last_written.clear()  # of tools that have ended
	if not await _wait_until_begun():
		return error_internal("The plugin was stopped")
	if current.is_empty():
		_beginning = true
		var made := await begin("", "auto")
		_beginning = false
		if made.has("error"):
			return made
	elif effect == ToolEffects.ANY:
		if not _note_not_copied(await _look(false, _who_without_tool)):
			return _refusal()
	_check_tool_scenes()  # whose edits are they?
	if _would_lose_edits(command, params):
		# Only a checkpoint of this moment has the edits that go away. The person
		# may go on while it is written.
		for i in 3:
			if not await _wait_until_begun():
				return error_internal("The plugin was stopped")
			if not _would_lose_edits(command, params):
				break
			_beginning = true
			var fresh := await begin("", "auto")
			_beginning = false
			if fresh.has("error"):
				return fresh
		if _would_lose_edits(command, params):
			return _refusal_unsaved()
	if command == "execute_editor_script" and _has_edits_without_copy(params):
		# Code can read the scene again, and the edits are gone.
		if not await _wait_until_begun():
			return error_internal("The plugin was stopped")
		_beginning = true
		var fresh := await begin("", "auto")
		_beginning = false
		if fresh.has("error"):
			return fresh
	if not targets.is_empty():
		# Also a file above the size limit is copied when it is about to go.
		var beside: Array = targets.map(func(path: String) -> String: return path + ".uid").filter(func(path: String) -> bool: return not index.files.has(path) and index.covers(path) and FileAccess.file_exists(path))
		if not _note_not_copied(await _look_at(targets + beside, true, _who_without_tool), false):
			return _refusal()
		# A large file that was new when the checkpoint was made: nobody can tell
		# that it is still the same. It gets a checkpoint that has its copy.
		if targets.any(func(path: String) -> bool:
				var old: Variant = store.detail(current).get("files", {}).get(path)
				return old != null and _is_stamp(old[Snapshot.ID]) and index.is_kept(index.id_at(path)) and Snapshot.same_content(old, index.files[path])):
			if not await _wait_until_begun():
				return error_internal("The plugin was stopped")
			_beginning = true
			var fresh := await begin("", "auto")
			_beginning = false
			if fresh.has("error"):
				return fresh
	if command == "save_scene":  # what is different before it is not its work
		if not _note_not_copied(await _look_at(_changed_resources(), false, _who_without_tool), false):
			return _refusal()
	if not is_inside_tree():
		return error_internal("The plugin was stopped")
	if restoring:  # it began while this one was waiting
		return error_conflict("Files are being put back right now, so nothing was changed. Try again in a few seconds.")
	if not interrupted.is_empty():
		return _refusal_interrupted()
	_stage("copied")
	_check_tool_scenes()
	if _would_lose_edits(command, params):  # edited while copies were made. From here on nothing waits
		return _refusal_unsaved()
	_forget_saved_scenes()
	_hook_scenes()
	_notice_built_in_scripts()
	_left_by_tool.clear()
	var front := get_edited_root()
	var same_front := front == front_then if front_path.is_empty() or front == null else front.scene_file_path == front_path
	if not same_front and (command in ToolEffects.EDIT_SCENE_TOO or command == "save_scene" or (effect == ToolEffects.SCENE and not command in ["close_script", "reload_open_scripts", "reload_scene_from_path"])):
		return error_conflict("Another scene came to the front while copies were made, so nothing was changed.", {"suggestion": "Call open_scene for the scene that you mean, then try again."})
	var scene := _path_of(front.scene_file_path) if front != null and not front.scene_file_path.is_empty() else ""
	# A tool that saves in the editor saves what the person typed, too.
	var typed: Array = [_typed_buffers() if effect != ToolEffects.SCENE or command in ["close_script", "reload_open_scripts"] else [], []]
	if effect == ToolEffects.ANY:
		typed = unsaved_texts()
		typed[0] = typed[0].keys()
	var resources: Array = targets.filter(EditedResources.is_one)
	if command in ToolEffects.REPLACE_RESOURCE:
		take_outside_files()  # what only another program changed is nobody's unsaved work
		for path: String in resources:
			if _resources.is_unsaved(path) and not _resources.is_only_by_tool(path):
				return error_conflict("The editor has another %s than the file: it was edited in the Inspector and not saved, or another program changed the file. No copy of that can be made. Nothing was changed." % path, {"suggestion": "The user has to save it in Godot first, or start Godot again without saving it."})
	if effect == ToolEffects.ANY or command == "save_scene":
		resources = _resources.loaded(index.files)
	var ticket := {
		# A scene that was never saved is nobody's as far as anyone knows: a person's.
		"scene_by_person": front != null and (scene.is_empty() or _edited_by_person.has(scene) or _person_before.has(scene)), "open_scenes": get_open_scene_paths(),
		"scene": scene, "unsaved_scenes": {}, "files_of_scripts": {},
		"command": command, "effect": effect, "targets": targets, "overwritten": {}, "params": params,
		"started": Time.get_unix_time_from_system(), "ticks": Time.get_ticks_msec(),
		"unsaved_scripts": typed[0], "unsaved_names": typed[1], "marked": typed[0].filter(_is_marked_unsaved),
		"resources_by_person": _resources.by_person(resources), "frame": Engine.get_process_frames(),
		"resources_before": _resources.before_tool(index.files) if effect == ToolEffects.SCENE else {},
		"pending_settings": _pending_settings() if effect == ToolEffects.ANY or PROJECT_FILE in targets else {},
	}
	for path: String in unsaved_scenes() if effect == ToolEffects.ANY or command == "save_scene" else {}:
		ticket["unsaved_scenes"][path] = index.id_at(path)
	# Edited before anybody listened, perhaps in a tab that is not in front.
	ticket["scenes_of_nobody"] = ticket["unsaved_scenes"].keys().filter(func(path: String) -> bool: return not _has_known_author(path))
	if command in ["create_scene", "reload_scene_from_path"]:  # it may write the same file or read it again, and the edits are gone all the same
		var reloaded := normalize_project_path(str(params.get("path", ""))) if command == "reload_scene_from_path" else ""
		for path: String in unsaved_scenes():
			if path in targets or (not reloaded.is_empty() and paths_match(path, reloaded) and index.covers(path)):
				ticket["unsaved_scenes"][path] = index.id_at(path)
	if command == "execute_editor_script":
		ticket["scenes_before"] = _hash_scenes(ticket["unsaved_scenes"].keys().filter(func(path: String) -> bool: return not _edited_by_tool.has(path)) + ([scene] if not ticket["unsaved_scenes"].has(scene) else []))
	elif effect == ToolEffects.SCENE and not _edited_by_tool.has(scene) and unsaved_scenes().has(scene):
		ticket["scenes_before"] = _hash_scenes([scene])
		if not _has_known_author(scene):
			_edited_by_person[scene] = true  # another plugin can do that without an undo step
	elif command in ToolEffects.EDIT_SCENE_TOO and command != "execute_editor_script":
		for path: String in unsaved_scenes():
			if not _has_known_author(path):
				_edited_by_person[path] = true
	if command == "create_script":
		ticket["without_assembly_name"] = str(ProjectSettings.get_setting(ASSEMBLY_NAME, "")).strip_edges().is_empty()
	for path: String in typed[0]:
		ticket["files_of_scripts"][path] = index.id_at(path)
	_running.append(ticket)
	return {"ticket": ticket}


## The open scene with this file, or null. Before Godot 4.6 only the one in front.
func _root_of(path: String) -> Node:
	for root: Node in EditorInterface.call("get_open_scene_roots") if EditorInterface.has_method("get_open_scene_roots") else [get_edited_root()]:
		if root != null and not root.scene_file_path.is_empty() and _path_of(root.scene_file_path) == path:
			return root
	return null


## Remembers what the tools left in the scenes that are not saved. Not after each
## of them, only when they pause: it takes time.
func _note_tool_scenes() -> void:
	var due: Array = _edited_by_tool.keys().filter(func(path: String) -> bool: return not _left_by_tool.has(path) and not _edited_by_person.has(path))
	if due.is_empty():
		return
	var content := _hash_scenes(due)
	for path: String in due:
		_left_by_tool[path] = content.get(path, 0)


## Another plugin can change a scene without an undo step. Then it is not only
## the tool's work any more.
func _check_tool_scenes() -> void:
	for path: String in _left_by_tool.keys():
		if not _edited_by_tool.has(path) or _edited_by_person.has(path):
			_left_by_tool.erase(path)
	var content := _hash_scenes(_left_by_tool.keys().filter(func(path: String) -> bool: return _left_by_tool[path] != 0))
	for path: String in content:
		if content[path] != _left_by_tool[path]:
			_edited_by_person[path] = true
			_left_by_tool.erase(path)


## What these open scenes contain: {path: hash}. Without those that cannot be told,
## and without large ones: this takes time with every tool.
func _hash_scenes(paths: Array) -> Dictionary:
	var out := {}
	if paths.is_empty():
		return out
	var roots: Array = EditorInterface.call("get_open_scene_roots") if EditorInterface.has_method("get_open_scene_roots") else [get_edited_root()]
	for root: Node in roots:
		var path := _path_of(root.scene_file_path) if root != null and not root.scene_file_path.is_empty() else ""
		if path in paths and int(index.files.get(path, [0, 0, 0])[Snapshot.SIZE]) <= MAX_COMPARED_SCENE:
			var bytes := _scene_as_file(root, path)
			if not bytes.is_empty():
				out[path] = hash(bytes)
	return out


## Code can change a scene without its undo history, also one that has unsaved
## edits already. Call this as soon as the code has ended: later the person can
## have done more.
func _note_scenes_of_code(ticket: Dictionary) -> void:
	var now := _hash_scenes(ticket["scenes_before"].keys())
	for path: String in now:
		if now[path] != ticket["scenes_before"][path] and not ticket["unsaved_scenes"].has(path):
			# It was as in its file, and Godot does not know that it is not any more.
			# Not when the code saved it, or read it again from a new file.
			var front := get_edited_root()
			if not unsaved_scenes().has(path) and front != null and _path_of(front.scene_file_path) == path and FileAccess.get_sha256(path) == index.id_at(path):
				mark_current_scene_unsaved()
				_just_edited[path] = [Time.get_ticks_msec(), Engine.get_process_frames()]
				if ticket["waited"]:
					_edited_by_person[path] = true  # it can be either
				_edited_by_tool[path] = true
		elif now[path] != ticket["scenes_before"][path]:
			if ticket["waited"] or not _has_known_author(path):
				_edited_by_person[path] = true  # it can be either
			_edited_by_tool[path] = true
	if not EditorInterface.has_method("get_unsaved_scenes"):
		return  # the titles of the tabs say it only some frames later
	for path: String in unsaved_scenes():
		if not ticket["unsaved_scenes"].has(path) and not _has_known_author(path):
			_edited_by_tool[path] = true
			if ticket["waited"]:
				_edited_by_person[path] = true


func _has_known_author(path: String) -> bool:
	return [_edited_by_tool, _edited_by_person, _tool_before, _person_before].any(func(scenes: Dictionary) -> bool: return scenes.has(path))


## The tool that began just now saved what the person had changed in the editor,
## and will change it. Keeps that version, and the log says that it is the
## person's. Returns why that did not work: the tool has to stop then.
func keep_for_person(path: String) -> String:
	path = _as_spelled(path)
	if _running.is_empty() or _running.back().has("untracked") or not index.covers(path):
		return ""  # without copies, as the person chose
	if _looking or _placing:
		return "Files are being copied right now."
	var who := CheckpointStore.EDITOR if _busy().size() == 1 else CheckpointStore.UNCLEAR
	var result := index.look_at([path], true)
	_not_logged.append_array(result["changes"].map(func(change: Dictionary) -> Dictionary: return change.merged({"who": who})))
	# Also when the tool is called again: the file is as it was looked at then.
	if not _write_log(_not_logged, func(change: Dictionary) -> String: return change["who"], ""):
		return "The log of the checkpoints cannot be written."
	_not_logged = []
	if not _note_not_copied(result["failed"], false):
		return blocked["message"]
	_stage("kept for the person")
	return "" if index.links.has(path) or not FileAccess.file_exists(path) or index.is_kept(index.id_at(path)) else "There is no copy of them."


## The tool of this ticket did not run after all, so nothing is its work.
func not_begun(ticket: Dictionary) -> void:
	_running.erase(ticket.get("ticket"))


## Call after the tool, with what before() returned and the tool's answer.
func after(ticket: Dictionary, answer: Variant) -> void:
	ticket = ticket.get("ticket", {})
	if ticket.is_empty() or not is_inside_tree():
		return
	if ticket.has("back_to"):
		for i in 3:  # Godot 4.4 ignores the call while it still changes to another scene
			await get_tree().process_frame
		await _bring_to_front(ticket["back_to"])
	if ticket.has("untracked"):
		_running.erase(ticket)
		return
	ticket["ended"] = Time.get_unix_time_from_system()
	ticket["waited"] = ticket["frame"] != Engine.get_process_frames()  # others could do something meanwhile
	var command: String = ticket["command"]
	if command == "execute_editor_script":
		_note_scenes_of_code(ticket)
	# After a script error in the tool the answer is empty.
	var succeeded: bool = answer is Dictionary and answer.has("result") and not answer.has("error")
	var named := {}
	var result: Variant = answer.get("result") if succeeded else null
	# A tool that failed, or says so, may have written nothing.
	if succeeded and not (result is Dictionary and (is_same(result.get("applied"), false) or is_same(result.get("changes_made"), 0))):
		var written: Array = ticket["targets"] + _written(command, ticket["params"]) + ToolEffects.written_in(command, answer)
		if command == "save_scene":  # its targets are the scene in front and the new name
			written = [str(result.get("path", "")) if result is Dictionary else ""]
		for path: String in written:
			# What has no copy is not read either: an exported game is large.
			if not index.covers(path) or index.kind_by_name(path) == Snapshot.OUTPUT:
				continue
			named[path] = true
			var noted := _written_as(path)
			if _last_written.has(noted) and FileAccess.get_sha256(path) != _last_written[noted]:
				ticket["overwritten"][path] = true
	# Copying them may have to wait, and another program may write meanwhile.
	var at_end := {}
	for path: String in named.keys() + ticket["targets"]:
		if not at_end.has(path):
			at_end[path] = FileAccess.get_sha256(path) if FileAccess.file_exists(path) else ""
	ticket["at_end"] = at_end
	_stage("ended")
	# Somebody may have changed the same setting while the tool was still at work.
	var values: Variant = _read_settings()
	ticket["settings"] = (ToolEffects.settings_of(command, ticket["params"], result) if succeeded else []).filter(func(setting: String) -> bool:
		var mark := PROJECT_FILE + "#" + setting
		if command == "create_script":  # it sets the name only where there is none
			return ticket["without_assembly_name"] and values is Dictionary and values.get(setting, "") == var_to_str(ProjectSettings.get_setting(setting, ""))
		return not _last_written.has(mark) or (values is Dictionary and values.get(setting, "") == _last_written[mark]))
	var long := Time.get_ticks_msec() - int(ticket["ticks"]) > LONG_TOOL_SEC * 1000.0
	var who := func(change: Dictionary) -> String: return _who_with_tool(change, ticket, named, long)
	var failed: Array = []
	match ticket["effect"]:
		ToolEffects.FILES:
			var paths: Array = ticket["targets"].duplicate()
			for path: String in paths.duplicate():
				for extra: String in [path + ".uid", path + ".import"]:
					if index.files.has(extra) or FileAccess.file_exists(extra):
						paths.append(extra)
			if command == "save_scene" and succeeded:
				for path: String in _changed_resources():
					paths.append(path)
					at_end[path] = FileAccess.get_sha256(path)
					# Godot writes them with the scene, without saying so. Another
					# program may have changed them, too.
					if _resources.is_as_tool_left(path):
						named[path] = true
			failed = await _look_at(paths, false, who, command)
		ToolEffects.ANY:
			for path: String in _changed_resources():
				if _resources.is_as_tool_left(path):  # saved with a scene, as above
					at_end[path] = FileAccess.get_sha256(path)
					named[path] = true
			failed = await _look(false, who, command)
	if not failed.is_empty() and is_inside_tree():
		_remember_not_copied(failed, who, command)
		if result is Dictionary:
			result["checkpoint_warning"] = "This was done, but there is no copy of the new state yet: %s Undoing it may not be possible until that is solved. Tell the user." % blocked["message"]
	_running.erase(ticket)
	if not is_inside_tree():
		return
	_resources.note_files_gone(ticket["resources_by_person"])
	_last_tool = Time.get_unix_time_from_system()
	# Code may read a scene again, or close it, or a tool may have made it what the
	# file was: what was not saved in it is only in the checkpoint now.
	var unsaved_now := unsaved_scenes() if not ticket["unsaved_scenes"].is_empty() or command == "execute_editor_script" else {}
	if command == "execute_editor_script" and not EditorInterface.has_method("get_unsaved_scenes"):
		for path: String in unsaved_now:
			if not ticket["unsaved_scenes"].has(path) and not _has_known_author(path):
				_edited_by_tool[path] = true
				if ticket["frame"] != Engine.get_process_frames():
					_edited_by_person[path] = true  # the code was waiting: it can be either
		if not ticket["scene"].is_empty() and not unsaved_now.has(ticket["scene"]):
			_look_again(ticket["scene"])
	for path: String in ticket["unsaved_scenes"]:
		var replaced: bool = succeeded and (command == "create_scene" or (command == "reload_scene_from_path" and result is Dictionary and result.get("reloaded") == true))
		if (replaced or not unsaved_now.has(path)) and index.id_at(path) == ticket["unsaved_scenes"][path]:
			var by_tool: bool = _edited_by_tool.has(path) and not _edited_by_person.has(path) and not _person_before.has(path)
			store.append([{"p": path, "f": index.id_at(path), "o": index.id_at(path), "w": CheckpointStore.TOOL if by_tool else CheckpointStore.UNCLEAR, "n": command, "d": true}])
	if ticket["effect"] == ToolEffects.ANY or (ToolEffects.DISCARDS.has(command) and succeeded):
		# Text that was only in the editor is gone. The file is the same, so the
		# log has to say that the copy of that text is worth a look.
		var left := get_buffers_differing_from_disk() + _typed_shaders()
		for path: String in ticket["unsaved_scripts"]:
			if not path in left and index.id_at(path) == ticket["files_of_scripts"].get(path):
				store.append([{"p": path, "f": index.id_at(path), "o": index.id_at(path), "w": CheckpointStore.TOOL if path in ticket["marked"] and ticket["effect"] != ToolEffects.ANY else CheckpointStore.UNCLEAR, "n": command, "d": true}])
	var edited: String = ticket["scene"]  # the person may have another one in front by now
	if ticket["effect"] == ToolEffects.SCENE:
		# A tool that waited leaves the person time to work in the Inspector.
		if ticket["frame"] == Engine.get_process_frames():
			_resources.after_tool(ticket["resources_before"], index.files)
	if not edited.is_empty() and succeeded and ticket["effect"] == ToolEffects.SCENE and not command in ["close_script", "reload_open_scripts", "reload_scene_from_path"]:
		var before: Dictionary = ticket.get("scenes_before", {})
		if before.has(edited) and _hash_scenes([edited]) == before:
			pass  # it had unsaved edits already, and the tool found nothing to do
		elif unsaved_scenes().has(edited):
			_edited_by_tool[edited] = true
		elif not EditorInterface.has_method("get_unsaved_scenes"):
			_look_again(edited)
	_forget_saved_scenes()
	# Also a tool that failed may have written something before.
	if ticket["effect"] != ToolEffects.READ:
		_note_used()
	changed.emit()
	tool_ended.emit()


## The files that a tool wrote and that could not be copied. They are still its
## work when they can be copied later.
func _remember_not_copied(failed: Array, who: Callable, command: String) -> void:
	for one: Dictionary in failed:
		var path: String = one["path"]
		if FileAccess.file_exists(path):
			var change := {"path": path, "from": index.id_at(path), "to": FileAccess.get_sha256(path), "time": FileAccess.get_modified_time(path), "moved": false}
			_owed[path] = {"sha": FileAccess.get_sha256(path), "stamp": _stamp(path), "who": who.call(change), "ask": who, "tool": command}
	_note_not_copied(failed)


## Resources of the editor whose file may be another one than when it was looked
## at: the time in a file has only whole seconds.
func _changed_resources() -> Array:
	var recent := int(Time.get_unix_time_from_system()) - 2
	return _resources.loaded(index.files).filter(func(path: String) -> bool:
		var time := FileAccess.get_modified_time(path)
		return time != int(index.files[path][Snapshot.MTIME]) or time >= recent)


## Does closing this script, or reading all of them again, throw away text that
## the open checkpoint has not got?
func _would_lose_edits(command: String, params: Dictionary) -> bool:
	if command == "execute_editor_script":
		# Only code that says so is refused: most of it throws nothing away.
		var code := str(params.get("code", ""))
		return (_throws_scenes_away.search(code) != null and unsaved_scenes().keys().any(_lacks_copy.bind(true))) \
				or (_throws_scripts_away.search(code) != null and _would_lose_edits("reload_open_scripts", {ToolEffects.DISCARDS["reload_open_scripts"]: true}))
	if not ToolEffects.DISCARDS.has(command) or params.get(ToolEffects.DISCARDS[command], false) in [null, false, "", "false"]:
		return false  # the tool refuses then
	if command in ["create_scene", "reload_scene_from_path"]:  # with force or discard_unsaved it reads the open tab again
		var scene := normalize_project_path(str(params.get("path", "")))
		for path: String in unsaved_scenes():
			if paths_match(path, scene) and index.covers(path):
				# Edits that a checkpoint has are taken out of these two.
				var copy: Variant = store.detail(current).get("editor", {}).get(path)
				if copy == null or _edited_by_person.has(path) or _edited_by_tool.has(path) or _unsaved_built_in_scripts().has(path):
					return true
				var kept: Variant = store.files.get_bytes(copy)
				var root := _root_of(path)
				return kept == null or root == null or _scene_as_file(root, path) != kept
		return false
	for path: String in _typed_buffers():
		if not index.covers(path):
			continue  # no checkpoint has files from there
		if command == "reload_open_scripts" or paths_match(path, normalize_project_path(str(params.get("path", "")))):
			var text: Variant = _text_in_editor(path)
			if not text is String:
				return true
			var id := FileStore.id_of(_as_on_disk(path, text))
			if store.detail(current).get("editor", {}).get(path) != id or store.files.get_bytes(id) == null:
				return true
	return false


## Is there something in this unsaved scene that is not only the tools' and that
## the open checkpoint does not have? exact: compare what is in the scene, also
## when nothing said that it was changed since.
func _lacks_copy(path: String, exact: bool = false) -> bool:
	if not index.covers(path) or (_edited_by_tool.has(path) and not _edited_by_person.has(path)):
		return false
	var copy: Variant = store.detail(current).get("editor", {}).get(path)
	if copy == null or _edited_by_person.has(path) or _unsaved_built_in_scripts().has(path):
		return true
	if _has_known_author(path) and not exact:
		return not store.files.has(copy)
	var kept: Variant = store.files.get_bytes(copy)
	var root := _root_of(path)
	return kept == null or root == null or _scene_as_file(root, path) != kept


## Would a new checkpoint have edits that the open one does not have?
func _has_edits_without_copy(params: Dictionary) -> bool:
	for path: String in unsaved_scenes():
		if _root_of(path) != null and not _unsaved_built_in_scripts().has(path) and _lacks_copy(path):
			return true
	# Somebody who types all the time would get a checkpoint with every call.
	return _throws_text_away.search(str(params.get("code", ""))) != null and _would_lose_edits("reload_open_scripts", {ToolEffects.DISCARDS["reload_open_scripts"]: true})


func _refusal_unsaved() -> Dictionary:
	return error_conflict("The editor has unsaved changes that this would throw away, and no copy of them can be made right now. Nothing was changed.", {"suggestion": "Save them first (bring the scene or file to the front, then save_scene or save_all), or try again in a few seconds if somebody is typing."})


## For tools that change a scene without its undo history, before Godot tells
## which scenes are unsaved: the title of the tab shows it later.
func _look_again(path: String) -> void:
	for i in 5:
		await get_tree().process_frame
		if not is_inside_tree():
			return
	if unsaved_scenes().has(path) and not _edited_by_person.has(path):
		_edited_by_tool[path] = true


func _who_with_tool(change: Dictionary, ticket: Dictionary, named: Dictionary, long: bool) -> String:
	var path: String = change["path"]
	if change["to"] != "" and int(change["time"]) < int(ticket["started"]) and not change["moved"]:
		return CheckpointStore.OUTSIDE  # older than the tool call: somebody copied it in
	if change["to"] != "" and int(change["time"]) > int(ticket["ended"]):
		return CheckpointStore.UNCLEAR  # written while the files were looked at
	if change["to"] == "" and not named.has(path) and _folder_time(path) > int(ticket["ended"]):
		return CheckpointStore.UNCLEAR  # perhaps deleted while the files were looked at
	if (change["to"] == "" or Snapshot.is_real(change["to"])) and ticket["at_end"].get(path, change["to"]) != change["to"]:
		return CheckpointStore.UNCLEAR  # the same, within one second
	if change.has("setting"):
		if ticket["pending_settings"].has(change["setting"]):
			return CheckpointStore.UNCLEAR  # saved with it, and changed by somebody before
		if ticket["command"] != "execute_editor_script" and not change["setting"] in ticket["settings"]:
			return CheckpointStore.UNCLEAR  # another one than the tool changes
		if change["setting"] in ticket["settings"]:
			return CheckpointStore.TOOL if not ticket["command"] in ToolEffects.IN_ANOTHER_PROCESS else CheckpointStore.UNCLEAR
	if ticket["overwritten"].has(path) and not change.has("setting"):
		return CheckpointStore.UNCLEAR  # somebody wrote it after the tool, which was still at work
	if ticket["resources_by_person"].has(path):
		return CheckpointStore.UNCLEAR  # edited in the Inspector, and saved by the tool
	if change["to"] == "" and ticket["effect"] == ToolEffects.FILES and not path in ticket["targets"]:
		return CheckpointStore.OUTSIDE  # only the answer names it: it may have been gone before
	if _edited_by_person.has(path) or path in ticket["scenes_of_nobody"]:
		return CheckpointStore.UNCLEAR  # one save, with the edits of both
	if ticket["effect"] == ToolEffects.ANY and (path in ticket["unsaved_scripts"] or _is_named(path, ticket["unsaved_names"])):
		return CheckpointStore.UNCLEAR  # the person had typed in it
	if _saved_in_editor.has(path):
		if not _is_as_saved(change):
			return CheckpointStore.UNCLEAR  # another program wrote it since
		if ticket["command"] == "execute_editor_script" and _saved_in_editor[path]["frame"] != ticket["frame"]:
			return CheckpointStore.UNCLEAR  # the code was waiting: the person may have saved it
		if path in ticket["unsaved_scripts"] or not ticket["command"] in ToolEffects.SAVE_IN_EDITOR:
			return CheckpointStore.UNCLEAR  # the person pressed Ctrl+S meanwhile
		if ticket["scene_by_person"] and is_scene_resource_path(path) and not path in ticket["open_scenes"]:
			return CheckpointStore.UNCLEAR  # saved under another name, with the person's edits
		if EditedResources.is_one(path) and not _resources.is_as_tool_left(path):
			return CheckpointStore.UNCLEAR  # the person saved it in the Inspector meanwhile
		if ticket["command"] in ["save_all", "save_scene"]:
			# Text that was not saved was typed, perhaps after the tool began.
			return CheckpointStore.UNCLEAR if _is_typed_text(path) else CheckpointStore.TOOL
		if is_scene_resource_path(path) and _saved_in_editor[path]["who"] == CheckpointStore.TOOL:
			return CheckpointStore.TOOL  # play_scene saves what the tools have edited
	# Only code may write files that nobody names, and only while nothing else runs.
	# With any other tool it was another program.
	if not named.has(path) and (long or ticket["waited"] or ticket["command"] != "execute_editor_script"):
		return CheckpointStore.UNCLEAR
	return CheckpointStore.TOOL


## When something was last made, renamed or deleted in the folder of this file.
func _folder_time(path: String) -> int:
	var folder := path.get_base_dir()
	while folder.length() > "res://".length() and not DirAccess.dir_exists_absolute(folder):
		folder = folder.get_base_dir()
	return int(FileAccess.get_modified_time(ProjectSettings.globalize_path(folder).trim_suffix("/")))


func _is_typed_text(path: String) -> bool:
	return path.get_extension().to_lower() in ["gd", "cs", "gdshader", "gdshaderinc"] or get_open_script_editor_pairs().any(func(pair: Dictionary) -> bool: return paths_match(_path_of(pair["path"]), path))


## The files that its parameters name as the ones to write.
func _written(command: String, params: Dictionary) -> Array:
	var out: Array = []
	for key: String in ToolEffects.written_by(command):
		if params.get(key) is String and not (params[key] as String).is_empty():
			out.append(_as_spelled(normalize_project_path(params[key])))
	return out


## The name as the file has it: Windows and macOS also find "level.tscn" under
## "Level.tscn".
func _as_spelled(path: String) -> String:
	if index.files.has(path) or not FileAccess.file_exists(path) or Snapshot.is_there(path):
		return path
	for other: String in index.files:
		if paths_match(other, path):
			return other
	return path


## The name under which a command noted that it wrote this file. It notes the one
## that it was given.
func _written_as(path: String) -> String:
	if not _last_written.has(path) and _ignores_case():
		for other: String in _last_written:
			if paths_match(other, path):
				return other
	return path


## Do two spellings of a name mean the same file here?
static func _ignores_case() -> bool:
	return OS.get_name() in ["Windows", "macOS"]


## A path that the editor gives. A file can be open under another spelling than
## it has on the disk, and what is not saved in it would be overlooked.
func _path_of(path: String) -> String:
	return _as_spelled(normalize_project_path(path))


## The files that a tool will write, as far as its parameters say.
func _targets(command: String, params: Dictionary) -> Array:
	var out := {}
	for path: String in _written(command, params):
		out[path] = true
	if command in ToolEffects.SETTINGS_TOOLS:
		out[PROJECT_FILE] = true
	if command in ToolEffects.AUDIO_TOOLS:
		out[_as_spelled(file_of_setting(LAYOUT_SETTING, DEFAULT_LAYOUT))] = true
		out[PROJECT_FILE] = true
	if command == "save_scene" and get_edited_root() != null:
		out[_path_of(get_edited_root().scene_file_path)] = true
	return out.keys().filter(func(path: String) -> bool: return index.covers(path))


func _warm_up() -> void:
	_warming = true
	await _open_store()
	if is_inside_tree():
		await _look_at_everything()
	_warming = false


## {} when the first copies are there.
func _wait_for_copies() -> Dictionary:
	_wanted = true
	var deadline := Time.get_ticks_msec() + int(WAIT_FOR_COPIES_SEC * 1000.0)
	while not _warm and Time.get_ticks_msec() < deadline:
		if not auto and not _warming:
			_warm_up()  # goes on when this one gives up
		await get_tree().process_frame
		if not is_inside_tree():
			return error_internal("The plugin was stopped")
	if _warm:
		return {}
	return error(-32000, "Nothing was changed. The first checkpoint of this project is still being made, so that changes can be undone later: %d of %d files." % [(_looker if _looker != null else index).done, (_looker if _looker != null else index).total], {
		"suggestion": "This happens once per project. Wait some seconds, then call the tool again.",
	})


## Remembers why files could not be copied. True when all is well.
## all: every file was looked at, not only some.
func _note_not_copied(failed: Array, all: bool = true) -> bool:
	if failed.is_empty():
		if not all:
			return blocked.is_empty()
		if not blocked.is_empty():
			blocked = {}
			changed.emit()
		return true
	var reasons := {
		"limit": "the copies have reached their limit of %s" % String.humanize_size(FileStore.TOTAL_LIMIT),
		"disk": "the disk has %s free, and %s have to stay free" % [String.humanize_size(store.files.free_space()), String.humanize_size(FileStore.FREE_AFTERWARDS)],
		"write": "the folder %s cannot be written" % ROOT,
		"read": "the file cannot be read (is another program holding it?)",
	}
	var why: String = reasons.get(failed[0]["why"], failed[0]["why"])
	blocked = {
		"message": "%d file(s) cannot be copied: %s." % [failed.size(), why],
		"files": failed.slice(0, 20).map(func(f: Dictionary) -> String: return f["path"]),
	}
	changed.emit()
	return false


func _refusal_busy() -> Dictionary:
	return error_conflict("Another tool is still running (%s). Nothing was changed." % _running[0]["command"], {"suggestion": "Try again when it has finished."})


func _refusal_interrupted() -> Dictionary:
	return error_conflict("Godot stopped while files were being put back, so the project may be half old and half new. Nothing was changed.", {"suggestion": "The user has to finish it or go back first: MCP Pro panel, tab History."})


func _refusal() -> Dictionary:
	return error(-32000, "Nothing was changed, because the change could not be undone later: %s" % blocked["message"], {
		"files": blocked["files"],
		"suggestion": "Tell the user. They can free disk space or delete old checkpoints, or press \"Go on without copies\" in the MCP Pro panel, tab History. Only the user can decide that.",
	})


# ── Who edits a scene ────────────────────────────────────────────────────────

func _on_scene_saved(path: String) -> void:
	path = _path_of(path)
	_check_tool_scenes()
	var who := CheckpointStore.EDITOR
	if _edited_by_tool.has(path):
		# Pressing Ctrl+S on what only the tools made does not make it the
		# person's work.
		who = CheckpointStore.UNCLEAR if _edited_by_person.has(path) else CheckpointStore.TOOL
	elif _tool_before.has(path) and not _edited_by_person.has(path) and not _person_before.has(path):
		who = CheckpointStore.TOOL
	_just_edited.erase(path)
	_on_saved(path, who)
	_look_at_saved_resources.call_deferred()
	_forget_saved_scenes.call_deferred()


## With a scene Godot also writes the resources that were edited, without a word.
func _look_at_saved_resources() -> void:
	if restoring or not _warm or _looking or not _busy().is_empty():
		return
	for path: String in _changed_resources():
		if not _resources.is_unsaved(path):
			var who := _resources.who_saved(path)
			_write_log(index.look_at([path])["changes"], func(_change: Dictionary) -> String: return who, "")


func _on_resource_saved(resource: Resource) -> void:
	if resource != null and not resource.resource_path.is_empty():
		_on_saved(_path_of(resource.resource_path.get_slice("::", 0)), CheckpointStore.EDITOR)


## Looks at the file at once: what another program does to it later is not this.
func _on_saved(path: String, who: String) -> void:
	if restoring or not index.covers(path):
		return
	var at_once: bool = _warm and not _looking and _busy().is_empty()
	_saved_in_editor[path] = {"who": who, "ids": [] if at_once else [FileAccess.get_sha256(path), _stamp(path)], "frame": Engine.get_process_frames()}
	if at_once:
		_write_log(index.look_at([path])["changes"], _who_without_tool, "")
		_forget_saves([path])


func _on_reimporting(paths: PackedStringArray) -> void:
	for path: String in paths:
		if FileAccess.file_exists(path + ".import"):
			if not index.files.has(path + ".import"):
				_generated.erase(path + ".import")
		else:
			_generated[path + ".import"] = true


## The first .import file of a new image is Godot's. It is looked at before
## anybody can choose other settings, so that those are a change of their own.
func _on_reimported(paths: PackedStringArray) -> void:
	while _looking:
		await get_tree().process_frame
		if not is_inside_tree():
			return
	var fresh: Array = Array(paths).map(func(path: String) -> String: return path + ".import").filter(func(path: String) -> bool: return not index.files.has(path) and index.covers(path) and FileAccess.file_exists(path))
	if _warm and not restoring and not fresh.is_empty():
		_write_log(index.look_at(fresh)["changes"], _who_without_tool, "")


## When two scripts have the same class_name, Godot takes the one that came last.
## When that one goes away (undone, or deleted), Godot does not go back to the other
## one: the class is lost until the other file changes, and no script that extends
## it can be read.
func _mend_classes() -> void:
	if _mending:
		return
	var now := {}
	for one: Dictionary in ProjectSettings.get_global_class_list():
		if one["language"] == "GDScript":
			now[one["class"]] = one["path"]
	var lost: Array = _classes.keys().filter(func(name: String) -> bool: return not FileAccess.file_exists(now.get(name, "")))
	for name: String in lost:
		now.erase(name)
	_classes = now
	if lost.is_empty():
		return
	_mending = true
	await wait_for_editor_idle(20.0)  # it does not take them while it looks at the files
	await wait_until_files_settled()
	if is_inside_tree():
		var fs := EditorInterface.get_resource_filesystem()
		var others := {}
		_find_classes(fs.get_filesystem(), lost, others)
		for name: String in others:
			fs.update_file(others[name])
			_classes[name] = others[name]
	_mending = false


## The files in which Godot has seen these class names: {class_name: path}
func _find_classes(folder: EditorFileSystemDirectory, names: Array, out: Dictionary) -> void:
	for i in folder.get_file_count():
		var name := folder.get_file_script_class_name(i)
		if name in names and FileAccess.file_exists(folder.get_file_path(i)):
			out[name] = folder.get_file_path(i)
	for i in folder.get_subdir_count():
		_find_classes(folder.get_subdir(i), names, out)


func _on_scene_changed(_root: Node) -> void:
	_hook_scenes()


func _on_scene_closed(path: String) -> void:
	_just_edited.erase(_path_of(path))
	_edited_by_person.erase(_path_of(path))
	_person_before.erase(_path_of(path))
	_tool_before.erase(_path_of(path))
	_edited_by_tool.erase(_path_of(path))


## A line that says who edited a file without showing it as a step.
func _note_edit(path: String, who: String, id: String = index.id_at(path)) -> void:
	if not store.infos.is_empty():
		store.append([{"p": path, "f": id, "o": id, "w": who, "n": "unsaved edits"}])


## A scene without unsaved changes has nobody's unsaved edits.
func _forget_saved_scenes() -> void:
	if _edited_by_person.is_empty() and _edited_by_tool.is_empty() and _person_before.is_empty() and _tool_before.is_empty():
		return
	if not _busy().is_empty() or _looking:
		return  # the file of the saved scene was not looked at yet
	var unsaved := unsaved_scenes()
	for path: String in _edited_by_person.keys():
		if not unsaved.has(path) and not _saved_in_editor.has(path):
			_edited_by_person.erase(path)
	for path: String in _person_before.keys():
		if not unsaved.has(path):
			_person_before.erase(path)
	for path: String in _tool_before.keys():
		if not unsaved.has(path):
			_tool_before.erase(path)
	for path: String in _edited_by_tool.keys():
		if not unsaved.has(path):
			_edited_by_tool.erase(path)


## Listens to the undo history of the open scene. Its version number alone does
## not do: after "undo one step, do another" it is the same as before.
func _hook_scenes() -> void:
	var root := get_edited_root()
	if root == null:
		return
	var manager := get_undo_redo()
	var history := manager.get_history_undo_redo(manager.get_object_history_id(root))
	if history == null or _hooked.get(history.get_instance_id()) == root.get_instance_id():
		return
	_hooked[history.get_instance_id()] = root.get_instance_id()
	var path := _path_of(root.scene_file_path)
	if not path.is_empty() and not _edited_by_tool.has(path) and _busy().is_empty() and unsaved_scenes().has(path):
		_edited_by_person[path] = true  # from before anybody listened
	var listener := _on_scene_edited.bind(history.get_instance_id())
	if not history.version_changed.is_connected(listener):
		history.version_changed.connect(listener)


func _on_scene_edited(history: int) -> void:
	var root := get_edited_root()
	if root == null or root.scene_file_path.is_empty():
		return
	# Closing a tab clears its history, when another scene is already in front.
	var manager := get_undo_redo()
	var own := manager.get_history_undo_redo(manager.get_object_history_id(root))
	if own == null or own.get_instance_id() != history:
		return
	var path := _path_of(root.scene_file_path)
	_just_edited[path] = [Time.get_ticks_msec(), Engine.get_process_frames()]
	_edit_count[path] = int(_edit_count.get(path, 0)) + 1
	if restoring:
		_edits_meanwhile[path] = true
		return
	# Not every tool that runs right now can have done it: the tools name their
	# edits, and only code that the AI wrote may call them something else.
	var ours := own.get_current_action_name().begins_with("MCP") and not own.has_redo()
	var by_tool := _busy().any(func(ticket: Dictionary) -> bool: return (ours and (ticket["effect"] == ToolEffects.SCENE or ticket["command"] in ToolEffects.EDIT_SCENE_TOO)) \
			or (ticket["command"] == "execute_editor_script" and path == ticket["scene"] and Engine.get_process_frames() == ticket["frame"]))
	# Code that waits: from the next frame on it can be the code or the person.
	var by_either := not by_tool and _busy().any(func(ticket: Dictionary) -> bool: return ticket["command"] == "execute_editor_script")
	if by_tool or by_either:
		_edited_by_tool[path] = true
	if not by_tool:
		_edited_by_person[path] = true


## Open scenes with unsaved changes: {path: true}. One whose state Godot does not
## tell counts as unsaved.
func unsaved_scenes() -> Dictionary:
	var paths: Variant = get_unsaved_scene_paths()
	if paths == null:
		var editor := EditorCommands.new()
		paths = editor._unsaved_scenes_from_tabs()
		editor.free()
	if paths == null:
		paths = get_open_scene_paths()
	var out := {}
	for path: String in paths:
		if not path.is_empty():
			out[_path_of(path)] = true
	# After a save that failed, Godot says that nothing is unsaved.
	_prune_failed_scene_saves()
	for path: String in _failed_scene_saves:
		out[_path_of(path)] = true
	for path: String in _unsaved_built_in_scripts():
		out[path] = true
	if not EditorInterface.has_method("get_unsaved_scenes"):
		# The title of a tab says it only some frames after the edit.
		for path: String in _just_edited.keys():
			if Time.get_ticks_msec() - int(_just_edited[path][0]) > 2000 and Engine.get_process_frames() - int(_just_edited[path][1]) > 10:
				_just_edited.erase(path)
			elif is_scene_path_open(path):
				out[path] = true
	return out


## Scenes with a script inside them that was edited and not saved: {path: true}.
## Such a text is only in the script editor, not yet in the scene.
func _unsaved_built_in_scripts() -> Dictionary:
	var out := {}
	for pair: Dictionary in get_open_script_editor_pairs():
		var owner := _path_of((pair["path"] as String).get_slice("::", 0))
		var edit := (pair["editor"] as ScriptEditorBase).get_base_editor() as TextEdit
		if not (pair["path"] as String).contains("::") or edit == null or not is_scene_path_open(owner):
			continue
		if edit.get_version() != edit.get_saved_version() or edit.text != (pair["script"] as Script).source_code:
			out[owner] = true
	return out


func _notice_built_in_scripts() -> void:
	for path: String in _unsaved_built_in_scripts():
		_edited_by_person[path] = true


## Scripts whose text in the editor is somebody's unsaved work. Without those
## that another program changed and the editor still shows as they were.
func _typed_buffers() -> Array:
	return _typed_shaders() + get_buffers_differing_from_disk().map(_as_spelled).filter(func(path: String) -> bool:
		if _is_marked_unsaved(path) or not _earlier.has(path):
			return true
		var text: Variant = _text_in_editor(path)
		if not text is String or _earlier[path].has(FileStore.id_of(_as_on_disk(path, text))):
			return not text is String
		return not _earlier[path].keys().any(func(id: String) -> bool:
			var old: Variant = text_of_version(id)
			return old is String and _plain(old) == _plain(text)))


## The tabs of the shader editor: [{path, edit}]. Godot tells nothing about them;
## the list beside them has the path of each, in the same order.
func _shader_tabs() -> Array:
	if not is_instance_valid(_shader_editors):
		_shader_editors = null
		for type: String in ["TextShaderEditor", "ShaderTextEditor"]:  # until 4.7, since 4.8
			for editor: Node in EditorInterface.get_base_control().find_children("*", type, true, false):
				if editor.get_parent() is TabContainer:
					_shader_editors = editor.get_parent()
					break
	if _shader_editors == null:
		return []
	var list: ItemList = null
	var around: Node = _shader_editors
	for i in 6:
		around = around.get_parent()
		if around == null:
			return []
		for one: ItemList in around.find_children("*", "ItemList", true, false):
			if one.item_count == _shader_editors.get_child_count() and range(one.item_count).any(func(k: int) -> bool: return one.get_item_tooltip(k).get_extension() in ["gdshader", "gdshaderinc"]):
				list = one
		if list != null:
			break
	var out: Array = []
	for i in list.item_count if list != null else 0:
		var edits := _shader_editors.get_child(i).find_children("*", "CodeEdit", true, false)
		var path := list.get_item_tooltip(i)
		if not edits.is_empty() and path.begins_with("res://") and not path.contains("::"):
			out.append({"path": _path_of(path), "edit": edits[0]})
	return out


func _typed_shaders() -> Array:
	return _shader_tabs().filter(func(tab: Dictionary) -> bool: return tab["edit"].get_version() != tab["edit"].get_saved_version()).map(func(tab: Dictionary) -> String: return tab["path"])


## The text of a script or shader that is open, or null.
func _text_in_editor(path: String) -> Variant:
	for tab: Dictionary in _shader_tabs() if path.get_extension().to_lower() in ["gdshader", "gdshaderinc"] else []:
		if tab["path"] == path:
			return tab["edit"].text
	return get_script_buffer_text(path)


## Godot takes this mark away even when saving failed, so without it the text
## can still be the person's.
func _is_marked_unsaved(path: String) -> bool:
	if _failed_save_buffers.has(path) or path in _typed_shaders():
		return true
	for pair: Dictionary in get_open_script_editor_pairs():
		if _path_of(pair["path"]) == path:
			var edit := (pair["editor"] as ScriptEditorBase).get_base_editor() as TextEdit
			return edit == null or edit.get_version() != edit.get_saved_version()
	return false


## Scripts and other texts with unsaved changes: {path: true}. The second value
## holds names of which the path is not known.
func unsaved_texts() -> Array:
	var out := {}
	for path: String in _typed_buffers():
		out[path] = true
	var known: Variant = get_unsaved_script_paths()
	if known is Array:
		for path: String in known:
			if not path.is_empty() and not path.contains("::"):
				out[_path_of(path)] = true
	# Text files before 4.7: the lists of these editors mark an unsaved file with (*).
	var names: Array = []
	var read: Array = (get_open_script_editor_pairs() + _shader_tabs()).map(func(pair: Dictionary) -> String: return (pair["path"] as String).get_file().to_lower())
	for list: ItemList in EditorInterface.get_base_control().find_children("*", "ItemList", true, false):
		for i in list.item_count:
			var text := list.get_item_text(i)
			if text.ends_with("(*)"):
				var name := text.trim_suffix("(*)").strip_edges()
				# The mark can be older than the text, so it does not count where the text was compared.
				if not name.get_file().to_lower() in read and not _is_named(name, out.keys()):
					names.append(name)
	return [out, names]


# ── Making a checkpoint ──────────────────────────────────────────────────────

## For a checkpoint that somebody asks for, perhaps while a tool is at work. What
## that tool writes is only known as its work when it has ended: then comes the
## checkpoint, and the tools after it wait. One that takes very long does not
## hold it up.
func begin_alone(title: String, by: String) -> Dictionary:
	while _beginning:
		await get_tree().process_frame
		if not is_inside_tree():
			return error_internal("The plugin was stopped")
	_beginning = true
	var deadline := Time.get_ticks_msec() + int(WAIT_FOR_TOOL_SEC * 1000.0)
	while Time.get_ticks_msec() < deadline and (_preparing > 0 or _is_writing()):
		await get_tree().process_frame
		if not is_inside_tree():
			return error_internal("The plugin was stopped")
	var made := error_conflict("Files are being put back right now. Try again in a few seconds.") if restoring else await begin(title, by)
	_beginning = false
	return made


## Is a tool running that may write files?
func _is_writing() -> bool:
	return _busy().any(func(ticket: Dictionary) -> bool: return ticket["effect"] in [ToolEffects.FILES, ToolEffects.ANY] and not ticket.has("untracked"))


## Makes a checkpoint and returns {id} or {error}. by: "auto", "ai", "person" or
## "restore" (the state before files were put back; the open one stays open).
func begin(title: String, by: String) -> Dictionary:
	if not _started:
		await _open_store()
	if by == "restore":
		return await _begin(title, by)  # the restore has the lock
	if not _warm:
		await _look_at_everything()  # takes long, and needs no lock
		if not is_inside_tree():
			return error_internal("The plugin was stopped")
	# While another editor puts files back, some are not there for a moment.
	var deadline := Time.get_ticks_msec() + 15000
	var refused := store.take_lock()
	while not refused.is_empty():
		if not store.is_locked():  # given back just now, or the folder cannot be written
			refused = store.take_lock()
			if not store.is_locked():
				break
			continue
		if Time.get_ticks_msec() > deadline:
			return error_conflict("%s Nothing was changed." % refused, {"suggestion": "Try again in a few seconds."})
		await get_tree().create_timer(0.1).timeout
		if not is_inside_tree():
			return error_internal("The plugin was stopped")
		refused = store.take_lock()
	var made := await _begin(title, by)
	if refused.is_empty():
		store.drop_lock()
	return made


func _begin(title: String, by: String) -> Dictionary:
	if not _warm:
		await _look_at_everything()
	while _looking or _placing:
		await get_tree().process_frame
		if not is_inside_tree():
			return error_internal("The plugin was stopped")
	store.files.open()  # copies that somebody deleted are made again
	var failed := await _look(true, _who_without_tool)
	if not is_inside_tree():
		return error_internal("The plugin was stopped")
	if not failed.is_empty() and failed.any(func(f: Dictionary) -> bool: return f["why"] == "limit"):
		store.prune(_needed(), index.files)
		failed = await _look(true, _who_without_tool)
	if not _note_not_copied(failed):
		return _refusal()
	_notice_built_in_scripts()
	_check_tool_scenes()
	if by != "restore":
		_resources.forget_tools()
	var edits_then := _edit_count.duplicate()
	var captured := _capture_unsaved()
	if captured.has("error"):
		return captured

	if _read_settings() == null:
		return error_conflict("project.godot cannot be read, so no checkpoint can be made. Nothing was changed.", {"suggestion": "Look for an unfinished edit or merge marks in it."})
	_settings = _read_settings()
	var not_kept: Array = []
	var bytes := 0
	for path: String in index.files:
		var entry: Array = index.files[path]
		bytes += entry[Snapshot.SIZE]
		if not index.is_kept(entry[Snapshot.ID]):
			not_kept.append({"path": path, "size": entry[Snapshot.SIZE], "why": "exported game" if entry[Snapshot.KIND] == Snapshot.OUTPUT else "larger than %s" % String.humanize_size(Snapshot.FILE_LIMIT) if entry[Snapshot.SIZE] > Snapshot.FILE_LIMIT else "images, sounds and models have a limit of %s" % String.humanize_size(Snapshot.BINARY_LIMIT)})
	not_kept.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a["size"] > b["size"])
	if by != "restore" and not current.is_empty():
		store.update(current, {"ended": Time.get_unix_time_from_system()})
	var info := {
		"name": title if not title.is_empty() else AUTOMATIC,
		"by": by, "pid": OS.get_process_id(),
		"godot": get_godot_version_string(), "files": index.files.size(), "bytes": bytes,
		"not_kept": not_kept.size(), "not_kept_files": not_kept.slice(0, 50),
		"unsaved": captured["texts"].keys(), "unsaved_not_kept": captured["missing"],
	}
	if by == "restore":
		info["ended"] = Time.get_unix_time_from_system()
	var detail := {
		"files": index.files.duplicate(), "folders": index.folders.duplicate(), "settings": _settings.duplicate(),
		"executable": Snapshot.executables(index.files.keys()), "autoloads": _autoload_order(), "editor": captured["texts"], "left_out": index.left_out.merged(index.links), "git": _git_head(),
	}
	# The checkpoints before this one have to know whose edits are not saved yet.
	for path: String in _edited_by_person:
		_note_edit(path, CheckpointStore.EDITOR)
	for path: String in _edited_by_tool:
		_note_edit(path, CheckpointStore.TOOL)
	for path: String in captured["texts"]:
		if not is_scene_resource_path(path):
			_note_edit(path, CheckpointStore.EDITOR)  # typed in the script editor
	# Nothing names these copies yet: deleting an old checkpoint must not take them.
	_adding += 1
	for copy: String in captured["texts"].values():
		store.pending[copy] = true
	var added: Variant = await _in_background(store.add.bind(info, detail))
	_adding -= 1
	if _adding == 0:
		store.pending = {}
	var id := str(added) if added is String else ""
	if id.is_empty():
		blocked = {"message": "%s cannot be written." % ROOT, "files": []}
		changed.emit()
		return _refusal()
	# What was edited before is in the checkpoint now, if it could be kept.
	var unsaved := unsaved_scenes()
	for edits: Dictionary in [_edited_by_person, _edited_by_tool] if by != "restore" else []:
		for path: String in edits.keys():
			if (captured["texts"].has(path) and edits_then.get(path, 0) == _edit_count.get(path, 0)) or not unsaved.has(path):
				if unsaved.has(path):
					(_person_before if is_same(edits, _edited_by_person) else _tool_before)[path] = true
				edits.erase(path)
	if by != "restore":
		current = id
		_last_tool = Time.get_unix_time_from_system()
	store.prune(_needed(), index.files)
	_index_changed = true
	changed.emit()
	return {"id": id}


## Ends the open checkpoint: later changes by tools start a new one.
func end_checkpoint() -> void:
	var id := current
	if id.is_empty():
		return
	await _look(true, _who_without_tool)
	if current == id:
		store.update(id, {"ended": Time.get_unix_time_from_system()})
		current = ""
		changed.emit()


## The checkpoints that must not be deleted.
func _needed() -> Array:
	var out: Array = [current, _restoring_from]
	for id: String in store.ids():
		if store.infos[id].get("by") == "restore":
			out.append(id)
			break
	if not interrupted.is_empty():
		out.append(interrupted.get("before", ""))
		out.append(interrupted.get("of", ""))
	for id: String in store.infos:
		if not store.infos[id].has("ended"):
			out.append(id)
	return out


## Deletes checkpoints: for the panel only, there is no tool for it.
## Returns "" or why not.
func delete_checkpoint(id: String) -> String:
	if restoring or _beginning or _adding > 0:
		return "Files are being put back or copied right now. Try again in a few seconds."
	if not interrupted.is_empty() and id in [interrupted.get("before", ""), interrupted.get("of", "")]:
		return "It is needed to finish the undo that was interrupted."
	if id == current:
		await end_checkpoint()
	# A look at the files makes copies that nothing names until it has ended.
	while _looking and _warm and is_inside_tree():
		await get_tree().process_frame
	if _looking or restoring or _beginning or _adding > 0:
		return "Files are being put back or copied right now. Try again in a few seconds."
	var problem := store.remove(id)
	if problem.is_empty():
		store.prune(_needed(), index.files)
	changed.emit()
	return problem


func set_auto(on: bool) -> void:
	auto = on
	DirAccess.make_dir_recursive_absolute(ROOT)
	FileStore.write_text(OPTIONS, JSON.stringify({"auto": on}))
	if on:
		without = false
		if not _warm:
			await _open_store()
			await _look_at_everything()
	changed.emit()


func go_on_without_copies(on: bool) -> void:
	without = on
	if on and not current.is_empty():
		store.update(current, {"ended": Time.get_unix_time_from_system()})
		current = ""
	changed.emit()


## Keeps what is open and not saved, without saving it and without changing it.
## {texts: {path: id}, missing: [what could not be kept]} or {error}
func _capture_unsaved() -> Dictionary:
	var texts := {}
	var missing: Array = []
	var roots: Array = []
	if EditorInterface.has_method("get_open_scene_roots"):
		roots = EditorInterface.call("get_open_scene_roots")
	elif get_edited_root() != null:
		roots = [get_edited_root()]
	var scenes := unsaved_scenes()
	for path: String in _unsaved_built_in_scripts():
		missing.append("the unsaved script inside %s" % path)
		scenes.erase(path)
	for root: Node in roots:
		if root.scene_file_path.is_empty():
			missing.append("the scene \"%s\", which was never saved to a file" % root.name)
			continue
		var path := _path_of(root.scene_file_path)
		if not scenes.has(path) or not index.covers(path):
			continue
		var bytes := _scene_as_file(root, path)
		if bytes.is_empty():
			missing.append("the unsaved changes in %s" % path)
		else:
			texts[path] = bytes
		scenes.erase(path)
	for path: String in scenes:
		missing.append("the unsaved changes in %s, which is not in front" % path)
	var unsaved := unsaved_texts()
	for path: String in unsaved[0]:
		var text: Variant = _text_in_editor(path)
		if text is String and index.covers(path):
			texts[path] = _as_on_disk(path, text)
		else:
			missing.append("the unsaved changes in %s" % path)
	for name: String in unsaved[1]:
		missing.append("the unsaved changes in %s" % name)
	var resources := _resources.edited_by_person(index.files)
	missing.append_array(resources[0].map(func(path: String) -> String: return "the unsaved changes in %s (a resource that was changed in the editor)" % path))
	if not resources[1].is_empty():
		missing.append("unsaved changes in %d more resource files, if there are any: there was no time to look at them (%s%s)" % [resources[1].size(), ", ".join(resources[1].slice(0, 3)), ", ..." if resources[1].size() > 3 else ""])
	for path: String in texts:
		var id := FileStore.id_of(texts[path])
		# A copy that was damaged is made again: this may be the only one.
		if store.files.has(id) and store.files.get_bytes(id) == null:
			store.files.forget(id)
		if not store.files.put_bytes(id, texts[path], true):
			_note_not_copied([{"path": path, "why": store.files.failed}])
			return _refusal()
		texts[path] = id
	return {"texts": texts, "missing": missing}


## What saving this scene would write. Empty when it cannot be done.
func _scene_as_file(root: Node, path: String) -> PackedByteArray:
	var packed := PackedScene.new()
	# Another editor of this project may do the same right now.
	var temp := ROOT.path_join("unsaved-%d.%s" % [OS.get_process_id(), path.get_extension()])
	if packed.pack(root) != OK or ResourceSaver.save(packed, temp) != OK:
		return PackedByteArray()
	var bytes := FileAccess.get_file_as_bytes(temp)
	DirAccess.remove_absolute(temp)
	if path.get_extension().to_lower() != "tscn":
		return bytes
	# The file got no uid, because it was saved to another place.
	var text := bytes.get_string_from_utf8()
	var uid := _header_uid(FileAccess.get_file_as_bytes(path))
	var head := text.get_slice("\n", 0)
	if not uid.is_empty() and head.ends_with("]") and not head.contains(" uid="):
		text = head.trim_suffix("]") + " uid=\"%s\"]" % uid + text.substr(head.length())
	return text.to_utf8_buffer()


func _header_uid(bytes: PackedByteArray) -> String:
	var head := bytes.slice(0, 400).get_string_from_utf8().get_slice("\n", 0)
	return head.get_slice(" uid=\"", 1).get_slice("\"", 0) if head.begins_with("[gd_") and head.contains(" uid=\"") else ""


## The text of an editor with the line ends and the BOM of the file.
func _as_on_disk(path: String, text: String) -> PackedByteArray:
	var disk := FileAccess.get_file_as_bytes(path) if FileAccess.file_exists(path) else PackedByteArray()
	if disk.get_string_from_utf8().contains("\r\n"):
		text = text.replace("\r\n", "\n").replace("\n", "\r\n")
	var out := text.to_utf8_buffer()
	if disk.slice(0, 3) == PackedByteArray([0xEF, 0xBB, 0xBF]):
		out = PackedByteArray([0xEF, 0xBB, 0xBF]) + out
	return out


func _autoload_order() -> Array:
	var keys: Array = _settings.keys().filter(func(key: String) -> bool: return key.begins_with("autoload/"))
	keys.sort_custom(func(a: String, b: String) -> bool: return ProjectSettings.get_order(a) < ProjectSettings.get_order(b) if ProjectSettings.has_setting(a) and ProjectSettings.has_setting(b) else a < b)
	return keys


## Which commit the project is at: only read, never changed.
func _git_head() -> Dictionary:
	var folder := ProjectSettings.globalize_path("res://").trim_suffix("/")
	for up in 6:
		var git := folder.path_join(".git")
		if FileAccess.file_exists(git):  # a worktree
			var to := FileAccess.get_file_as_string(git).strip_edges().trim_prefix("gitdir:").strip_edges()
			git = to if to.is_absolute_path() else folder.path_join(to).simplify_path()
		if FileAccess.file_exists(git.path_join("HEAD")):
			var head := FileAccess.get_file_as_string(git.path_join("HEAD")).strip_edges()
			var commit := head
			if head.begins_with("ref: "):
				commit = _git_commit(git, head.trim_prefix("ref: "))
			return {"head": head, "commit": commit}
		if folder.get_base_dir() == folder or folder.is_empty():
			break
		folder = folder.get_base_dir()
	return {}


func _git_commit(git: String, ref: String) -> String:
	# The worktrees of a repository share their branches.
	var common := git
	if FileAccess.file_exists(git.path_join("commondir")):
		var to := FileAccess.get_file_as_string(git.path_join("commondir")).strip_edges()
		common = to if to.is_absolute_path() else git.path_join(to).simplify_path()
	for folder: String in [git, common]:
		if FileAccess.file_exists(folder.path_join(ref)):
			return FileAccess.get_file_as_string(folder.path_join(ref)).strip_edges()
	if FileAccess.file_exists(common.path_join("packed-refs")):
		for line: String in FileAccess.get_file_as_string(common.path_join("packed-refs")).split("\n"):
			if line.strip_edges().ends_with(" " + ref):
				return line.get_slice(" ", 0)
	return ""


# ── What changed since ───────────────────────────────────────────────────────

## Everything that is different from a checkpoint:
## {rows, automatic, git_changed, incomplete} or {error}.
##
## A row is one thing to put back: a file with its .uid and .import, two files
## when it was renamed, or one project setting.
## {path, to, change: created|modified|deleted|renamed|unsaved, who, tools,
##  parts: [{path, base, now}], setting, unsaved, can, why_not, conflict, allowed}
func changes_since(id: String) -> Dictionary:
	if not store.infos.has(id):
		return error_not_found("Checkpoint '%s'" % id, "Call checkpoint_list.")
	if not _warm:
		await _look_at_everything()
	# What a tool is writing right now counts as its work when it has ended. A
	# tool that takes very long is not waited for: then it is not clear whose it is.
	var deadline := Time.get_ticks_msec() + int(WAIT_FOR_TOOL_SEC * 1000.0)
	while Time.get_ticks_msec() < deadline and _is_writing():
		await get_tree().process_frame
		if not is_inside_tree():
			return error_internal("The plugin was stopped")
	var failed := await _look(true, _who_without_tool)
	if not is_inside_tree():
		return error_internal("The plugin was stopped")
	if not store.infos.has(id):  # deleted meanwhile
		return error_not_found("Checkpoint '%s'" % id, "Call checkpoint_list.")
	var detail := store.detail(id)
	if detail.is_empty():
		return error_internal("The checkpoint '%s' is damaged: its list of files cannot be read. Nothing was changed." % id)
	var known: Variant = store.lines_since(id)
	var lines: Dictionary = known if known is Dictionary else {}
	var out := _rows(id, detail, lines)
	# A tool changed a resource, and it is not saved: the file tells nothing.
	for path: String in _resources.unsaved_by_tool(float(store.infos[id].get("created", 0.0))):
		if index.files.has(path) and not out["rows"].any(func(row: Dictionary) -> bool: return row["parts"].any(func(part: Dictionary) -> bool: return part["path"] == path)):
			out["rows"].append({"path": path, "to": "", "change": "unsaved", "who": "tool" if _resources.is_only_by_tool(path) else "both", "tools": [], "setting": "",
				"parts": [{"path": path, "base": index.id_at(path), "now": index.id_at(path)}], "unsaved": "tool", "can": false,
				"why_not": UNSAVED_RESOURCE, "conflict": false, "allowed": false})
	if not failed.is_empty():
		out["incomplete"] = failed.map(func(f: Dictionary) -> String: return f["path"])
	if _read_settings() == null:
		out["incomplete"] = out.get("incomplete", []) + [PROJECT_FILE]
	var git: Dictionary = detail["git"]
	out["git_changed"] = not git.is_empty() and _git_head() != git
	return out


func _rows(id: String, detail: Dictionary, lines: Dictionary) -> Dictionary:
	var base: Dictionary = detail["files"]
	# Files that belong together: a.png, a.png.import
	var groups := {}
	var only_kept := {}  # files that are as they were, but the unsaved text of then is nowhere else
	var only_saved := {}  # files that are as they were in the editor then, but were not saved so
	var kept: Dictionary = detail["editor"]
	for path: String in base.merged(index.files).merged(kept):
		# Unsaved edits that a restore threw away have not changed the file.
		var discarded: bool = kept.has(path) and kept[path] != index.id_at(path) and lines.get(path, []).any(func(line: Dictionary) -> bool: return line.get("f") == line.get("o") and (line.has("d") or line.get("n") in ["checkpoint_restore", "close_script", "reload_open_scripts"]))
		if discarded and _was_written_since_discarded(kept[path], lines[path]):
			only_kept[path] = true
		# Somebody saved such edits, and then the file went back (with Git, for example).
		if not discarded and kept.has(path) and kept[path] != index.id_at(path) and index.covers(path) and (base[path][Snapshot.ID] if base.has(path) else "") == index.id_at(path):
			var steps: Array = lines.get(path, []).filter(func(line: Dictionary) -> bool: return line.get("f") != line.get("o"))
			if not steps.is_empty() and steps[-1].get("n") != "checkpoint_restore":  # else it was chosen
				only_kept[path] = true
		# This is the checkpoint from before a restore, and that wrote the unsaved
		# text of then over the file: the saved version is only here.
		if kept.has(path) and kept[path] == index.id_at(path) and base.has(path) and base[path][Snapshot.ID] != kept[path] \
				and lines.get(path, []).any(func(line: Dictionary) -> bool: return line.get("f") == base[path][Snapshot.ID] and line.get("n") == "checkpoint_restore" and line.get("r") == id):
			only_saved[path] = true
		if discarded or only_kept.has(path) or only_saved.has(path):
			groups.get_or_add(path, []).append(path)  # its .uid can be there already
			continue
		if not base.has(path) and not index.files.has(path):
			continue  # it was only in the editor, and still is
		if path == PROJECT_FILE or (kept.has(path) and kept[path] == index.id_at(path)) or Snapshot.same_content(base.get(path), index.files.get(path)) or (not index.files.has(path) and not index.covers(path)):
			continue
		var main := path
		if path.get_extension() in ["uid", "import"]:
			var owner := path.get_basename()
			if base.has(owner) or index.files.has(owner):
				main = owner
		if not groups.has(main):
			groups[main] = []
		if not path in groups[main]:
			groups[main].append(path)

	var rows: Array = []
	var automatic := 0
	for main: String in groups:
		var row := _row(main, groups[main], base, lines)
		if row.is_empty():
			automatic += 1
		else:
			if only_kept.has(main) and row["who"] == "tool":
				row["who"] = "both"  # the text is the person's
			if only_kept.has(main):
				row["origin"] = ""
			if only_saved.has(main):
				row["only_saved"] = true
				row["who"] = "both"  # it went on purpose: only the person may choose it
			rows.append(row)
	rows = _join_renamed(rows)
	for row: Dictionary in rows:
		if row["parts"].any(func(part: Dictionary) -> bool: return part["base"].is_empty() and _was_left_out(detail["left_out"], part["path"])):
			row["can"] = false
			row["why_not"] = "checkpoints left it out at that time, so nobody knows whether it was there"
	_add_unsaved(rows, detail, lines)
	rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a["path"] < b["path"])
	rows.append_array(_setting_rows(detail["settings"], lines))
	for row: Dictionary in rows:
		row["conflict"] = row["who"] == "both" or row["unsaved"] == "person"
		row["allowed"] = row["who"] == "tool" and row["can"] and not row["conflict"]
	return {"rows": rows, "automatic": automatic}


## The edits that a tool threw away were put back, and then somebody else took the
## file back again: that was a choice, and no tool may go against it.
func _was_written_since_discarded(id: String, lines: Array) -> bool:
	var written := false
	var last := {}
	for line: Dictionary in lines:
		if line.get("f") == line.get("o"):
			if line.has("d") or line.get("n") in ["close_script", "reload_open_scripts"]:
				written = false
			continue
		written = written or line.get("o") == id
		last = line
	return written and not (last.get("w") == CheckpointStore.TOOL and last.get("n") == "checkpoint_restore")


func _row(main: String, paths: Array, base: Dictionary, lines: Dictionary) -> Dictionary:
	var change := "modified"
	if not index.files.has(main):
		change = "deleted"  # also text that had no file any more
	elif not base.has(main):
		change = "created"
	var parts: Array = []
	var who := {}
	var tools := {}
	var origin := {}
	var backs := {}
	for path: String in paths:
		var from: String = base[path][Snapshot.ID] if base.has(path) else ""
		var now := index.id_at(path)
		var steps := CheckpointStore.steps(from, now, lines.get(path, []))
		# The file was deleted and made again: Godot has made other ones for it.
		var made_again: bool = not from.is_empty() and steps.any(func(step: Dictionary) -> bool: return step["o"] == "")
		if path != main and change == "modified" and not made_again and steps.all(func(step: Dictionary) -> bool: return step["w"] == CheckpointStore.GODOT):
			continue  # Godot made it for a file that stays
		for step: Dictionary in steps:
			if step["w"] != CheckpointStore.GODOT or path == main:
				who[step["w"]] = true
			if step["w"] in [CheckpointStore.TOOL, CheckpointStore.UNCLEAR] and not step["n"].is_empty():
				tools[step["n"]] = true
		var from_panel := CheckpointStore.origins(from, now, lines.get(path, []))
		if from != now:
			backs[path] = from_panel.get("back", false)
		for step: Dictionary in from_panel.get("steps", steps):
			if step["w"] != CheckpointStore.GODOT or path == main:
				origin[step["w"]] = true
			if step["w"] in [CheckpointStore.TOOL, CheckpointStore.UNCLEAR] and not step["n"].is_empty():
				tools[step["n"]] = true
		parts.append({"path": path, "base": from, "now": now})
	if parts.is_empty():
		return {}
	if who.is_empty():  # only what belongs to it is another one now
		for line: Dictionary in lines.get(main, []):
			who[line["w"]] = true
			if line["w"] in [CheckpointStore.TOOL, CheckpointStore.UNCLEAR] and not line["n"].is_empty():
				tools[line["n"]] = true
	var row := {"path": main, "to": "", "change": change, "who": _verdict(who), "origin": _origin(who, origin, backs.get(main, true in backs.values())), "tools": tools.keys(), "parts": parts, "setting": "", "unsaved": "", "can": true, "why_not": ""}
	for part: Dictionary in parts:
		if not part["base"].is_empty() and not index.is_kept(part["base"]):
			row["can"] = false
			row["why_not"] = "there is no copy of it from that time (too large)"
		elif index.files.has(part["path"]) and index.files[part["path"]][Snapshot.KIND] == Snapshot.OUTPUT:
			row["can"] = false
			row["why_not"] = "it is an exported game, and no copies are made of those: delete it yourself if you do not need it"
	return row


func _was_left_out(left_out: Dictionary, path: String) -> bool:
	if left_out.has(path):
		return true
	var folder := path.get_base_dir()
	while folder.length() > "res://".length():
		if left_out.has(folder):
			return true
		folder = folder.get_base_dir()
	return false


func _verdict(who: Dictionary) -> String:
	if who.has(CheckpointStore.UNCLEAR) or (who.has(CheckpointStore.TOOL) and who.size() > 1):
		return "both"
	if who.has(CheckpointStore.TOOL):
		return "tool"
	return "editor" if who.size() == 1 and who.has(CheckpointStore.EDITOR) else "outside"


## What the panel and checkpoint_diff say where a person used the panel. Was this
## version put back: whose work it is ("tool", "both", "other"), or "undo" when that
## is not known. Was it changed after something was put back: by tools only
## ("again"), by tools and others ("mixed"), by others ("changed"). "" where "who"
## says it all. What a tool may undo depends on "who" alone.
func _origin(who: Dictionary, makers: Dictionary, is_back: bool) -> String:
	if _verdict(who) == "tool":
		return ""
	if not is_back:
		var made := _verdict(makers)
		if made in ["tool", "both"]:
			return "again" if made == "tool" else "mixed" if _verdict(who) != "both" else ""
		return "changed" if makers.has(CheckpointStore.UNDONE) else ""
	if makers.has(CheckpointStore.TOOL) or makers.has(CheckpointStore.UNCLEAR):
		return "both" if _verdict(makers) == "both" else "tool"
	if makers.has(CheckpointStore.UNDONE):
		return "undo" if makers.size() == 1 else "other"  # and changed by a person since
	return "other" if makers.has(CheckpointStore.OUTSIDE) else ""


## A deleted and a created file with the same content or uid are one renamed
## file, unless there are several it could be.
func _join_renamed(rows: Array) -> Array:
	var marks := {}  # mark -> [deleted rows, created rows]
	for row: Dictionary in rows:
		if not row["change"] in ["deleted", "created"]:
			continue
		var side := 0 if row["change"] == "deleted" else 1
		for part: Dictionary in row["parts"]:
			var id: String = part["base"] if side == 0 else part["now"]
			var found: Array = []
			if part["path"] == row["path"] and not id.is_empty():
				found.append(id)
				if part["path"].get_extension().to_lower() in ["tscn", "tres"]:
					var bytes: Variant = store.files.get_bytes(id)
					if bytes is PackedByteArray:
						found.append(_header_uid(bytes))
			elif part["path"].ends_with(".uid"):
				found.append("uid " + id)
			for mark: String in found:
				if mark.is_empty() or mark.begins_with("~"):
					continue
				if not marks.has(mark):
					marks[mark] = [[], []]
				if not row in marks[mark][side]:
					marks[mark][side].append(row)
	var gone: Array = []
	for mark: String in marks:
		var pair: Array = marks[mark]
		if pair[0].size() != 1 or pair[1].size() != 1 or pair[0][0] in gone or pair[1][0] in gone:
			continue
		var old: Dictionary = pair[0][0]
		var new: Dictionary = pair[1][0]
		if old["change"] == "renamed" or _other_uid(old, new):
			continue
		old["change"] = "renamed"
		old["to"] = new["path"]
		old["parts"] = old["parts"] + new["parts"]
		for tool: String in new["tools"]:
			if not tool in old["tools"]:
				old["tools"].append(tool)
		if old["origin"] != new["origin"]:
			old["origin"] = _joined_origin(old, new)
		if old["who"] != new["who"]:
			old["who"] = "both" if "tool" in [old["who"], new["who"]] or "both" in [old["who"], new["who"]] else "outside"
		if not new["can"]:
			old["can"] = false
			old["why_not"] = new["why_not"]
		gone.append(new)
	return rows.filter(func(row: Dictionary) -> bool: return not row in gone)


## The origin of a renamed file, of which one half has another one than the other.
func _joined_origin(old: Dictionary, new: Dictionary) -> String:
	var origins := [old["origin"], new["origin"]]
	var by_tools := [old, new].map(func(row: Dictionary) -> String:
		return {"tool": "all", "again": "all", "both": "some", "mixed": "some", "undo": "none", "other": "none", "changed": "none"}.get(row["origin"], {"tool": "all", "both": "some"}.get(row["who"], "none")))
	var both_back: bool = origins.all(func(origin: String) -> bool: return origin in ["tool", "both", "undo", "other"])
	if by_tools == ["all", "all"]:
		return "tool" if "tool" in origins else "again"
	if by_tools != ["none", "none"]:
		return "both" if both_back else "mixed"
	return "other" if both_back else "changed"


## Two small files can hold the same text and still be two files.
func _other_uid(old: Dictionary, new: Dictionary) -> bool:
	var uids: Array = []
	for part: Dictionary in old["parts"]:
		if part["path"].ends_with(".uid") and not part["base"].is_empty():
			uids.append(part["base"])
	for part: Dictionary in new["parts"]:
		if part["path"].ends_with(".uid") and not part["now"].is_empty():
			uids.append(part["now"])
	return uids.size() == 2 and uids[0] != uids[1]


## Notes what is not saved, and adds a row where only the editor shows a change.
func _add_unsaved(rows: Array, detail: Dictionary, lines: Dictionary) -> void:
	_notice_built_in_scripts()
	_check_tool_scenes()
	var scenes := unsaved_scenes()
	var texts := unsaved_texts()
	for row: Dictionary in rows:
		for part: Dictionary in row["parts"]:
			var path: String = part["path"]
			if scenes.has(path):
				row["unsaved"] = "tool" if _edited_by_tool.has(path) and not _edited_by_person.has(path) and row["unsaved"] != "person" else "person"
				if _edited_by_tool.has(path) and row["who"] != "tool":
					row["who"] = "both"  # somebody saved it, and a tool went on
					if not row.get("origin") in ["tool", "again"]:
						row["origin"] = ""
			elif texts[0].has(path) or _is_named(path, texts[1]):
				row["unsaved"] = "person"
			elif _resources.is_unsaved(path):
				if row["unsaved"] != "person":
					row["unsaved"] = "tool" if _resources.is_only_by_tool(path) else "person"
				row["can"] = false
				row["why_not"] = UNSAVED_RESOURCE
	var shown := _editor_texts() if not texts[0].is_empty() else {}
	# Code can change a scene without its undo history, so the count is not enough.
	var content := _hash_scenes(scenes.keys())
	for row: Dictionary in rows:
		if not row["unsaved"].is_empty():
			row["edit"] = row["parts"].map(func(part: Dictionary) -> Array: return [_edit_count.get(part["path"], 0), hash(shown.get(part["path"], "")), content.get(part["path"], 0)])
	for path: String in scenes:
		if not index.files.has(path) or rows.any(func(row: Dictionary) -> bool: return row["parts"].any(func(part: Dictionary) -> bool: return part["path"] == path)):
			continue
		var by_tool: bool = _edited_by_tool.has(path)
		var by_person: bool = _edited_by_person.has(path)
		for line: Dictionary in lines.get(path, []):
			if line.get("f") == line.get("o"):
				by_tool = by_tool or line.get("w") == CheckpointStore.TOOL
				by_person = by_person or line.get("w") == CheckpointStore.EDITOR
		if not by_tool:
			continue  # nothing but the person's own edits
		var id := index.id_at(path)
		rows.append({"path": path, "to": "", "change": "unsaved", "who": "both" if by_person else "tool", "tools": [], "setting": "",
			"parts": [{"path": path, "base": detail["files"][path][Snapshot.ID] if detail["files"].has(path) else id, "now": id}],
			"edit": [[_edit_count.get(path, 0), hash(""), content.get(path, 0)]], "unsaved": "person" if by_person else "tool", "can": index.is_kept(id), "why_not": "" if index.is_kept(id) else "there is no copy of it"})


func _setting_rows(base: Dictionary, lines: Dictionary) -> Array:
	var out: Array = []
	var keys := base.merged(_settings).keys()
	keys.sort()
	for key: String in keys:
		var from: String = base.get(key, "")
		var now: String = _settings.get(key, "")
		if from == now:
			continue
		var path := PROJECT_FILE + "#" + key
		var who := {}
		var tools := {}
		var origin := {}
		for step: Dictionary in CheckpointStore.steps(from, now, lines.get(path, [])):
			who[step["w"]] = true
			if step["w"] in [CheckpointStore.TOOL, CheckpointStore.UNCLEAR] and not step["n"].is_empty():
				tools[step["n"]] = true
		var from_panel := CheckpointStore.origins(from, now, lines.get(path, []))
		for step: Dictionary in from_panel.get("steps", []):
			origin[step["w"]] = true
			if step["w"] in [CheckpointStore.TOOL, CheckpointStore.UNCLEAR] and not step["n"].is_empty():
				tools[step["n"]] = true
		out.append({"path": path, "to": "", "change": "created" if from.is_empty() else "deleted" if now.is_empty() else "modified",
			"who": _verdict(who), "origin": _origin(who, origin, from_panel.get("back", false)), "tools": tools.keys(), "parts": [{"path": path, "base": from, "now": now}], "setting": key,
			"unsaved": "", "can": true, "why_not": ""})
	return out


## The version of a row that a person has looked at: when this is another one
## later, the file was changed in between, or somebody went on editing.
static func signature(row: Dictionary) -> String:
	return str(row["change"]) + str(row["who"]) + str(row["unsaved"]) + str(row.get("edit", "")) + JSON.stringify(row["parts"])


## The rows that only the restore that `id` was made for changed, and nobody since.
func only_from_restore(rows: Array, id: String) -> Array:
	var lines: Variant = store.lines_since(id)
	return rows.filter(_is_from_restore.bind(id, lines)) if lines is Dictionary else []


func _is_from_restore(row: Dictionary, id: String, lines: Dictionary) -> bool:
	if not row["unsaved"].is_empty():
		return false  # edited since
	var found := false
	for part: Dictionary in row["parts"]:
		for line: Dictionary in lines.get(part["path"], []):
			if line["n"] == "checkpoint_restore" and line.get("r") == id:
				found = true
			elif line["w"] != CheckpointStore.GODOT:
				return false
	return found


# ── Showing the difference ───────────────────────────────────────────────────

## The text of a version, or null when it is no text or there is no copy.
## `marks` is filled with "bom" when it starts with one.
func text_of_version(id: String) -> Variant:
	if id.is_empty():
		return ""
	if not Snapshot.is_real(id) or store.files.size_of(id) > MAX_DIFF_BYTES:
		return null
	var bytes: Variant = store.files.get_bytes(id)
	if not bytes is PackedByteArray or bytes.size() > MAX_DIFF_BYTES:
		return null
	# char(0xFEFF) stays in the text, so that putting it back gives the same bytes.
	var bom: bool = bytes.slice(0, 3) == PackedByteArray([0xEF, 0xBB, 0xBF])
	var text: String = bytes.slice(3 if bom else 0).get_string_from_utf8()
	if text.to_utf8_buffer() != bytes.slice(3 if bom else 0):
		return null
	return char(0xFEFF) + text if bom else text


static func _to_bytes(text: String) -> PackedByteArray:
	if text.begins_with(char(0xFEFF)):
		return PackedByteArray([0xEF, 0xBB, 0xBF]) + text.substr(1).to_utf8_buffer()
	return text.to_utf8_buffer()


## {text, added, removed, cut} of a row, from the checkpoint to now.
## kept: the unsaved versions in the checkpoint, when those come back.
func difference(row: Dictionary, max_lines: int = 200, kept: Dictionary = {}) -> Dictionary:
	if not row["setting"].is_empty():
		var part: Dictionary = row["parts"][0]
		return _within(max_lines, {"text": "- %s\n+ %s" % [part["base"].left(MAX_SETTING_TEXT) if not part["base"].is_empty() else "(not set)", part["now"].left(MAX_SETTING_TEXT) if not part["now"].is_empty() else "(not set)"], "added": 1, "removed": 1, "cut": maxi(part["base"].length(), part["now"].length()) > MAX_SETTING_TEXT})
	var out := PackedStringArray()
	var total := {"added": 0, "removed": 0, "cut": false}
	if row["change"] == "renamed":
		out.append("renamed: %s -> %s" % [row["path"], row["to"]])
	if row["change"] == "unsaved" and not row["unsaved"].is_empty():
		out.append("changed in the editor, not saved yet")
	var edited := {} if row["unsaved"].is_empty() else _in_editor(row["parts"].map(func(part: Dictionary) -> String: return part["path"]))
	for part: Dictionary in row["parts"]:
		if part["path"].get_extension() in ["uid", "import"] and row["parts"].size() > 1:
			if part["path"].get_extension() == "uid" or row["change"] != "modified" or part["base"].is_empty() or part["now"].is_empty() \
					or _has_same_options(part["base"], part["now"]):
				continue
			out.append(part["path"] + ":")
		if row["change"] == "renamed" and row["parts"].any(func(other: Dictionary) -> bool: return other["now"] == part["base"] and other["base"] == part["now"]):
			continue  # moved without a change
		var old: Variant = text_of_version(kept.get(part["path"], part["base"]))
		var new: Variant = text_of_version(part["now"])
		if edited.has(part["path"]):
			new = edited[part["path"]]
			if new == null:
				out.append("%s: its unsaved changes cannot be shown. Bring it to the front in the editor, or save it." % part["path"])
				continue
		if old == null or new == null:
			out.append("%s: no text, or no copy of it" % part["path"])
			continue
		var one := LineDiff.show(old, new, maxi(max_lines - _count_lines(out), 0))
		if not one["text"].is_empty():
			out.append(one["text"])
		total["added"] += one["added"]
		total["removed"] += one["removed"]
		total["cut"] = total["cut"] or one["cut"]
	total["text"] = "\n".join(out)
	return _within(max_lines, total)


static func _within(max_lines: int, shown: Dictionary) -> Dictionary:
	var lines: PackedStringArray = shown["text"].split("\n")
	if lines.size() > max_lines:
		shown["text"] = "\n".join(lines.slice(0, maxi(max_lines, 0)))
		shown["cut"] = true
	return shown


static func _count_lines(texts: PackedStringArray) -> int:
	var out := texts.size()
	for text in texts:
		out += text.count("\n")
	return out


## The unsaved content of these files in the editor: {path: text, or null when
## it cannot be told}.
func _in_editor(paths: Array) -> Dictionary:
	var out := {}
	var scenes := unsaved_scenes()
	var texts: Dictionary = unsaved_texts()[0]
	var roots: Array = EditorInterface.call("get_open_scene_roots") if EditorInterface.has_method("get_open_scene_roots") else [get_edited_root()]
	for path: String in paths:
		if scenes.has(path):
			out[path] = null
			for root: Node in roots:
				if root != null and _path_of(root.scene_file_path) == path and path.get_extension().to_lower() == "tscn" and not _unsaved_built_in_scripts().has(path):
					var bytes := _scene_as_file(root, path)
					if not bytes.is_empty():
						out[path] = bytes.get_string_from_utf8()
		elif texts.has(path):
			var text: Variant = _text_in_editor(path)
			out[path] = _as_on_disk(path, text).get_string_from_utf8() if text is String else null
		elif _resources.is_unsaved(path):
			out[path] = null
	return out


## What without_tool_changes() would change in the file as it is now.
func difference_of_merge(row: Dictionary, merged: String, max_lines: int = 200) -> Dictionary:
	return LineDiff.show(str(text_of_version(row["parts"][0]["now"])), merged, max_lines)


## For a file that tools and others changed: its text without the changes of the
## tools. {text, id} or {why}. Only for scripts and other plain texts: a scene can
## break even when the lines do not touch.
func without_tool_changes(checkpoint: String, row: Dictionary) -> Dictionary:
	if row["change"] != "modified" or not row["setting"].is_empty() or row["parts"].is_empty() or row["parts"][0]["path"] != row["path"]:
		return {"why": "only for files that were changed, not created, deleted or renamed"}
	if row["path"].get_extension().to_lower() in ["tscn", "tres", "scn", "res", "import", "uid"]:
		return {"why": "a scene or resource can break even when the changed lines do not touch"}
	if not row["unsaved"].is_empty():
		return {"why": "it has unsaved changes in the editor: save it first"}
	var part: Dictionary = row["parts"][0]
	var known: Variant = store.lines_since(checkpoint)
	var steps := CheckpointStore.steps(part["base"], part["now"], (known as Dictionary).get(part["path"], []) if known is Dictionary else [])
	if not steps.any(func(step: Dictionary) -> bool: return step["w"] == CheckpointStore.TOOL):
		return {"why": "no tool changed it"}
	if steps.any(func(step: Dictionary) -> bool: return step["w"] == CheckpointStore.UNCLEAR):
		return {"why": "it is not known which changes are the tool's"}
	if steps.any(func(step: Dictionary) -> bool: return step.has("chosen")):
		return {"why": "somebody went back to an earlier version of the tool: that was their choice"}
	var text: Variant = text_of_version(part["now"])
	if text == null:
		return {"why": "no text, or no copy of it"}
	# The last change comes off first.
	steps.reverse()
	for step: Dictionary in steps:
		if step["w"] != CheckpointStore.TOOL or step["f"] == step["o"]:
			continue
		var old: Variant = text_of_version(step["f"])
		var new: Variant = text_of_version(step["o"])
		if old == null or new == null:
			return {"why": "there is no copy of every version"}
		text = LineDiff.merge(new, old, text)
		if text == null:
			return {"why": "both changed the same or neighbouring lines"}
	return {"text": text}


# ── Putting back ─────────────────────────────────────────────────────────────

## Puts rows of changes_since() back. choices: {row path: {"do": "restore" |
## "merge", "saved_version": bool, "seen": signature()}}. by_person: called from
## the panel. Returns the answer for a tool: {result} or {error}; nothing is
## changed when it is an error.
func restore(id: String, choices: Dictionary, by_person: bool) -> Dictionary:
	if restoring or _beginning:
		return error_conflict("Files are being put back or copied already. Nothing was changed.", {"suggestion": "Try again in a few seconds."})
	_note_used(id)
	_check_journal()
	if not interrupted.is_empty():
		return _refusal_interrupted()
	if not _busy().is_empty():
		return _refusal_busy()
	if EditorInterface.is_playing_scene():
		return error_conflict("The game is running. Nothing was changed.", {"suggestion": "Stop it first (stop_scene)."})
	var locked := store.take_lock()
	if not locked.is_empty():
		return error_conflict("%s Nothing was changed." % locked, {"suggestion": "Try again in a few seconds."})
	if _check_journal() or not interrupted.is_empty():
		store.drop_lock()
		return _refusal_interrupted()
	_edits_meanwhile = {}
	_as_written = {}
	restoring = true
	store.held = {}
	_restoring_from = id
	var result := await _restore_checked(id, choices, by_person)
	_restoring_from = ""
	_placing = false
	restoring = false
	_take_over_edits()
	store.drop_lock()
	if interrupted.is_empty():
		store.held = {}
	if is_inside_tree():
		changed.emit()
		if not by_person and result.has("result"):
			tool_ended.emit()  # after() does not see this tool: it makes its own copy
	return result


## What was edited while files were put back is the person's, like any edit.
func _take_over_edits() -> void:
	for path: String in _edits_meanwhile:
		if is_inside_tree() and unsaved_scenes().has(path):
			_edited_by_person[path] = true
	_edits_meanwhile = {}


func _restore_checked(id: String, choices: Dictionary, by_person: bool) -> Dictionary:
	var texts := _editor_texts()
	var idle := await wait_for_editor_idle(15.0, 0.1)
	if not idle["idle"]:
		return error_conflict("Godot is importing or exporting. Nothing was changed.", {"suggestion": "Try again when it has finished."})
	var found := await changes_since(id)
	if found.has("error"):
		return found
	var detail := store.detail(id)
	var items: Array = []  # {path, from, to}
	var settings: Array = []  # {key, from, to}
	var rows: Array = []
	for row: Dictionary in found["rows"]:
		if not choices.has(row["path"]):
			continue
		var choice: Dictionary = choices[row["path"]]
		if not by_person and not row["allowed"]:
			return error_conflict("%s is not only the work of tools. Nothing was changed." % row["path"])
		if choice.has("seen") and choice["seen"] != signature(row):
			return error_conflict("%s changed since you looked at it. Nothing was changed." % row["path"], {"suggestion": "Look at the changes again."})
		if choice.get("do") == "merge":
			var merged := without_tool_changes(id, row)
			if merged.has("why"):
				return error_conflict("The tool's changes cannot be taken out of %s: %s. Nothing was changed." % [row["path"], merged["why"]])
			var bytes := _to_bytes(merged["text"])
			var new_id := FileStore.id_of(bytes)
			if not store.files.put_bytes(new_id, bytes, true, true):
				return error_internal("No room for a copy of %s. Nothing was changed." % row["path"])
			items.append({"path": row["path"], "from": row["parts"][0]["now"], "to": new_id})
		elif not row["can"]:
			return error_conflict("%s cannot be put back: %s. Nothing was changed." % [row["path"], row["why_not"]])
		elif not row["setting"].is_empty():
			settings.append({"key": row["setting"], "from": row["parts"][0]["now"], "to": row["parts"][0]["base"]})
		else:
			for part: Dictionary in row["parts"]:
				var to: String = part["base"]
				# What was in the editor then, with the unsaved work of the person.
				if detail["editor"].has(part["path"]) and not choice.get("saved_version", false) and not row.has("only_saved"):
					to = str(detail["editor"][part["path"]])
				items.append({"path": part["path"], "from": part["now"], "to": to})
		rows.append(row)
	var lost: Array = choices.keys().filter(func(path: String) -> bool: return not rows.any(func(row: Dictionary) -> bool: return row["path"] == path))
	if not lost.is_empty():
		return error_conflict("Not changed since the checkpoint (any more): %s. Nothing was changed." % ", ".join(PackedStringArray(lost)), {"suggestion": "Look at the changes again."})
	if rows.is_empty():
		return success({"applied": false, "restored": [], "next": "Nothing to put back."})

	var now_executable := Snapshot.executables(items.map(func(item: Dictionary) -> String: return item["path"]))
	for item: Dictionary in items:
		item["x"] = item["path"] in detail["executable"]
		item["x_was"] = item["path"] in now_executable
	_hold(items)
	var problem := await _check_before(items, settings, detail)
	if not problem.is_empty():
		return problem
	var users: Variant = await _in_background(_depending_on.bind(items, _names_of(items), _classes_of(items), index.files.duplicate())) if not items.is_empty() else []
	if not is_inside_tree():
		return error_internal("The plugin was stopped")
	var depending: Array = _with_settings(users, items, settings.map(func(one: Dictionary) -> String: return one["key"])) if users is Array else []
	var watched: Array = items.map(func(item: Dictionary) -> String: return item["path"]) + depending
	var loading := _loading(watched)
	# Which are looked at must not depend on what goes away.
	var skipped := _that_load(watched).slice(MAX_LOADED)

	var snapshot := await begin(_name_of_restore(rows, takes_undo_back(id, rows)), "restore")
	if snapshot.has("error"):
		return snapshot
	var before_id: String = snapshot["id"]
	var kept: Dictionary = store.detail(before_id)["editor"]
	var open := unsaved_scenes()
	var unsaved := unsaved_texts()
	open.merge(unsaved[0])
	for item: Dictionary in items:
		if (open.has(item["path"]) and not kept.has(item["path"])) or _is_named(item["path"], unsaved[1]) or _resources.is_unsaved(item["path"]):
			return error_conflict("%s has unsaved changes in the editor that could not be copied. Nothing was changed." % item["path"], {"suggestion": "Save it or close its tab, then try again."})
		if open.has(item["path"]) and store.files.get_bytes(kept[item["path"]]) == null:
			return error_internal("The copy of the unsaved changes in %s is missing or damaged. Nothing was changed. Save the file or close its tab, then try again." % item["path"])
		# begin() looked at everything once more.
		if index.id_at(item["path"]) != item["from"] or (not item["from"].is_empty() and not index.is_kept(item["from"])):
			return error_conflict("%s changed just now. Nothing was changed." % item["path"], {"suggestion": "Look at the changes again."})

	var journal := {"of": id, "before": before_id, "items": items, "settings": settings, "autoloads": detail["autoloads"],
		"folders": detail["folders"], "pid": OS.get_process_id(), "by": CheckpointStore.EDITOR if by_person else CheckpointStore.TOOL}
	if not FileStore.write_text(JOURNAL, JSON.stringify(journal)):
		return error_internal("%s cannot be written. Nothing was changed." % JOURNAL)
	_stage("journal")
	var closed: Array = []
	await _begin_placing()
	await wait_for_editor_idle(15.0, 0.0)
	if not is_inside_tree():
		return error_internal("The plugin was stopped")
	problem = _check_edits(items, texts)
	if problem.is_empty():
		problem = await _close_scenes(items, closed)
	if problem.is_empty():
		problem = _check_edits(items, texts)
	if problem.is_empty():
		_note_contents(items)
		# What is only in the editor is thrown away: without a line nobody finds it.
		if not _log_discarded(journal):
			problem = error_internal("The log of the checkpoints cannot be written. Nothing was changed.")
		else:
			problem = _write(items, settings, detail["autoloads"])
	if not problem.is_empty():
		for path: String in closed if not problem.has("half") else []:
			EditorInterface.open_scene_from_path(path)
			if kept.has(path):
				store.append([{"p": path, "f": index.id_at(path), "o": index.id_at(path), "w": journal["by"], "n": "checkpoint_restore", "r": before_id}])
				problem["error"]["message"] += " The tab of %s was read again from its file; what was not saved in it is in the checkpoint %s, and can be put back from there." % [path, before_id]
		if not problem.has("half"):
			_forget_journal()
		else:
			interrupted = journal
			_hold(items)
		_placing = false
		return problem
	var recorded := await _finish_write(journal)
	_placing = false
	if not is_inside_tree():
		return error_internal("The plugin was stopped")

	var out := await _refresh_editor(items, settings, texts)
	out["restored"] = rows.map(func(row: Dictionary) -> String: return row["path"] + (" (the tool's changes only)" if choices[row["path"]].get("do") == "merge" else ""))
	out["applied"] = true
	if recorded:
		out["undo_id"] = before_id
	else:
		out["warning"] = NOT_RECORDED % store.infos[before_id]["name"]
		out["state_before"] = before_id
	_compare_loading(watched.filter(func(path: String) -> bool: return not path in skipped), loading, skipped.size(), out)
	if users == null:
		out["also_look_at_note"] = NOT_SEARCHED
	if not depending.is_empty():
		out["also_look_at"] = depending.slice(0, MAX_NAMED)
		out["also_look_at_note"] = "These files use files that were put back, and were not put back themselves." + _and_more(depending)
	return success(out)


const AUTOMATIC := "Before the AI's changes"  # the panel shows it in its own language
const UNDOING := "Before undoing: "
const TAKING_BACK := "Before taking an undo back: "


## Does going back to this checkpoint with these rows only take back what a person
## undid? Not from the state before that was done: there it undoes once more.
func takes_undo_back(id: String, rows: Array) -> bool:
	return not rows.is_empty() and not undoes_again(id, rows) and rows.all(func(row: Dictionary) -> bool: return row.get("origin") == "undo")


## Is this the state before an undo was taken back, and is some of that undone again?
func undoes_again(id: String, rows: Array) -> bool:
	if not str(store.infos.get(id, {}).get("name", "")).begins_with(TAKING_BACK):
		return false
	# What was typed since and not saved goes with it.
	return not only_from_restore(rows.map(func(row: Dictionary) -> Dictionary: return row.merged({"unsaved": ""}, true)), id).is_empty()


## The name of the checkpoint that a restore makes. It says what was put back:
## with the name of the other checkpoint they all looked the same, and grew.
func _name_of_restore(rows: Array, is_back: bool) -> String:
	var first: String = rows[0]["setting"].get_file() if not rows[0]["setting"].is_empty() else rows[0]["path"].get_file()
	return (TAKING_BACK if is_back else UNDOING) + first + (" and %d more" % (rows.size() - 1) if rows.size() > 1 else "")


## What the script editor shows: {path: text}
func _editor_texts() -> Dictionary:
	var out := {}
	for pair: Dictionary in get_open_script_editor_pairs():
		var path := _path_of(pair["path"])
		var edit := (pair["editor"] as ScriptEditorBase).get_base_editor() as TextEdit
		if edit != null:
			out[path] = edit.text
	for tab: Dictionary in _shader_tabs():
		out[tab["path"]] = tab["edit"].text
	return out


## Resources have no undo history that tells about edits while files are put back.
func _note_contents(items: Array) -> void:
	_as_written = {}
	# Godot 4.6 has a uid in this setting, which says nothing when the file is gone.
	_layout = _layout_among(items)
	for item: Dictionary in items:
		if EditedResources.is_one(item["path"]) and ResourceLoader.has_cached(item["path"]):
			_as_written[item["path"]] = EditedResources.content(ResourceLoader.load(item["path"]))


## {} or why not: the person goes on working in one of the files.
func _check_edits(items: Array, texts: Dictionary) -> Dictionary:
	if EditorInterface.is_playing_scene():
		return error_conflict("The game was started just now. Nothing was changed.", {"suggestion": "Stop it first (stop_scene)."})
	if get_editor_busy_state()["busy"]:
		return error_conflict("Godot began to import or export just now. Nothing was changed.", {"suggestion": "Try again when it has finished."})
	if _buses != null and _buses != _buses_now():
		return error_conflict("The audio buses were changed just now. Nothing was changed.", {"suggestion": "Look at the changes again."})
	var now := _editor_state()
	for item: Dictionary in items:
		if _edited_meanwhile(item, texts, now) or _resources.is_unsaved(item["path"]):
			return error_conflict("%s was edited just now. Nothing was changed." % item["path"], {"suggestion": "Look at the changes again."})
	return {}


## Editors that only show a name (shaders, text files) do not tell the path.
func _is_named(path: String, names: Array) -> bool:
	return names.any(func(name: String) -> bool: return paths_match(name.get_file(), path.get_file()))


## What is open and not saved, for _edited_meanwhile().
func _editor_state() -> Dictionary:
	var unsaved := unsaved_texts()
	return {"texts": _editor_texts(), "unsaved": unsaved[0], "names": unsaved[1], "built_in": _unsaved_built_in_scripts()}


## Did the person go on working in this file since the restore began?
func _edited_meanwhile(item: Dictionary, texts: Dictionary, editor: Dictionary) -> bool:
	var path: String = item["path"]
	if (is_scene_resource_path(path) and editor["built_in"].has(path)) or _is_named(path, editor["names"]):
		return true
	if _edits_meanwhile.has(path) or (EditorInterface.has_method("is_object_edited") and _resources.is_unsaved(path)):
		return true
	if _as_written.has(path) and ResourceLoader.has_cached(path):  # before Godot 4.6 nothing else tells
		var content := EditedResources.content(ResourceLoader.load(path))
		if content != _as_written[path] and not (FileAccess.file_exists(path) and content == EditedResources.content(ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE))):
			return true
	var now: Variant = editor["texts"].get(path)
	if now == null:
		return editor["unsaved"].has(path)  # a text of which Godot only says that it is not saved
	var before: Variant = texts.get(path)
	if before == null:  # opened since
		before = text_of_version(item["from"])
	return before == null or _plain(now) != _plain(before)


func _plain(text: String) -> String:
	return text.trim_prefix(char(0xFEFF)).replace("\r\n", "\n")


## Called at each step of a restore. Tests replace it to stop Godot there.
func _stage(_name: String) -> void:
	pass


func _buses_now() -> int:
	return EditedResources.content(AudioServer.generate_bus_layout())


## The file of the audio buses, with the name that it has on the disk: the setting
## can spell it in another way.
func _layout_among(items: Array) -> String:
	var layout := file_of_setting(LAYOUT_SETTING, DEFAULT_LAYOUT)
	if layout.is_empty():
		layout = DEFAULT_LAYOUT
	var paths: Array = items.map(func(item: Dictionary) -> String: return item["path"])
	if not layout in paths and _ignores_case():
		for path: String in paths:
			if paths_match(path, layout):
				return path
	return layout


## 0.8 seconds after a bus was changed the editor saves them all by itself. This
## waits until nobody changes them, and remembers how they are.
func _wait_for_buses(items: Array, settings: Array) -> void:
	_buses = null
	var layout := _layout_among(items)
	if not items.any(func(item: Dictionary) -> bool: return item["path"] == layout) \
			and not settings.any(func(setting: Dictionary) -> bool: return setting["key"] == LAYOUT_SETTING):
		return
	for i in 10:
		var then := _buses_now()
		await get_tree().create_timer(1.2).timeout
		if not is_inside_tree() or _buses_now() == then:
			break
	_buses = _buses_now()


## {} when everything can be written. Keeps a copy of each file as it is now.
func _check_before(items: Array, settings: Array, detail: Dictionary) -> Dictionary:
	var paths: Array = items.map(func(item: Dictionary) -> String: return item["path"])
	await _wait_for_buses(items, settings)
	if not is_inside_tree():
		return error_internal("The plugin was stopped")
	for item: Dictionary in items:
		if _is_stamp(item["from"]) and _stamp(item["path"]) != item["from"]:
			return error_conflict("%s changed just now. Nothing was changed." % item["path"], {"suggestion": "Look at the changes again."})
	var failed := await _look_at(paths, true, _who_without_tool)
	if not failed.is_empty():
		return error_internal("There is no room for a copy of %s as it is now, so it could not be put back afterwards. Nothing was changed." % failed[0]["path"])
	for item: Dictionary in items:
		var path: String = item["path"]
		if not index.covers(path):
			return error_conflict("%s is in a folder that checkpoints leave out. Nothing was changed." % path)
		if index.id_at(path) != item["from"]:
			if _is_stamp(item["from"]) and Snapshot.is_real(index.id_at(path)) and _stamp(path) == item["from"]:
				item["from"] = index.id_at(path)  # it has a real copy now
			else:
				return error_conflict("%s changed just now. Nothing was changed." % path, {"suggestion": "Look at the changes again."})
		for id: String in [item["to"], item["from"]]:
			if not id.is_empty() and store.files.get_bytes(id) == null:
				return error_internal("The copy of %s is missing or damaged, so it cannot be put back. Nothing was changed." % path)
		if not item["from"].is_empty() or not item["to"].is_empty():
			var locked := _guard_place(item, items)
			if not locked.is_empty():
				return locked
			if FileAccess.file_exists(path) and FileAccess.get_read_only_attribute(path):
				return error(-32000, "%s is write-protected. Nothing was changed." % path, {"suggestion": "Version control such as Perforce does that. Make it writable first."})
		# A folder may have a file's name by now, or the other way round.
		var folder := path.get_base_dir()
		while folder.length() > "res://".length():
			if FileAccess.file_exists(folder) and not items.any(func(other: Dictionary) -> bool: return other["path"] == folder and other["to"].is_empty()):
				return error_conflict("%s is a file now, so %s has no place. Nothing was changed." % [folder, path])
			folder = folder.get_base_dir()
		# A new scene that is open has to be closed first.
		var open_as := _open_as(path) if item["to"].is_empty() and is_scene_resource_path(path) else ""
		if not open_as.is_empty() and open_as != path:
			return error_conflict("%s is open in the editor as %s. Nothing was changed." % [path, open_as], {"suggestion": "Close its tab, then try again."})
		if not open_as.is_empty() and not EditorInterface.has_method("close_scene"):
			return error_conflict("%s is open in the editor. Nothing was changed." % path, {"suggestion": "It was created after the checkpoint. Close its tab, then try again (Godot 4.5 and later do that by themselves)."})
	if not settings.is_empty():
		var refused := _prepare_settings()
		if not refused.is_empty():
			return refused
		var read: Variant = _read_settings()
		var now: Dictionary = read if read is Dictionary else {}
		var pending := _pending_settings()
		for setting: Dictionary in settings:
			if pending.has(setting["key"]):
				return error_conflict("The project setting %s was changed in Godot and is not saved yet. Nothing was changed." % setting["key"], {"suggestion": "Close the project settings, wait some seconds, then look at the changes again."})
			if read == null or now.get(setting["key"], "") != setting["from"]:
				return error_conflict("The project setting %s changed just now. Nothing was changed." % setting["key"])
			if not setting["to"].is_empty() and str_to_var(setting["to"]) == null and setting["to"] != "null":
				return error_internal("The old value of %s cannot be read. Nothing was changed." % setting["key"])
	if detail.is_empty():
		return error_internal("The checkpoint is damaged. Nothing was changed.")
	return {}


## Is this, instead of the id of a copy, only the size and time of a large file?
func _is_stamp(id: String) -> bool:
	return not id.is_empty() and not Snapshot.is_real(id)


func _stamp(path: String) -> String:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return ""
	var size := file.get_length()
	file.close()
	return Snapshot.stamp(path, size, FileAccess.get_modified_time(path))


## Closes the tabs of scenes that are about to be deleted. Their content was kept.
## closed: is filled with their paths.
func _close_scenes(items: Array, closed: Array) -> Dictionary:
	if not EditorInterface.has_method("close_scene"):
		return {}
	var front := get_edited_root().scene_file_path if get_edited_root() != null else ""
	for item: Dictionary in items:
		var path: String = item["path"]
		if not item["to"].is_empty() or not is_scene_resource_path(path) or _open_as(path).is_empty():
			continue
		if not await _bring_to_front(path) or _path_of(get_edited_root().scene_file_path) != path:
			return error_internal("The tab of %s could not be closed. No file was changed." % path)
		if _edits_meanwhile.has(path) or _unsaved_built_in_scripts().has(path):
			return error_conflict("%s was edited just now. No file was changed." % path, {"suggestion": "Look at the changes again."})
		EditorInterface.call("close_scene")
		closed.append(path)
		for i in 60:
			if _open_as(path).is_empty():
				break
			await get_tree().create_timer(0.05).timeout
		if not _open_as(path).is_empty():
			return error_internal("The tab of %s could not be closed. No file was changed." % path)
	if not front.is_empty() and is_scene_path_open(front):
		await _bring_to_front(front)
	return {}


func _bring_to_front(path: String) -> bool:
	for i in 60:
		var front := get_edited_root()
		if front != null and _path_of(front.scene_file_path) == path:
			return true
		if i == 0:
			EditorInterface.open_scene_from_path(path)
		await get_tree().create_timer(0.05).timeout
	return false


## The path under which this scene is open, or "". With other upper and lower
## case it can be the same file or, on Linux, somebody's other scene.
func _open_as(path: String) -> String:
	var open := get_open_scene_paths()
	if path in open:
		return path
	for other: String in open:
		if paths_match(other, path) and not Snapshot.is_there(other):
			return other
	return ""


## Writes everything or nothing: {} or an error. With "half" in it, not even the
## old state could be brought back (the files are named, the copies are there).
## again: it goes on with a restore that stopped, and keeps what that put aside.
func _write(items: Array, settings: Array, autoloads: Array, again: bool = false) -> Dictionary:
	# Where only the editor had changes, the file is right as it is.
	items = items.filter(func(item: Dictionary) -> bool: return item["from"] != item["to"])
	_clear_aside(again)
	DirAccess.make_dir_recursive_absolute(ASIDE)
	var problem := ""
	# First all new contents, next to each other: a full disk shows here.
	for i in items.size():
		var to: String = items[i]["to"]
		if to.is_empty():
			continue
		var bytes: Variant = store.files.get_bytes(to)
		var file := FileAccess.open(_aside(items[i]["path"], "new"), FileAccess.WRITE) if bytes is PackedByteArray else null
		if file != null:
			file.store_buffer(bytes)
			file.close()
		if FileAccess.get_sha256(_aside(items[i]["path"], "new")) != to:
			_clear_aside(again)
			return error_internal("%s cannot be written (is the disk full?). Nothing was changed." % items[i]["path"])
		Snapshot.give_permissions(_aside(items[i]["path"], "new"), items[i]["path"], items[i].get("x", false))
	_stage("new")
	# All old files go aside before the first new one comes: with another case of
	# the letters, two names can be one file.
	var moved: Array = []
	var placed: Array = []
	var new_folders := {}
	for i in items.size():
		var path: String = items[i]["path"]
		if items[i]["from"].is_empty():
			if FileAccess.file_exists(path) and not _is_other_case(path, items):
				problem = "%s is there suddenly" % path
				break
			continue
		if not FileStore.move(path, _aside(path, "old")):
			problem = "%s cannot be moved (is another program using it?)" % path
			break
		moved.append(i)
		if FileAccess.get_sha256(_aside(path, "old")) != items[i]["from"]:
			problem = "%s changed just now" % path
			break
		if moved.size() == 1:
			_stage("aside")
	_stage("all aside")
	if problem.is_empty():
		FileStore.write_text(PLACING, "")
		for i in items.size():
			var path: String = items[i]["path"]
			if items[i]["to"].is_empty():
				continue
			var folder := path.get_base_dir()
			while folder.length() > "res://".length() and not DirAccess.dir_exists_absolute(folder):
				new_folders[folder] = true
				folder = folder.get_base_dir()
			problem = _make_folder(path.get_base_dir())
			if problem.is_empty() and DirAccess.dir_exists_absolute(path) and not _remove_folder(path):
				problem = "The folder %s is in the way, and not empty" % path
			if not problem.is_empty():
				break
			var ok := FileStore.move(_aside(path, "new"), path, false)
			if ok:
				placed.append(i)
			if not ok or FileAccess.get_sha256(path) != items[i]["to"]:
				problem = "%s cannot be written" % path
				break
			if placed.size() == 1:
				_stage("first placed")
	_stage("files")
	if problem.is_empty() and not settings.is_empty():
		problem = _write_settings(settings, autoloads)
		_stage("settings")
	if problem.is_empty():
		return {}

	# Back to how it was.
	var lost: Array = []
	DirAccess.remove_absolute(PLACING)
	for i: int in placed:
		if FileAccess.get_sha256(items[i]["path"]) == items[i]["to"]:  # else somebody saved it since
			if DirAccess.remove_absolute(items[i]["path"]) != OK and items[i]["from"].is_empty():
				lost.append(items[i]["path"])
	# A folder may have taken the name of a file.
	var deepest := new_folders.keys()
	deepest.sort_custom(func(a: String, b: String) -> bool: return a.length() > b.length())
	for folder: String in deepest:
		if DirAccess.dir_exists_absolute(folder) and _is_empty(folder):
			DirAccess.remove_absolute(folder)
	for i: int in moved:
		_make_folder(items[i]["path"].get_base_dir())
		if not FileStore.move(_aside(items[i]["path"], "old"), items[i]["path"], false):
			lost.append(items[i]["path"])
	if lost.is_empty():
		_clear_aside(again)
		return error_internal("%s. Everything is as it was before." % problem)
	var answer := error_internal("%s. These files could not be made as they were, or were written by another program meanwhile: %s. Their old contents are in %s, and the MCP Pro panel (tab History) offers to go back." % [problem, ", ".join(PackedStringArray(lost)), ASIDE])
	answer["half"] = true
	return answer


## Makes a folder with exactly this name. "" or what went wrong. Where only the
## case of the letters is another one, an empty folder takes the new name.
func _make_folder(folder: String) -> String:
	for i in 30:
		var other := Snapshot.other_case(folder)
		if other.is_empty():
			break
		if not _is_empty(other[1]):
			return "The folder %s is called %s now, and there are other files in it" % [other[0], other[1].get_file()]
		var between: String = other[1] + ".renaming"
		if DirAccess.rename_absolute(other[1], between) != OK or DirAccess.rename_absolute(between, other[0]) != OK:
			return "The folder %s cannot be renamed to %s" % [other[1], other[0].get_file()]
	DirAccess.make_dir_recursive_absolute(folder)
	return ""


## {} when this file can be written or deleted. A folder with its name may be
## there by now, if everything in it goes away.
func _guard_place(item: Dictionary, items: Array) -> Dictionary:
	var path: String = item["path"]
	if item["to"].is_empty() or not DirAccess.dir_exists_absolute(path):
		return guard_writable(path)
	var go := {}
	for other: Dictionary in items:
		if other["to"].is_empty():
			go[other["path"]] = true
	var stays := _first_staying(path, go)
	if stays.is_empty():
		return {}
	return error_conflict("%s is a folder now, and %s in it would stay. Nothing was changed." % [path, stays], {"suggestion": "Choose the files in that folder, too, or move them."})


func _first_staying(folder: String, go: Dictionary) -> String:
	var dir := DirAccess.open(folder)
	if dir == null:
		return folder
	dir.include_hidden = true
	for name: String in dir.get_files():
		if not go.has(folder.path_join(name)):
			return folder.path_join(name)
	for name: String in dir.get_directories():
		var found := folder.path_join(name) if dir.is_link(name) else _first_staying(folder.path_join(name), go)
		if not found.is_empty():
			return found
	return ""


## Removes a folder in which are only empty folders.
func _remove_folder(folder: String) -> bool:
	if not _is_empty(folder):
		return false
	for name: String in DirAccess.get_directories_at(folder):
		if not _remove_folder(folder.path_join(name)):
			return false
	return DirAccess.remove_absolute(folder) == OK


func _is_empty(folder: String) -> bool:
	var dir := DirAccess.open(folder)
	if dir == null:
		return false
	dir.include_hidden = true
	return dir.get_files().is_empty() and Array(dir.get_directories()).all(func(name: String) -> bool: return _is_empty(folder.path_join(name)))


## True when the file that is there under this name goes away under another one.
func _is_other_case(path: String, items: Array) -> bool:
	return items.any(func(other: Dictionary) -> bool: return other["path"] != path and other["path"].to_lower() == path.to_lower() and not other["from"].is_empty())


## Takes over what another program wrote to project.godot. {} or why not: one
## setting may have a newer value there and another one in the editor.
func _prepare_settings() -> Dictionary:
	var last: Dictionary = Engine.get_meta(_PROJECT_FILE_META, {"md5": "", "values": {}})
	var there: Variant = _read_project_file()
	if not last["md5"].is_empty() and there is Dictionary and FileAccess.get_md5(PROJECT_FILE) != last["md5"]:
		for key: String in (last["values"] as Dictionary).merged(there):
			var known: Variant = last["values"].get(key)
			var disk: Variant = var_to_str(there[key]) if there.has(key) else null
			var editor: Variant = var_to_str(ProjectSettings.get_setting(key)) if ProjectSettings.has_setting(key) else null
			if known == null and ProjectSettings.property_can_revert(key) and editor == var_to_str(ProjectSettings.property_get_revert(key)):
				editor = null  # the default, which is not in the file
			if disk != known and editor != known and editor != disk:
				return error_conflict("The project setting %s was changed in Godot (not saved yet) and by another program. Nothing was changed." % key, {"suggestion": "The user has to decide which value is right: set it in the project settings of Godot and save, or restart Godot to take the file."})
	return prepare_project_settings_write()


## "" or what went wrong; then the settings are as before.
func _write_settings(settings: Array, autoloads: Array) -> String:
	# Once more: the person or another program may have changed it since the first look.
	var pending := _pending_settings()
	for setting: Dictionary in settings:
		if pending.has(setting["key"]):
			return "The project setting %s was changed in Godot just now and is not saved yet" % setting["key"]
	var refused := _prepare_settings()
	if not refused.is_empty():
		return str(refused["error"]["message"]).trim_suffix(".")
	var at_first: Variant = _read_settings()
	for setting: Dictionary in settings:
		if not at_first is Dictionary or at_first.get(setting["key"], "") != setting["from"]:
			return "The project setting %s changed just now" % setting["key"]
	var old := {}
	var order := {}
	for property: Dictionary in ProjectSettings.get_property_list():
		if property["name"].begins_with("autoload/"):
			order[property["name"]] = ProjectSettings.get_order(property["name"])
	for setting: Dictionary in settings:
		var key: String = setting["key"]
		old[key] = ProjectSettings.get_setting(key) if ProjectSettings.has_setting(key) else null
		_set_setting(key, setting["to"])
	_order_autoloads(autoloads, settings)
	var failed := save_project_settings_checked(old)
	if not failed.is_empty():
		_set_order(order)
		return str(failed["error"]["message"])
	var read: Variant = _read_settings()
	var now: Dictionary = read if read is Dictionary else {}
	for setting: Dictionary in settings:
		var to: String = setting["to"]
		# A value that equals Godot's default is not in the file.
		if now.get(setting["key"], "") != to and not (not now.has(setting["key"]) and ProjectSettings.has_setting(setting["key"]) and var_to_str(ProjectSettings.get_setting(setting["key"])) == to):
			for key: String in old:
				_set_setting(key, var_to_str(old[key]) if old[key] != null else "")
			_set_order(order)
			save_project_settings_checked({})
			return "The project setting %s could not be put back" % setting["key"]
	return ""


func _set_order(order: Dictionary) -> void:
	for key: String in order:
		if ProjectSettings.has_setting(key):
			ProjectSettings.set_order(key, order[key])


func _set_setting(key: String, text: String) -> void:
	if not text.is_empty():
		ProjectSettings.set_setting(key, str_to_var(text))
	elif ProjectSettings.property_can_revert(key):
		ProjectSettings.set_setting(key, ProjectSettings.property_get_revert(key))
	elif ProjectSettings.has_setting(key):
		ProjectSettings.set_setting(key, null)


## Godot starts autoloads in the order of the file. One that was taken out and
## comes back would be the last, and so is one that was taken out and added with
## another script.
## The others stay in the order that they have now.
func _order_autoloads(order: Array, settings: Array) -> void:
	var now_in_order := _autoload_order()
	var back: Array = []
	for setting: Dictionary in settings:
		var key: String = setting["key"]
		if not key in order or setting["to"].is_empty():
			continue
		var moved := func(other: String) -> bool: return other != key and other in now_in_order and (now_in_order.find(other) < now_in_order.find(key)) != (order.find(other) < order.find(key))
		if setting["from"].is_empty() or order.any(moved):
			back.append(key)
	if back.is_empty():
		return
	var place := func(key: String) -> int: return ProjectSettings.get_order(key)
	var now: Array = []
	for property: Dictionary in ProjectSettings.get_property_list():
		if property["name"].begins_with("autoload/") and not property["name"] in back:
			now.append(property["name"])
	now.sort_custom(func(a: String, b: String) -> bool: return place.call(a) < place.call(b))
	var places: Array = (now + back).map(place)
	if places.any(func(one: int) -> bool: return places.count(one) > 1):
		return
	for key: String in order.filter(func(one: String) -> bool: return one in back):
		var at := 0  # right after the last one that was before it
		for before: String in order.slice(0, order.find(key)):
			at = maxi(at, now.find(before) + 1)
		now.insert(at, key)
	places.sort()
	for i in now.size():
		ProjectSettings.set_order(now[i], places[i])


func _begin_placing() -> void:
	_placing = true
	while _looking and is_inside_tree():  # this one began before
		await get_tree().process_frame


## The files are in place: writes the log and removes what is not needed now.
## False when the log cannot be written: then nobody knows later what this did.
func _finish_write(journal: Dictionary) -> bool:
	var by: String = journal["by"]
	var known: bool = journal.has("discarded") or _log_discarded(journal)
	var paths: Array = journal["items"].map(func(item: Dictionary) -> String: return item["path"]) + ([PROJECT_FILE] if not journal["settings"].is_empty() else [])
	while _looking:  # the first look at the project may still be running
		await get_tree().process_frame
		if not is_inside_tree():
			return false
	# A setting that was only in the editor is saved along; it is not part of this.
	var who := func(change: Dictionary) -> String:
		return by if not change.has("setting") or journal["settings"].any(func(one: Dictionary) -> bool: return one["key"] == change["setting"]) else CheckpointStore.EDITOR
	# Another program may have written a file already: that is a step of its own.
	var goals := {}
	for item: Dictionary in journal["items"]:
		goals[item["path"]] = item["to"]
	var seen := index.look_at(paths, true)
	var changes: Array = seen["changes"]
	for try in 10:  # a virus scanner may hold what was just written
		if seen["failed"].is_empty() or not is_inside_tree():
			break
		await get_tree().create_timer(0.2).timeout
		seen = index.look_at(seen["failed"].map(func(one: Dictionary) -> String: return one["path"]), true)
		changes.append_array(seen["changes"])
	# What still cannot be read was written and checked a moment ago.
	for one: Dictionary in seen["failed"]:
		if goals.has(one["path"]) and index.id_at(one["path"]) != goals[one["path"]]:
			changes.append({"path": one["path"], "from": index.id_at(one["path"]), "to": goals[one["path"]], "time": int(Time.get_unix_time_from_system())})
			index.expect(one["path"], goals[one["path"]])
	var later: Array = []
	for change: Dictionary in changes:
		var goal: String = goals.get(change["path"], change["to"])
		if goal != change["to"]:
			later.append(change.merged({"from": goal}, true))
			change["to"] = goal
	known = _write_log(changes.filter(func(change: Dictionary) -> bool: return change["from"] != change["to"]), who, "checkpoint_restore", journal) and known
	_write_log(later, func(_change: Dictionary) -> String: return CheckpointStore.OUTSIDE, "")
	if not journal["settings"].is_empty() and (_read_settings() == null or seen["failed"].any(func(one: Dictionary) -> bool: return one["path"] == PROJECT_FILE)):
		# The same for the settings: they were written and checked a moment ago.
		var lines: Array = []
		for one: Dictionary in journal["settings"]:
			if _settings.get(one["key"], "") == one["to"]:
				continue
			lines.append({"p": PROJECT_FILE + "#" + one["key"], "f": one["from"], "o": one["to"], "w": by, "n": "checkpoint_restore", "r": journal["before"]})
			if one["to"].is_empty():
				_settings.erase(one["key"])
			else:
				_settings[one["key"]] = one["to"]
		known = (lines.is_empty() or store.append(lines)) and known
	_stage("log")
	_forget_journal()
	_clear_aside()
	store.held = {}
	for item: Dictionary in journal["items"]:
		if item["to"].is_empty():
			_remove_empty_folders(item["path"].get_base_dir(), journal["folders"])
	return known


## Says for which files only the unsaved edits go: the file stays the same.
func _log_discarded(journal: Dictionary) -> bool:
	journal["discarded"] = true
	var lines: Array = journal["items"].filter(func(item: Dictionary) -> bool: return item["from"] == item["to"]).map(func(item: Dictionary) -> Dictionary:
		return {"p": item["path"], "f": item["to"], "o": item["to"], "w": journal["by"], "n": "checkpoint_restore", "r": journal["before"]})
	return lines.is_empty() or store.append(lines)


func _forget_journal() -> void:
	for path: String in [JOURNAL, JOURNAL + ".new"]:
		if FileAccess.file_exists(path):
			DirAccess.remove_absolute(path)
	interrupted = {}


func _aside(path: String, which: String) -> String:
	return ASIDE.path_join("%s.%s" % [path.md5_text(), which])


## The file is not there, but the restore that stopped had not moved it, or had
## put it in its place already: then somebody deleted it since.
func _was_deleted(item: Dictionary) -> bool:
	if not item["from"].is_empty() and not FileAccess.file_exists(_aside(item["path"], "old")):
		return true
	return not item["to"].is_empty() and item["from"] != item["to"] and FileAccess.file_exists(PLACING) and not FileAccess.file_exists(_aside(item["path"], "new"))


## Everything in there has a copy in objects/ as well.
func _clear_aside(keep_old: bool = false) -> void:
	for name: String in DirAccess.get_files_at(ASIDE) if DirAccess.dir_exists_absolute(ASIDE) else PackedStringArray():
		if keep_old and name.ends_with(".old"):
			continue
		DirAccess.remove_absolute(ASIDE.path_join(name))


## Only folders that came after the checkpoint.
func _remove_empty_folders(folder: String, before: Dictionary) -> void:
	while folder.length() > "res://".length() and not before.has(folder):
		var dir := DirAccess.open(folder)
		if dir == null:
			return
		dir.include_hidden = true
		if not dir.get_files().is_empty() or not dir.get_directories().is_empty() or DirAccess.remove_absolute(folder) != OK:
			return
		folder = folder.get_base_dir()


# ── After the files ──────────────────────────────────────────────────────────

## Godot reads the files again, and so does every open tab of them.
func _refresh_editor(items: Array, settings: Array, texts: Dictionary) -> Dictionary:
	var out := {}
	var kept: Array = []
	var notes: Array = []
	await wait_until_files_settled()
	var fs := EditorInterface.get_resource_filesystem()
	for item: Dictionary in items:
		take_in_file(item["path"])
	if not fs.is_scanning():
		fs.scan()
	await wait_for_editor_idle(60.0)
	await get_tree().process_frame
	while _mending and is_inside_tree():
		await get_tree().process_frame
	if is_inside_tree():
		await _mend_classes()
	if not is_inside_tree():
		return out

	var scripts := {}
	var editor_now := _editor_state()
	for item: Dictionary in items:
		scripts[item["path"]] = item["to"]
		if not is_scene_resource_path(item["path"]) and _edited_meanwhile(item, texts, editor_now):
			kept.append(item["path"])
	for pair: Dictionary in get_open_script_editor_pairs():
		var path := _path_of(pair["path"])
		# Where "a.gd" and "A.gd" can be two files, this is another one.
		if not scripts.has(path) and not FileAccess.file_exists(path) and FileAccess.file_exists(PROJECT_FILE.to_upper().replace("RES://", "res://")):
			for other: String in scripts:  # deleted: only its name is left to tell
				if paths_match(other, path):
					path = other
		if not scripts.has(path) or path in kept:
			continue
		if scripts[path].is_empty():
			var editor := EditorInterface.get_script_editor()
			if editor.has_method("close_file"):
				editor.call("close_file", pair["path"])
			else:
				notes.append("%s was created after the checkpoint and is deleted now, but its tab is still open in the script editor: close it without saving." % path)
			continue
		var edit := (pair["editor"] as ScriptEditorBase).get_base_editor() as TextEdit
		var text: Variant = text_of_version(scripts[path])
		if edit == null or not text is String:
			notes.append("The script editor still shows the old text of %s: close its tab without saving." % path)
			continue
		text = (text as String).trim_prefix(char(0xFEFF)).replace("\r\n", "\n")
		if edit.text.replace("\r\n", "\n") != text:
			var line := edit.get_caret_line()
			edit.text = text
			edit.set_caret_line(mini(line, edit.get_line_count() - 1))
			edit.tag_saved_version()
		_failed_save_buffers.erase(path)
	var new_texts := {}
	for path: String in scripts:
		if path.get_extension().to_lower() == "gd" and not scripts[path].is_empty() and ResourceLoader.has_cached(path):
			var script := load(path) as GDScript
			if script != null:
				new_texts[script] = FileAccess.get_file_as_string(path)
	ScriptRefresh.read(new_texts, open_scene_roots(), true)
	for path: String in scripts:
		if (EditedResources.is_one(path) or path.get_extension().to_lower() in ["gdshader", "gdshaderinc"]) and not path in kept and not scripts[path].is_empty() and ResourceLoader.has_cached(path):
			# What uses the resource keeps it: it gets the old content in place.
			var cached := ResourceLoader.load(path)
			if cached is Shader or cached is ShaderInclude:
				cached.call("set_code", FileAccess.get_file_as_string(path))
			else:
				ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_REPLACE)
	# Else edit_resource would take this for the work of another program.
	for path: String in scripts:
		if EditedResources.is_one(path) and not path in kept and not scripts[path].is_empty() and FileAccess.get_sha256(path) == scripts[path]:
			ResourceCommands.note_written(path)
	reload_script_editor_buffers_safely()
	for tab: Dictionary in _shader_tabs():
		var path: String = tab["path"]
		var text: Variant = text_of_version(scripts[path]) if scripts.has(path) and not path in kept and not scripts[path].is_empty() else null
		if text is String:
			tab["edit"].text = (text as String).trim_prefix(char(0xFEFF)).replace("\r\n", "\n")
			tab["edit"].tag_saved_version()
		elif scripts.has(path) and scripts[path].is_empty():
			notes.append("%s was created after the checkpoint and is deleted now, but its tab is still open in the shader editor: close it without saving." % path)

	var front := get_edited_root().scene_file_path if get_edited_root() != null else ""
	var still_older := "The editor still shows %s as it was before. %s. Open any other scene, then call reload_scene_from_path with this one and discard_unsaved=true. Do not save it before that."
	for path: String in scripts:
		if is_scene_resource_path(path) and not scripts[path].is_empty() and is_scene_path_open(path):
			if _edits_meanwhile.has(path) or _unsaved_built_in_scripts().has(path):
				_edited_by_person[path] = true
				kept.append(path)
				continue
			var not_reloaded := await SceneTabs.reload(path, editor_plugin)
			if not not_reloaded.is_empty():
				notes.append(still_older % [path, not_reloaded])
				continue
			_edits_meanwhile.erase(path)
			_just_edited.erase(path)
			await get_tree().process_frame
			await get_tree().process_frame
			_edited_by_person.erase(path)
			_edited_by_tool.erase(path)
			_failed_scene_saves.erase(path)
	# An open scene that uses one of these still has it as it was, and its next save
	# would write the difference into its own file.
	for path in _open_scenes_using(scripts.keys().filter(func(one: String) -> bool: return is_scene_resource_path(one))):
		if scripts.has(path):
			continue
		if unsaved_scenes().has(path) or _edits_meanwhile.has(path):
			notes.append("%s is open with unsaved changes and still shows the scenes that it uses as they were before. Saving it now would write that into it: look at its instances first, or call reload_scene_from_path with discard_unsaved=true and make its changes again." % path)
			continue
		var why := await SceneTabs.reload(path, editor_plugin)
		if not why.is_empty():
			notes.append(still_older % [path, why])
			continue
		await get_tree().process_frame
		await get_tree().process_frame
	# Before Godot 4.7, reloading brings the tab to the front.
	if not front.is_empty() and is_scene_path_open(front):
		await _bring_to_front(front)
	_hook_scenes()
	var other_layout := settings.any(func(setting: Dictionary) -> bool: return setting["key"] == LAYOUT_SETTING)
	if other_layout:
		_layout = file_of_setting(LAYOUT_SETTING, DEFAULT_LAYOUT)
		if _layout.is_empty():
			_layout = DEFAULT_LAYOUT
	var buses: AudioBusLayout = null
	var no_file := false
	if (other_layout or scripts.has(_layout)) and FileAccess.file_exists(_layout):
		buses = ResourceLoader.load(_layout, "", ResourceLoader.CACHE_MODE_IGNORE) as AudioBusLayout
	elif other_layout or (scripts.has(_layout) and scripts[_layout].is_empty()):
		buses = AudioBusLayout.new()  # only Master, as without a file
		no_file = true
	if buses != null:
		if _buses != null and not _buses_now() in [_buses, EditedResources.content(buses)]:
			kept.append(_layout)  # somebody is working in the Audio panel
		else:
			AudioServer.set_bus_layout(buses)
			# Godot does not tell the Audio panel, which would go on showing the old ones.
			AudioServer.bus_layout_changed.emit()
	if no_file:
		if file_of_setting(LAYOUT_SETTING, DEFAULT_LAYOUT).is_empty() and not _settings.has(LAYOUT_SETTING):
			ProjectSettings.set_setting(LAYOUT_SETTING, DEFAULT_LAYOUT)
	_sync_input_map(settings)
	if not settings.is_empty() and settings.any(func(s: Dictionary) -> bool: return s["key"].begins_with("editor_plugins/")):
		notes.append("The list of enabled plugins was put back; Godot uses it after a restart.")

	# Say only what is true now: look at the files once more.
	var different: Array = []
	var there := Snapshot.are_there(scripts.keys())
	for path: String in scripts:
		var now := FileAccess.get_sha256(path) if there.has(path) else ""
		if now != scripts[path] and not path.get_extension() in ["import", "uid"]:
			different.append(path)
	if not different.is_empty():
		out["changed_again"] = different
		notes.append("The files in changed_again were put back, but something wrote them again at once: look at them.")
	if not kept.is_empty():
		out["still_open"] = kept
		notes.append("The user went on editing the files in still_open while files were put back. The files on the disk were put back, the tabs in the editor keep the new edits: saving such a tab overwrites the file.")
	if not notes.is_empty():
		out["notes"] = notes
	return out


## Open scenes that use one of these files, also through another scene.
func _open_scenes_using(files: Array) -> Array[String]:
	var out: Array[String] = []
	if files.is_empty():
		return out
	for open_path in get_open_scene_paths():
		var seen := {open_path: true}
		var todo: Array = [open_path]
		while not todo.is_empty():
			var one: String = todo.pop_back()
			for dependency in ResourceLoader.get_dependencies(one):
				var path: String = dependency.get_slice("::", 2) if dependency.contains("::") else dependency
				var id := ResourceUID.text_to_id(dependency.get_slice("::", 0)) if dependency.begins_with("uid://") else ResourceUID.INVALID_ID
				if id != ResourceUID.INVALID_ID and ResourceUID.has_id(id):
					path = ResourceUID.get_id_path(id)
				path = _path_of(path)
				if path in files:
					out.append(_path_of(open_path))
					todo.clear()
					break
				if is_scene_resource_path(path) and not seen.has(path):
					seen[path] = true
					todo.append(path)
	return out


## set_input_action also changes the actions of the running editor.
func _sync_input_map(settings: Array) -> void:
	for setting: Dictionary in settings:
		var action: String = setting["key"].trim_prefix("input/")
		if not setting["key"].begins_with("input/"):
			continue
		var value: Variant = ProjectSettings.get_setting(setting["key"], null)
		if not value is Dictionary:
			if InputMap.has_action(action):
				InputMap.erase_action(action)
			continue
		if not InputMap.has_action(action):
			InputMap.add_action(action)
		InputMap.action_set_deadzone(action, float(value.get("deadzone", 0.5)))
		InputMap.action_erase_events(action)
		for event: Variant in value.get("events", []):
			if event is InputEvent:
				InputMap.action_add_event(action, event)


## Buffers with unsaved edits keep them (Godot 4.7+; older ones cannot reload).
func reload_script_editor_buffers_safely() -> void:
	if get_protected_unsaved_buffers().is_empty():
		reload_script_editor_buffers()


## Files that use what these rows put back, and are not put back with them.
## null when there are too many to look at.
func files_using(rows: Array) -> Variant:
	var items: Array = []
	for row: Dictionary in rows:
		if row["setting"].is_empty():
			items.append_array(row["parts"])
	var using: Variant = await _in_background(_depending_on.bind(items, _names_of(items), _classes_of(items), index.files.duplicate())) if not items.is_empty() else []
	_stage("searched")
	return _with_settings(using, items, rows.map(func(row: Dictionary) -> String: return row["setting"]).filter(func(key: String) -> bool: return not key.is_empty())) if using is Array else null


## project.godot does not stay as it is when some of its settings are put back.
## Then the others are named that need a file, or a uid, that goes away. What the
## editor has not saved yet is written along, so that counts as well.
func _with_settings(using: Array, items: Array, restored: Array) -> Array:
	if restored.is_empty():
		return using
	var gone: Array = []
	var uids: Array = []
	for item: Dictionary in items:
		var now: String = item.get("from", item.get("now", ""))
		var then: String = item.get("to", item.get("base", ""))
		if then.is_empty():
			gone.append(item)
		elif now != then and item["path"].get_extension().to_lower() in ["uid", "import", "tscn", "tres"]:
			var uid := _uid_in(item["path"], now)
			if uid != _uid_in(item["path"], then):
				uids.append(uid)
	var names := _names_of(gone)
	for uid: String in uids:
		if uid.begins_with("uid://"):
			names.append_array(["\"%s\"" % uid, "\"*%s\"" % uid])
	# Where the file and the editor differ, either of them may be the newer one.
	var values := _settings.duplicate()
	for key: String in _pending_settings():
		if ProjectSettings.has_setting(key):
			values[key] = str(values.get(key, "")) + "\n" + var_to_str(ProjectSettings.get_setting(key))
	var out := using.filter(func(path: String) -> bool: return path != PROJECT_FILE)
	for key: String in values:
		if not key in restored and names.any(func(name: String) -> bool: return str(values[key]).contains(name)):
			out.append(PROJECT_FILE + "#" + key)
	return out


## The uid that a version of a scene, a resource, a .uid or an .import file has.
func _uid_in(path: String, id: String) -> String:
	var bytes: Variant = store.files.get_bytes(id) if Snapshot.is_real(id) else null
	if not bytes is PackedByteArray:
		return ""
	match path.get_extension().to_lower():
		"uid":
			return (bytes as PackedByteArray).get_string_from_utf8().strip_edges()
		"import":
			var config := ConfigFile.new()
			return str(config.get_value("remap", "uid", "")) if config.parse((bytes as PackedByteArray).get_string_from_utf8()) == OK else ""
	return _header_uid(bytes)


func _and_more(paths: Array) -> String:
	return " These are the first %d of %d." % [MAX_NAMED, paths.size()] if paths.size() > MAX_NAMED else ""


## How other files may name them.
func _names_of(items: Array) -> Array:
	var names: Array = []
	var chosen := {}
	for item: Dictionary in items:
		chosen[item["path"]] = true
	for item: Dictionary in items:
		var path: String = item["path"]
		var ways := [path, "*" + path]
		if path.get_extension() in ["uid", "import"]:
			path = path.get_basename()
			if chosen.has(path):
				continue
			ways = []  # the file stays, and so does its name, but perhaps not its uid
		var uid := ResourceLoader.get_resource_uid(path) if FileAccess.file_exists(path) else ResourceUID.INVALID_ID
		if uid != ResourceUID.INVALID_ID:
			ways.append_array([ResourceUID.id_to_text(uid), "*" + ResourceUID.id_to_text(uid)])
		for way: String in ways:
			names.append("\"%s\"" % way)
			names.append("'%s'" % way)
	return names


## The class names that go away with the versions that these files have now.
func _classes_of(items: Array) -> Array:
	var out: Array = []
	var pattern := RegEx.create_from_string("(?m)^[ \\t]*class_name[ \\t]+(\\w+)")
	for item: Dictionary in items:
		if item["path"].get_extension().to_lower() != "gd":
			continue
		var now: Variant = text_of_version(item.get("from", item.get("now", "")))
		var then: Variant = text_of_version(item.get("to", item.get("base", "")))
		var found := pattern.search(now) if now is String else null
		if found == null:
			continue
		var kept := pattern.search(then) if then is String else null
		if kept == null or kept.get_string(1) != found.get_string(1):
			out.append(found.get_string(1))
	return out


## Files that name one of these files, and are not among them. null when there are
## too many to look at.
func _depending_on(items: Array, names: Array, classes: Array, files: Dictionary) -> Variant:
	var of_class := RegEx.create_from_string("\\b(%s)\\b" % "|".join(PackedStringArray(classes))) if not classes.is_empty() else null
	var own: Array = items.map(func(item: Dictionary) -> String: return item["path"])
	var out: Array = []
	if names.size() > MAX_NAMES or files.size() > MAX_SEARCHED:
		return null
	for path: String in files:
		if path in own:
			continue
		if path.get_extension().to_lower() in ["scn", "res", "material", "theme", "anim", "mesh", "meshlib", "multimesh"]:
			# Binary: "uid::type::path", or the path alone.
			for dependency in ResourceLoader.get_dependencies(path):
				if Array(dependency.split("::")).any(func(part: String) -> bool: return not part.is_empty() and names.has("\"%s\"" % part)):
					out.append(path)
					break
			continue
		if not path.get_extension().to_lower() in ["tscn", "tres", "gd", "cs", "gdshader", "godot"]:
			continue
		if _mentions(path, names, of_class if path.get_extension().to_lower() == "gd" else null):
			out.append(path)
	return out


## Is one of these names in the file? A large one is read piece by piece.
static func _mentions(path: String, names: Array, of_class: RegEx) -> bool:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return false
	var rest := PackedByteArray()
	while true:
		var piece := rest + file.get_buffer(MAX_DIFF_BYTES)
		var ended := file.get_position() >= file.get_length()
		# Up to the end of a line. A line that is longer than that has no names in
		# it, only data, so it may be cut where a character ends.
		var end := piece.size() if ended else piece.rfind(10) + 1
		if end == 0:
			end = piece.rfind(44) + 1  # a comma
		if end == 0:
			end = piece.size()
		var text := piece.slice(0, end).get_string_from_utf8()
		if names.any(func(name: String) -> bool: return text.contains(name)) or (of_class != null and of_class.search(text) != null):
			return true
		if ended:
			return false
		rest = piece.slice(end)
	return false


## Which of these load now: {path: bool}
func _loading(paths: Array) -> Dictionary:
	var out := {}
	for path: String in _that_load(paths).slice(0, MAX_LOADED):
		var broken := _references_of(path).any(func(ref: Dictionary) -> bool: return ref["kind"] != "string" and _status(ref) == "missing")  # a plain text may name a file that can be missing
		var resource := ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE) if not broken else null
		if resource is GDScript:
			out[path] = (resource as GDScript).reload(true) == OK
		else:
			out[path] = resource != null and (not resource is PackedScene or (resource as PackedScene).can_instantiate())
	return out


func _that_load(paths: Array) -> Array:
	return paths.filter(func(path: String) -> bool: return path.get_extension().to_lower() in ["gd", "tscn", "scn", "tres", "res", "gdshader"] and FileAccess.file_exists(path))


## watched: everything that should still load. before: what did, of these.
## left_out: how many were not looked at before.
func _compare_loading(watched: Array, before: Dictionary, left_out: int, out: Dictionary) -> void:
	var now := _loading(watched)
	out["checked"] = now.size()
	var skipped := left_out + _that_load(watched).size() - now.size()
	if skipped > 0:
		out["not_checked"] = skipped
		out["not_checked_note"] = "Only %d of the scripts, scenes and resources were loaded to see whether they work. Look at get_editor_errors for the others." % now.size()
	var broken: Array = now.keys().filter(func(path: String) -> bool: return not now[path] and before.get(path, true))
	if not broken.is_empty():
		out["broken_now"] = broken
		out["broken_note"] = "These loaded before and do not load now. Look at get_editor_errors, or take this back with undo_id."
	var still: Array = now.keys().filter(func(path: String) -> bool: return not now[path] and not before.get(path, true))
	if not still.is_empty():
		out["broken_as_before"] = still


# ── A restore that was interrupted ───────────────────────────────────────────

## go_on: write the rest. Otherwise everything goes back to how it was before the
## restore. A file that is neither the old nor the new one was changed since and
## stays as it is. {result: {done, left_alone}} or {error}
func finish_interrupted(go_on: bool) -> Dictionary:
	if interrupted.is_empty() or restoring or not _busy().is_empty():
		return error_conflict("There is nothing to finish, or a tool is still running.")
	if EditorInterface.is_playing_scene():
		return error_conflict("The game is running. Nothing was changed.", {"suggestion": "Stop it first."})
	var locked := store.take_lock()
	if not locked.is_empty():
		return error_conflict(locked)
	_check_journal()
	if interrupted.is_empty():
		store.drop_lock()
		return error_conflict("It was decided in another editor of this project already.")
	restoring = true
	_edits_meanwhile = {}
	_as_written = {}
	var out := await _finish_interrupted(go_on)
	_placing = false
	restoring = false
	_take_over_edits()
	store.drop_lock()
	changed.emit()
	return out


func _finish_interrupted(go_on: bool) -> Dictionary:
	var idle := await wait_for_editor_idle(15.0, 0.1)
	if not idle["idle"]:
		return error_conflict("Godot is importing or exporting. Nothing was changed.", {"suggestion": "Try again when it has finished."})
	var items: Array = []
	var left: Array = []
	for item: Variant in interrupted.get("items", []):
		if not item is Dictionary or not str(item.get("path", "")).begins_with("res://"):
			continue
		var path: String = item["path"]
		var now := FileAccess.get_sha256(path) if Snapshot.is_there(path) else ""
		var goal: String = item["to"] if go_on else item["from"]
		if now == goal:
			continue
		index.look_at_folders_of(path)
		if not index.covers(path):
			if now.is_empty() and not goal.is_empty() and not _was_deleted(item):  # it is aside, and would be gone for good
				return error_conflict("%s is missing, and its folder is left out of the checkpoints now. Nothing was changed." % path, {"suggestion": "Take the .gdignore (or the link) there away, then choose again. Afterwards you can put it back."})
			left.append(path)
			continue
		# "" also while the file is aside.
		if not now in [item["from"], item["to"], ""] or (now.is_empty() and _was_deleted(item)):
			left.append(path)
		elif not goal.is_empty() and store.files.get_bytes(goal) == null:
			return error_internal("The copy of %s is missing or damaged. Nothing was changed." % path)
		else:
			items.append({"path": path, "from": now, "to": goal, "x": item.get("x" if go_on else "x_was", false)})
	var settings: Array = []
	if not interrupted.get("settings", []).is_empty():
		var refused := _prepare_settings()
		if not refused.is_empty():
			return refused
		var read: Variant = _read_settings()
		if read == null:
			return error_conflict("project.godot cannot be read. Nothing was changed.", {"suggestion": "Look for merge marks or an unfinished edit in it."})
		var there: Dictionary = read
		for setting: Dictionary in interrupted["settings"]:
			var now: String = there.get(setting["key"], "")
			var goal: String = setting["to"] if go_on else setting["from"]
			if now == goal:
				continue
			if now in [setting["from"], setting["to"]]:
				settings.append({"key": setting["key"], "from": now, "to": goal})
			else:
				left.append("project.godot: " + setting["key"])
	for item: Dictionary in items:
		var locked := _guard_place(item, items)
		if not locked.is_empty():
			return locked
	await _wait_for_buses(items, settings)
	if not is_inside_tree():
		return error_internal("The plugin was stopped")
	# The project was open meanwhile: what is only in the editor has no copy.
	var texts := _editor_texts()
	var scenes := unsaved_scenes()
	var names: Array = unsaved_texts()[1]
	for item: Dictionary in items:
		var path: String = item["path"]
		var of_restore: Array = interrupted["items"].filter(func(one: Dictionary) -> bool: return one["path"] == path)
		var known := not texts.has(path) or (path.get_extension().to_lower() in ["gdshader", "gdshaderinc"] and not _is_marked_unsaved(path)) or [item["from"], item["to"]].any(func(id: String) -> bool: return not id.is_empty() and _plain(str(text_of_version(id))) == _plain(texts[path])) \
				or of_restore.any(func(one: Dictionary) -> bool: return _plain(str(text_of_version(one["from"]))) == _plain(texts[path]))
		if scenes.has(path) or _is_named(path, names) or not known or _unsaved_built_in_scripts().has(path) or _resources.is_unsaved(path):
			return error_conflict("%s has unsaved changes in the editor. Nothing was changed." % path, {"suggestion": "Save it, to keep your version. Or close its tab without saving (a resource in the Inspector: start Godot again without saving). Then choose again."})
	var pending := _pending_settings()
	for setting: Dictionary in settings:
		if pending.has(setting["key"]):
			return error_conflict("The project setting %s was changed in Godot and is not saved yet. Nothing was changed." % setting["key"], {"suggestion": "Close the project settings, wait some seconds, then choose again."})
	_note_contents(items)
	# A tab of a scene that goes away would write it again.
	for item: Dictionary in items:
		if item["to"].is_empty() and is_scene_resource_path(item["path"]) and not _open_as(item["path"]).is_empty() and not EditorInterface.has_method("close_scene"):
			return error_conflict("%s is open in the editor. Nothing was changed." % item["path"], {"suggestion": "Close its tab, then choose again."})
	var closed: Array = []
	await _begin_placing()
	var not_closed := await _close_scenes(items, closed)
	if not_closed.is_empty():
		not_closed = _check_edits(items, texts)
	if not not_closed.is_empty():
		for path: String in closed:
			EditorInterface.open_scene_from_path(path)
		return not_closed
	# An old file that stays aside says: this one was moved, nobody deleted it.
	for item: Variant in interrupted.get("items", []):
		if item is Dictionary and (FileAccess.file_exists(str(item["path"])) or item["path"] in left):
			DirAccess.remove_absolute(_aside(item["path"], "old"))
	var autoloads: Array = interrupted.get("autoloads", []) if go_on else store.detail(interrupted.get("before", "")).get("autoloads", [])
	var problem := _write(items, settings, autoloads, true)
	if not problem.is_empty():
		return problem
	var journal := interrupted.duplicate()
	journal.erase("discarded")
	var interrupted_settings: Array = interrupted.get("settings", [])
	journal["of_restore"] = interrupted.get("items", [])
	journal["items"] = items
	journal["settings"] = settings
	journal["folders"] = interrupted.get("folders", {})
	journal["by"] = CheckpointStore.EDITOR  # whoever began it: how it ends is the person's choice
	var recorded := await _finish_write(journal)
	_placing = false
	if not is_inside_tree():
		return error_internal("The plugin was stopped")
	# What was only in the editor when Godot stopped: the copy from before the
	# restore has it. Such a line makes the panel show it.
	var typed: Dictionary = store.detail(journal.get("before", "")).get("editor", {})
	for item: Variant in journal["of_restore"]:
		var path: String = item["path"] if item is Dictionary else ""
		if not path in left and index.id_at(path) == item["to" if go_on else "from"] and not items.any(func(one: Dictionary) -> bool: return one["path"] == path):
			_note_edit(path, CheckpointStore.EDITOR)  # it was not written again, but is chosen as well
		if typed.has(path) and typed[path] != index.id_at(path):
			store.append([{"p": path, "f": index.id_at(path), "o": index.id_at(path), "w": journal["by"], "n": "checkpoint_restore", "r": journal["before"]}])
	for one: Dictionary in interrupted_settings:
		var goal: String = one["to" if go_on else "from"]
		if not settings.any(func(other: Dictionary) -> bool: return other["key"] == one["key"]) and _settings.get(one["key"], "") == goal:
			_note_edit(PROJECT_FILE + "#" + one["key"], CheckpointStore.EDITOR, goal)
	var result := await _refresh_editor(items, settings, texts)
	result["done"] = items.map(func(item: Dictionary) -> String: return item["path"])
	result["left_alone"] = left
	if not recorded:
		result["warning"] = NOT_RECORDED % store.infos.get(journal.get("before", ""), {}).get("name", "Before undoing")
	return success(result)


# ── Tools ────────────────────────────────────────────────────────────────────

func _checkpoint_create(params: Dictionary) -> Dictionary:
	if restoring or _beginning:
		return error_conflict("Files are being put back or copied right now. Try again in a few seconds.")
	if not interrupted.is_empty():
		return _refusal_interrupted()
	if without:
		return error_conflict("The user chose to go on without copies, so there is no checkpoint now.", {"suggestion": "They can switch it back on in the MCP Pro panel, tab History."})
	_beginning = true  # a tool that comes meanwhile is work after this checkpoint
	var waiting := await _wait_for_copies()
	_beginning = false
	if not waiting.is_empty():
		return waiting
	var made := await begin_alone(optional_string(params, "name", "").strip_edges().left(200), "ai")
	if made.has("error"):
		return made
	var info: Dictionary = store.infos[made["id"]]
	var out := {"id": made["id"], "name": info["name"], "files": int(info["files"]), "bytes": int(info["bytes"])}
	if info["not_kept"] > 0:
		out["not_copied"] = int(info["not_kept"])
		out["not_copied_files"] = info["not_kept_files"]
		out["not_copied_note"] = "Changes to these files are noticed, but they cannot be put back."
	if not info["unsaved"].is_empty():
		out["unsaved_kept"] = info["unsaved"]
	if not info["unsaved_not_kept"].is_empty():
		out["unsaved_not_kept"] = info["unsaved_not_kept"]
	return success(out)


func _checkpoint_list(_params: Dictionary) -> Dictionary:
	await _open_store_if_any()
	var out: Array = []
	for id: String in store.ids():
		var info: Dictionary = store.infos[id]
		out.append({"id": id, "name": info["name"], "by": {"auto": "started by itself", "ai": "checkpoint_create", "person": "the user", "restore": "before files were put back"}.get(info.get("by"), ""),
			"created": Time.get_datetime_string_from_unix_time(int(info["created"]) + Time.get_time_zone_from_system()["bias"] * 60, true), "open": id == current, "files": int(info.get("files", 0)), "not_copied": int(info.get("not_kept", 0))})
	var answer := {"checkpoints": out, "automatic": auto, "bytes_used": store.files.used}
	if without:
		answer["note"] = "The user chose to go on without copies, so changes are not recorded now."
	if not blocked.is_empty():
		answer["blocked"] = blocked
	if not interrupted.is_empty():
		answer["interrupted"] = "Godot stopped while files were being put back. Only the user can finish it or go back: MCP Pro panel, tab History."
	return success(answer)


## The checkpoint that is meant: the given one, the open one, or the newest that
## was not made by a restore.
func _meant(params: Dictionary) -> String:
	var id := optional_string(params, "id", "")
	if not id.is_empty():
		return id
	if not current.is_empty():
		return current
	for one: String in store.ids():
		if store.infos[one].get("by") != "restore":
			return one
	return ""


## A checkpoint can begin by itself while a named one is open. Without an id the tools
## are about the new one then, and what was done before it seems to be gone: names the
## last one of this session that somebody asked for.
func _tell_about_earlier(params: Dictionary, id: String, out: Dictionary) -> void:
	if params.has("id") or store.infos[id].get("by") != "auto":
		return
	for one: String in store.ids().slice(store.ids().find(id) + 1):
		var info: Dictionary = store.infos[one]
		if int(info.get("pid", 0)) != OS.get_process_id():
			return
		if info.get("by") in ["ai", "person"]:
			out["earlier_checkpoint"] = {"id": one, "name": info["name"]}
			out["earlier_note"] = "This is about a checkpoint that began by itself after earlier_checkpoint. What tools changed between the two is not part of it: pass the id of earlier_checkpoint to go back to there."
			return


const MAX_COMPARED_SCENE := 1024 * 1024
const ASSEMBLY_NAME := "dotnet/project/assembly_name"
const MAX_NAMED := 50  # files in an answer
const MAX_NAMES := 1600  # 8 for a file
const MAX_SEARCHED := 20000
const NOT_SEARCHED := "There are too many files to look for others that use these. Such files would stay as they are, so check them: find_broken_references lists what is missing afterwards."
const NOT_RECORDED := "The log of the checkpoints cannot be written, so a tool cannot take this back. The state from before is in the checkpoint \"%s\": the user can choose it in the MCP Pro panel, tab History, and go back."
const WHO_TEXT := {"tool": "tool", "editor": "the user, in Godot", "outside": "outside Godot", "both": "tool and somebody else, or not clear"}
const ORIGIN_TEXT := {"again": "tool, after the user had undone an earlier change", "tool": "tool, put back by the user", "both": "tool and somebody else, put back by the user", "undo": "the user, with an undo in the panel", "other": "not a tool, put back by the user", "mixed": "tool and somebody else, after the user had undone an earlier change", "changed": "not a tool, after the user had undone an earlier change"}


func _described(row: Dictionary) -> Dictionary:
	var out := {"path": row["path"], "change": row["change"], "who": ORIGIN_TEXT.get(row.get("origin", ""), WHO_TEXT[row["who"]])}
	if not row["to"].is_empty():
		out["renamed_to"] = row["to"]
	if not row["tools"].is_empty():
		out["tools"] = row["tools"]
	if row["unsaved"] == "person":
		out["unsaved"] = "has unsaved changes in the editor"
	elif row["unsaved"] == "tool":
		out["unsaved"] = "has changes of a tool that are not saved yet"
	if not row["allowed"]:
		out["cannot_restore"] = row["why_not"] if not row["can"] else ({"": "", "again": "The user undid a change here before. ", "mixed": "The user undid a change here before. ", "changed": "The user undid a change here before. "}.get(row.get("origin", ""), "The user put this version back. ")) + "Only the user can put this back (MCP Pro panel, tab History)."
	return out


func _checkpoint_diff(params: Dictionary) -> Dictionary:
	await _open_store_if_any()
	var id := _meant(params)
	if id.is_empty():
		return error_not_found("A checkpoint", "None was made yet. One starts by itself before the first change by a tool.")
	var found := await changes_since(id)
	if found.has("error"):
		return found
	var only := optional_string(params, "path", "")
	var max_lines := clampi(optional_int(params, "max_lines", 200), 1, 5000)
	var rows: Array = found["rows"]
	if not only.is_empty():
		only = only if only.contains("#") else normalize_project_path(only)
		rows = rows.filter(func(row: Dictionary) -> bool: return [row["path"], row["to"]].any(func(path: String) -> bool: return path == only or path.begins_with(only.trim_suffix("/") + "/") or path.begins_with(only + "#")))
	var left := max_lines
	var files: Array = []
	for row: Dictionary in rows:
		var one := _described(row)
		if left > 0:
			var shown := difference(row, left, store.detail(id).get("editor", {}) if not row.has("only_saved") else {})
			one["added"] = shown["added"]
			one["removed"] = shown["removed"]
			one["diff"] = shown["text"]
			left -= (shown["text"] as String).count("\n") + 1
			if shown["cut"]:
				one["diff_cut"] = true
		else:
			one["diff_cut"] = true
		files.append(one)
	var out := {"id": id, "name": store.infos[id]["name"], "changed": rows.size(), "files": files.slice(0, 300)}
	if files.size() > 300:
		out["files_cut"] = "The first 300 of %d. Pass path (a folder) for the others." % files.size()
	if files.any(func(one: Dictionary) -> bool: return one.has("diff_cut")):
		out["cut_note"] = "Where diff_cut is true the difference is longer than shown. Pass path, or a higher max_lines."
	if found["git_changed"]:
		out["git"] = "The Git commit or branch is another one than at the checkpoint: many files may have changed by that."
	_tell_about_earlier(params, id, out)
	_add_not_read(out, found)
	return success(out)


func _add_not_read(out: Dictionary, found: Dictionary) -> void:
	if found.has("incomplete"):
		out["not_read"] = found["incomplete"]
		out["not_read_note"] = "These files could not be read or copied just now, so changes in them may be missing here. Tell the user."


func _checkpoint_restore(params: Dictionary) -> Dictionary:
	# Never do more than was asked for: a name that is not understood was to say less.
	var unknown_names: Array = params.keys().filter(func(key: Variant) -> bool: return not key in ["id", "paths", "apply"])
	if not unknown_names.is_empty():
		return error_invalid_params("checkpoint_restore has no parameter %s. Nothing was changed. Its parameters: id, paths, apply." % ", ".join(PackedStringArray(unknown_names.map(func(key: Variant) -> String: return str(key)))))
	# Never take an empty or wrong id for "the newest one".
	if params.has("id") and (not params["id"] is String or params["id"].strip_edges().is_empty()):
		return error_invalid_params("id has to be the text that checkpoint_list shows. Nothing was changed. Leave it out for the current checkpoint.")
	if params.has("apply") and not params["apply"] is bool:
		return error_invalid_params("apply has to be true or false. Nothing was changed.")
	await _open_store_if_any()
	var id := _meant(params)
	if id.is_empty():
		return error_not_found("A checkpoint", "None was made yet, so there is nothing to put back.")
	if optional_bool(params, "apply", false) and not _busy().is_empty():
		return _refusal_busy()
	var found := await changes_since(id)
	if found.has("error"):
		return found
	var rows: Array = found["rows"]
	if store.infos[id].get("by") == "restore":
		# To take a restore back: not what tools did afterwards.
		rows = only_from_restore(rows, id)
	if params.has("paths"):
		# Never take a filter that is not understood for no filter.
		if not params["paths"] is Array or params["paths"].any(func(path: Variant) -> bool: return not path is String or path.strip_edges().is_empty()):
			return error_invalid_params("paths has to be a list of paths, as checkpoint_diff shows them. Nothing was changed.")
		var wanted: Array = params["paths"].map(func(path: Variant) -> String: return str(path) if str(path).contains("#") else normalize_project_path(str(path)))
		if PROJECT_FILE in wanted:  # it is listed as its settings
			wanted.append_array(rows.filter(func(row: Dictionary) -> bool: return not row["setting"].is_empty()).map(func(row: Dictionary) -> String: return row["path"]))
			if wanted.size() > params["paths"].size():
				wanted.erase(PROJECT_FILE)
		var unknown: Array = wanted.filter(func(path: String) -> bool: return not rows.any(func(row: Dictionary) -> bool: return path in [row["path"], row["to"]]))
		if not unknown.is_empty():
			return error_not_found("A change since the checkpoint in %s" % ", ".join(PackedStringArray(unknown)), "Nothing was changed. checkpoint_diff lists the changes.")
		rows = rows.filter(func(row: Dictionary) -> bool: return row["path"] in wanted or row["to"] in wanted)
	var will: Array = rows.filter(func(row: Dictionary) -> bool: return row["allowed"])
	var not_mine: Array = rows.filter(func(row: Dictionary) -> bool: return not row["allowed"]).map(_described)
	var out := {"id": id, "applied": false}
	if not optional_bool(params, "apply", false) or will.is_empty():
		out["will_restore"] = will.map(_described)
		out["left_alone"] = not_mine
		out["next"] = "Nothing has been changed. Call again with apply: true to put back the files in will_restore." if not will.is_empty() else "There is nothing that a tool may put back."
		if not not_mine.is_empty():
			out["next"] += " The ones in left_alone were (also) changed by somebody else, or cannot be put back: the user decides about them in the MCP Pro panel, tab History."
		var using: Variant = await files_using(will)
		if using == null:
			out["also_look_at_note"] = NOT_SEARCHED
		elif not using.is_empty():
			out["also_look_at"] = using.slice(0, MAX_NAMED)
			out["also_look_at_note"] = "These files use files in will_restore, and would stay as they are." + _and_more(using)
		_tell_about_earlier(params, id, out)
		_add_not_read(out, found)
		return success(out)
	var choices := {}
	for row: Dictionary in will:
		choices[row["path"]] = {"do": "restore", "seen": signature(row)}
	var done := await restore(id, choices, false)
	if done.has("result"):
		done["result"]["id"] = id
		done["result"]["left_alone"] = not_mine
		_tell_about_earlier(params, id, done["result"])
		_add_not_read(done["result"], found)
		if done["result"].has("undo_id"):
			done["result"]["next"] = "To take this back: checkpoint_restore with id: \"%s\" and apply: true." % done["result"]["undo_id"]
	return done
