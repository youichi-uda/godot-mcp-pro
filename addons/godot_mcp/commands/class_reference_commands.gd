@tool
extends "res://addons/godot_mcp/commands/base_command.gd"

## get_class_reference: the class reference of the running editor's own Godot
## version, so an AI looks up real signatures instead of guessing them.
##
## Signatures come from ClassDB (always available). Descriptions come from the
## editor's documentation cache, which the editor writes to its cache folder
## (editor_doc_cache-<major>.<minor>.res) the first time it starts: the same
## data the built-in help shows, offline. Script classes (class_name) are
## described from the script itself.

const _MEMBER_KINDS := ["methods", "properties", "signals", "constants", "enums", "theme_items"]

static var _doc_index: Dictionary = {}  # class name -> doc dictionary
static var _doc_source_path: String = ""
static var _doc_source_mtime: int = -1


func get_commands() -> Dictionary:
	return {
		"get_class_reference": _get_class_reference,
	}


func _get_class_reference(params: Dictionary) -> Dictionary:
	var cls_name: String = optional_string(params, "class_name", "").strip_edges()
	var search: String = optional_string(params, "search", "").strip_edges()
	var member: String = optional_string(params, "member", "").strip_edges()
	var kind: String = optional_string(params, "kind", "all").strip_edges().to_lower()
	var include_inherited: bool = optional_bool(params, "include_inherited", false)
	var detail: String = optional_string(params, "detail", "").strip_edges().to_lower()
	var language: String = optional_string(params, "language", "gdscript").strip_edges().to_lower()
	var max_members: int = clampi(optional_int(params, "max_members", 300), 1, 2000)

	if language not in ["gdscript", "csharp"]:
		return error_invalid_params("language must be 'gdscript' or 'csharp'")
	if kind != "all" and kind not in _MEMBER_KINDS:
		return error_invalid_params("kind must be 'all' or one of %s" % str(_MEMBER_KINDS))
	if detail.is_empty():
		detail = "full" if not member.is_empty() else "brief"
	if detail not in ["brief", "full", "none"]:
		return error_invalid_params("detail must be 'brief', 'full' or 'none'")

	var docs := _load_docs()
	var meta := {
		"godot_version": get_godot_version_string(),
		"descriptions": "editor_doc_cache" if not docs.is_empty() else "unavailable",
	}
	if docs.is_empty():
		meta["descriptions_note"] = "The editor's documentation cache was not found (it is written the first time an editor of this version starts, a few seconds after launch). Signatures below come from ClassDB and are exact; descriptions are missing."

	if cls_name.is_empty():
		if search.is_empty():
			return error_invalid_params("Pass class_name (e.g. 'CharacterBody2D'), or search to find classes and members by name")
		return success(_search(search, docs, max_members, meta))

	var script_class := _find_script_class(cls_name)
	var is_engine := ClassDB.class_exists(cls_name) or docs.has(cls_name)
	if not is_engine and script_class.is_empty():
		var close := _close_class_names(cls_name, docs)
		return error(-32602, "No class named '%s' in Godot %s or in this project's class_name scripts" % [cls_name, get_godot_version_string()], {
			"did_you_mean": close,
			"suggestion": "Class names are case-sensitive. Use search to look up a member by name across all classes.",
		})

	var chain: Array = _inheritance_chain(cls_name, script_class)
	var owners: Array = [cls_name]
	if include_inherited:
		owners = chain.duplicate()

	var out := {"class_name": cls_name, "inherits": chain.slice(1)}
	out.merge(meta)
	if not script_class.is_empty():
		out["script_class"] = true
		out["path"] = script_class.get("path", "")

	var cdoc: Dictionary = docs.get(cls_name, {})
	if detail != "none" and not cdoc.is_empty():
		out["brief_description"] = _clean_bbcode(str(cdoc.get("brief_description", "")), language)
		if detail == "full" and member.is_empty():
			out["description"] = _clean_bbcode(str(cdoc.get("description", "")), language)
			var tutorials: Array = []
			for t: Dictionary in cdoc.get("tutorials", []):
				tutorials.append({"title": t.get("title", ""), "link": _docs_url(str(t.get("link", "")))})
			if not tutorials.is_empty():
				out["tutorials"] = tutorials

	var kinds: Array = _MEMBER_KINDS.duplicate() if kind == "all" else [kind]
	var total := 0
	var truncated := false
	for k: String in kinds:
		var items: Array = []
		for owner: String in owners:
			var collected: Array = _members_of(owner, k, docs, script_class if owner == cls_name else {}, detail, language)
			for item: Dictionary in collected:
				if not member.is_empty() and not _member_matches(item, member, language):
					continue
				if owner != cls_name:
					item["declared_in"] = owner
				items.append(item)
		if items.is_empty():
			continue
		if total + items.size() > max_members:
			items = items.slice(0, maxi(0, max_members - total))
			truncated = true
		total += items.size()
		if not items.is_empty():
			out[k] = items
		if truncated:
			break
	if truncated:
		out["truncated"] = true
		out["truncated_note"] = "More than max_members members; narrow with kind or member, or raise max_members."
	if not member.is_empty() and total == 0:
		var hint := "No member '%s' in %s" % [member, cls_name]
		if not include_inherited:
			hint += " itself; it may be inherited — pass include_inherited: true (inherits: %s)" % ", ".join(PackedStringArray(chain.slice(1)))
		out["not_found"] = hint
	if language == "csharp":
		out["csharp_note"] = "Member names are converted to C# PascalCase. Numeric types are left as int/float: C# uses int or long, float or double depending on the method (for example _Process(double delta)), which the class reference does not record. Let the compiler or build_csharp confirm."
	return success(out)


