@tool
extends VBoxContainer

var websocket_server: Node = null
var command_router: Node = null

const MAX_LOG_ENTRIES := 200
const PanelColors := preload("res://addons/godot_mcp/ui/panel_colors.gd")
const HistoryTab := preload("res://addons/godot_mcp/ui/history_tab.gd")
const T := preload("res://addons/godot_mcp/ui/panel_text.gd")
const UpdateCheck := preload("res://addons/godot_mcp/ui/update_check.gd")

const BASE_PORT := 6505
const MAX_PORT := 6509

var _colors := PanelColors.on([Color(0.2, 0.2, 0.2)])  # readable in the theme of the editor

# Header
var _status_icon: Label
var _status_label: Label
var _client_count_label: Label
var _update_button: Button
var _update_line: HBoxContainer  # what came of the button; hidden until then
var _update_text: Label
var _update_page: Button

# Tabs
var _tab_container: TabContainer

# Activity tab
var _show_details_check: CheckBox
var _log_container: VBoxContainer
var _log_scroll: ScrollContainer

# Clients tab
var _port_labels: Dictionary = {}  # port -> {icon: Label, label: Label}
var _clients_scroll: ScrollContainer
var _port_rows: VBoxContainer
var _no_port_label: Label

# Tools tab
var _filter_edit: LineEdit
var _tools_container: VBoxContainer
var _history_tab: HistoryTab
var _tool_checkboxes: Dictionary = {}  # method_name -> CheckBox


func _ready() -> void:
	_colors = PanelColors.of(self)
	# The panel has its own words, in English or the editor's language (panel_text.gd).
	# Godot would translate the few words that its own editor uses as well
	# ("History" even into the name of another dock).
	auto_translate_mode = Node.AUTO_TRANSLATE_MODE_DISABLED
	_build_ui()


func _notification(what: int) -> void:
	if what == NOTIFICATION_THEME_CHANGED and is_node_ready():
		_on_theme.call_deferred()


## The editor can get another theme while it runs.
func _on_theme() -> void:
	if not is_inside_tree():
		return
	_colors = PanelColors.of(self)
	for info: Dictionary in _port_labels.values():
		_color(info["icon"], info["icon"].get_meta("mcp_color"))
	_color(_status_icon, _status_icon.get_meta("mcp_color"))
	for entry: Node in _log_container.get_children():
		for one: Node in entry.get_children():
			_color(one, one.get_meta("mcp_color"))


## Gives a text one of PanelColors.COLORS.
func _color(control: Control, color: String) -> void:
	var kind := "default_color" if control is RichTextLabel else "font_color"
	if control.get_meta("mcp_color", "") != color or control.get_theme_color(kind) != _colors[color]:
		control.set_meta("mcp_color", color)
		control.add_theme_color_override(kind, _colors[color])


func setup(ws_server: Node, cmd_router: Node = null) -> void:
	# A second setup() — plugin reload, or re-entering the tree — used to stack
	# another set of connections on top of the previous server's, so callbacks
	# fired twice and connect() could error on a repeat.
	_disconnect_server_signals()

	websocket_server = ws_server
	command_router = cmd_router

	if is_instance_valid(websocket_server):
		websocket_server.client_connected.connect(_on_client_connected)
		websocket_server.client_disconnected.connect(_on_client_disconnected)
		# Neither signal is guaranteed on an older/newer server node; reaching
		# for a missing one raises instead of simply skipping it.
		if websocket_server.has_signal("command_completed"):
			websocket_server.command_completed.connect(_on_command_completed)
		elif websocket_server.has_signal("command_executed"):
			websocket_server.command_executed.connect(_on_command_executed)

	if command_router:
		_populate_tools_list()
		_history_tab.setup(command_router.checkpoints)


## Drops any connections made by a previous setup() call.
func _disconnect_server_signals() -> void:
	if not is_instance_valid(websocket_server):
		return
	var pairs := [
		["client_connected", _on_client_connected],
		["client_disconnected", _on_client_disconnected],
		["command_completed", _on_command_completed],
		["command_executed", _on_command_executed],
	]
	for pair: Array in pairs:
		var sig: String = pair[0]
		var callable: Callable = pair[1]
		if websocket_server.has_signal(sig) and websocket_server.is_connected(sig, callable):
			websocket_server.disconnect(sig, callable)


func _exit_tree() -> void:
	_disconnect_server_signals()


