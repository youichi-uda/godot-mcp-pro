@tool
extends VBoxContainer

## Tab "History" of the MCP Pro panel: the checkpoints, what changed since one of
## them and who changed it, and putting it back. It works without a connected AI
## client. All the work is done by checkpoint_commands.gd; here a person decides.

const KEEP := ""
const RESTORE := "restore"
const SAVED := "saved"
const MERGE := "merge"

const PanelColors := preload("res://addons/godot_mcp/ui/panel_colors.gd")
const T := preload("res://addons/godot_mcp/ui/panel_text.gd")

const WHO := {"tool": "AI tool", "editor": "You, in Godot", "outside": "Outside Godot", "both": "AI tool and others"}
const WHO_HINT := {
	"tool": "Only tools of MCP Pro changed this.",
	"editor": "Saved in this editor, not by a tool.",
	"outside": "Changed while no tool was running, not by this editor: another program, Git, or an AI that writes files by itself.",
	"both": "A tool and somebody else changed this, or it is not clear who it was.",
}
## Where a person used this panel: row["origin"].
const WHO_BACK := {"again": "AI tool", "tool": "AI tool, put back", "both": "AI tool and others", "undo": "Put back by you", "other": "Put back by you", "mixed": "AI tool and others", "changed": "Not AI tools"}
const WHO_BACK_HINT := {
	"again": "Only tools of MCP Pro changed this. You undid an earlier change of it, so AI tools cannot undo this one, you can.",
	"tool": "AI tools changed this. It was undone, and then you put it back: AI tools cannot undo it now, you can.",
	"both": "AI tools and somebody else changed this. It was undone, and then you put it back: AI tools cannot undo it now, you can.",
	"undo": "You put this version back here with an undo.",
	"other": "Not changed by AI tools. You put this version back here with an undo.",
	"mixed": "AI tools and somebody else changed this, after you had undone an earlier change of it.",
	"changed": "You or another program changed this, after you had undone an earlier change of it.",
}
const NARROW := 900  # below this width (at 100%) everything is one below the other
## The panel opens as low as it can be, and then the list had two lines. It asks
## for up to MORE when the window is higher than ROOM (both at 100%).
const ROOM := 750
const MORE := 110
const CHANGE := {"created": "new", "modified": "changed", "deleted": "deleted", "renamed": "renamed", "unsaved": "not saved"}
const BY := {"auto": "started by itself", "ai": "made by the AI", "person": "made by you", "restore": "before an undo"}

var checkpoints: Node = null

var _colors := PanelColors.on([Color(0.2, 0.2, 0.2)])
var _scroll: ScrollContainer
var _body: VBoxContainer
var _left: VBoxContainer
var _split: SplitContainer
var _panes: SplitContainer
var _auto: CheckBox
var _new: Button
var _used: Label
var _notice: BoxContainer
var _notice_text: Label
var _notice_buttons: HBoxContainer
var _list: Tree
var _delete: Button
var _title: Label
var _select_tools: Button
var _select_outside: Button
var _select_none: Button
var _refresh: Button
var _undo: Button
var _rows_tree: Tree
var _choice: OptionButton
var _choice_hint: Label
var _diff: RichTextLabel
var _confirm: ConfirmationDialog
var _confirm_text: RichTextLabel
var _confirm_delete: ConfirmationDialog

var _selected := ""  # id of the checkpoint that is shown
var _asking := false
var _rows := {}  # path -> row of changes_since()
var _to_delete := ""
var _merged: Variant = null  # the text of the selected file without the tools' changes
var _choices := {}  # path -> KEEP, RESTORE, SAVED or MERGE
var _shown := {}  # {id, choices}: what the question on the screen is about
var _git_changed := false
var _wanted := 0  # number of the last load; an older one that ends later is dropped
var _busy := false
## Somebody marked or unmarked something by hand. New rows are not marked then.
var _picked := false
var _later: Timer  # runs when a tool changed something since the list was loaded
var _message := {}  # {text, warning, undo_id}: the result of the last action


func setup(node: Node) -> void:
	_let_go()
	checkpoints = node
	if is_instance_valid(checkpoints):
		checkpoints.changed.connect(_on_changed)
		checkpoints.tool_ended.connect(_on_tool_ended)
	_on_changed()


func _exit_tree() -> void:
	_let_go()


func _let_go() -> void:
	if is_instance_valid(checkpoints) and checkpoints.changed.is_connected(_on_changed):
		checkpoints.changed.disconnect(_on_changed)
		checkpoints.tool_ended.disconnect(_on_tool_ended)


func _ready() -> void:
	name = "History"
	size_flags_vertical = Control.SIZE_EXPAND_FILL
	_build()
	visibility_changed.connect(_on_visible)
	resized.connect(_arrange)
	EditorInterface.get_base_control().resized.connect(_arrange)
	_body.minimum_size_changed.connect(_arrange)
	_arrange()
	_on_theme()


func _notification(what: int) -> void:
	if what == NOTIFICATION_THEME_CHANGED and is_node_ready():
		_on_theme.call_deferred()


