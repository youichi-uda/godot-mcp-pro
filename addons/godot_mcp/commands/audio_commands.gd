@tool
extends "res://addons/godot_mcp/commands/base_command.gd"

const PropertyParser := preload("res://addons/godot_mcp/utils/property_parser.gd")


func get_commands() -> Dictionary:
	return {
		"get_audio_bus_layout": _get_audio_bus_layout,
		"add_audio_bus": _add_audio_bus,
		"set_audio_bus": _set_audio_bus,
		"add_audio_bus_effect": _add_audio_bus_effect,
		"add_audio_player": _add_audio_player,
		"get_audio_info": _get_audio_info,
	}


func _get_audio_bus_layout(_params: Dictionary) -> Dictionary:
	var buses: Array[Dictionary] = []
	for i in range(AudioServer.bus_count):
		var bus_data := {
			"index": i,
			"name": AudioServer.get_bus_name(i),
			"volume_db": AudioServer.get_bus_volume_db(i),
			"solo": AudioServer.is_bus_solo(i),
			"mute": AudioServer.is_bus_mute(i),
			"bypass_effects": AudioServer.is_bus_bypassing_effects(i),
			"send": AudioServer.get_bus_send(i),
			"effects": [],
		}
		var effects: Array[Dictionary] = []
		for j in range(AudioServer.get_bus_effect_count(i)):
			var effect := AudioServer.get_bus_effect(i, j)
			var effect_data := {
				"index": j,
				"type": effect.get_class(),
				"enabled": AudioServer.is_bus_effect_enabled(i, j),
			}
			# Include effect-specific parameters
			effect_data["params"] = _get_effect_params(effect)
			effects.append(effect_data)
		bus_data["effects"] = effects
		buses.append(bus_data)
	return success({"bus_count": AudioServer.bus_count, "buses": buses})


func _get_effect_params(effect: AudioEffect) -> Dictionary:
	var params := {}
	if effect is AudioEffectReverb:
		var rev := effect as AudioEffectReverb
		params = {"room_size": rev.room_size, "damping": rev.damping, "wet": rev.wet, "dry": rev.dry, "spread": rev.spread}
	elif effect is AudioEffectDelay:
		var d := effect as AudioEffectDelay
		params = {"tap1_active": d.tap1_active, "tap1_delay_ms": d.tap1_delay_ms, "tap1_level_db": d.tap1_level_db, "tap2_active": d.tap2_active, "tap2_delay_ms": d.tap2_delay_ms, "tap2_level_db": d.tap2_level_db}
	elif effect is AudioEffectCompressor:
		var c := effect as AudioEffectCompressor
		params = {"threshold": c.threshold, "ratio": c.ratio, "attack_us": c.attack_us, "release_ms": c.release_ms, "gain": c.gain, "mix": c.mix, "sidechain": c.sidechain}
	elif effect is AudioEffectLimiter:
		var l := effect as AudioEffectLimiter
		params = {"ceiling_db": l.ceiling_db, "threshold_db": l.threshold_db, "soft_clip_db": l.soft_clip_db, "soft_clip_ratio": l.soft_clip_ratio}
	elif effect is AudioEffectDistortion:
		var dist := effect as AudioEffectDistortion
		params = {"mode": dist.mode, "pre_gain": dist.pre_gain, "post_gain": dist.post_gain, "keep_hf_hz": dist.keep_hf_hz, "drive": dist.drive}
	elif effect is AudioEffectChorus:
		var ch := effect as AudioEffectChorus
		params = {"voice_count": ch.voice_count, "dry": ch.dry, "wet": ch.wet}
	elif effect is AudioEffectPhaser:
		var ph := effect as AudioEffectPhaser
		params = {"range_min_hz": ph.range_min_hz, "range_max_hz": ph.range_max_hz, "rate_hz": ph.rate_hz, "feedback": ph.feedback, "depth": ph.depth}
	elif effect is AudioEffectFilter:
		# Covers LowPassFilter, HighPassFilter, BandPassFilter, etc.
		var f := effect as AudioEffectFilter
		params = {"cutoff_hz": f.cutoff_hz, "resonance": f.resonance, "gain": f.gain, "db": f.db}
	elif effect is AudioEffectAmplify:
		var a := effect as AudioEffectAmplify
		params = {"volume_db": a.volume_db}
	else:
		for entry: Dictionary in effect.get_property_list():
			if entry["usage"] & PROPERTY_USAGE_EDITOR and entry["usage"] & PROPERTY_USAGE_STORAGE and not entry["name"].begins_with("resource_"):
				params[entry["name"]] = effect.get(entry["name"])
	return params