func _build_ui() -> void:
	# Header bar
	var header := HBoxContainer.new()
	add_child(header)

	_status_icon = Label.new()
	_status_icon.text = "●"
	_color(_status_icon, "bad")
	header.add_child(_status_icon)

	_status_label = Label.new()
	_status_label.text = T.t(" MCP Pro: Waiting for connection...")
	header.add_child(_status_label)

	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header.add_child(spacer)

	_client_count_label = Label.new()
	_client_count_label.text = T.t("Clients: %d") % 0
	header.add_child(_client_count_label)
	_build_update_check(header)

	# Separator
	var sep := HSeparator.new()
	add_child(sep)

	# TabContainer
	_tab_container = TabContainer.new()
	_tab_container.size_flags_vertical = Control.SIZE_EXPAND_FILL
	add_child(_tab_container)

	_build_activity_tab()
	_history_tab = HistoryTab.new()
	_tab_container.add_child(_history_tab)
	_build_clients_tab()
	_build_tools_tab()
	for i in _tab_container.get_tab_count():
		_tab_container.set_tab_title(i, T.t(_tab_container.get_tab_title(i)))


func _build_update_check(header: HBoxContainer) -> void:
	_update_button = Button.new()
	_update_button.text = T.t("Check for updates")
	_update_button.tooltip_text = T.t("Asks GitHub for the number of the newest version. The add-on does that only when you press this, and sends nothing about you, your project or this version.")
	_update_button.pressed.connect(_on_check_for_updates)
	header.add_child(_update_button)

	_update_line = HBoxContainer.new()
	_update_line.visible = false
	add_child(_update_line)
	_update_text = Label.new()
	_update_text.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_update_text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART  # must not widen the dock
	_update_line.add_child(_update_text)
	_update_page = Button.new()
	_update_page.text = T.t("Open the page")
	_update_page.tooltip_text = UpdateCheck.PAGE
	_update_page.pressed.connect(func() -> void: OS.shell_open(UpdateCheck.PAGE))
	_update_line.add_child(_update_page)
	var close := Button.new()
	close.text = T.t("Close")
	close.pressed.connect(func() -> void: _update_line.hide())
	_update_line.add_child(close)


func _on_check_for_updates() -> void:
	_update_button.disabled = true
	_update_text.text = T.t("Asking GitHub...")
	_update_page.visible = false
	_update_line.visible = true
	var check := UpdateCheck.new()
	add_child(check)
	var answer: Dictionary = await check.ask()
	check.queue_free()
	_update_text.text = answer["text"]
	_update_page.visible = true
	_update_button.disabled = false


func _build_activity_tab() -> void:
	var vbox := VBoxContainer.new()
	vbox.name = "Activity"
	vbox.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_tab_container.add_child(vbox)

	# Controls row
	var controls := HBoxContainer.new()
	vbox.add_child(controls)

	_show_details_check = CheckBox.new()
	_show_details_check.text = T.t("Show Response Details")
	_show_details_check.button_pressed = false
	_show_details_check.toggled.connect(_on_show_details_toggled)
	controls.add_child(_show_details_check)

	var ctrl_spacer := Control.new()
	ctrl_spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	controls.add_child(ctrl_spacer)

	var clear_btn := Button.new()
	clear_btn.text = T.t("Clear")
	clear_btn.pressed.connect(_on_clear_log)
	controls.add_child(clear_btn)

	# Log scroll
	_log_scroll = ScrollContainer.new()
	_log_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_log_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_log_scroll.custom_minimum_size.y = 80 * EditorInterface.get_editor_scale()
	vbox.add_child(_log_scroll)

	_log_container = VBoxContainer.new()
	_log_container.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_log_scroll.add_child(_log_container)


func _build_clients_tab() -> void:
	var vbox := VBoxContainer.new()
	vbox.name = "Clients"
	_tab_container.add_child(vbox)

	_clients_scroll = ScrollContainer.new()
	_clients_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_clients_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	vbox.add_child(_clients_scroll)
	_port_rows = VBoxContainer.new()
	_port_rows.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_clients_scroll.add_child(_port_rows)

	_no_port_label = Label.new()
	_no_port_label.text = T.t("  No usable port in godot_mcp_pro/allowed_ports: connecting to no server")
	_no_port_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART  # must not widen the dock
	_no_port_label.visible = false
	_port_rows.add_child(_no_port_label)

	_show_ports(range(BASE_PORT, MAX_PORT + 1))