# ── docs ─────────────────────────────────────────────────────────────────────

func _doc_cache_path() -> String:
	var info := Engine.get_version_info()
	var dir := EditorInterface.get_editor_paths().get_cache_dir()
	var versioned := dir.path_join("editor_doc_cache-%d.%d.res" % [info["major"], info["minor"]])
	if FileAccess.file_exists(versioned):
		return versioned
	var plain := dir.path_join("editor_doc_cache.res")
	return plain if FileAccess.file_exists(plain) else ""


func _load_docs() -> Dictionary:
	var path := _doc_cache_path()
	if path.is_empty():
		return {}
	var mtime := FileAccess.get_modified_time(path)
	if path == _doc_source_path and mtime == _doc_source_mtime and not _doc_index.is_empty():
		return _doc_index
	var res: Resource = ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE)
	if res == null or not res.has_meta("classes"):
		return {}
	var index := {}
	for c: Variant in res.get_meta("classes"):
		if c is Dictionary and (c as Dictionary).has("name"):
			index[str(c["name"])] = c
	_doc_index = index
	_doc_source_path = path
	_doc_source_mtime = mtime
	return _doc_index


func _docs_url(link: String) -> String:
	var info := Engine.get_version_info()
	return link.replace("$DOCS_URL", "https://docs.godotengine.org/en/%d.%d" % [info["major"], info["minor"]])


## BBCode from the class reference to plain text with Markdown-ish marks.
func _clean_bbcode(text: String, language: String) -> String:
	var t := text.strip_edges()
	if t.is_empty():
		return t
	# Keep the code sample of the requested language only.
	var keep := "csharp" if language == "csharp" else "gdscript"
	var drop := "gdscript" if keep == "csharp" else "csharp"
	var re := RegEx.create_from_string("(?s)\\[%s\\].*?\\[/%s\\]" % [drop, drop])
	t = re.sub(t, "", true)
	t = t.replace("[%s]" % keep, "").replace("[/%s]" % keep, "")
	t = t.replace("[codeblocks]", "").replace("[/codeblocks]", "")
	t = t.replace("[codeblock]", "\n```\n").replace("[/codeblock]", "\n```\n")
	var subs := [
		["\\[url=([^\\]]+)\\]([^\\[]*)\\[/url\\]", "$2 ($1)"],
		["\\[(?:method|member|signal|constant|enum|param|annotation|theme_item|operator|constructor) ([^\\]]+)\\]", "`$1`"],
		["\\[(?:code|kbd)\\]", "`"], ["\\[/(?:code|kbd)\\]", "`"],
		["\\[/?b\\]", "**"], ["\\[/?i\\]", "*"], ["\\[/?u\\]", ""],
		["\\[br\\]", "\n"],
		["\\[([A-Z@][A-Za-z0-9_]*)\\]", "`$1`"],
	]
	for s: Array in subs:
		t = RegEx.create_from_string(s[0]).sub(t, s[1], true)
	t = _docs_url(t)
	# The XML indentation comes through as leading tabs on every line.
	var lines: PackedStringArray = []
	for line in t.split("\n"):
		lines.append(line.strip_edges(true, false) if not line.begins_with("    ") else line)
	t = "\n".join(lines)
	while t.contains("\n\n\n"):
		t = t.replace("\n\n\n", "\n\n")
	return t.strip_edges()