func _bus_names() -> Array:
	return range(AudioServer.bus_count).map(func(i: int) -> String: return AudioServer.get_bus_name(i))


## The layout file when its content and the editor's buses were last the same.
var _layout_md5 := ""


func _ready() -> void:
	_remember_layout.call_deferred()


func _remember_layout() -> void:
	var path := _layout_path()
	if not path.is_empty() and FileAccess.file_exists(path):
		_holds_our_buses(path, _load_layout(path))


## null when the file is no bus layout, or is damaged.
func _load_layout(path: String) -> AudioBusLayout:
	return ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE) as AudioBusLayout


## Does saving lose nothing? The file is what the editor has, or has not changed
## since it was.
func _holds_our_buses(path: String, layout: AudioBusLayout) -> bool:
	var md5 := FileAccess.get_md5(path)
	if layout != null and same_content(AudioServer.generate_bus_layout(), layout):
		_layout_md5 = md5
	return md5 == _layout_md5


func _layout_path() -> String:
	return file_of_setting("audio/buses/default_bus_layout", "res://default_bus_layout.tres")


## Call before a bus is changed. The game gets the buses only through the layout
## file, which is written as a whole: refuse when it cannot be written, or has
## buses that this editor does not know (Git brought them, for example).
func _guard_layout() -> Dictionary:
	var path := _layout_path()
	if path.is_empty():
		return error_not_found("The bus layout file '%s' (project setting audio/buses/default_bus_layout)" % ProjectSettings.get_setting("audio/buses/default_bus_layout", ""), "Set it to a file, for example res://default_bus_layout.tres, with set_project_setting.")
	var blocked := guard_writable(path)
	if not blocked.is_empty():
		return blocked
	if not FileAccess.file_exists(path):
		return _save_pending(path, AudioBusLayout.new())
	var layout := _load_layout(path)
	if layout == null:
		return error_conflict("Nothing was changed. '%s' cannot be read as an audio bus layout, and saving would replace it." % path, {
			"suggestion": "Repair the file or get it back from version control. If it is not wanted, delete it, or set audio/buses/default_bus_layout to another file with set_project_setting.",
		})
	var known := _bus_names()
	var unknown := _names_in_layout(layout).filter(func(bus: String) -> bool: return not bus in known)
	if unknown.is_empty() and _holds_our_buses(path, layout):
		return _save_pending(path, layout)
	var what := "has other values than the buses in the editor (another program changed the file, or a script the buses)" if unknown.is_empty() else "has buses that the editor does not: %s" % ", ".join(unknown)
	return error_conflict("Nothing was changed. '%s' %s. Saving would drop them." % [path, what], {
		"suggestion": "To take them over, run in execute_editor_script: AudioServer.set_bus_layout(ResourceLoader.load(\"%s\", \"\", ResourceLoader.CACHE_MODE_IGNORE)); AudioServer.bus_layout_changed.emit(). If they are not wanted, delete the file." % path,
	})