## The editor can get another theme while it runs.
func _on_theme() -> void:
	if not is_inside_tree():
		return
	_colors = PanelColors.of(self)
	_used.add_theme_color_override("font_color", _colors["dim"])
	_choice_hint.add_theme_color_override("font_color", _colors["warning"])
	_fit_columns()
	_show_state()
	_show_rows()


# ── Building ─────────────────────────────────────────────────────────────────

func _button(parent: Control, text: String, hint: String, pressed: Callable) -> Button:
	var button := Button.new()
	button.text = text
	button.tooltip_text = hint
	button.pressed.connect(pressed)
	parent.add_child(button)
	return button


func _spacer(parent: Control) -> void:
	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	parent.add_child(spacer)


## As wide as the longest text that can be in it, in the font of the editor.
func _fit_columns() -> void:
	var scale := EditorInterface.get_editor_scale()
	var whole := 0
	for column in 4:
		var texts: Array = [[], [], [T.t("Change")] + CHANGE.values().map(func(one: String) -> String: return T.t(one)), [T.t("By")] + (WHO.values() + WHO_BACK.values()).map(func(one: String) -> String: return T.t(one))][column]
		var width := int([44, 86, 0, 0][column] * scale)
		for text: String in texts:
			width = maxi(width, int(_width_of(text, _rows_tree) + 16 * scale))
		_rows_tree.set_column_custom_minimum_width(column, width)
		whole += width
	_rows_tree.custom_minimum_size.x = whole + 24 * scale  # and the scroll bar


func _width_of(text: String, control: Control) -> float:
	return control.get_theme_font("font").get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, control.get_theme_font_size("font_size")).x


func _set_title(text: String) -> void:
	_title.text = text
	_title.tooltip_text = text
	# It takes a line of its own when there is no room next to the buttons.
	_title.custom_minimum_size.x = minf(_width_of(text, _title) + 8 * EditorInterface.get_editor_scale(), 330 * EditorInterface.get_editor_scale())


## The panel can be narrow (a small screen, or 200%) and low.
func _arrange() -> void:
	var scale := EditorInterface.get_editor_scale()
	var narrow := size.x < NARROW * scale
	_split.vertical = narrow
	_notice.vertical = narrow
	_panes.vertical = narrow
	_left.custom_minimum_size.x = 0 if narrow else 260 * scale
	# With everything one below the other the tab is scrolled anyway.
	_rows_tree.custom_minimum_size.y = (150 if narrow else 80) * scale
	_diff.custom_minimum_size.y = (110 if narrow else 60) * scale
	var more := clampf(EditorInterface.get_base_control().size.y / scale - ROOM, 0, MORE)
	var wanted := minf(_body.get_combined_minimum_size().y, (130 + more if narrow else 160) * scale)
	_scroll.custom_minimum_size.y = wanted if narrow or more == 0 else (160 + more) * scale