func _first_sentence(text: String) -> String:
	var t := text.strip_edges()
	var nl := t.find("\n")
	if nl > 0:
		t = t.substr(0, nl)
	var dot := t.find(". ")
	if dot > 0 and dot < 300:
		return t.substr(0, dot + 1)
	return t if t.length() <= 300 else t.substr(0, 297) + "..."


# ── members ──────────────────────────────────────────────────────────────────

func _members_of(cls: String, kind: String, docs: Dictionary, script_class: Dictionary, detail: String, language: String) -> Array:
	if not script_class.is_empty():
		return _script_members(script_class, kind, language)
	var cdoc: Dictionary = docs.get(cls, {})
	match kind:
		"methods":
			return _methods(cls, cdoc, detail, language)
		"properties":
			return _properties(cls, cdoc, detail, language)
		"signals":
			return _signals(cls, cdoc, detail, language)
		"constants":
			return _constants(cls, cdoc, detail, language, false)
		"enums":
			return _constants(cls, cdoc, detail, language, true)
		"theme_items":
			return _theme_items(cdoc, detail)
	return []


func _describe(entry: Dictionary, item: Dictionary, detail: String, language: String) -> void:
	if detail == "none":
		return
	var d := _clean_bbcode(str(entry.get("description", "")), language)
	if d.is_empty():
		return
	item["description"] = d if detail == "full" else _first_sentence(d)
	if entry.get("is_deprecated", false):
		item["deprecated"] = _clean_bbcode(str(entry.get("deprecated_message", "deprecated")), language) if entry.has("deprecated_message") else true
	if entry.get("is_experimental", false):
		item["experimental"] = true


func _methods(cls: String, cdoc: Dictionary, detail: String, language: String) -> Array:
	var out: Array = []
	var seen := {}
	var by_name := {}
	for m: Dictionary in cdoc.get("methods", []):
		by_name[str(m.get("name", ""))] = m
	# Doc entries first (they carry descriptions and the documented order),
	# then anything ClassDB has that the docs do not (e.g. a newer build).
	for m: Dictionary in cdoc.get("methods", []):
		var item := _method_item_from_doc(m, language)
		_describe(m, item, detail, language)
		out.append(item)
		seen[str(m.get("name", ""))] = true
	if ClassDB.class_exists(cls):
		for info: Dictionary in ClassDB.class_get_method_list(cls, true):
			var n := str(info.get("name", ""))
			if seen.has(n) or n.begins_with("_") and not (int(info.get("flags", 0)) & METHOD_FLAG_VIRTUAL):
				continue
			seen[n] = true
			out.append(_method_item_from_classdb(info, language))
	return out