## The buses may have been changed in the Audio panel and not be saved (Godot does
## it 0.8 seconds later, 4.8 not at all by itself). The tool saves them with its own
## change, so they are saved alone first: then a checkpoint has the user's values.
func _save_pending(path: String, saved: AudioBusLayout) -> Dictionary:
	var pending := not same_content(AudioServer.generate_bus_layout(), saved)
	var is_new := not pending and not FileAccess.file_exists(path)
	if pending:
		var failed := _save_layout()
		if not failed.is_empty():
			return failed
	var checkpoints: Variant = get_parent().get("checkpoints")
	var why: String = checkpoints.keep_for_person(path) if checkpoints != null else ""
	if not why.is_empty():
		return error_conflict("The buses had changes that were not saved. Those are in '%s' now, but your change was not made, because it could not be undone later: %s" % [path, why], {"suggestion": "Tell the user, then try again."})
	# Copying takes a moment, also when nothing was pending.
	if FileAccess.file_exists(path) if is_new else FileAccess.get_md5(path) != _layout_md5:
		return error_conflict("Another program wrote '%s' just now. Your change was not made." % path, {"suggestion": "Look at the buses with get_audio_bus_layout and at the file, then try again."})
	return {}


func _names_in_layout(layout: AudioBusLayout) -> Array:
	var names: Array = ["Master"]
	for i in range(1, 1000):
		var bus_name: Variant = layout.get("bus/%d/name" % i)
		if bus_name == null:
			break
		names.append(str(bus_name))
	return names


## Writes the buses to the layout file, as Godot's Audio panel does: {} or an error.
func _save_layout() -> Dictionary:
	# Godot tells the Audio panel about new buses and names only: its sliders and
	# buttons would go on showing the old values.
	AudioServer.bus_layout_changed.emit()
	var path := _layout_path()
	var failed := save_resource_checked(AudioServer.generate_bus_layout(), path)
	if failed.is_empty():
		var saved := _load_layout(path)
		if saved == null or _names_in_layout(saved) != _bus_names():
			failed = error_internal("'%s' does not hold the buses after saving" % path)
		else:
			_layout_md5 = FileAccess.get_md5(path)
	if not failed.is_empty():
		failed["error"]["message"] = "The change is in the editor only, the game will not have it. " + failed["error"]["message"]
		return failed
	take_in_file(path)
	return {}


const _BUS_PROPERTIES: Array[String] = ["bus", "audio_bus_name", "reverb_bus_name"]
const _BUS_CLASSES: Array[String] = ["AudioStreamPlayer", "AudioStreamPlayer2D", "AudioStreamPlayer3D", "VideoStreamPlayer", "Area2D", "Area3D"]


## The nodes of the open scene that play on this bus: [node, property]. To be asked
## before the bus goes: for a name that no bus has, Godot answers "Master".
func _nodes_on_bus(bus: String) -> Array:
	var out: Array = []
	var root := get_edited_root()
	if root == null:
		return out
	for node: Node in [root] + root.find_children("*", "", true, false):
		if node != root and node.owner != root and not (node.owner != null and root.is_editable_instance(node.owner)):
			continue
		if not _BUS_CLASSES.any(func(type: String) -> bool: return node.is_class(type)):
			continue  # a script may have a "bus" of its own
		for property in _BUS_PROPERTIES:
			if property in node and str(node.get(property)) == bus:
				out.append([node, property])
	return out


## Scenes, resources and scripts with the name of a bus in them.
## too_large: takes those that were not looked at.
func _files_naming_bus(bus: String, too_large: Array) -> Array[String]:
	var out: Array[String] = []
	var property := RegEx.create_from_string("(?m)^(?:%s) = &?\"%s\"" % ["|".join(_BUS_PROPERTIES), RegEx.create_from_string("([\\\\.^$|?*+()\\[\\]{}])").sub(bus, "\\$1", true)])
	var folders: Array[String] = ["res://"]
	var pause_at := Time.get_ticks_msec() + 50
	while not folders.is_empty():
		var folder: String = folders.pop_back()
		if FileAccess.file_exists(folder.path_join(".gdignore")):
			continue
		if Time.get_ticks_msec() > pause_at:
			await get_tree().process_frame
			pause_at = Time.get_ticks_msec() + 50
		for sub in DirAccess.get_directories_at(folder):
			if not sub.begins_with(".") and not (folder == "res://" and sub == "addons"):
				folders.append(folder.path_join(sub))
		for file in DirAccess.get_files_at(folder):
			var path := folder.path_join(file)
			if not file.get_extension().to_lower() in ["tscn", "tres", "gd", "cs"]:
				continue
			if _is_large(path):
				too_large.append(path)
				continue
			match file.get_extension().to_lower():
				"tscn", "tres":
					if property.search(FileAccess.get_file_as_string(path)) != null:
						out.append(path)
				"gd", "cs":
					var text := FileAccess.get_file_as_string(path)
					if text.contains("\"%s\"" % bus) or text.contains("'%s'" % bus):
						out.append(path)
	return out