func _build() -> void:
	var scale := EditorInterface.get_editor_scale()
	_scroll = ScrollContainer.new()
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	add_child(_scroll)
	_body = VBoxContainer.new()
	_body.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_body.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_scroll.add_child(_body)
	var top := HFlowContainer.new()
	_body.add_child(top)
	_auto = CheckBox.new()
	_auto.text = T.t("Make a checkpoint before AI tools change the project")
	_auto.tooltip_text = T.t("Copies are kept in res://.godot_mcp/. Without a checkpoint, changes by AI tools cannot be undone here.")
	_auto.toggled.connect(_on_auto_toggled)
	top.add_child(_auto)
	_spacer(top)
	_later = Timer.new()
	_later.one_shot = true
	_later.wait_time = 1.5  # looking at the files takes a moment: not after each of many tools
	_later.timeout.connect(_on_later)
	add_child(_later)
	_used = Label.new()
	_used.mouse_filter = Control.MOUSE_FILTER_STOP  # else it has no tooltip
	_used.tooltip_text = T.t("The space that the copies in res://.godot_mcp/ take. They are made before the first change, so there are some even when nothing has changed.")
	top.add_child(_used)
	_new = _button(top, T.t("New checkpoint"), T.t("The project as it is now becomes a point to go back to. Nothing is saved or changed."), _on_new)

	_notice = BoxContainer.new()  # vertical when it is narrow: _arrange()
	_body.add_child(_notice)
	_notice_text = Label.new()
	_notice_text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_notice_text.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_notice.add_child(_notice_text)
	_notice_buttons = HBoxContainer.new()
	_notice.add_child(_notice_buttons)

	var split := SplitContainer.new()  # vertical when it is narrow: _arrange()
	_split = split
	split.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_body.add_child(split)

	var left := VBoxContainer.new()
	_left = left
	split.add_child(left)
	_list = Tree.new()
	_list.hide_root = true
	_list.columns = 2
	_list.set_column_expand(1, false)
	_list.set_column_custom_minimum_width(1, int(90 * scale))
	_list.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_list.custom_minimum_size.y = 60 * scale
	_list.item_selected.connect(_on_checkpoint_selected)
	left.add_child(_list)
	_delete = _button(left, T.t("Delete checkpoint…"), T.t("Deletes this checkpoint and the copies that only it needs. No file of the project is changed."), _on_delete)

	var middle := VBoxContainer.new()
	middle.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	middle.size_flags_vertical = Control.SIZE_EXPAND_FILL
	split.add_child(middle)
	var bar := HFlowContainer.new()
	middle.add_child(bar)
	_title = Label.new()
	_title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	bar.add_child(_title)
	_refresh = _button(bar, T.t("Refresh"), T.t("Looks at the files again."), _on_refresh)
	_select_tools = _button(bar, T.t("Select AI tools' changes"), T.t("Everything that only AI tools changed."), _on_select_tools)
	_select_outside = _button(bar, T.t("Also outside Godot"), T.t("Also selects what was changed outside Godot, e.g. by an AI that writes files by itself. Your own changes in other programs are among them: look through the list."), _on_select_outside)
	_select_none = _button(bar, T.t("Select none"), T.t("Nothing is marked any more. Then mark only what you want to undo."), _on_select_none)
	_undo = _button(bar, T.t("Undo selected…"), T.t("Shows what will happen first."), _on_undo)
	for button: Button in [_refresh, _select_tools, _select_outside, _select_none, _undo]:
		button.size_flags_vertical = Control.SIZE_SHRINK_BEGIN  # the title can have two lines

	var panes := SplitContainer.new()  # vertical when it is narrow: _arrange()
	_panes = panes
	panes.size_flags_vertical = Control.SIZE_EXPAND_FILL
	middle.add_child(panes)
	_rows_tree = Tree.new()
	_rows_tree.hide_root = true
	_rows_tree.columns = 4
	_rows_tree.column_titles_visible = true
	for column in 4:
		_rows_tree.set_column_title(column, ["", T.t("File or setting"), T.t("Change"), T.t("By")][column])
		_rows_tree.set_column_title_alignment(column, HORIZONTAL_ALIGNMENT_LEFT)
		_rows_tree.set_column_expand(column, column == 1)
	_rows_tree.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_rows_tree.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_rows_tree.item_selected.connect(_show_row)
	_rows_tree.item_edited.connect(_on_checked)
	panes.add_child(_rows_tree)

	var right := VBoxContainer.new()
	right.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right.size_flags_vertical = Control.SIZE_EXPAND_FILL
	panes.add_child(right)
	_choice = OptionButton.new()
	_choice.fit_to_longest_item = false
	_choice.clip_text = true
	_choice.item_selected.connect(_on_choice)
	right.add_child(_choice)
	_choice_hint = Label.new()
	_choice_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	right.add_child(_choice_hint)
	_diff = RichTextLabel.new()
	_diff.selection_enabled = true
	_diff.size_flags_vertical = Control.SIZE_EXPAND_FILL
	right.add_child(_diff)

	_confirm = ConfirmationDialog.new()
	_confirm.title = T.t("Undo these changes?")
	_confirm.ok_button_text = T.t("Undo")
	_confirm.cancel_button_text = T.t("Cancel")
	_confirm.set_meta("mcp_ask_user", true)  # plugin.gd: never dismissed by itself
	_confirm.confirmed.connect(_on_confirmed)
	_confirm_text = RichTextLabel.new()
	_confirm_text.custom_minimum_size = Vector2(560, 320) * scale
	_confirm.add_child(_confirm_text)
	add_child(_confirm)
	_confirm_delete = ConfirmationDialog.new()
	_confirm_delete.title = T.t("Delete checkpoint?")
	_confirm_delete.ok_button_text = T.t("Delete")
	_confirm_delete.cancel_button_text = T.t("Cancel")
	_confirm_delete.set_meta("mcp_ask_user", true)
	_confirm_delete.confirmed.connect(_on_delete_confirmed)
	add_child(_confirm_delete)


# ── Showing ──────────────────────────────────────────────────────────────────

func _on_changed() -> void:
	if is_node_ready():
		_show_state()


func _on_visible() -> void:
	if is_visible_in_tree():
		_on_refresh()


func _on_tool_ended() -> void:
	if is_visible_in_tree():
		_later.start()


## The list follows the tools by itself, unless somebody is reading it or has
## marked something: then it only says that it is old.
func _on_later() -> void:
	if not is_visible_in_tree() or not is_instance_valid(checkpoints):
		return  # it is loaded when it is shown
	if _busy or _asking or _confirm.visible or not checkpoints._busy().is_empty():
		_later.start()
	elif _selected_path().is_empty() and not _picked:
		_load_rows()
	else:
		_refresh.text = T.t("Refresh (changed)")
		_refresh.add_theme_color_override("font_color", _colors["warning"])


func _on_refresh() -> void:
	if _busy:
		return
	if is_instance_valid(checkpoints):
		checkpoints.refresh_list()
	_show_state()
	_load_rows()