func _method_item_from_doc(m: Dictionary, language: String) -> Dictionary:
	var args: Array = []
	var arg_strs: PackedStringArray = []
	for a: Dictionary in m.get("arguments", []):
		var arg := {"name": str(a.get("name", "")), "type": str(a.get("type", "Variant"))}
		if a.has("default_value") and str(a["default_value"]) != "":
			arg["default"] = str(a["default_value"])
		args.append(arg)
		arg_strs.append(_arg_sig(arg, language))
	var qualifiers := str(m.get("qualifiers", ""))
	if qualifiers.contains("vararg"):
		arg_strs.append("..." if language == "csharp" else "...")
	var ret := str(m.get("return_type", "void"))
	var item := {
		"name": _member_name(str(m.get("name", "")), language),
		"signature": _func_sig(str(m.get("name", "")), arg_strs, ret, qualifiers, language),
		"return_type": ret,
	}
	if not args.is_empty():
		item["arguments"] = args
	if not qualifiers.is_empty():
		item["qualifiers"] = qualifiers
	return item


func _method_item_from_classdb(info: Dictionary, language: String) -> Dictionary:
	var arg_strs: PackedStringArray = []
	var args: Array = []
	var defaults: Array = info.get("default_args", [])
	var arg_list: Array = info.get("args", [])
	var first_default := arg_list.size() - defaults.size()
	for i in arg_list.size():
		var a: Dictionary = arg_list[i]
		var arg := {"name": str(a.get("name", "")), "type": _type_name(a)}
		if i >= first_default:
			arg["default"] = var_to_str(defaults[i - first_default])
		args.append(arg)
		arg_strs.append(_arg_sig(arg, language))
	var ret := _type_name(info.get("return", {}))
	var flags := int(info.get("flags", 0))
	var q: PackedStringArray = []
	if flags & METHOD_FLAG_CONST:
		q.append("const")
	if flags & METHOD_FLAG_VIRTUAL:
		q.append("virtual")
	if flags & METHOD_FLAG_VARARG:
		q.append("vararg")
	if flags & METHOD_FLAG_STATIC:
		q.append("static")
	var item := {
		"name": _member_name(str(info.get("name", "")), language),
		"signature": _func_sig(str(info.get("name", "")), arg_strs, ret, " ".join(q), language),
		"return_type": ret,
		"description_missing": true,
	}
	if not args.is_empty():
		item["arguments"] = args
	return item


func _properties(cls: String, cdoc: Dictionary, detail: String, language: String) -> Array:
	var out: Array = []
	var seen := {}
	for p: Dictionary in cdoc.get("properties", []):
		if p.get("overridden", false):
			continue
		var item := {"name": _member_name(str(p.get("name", "")), language, true), "type": str(p.get("type", ""))}
		if p.has("default_value") and str(p["default_value"]) != "":
			item["default"] = str(p["default_value"])
		if str(p.get("setter", "")) != "":
			item["setter"] = _member_name(str(p["setter"]), language)
		if str(p.get("getter", "")) != "":
			item["getter"] = _member_name(str(p["getter"]), language)
		_describe(p, item, detail, language)
		out.append(item)
		seen[str(p.get("name", ""))] = true
	if ClassDB.class_exists(cls):
		for info: Dictionary in ClassDB.class_get_property_list(cls, true):
			var n := str(info.get("name", ""))
			var usage := int(info.get("usage", 0))
			if seen.has(n) or n.is_empty() or usage & (PROPERTY_USAGE_GROUP | PROPERTY_USAGE_SUBGROUP | PROPERTY_USAGE_CATEGORY | PROPERTY_USAGE_INTERNAL):
				continue
			seen[n] = true
			out.append({"name": _member_name(n, language, true), "type": _type_name(info), "description_missing": true})
	return out


func _signals(cls: String, cdoc: Dictionary, detail: String, language: String) -> Array:
	var out: Array = []
	var seen := {}
	for s: Dictionary in cdoc.get("signals", []):
		var arg_strs: PackedStringArray = []
		for a: Dictionary in s.get("arguments", []):
			arg_strs.append(_arg_sig({"name": str(a.get("name", "")), "type": str(a.get("type", "Variant"))}, language))
		var item := {
			"name": _member_name(str(s.get("name", "")), language),
			"signature": "signal %s(%s)" % [_member_name(str(s.get("name", "")), language), ", ".join(arg_strs)],
		}
		_describe(s, item, detail, language)
		out.append(item)
		seen[str(s.get("name", ""))] = true
	if ClassDB.class_exists(cls):
		for info: Dictionary in ClassDB.class_get_signal_list(cls, true):
			var n := str(info.get("name", ""))
			if seen.has(n):
				continue
			seen[n] = true
			var arg_strs: PackedStringArray = []
			for a: Dictionary in info.get("args", []):
				arg_strs.append(_arg_sig({"name": str(a.get("name", "")), "type": _type_name(a)}, language))
			out.append({"name": _member_name(n, language), "signature": "signal %s(%s)" % [_member_name(n, language), ", ".join(arg_strs)], "description_missing": true})
	return out


