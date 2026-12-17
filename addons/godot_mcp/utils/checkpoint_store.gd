@tool
extends RefCounted

## Checkpoints on the disk (res://.godot_mcp/checkpoints):
##   objects/<SHA-256>       the content of files (file_store.gd)
##   <id>/info.json          name, time, who made it: small, for the list
##   <id>/files.json         what every file held, the settings, unsaved edits
##   log.jsonl               every change seen since, one line each
##   index.json              what the files held when they were last looked at
##   restore.json, aside/    a restore that is being written (checkpoint_commands.gd)
##
## Who changed a file is not stored as a verdict but as a chain of versions: each
## line of the log says "from this content to that one, by whom". authors() only
## believes a chain without a gap, so that a lost line can never turn the work of
## a person into the work of a tool.

const FileStore := preload("res://addons/godot_mcp/utils/file_store.gd")
const Snapshot := preload("res://addons/godot_mcp/utils/project_snapshot.gd")

const ROOT := "res://.godot_mcp/checkpoints"
const MAX_COUNT := 20
const MAX_DAYS := 14
const EDITOR_ALIVE_SEC := 60

## Who: "tool", "editor" (the person, in Godot), "outside" (another program, or
## nobody knows), "unclear" (while a tool ran, perhaps not by it), "godot" (files
## that Godot makes by itself).
const TOOL := "tool"
const EDITOR := "editor"
const OUTSIDE := "outside"
const UNCLEAR := "unclear"
const UNDONE := "undone"  # by a person, who put back a version whose maker is not known
const GODOT := "godot"

var files := FileStore.new(ROOT.path_join("objects"))
var infos := {}  # id -> info
## Copies that stay although no checkpoint needs them: what a restore is about to write.
var held := {}
var _open_file: FileAccess = null
var _details := {}  # id -> files.json, read when needed
## Copies for a checkpoint that is being written right now: {id: true}
var pending := {}
var _log: Array = []
var _log_bytes := 0
static var _log_mutex := Mutex.new()  # one at a time writes the log, of all in this process
var _lock := Mutex.new()  # add() runs in a thread
var _owned := 0  # how often this editor has taken the lock of the project


func open() -> void:
	DirAccess.make_dir_recursive_absolute(ROOT)
	for ignore: String in [".gitignore", ".gdignore"]:
		if not FileAccess.file_exists(ROOT.path_join(ignore)):
			FileStore.write_text(ROOT.path_join(ignore), "*\n" if ignore == ".gitignore" else "")
	files.open()
	read_list()


func read_list() -> void:
	infos = {}
	_details = {}
	for id: String in DirAccess.get_directories_at(ROOT):
		var info := FileStore.read_json(ROOT.path_join(id).path_join("info.json"))
		if info.get("id") == id and info.get("created") is float:
			infos[id] = info
	_log = _read_log()
	_log_bytes = _log_size()


func _log_size() -> int:
	var file := FileAccess.open(ROOT.path_join("log.jsonl"), FileAccess.READ)
	return file.get_length() if file != null else 0


## Reads the list again when another editor has changed it since.
func _refresh() -> void:
	var there := {}
	for id: String in DirAccess.get_directories_at(ROOT):
		if FileAccess.file_exists(ROOT.path_join(id).path_join("info.json")):
			there[id] = true
	if _log_size() != _log_bytes or there.size() != infos.size() or not there.has_all(infos.keys()):
		read_list()
		files.open()


## Ids, the newest first.
func ids() -> Array:
	var out: Array = infos.keys()
	out.sort_custom(func(a: String, b: String) -> bool: return infos[a]["created"] > infos[b]["created"] if infos[a]["created"] != infos[b]["created"] else a > b)
	return out


