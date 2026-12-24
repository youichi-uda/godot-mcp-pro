@tool
extends RefCounted

## Resource files (.tres and the like) that another program changes while the
## editor has them in memory. Godot writes every resource that is marked as edited
## together with any scene, from memory and without a word, and it marks resources
## with built-in parts already when it reads them. So the editor's content is
## remembered whenever it is the same as the file's. When the file is another one
## later, that tells whether the editor's version was changed, too:
## - it was not: the file's content is taken over (look with take)
## - it was: nothing is saved until somebody has chosen (blocking)
## - nobody can tell, because a script or shader that the resource uses is another one
##   by now, or the editor cannot take the file over: neither of the two. The editor
##   goes on with what it has, and the next answer says so (untold)
## Godot's own mark is only used the other way round: what has none is not written.

const EditedResources := preload("edited_resources.gd")
const KeptReferences := preload("kept_references.gd")

const BOTH := "both"  # changed in the editor and outside
const UNREADABLE := "unreadable"  # broken, or a merge that is not finished
const REFERENCES := "references"  # it names files that Godot cannot read (yet)
const _OLDER := "older"  # nobody changed it in the editor
const _LEFT := "left"  # the same, but the editor cannot take the file over. Godot does not write it, either
const _UNSURE := "unsure"  # its script or shader is another one now, and with that its content

## Resources seen for the first time are read once more from the disk. No longer
## than this with a tool that does not save; look_on() does the rest a little later.
const FIRST_LOOK_MSEC := 300
const FRAME_USEC := 200
## Larger files, mostly meshes, take too long to compare and are not watched.
const MAX_BYTES := 2 * 1024 * 1024

static var _notes := {}  # path -> [MD5 of the file, content that the editor made of it, {script or shader: what it was then}]. content: null when it was another one from the start, so edited before; "" when that is not known
static var _times := {}  # path -> [time of the file, true when it is old enough to tell a change by it]
static var _open := {}  # path -> {md5, content, why}: the file is another one than the editor's version
static var _again := {}  # path in _open, or without a content in _notes -> when look_on() looks at it again
static var _told := {}  # path -> MD5 of the file when untold() named it
static var _named := {}  # path -> true: an answer said that both versions were changed
static var _makers := {}  # script or shader -> what it is now, during one look
static var _wrote := {}  # path -> MD5 of what a tool of this editor wrote, until the next look
static var _unused := {}  # path -> [MD5, time] of the file while the editor did not have it in memory
static var _looked := 0.0  # when look() last went through all of them
static var _files := {}  # path -> true: all that could be loaded
static var _more := {}  # the same, those that Godot does not have in its list yet
static var _scenes := {}  # open scene -> time of its file when its dependencies were read
static var _listed := false
static var _shaders := {}  # path of a .gdshader or .gdshaderinc -> [time of the file, MD5 of its text, true when it is old enough to tell a change by the time] when the editor had the same text last; [] when it never had
static var _shader_order: Array = []  # the paths in _shaders
static var _next_shader := 0
static var _order: Array = []  # the paths in _files, for look_on()
static var _next := 0
static var _in_text: RegEx = null


## Call when the plugin starts, but not for reload_plugin: what is noted still holds.
static func forget_all() -> void:
	for all: Dictionary in [_notes, _times, _open, _again, _told, _named, _wrote, _unused, _files, _more, _scenes, _shaders]:
		all.clear()
	_listed = false
	_looked = 0.0


static func files_changed() -> void:
	_listed = false


## Looks at every resource file that the editor has in memory. take: gives the
## editor the content of those that only another program changed, and returns their
## paths. before_save: leaves none out, and does not trust the time of a file.
static func look(take: bool, before_save: bool = false) -> Array[String]:
	_list_files()
	_makers.clear()
	var taken: Array[String] = []
	var start := Time.get_ticks_msec()
	var now := Time.get_unix_time_from_system()
	var all := true
	for path: String in _files:
		if not before_save and not _times.has(path) and not _open.has(path) and Time.get_ticks_msec() - start > FIRST_LOOK_MSEC:
			all = false
			continue
		if _look_at(path, before_save) and take and _open[path]["why"] == _OLDER and _take(path):
			taken.append(path)
	if all:
		_looked = now
	return taken