func _is_large(path: String) -> bool:
	var file := FileAccess.open(path, FileAccess.READ)
	return file == null or file.get_length() > 8 * 1024 * 1024


## For a node. Godot does not write a bus that does not exist into the scene file.
func _missing_bus_on_node(bus: String) -> String:
	return "There is no bus '%s'. Add it (add_audio_bus) before the scene is saved: Godot leaves the name of a missing bus out of the file, and the sound then goes to Master also when the bus is made later. Buses: %s" % [bus, ", ".join(_bus_names())]


func _missing_bus_warning(bus: String) -> String:
	return "There is no bus '%s' yet: the sound goes to Master until one with this name exists. Buses: %s" % [bus, ", ".join(_bus_names())]


func _add_audio_bus(params: Dictionary) -> Dictionary:
	var result := require_string(params, "name")
	if result[1] != null:
		return result[1]
	var bus_name: String = result[0]

	# Check if bus name already exists
	for i in range(AudioServer.bus_count):
		if AudioServer.get_bus_name(i) == bus_name:
			return error_invalid_params("Audio bus '%s' already exists at index %d" % [bus_name, i])

	var at_position: int = optional_int(params, "at_position", -1)
	if at_position == 0 or at_position > AudioServer.bus_count:
		return error_invalid_params("Nothing was added. 'at_position' must be 1 to %d (0 is always Master), or -1 for the end" % AudioServer.bus_count)
	var blocked := _guard_layout()
	if not blocked.is_empty():
		return blocked
	AudioServer.add_bus(at_position)

	var idx: int = AudioServer.bus_count - 1 if at_position < 0 else at_position
	AudioServer.set_bus_name(idx, bus_name)

	if params.has("volume_db"):
		AudioServer.set_bus_volume_db(idx, optional_float(params, "volume_db"))

	var send: String = optional_string(params, "send", "")
	if not send.is_empty():
		AudioServer.set_bus_send(idx, send)

	if params.has("solo"):
		AudioServer.set_bus_solo(idx, optional_bool(params, "solo"))

	if params.has("mute"):
		AudioServer.set_bus_mute(idx, optional_bool(params, "mute"))

	var failed := _save_layout()
	if not failed.is_empty():
		return failed
	var out := {"name": bus_name, "index": idx, "bus_count": AudioServer.bus_count, "saved_to": _layout_path()}
	if not send.is_empty() and not send in _bus_names():
		out["warning"] = _missing_bus_warning(send)
	return success(out)


