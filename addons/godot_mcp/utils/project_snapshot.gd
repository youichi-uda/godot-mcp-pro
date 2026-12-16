@tool
extends RefCounted

## What every file of the project held when it was last looked at, and which
## ones differ now. Keeps a copy of each version it sees in the FileStore.
##
## A file is read again only when its modification time is another one. The
## times count whole seconds, so a file that was looked at within two seconds of
## its time is read again as well.
##
## On Windows, opening a folder changes the working directory of the whole
## process for a moment: folders are listed by one thread only, and the files
## are looked at by several (measured: docs/drafts/undo-design-v1.25.md, 17).

const FileStore := preload("res://addons/godot_mcp/utils/file_store.gd")

## Places in an entry of `files`.
const ID := 0  # SHA-256, or "~size-time-hash of some bytes" for a file that has no copy
const SIZE := 1
const MTIME := 2
const SEEN := 3
const KIND := 4  # KEEP, BINARY or OUTPUT

const KEEP := "t"  # has to be copied: text, scenes, resources
const BINARY := "b"  # copied up to the limits
const OUTPUT := "e"  # an exported game: never copied

const FILE_LIMIT := 20 * 1024 * 1024
const BINARY_LIMIT := 500 * 1024 * 1024

const KEEP_EXTENSIONS := ["gd", "tscn", "tres", "scn", "res", "cs", "gdshader", "gdshaderinc", "godot", "cfg", "import", "uid", "json", "md", "txt", "csv", "tsv", "xml", "ini", "yml", "yaml", "toml", "svg", "csproj", "sln", "slnx", "props", "targets", "gdextension", "po", "pot", "glsl", "html", "css", "js", "ts", "py", "sh", "bat", "ps1", "gitignore", "gitattributes", "editorconfig", "dialogue", "ink", "tmx", "tsx", "ldtk"]
const BINARY_EXTENSIONS := ["png", "jpg", "jpeg", "webp", "bmp", "tga", "exr", "hdr", "dds", "ktx", "ico", "gif", "psd", "kra", "xcf", "aseprite", "ase", "wav", "ogg", "mp3", "flac", "opus", "mp4", "webm", "ogv", "mov", "avi", "glb", "bin", "fbx", "blend", "blend1", "dae", "obj", "usd", "usdc", "usdz", "ttf", "otf", "woff", "woff2", "fnt", "zip", "7z", "gz", "rar", "pdf", "dll", "so", "dylib", "a", "lib", "wasm", "exe", "pck", "apk", "aab", "translation", "mesh", "lmbake", "occ"]
## What an export writes, and what it writes next to that.
const EXPORTED := {
	"exe": [".pck", ".console.exe"], "x86_64": [".pck", ".sh"], "x86_32": [".pck", ".sh"], "arm64": [".pck", ".sh"], "arm32": [".pck", ".sh"],
	"html": [".js", ".wasm", ".pck", ".side.wasm", ".worker.js", ".audio.worklet.js", ".audio.position.worklet.js", ".service.worker.js", ".offline.html", ".manifest.json",
		".png", ".icon.png", ".apple-touch-icon.png", ".144x144.png", ".180x180.png", ".512x512.png"],
	"apk": [".apk.idsig"], "aab": [], "ipa": [], "dmg": [], "zip": [], "pck": [],
}
const SKIPPED_FOLDER := "res://addons/godot_mcp"

const SAMPLES := 16  # places that are read of a file without a copy
const SAMPLE_BYTES := 4096

var files := {}  # path -> [id, size, mtime, seen, kind]
var folders := {}  # path -> [time, seen]
## Folders that are left out: {path: why}
var left_out := {}
## Files that are links, and left out as well: {path: "a link"}
var links := {}
var store: FileStore
## Files made by the export presets (and what belongs to them): {path: true}
var outputs := {}
var done := 0
var total := 0
var cancelled := false

var _lock := Mutex.new()
var _queue: PackedStringArray = []
var _next := 0
var _times := {}
var _results: Array = []
var _binary_bytes := 0
var binary_limit := BINARY_LIMIT
static var _size_of: Variant = null  # FileAccess.get_size, Godot 4.5+


func _init(file_store: FileStore) -> void:
	store = file_store
	if _size_of == null and ClassDB.class_has_method("FileAccess", "get_size"):
		# Godot 4.4 does not have it, and would not read a script that names it.
		var script := GDScript.new()
		script.source_code = "extends RefCounted\n\n\nfunc of(path: String) -> int:\n\treturn FileAccess.get_size(path)\n"
		if script.reload() == OK:
			_size_of = script.new()