## A few of them in every frame, so that also what a person opens, saves or edits
## is noted before something else happens to the file.
static func look_on() -> void:
	if not _listed:
		_list_files()
		return
	_look_at_shaders()
	if _order.size() != _files.size():
		_order = _files.keys()
	_makers.clear()
	var start := Time.get_ticks_usec()
	for i in _order.size():
		if Time.get_ticks_usec() - start > FRAME_USEC:
			return
		_next = (_next + 1) % _order.size()
		var path: String = _order[_next]
		var now := Time.get_ticks_msec()
		if now < _again.get(path, 0):
			continue
		# Another program may not have written all of it yet.
		if ResourceLoader.has_cached(path) and FileAccess.file_exists(path) and Time.get_unix_time_from_system() - FileAccess.get_modified_time(path) > 2.0:
			if _look_at(path):
				_again[path] = now + _pause(now)
			elif not _is_without_content(path):
				_again.erase(path)


## Godot marks a shader as not saved when it opens it in the shader editor, and writes
## it with the next scene, also when the tab is closed again. So the text that it had in
## common with the file is remembered.
static func _look_at_shaders() -> void:
	if _shader_order.size() != _shaders.size():
		_shader_order = _shaders.keys()
	var start := Time.get_ticks_usec()
	for i in _shader_order.size():
		if Time.get_ticks_usec() - start > FRAME_USEC:
			return
		_next_shader = (_next_shader + 1) % _shader_order.size()
		var path: String = _shader_order[_next_shader]
		if not ResourceLoader.has_cached(path) or not FileAccess.file_exists(path):
			continue
		var noted: Array = _shaders[path]
		# The time has whole seconds only, and the file may be written twice in one.
		if not noted.is_empty() and noted[0] == FileAccess.get_modified_time(path) and noted[2]:
			continue
		var text := FileAccess.get_file_as_string(path)
		if FileAccess.get_open_error() == OK and _plain(text) == _plain(str(ResourceLoader.load(path).get("code"))):
			note_shader(path, text)


## Call when the shader in the editor and its file have the same text.
static func note_shader(path: String, text: String) -> void:
	var time := FileAccess.get_modified_time(path)
	_shaders[path] = [time, _plain(text).md5_text(), Time.get_unix_time_from_system() - time > 2.0]


## The shaders without a tab in the shader editor (open: those with one) that only
## another program has changed: {path: text of the file}. One that a person typed into
## before the tab was closed is not among them: before Godot 4.5, that text is only here.
static func older_shaders(open: Dictionary) -> Dictionary:
	var out := {}
	for path: String in _shaders:
		if open.has(path) or _shaders[path].is_empty() or not ResourceLoader.has_cached(path) or not FileAccess.file_exists(path):
			continue
		var held := _plain(str(ResourceLoader.load(path).get("code")))
		if held.md5_text() != _shaders[path][1]:
			continue
		var text := FileAccess.get_file_as_string(path)
		if FileAccess.get_open_error() == OK and not (text.is_empty() and path.get_extension().to_lower() == "gdshader") and _plain(text) != held:
			out[path] = text
	return out


static func _plain(text: String) -> String:
	return text.replace("\r\n", "\n")


## Comparing a large one takes a while, and it can stay different for hours.
static func _pause(start: int) -> int:
	return maxi(1000, 50 * (Time.get_ticks_msec() - start))


## Call right after a save in the editor, when look() was right before it: what is
## different now was written by Godot.
static func note_saved() -> void:
	_makers.clear()
	for path: String in _files:
		if not _open.has(path) and ResourceLoader.has_cached(path) and FileAccess.file_exists(path) and not _is_as_seen(path):
			_note(path, FileAccess.get_md5(path), EditedResources.content(ResourceLoader.load(path)))