## Writes a checkpoint. The contents have to be in `files` already. "" when it
## cannot be written.
func add(info: Dictionary, detail: Dictionary) -> String:
	var id := "%s-%d" % [Time.get_datetime_string_from_system().replace(":", "").replace("-", "").replace("T", "-"), OS.get_process_id()]
	while DirAccess.dir_exists_absolute(ROOT.path_join(id)):
		id += "b"
	info = info.duplicate()
	info["id"] = id
	info["created"] = Time.get_unix_time_from_system()
	var dir := ROOT.path_join(id)
	# info.json comes last: without it the folder is no checkpoint.
	if DirAccess.make_dir_recursive_absolute(dir) != OK \
			or not FileStore.write_text(dir.path_join("files.json"), JSON.stringify(detail)) \
			or not append([{"c": id}]) \
			or not FileStore.write_text(dir.path_join("info.json"), JSON.stringify(info, "\t")):
		remove_folder(id)
		return ""
	infos[id] = info
	_details[id] = _checked(detail)
	return id


func update(id: String, changes: Dictionary) -> void:
	if infos.has(id):
		infos[id].merge(changes, true)
		FileStore.write_text(ROOT.path_join(id).path_join("info.json"), JSON.stringify(infos[id], "\t"))


## {files, folders, settings, autoloads, executable, editor, left_out, git}; {} when damaged.
func detail(id: String) -> Dictionary:
	if not _details.has(id):
		var data := FileStore.read_json(ROOT.path_join(id).path_join("files.json"))
		if not data.get("files") is Dictionary:
			return {}
		_details[id] = _checked(data)
	return _details[id]


## A file that was too large to copy has a copy now, because a tool is about to
## write it: the checkpoints since it last changed get it, too.
func add_copy(path: String, entry: Array) -> void:
	for id: String in infos:
		var data := detail(id)
		var old: Variant = data.get("files", {}).get(path)
		if old == null or Snapshot.is_real(old[Snapshot.ID]) or not Snapshot.same_content(old, entry) \
				or old[Snapshot.MTIME] >= old[Snapshot.SEEN] - 2:
			continue
		data["files"][path] = [entry[Snapshot.ID]] + old.slice(1)
		if not FileStore.write_text(ROOT.path_join(id).path_join("files.json"), JSON.stringify(data)):
			data["files"][path] = old


func _checked(data: Dictionary) -> Dictionary:
	var out := data.duplicate()
	out["files"] = Snapshot.read_files(data.get("files"))
	for key: String in ["folders", "settings", "editor", "left_out", "git"]:
		if not out.get(key) is Dictionary:
			out[key] = {}
	for key: String in ["autoloads", "executable"]:
		if not out.get(key) is Array:
			out[key] = []
	return out


## Deletes one checkpoint, unless another editor is using it. "" or why not.
func remove(id: String) -> String:
	var problem := take_lock()
	if not problem.is_empty():
		return problem
	read_list()
	var info: Dictionary = infos.get(id, {})
	var pid := int(info.get("pid", 0))
	if not info.has("ended") and pid != OS.get_process_id() and is_editor_open(pid):
		problem = "Another editor of this project is using this checkpoint right now."
	else:
		remove_folder(id)
	drop_lock()
	return problem


func remove_folder(id: String) -> void:
	for name: String in ["info.json", "info.json.new", "files.json", "files.json.new"]:
		if FileAccess.file_exists(ROOT.path_join(id).path_join(name)):
			DirAccess.remove_absolute(ROOT.path_join(id).path_join(name))
	DirAccess.remove_absolute(ROOT.path_join(id))
	infos.erase(id)
	_details.erase(id)


## Deletes old checkpoints, then the copies that nothing needs any more. Never
## one of `needed`. index: the entries whose copies stay. Returns the ids deleted.
func prune(needed: Array, index: Dictionary) -> Array:
	if not take_lock().is_empty():
		return []
	var gone := _prune(needed, index) if not other_editor_open() else []  # it may be writing a checkpoint right now
	drop_lock()
	return gone