## The list of checkpoints, the notice and the buttons.
func _show_state() -> void:
	var there := is_instance_valid(checkpoints)
	_auto.set_pressed_no_signal(there and checkpoints.auto)
	_auto.disabled = not there
	_list.clear()
	if not there:
		_show_buttons()
		return
	var infos: Dictionary = checkpoints.store.infos
	var ids: Array = checkpoints.store.ids()
	if not _selected in ids:
		_picked = false
		var main: Array = ids.filter(func(id: String) -> bool: return infos[id].get("by") != "restore")
		var next: String = checkpoints.current if checkpoints.current in ids else str((main + ids + [""])[0])
		_selected = next
		_rows = {}
		_choices = {}
		_show_rows()
		if not next.is_empty() and is_visible_in_tree() and not _busy:
			_load_rows.call_deferred()
	var root := _list.create_item()
	var offset: int = Time.get_time_zone_from_system()["bias"] * 60
	var today := Time.get_date_string_from_system()
	for id: String in ids:
		var info: Dictionary = infos[id]
		var item := _list.create_item(root)
		var time := Time.get_datetime_string_from_unix_time(int(info.get("created", 0)) + offset, true)
		item.set_metadata(0, id)
		item.set_text(0, ("● " if id == checkpoints.current else "") + _short(_name_shown(id)))
		item.set_text(1, time.get_slice(" ", 1).left(5) if time.begins_with(today) else time.substr(5, 11))
		var hint := "%s\n%s, %s\n%s, %s" % [_name_shown(id), time, T.t(BY.get(info.get("by", ""), "")), _count(int(info.get("files", 0)), "file"), String.humanize_size(int(info.get("bytes", 0)))]
		if int(info.get("not_kept", 0)) > 0:
			hint += "\n" + T.t("Too large to copy: %s") % _count(int(info["not_kept"]), "file")
		for missing: String in info.get("unsaved_not_kept", []):
			hint += "\n" + T.t("Not in it: ") + missing
		item.set_tooltip_text(0, hint)
		item.set_tooltip_text(1, hint)
		if info.get("by") == "restore":
			item.set_custom_color(0, _colors["dim"])
		if id == _selected:
			item.select(0)
	_used.text = T.t("Copies: %s") % String.humanize_size(checkpoints.store.files.used) if checkpoints.store.files.used > 0 else ""
	_show_notice()
	_show_buttons()


## The name that the plugin gives by itself is stored in English and shown in the
## language of the panel. Names that somebody chose stay as they are.
func _name_shown(id: String) -> String:
	var info: Dictionary = checkpoints.store.infos.get(id, {})
	var title := str(info.get("name", id))
	return T.t("Before the AI's changes") if info.get("by") == "auto" and title == checkpoints.AUTOMATIC else title


## The list is narrow, and what tells them apart is at the end of these names.
func _short(title: String) -> String:
	return title.replace(checkpoints.UNDOING, T.t("Undo: ")).replace(checkpoints.TAKING_BACK, T.t("Taken back: "))


func _show_notice() -> void:
	for button: Node in _notice_buttons.get_children():
		_notice_buttons.remove_child(button)
		button.queue_free()
	var text := ""
	var warning := true
	if not checkpoints.interrupted.is_empty():
		text = T.t("Godot stopped while files were being put back, so the project may be half old and half new. AI tools wait until you decide.")
		if not _message.is_empty() and _message["warning"]:
			text = "%s\n%s" % [_message["text"], text]  # why the last try did not work
		_button(_notice_buttons, T.t("Finish the undo"), T.t("Puts the rest back as well. Files that changed since then are left alone."), _on_finish.bind(true))
		_button(_notice_buttons, T.t("Go back"), T.t("The project becomes as it was before the undo."), _on_finish.bind(false))
	elif checkpoints.without:
		text = T.t("AI tools change the project WITHOUT copies. These changes cannot be undone here.")
		_button(_notice_buttons, T.t("Make copies again"), "", func() -> void: checkpoints.go_on_without_copies(false))
	elif not checkpoints.blocked.is_empty():
		text = T.t("AI tools cannot change anything now: ") + str(checkpoints.blocked["message"])
		if not checkpoints.blocked["files"].is_empty():
			text += "\n" + ", ".join(PackedStringArray(checkpoints.blocked["files"].slice(0, 3)))
		_button(_notice_buttons, T.t("Try again"), T.t("After you made room, or deleted old checkpoints."), _on_new)
		_button(_notice_buttons, T.t("Go on without copies"), T.t("Until you close Godot. What AI tools change then cannot be undone here."), func() -> void: checkpoints.go_on_without_copies(true))
	elif not _message.is_empty():
		text = _message["text"]
		warning = _message["warning"]
		if checkpoints.store.infos.has(_message["undo_id"]):
			_button(_notice_buttons, T.t("Take the undo back…") if not _message.get("back", false) else T.t("Undo again…"), T.t("Shows what will happen first."), _on_take_back)
		_button(_notice_buttons, T.t("Close"), "", func() -> void:
			_message = {}
			_show_state())
	elif not checkpoints.auto and checkpoints.current.is_empty():
		text = T.t("No checkpoint is made by itself: what AI tools change cannot be undone here.")
	elif checkpoints.store.infos.is_empty():
		text = T.t("No checkpoint yet. The first one is made when the first copies are ready, or right before an AI tool changes something.")
		warning = false
	elif _git_changed and not _selected.is_empty():
		text = T.t("The Git commit or branch changed since this checkpoint, so many of the files below may come from Git.")
	_notice.visible = not text.is_empty()
	_notice_text.text = text
	if warning:
		_notice_text.add_theme_color_override("font_color", _colors["warning"])
	else:
		_notice_text.remove_theme_color_override("font_color")