## The paths of those that the editor has loaded.
static func in_memory() -> Array:
	_list_files()
	return _files.keys().filter(func(path: String) -> bool: return ResourceLoader.has_cached(path) and FileAccess.file_exists(path))


## What Godot would write over a change from outside with the next save: {path: why}
static func blocking() -> Dictionary:
	var out := {}
	for path: String in _open:
		if _open[path]["why"] in [BOTH, UNREADABLE, REFERENCES] and ResourceLoader.has_cached(path) and _may_be_written(path):
			out[path] = _open[path]["why"]
	return out


## The same for one who has chosen a version. take: also those where nobody can tell,
## and what was changed in the editor and has no mark, so that Godot would not write
## it. Else that only when it was named before: nobody chooses for a file unseen.
static func chosen(take: bool) -> Dictionary:
	var out := blocking()
	for path: String in _open:
		if ResourceLoader.has_cached(path) and _open[path]["why"] in ([BOTH, _UNSURE] if take else [BOTH]) and (take or _named.has(path)):
			out[path] = _open[path]["why"]
	return out


static func note_named_in_answer(paths: Array) -> void:
	for path: String in paths:
		_named[path] = true


static func was_named(path: String) -> bool:
	return _named.has(path)


## Those that the editor has in another version than the file and that stop nothing,
## each one once.
static func untold() -> Array[String]:
	var out: Array[String] = []
	for path: String in _open:
		if _open[path]["why"] in [_LEFT, _UNSURE] and _told.get(path) != _open[path]["md5"]:
			_told[path] = _open[path]["md5"]
			out.append(path)
	return out


static func _may_be_written(path: String) -> bool:
	var used := ResourceLoader.load(path)
	if EditorInterface.has_method("is_object_edited"):
		return EditedResources.may_be_edited(used)
	# Godot before 4.6 does not tell. But what nobody changed has a mark only for its parts.
	return EditedResources.has_parts(used) or was_edited(path, used) != false


## Makes the editor's version what the file is, whatever it was. False when Godot
## cannot do that.
static func take_file(path: String) -> bool:
	return _open.has(path) and not _open[path]["why"] in [UNREADABLE, REFERENCES] and _take(path)


## Call when a tool wrote the file itself, and the editor may not have it in memory
## or still have the older content.
static func note_tool_wrote(path: String) -> void:
	_wrote[path] = FileAccess.get_md5(path)


static func is_as_tool_wrote(path: String) -> bool:
	return _wrote.has(path) and _wrote[path] == FileAccess.get_md5(path)


## Call after the editor's version was written over the file.
static func note_written(path: String) -> void:
	_makers.clear()
	_note(path, FileAccess.get_md5(path), EditedResources.content(ResourceLoader.load(path)))


## Was the resource changed in the editor since it was the same as its file?
## null: that is not known.
static func was_edited(path: String, used: Resource) -> Variant:
	_makers.clear()
	var note: Variant = _notes.get(path)
	if note == null or note[1] is String or not _has_same_makers(path):
		return null
	return note[1] == null or note[1] != EditedResources.content(used)


## Is the file another one than the last that the editor's version was compared
## with? null: it never was, or its script or shader was another one then.
static func was_changed_outside(path: String) -> Variant:
	var note: Variant = _notes.get(path)
	if note == null:
		return null
	_makers.clear()
	if note[0] != FileAccess.get_md5(path):
		return true
	return null if note[1] is String or not _has_same_makers(path) else false


## Files that a tool is told to use can be new, and Godot does not list them yet.
static func note_named(params: Dictionary) -> void:
	if _in_text == null:
		_in_text = RegEx.create_from_string("res://[^\"'\\\\<>|?*\\n]+?\\.(?:%s)\\b" % "|".join(PackedStringArray(EditedResources.EXTENSIONS)))
	for hit in _in_text.search_all(str(params)):
		var path := hit.get_string()
		if not _files.has(path):
			_more[path] = true
			_files[path] = true
		# A script can load and change it in one go.
		if not ResourceLoader.has_cached(path):
			_note_unused(path, true)