func _constants(cls: String, cdoc: Dictionary, detail: String, language: String, enums_only: bool) -> Array:
	var out: Array = []
	if not cdoc.is_empty():
		var groups := {}
		for c: Dictionary in cdoc.get("constants", []):
			var enum_name := str(c.get("enumeration", ""))
			if enums_only != (enum_name != ""):
				continue
			var item := {"name": str(c.get("name", "")), "value": str(c.get("value", ""))}
			_describe(c, item, detail, language)
			if enums_only:
				if not groups.has(enum_name):
					groups[enum_name] = {"name": enum_name, "bitfield": c.get("is_bitfield", false), "values": []}
					out.append(groups[enum_name])
				(groups[enum_name]["values"] as Array).append(item)
			else:
				out.append(item)
		return out
	if not ClassDB.class_exists(cls):
		return out
	if enums_only:
		for e: String in ClassDB.class_get_enum_list(cls, true):
			var values: Array = []
			for v: String in ClassDB.class_get_enum_constants(cls, e, true):
				values.append({"name": v, "value": str(ClassDB.class_get_integer_constant(cls, v))})
			out.append({"name": e, "values": values, "description_missing": true})
	else:
		for c: String in ClassDB.class_get_integer_constant_list(cls, true):
			if ClassDB.class_get_integer_constant_enum(cls, c, true) == &"":
				out.append({"name": c, "value": str(ClassDB.class_get_integer_constant(cls, c)), "description_missing": true})
	return out


func _theme_items(cdoc: Dictionary, detail: String) -> Array:
	var out: Array = []
	for t: Dictionary in cdoc.get("theme_properties", []):
		var item := {"name": str(t.get("name", "")), "data_type": str(t.get("data_type", "")), "type": str(t.get("type", ""))}
		if str(t.get("default_value", "")) != "":
			item["default"] = str(t["default_value"])
		_describe(t, item, detail, "gdscript")
		out.append(item)
	return out


func _member_matches(item: Dictionary, member: String, language: String) -> bool:
	var want := member.to_lower().replace("_", "")
	return str(item.get("name", "")).to_lower().replace("_", "") == want


# ── script classes ───────────────────────────────────────────────────────────

func _find_script_class(cls: String) -> Dictionary:
	for g: Dictionary in ProjectSettings.get_global_class_list():
		if str(g.get("class", "")) == cls:
			return g
	return {}


func _script_members(g: Dictionary, kind: String, language: String) -> Array:
	var script: Script = load(str(g.get("path", "")))
	var out: Array = []
	if script == null:
		return out
	match kind:
		"methods":
			for m: Dictionary in script.get_script_method_list():
				var n := str(m.get("name", ""))
				if n.begins_with("@"):
					continue
				var item := _method_item_from_classdb(m, language)
				item.erase("description_missing")
				out.append(item)
		"properties":
			for p: Dictionary in script.get_script_property_list():
				if int(p.get("usage", 0)) & (PROPERTY_USAGE_GROUP | PROPERTY_USAGE_CATEGORY | PROPERTY_USAGE_SUBGROUP):
					continue
				if str(p.get("name", "")).ends_with(".gd") or str(p.get("name", "")).ends_with(".cs"):
					continue
				out.append({"name": str(p.get("name", "")), "type": _type_name(p), "exported": bool(int(p.get("usage", 0)) & PROPERTY_USAGE_EDITOR)})
		"signals":
			for s: Dictionary in script.get_script_signal_list():
				var arg_strs: PackedStringArray = []
				for a: Dictionary in s.get("args", []):
					arg_strs.append(_arg_sig({"name": str(a.get("name", "")), "type": _type_name(a)}, language))
				out.append({"name": str(s.get("name", "")), "signature": "signal %s(%s)" % [s.get("name", ""), ", ".join(arg_strs)]})
		"constants":
			var consts: Dictionary = script.get_script_constant_map()
			for k: String in consts:
				if consts[k] is Script or consts[k] is Resource:
					continue
				out.append({"name": k, "value": var_to_str(consts[k])})
	return out