func _set_audio_bus(params: Dictionary) -> Dictionary:
	var result := require_string(params, "name")
	if result[1] != null:
		return result[1]
	var bus_name: String = result[0]

	var idx := AudioServer.get_bus_index(bus_name)
	if idx < 0:
		return error_not_found("Audio bus '%s'" % bus_name)

	if params.has("rename"):
		var wanted := str(params["rename"])
		if wanted.strip_edges().is_empty():
			return error_invalid_params("Nothing was changed. 'rename' is empty")
		if wanted != bus_name and idx == 0:
			return error_invalid_params("Nothing was changed. Godot does not let Master have another name")
		if wanted != bus_name and wanted in _bus_names():
			return error_invalid_params("Nothing was changed. Another bus is called '%s'" % wanted)
	if not ["volume_db", "solo", "mute", "bypass_effects", "rename"].any(func(key: String) -> bool: return params.has(key)) and optional_string(params, "send", "").is_empty():
		return error_invalid_params("Nothing to change: give volume_db, solo, mute, bypass_effects, send or rename")
	var blocked := _guard_layout()
	if not blocked.is_empty():
		return blocked

	var changes := 0
	var old := {
		"volume_db": snappedf(AudioServer.get_bus_volume_db(idx), 0.0001),
		"solo": AudioServer.is_bus_solo(idx),
		"mute": AudioServer.is_bus_mute(idx),
		"bypass_effects": AudioServer.is_bus_bypassing_effects(idx),
		"send": str(AudioServer.get_bus_send(idx)),
		"rename": bus_name,
	}
	for key: String in old.keys():
		if not params.has(key):
			old.erase(key)

	if params.has("volume_db"):
		AudioServer.set_bus_volume_db(idx, optional_float(params, "volume_db"))
		changes += 1

	if params.has("solo"):
		AudioServer.set_bus_solo(idx, optional_bool(params, "solo"))
		changes += 1

	if params.has("mute"):
		AudioServer.set_bus_mute(idx, optional_bool(params, "mute"))
		changes += 1

	if params.has("bypass_effects"):
		AudioServer.set_bus_bypass_effects(idx, optional_bool(params, "bypass_effects"))
		changes += 1

	var send: String = optional_string(params, "send", "")
	if not send.is_empty():
		AudioServer.set_bus_send(idx, send)
		changes += 1

	var players: Array = []
	var old_name := bus_name
	var waiting := range(AudioServer.bus_count).filter(func(i: int) -> bool: return i != idx and str(AudioServer.get_bus_send(i)) == str(params.get("rename", bus_name)))
	if params.has("rename"):
		var new_name: String = str(params["rename"])
		if new_name != bus_name:
			players = _nodes_on_bus(bus_name)
		AudioServer.set_bus_name(idx, new_name)
		# The buses that send here go on doing so, as in Godot's Audio panel.
		for i in range(AudioServer.bus_count):
			if AudioServer.get_bus_send(i) == bus_name:
				AudioServer.set_bus_send(i, new_name)
		bus_name = new_name
		changes += 1

	var failed := _save_layout()
	if not failed.is_empty():
		return failed
	var out := {"name": bus_name, "index": idx, "changes": changes, "saved_to": _layout_path(), "old": old,
		"undo": "Not in Ctrl+Z. To go back, call set_audio_bus with the values in old."}
	if bus_name != old_name and not waiting.is_empty():
		var names := ", ".join(PackedStringArray(waiting.map(func(i: int) -> String: return "'%s'" % AudioServer.get_bus_name(i))))
		out["undo"] += " Then set send of %s to '%s' again: that name was there before this bus had it, so the sound of them goes through this one now." % [names, bus_name]
	if bus_name != old_name:
		# A player on a bus that is gone loses its bus when its scene is saved.
		for one: Array in players:
			(one[0] as Node).set(one[1], StringName(bus_name))
		if not players.is_empty():
			mark_current_scene_unsaved()
			out["nodes_changed"] = players.map(func(one: Array) -> String: return str(get_edited_root().get_path_to(one[0])))
			out["note"] = "The nodes of the open scene that were on '%s' are on '%s' now. Save the scene (save_scene)." % [old_name, bus_name]
		var here := normalize_project_path(get_edited_root().scene_file_path) if get_edited_root() != null else ""
		var too_large: Array = []
		var others := (await _files_naming_bus(old_name, too_large)).filter(func(path: String) -> bool: return path != here)
		if not others.is_empty():
			out["still_named_in"] = others.slice(0, 30)
			out["warning"] = "%d other file%s still name%s the bus '%s'. Change them before their scenes are opened and saved, because Godot then drops the name and the sound goes to Master: cross_scene_set_property for scenes, edit_script for scripts." % [others.size(), "" if others.size() == 1 else "s", "s" if others.size() == 1 else "", old_name]
		if not too_large.is_empty():
			out["not_looked_at"] = too_large.slice(0, 30)
			out["warning"] = " ".join(PackedStringArray([out.get("warning", ""), "Files over 8 MB were not looked at, see not_looked_at: they may still name '%s'." % old_name])).strip_edges()
	if not send.is_empty() and not send in _bus_names():
		out["warning"] = " ".join(PackedStringArray([out.get("warning", ""), _missing_bus_warning(send)])).strip_edges()
	return success(out)