# ── One file ─────────────────────────────────────────────────────────────────

static func _is_as_seen(path: String) -> bool:
	var seen: Variant = _times.get(path)
	return seen != null and seen[1] and seen[0] == FileAccess.get_modified_time(path)


static func _is_without_content(path: String) -> bool:
	return _notes.has(path) and not _notes[path][1] is int


## makers: only when they are known already.
static func _note(path: String, md5: String, content: Variant, makers: Variant = null) -> void:
	_open.erase(path)
	_named.erase(path)
	_unused.erase(path)
	if _wrote.get(path) != md5:
		_wrote.erase(path)
	if md5.is_empty():
		_times.erase(path)  # another program holds it for a moment
		return
	if makers == null:
		makers = {}
		for maker: Resource in EditedResources.makers(ResourceLoader.load(path)):
			makers[maker.resource_path] = _maker_now(maker.resource_path)
	_notes[path] = [md5, content, makers]
	var time := FileAccess.get_modified_time(path)
	# Times are whole seconds: a second change can have the same one.
	_times[path] = [time, Time.get_unix_time_from_system() - time > 2.0]


## Is the file another one than the editor's version? Then _open says why.
static func _look_at(path: String, sure: bool = false) -> bool:
	if not ResourceLoader.has_cached(path):
		if _notes.erase(path) or _unused.has(path):
			_note_unused(path)
		_times.erase(path)
		_open.erase(path)
		return false
	if not FileAccess.file_exists(path):
		_open.erase(path)  # nothing there that could be lost
		return false
	var note: Variant = _notes.get(path)
	var same_makers := note == null or _has_same_makers(path)
	if not sure and same_makers and not _open.has(path) and _is_as_seen(path) and (not _is_without_content(path) or Time.get_ticks_msec() < _again.get(path, 0)):
		return false
	if not _notes.has(path) and _is_large(path):
		_times[path] = [FileAccess.get_modified_time(path), true]
		return false
	var md5 := FileAccess.get_md5(path)
	if md5.is_empty():
		return _open.has(path)
	if note != null and note[0] == md5 and note[1] is int and same_makers:
		_note(path, md5, note[1], note[2])
		return false
	var start := Time.get_ticks_msec()
	var used := ResourceLoader.load(path)
	var content := EditedResources.content(used)
	var before: Dictionary = _open.get(path, {})
	if not before.is_empty() and before["md5"] == md5 and before["content"] == content and before["why"] in [BOTH, UNREADABLE, _OLDER]:
		return true
	var on_disk := ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE)
	var why := UNREADABLE
	if on_disk != null:
		var whole := EditedResources.has_all_of(path, on_disk)
		var same := EditedResources.content(on_disk) == content
		if same and (whole or note == null or note[0] == md5):
			_note(path, md5, content)
			return false
		if note[0] == md5 if note != null else not _open.has(path) and _is_older_than_the_load(path):
			# Nobody wrote the file since the editor read it: changed in the editor
			# before anybody looked, or a script of its own changes it all the time.
			# With another script than before nobody can tell.
			_note(path, md5, null if note == null or (same_makers and not note[1] is String) else "")
			_again[path] = start + _pause(start)
			return false
		if not missing_references(path, on_disk).is_empty():
			why = REFERENCES
		elif note != null and (note[1] is String or not same_makers):
			why = _UNSURE
		elif note != null:
			# The same as far as the older script can tell: no two versions to choose from.
			why = _OLDER if note[1] is int and note[1] == content else _UNSURE if same else BOTH
		else:
			why = BOTH if EditedResources.may_be_edited(used) else _OLDER
		if why == _OLDER and not whole:
			why = _LEFT
	_open[path] = {"md5": md5, "content": content, "why": why}
	if why == _LEFT and before.get("why") != _LEFT:
		EditedResources.take_marks_off(used)
	return true


