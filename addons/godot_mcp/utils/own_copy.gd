## A copy of a resource for one node, for execute_editor_script: with copies of all
## that is stored inside of it. duplicate(true) leaves what stands in a list or a
## dictionary shared before Godot 4.5: animations, transitions, tracks. What has a
## file of its own (a texture, a script) stays the same, but not animations and
## states: those are what is to be changed.
static func of(resource: Resource) -> Resource:
	return _copy(resource, {}, true)


static func _copy(value: Variant, done: Dictionary, first := false) -> Variant:
	if value is Array:
		var list: Array = value.duplicate()
		for i in list.size():
			list[i] = _copy(list[i], done)
		return list
	if value is Dictionary:
		var out: Dictionary = value.duplicate()
		for key: Variant in out:
			out[key] = _copy(out[key], done)
		return out
	if not value is Resource or value is Script:
		return value
	if done.has(value):
		return done[value]
	var path := (value as Resource).resource_path
	if not first and not (value is Animation or value is AnimationNode or value is AnimationNodeStateMachineTransition) and not path.is_empty() and not path.contains("::"):
		return value
	var made: Resource = ClassDB.instantiate((value as Resource).get_class())
	if made == null:
		return value
	done[value] = made
	if (value as Resource).get_script() != null:
		made.set_script((value as Resource).get_script())
	for info: Dictionary in (value as Resource).get_property_list():
		if info["usage"] & PROPERTY_USAGE_STORAGE and not info["name"] in ["script", "resource_path", "resource_scene_unique_id"]:
			made.set(info["name"], _copy(value.get(info["name"]), done))
	return made