func _add_audio_bus_effect(params: Dictionary) -> Dictionary:
	var result := require_string(params, "bus")
	if result[1] != null:
		return result[1]
	var bus_name: String = result[0]

	var result2 := require_string(params, "effect_type")
	if result2[1] != null:
		return result2[1]
	var effect_type: String = result2[0]

	var bus_idx := AudioServer.get_bus_index(bus_name)
	if bus_idx < 0:
		return error_not_found("Audio bus '%s'" % bus_name)

	var effect: AudioEffect = null
	var effect_params: Dictionary = params.get("params", {}) if params.has("params") else {}

	match effect_type.to_lower():
		"reverb": effect = AudioEffectReverb.new()
		"chorus": effect = AudioEffectChorus.new()
		"delay": effect = AudioEffectDelay.new()
		"compressor": effect = AudioEffectCompressor.new()
		"limiter": effect = AudioEffectLimiter.new()
		"phaser": effect = AudioEffectPhaser.new()
		"distortion": effect = AudioEffectDistortion.new()
		"lowpassfilter", "lowpass": effect = AudioEffectLowPassFilter.new()
		"highpassfilter", "highpass": effect = AudioEffectHighPassFilter.new()
		"bandpassfilter", "bandpass": effect = AudioEffectBandPassFilter.new()
		"amplify": effect = AudioEffectAmplify.new()
		"eq": effect = AudioEffectEQ.new()
		_:
			return error_invalid_params("Unknown effect type: '%s'. Valid types: reverb, chorus, delay, compressor, limiter, phaser, distortion, lowpassfilter, highpassfilter, bandpassfilter, amplify, eq" % effect_type)

	var set_all := PropertyParser.assign_all(effect, effect_params)
	if not set_all["ok"]:
		return error_invalid_params("Nothing was added. " + set_all["error"])
	if effect is AudioEffectDistortion and not effect.mode in range(5):
		return error_invalid_params("Nothing was added. 'mode' must be 0 (clip), 1 (atan), 2 (lofi), 3 (overdrive) or 4 (waveshape), not %d" % effect.mode)
	var blocked := _guard_layout()
	if not blocked.is_empty():
		return blocked

	var count := AudioServer.get_bus_effect_count(bus_idx)
	var at_position: int = optional_int(params, "at_position", -1)
	if at_position > count:
		at_position = -1
	AudioServer.add_bus_effect(bus_idx, effect, at_position)
	var failed := _save_layout()
	if not failed.is_empty():
		return failed

	var out := {"bus": bus_name, "bus_index": bus_idx, "effect_type": effect.get_class(), "effect_index": count if at_position < 0 else at_position, "saved_to": _layout_path()}
	if not set_all["notes"].is_empty():
		out["notes"] = set_all["notes"]
	return success(out)


