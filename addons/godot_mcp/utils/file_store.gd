@tool
extends RefCounted

## The copies that checkpoints are made of: one file per content, named after
## its SHA-256. The same content is kept once, however many checkpoints use it.
##
## A copy starts with one letter (r = as it is, z = compressed) and the original
## length in 8 bytes. It gets its name only after it was written completely, and
## get_bytes() checks the SHA-256, so a damaged copy is never given out.
##
## put_bytes() and get_bytes() may be called from several threads at once.

const HEADER := 9
const PAUSES := [0, 5, 20, 50, 100, 150, 200]  # ms
const TOTAL_LIMIT := 1024 * 1024 * 1024
const FREE_AFTERWARDS := 2 * 1024 * 1024 * 1024

## Why the last put failed, for the person: "" | "limit" | "disk" | "write"
var failed := ""
var used := 0  # bytes of all copies on the disk

var _dir: String
var _sizes := {}  # id -> bytes on the disk
var _free := -1
var _counter := 0
var _lock := Mutex.new()


func _init(dir: String) -> void:
	_dir = dir


## Reads which copies are there. Call it once per use: another editor of the same
## project may have added or removed some.
func open() -> void:
	if not DirAccess.dir_exists_absolute(_dir):
		DirAccess.make_dir_recursive_absolute(_dir)
	var known := _sizes
	_sizes = {}
	used = 0
	for id: String in DirAccess.get_files_at(_dir):
		if id.length() != 64:
			continue
		var size: int = known.get(id, -1)
		if size < 0:
			var file := FileAccess.open(_dir.path_join(id), FileAccess.READ)
			size = file.get_length() if file != null else 0
		_sizes[id] = size
		used += size
	measure()
	failed = ""


## Looks how much room the disk has. Call it before a number of put_bytes(), not
## from several threads.
func measure() -> void:
	_free = free_space()


## 0 when Godot cannot tell. A disk that is really full shows in put_bytes().
func free_space() -> int:
	var dir := DirAccess.open(_dir)
	return dir.get_space_left() if dir != null else 0


## Removes a damaged copy, so that it can be made again.
func forget(id: String) -> void:
	_lock.lock()
	if _sizes.has(id):
		used -= _sizes[id]
		_sizes.erase(id)
	_lock.unlock()
	DirAccess.remove_absolute(_dir.path_join(id))


func has(id: String) -> bool:
	_lock.lock()  # other threads may be adding
	var there := _sizes.has(id)
	_lock.unlock()
	return there


func size_of(id: String) -> int:
	_lock.lock()
	var size: int = _sizes.get(id, 0)
	_lock.unlock()
	return size


static func id_of(bytes: PackedByteArray) -> String:
	var hash := HashingContext.new()
	hash.start(HashingContext.HASH_SHA256)
	if not bytes.is_empty():
		hash.update(bytes)
	return hash.finish().hex_encode()


## Keeps a copy. Returns false, and says why in `failed`, when there is no room.
## over_limit: keep it even above the limit, as long as the disk has room (for a
## file that is about to be overwritten or deleted).
func put_bytes(id: String, bytes: PackedByteArray, compress: bool, over_limit: bool = false) -> bool:
	_lock.lock()
	_counter += 1
	var temp := _dir.path_join("%s.%d.%d.tmp" % [id.left(16), OS.get_process_id(), _counter])
	var there := _sizes.has(id)
	_lock.unlock()
	if there:
		return true
	var packed := bytes.compress(FileAccess.COMPRESSION_ZSTD) if compress and not bytes.is_empty() else PackedByteArray()
	var shorter := not packed.is_empty() and packed.size() < bytes.size()
	var size := HEADER + (packed.size() if shorter else bytes.size())
	# The room is taken before writing: other threads are writing as well.
	_lock.lock()
	var limit_reached := used + size > TOTAL_LIMIT and not over_limit
	var disk_full := _free > 0 and _free - size < FREE_AFTERWARDS
	if not limit_reached and not disk_full:
		_reserve(size)
	_lock.unlock()
	if limit_reached or disk_full:
		return _fail("limit" if limit_reached else "disk")
	var file := open_file(temp, FileAccess.WRITE)
	if file == null:
		return _fail("write", size)
	file.store_8("z".unicode_at(0) if shorter else "r".unicode_at(0))
	file.store_64(bytes.size())
	file.store_buffer(packed if shorter else bytes)
	var ok := file.get_error() == OK
	file.close()
	if ok:
		ok = _length(temp) == size
	# One thread at a time: while Windows puts a file in the place of another one,
	# there is none for a moment, and a second thread with the same content would
	# take that for a failure.
	_lock.lock()
	var faster := _sizes.has(id)  # another thread
	if ok and not faster:
		# Another editor may have made the same copy at this moment.
		ok = move(temp, _dir.path_join(id)) or FileAccess.file_exists(_dir.path_join(id))
	if faster:
		_reserve(-size)
	elif ok:
		_sizes[id] = size
	_lock.unlock()
	if faster or not ok:
		DirAccess.remove_absolute(temp)
	return true if faster or ok else _fail("write", size)