func _prune(needed: Array, index: Dictionary) -> Array:
	_refresh()  # an editor that is closed by now may have added some
	var gone: Array = []
	var all := ids()
	var now := Time.get_unix_time_from_system()
	var kept := 0
	for id: String in all:
		kept += 1
		if not id in needed and (kept > MAX_COUNT or now - float(infos[id]["created"]) > MAX_DAYS * 86400.0):
			gone.append(id)
			kept -= 1
	for id: String in gone:
		remove_folder(id)
	_sweep(index)
	# Still too much: one after the other, the oldest first.
	var rest := ids()
	while files.used > FileStore.TOTAL_LIMIT * 9 / 10 and not rest.is_empty():
		var oldest: String = rest.pop_back()
		if oldest in needed:
			continue
		remove_folder(oldest)
		gone.append(oldest)
		_sweep(index)
	return gone


## Every copy that is needed by a checkpoint or the index stays. Of the versions
## between, which only the log names, the texts stay: the tools' changes are taken
## out of a file with them. That cannot be done with a picture.
func _sweep(index: Dictionary) -> void:
	var keep := {}
	for path: String in index:
		keep[index[path][Snapshot.ID]] = true
	for id: String in infos:
		var data := detail(id)
		if data.is_empty() and FileAccess.file_exists(ROOT.path_join(id).path_join("files.json")):
			return  # damaged: nobody knows what it needs, so nothing is deleted
		for path: String in data.get("files", {}):
			keep[data["files"][path][Snapshot.ID]] = true
		for path: String in data.get("editor", {}):
			keep[str(data["editor"][path])] = true
	_shorten_log()
	for line: Dictionary in _log:
		var path := str(line.get("p", ""))
		var extension := path.get_extension().to_lower()
		if not extension in ["obj", "dae", "fnt"] and (extension in Snapshot.BINARY_EXTENSIONS or (index.has(path) and index[path][Snapshot.KIND] == Snapshot.BINARY)):
			continue
		keep[str(line.get("f", ""))] = true
		keep[str(line.get("o", ""))] = true
	keep.merge(held)
	keep.merge(pending)
	files.keep_only(keep)


# ── Log ──────────────────────────────────────────────────────────────────────

## Adds lines: {p: path, f: content before, o: content after ("" = no file),
## w: who, n: tool}, and gets t: time, e: which editor. {c: id} marks where a checkpoint was made.
func append(lines: Array) -> bool:
	if lines.is_empty():
		return true
	_lock.lock()
	var ok := _hold_log()
	if ok:
		ok = _append(lines)
		_let_go_of_log()
	_lock.unlock()
	return ok


## Two editors of one project write the same log, and each of them has to find
## its end while the other one does not write. A moment, so this waits; what an
## editor left that died with it is removed. False: it may not be written now.
func _hold_log() -> bool:
	_log_mutex.lock()  # so what has the number of this process is left over
	var held_by := ROOT.path_join("log.lock")
	var deadline := Time.get_ticks_msec() + 6000
	while DirAccess.make_dir_absolute(held_by) != OK:
		if Time.get_ticks_msec() >= deadline or (not DirAccess.dir_exists_absolute(held_by) and not DirAccess.dir_exists_absolute(ROOT)):
			_log_mutex.unlock()
			return false
		var owner := _owner_of(held_by)
		var since := FileAccess.get_modified_time(held_by)  # 0 when it has just gone
		# Without an owner: it died before it could write its number, or is about to.
		if owner == OS.get_process_id() or (owner == 0 and since > 0 and int(Time.get_unix_time_from_system()) - since > 3) \
				or (owner > 0 and int(Time.get_unix_time_from_system()) - since > 3 and not is_editor_open(owner)):
			if _owner_of(held_by) == owner:
				DirAccess.remove_absolute(held_by.path_join("owner"))
				DirAccess.remove_absolute(held_by)
		OS.delay_msec(2)
	var file := FileAccess.open(held_by.path_join("owner"), FileAccess.WRITE)
	if file != null:
		file.store_string(str(OS.get_process_id()))
		file.close()
	return true