static func _has_same_makers(path: String) -> bool:
	var then: Dictionary = _notes[path][2]
	for maker: String in then:
		if _maker_now(maker) != then[maker]:
			return false
	return true


## What a script or shader gives to the resources that use it, as a number.
static func _maker_now(path: String) -> int:
	if not _makers.has(path):
		_makers[path] = EditedResources.fields_of(ResourceLoader.load(path)) if ResourceLoader.has_cached(path) else 0
	return _makers[path]


## Is the file still what it was when the editor did not have it in memory yet?
static func _is_older_than_the_load(path: String) -> bool:
	if _unused.has(path):
		# Not the time as well: many programs write a file again with the same content.
		return _unused[path][0] == FileAccess.get_md5(path)
	# Times are whole seconds.
	return FileAccess.get_modified_time(path) + 1.0 <= maxf(_looked, Time.get_unix_time_from_system() - Time.get_ticks_msec() / 1000.0)


static func _note_unused(path: String, sure: bool = false) -> void:
	if not FileAccess.file_exists(path):
		return
	var time := FileAccess.get_modified_time(path)
	if sure or not _unused.has(path) or _unused[path][1] != time:
		# Times are whole seconds: one of just now is not kept, to look once more.
		_unused[path] = [FileAccess.get_md5(path), time if Time.get_unix_time_from_system() - time > 2.0 else -1]


static func _is_large(path: String) -> bool:
	var file := FileAccess.open(path, FileAccess.READ)
	return file != null and file.get_length() > MAX_BYTES


static func _take(path: String) -> bool:
	var used := ResourceLoader.load(path)
	var on_disk := ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE)
	if on_disk == null:
		_open[path]["why"] = UNREADABLE
		return false
	if not EditedResources.has_all_of(path, on_disk) or not take_content(used, on_disk):
		_open[path]["why"] = _LEFT
		EditedResources.take_marks_off(used)
		return false
	if EditorInterface.has_method("set_object_edited"):
		EditorInterface.call("set_object_edited", used, false)
	note_written(path)
	return true


## The files that this file names and that cannot be read, so that `held`, which
## was made from it, has nothing in their place.
static func missing_references(path: String, held: Resource) -> Array:
	return KeptReferences.lost(path, held).filter(func(target: String) -> bool:
		return not FileAccess.file_exists(target) or not ResourceLoader.exists(target) or ResourceLoader.load(target) == null)


# ── Which files ──────────────────────────────────────────────────────────────

static func _list_files() -> void:
	if not _listed:
		_listed = true
		_files.clear()
		_order.clear()
		_shader_order.clear()
		for path: String in _shaders.keys():
			# Git and text editors take a file away for a moment when they write it.
			if not FileAccess.file_exists(path) and not ResourceLoader.has_cached(path):
				_shaders.erase(path)
		var todo: Array = [EditorInterface.get_resource_filesystem().get_filesystem()]
		while not todo.is_empty():
			var folder: EditorFileSystemDirectory = todo.pop_back()
			if folder == null:
				continue
			for i in folder.get_subdir_count():
				todo.append(folder.get_subdir(i))
			for i in folder.get_file_count():
				if EditedResources.is_one(folder.get_file(i)):
					_files[folder.get_file_path(i)] = true
				elif folder.get_file(i).get_extension().to_lower() in ["gdshader", "gdshaderinc"] and not _shaders.has(folder.get_file_path(i)):
					_shaders[folder.get_file_path(i)] = []
		for path: String in _more.keys():
			if _files.has(path):
				_more.erase(path)
		_files.merge(_more)
	# What the open scenes use can be newer than Godot's list.
	var open_now := EditorInterface.get_open_scenes()
	for scene: String in _scenes.keys():
		if not scene in open_now:
			_scenes.erase(scene)
	for scene in open_now:
		var time := FileAccess.get_modified_time(scene) if FileAccess.file_exists(scene) else 0
		if _scenes.get(scene, -1) != time:
			_scenes[scene] = time
			_note_dependencies(scene)