## What a file without a copy is known by: size, time and some of its bytes. To
## read all of it would take too long.
static func stamp(path: String, size: int, time: int) -> String:
	var some := PackedByteArray()
	var file := FileAccess.open(path, FileAccess.READ)
	if file != null:
		for i in SAMPLES:
			file.seek(maxi(size - SAMPLE_BYTES, 0) / (SAMPLES - 1) * i)
			some.append_array(file.get_buffer(SAMPLE_BYTES))
		file.seek(maxi(size - SAMPLE_BYTES, 0))
		some.append_array(file.get_buffer(SAMPLE_BYTES))
		file.close()
	return "~%d-%d-%s" % [size, time, FileStore.id_of(some).left(12)]


static func is_real(id: String) -> bool:
	return id.length() == 64


## Can this version be put back?
func is_kept(id: String) -> bool:
	return is_real(id) and store.has(id)


## Do two entries (or null) stand for the same content, as far as is known?
static func same_content(a: Variant, b: Variant) -> bool:
	if a == null or b == null:
		return a == b
	if a[ID] == b[ID]:
		return true
	if is_real(a[ID]) == is_real(b[ID]):
		return false
	return a[SIZE] == b[SIZE] and a[MTIME] == b[MTIME]


## This content was written there, but the file cannot be read right now. It is
## read again the next time.
func expect(path: String, id: String) -> void:
	if id.is_empty():
		files.erase(path)
	else:
		files[path] = [id, 0, 0, 0, KEEP]


func id_at(path: String) -> String:
	return files[path][ID] if files.has(path) else ""


## Is this path one that checkpoints look after?
func covers(path: String) -> bool:
	if not path.begins_with("res://") or path.contains("::") or path.ends_with("/"):
		return false
	if path.get_file() == ".git":
		return false  # of a worktree or a submodule: it says where the repository is
	if links.has(path):
		return false
	var folder := path.get_base_dir()
	while folder.length() > "res://".length():
		if folder.get_file().begins_with(".") or folder == SKIPPED_FOLDER or left_out.has(folder):
			return false
		if not folders.has(folder) and FileAccess.file_exists(folder.path_join(".gdignore")):
			return false
		folder = folder.get_base_dir()
	return true


## Another index with the same content. look() can run in a thread with it, and
## then take() brings what it found back.
func copy() -> RefCounted:
	var out: RefCounted = (get_script() as GDScript).new(store)
	out.take(self)
	out.outputs = outputs
	out.binary_limit = binary_limit
	out.cancelled = cancelled
	return out


func take(other: RefCounted) -> void:
	files = other.files.duplicate()
	folders = other.folders.duplicate()
	left_out = other.left_out.duplicate()
	links = other.links.duplicate()
	done = other.done
	total = other.total


## A .gdignore can have come or gone since the folders were listed.
func look_at_folders_of(path: String) -> void:
	var folder := path.get_base_dir()
	while folder.length() > "res://".length():
		if FileAccess.file_exists(folder.path_join(".gdignore")):
			left_out[folder] = "has a .gdignore"
			folders.erase(folder)
		elif left_out.get(folder) == "has a .gdignore":
			left_out.erase(folder)
		folder = folder.get_base_dir()


func save(path: String) -> void:
	save_files(path, files)


static func save_files(path: String, entries: Dictionary) -> void:
	FileStore.write_text(path, JSON.stringify({"version": 1, "files": entries}))


func load_from(path: String) -> void:
	var data := FileStore.read_json(path)
	files = read_files(data.get("files", {}))


## Entries from JSON, where every number is a float. Damaged ones are dropped.
static func read_files(data: Variant) -> Dictionary:
	var out := {}
	if data is Dictionary:
		for file: String in data:
			var e: Variant = data[file]
			if e is Array and e.size() == 5 and e[ID] is String and e[KIND] is String:
				out[file] = [e[ID], int(e[SIZE]), int(e[MTIME]), int(e[SEEN]), e[KIND]]
	return out


# ── Looking ──────────────────────────────────────────────────────────────────