func _show_buttons() -> void:
	var ready: bool = is_instance_valid(checkpoints) and not _busy and checkpoints.interrupted.is_empty()
	var chosen := _choices.values().filter(func(choice: String) -> bool: return choice != KEEP).size()
	_new.disabled = not ready
	_delete.disabled = not ready or _selected.is_empty()
	_refresh.disabled = not ready or _selected.is_empty()
	_select_tools.disabled = not ready or not _rows.values().any(_is_of_tools)
	_select_outside.disabled = not ready
	# After a change of branch these are Git's files, not somebody's work.
	_select_outside.visible = not _git_changed and _rows.values().any(_is_outside)
	_select_none.disabled = not ready or chosen == 0
	_undo.disabled = not ready or chosen == 0
	_undo.text = T.t("Undo %d selected…") % chosen if chosen > 0 else T.t("Undo selected…")
	for button: Node in _notice_buttons.get_children():
		(button as Button).disabled = _busy


## Asks what changed since the selected checkpoint.
func _load_rows() -> void:
	if not is_instance_valid(checkpoints) or _selected.is_empty() or _busy:
		return
	_wanted += 1
	var mine := _wanted
	var id := _selected
	_later.stop()
	_refresh.text = T.t("Refresh")
	_refresh.remove_theme_color_override("font_color")
	_set_title(T.t("Looking at the files…"))
	var found: Dictionary = await checkpoints.changes_since(id)
	if mine != _wanted or not is_inside_tree() or id != _selected:
		return
	var before := _choices
	var known := _rows
	_rows = {}
	_choices = {}
	if found.has("error"):
		_git_changed = false
		_set_title(str(found["error"]["message"]))
	else:
		_git_changed = found["git_changed"]
		for row: Dictionary in found["rows"]:
			var path: String = row["path"]
			_rows[path] = row
			# A choice holds as long as the file is the one that was looked at.
			if known.has(path) and checkpoints.signature(known[path]) == checkpoints.signature(row) and known[path]["who"] == row["who"]:
				_choices[path] = before.get(path, KEEP)
			else:
				_choices[path] = RESTORE if row["allowed"] and not _picked else KEEP
		var title := T.t("%s since \"%s\"") % [_count(_rows.size(), "change"), _name_shown(id)]
		if not found.get("incomplete", []).is_empty():
			title += T.t(" — could not read: ") + ", ".join(PackedStringArray(found["incomplete"]))
		_set_title(title)
	_show_rows()
	_show_notice()
	_show_buttons()


func _show_rows() -> void:
	var selected := _selected_path()
	_rows_tree.clear()
	var root := _rows_tree.create_item()
	for path: String in _rows:
		var row: Dictionary = _rows[path]
		var item := _rows_tree.create_item(root)
		item.set_metadata(0, path)
		item.set_cell_mode(0, TreeItem.CELL_MODE_CHECK)
		item.set_editable(0, row["can"])
		item.set_checked(0, _choices[path] != KEEP)
		item.set_text(1, _name_of(row))
		item.set_text(2, T.t(CHANGE.get(row["change"], row["change"])))
		var origin: String = row.get("origin", "")
		item.set_text(3, T.t(WHO_BACK.get(origin, WHO.get(row["who"], row["who"]))))
		item.set_tooltip_text(1, _name_of(row) + (T.t("\nBy: ") + ", ".join(PackedStringArray(row["tools"])) if not row["tools"].is_empty() else ""))
		item.set_tooltip_text(2, T.t(CHANGE.get(row["change"], row["change"])))
		item.set_tooltip_text(3, T.t(WHO_BACK_HINT.get(origin, WHO_HINT.get(row["who"], ""))))
		if not row["can"]:
			item.set_custom_color(1, _colors["dim"])
			item.set_tooltip_text(0, T.t("Cannot be put back: ") + str(row["why_not"]))
		elif not row["allowed"]:
			item.set_custom_color(3, _colors["warning"])
		if path == selected:
			item.select(1)
	_show_row()


func _count(number: int, what: String) -> String:
	return T.count(number, what)


func _name_of(row: Dictionary) -> String:
	if not row["setting"].is_empty():
		return T.t("Project setting: ") + str(row["setting"])
	var text: String = row["path"].trim_prefix("res://")
	return text + " → " + str(row["to"]).trim_prefix("res://") if row["change"] == "renamed" else text


func _back(row: Dictionary) -> String:
	return SAVED if row.has("only_saved") else RESTORE


func _selected_path() -> String:
	var item := _rows_tree.get_selected()
	return str(item.get_metadata(0)) if item != null else ""