## One row for each port.
func _show_ports(ports: Array) -> void:
	for info: Dictionary in _port_labels.values():
		info["row"].queue_free()
	_port_labels.clear()
	# A long list must not make the panel higher than the five rows do.
	var few := ports.size() <= MAX_PORT - BASE_PORT + 1
	_clients_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED if few else ScrollContainer.SCROLL_MODE_AUTO
	_clients_scroll.custom_minimum_size.y = 0.0 if few else 80 * EditorInterface.get_editor_scale()
	for p: int in ports:
		var row := HBoxContainer.new()
		_port_rows.add_child(row)

		var icon := Label.new()
		icon.text = "○"
		_color(icon, "bad")
		row.add_child(icon)

		var lbl := Label.new()
		lbl.text = T.t("  Port %d  —  Disconnected") % p
		row.add_child(lbl)

		_port_labels[p] = {"icon": icon, "label": lbl, "row": row}


## The ports of allowed_ports, which can change while the editor runs; without it the usual ones.
func _ports_to_show() -> Array:
	if websocket_server.has_method("is_no_port_allowed") and websocket_server.is_no_port_allowed():
		return []
	var allowed: Array = websocket_server.get_allowed_ports() if websocket_server.has_method("get_allowed_ports") else []
	return range(BASE_PORT, MAX_PORT + 1) if allowed.is_empty() else allowed


func _build_tools_tab() -> void:
	var vbox := VBoxContainer.new()
	vbox.name = "Tools"
	vbox.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_tab_container.add_child(vbox)

	# Controls
	var controls := HBoxContainer.new()
	vbox.add_child(controls)

	_filter_edit = LineEdit.new()
	_filter_edit.placeholder_text = T.t("Filter tools...")
	_filter_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_filter_edit.text_changed.connect(_on_filter_changed)
	controls.add_child(_filter_edit)

	var enable_all_btn := Button.new()
	enable_all_btn.text = T.t("Enable All")
	enable_all_btn.pressed.connect(_on_enable_all)
	controls.add_child(enable_all_btn)

	var disable_all_btn := Button.new()
	disable_all_btn.text = T.t("Disable All")
	disable_all_btn.pressed.connect(_on_disable_all)
	controls.add_child(disable_all_btn)

	# Scroll
	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.custom_minimum_size.y = 80 * EditorInterface.get_editor_scale()
	vbox.add_child(scroll)

	_tools_container = VBoxContainer.new()
	_tools_container.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(_tools_container)


func _populate_tools_list() -> void:
	if not command_router:
		return

	# Clear existing
	for child in _tools_container.get_children():
		child.queue_free()
	_tool_checkboxes.clear()

	var methods: Array = command_router.get_available_methods()
	methods.sort()

	for method_name: String in methods:
		var cb := CheckBox.new()
		cb.text = method_name
		cb.button_pressed = not command_router.is_tool_disabled(method_name)
		cb.toggled.connect(_on_tool_toggled.bind(method_name))
		_tools_container.add_child(cb)
		_tool_checkboxes[method_name] = cb


func _process(_delta: float) -> void:
	# A freed Node is still truthy in GDScript, so after a plugin reload this
	# ran every frame against a dangling instance.
	if not is_instance_valid(websocket_server):
		return

	var count: int = websocket_server.get_client_count()
	_client_count_label.text = T.t("Clients: %d") % count

	var ports := _ports_to_show()
	if ports != _port_labels.keys():
		_show_ports(ports)
	_no_port_label.visible = ports.is_empty()

	var any_stale := false
	if websocket_server.has_method("is_port_stale"):
		for p: int in ports:
			if websocket_server.is_port_stale(p):
				any_stale = true
				break

	if count > 0:
		_color(_status_icon, "good")
		_status_label.text = T.t(" MCP Pro: Connected")
	elif any_stale:
		_color(_status_icon, "warning")
		_status_label.text = T.t(" MCP Pro: ⚠ Reconnecting (stale connection detected)...")
	else:
		_color(_status_icon, "bad")
		_status_label.text = T.t(" MCP Pro: Waiting for connection...")

	# Update clients tab
	_update_clients_tab()