## Looks at the whole project. May run in a thread of its own (nothing else may
## use this object meanwhile). all: list every folder and compare the sizes too;
## without it only the folders are listed whose time is another one.
## Returns {changes: [{path, from, to, time}], failed: [{path, why}]}
func look(all: bool) -> Dictionary:
	store.measure()
	_list(all)
	_times = {}
	done = 0
	total = _queue.size()
	_in_threads(_read_times.bind(all))
	var there := {}
	for path: String in _queue:
		there[path] = true
	var gone: Array = []
	for path: String in files.keys():
		if there.has(path):
			continue
		if not covers(path) and FileAccess.file_exists(path):
			files.erase(path)  # still there, but checkpoints leave its folder out now
		else:
			gone.append(path)

	# What has to be read: first what must be kept, then binaries, newest first.
	var first: Array = []
	var binaries: Array = []
	_count_binaries(_times)
	for path: String in _times:
		(binaries if kind_by_name(path) == BINARY else first).append(path)
	binaries.sort_custom(func(a: String, b: String) -> bool: return _times[a] > _times[b])
	_queue = PackedStringArray(first + binaries)
	done = 0
	total = _queue.size()
	_results = []
	_in_threads(_read_files.bind(false))
	for path: String in gone:
		_results.append([path, null, ""])
	return _take_results()


## Is there a file of exactly this name? Windows and macOS also find "a.txt"
## under "A.txt", so a file would look changed under a name that it lost.
static func is_there(path: String) -> bool:
	return are_there([path]).has(path)


## The same for many: those of them that are there, {path: true}. Every folder is
## read once.
static func are_there(paths: Array) -> Dictionary:
	var out := {}
	var folders := {}
	for path: String in paths:
		var folder := path.get_base_dir()
		if not folders.has(folder):
			var names := {}
			var dir := DirAccess.open(folder)
			if dir != null and other_case(folder).is_empty():
				dir.include_hidden = true
				for name: String in dir.get_files():
					names[name] = true
			folders[folder] = names
		if folders[folder].has(path.get_file()):
			out[path] = true
	return out


## Linux and macOS: the files that can be started as programs.
static func executables(paths: Array) -> Array:
	if OS.get_name() == "Windows":
		return []
	return paths.filter(func(path: String) -> bool: return FileAccess.file_exists(path) and FileAccess.get_unix_permissions(path) & 64 != 0)


## Linux and macOS: a file that takes the place of `old` gets its permissions.
static func give_permissions(path: String, old: String, executable: bool) -> void:
	if OS.get_name() == "Windows":
		return
	var rights: int = FileAccess.get_unix_permissions(old) if FileAccess.file_exists(old) else 420  # rw-r--r--
	# 73: x for all three, where they may read
	rights = (rights | 64 | ((rights >> 2) & 9)) if executable else rights & ~73
	FileAccess.set_unix_permissions(path, rights)


## The folder in this path whose name is there with other upper and lower case:
## [as it is in the path, as it is on the disk], or [].
static func other_case(folder: String) -> Array:
	var at := "res://"
	for name: String in folder.trim_prefix("res://").split("/", false):
		var dir := DirAccess.open(at)
		if dir == null:
			return []
		dir.include_hidden = true
		var names := dir.get_directories()
		if not names.has(name):
			if not DirAccess.dir_exists_absolute(at.path_join(name)):
				return []  # on Linux "art" is another folder than "Art"
			for other: String in names:
				if other.to_lower() == name.to_lower():
					return [at.path_join(name), at.path_join(other)]
			return []
		at = at.path_join(name)
	return []


## Looks at these files only, at once. force: keep a copy whatever the size (they
## are about to be overwritten or deleted).
func look_at(paths: Array, force: bool = false) -> Dictionary:
	store.measure()
	for path: String in paths:
		var dir := DirAccess.open(path.get_base_dir())
		_note_link(path, dir != null and dir.is_link(path.get_file()))
	paths = paths.filter(func(path: String) -> bool: return not links.has(path))
	var queued := are_there(paths)
	_queue = PackedStringArray(queued.keys())
	_next = 0
	_results = []
	_binary_bytes = 0
	if not force and Array(_queue).any(func(path: String) -> bool: return kind_by_name(path) != KEEP):
		_count_binaries(queued)
	_read_files(force)
	for path: String in paths:
		if not queued.has(path):
			_results.append([path, null, ""])
	return _take_results()


## What a link shows belongs to another place: it is not copied, and not replaced.
func _note_link(path: String, is_one: bool) -> void:
	if is_one:
		links[path] = "a link"
		files.erase(path)
	else:
		links.erase(path)