## The difference and the choices of the selected row.
func _show_row() -> void:
	var path := _selected_path()
	_diff.clear()
	_choice.clear()
	_choice.visible = _rows.has(path)
	_choice_hint.visible = false
	if not _rows.has(path):
		return
	var row: Dictionary = _rows[path]
	var hint := ""
	_choice.add_item(T.t("Leave it as it is"))
	_choice.set_item_metadata(0, KEEP)
	if row["can"] and row.has("only_saved"):
		_choice.add_item(T.t("Back to the file as it was saved then (now it is what was not saved at that time)"))
		_choice.set_item_metadata(1, SAVED)
	elif row["can"]:
		_choice.add_item(T.t("Back to the checkpoint"))
		_choice.set_item_metadata(1, RESTORE)
		if _has_unsaved_copy(row):
			_choice.add_item(T.t("Back to the file as it was saved then (without the unsaved changes of that time)"))
			_choice.set_item_metadata(2, SAVED)
	else:
		hint = T.t("Cannot be put back: ") + str(row["why_not"])
	if row["who"] == "both":
		var merged: Dictionary = checkpoints.without_tool_changes(_selected, row)
		_merged = merged.get("text")
		if merged.has("text"):
			_choice.add_item(T.t("Take out only the AI tools' changes"))
			_choice.set_item_metadata(_choice.item_count - 1, MERGE)
		else:
			hint = T.t("The AI tools' changes cannot be taken out alone: %s.") % merged["why"]
	if row["unsaved"] == "person":
		hint = T.t("It has unsaved changes of yours in the editor.") + ("\n" + hint if not hint.is_empty() else "")
	for i in _choice.item_count:
		if _choice.get_item_metadata(i) == _choices[path]:
			_choice.select(i)
	_choice_hint.text = hint
	_choice_hint.visible = not hint.is_empty()
	_show_difference_for(row)


## For "only the tools' changes": exactly what that would do to the file.
func _show_difference_for(row: Dictionary) -> void:
	_diff.clear()
	if _choices[row["path"]] == MERGE and _merged is String:
		_diff.add_text(T.t("This is what will change in the file as it is now:\n\n"))
		_show_difference(checkpoints.difference_of_merge(row, _merged, 400))
	else:
		# "Back to the checkpoint" brings unsaved work of that time back, too.
		var kept: Dictionary = checkpoints.store.detail(_selected).get("editor", {}) if _choices[row["path"]] != SAVED and not row.has("only_saved") else {}
		_show_difference(checkpoints.difference(row, 400, kept))


func _has_unsaved_copy(row: Dictionary) -> bool:
	var kept: Dictionary = checkpoints.store.detail(_selected).get("editor", {})
	return row["parts"].any(func(part: Dictionary) -> bool: return kept.has(part["path"]) and kept[part["path"]] != part["base"])


func _show_difference(difference: Dictionary) -> void:
	_diff.push_mono()
	for line: String in str(difference["text"]).split("\n"):
		var color: Color = _colors["added"] if line.begins_with("+") else _colors["removed"] if line.begins_with("-") else _colors["dim"] if line.begins_with("@@") else Color(0, 0, 0, 0)
		if color.a > 0:
			_diff.push_color(color)
		_diff.add_text(line + "\n")
		if color.a > 0:
			_diff.pop()
	if difference.get("cut", false):
		_diff.add_text(T.t("… (more lines are not shown)\n"))
	_diff.pop()


# ── Choosing ─────────────────────────────────────────────────────────────────

func _on_checkpoint_selected() -> void:
	var item := _list.get_selected()
	if item == null or _busy or str(item.get_metadata(0)) == _selected:
		return
	_selected = str(item.get_metadata(0))
	_picked = false
	_rows = {}
	_choices = {}
	_git_changed = false
	_show_rows()
	_show_buttons()
	_load_rows()


func _on_checked() -> void:
	var item := _rows_tree.get_edited()
	if item == null:
		return
	var path := str(item.get_metadata(0))
	_picked = true
	_choices[path] = _back(_rows[path]) if item.is_checked(0) and _rows[path]["can"] else KEEP
	item.select(1)
	_show_row()
	_show_buttons()


func _on_choice(index: int) -> void:
	var path := _selected_path()
	if not _rows.has(path):
		return
	_picked = true
	_choices[path] = _choice.get_item_metadata(index)
	_rows_tree.get_selected().set_checked(0, _choices[path] != KEEP)
	_show_difference_for(_rows[path])
	_show_buttons()


func _is_outside(row: Dictionary) -> bool:
	return row["who"] == "outside" and row["can"] and row["unsaved"] != "person"


## Also what a person undid and put back: it is still the work of the tools.
func _is_of_tools(row: Dictionary) -> bool:
	return row["allowed"] or (row.get("origin") in ["tool", "again"] and row["can"] and row["unsaved"] != "person")


func _on_select_tools() -> void:
	_picked = false
	for path: String in _rows:
		_choices[path] = _back(_rows[path]) if _is_of_tools(_rows[path]) else KEEP
	_show_rows()
	_show_buttons()


func _on_select_outside() -> void:
	_picked = true
	for path: String in _rows:
		if _is_outside(_rows[path]) and _choices[path] == KEEP:
			_choices[path] = RESTORE
	_show_rows()
	_show_buttons()