## A virus scanner or an indexer holds a file for a moment right after it was
## written, and Windows does not let anybody move or open it then. So these two
## try again for half a second.
## over: may it take the place of a file that is there? Somebody can save one while
## this waits.
static func move(from: String, to: String, over: bool = true) -> bool:
	for pause: int in PAUSES:
		OS.delay_msec(pause)
		if not over and FileAccess.file_exists(to):
			break
		if DirAccess.rename_absolute(from, to) == OK:
			return true
		if not FileAccess.file_exists(from):
			break
	return false


static func open_file(path: String, mode: FileAccess.ModeFlags) -> FileAccess:
	for pause: int in PAUSES:
		OS.delay_msec(pause)
		var file := FileAccess.open(path, mode)
		if file != null:
			return file
		if not DirAccess.dir_exists_absolute(path.get_base_dir()) or (mode != FileAccess.WRITE and not FileAccess.file_exists(path)):
			break
	return null


## -1 when it cannot be read. The file is closed here in so many words: Godot
## 4.4 and 4.5 keep a variable of an inner block until something else needs its
## place, and Windows does not rename a file that is open.
static func _length(path: String) -> int:
	var file := open_file(path, FileAccess.READ)
	if file == null:
		return -1
	var length := file.get_length()
	file.close()
	return length


func _reserve(size: int) -> void:
	used += size
	_free = maxi(_free - size, 1) if _free > 0 else 0


func _fail(why: String, reserved: int = 0) -> bool:
	_lock.lock()
	_reserve(-reserved)
	failed = why
	_lock.unlock()
	return false


## The content, or null when the copy is missing or damaged.
func get_bytes(id: String) -> Variant:
	var file := open_file(_dir.path_join(id), FileAccess.READ) if id.length() == 64 else null
	if file == null or file.get_length() < HEADER:
		return null
	var compressed := file.get_8() == "z".unicode_at(0)
	var length := file.get_64()
	if length < 0 or length > 4 * 1024 * 1024 * 1024:
		return null
	var bytes := file.get_buffer(file.get_length() - HEADER)
	if compressed:
		bytes = bytes.decompress(length, FileAccess.COMPRESSION_ZSTD)
	return bytes if bytes.size() == length and id_of(bytes) == id else null


## Removes every copy that is not in `keep` ({id: true}).
func keep_only(keep: Dictionary) -> void:
	for id: String in _sizes.keys():
		if not keep.has(id) and DirAccess.remove_absolute(_dir.path_join(id)) == OK:
			used -= _sizes[id]
			_sizes.erase(id)
	for name: String in DirAccess.get_files_at(_dir):
		if name.ends_with(".tmp"):
			DirAccess.remove_absolute(_dir.path_join(name))
	measure()


## Writes a whole file so that nobody ever sees half of it. Windows has no
## renaming onto an existing file, so for a moment there is only path + ".new";
## read_json() knows that name, for a crash in that moment.
static func write_text(path: String, text: String) -> bool:
	var temp := path + ".new"
	var file := open_file(temp, FileAccess.WRITE)
	if file == null:
		return false
	file.store_string(text)
	var ok := file.get_error() == OK
	file.close()
	if ok:
		ok = _length(temp) == text.to_utf8_buffer().size()
	if not ok:
		DirAccess.remove_absolute(temp)
		return false
	return move(temp, path)


static func read_json(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		path += ".new"
		if not FileAccess.file_exists(path):
			return {}
	var json := JSON.new()
	if json.parse(FileAccess.get_file_as_string(path)) != OK or not json.data is Dictionary:
		return {}
	return json.data