static func _note_dependencies(scene: String) -> void:
	var todo: Array = [scene]
	var seen := {}
	while not todo.is_empty():
		var one: String = todo.pop_back()
		if seen.has(one) or not FileAccess.file_exists(one):
			continue
		seen[one] = true
		for dependency in ResourceLoader.get_dependencies(one):
			var path := KeptReferences.target_of(dependency)
			if EditedResources.is_one(path):
				if not _files.has(path):
					_more[path] = true
					_files[path] = true
				todo.append(path)
			elif path.get_extension().to_lower() in ["tscn", "scn"]:
				todo.append(path)


# ── Contents ─────────────────────────────────────────────────────────────────

## Would the files of both be the same? Unlike same_content() it also tells one part
## that is used twice from two equal ones.
static func is_same(a: Resource, b: Resource) -> bool:
	return EditedResources.content(a) == EditedResources.content(b)


## Do two resources hold the same? Parts with a file of their own count by path.
static func same_content(a: Variant, b: Variant, depth := 0) -> bool:
	if typeof(a) != typeof(b):
		return false
	if a is Object or b is Object:
		if a == b or depth > 12:
			return true
		if not (a is Resource and b is Resource) or a.get_class() != b.get_class():
			return false
		if depth > 0 and not a.resource_path.is_empty() and not a.resource_path.contains("::"):
			return a.resource_path == b.resource_path
		# The items of a Theme, for example, are properties that come and go.
		var properties := stored_properties(a)
		if not _same_names(properties, stored_properties(b)):
			return false
		for property in properties:
			if not same_content(a.get(property), b.get(property), depth + 1):
				return false
		return true
	if a is Array:
		if a.size() != b.size():
			return false
		for i in a.size():
			if not same_content(a[i], b[i], depth + 1):
				return false
		return true
	if a is Dictionary:
		return a.size() == b.size() and a.keys().all(func(key: Variant) -> bool: return b.has(key) and same_content(a[key], b[key], depth + 1))
	return a == b


static func stored_properties(resource: Resource) -> PackedStringArray:
	var out: PackedStringArray = []
	for info in resource.get_property_list():
		if info["usage"] & PROPERTY_USAGE_STORAGE and not info["name"] in ["resource_path", "resource_scene_unique_id"]:
			out.append(info["name"])
	return out


static func _same_names(a: PackedStringArray, b: PackedStringArray) -> bool:
	var x := a.duplicate()
	var y := b.duplicate()
	x.sort()
	y.sort()
	return x == y


## Gives the resource that is in use the content of another one, as Godot does
## when a file has changed: whatever uses it shows the new content. False, and
## nothing changed, when this kind of resource cannot be made the same.
static func take_content(used: Resource, from: Resource) -> bool:
	if used.get_class() != from.get_class():
		return false
	# A TileSet or a state machine does not take a part under a name that it has
	# already. Then it starts empty, as when Godot reads the file again.
	for empty: bool in [false, true]:
		var trial := used.duplicate()
		# The source of a TileSet belongs to one TileSet only: the trial would take
		# it out of `from`.
		var parts := from.duplicate()
		if trial == null or parts == null:
			return false
		_copy_content(trial, parts, empty)
		if same_content(trial, from):
			_copy_content(used, from, empty)
			return true
	return false


static func _copy_content(to: Resource, from: Resource, empty: bool) -> void:
	if to.get_script() != from.get_script():
		to.set_script(from.get_script())
	var wanted := stored_properties(from)
	if empty or not _same_names(stored_properties(to), wanted):
		# Properties that the other one does not have: start empty.
		if to is Theme:
			(to as Theme).clear()
		elif to.has_method("reset_state"):
			to.call("reset_state")
	for property in wanted:
		if property != "script":
			to.set(property, from.get(property))
	to.emit_changed()