func _take_results() -> Dictionary:
	var changes: Array = []
	var not_read: Array = []
	if cancelled:
		return {"changes": [], "failed": [{"path": "res://", "why": "cancelled"}]}
	for result: Array in _results:
		var path: String = result[0]
		if not str(result[2]).is_empty():
			not_read.append({"path": path, "why": result[2]})
			continue
		var before := id_at(path)
		var after: String = result[1][ID] if result[1] != null else ""
		if before != after and not same_content(files.get(path), result[1]):
			changes.append({"path": path, "from": before, "to": after, "time": result[1][MTIME] if result[1] != null else 0})
		if result[1] == null:
			files.erase(path)
		else:
			files[path] = result[1]
	_results = []
	_queue = []
	_times = {}
	return {"changes": changes, "failed": not_read}


func _in_threads(job: Callable) -> void:
	_next = 0
	var count := clampi(OS.get_processor_count() / 2, 1, 4) if _queue.size() > 64 else 1
	var threads: Array[Thread] = []
	for i in count - 1:
		var thread := Thread.new()
		if thread.start(job) == OK:
			threads.append(thread)
	job.call()
	for thread: Thread in threads:
		thread.wait_to_finish()


## The next part of the queue: [from, to], or [] at the end.
func _part(size: int) -> Array:
	_lock.lock()
	var from := _next
	_next = mini(_next + size, _queue.size())
	var to := _next
	done = to
	_lock.unlock()
	return [from, to] if from < to and not cancelled else []


## Collects the files that may have changed in _times.
func _read_times(exact: bool) -> void:
	var mine := {}
	while true:
		var part := _part(64)
		if part.is_empty():
			break
		for i in range(part[0], part[1]):
			var path := _queue[i]
			var time := FileAccess.get_modified_time(path)
			var e: Variant = files.get(path)
			if e == null or time != e[MTIME] or time >= e[SEEN] - 2 \
					or ((e[KIND] == KEEP or is_real(e[ID])) and not store.has(e[ID])) \
					or (exact and _size_of != null and _size_of.of(path) != e[SIZE]):
				mine[path] = time
	_lock.lock()
	_times.merge(mine)
	_lock.unlock()


func _read_files(force: bool) -> void:
	var mine: Array = []
	while true:
		var part := _part(8)
		if part.is_empty():
			break
		for i in range(part[0], part[1]):
			mine.append(_read_one(_queue[i], force))
	_lock.lock()
	_results.append_array(mine)
	_lock.unlock()


## [path, entry or null when it is not there, why it could not be read or kept]
func _read_one(path: String, force: bool) -> Array:
	for attempt in 3:
		var now := int(Time.get_unix_time_from_system())
		if not FileAccess.file_exists(path):
			return [path, null, ""]
		var time := FileAccess.get_modified_time(path)
		var file := FileAccess.open(path, FileAccess.READ)
		if file == null:
			OS.delay_msec(50)
			continue
		var size := file.get_length()
		var kind := kind_by_name(path)
		# A large file that has a copy already (it was about to be deleted) keeps it.
		var known: Array = files.get(path, [])
		var has_copy: bool = not known.is_empty() and known[SIZE] == size and is_kept(known[ID])
		if kind == OUTPUT or (kind == BINARY and not force and not has_copy and not _fits(path, size)):
			return [path, [stamp(path, size, time), size, time, now, kind], ""]
		if kind.is_empty():
			# A large file of an unknown kind is not read as a whole to find out.
			kind = BINARY if file.get_buffer(8000).has(0) else KEEP
			if kind == BINARY and not force and not has_copy and not _fits(path, size):
				return [path, [stamp(path, size, time), size, time, now, kind], ""]
			file.seek(0)
		var bytes := file.get_buffer(size)
		file.close()
		if bytes.size() != size or FileAccess.get_modified_time(path) != time:
			OS.delay_msec(20)
			continue  # somebody is writing it
		var id := FileStore.id_of(bytes)
		if force and store.has(id) and store.get_bytes(id) == null:
			store.forget(id)  # missing or damaged, and the file is about to go
		if not store.has(id) and not store.put_bytes(id, bytes, kind == KEEP, force):
			if kind == KEEP or force:
				return [path, null, store.failed]
			id = stamp(path, size, time)
		return [path, [id, size, time, now, kind], ""]
	return [path, null, "read"]