func _update_clients_tab() -> void:
	var connected_ports: Array[int] = []
	if websocket_server.has_method("get_connected_ports"):
		connected_ports = websocket_server.get_connected_ports()

	for p: int in _port_labels:
		var info: Dictionary = _port_labels[p]
		var icon: Label = info["icon"]
		var lbl: Label = info["label"]

		var is_stale := false
		if websocket_server.has_method("is_port_stale"):
			is_stale = websocket_server.is_port_stale(p)

		if p in connected_ports:
			var time_str := ""
			if websocket_server.has_method("get_port_connect_time"):
				var elapsed: float = websocket_server.get_port_connect_time(p)
				if elapsed >= 0:
					var mins := int(elapsed) / 60
					var secs := int(elapsed) % 60
					time_str = "  (%dm %02ds)" % [mins, secs]

			var idle_str := ""
			if websocket_server.has_method("get_port_idle_time"):
				var idle: float = websocket_server.get_port_idle_time(p)
				if idle >= 2.0:
					idle_str = T.t("  · idle %.0fs") % idle

			icon.text = "●"
			_color(icon, "good")
			lbl.text = T.t("  Port %d  —  Connected%s%s") % [p, time_str, idle_str]
		elif is_stale:
			icon.text = "◐"
			_color(icon, "warning")
			lbl.text = T.t("  Port %d  —  ⚠ Stale (reconnecting)") % p
		else:
			icon.text = "○"
			_color(icon, "bad")
			lbl.text = T.t("  Port %d  —  Disconnected") % p


# --- Activity callbacks ---

func _on_client_connected() -> void:
	_add_log(T.t("Client connected"), "good")


func _on_client_disconnected() -> void:
	_add_log(T.t("Client disconnected"), "bad")


func _on_command_executed(method: String, ok: bool) -> void:
	var color := "good" if ok else "bad"
	var status_icon := "OK" if ok else "ERR"
	_add_log("[%s] %s" % [status_icon, method], color)


func _on_command_completed(method: String, ok: bool, response: String, source_port: int) -> void:
	var color := "good" if ok else "bad"
	var status_icon := "OK" if ok else "ERR"
	_add_log("[%s] %s (port %d)" % [status_icon, method, source_port], color, response)


func _on_clear_log() -> void:
	for child in _log_container.get_children():
		child.queue_free()


func _on_show_details_toggled(on: bool) -> void:
	for entry in _log_container.get_children():
		if entry is VBoxContainer and entry.get_child_count() > 1:
			entry.get_child(1).visible = on


func _add_log(text: String, color: String = "dim", response: String = "") -> void:
	if _log_container == null:
		return

	var entry := VBoxContainer.new()
	_log_container.add_child(entry)

	var label := Label.new()
	var time_str := Time.get_time_string_from_system()
	label.text = "[%s] %s" % [time_str, text]
	_color(label, color)
	label.add_theme_font_size_override("font_size", int(12 * EditorInterface.get_editor_scale()))
	entry.add_child(label)

	if not response.is_empty():
		var detail := RichTextLabel.new()
		var preview := response.substr(0, 500)
		if response.length() > 500:
			preview += "..."
		detail.text = preview
		detail.fit_content = true
		detail.scroll_active = false
		_color(detail, "dim")
		detail.add_theme_font_size_override("normal_font_size", int(11 * EditorInterface.get_editor_scale()))
		detail.custom_minimum_size.y = 0
		detail.visible = _show_details_check.button_pressed if _show_details_check else false
		entry.add_child(detail)

	# Limit entries
	while _log_container.get_child_count() > MAX_LOG_ENTRIES:
		var old: Node = _log_container.get_child(0)
		_log_container.remove_child(old)
		old.queue_free()

	# Auto scroll to bottom
	_auto_scroll.call_deferred()


func _auto_scroll() -> void:
	if _log_scroll:
		_log_scroll.scroll_vertical = int(_log_scroll.get_v_scroll_bar().max_value)


# --- Tools callbacks ---

func _on_filter_changed(filter: String) -> void:
	for method_name: String in _tool_checkboxes:
		var cb: CheckBox = _tool_checkboxes[method_name]
		cb.visible = filter.is_empty() or method_name.containsn(filter)


func _on_tool_toggled(enabled: bool, method_name: String) -> void:
	if command_router and command_router.has_method("set_tool_disabled"):
		command_router.set_tool_disabled(method_name, not enabled)


func _on_enable_all() -> void:
	if command_router and command_router.has_method("set_all_tools_disabled"):
		command_router.set_all_tools_disabled(false)
	for method_name: String in _tool_checkboxes:
		_tool_checkboxes[method_name].set_pressed_no_signal(true)


func _on_disable_all() -> void:
	if command_router and command_router.has_method("set_all_tools_disabled"):
		command_router.set_all_tools_disabled(true)
	for method_name: String in _tool_checkboxes:
		_tool_checkboxes[method_name].set_pressed_no_signal(false)