func _on_select_none() -> void:
	_picked = true
	for path: String in _rows:
		_choices[path] = KEEP
	_show_rows()
	_show_buttons()


# ── Doing ────────────────────────────────────────────────────────────────────

func _on_auto_toggled(on: bool) -> void:
	checkpoints.set_auto(on)


func _on_new() -> void:
	if _busy:
		return
	_busy = true
	_show_buttons()
	var made: Dictionary = await checkpoints.begin_alone(T.t("Checkpoint"), "person")
	_busy = false
	if not is_inside_tree():
		return
	if made.has("id"):
		_selected = made["id"]
		_picked = false
		_rows = {}
		_choices = {}
		_message = {}
	else:
		_tell(_text_of_error(made), true)
	_show_state()
	_load_rows()


func _on_delete() -> void:
	if _selected.is_empty():
		return
	_confirm_delete.dialog_text = T.t("\"%s\" and the copies that only it needs will be deleted.\nNo file of the project changes, but you cannot go back to this point any more.") % _name_shown(_selected)
	_to_delete = _selected  # the list can change behind the question
	_confirm_delete.popup_centered()


func _on_delete_confirmed() -> void:
	if _busy or not checkpoints.store.infos.has(_to_delete):
		return
	_busy = true
	var problem: String = await checkpoints.delete_checkpoint(_to_delete)
	_busy = false
	if is_inside_tree():
		if not problem.is_empty():
			_tell(problem, true)
		_show_state()
		_load_rows()


func _on_take_back() -> void:
	_selected = _message["undo_id"]
	_picked = true  # what the undo wrote, and nothing else
	_rows = {}
	_choices = {}
	_show_state()
	await _load_rows()
	# Only what the undo wrote: what was changed since then is not part of it.
	var own: Array = checkpoints.only_from_restore(_rows.values(), _selected)
	for path: String in _rows:
		_choices[path] = _back(_rows[path]) if _rows[path]["can"] and _rows[path] in own else KEEP
	_show_rows()
	_show_buttons()
	if not _undo.disabled:
		_on_undo()


## Says what will happen, in groups: what only tools did comes last, what needs
## a decision first.
func _on_undo() -> void:
	if _asking:
		return
	_asking = true
	var using: Variant = null
	var asked := {}
	while is_inside_tree() and not _busy and not _undo.disabled:
		asked = _marked()
		using = await checkpoints.files_using(_rows.values().filter(func(row: Dictionary) -> bool: return _choices[row["path"]] != KEEP))
		if asked == _marked():
			break  # else something else was marked while this looked
	_asking = false
	if not is_inside_tree() or _busy or _undo.disabled:
		return
	var groups := {"both": [], "unsaved": [], "undo": [], "merge": [], "other": [], "back": [], "tool": []}
	var scenes := false
	for path: String in _rows:
		var row: Dictionary = _rows[path]
		if _choices[path] == KEEP:
			continue
		var group := "merge" if _choices[path] == MERGE else "unsaved" if row["unsaved"] == "person" else {"again": "tool", "tool": "back", "both": "both", "mixed": "both", "undo": "undo"}.get(row.get("origin", ""), {"both": "both", "tool": "tool"}.get(row["who"], "other"))
		groups[group].append(_name_of(row))
		scenes = scenes or row["setting"].is_empty()
	_confirm_text.clear()
	var chosen: Array = _rows.values().filter(func(row: Dictionary) -> bool: return _choices[row["path"]] != KEEP)
	var back: bool = checkpoints.takes_undo_back(_selected, chosen)
	var headings := {
		"both": T.t("CAREFUL: changed by AI tools AND by somebody else, perhaps you. ALL these changes go away, not only those of the AI tools:"),
		"unsaved": T.t("CAREFUL: these have unsaved changes of yours in the editor. Your changes go away, too:"),
		"other": T.t("CAREFUL: changed by you or outside Godot, not by AI tools. These changes go away:"),
		"undo": T.t("Put back by you when you took an undo back. They are undone again:") if checkpoints.undoes_again(_selected, chosen) else T.t("Put back by you with an earlier undo. That undo is taken back:"),
		"merge": T.t("Only the AI tools' changes are taken out:"),
		"back": T.t("Changed by AI tools, undone, and put back by you:"),
		"tool": T.t("Changed by AI tools:"),
	}
	var warned := ["both", "unsaved", "other"]
	for group: String in headings:
		var names: Array = groups[group]
		if names.is_empty():
			continue
		if group in warned:
			_confirm_text.push_color(_colors["warning"])
		_confirm_text.add_text("%s\n" % headings[group])
		if group in warned:
			_confirm_text.pop()
		for name: String in names.slice(0, 200):
			_confirm_text.add_text("    %s\n" % name)
		if names.size() > 200:
			_confirm_text.add_text(T.t("    … and %d more\n") % (names.size() - 200))
		_confirm_text.add_text("\n")
	var cannot: Array = _rows.values().filter(func(row: Dictionary) -> bool: return not row["can"])
	if not cannot.is_empty():
		_confirm_text.add_text(T.t("Cannot be put back, and stay as they are:\n"))
		for row: Dictionary in cannot:
			_confirm_text.add_text("    %s: %s\n" % [_name_of(row), row["why_not"]])
		_confirm_text.add_text("\n")
	if using == null:
		_confirm_text.add_text("\n" + checkpoints.NOT_SEARCHED + "\n")
	elif not using.is_empty():
		_confirm_text.add_text(T.t("These files use some of them, and stay as they are:\n"))
		for path: String in using.slice(0, 10):
			_confirm_text.add_text("    %s\n" % _name_of_user(path))
		if using.size() > 10:
			_confirm_text.add_text(T.t("    … and more\n"))
		_confirm_text.add_text("\n")
	_confirm_text.add_text(T.t("Everything is copied first, so you can take this back.\n"))
	if scenes:
		_confirm_text.add_text(T.t("Open scenes and scripts are loaded again: Ctrl+Z does not go further back in them.\n"))
	_shown = asked
	_shown["back"] = back
	_confirm.title = T.t("Take the undo back?") if _shown["back"] else T.t("Undo these changes?")
	_confirm.ok_button_text = T.t("Take it back") if _shown["back"] else T.t("Undo")
	_confirm.popup_centered()