func _inheritance_chain(cls: String, script_class: Dictionary) -> Array:
	var chain: Array = [cls]
	var cur := cls
	var guard := 0
	if not script_class.is_empty():
		cur = str(script_class.get("base", ""))
		while not cur.is_empty() and guard < 32:
			guard += 1
			chain.append(cur)
			var parent := _find_script_class(cur)
			if parent.is_empty():
				break
			cur = str(parent.get("base", ""))
	if ClassDB.class_exists(cur):
		var parent := ClassDB.get_parent_class(cur)
		while not parent.is_empty() and guard < 64:
			guard += 1
			chain.append(String(parent))
			parent = ClassDB.get_parent_class(parent)
	return chain


# ── search ───────────────────────────────────────────────────────────────────

func _search(query: String, docs: Dictionary, max_results: int, meta: Dictionary) -> Dictionary:
	var q := query.to_lower()
	var classes: Array = []
	var members: Array = []
	var names: Array = docs.keys() if not docs.is_empty() else Array(ClassDB.get_class_list())
	for g: Dictionary in ProjectSettings.get_global_class_list():
		names.append(str(g.get("class", "")))
	names.sort()
	for n: String in names:
		if n.to_lower().contains(q):
			classes.append(n)
	# The project's own classes first: their members are in no documentation.
	for g: Dictionary in ProjectSettings.get_global_class_list():
		if members.size() >= max_results:
			break
		# Only a script whose text has the name can declare it; the others need
		# not be loaded.
		var text := FileAccess.get_file_as_string(str(g.get("path", "")))
		if not text.to_lower().contains(q):
			continue
		for pair: Array in [["methods", "method"], ["properties", "property"], ["signals", "signal"], ["constants", "constant"]]:
			for e: Dictionary in _script_members(g, pair[0], "gdscript"):
				var name := str(e["name"])
				# The lists also have what comes from the parent script.
				if not name.to_lower().contains(q):
					continue
				var declared := text.contains(name) if str(g["path"]).ends_with(".cs") else RegEx.create_from_string("\\b(?:(?:func|var|const|signal|enum)\\s+|enum\\s*\\{[^}]*\\b)%s\\b" % name).search(text) != null
				if declared:
					members.append({"class": str(g.get("class", "")), "kind": pair[1], "name": name, "path": str(g.get("path", ""))})
	for n: String in names:
		if members.size() >= max_results:
			break
		var cdoc: Dictionary = docs.get(n, {})
		if cdoc.is_empty():
			if not ClassDB.class_exists(n):
				continue
			for m: Dictionary in ClassDB.class_get_method_list(n, true):
				if str(m.get("name", "")).to_lower().contains(q):
					members.append({"class": n, "kind": "method", "name": str(m["name"])})
			for p: Dictionary in ClassDB.class_get_property_list(n, true):
				if str(p.get("name", "")).to_lower().contains(q) and not int(p.get("usage", 0)) & (PROPERTY_USAGE_GROUP | PROPERTY_USAGE_CATEGORY | PROPERTY_USAGE_SUBGROUP):
					members.append({"class": n, "kind": "property", "name": str(p["name"])})
			for s: Dictionary in ClassDB.class_get_signal_list(n, true):
				if str(s.get("name", "")).to_lower().contains(q):
					members.append({"class": n, "kind": "signal", "name": str(s["name"])})
			continue
		for pair: Array in [["methods", "method"], ["properties", "property"], ["signals", "signal"]]:
			for e: Dictionary in cdoc.get(pair[0], []):
				if pair[0] == "properties" and e.get("overridden", false):
					continue
				if str(e.get("name", "")).to_lower().contains(q):
					var hit := {"class": n, "kind": pair[1], "name": str(e["name"])}
					var brief := _first_sentence(_clean_bbcode(str(e.get("description", "")), "gdscript"))
					if not brief.is_empty():
						hit["summary"] = brief
					members.append(hit)
	var out := {"query": query, "classes": classes.slice(0, max_results), "members": members.slice(0, max_results)}
	if members.size() >= max_results or classes.size() > max_results:
		out["truncated"] = true
	out.merge(meta)
	return out