func _add_audio_player(params: Dictionary) -> Dictionary:
	var result := require_string(params, "node_path")
	if result[1] != null:
		return result[1]
	var node_path: String = result[0]

	var result2 := require_string(params, "name")
	if result2[1] != null:
		return result2[1]
	var player_name: String = result2[0]

	var player_type: String = optional_string(params, "type", "AudioStreamPlayer")
	var valid_types := ["AudioStreamPlayer", "AudioStreamPlayer2D", "AudioStreamPlayer3D"]
	if player_type not in valid_types:
		return error_invalid_params("Invalid player type '%s'. Valid: %s" % [player_type, ", ".join(valid_types)])

	var parent := find_node_by_path(node_path)
	if parent == null:
		return error_not_found("Node at '%s'" % node_path)
	var root := get_edited_root()
	if root == null:
		return error_no_scene()
	var unsaved := guard_saved_with_scene(parent)
	if not unsaved.is_empty():
		return unsaved

	var player: Node = null
	match player_type:
		"AudioStreamPlayer":
			player = AudioStreamPlayer.new()
		"AudioStreamPlayer2D":
			player = AudioStreamPlayer2D.new()
		"AudioStreamPlayer3D":
			player = AudioStreamPlayer3D.new()

	player.name = player_name

	# Set stream if provided
	var stream_path: String = optional_string(params, "stream", "")
	if not stream_path.is_empty():
		if ResourceLoader.exists(stream_path):
			var stream = ResourceLoader.load(stream_path)
			if stream is AudioStream:
				player.set("stream", stream)
			else:
				player.queue_free()
				return error_invalid_params("Resource at '%s' is not an AudioStream" % stream_path)
		else:
			player.queue_free()
			return error_not_found("Audio stream at '%s'" % stream_path)

	# Common properties
	if params.has("volume_db"):
		player.set("volume_db", optional_float(params, "volume_db"))

	var bus: String = optional_string(params, "bus", "")
	if not bus.is_empty():
		player.set("bus", bus)

	if params.has("autoplay"):
		player.set("autoplay", optional_bool(params, "autoplay"))

	# Values that only some players have
	var values := {}
	var notes: Array = []
	for key: String in ["max_distance", "attenuation", "attenuation_model", "unit_size"]:
		if params.has(key):
			if key in player:
				values[key] = params[key]
			else:
				notes.append("%s was ignored: an %s has none." % [key, player_type])
	var set_all := PropertyParser.assign_all(player, values)
	if not set_all["ok"]:
		player.free()
		return error_invalid_params("Nothing was added. " + set_all["error"])
	notes.append_array(set_all["notes"])

	add_child_with_undo(parent, player, root, "MCP: Add audio player")

	var out := {
		"name": str(player.name),
		"node_path": str(root.get_path_to(player)),
		"type": player_type,
		"parent": node_path,
		"stream": stream_path,
		"bus": player.get("bus") if bus.is_empty() else bus,
		"volume_db": player.get("volume_db"),
		"autoplay": player.get("autoplay"),
	}
	if not bus.is_empty() and not bus in _bus_names():
		out["warning"] = _missing_bus_on_node(bus)
	if not notes.is_empty():
		out["notes"] = notes
	return success(out)


func _get_audio_info(params: Dictionary) -> Dictionary:
	var result := require_string(params, "node_path")
	if result[1] != null:
		return result[1]
	var node_path: String = result[0]

	var node := find_node_by_path(node_path)
	if node == null:
		return error_not_found("Node at '%s'" % node_path)

	var players: Array[Dictionary] = []
	_collect_audio_players(node, players)

	return success({"node_path": node_path, "audio_player_count": players.size(), "players": players})


func _collect_audio_players(node: Node, result: Array[Dictionary]) -> void:
	if node is AudioStreamPlayer or node is AudioStreamPlayer2D or node is AudioStreamPlayer3D:
		var info := {
			"name": node.name,
			"path": str(get_edited_root().get_path_to(node)),
			"type": node.get_class(),
			"volume_db": node.get("volume_db"),
			"bus": node.get("bus"),
			"autoplay": node.get("autoplay"),
			"playing": node.get("playing"),
			"stream": "",
		}
		var stream = node.get("stream")
		if stream != null and stream is AudioStream:
			info["stream"] = stream.resource_path if not stream.resource_path.is_empty() else "%s without a file" % stream.get_class()

		if node is AudioStreamPlayer2D:
			info["max_distance"] = (node as AudioStreamPlayer2D).max_distance
			info["attenuation"] = (node as AudioStreamPlayer2D).attenuation
		elif node is AudioStreamPlayer3D:
			info["max_distance"] = (node as AudioStreamPlayer3D).max_distance
			info["attenuation_model"] = (node as AudioStreamPlayer3D).attenuation_model
			info["unit_size"] = (node as AudioStreamPlayer3D).unit_size

		result.append(info)

	for child in node.get_children():
		_collect_audio_players(child, result)