## A file, or a setting in project.godot, that uses something.
func _name_of_user(path: String) -> String:
	return T.t("Project setting: ") + path.get_slice("#", 1) if path.begins_with("res://project.godot#") else path.trim_prefix("res://")


## What is marked to be undone now: {id, choices}
func _marked() -> Dictionary:
	var choices := {}
	for path: String in _choices:
		if _choices[path] != KEEP:
			choices[path] = {"do": "merge" if _choices[path] == MERGE else "restore", "saved_version": _choices[path] == SAVED, "seen": checkpoints.signature(_rows[path])}
	return {"id": _selected, "choices": choices}


func _on_confirmed() -> void:
	if _busy or _shown.is_empty():
		return
	# Not what the list says by now: it may have been loaded again meanwhile.
	var shown := _shown
	var back: bool = shown.get("back", false)
	_shown = {}
	_busy = true
	_wanted += 1
	_set_title(T.t("Putting files back…"))
	_show_buttons()
	var answer: Dictionary = await checkpoints.restore(shown["id"], shown["choices"], true)
	_busy = false
	if not is_inside_tree():
		return
	if answer.has("error"):
		_tell(_text_of_error(answer), true)
	else:
		# What was marked by hand is done. What was left out by hand still is.
		_picked = _picked and _rows.values().any(func(row: Dictionary) -> bool: return row["allowed"] and _choices[row["path"]] == KEEP)
		var result: Dictionary = answer["result"]
		var number := _count(result.get("restored", []).size(), "change")
		var text := (T.t("Done: the undo is taken back (%s).") if back else T.t("Done: %s undone.")) % number
		var broken: Array = result.get("broken_now", [])
		if not broken.is_empty():
			text += T.t("\nThese files no longer load: ") + ", ".join(PackedStringArray(broken.map(func(one: Variant) -> String: return str(one))))
		elif not result.get("also_look_at", []).is_empty():
			text += T.t(" These files use them, and stayed as they are: ") + ", ".join(PackedStringArray(result["also_look_at"].slice(0, 5).map(_name_of_user)))
		for note: String in result.get("notes", []):
			text += "\n" + note.replace("The user", "You").replace("the files in still_open", ", ".join(PackedStringArray(result.get("still_open", []))))
		if result.has("warning"):
			text += "\n" + result["warning"].replace("the user can", "you can").replace("in the MCP Pro panel, tab History,", "in this list")
		_tell(text, not broken.is_empty() or result.has("notes") or result.has("warning"), result.get("undo_id", ""), back)
	_scroll.scroll_vertical = 0  # what happened is said at the top
	_show_state()
	_load_rows()


func _on_finish(go_on: bool) -> void:
	if _busy:
		return
	_busy = true
	_show_buttons()
	var answer: Dictionary = await checkpoints.finish_interrupted(go_on)
	_busy = false
	if not is_inside_tree():
		return
	if answer.has("error"):
		_tell(_text_of_error(answer), true)
	else:
		var left: Array = answer["result"]["left_alone"]
		_tell((T.t("The undo is finished.") if go_on else T.t("The project is as it was before the undo.")) + (T.t(" Changed since then, and left as they are: ") + ", ".join(PackedStringArray(left)) if not left.is_empty() else "") + ("\n" + answer["result"]["warning"].replace("the user can", "you can").replace("in the MCP Pro panel, tab History,", "in this list") if answer["result"].has("warning") else ""), not left.is_empty() or answer["result"].has("warning"))
	_show_state()
	_load_rows()


func _tell(text: String, warning: bool, undo_id: String = "", back := false) -> void:
	_message = {"text": text, "warning": warning, "undo_id": undo_id, "back": back}


func _text_of_error(answer: Dictionary) -> String:
	var error: Dictionary = answer["error"]
	var data: Variant = error.get("data")
	var suggestion: String = str(data.get("suggestion", "")) if data is Dictionary else ""
	return str(error["message"]) + (" " + suggestion if not suggestion.is_empty() and not "checkpoint_" in suggestion else "")