func _close_class_names(cls: String, docs: Dictionary) -> Array:
	var names: Array = docs.keys() if not docs.is_empty() else Array(ClassDB.get_class_list())
	var scored: Array = []
	var low := cls.to_lower()
	for n: String in names:
		var s := n.to_lower().similarity(low)
		if n.to_lower().contains(low) or low.contains(n.to_lower()):
			s += 0.3
		if s > 0.45:
			scored.append([s, n])
	scored.sort_custom(func(a: Array, b: Array) -> bool: return a[0] > b[0])
	var out: Array = []
	for pair: Array in scored.slice(0, 5):
		out.append(pair[1])
	return out


# ── formatting ───────────────────────────────────────────────────────────────

func _type_name(info: Dictionary) -> String:
	var t := int(info.get("type", TYPE_NIL))
	var cls := str(info.get("class_name", ""))
	var hint := int(info.get("hint", 0))
	var hint_string := str(info.get("hint_string", ""))
	if t == TYPE_NIL:
		return "Variant" if int(info.get("usage", 0)) & PROPERTY_USAGE_NIL_IS_VARIANT else "void"
	if t == TYPE_OBJECT:
		return cls if not cls.is_empty() else "Object"
	if t == TYPE_INT and hint == PROPERTY_HINT_ENUM and not cls.is_empty():
		return cls
	if t == TYPE_ARRAY and hint == PROPERTY_HINT_ARRAY_TYPE and not hint_string.is_empty():
		return "Array[%s]" % hint_string
	return type_string(t)


func _arg_sig(arg: Dictionary, language: String) -> String:
	var s := ""
	if language == "csharp":
		s = "%s %s" % [_cs_type(str(arg["type"])), _camel(str(arg["name"]))]
	else:
		s = "%s: %s" % [arg["name"], arg["type"]]
	if arg.has("default"):
		s += " = %s" % arg["default"]
	return s


func _func_sig(fname: String, arg_strs: PackedStringArray, ret: String, qualifiers: String, language: String) -> String:
	if language == "csharp":
		var prefix := "static " if qualifiers.contains("static") else ""
		return "%s%s %s(%s)" % [prefix, _cs_type(ret), _pascal(fname), ", ".join(arg_strs)]
	var prefix := "static " if qualifiers.contains("static") else ""
	var suffix := " const" if qualifiers.contains("const") else ""
	return "%sfunc %s(%s) -> %s%s" % [prefix, fname, ", ".join(arg_strs), ret, suffix]


func _member_name(n: String, language: String, is_property: bool = false) -> String:
	if language != "csharp":
		return n
	return _pascal(n)


func _pascal(n: String) -> String:
	var lead := ""
	var body := n
	while body.begins_with("_"):
		lead += "_"
		body = body.substr(1)
	var out := ""
	for part in body.split("_", false):
		out += part.substr(0, 1).to_upper() + part.substr(1)
	return lead + out


func _camel(n: String) -> String:
	var p := _pascal(n)
	return p.substr(0, 1).to_lower() + p.substr(1) if not p.is_empty() else p


func _cs_type(t: String) -> String:
	match t:
		"String":
			return "string"
		"bool":
			return "bool"
		"void":
			return "void"
		"Variant":
			return "Variant"
		"Array":
			return "Godot.Collections.Array"
		"Dictionary":
			return "Godot.Collections.Dictionary"
	if t.begins_with("Array["):
		return "Godot.Collections.Array<%s>" % _cs_type(t.substr(6, t.length() - 7))
	return t