## How much of the limit the copies of binaries take. Those of the files that
## are read now keep their room as long as they have their size.
func _count_binaries(to_read: Dictionary) -> void:
	_binary_bytes = 0
	for path: String in files:
		if files[path][KIND] == BINARY and is_kept(files[path][ID]) and (not to_read.has(path) or _size_on_disk(path) == files[path][SIZE]):
			_binary_bytes += files[path][SIZE]


func _size_on_disk(path: String) -> int:
	var file := FileAccess.open(path, FileAccess.READ)
	return file.get_length() if file != null else -1


func _fits(path: String, size: int) -> bool:
	if size > FILE_LIMIT:
		return false
	_lock.lock()
	var fits := _binary_bytes + size <= binary_limit
	if fits:
		_binary_bytes += size
	_lock.unlock()
	return fits


## "" when only the content can tell.
func kind_by_name(path: String) -> String:
	var extension := path.get_extension().to_lower()
	# Godot writes .pck files (export_patch_pck, too), nobody makes them by hand.
	if outputs.has(path) or extension == "pck":
		return OUTPUT
	if extension in KEEP_EXTENSIONS:
		return KEEP
	return BINARY if extension in BINARY_EXTENSIONS else ""


func _list(all: bool) -> void:
	_queue = []
	var open: Array = ["res://"]
	if all:
		folders = {}
		left_out = {}
		links = {}
	else:
		open = folders.keys().filter(func(path: String) -> bool:
			var time := FileAccess.get_modified_time(path)
			return time != folders[path][0] or time >= folders[path][1] - 2)
		var listed := {}
		for path: String in open:
			listed[path] = true
		for path: String in files:
			if not listed.has(path.get_base_dir()):
				_queue.append(path)
	var gone := {}  # folders whose name is not there any more, perhaps only in this spelling
	while not open.is_empty() and not cancelled:
		var path: String = open.pop_back()
		var now := int(Time.get_unix_time_from_system())
		var time := FileAccess.get_modified_time(path)
		var dir := DirAccess.open(path)
		if dir == null:
			folders.erase(path)
			if DirAccess.dir_exists_absolute(path):
				left_out[path] = "cannot be opened"
			continue
		dir.include_hidden = true
		dir.list_dir_begin()
		var names: PackedStringArray = []
		var inner: PackedStringArray = []
		var ignored := false
		var name := dir.get_next()
		while not name.is_empty():
			if dir.current_is_dir():
				inner.append(name)
			elif name != ".git":
				names.append(name)
				ignored = ignored or (name == ".gdignore" and path != "res://")
			name = dir.get_next()
		dir.list_dir_end()
		if ignored:
			folders.erase(path)
			left_out[path] = "has a .gdignore"
			continue
		folders[path] = [time, now]
		for known: String in folders if not all else {}:
			if known != "res://" and known.get_base_dir() == path and not inner.has(known.get_file()):
				gone[known + "/"] = true
		for file_name: String in names:
			var file := path.path_join(file_name)
			_note_link(file, dir.is_link(file_name))
			if not links.has(file):
				_queue.append(file)
		for folder: String in inner:
			var full := path.path_join(folder)
			if folder.begins_with("."):
				if not folder in [".godot", ".git", ".godot_mcp"]:
					left_out[full] = "its name starts with a dot"
			elif full == SKIPPED_FOLDER or (not all and folders.has(full)):
				continue
			elif dir.is_link(folder):
				left_out[full] = "a link"
			else:
				open.append(full)
	if not gone.is_empty():
		var is_gone := func(path: String) -> bool: return gone.keys().any(func(folder: String) -> bool: return path.begins_with(folder))
		_queue = PackedStringArray(Array(_queue).filter(func(path: String) -> bool: return not is_gone.call(path)))
		for folder: String in folders.keys():
			if is_gone.call(folder + "/"):
				folders.erase(folder)


## Where the export presets write to: [path without extension]
static func export_outputs() -> Dictionary:
	var presets := ConfigFile.new()
	var out := {}
	if not FileAccess.file_exists("res://export_presets.cfg") or presets.load("res://export_presets.cfg") != OK:
		return out
	for section: String in presets.get_sections():
		var path := str(presets.get_value(section, "export_path", ""))
		if path.is_empty():
			continue
		path = ProjectSettings.localize_path(path if path.is_absolute_path() else "res://".path_join(path).simplify_path())
		if path.begins_with("res://") and EXPORTED.has(path.get_extension().to_lower()):
			out[path] = true
			for ending: String in EXPORTED[path.get_extension().to_lower()]:
				out[path.get_basename() + ending] = true
	return out