func _let_go_of_log() -> void:
	DirAccess.remove_absolute(ROOT.path_join("log.lock/owner"))
	DirAccess.remove_absolute(ROOT.path_join("log.lock"))
	_log_mutex.unlock()


static func _owner_of(lock: String) -> int:
	var file := FileAccess.open(lock.path_join("owner"), FileAccess.READ)
	if file == null:
		return 0
	var owner := file.get_as_text().to_int()
	file.close()
	return owner


func _append(lines: Array) -> bool:
	var path := ROOT.path_join("log.jsonl")
	var file := FileStore.open_file(path, FileAccess.READ_WRITE if FileAccess.file_exists(path) else FileAccess.WRITE)
	if file == null:
		return false
	file.seek_end()
	var time := int(Time.get_unix_time_from_system())
	# A line break first: the last line may have been cut off by a crash.
	var text := "\n"
	for line: Dictionary in lines:
		line["t"] = time
		line["e"] = OS.get_process_id()
		text += JSON.stringify(line) + "\n"
	file.store_string(text)
	var ok := file.get_error() == OK
	_log_bytes += text.to_utf8_buffer().size()
	file.close()
	_log.append_array(lines)
	return ok


func _read_log() -> Array:
	var out: Array = []
	var path := ROOT.path_join("log.jsonl")
	if not FileAccess.file_exists(path):
		path += ".new"
	if not FileAccess.file_exists(path):
		return out
	for line: String in FileAccess.get_file_as_string(path).split("\n", false):
		var json := JSON.new()
		if json.parse(line) == OK and json.data is Dictionary:
			out.append(json.data)
	return out


## Drops what is older than the oldest checkpoint.
func _shorten_log() -> void:
	if not _hold_log():
		return  # next time
	_log = _read_log()  # with what another editor wrote just now
	var first := _log.size()
	for i in _log.size():
		if infos.has(_log[i].get("c", "")):
			first = i
			break
	if first > 0:
		_log = _log.slice(first)
		FileStore.write_text(ROOT.path_join("log.jsonl"), "".join(_log.map(func(line: Dictionary) -> String: return JSON.stringify(line) + "\n")))
	_log_bytes = _log_size()
	_let_go_of_log()


## The lines since a checkpoint, by path: {path: [line, ...]}. null when the log
## does not know that checkpoint: then nobody can say who changed what.
func lines_since(id: String) -> Variant:
	var out: Variant = null
	var open := {}  # editor -> is it another one that is open right now?
	for line: Dictionary in _log:
		if line.get("c", "") == id:
			out = {}
		elif out != null and line.has("p"):
			var path := str(line["p"])
			if not out.has(path):
				out[path] = []
			if line.get("w") in [OUTSIDE, UNCLEAR] and _is_known(out[path], line):
				continue
			# The other one may also have seen it before this one wrote it down.
			if not out[path].is_empty() and out[path][-1].get("w") == OUTSIDE and _is_known([line], out[path][-1]):
				out[path].pop_back()
			var editor := int(line.get("e", 0))
			if not open.has(editor):
				open[editor] = editor != 0 and editor != OS.get_process_id() and is_editor_open(editor)
			if open[editor] and line.get("w") == TOOL:
				line = line.merged({"w": OUTSIDE}, true)  # another AI is at work there: no tool here may undo that
			out[path].append(line)
	return out


## With two editors of one project open, each of them writes down what the other
## one did as a change from outside. The one that did it knows better.
## It may have seen several steps as one.
static func _is_known(lines: Array, line: Dictionary) -> bool:
	for last in range(lines.size() - 1, -1, -1):
		if lines[last]["o"] == line["o"]:
			for first in range(last, -1, -1):
				var step: Dictionary = lines[first]
				if int(step.get("e", 0)) == int(line.get("e", 0)) or step["f"] == step["o"]:
					break
				if step["f"] == line["f"]:
					return true
				if first == 0 or lines[first - 1]["o"] != step["f"]:
					break
		if lines[last]["o"] == line["f"]:
			return false
	return false


## How a file got from `base` to `now`: [{f, o, w, n}], without the steps that
## were taken back since. Where the log has a gap, the step is by OUTSIDE.
## What a person chose in the History tab stays visible: no tool may undo that.
static func steps(base: String, now: String, lines: Array) -> Array:
	var at := _start_at(base)
	var seen: Array = []  # edits that a step does not show (an unsaved scene)
	for line: Dictionary in lines + [{"f": now, "o": now}]:
		_go(at, str(line["f"]), OUTSIDE, "")
		_go(at, str(line["o"]), str(line.get("w", OUTSIDE)), str(line.get("n", "")))
		if line.get("w") == EDITOR and line.get("n") == "checkpoint_restore" and line.get("f") != line.get("o"):
			seen.append({"f": line["o"], "o": line["o"], "w": EDITOR, "n": "checkpoint_restore"})
		if line.get("f") == line.get("o") and line.has("w"):
			seen.append({"f": line["f"], "o": line["o"], "w": line["w"], "n": str(line.get("n", ""))})
	return at["out"] + at["chosen"].values() + seen


## Who wrote what is in the file now, for showing it: as steps(), but where a
## person put a version back in the History tab, these are the steps that made
## that version. steps() names the person there, because it decides what a tool
## may undo. A version that was not seen before is by UNDONE.
## {steps, back: was the version that is there now put back, and not changed
## since?}. Empty when a person put nothing back.
static func origins(base: String, now: String, lines: Array) -> Dictionary:
	var put_back := {}  # versions that a person put back
	for line: Dictionary in lines:
		if _is_put_back(line) and line.get("f") != line.get("o"):
			put_back[str(line["o"])] = null
	if put_back.is_empty():
		return {}
	var at := _start_at(base)
	var is_back := false
	var seen: Array = []
	for line: Dictionary in lines + [{"f": now, "o": now}]:
		var by_person := _is_put_back(line)
		for next: Array in [[str(line["f"]), OUTSIDE, ""], [str(line["o"]), str(line.get("w", OUTSIDE)), str(line.get("n", ""))]]:
			if next[0] == at["versions"][-1]:
				continue
			var undone: bool = by_person and next[1] == EDITOR
			if undone and put_back.get(next[0]) != null:
				at = put_back[next[0]].duplicate(true)
			else:
				_go(at, next[0], UNDONE if undone else next[1], next[2])
			is_back = undone and next[0] != base
			if put_back.has(next[0]):
				put_back[next[0]] = at.duplicate(true)
		if line.get("f") == line.get("o") and line.has("w") and not by_person:
			seen.append({"f": line["f"], "o": line["o"], "w": line["w"], "n": str(line.get("n", ""))})
	return {"steps": at["out"] + at["chosen"].values() + seen, "back": is_back}


## Did a person choose this in the History tab? A setting that was only saved
## along with that has no "r".
static func _is_put_back(line: Dictionary) -> bool:
	return line.get("w") == EDITOR and line.get("n") == "checkpoint_restore" and line.has("r")


static func _start_at(base: String) -> Dictionary:
	# chosen: place in versions -> who went back to what a tool had written
	return {"versions": [base], "out": [], "chosen": {}}


static func _go(at: Dictionary, to: String, who: String, tool: String) -> void:
	var versions: Array = at["versions"]
	var chosen: Dictionary = at["chosen"]
	if to == versions[-1]:
		return
	at["out"].append({"f": versions[-1], "o": to, "w": who, "n": tool})
	versions.append(to)
	var before := versions.find(to)
	if before < versions.size() - 1:
		# The same content as before: what came in between is undone.
		versions.resize(before + 1)
		at["out"].resize(before)
		for place: int in chosen.keys():
			if place > before:
				chosen.erase(place)
		if before > 0 and who != TOOL:
			chosen[before] = {"f": to, "o": to, "w": who, "n": tool, "chosen": true}


# ── Other editors ────────────────────────────────────────────────────────────

## Only one editor of the project may put files back or delete copies at a time.
## "" when this one has the lock now, otherwise why not. Give it back with
## drop_lock(), as often as it was taken.
func take_lock() -> String:
	var lock := ROOT.path_join("lock")
	if _owned == 0:
		# Making a folder either works or says that it is there: for one editor only.
		var made := DirAccess.make_dir_absolute(lock)
		if made != OK and _is_left_over(lock):
			DirAccess.remove_absolute(lock.path_join("owner"))
			DirAccess.remove_absolute(lock)
			made = DirAccess.make_dir_absolute(lock)
		if made != OK:
			return "Another editor of this project is putting files back or deleting copies right now." if DirAccess.dir_exists_absolute(lock) else "%s cannot be written." % ROOT
		FileStore.write_text(lock.path_join("owner"), str(OS.get_process_id()))
	_owned += 1
	return ""


func is_locked() -> bool:
	return DirAccess.dir_exists_absolute(ROOT.path_join("lock"))


func drop_lock() -> void:
	_owned -= 1
	if _owned == 0:
		DirAccess.remove_absolute(ROOT.path_join("lock/owner"))
		DirAccess.remove_absolute(ROOT.path_join("lock"))


## Its editor has stopped.
func _is_left_over(lock: String) -> bool:
	var owner := FileAccess.get_file_as_string(lock.path_join("owner")).to_int() if FileAccess.file_exists(lock.path_join("owner")) else 0
	if owner == 0:
		return Time.get_unix_time_from_system() - FileAccess.get_modified_time(lock) > EDITOR_ALIVE_SEC
	return owner == OS.get_process_id() or not is_editor_open(owner)


## Says that this editor uses the checkpoints. Call it now and then.
func sign_in() -> void:
	DirAccess.make_dir_recursive_absolute(ROOT.path_join("editors/open"))
	if _open_file == null:
		var mine := _held(OS.get_process_id())
		FileStore.write_text(mine, "")
		# Not WRITE: that writes to another file and renames it at the end.
		_open_file = FileAccess.open(mine, FileAccess.READ_WRITE)
	var file := FileAccess.open(_sign(OS.get_process_id()), FileAccess.WRITE)
	if file != null:
		file.store_string(str(Time.get_unix_time_from_system()))


func sign_out() -> void:
	_open_file = null
	DirAccess.remove_absolute(_held(OS.get_process_id()))
	DirAccess.remove_absolute(_sign(OS.get_process_id()))


func _sign(pid: int) -> String:
	return ROOT.path_join("editors").path_join(str(pid))


func _held(pid: int) -> String:
	return ROOT.path_join("editors/open").path_join(str(pid))


func is_editor_open(pid: int) -> bool:
	if pid == OS.get_process_id():
		return true
	if not FileAccess.file_exists(_sign(pid)):
		return false
	# After a crash the sign is still young. OS.is_process_running() does not help:
	# it knows only processes that this editor started. But Windows does not let
	# go of a file that a living process holds open.
	if OS.get_name() == "Windows" and FileAccess.file_exists(_held(pid)) and DirAccess.remove_absolute(_held(pid)) == OK:
		DirAccess.remove_absolute(_sign(pid))
		return false
	var age := Time.get_unix_time_from_system() - FileAccess.get_file_as_string(_sign(pid)).to_float()
	return age < EDITOR_ALIVE_SEC


func other_editor_open() -> bool:
	if not DirAccess.dir_exists_absolute(ROOT.path_join("editors")):
		return false
	for name: String in DirAccess.get_files_at(ROOT.path_join("editors")):
		if name.to_int() != OS.get_process_id():
			if is_editor_open(name.to_int()):
				return true
			DirAccess.remove_absolute(_sign(name.to_int()))
			DirAccess.remove_absolute(_held(name.to_int()))
	return false
