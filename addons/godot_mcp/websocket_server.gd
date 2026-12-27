@tool
extends Node

## Multi-connection WebSocket client.
## Connects to multiple Node.js MCP server instances on ports 6505-6514.
## Each Claude Code session gets its own port; Godot talks to all of them.
## Ports 6505-6509: MCP servers (stdio), 6510-6514: CLI tool connections.
##
## Limiting which servers this editor talks to (see README, "One editor, one
## server"):
## - Project setting godot_mcp_pro/allowed_ports (or env GODOT_MCP_ALLOWED_PORTS),
##   e.g. "6506" or "6506,6591": only these ports are dialled. Any port from 1
##   to 65535 will do; the server needs the same one in GODOT_MCP_PORT. A value
##   without a usable port connects to nothing: whoever limits the ports does
##   not mean every server.
## - A server started with GODOT_MCP_EXCLUSIVE=1 marks its registry entry
##   exclusive; while such a server is announced, the editor talks to it alone
##   (the lowest such port if there are several).
## - A server started with GODOT_MCP_PROJECT=<project dir> is only dialled by
##   the editor that has that project open. This holds for allowed_ports, too.
##   Servers from 1.25 on ask for the project ("identify") and send nothing to
##   another one, so they are dialled all the same: they know links to the
##   folder, and can tell the AI which project is open instead.

signal client_connected()
signal client_disconnected()
signal message_received(text: String)
signal command_executed(method: String, success: bool)
signal command_completed(method: String, success: bool, response: String, source_port: int)

var command_router: Node

const BASE_PORT := 6505
const MAX_PORT := 6514
const RECONNECT_INTERVAL := 3.0
const BUFFER_SIZE := 16 * 1024 * 1024  # 16MB
const PING_INTERVAL := 5.0  # send ping every N seconds while connected
const INACTIVITY_TIMEOUT := 30.0  # force-close if no message received for N seconds
const HANDSHAKE_TIMEOUT := 10.0  # give up on a socket stuck CONNECTING/CLOSING
## Optional, opt-in. See SECURITY.md — this defends against other users on a
## shared machine and against cross-project mix-ups, NOT against a process
## running as you, which can read the token file just as a real server does.
const TOKEN_PATH := "user://mcp_auth_token"
const TOKEN_SETTING := "godot_mcp_pro/require_connection_token"
const AUTH_TIMEOUT := 5.0  # close a peer that has not authenticated in time
## Port registry. Servers since v1.17.2 announce their port by writing a file
## named after it into <home>/.godot-mcp-pro/ports and <temp>/godot-mcp-pro/ports.
## Once such a folder exists, only announced ports are dialled. Dialling ports
## with nobody listening makes Godot print "Unable to set TCP no delay option"
## on macOS 27, once per attempt.
const REGISTRY_POLL_INTERVAL := 1.0
## Ports that keep failing are retried less often: every failed dial doubles
## the wait, capped here. A lost connection is retried after 3s, then 6s, 12s,
## 24s, 30s; a port that never connects is retried after 6s, 12s, 24s, 30s.
const MAX_RECONNECT_INTERVAL := 30.0
## An announced port that fails this many times in a row is treated as left
## behind by a server that crashed, and is not dialled again until a server
## writes a new entry for it.
const MAX_REGISTERED_FAILURES := 5
const ALLOWED_PORTS_SETTING := "godot_mcp_pro/allowed_ports"
const HIGHEST_PORT := 65535  # for allowed_ports; BASE_PORT to MAX_PORT is what is searched without it

# Per-port connection state
var _peers: Dictionary = {}  # port -> WebSocketPeer
var _connected: Dictionary = {}  # port -> bool
var _timers: Dictionary = {}  # port -> float (reconnect countdown)
var _connect_times: Dictionary = {}  # port -> float (elapsed seconds since connect)
var _last_activity: Dictionary = {}  # port -> float (seconds since last received message)
var _ping_timers: Dictionary = {}  # port -> float (seconds since last sent ping)
var _stale_ports: Dictionary = {}  # port -> bool (heartbeat timeout flag, exposed to UI)
var _handshake_timers: Dictionary = {}  # port -> float (seconds stuck CONNECTING/CLOSING)
var _authed: Dictionary = {}  # port -> bool (token accepted, or auth not required)
var _auth_timers: Dictionary = {}  # port -> float (seconds awaiting auth)
var _auth_token: String = ""  # empty when the token requirement is off
var _running: bool = false
var _registry_active: bool = false  # a registry folder exists: dial announced ports only
var _registered: Dictionary = {}  # port -> String (entry contents, to spot a new server)
var _registry_timer: float = 0.0
var _retry_delay: Dictionary = {}  # port -> float (current reconnect interval)
var _fail_streak: Dictionary = {}  # port -> int (dials in a row that never reached OPEN)
var _entry_info: Dictionary = {}  # port -> {"exclusive": bool, "project": String} from the registry
var _allowed_ports: Dictionary = {}  # port -> true; empty = no limit, unless _no_port_allowed
var _no_port_allowed: bool = false  # allowed_ports is set, but has no usable port
var _ports: Array[int] = []  # the ports that _process looks after
var _ports_told: String = ""  # the allowed_ports value the last warning was about
var _project_dir: String = ""


func start_server() -> void:
	_running = true
	_auth_token = _prepare_auth_token()
	_project_dir = _normalize_project_dir(ProjectSettings.globalize_path("res://"))
	_registered.clear()
	_refresh_registry()
	for p in _ports:
		_connected[p] = false
		_timers[p] = 0.0
		_retry_delay[p] = RECONNECT_INTERVAL
		if _may_dial(p):
			_try_connect(p)
	if _no_port_allowed:
		print("[MCP] Connecting to no MCP server: no usable port in allowed_ports")
	elif _registry_active:
		print("[MCP] Connecting to MCP servers listed in the port registry (%s)" % describe_ports())
	else:
		print("[MCP] Connecting to %s" % describe_ports())


func stop_server() -> void:
	_running = false
	for p in _peers:
		var ws: WebSocketPeer = _peers[p]
		if ws:
			ws.close(1000, "Plugin shutting down")
	_peers.clear()
	_connected.clear()
	_timers.clear()
	_connect_times.clear()
	_last_activity.clear()
	_ping_timers.clear()
	_stale_ports.clear()
	_handshake_timers.clear()
	_authed.clear()
	_auth_timers.clear()
	_retry_delay.clear()
	_fail_streak.clear()
	_registered.clear()
	_entry_info.clear()
	print("[MCP] WebSocket client stopped")


func get_client_count() -> int:
	var count: int = 0
	for p in _connected:
		if _connected[p]:
			count += 1
	return count


func get_connected_ports() -> Array[int]:
	var ports: Array[int] = []
	for p: int in _connected:
		if _connected[p]:
			ports.append(p)
	return ports


## The ports of allowed_ports in order; empty when there is no limit (or no usable port).
func get_allowed_ports() -> Array[int]:
	var ports: Array[int] = []
	ports.assign(_allowed_ports.keys())
	ports.sort()
	return ports


## Whether allowed_ports is set without a usable port, so that nothing is dialled.
func is_no_port_allowed() -> bool:
	return _no_port_allowed


## For the log. Only a port outside the usual range changes the wording.
func describe_ports() -> String:
	if _no_port_allowed:
		return "no ports"
	for p: int in _allowed_ports:
		if not _is_searched(p):
			return "%s %s" % ["port" if _allowed_ports.size() == 1 else "ports", ", ".join(get_allowed_ports().map(str))]
	return "ports %d-%d" % [BASE_PORT, MAX_PORT]


func get_port_connect_time(port: int) -> float:
	return _connect_times.get(port, -1.0)


func get_port_idle_time(port: int) -> float:
	return _last_activity.get(port, -1.0)


func is_port_stale(port: int) -> bool:
	return _stale_ports.get(port, false)


func _try_connect(p: int) -> void:
	var ws := WebSocketPeer.new()
	ws.outbound_buffer_size = BUFFER_SIZE
	ws.inbound_buffer_size = BUFFER_SIZE
	var err := ws.connect_to_url("ws://127.0.0.1:%d" % p)
	if err == OK:
		_peers[p] = ws
	else:
		_peers[p] = null
		_back_off(p)


## Folders a server may have written its registry entries to. Node takes the
## temp folder from $TMPDIR while Godot on macOS asks the OS, so every
## plausible candidate is read; the home folder is the one both agree on.
func _registry_dirs() -> PackedStringArray:
	var dirs := PackedStringArray()
	var home := OS.get_environment("USERPROFILE") if OS.get_name() == "Windows" else OS.get_environment("HOME")
	if not home.is_empty():
		dirs.append(home.path_join(".godot-mcp-pro").path_join("ports"))
	var temps := PackedStringArray()
	if OS.has_method("get_temp_dir"):
		temps.append(str(OS.call("get_temp_dir")))
	for v in ["TMPDIR", "TEMP", "TMP"]:
		temps.append(OS.get_environment(v))
	if OS.get_name() != "Windows":
		temps.append("/tmp")
	for t in temps:
		if t.is_empty():
			continue
		var d := t.replace("\\", "/").trim_suffix("/").path_join("godot-mcp-pro").path_join("ports")
		if not dirs.has(d):
			dirs.append(d)
	return dirs


func _refresh_registry() -> void:
	_allowed_ports = _read_allowed_ports()
	_ports = _ports_to_watch()
	var found: Dictionary = {}
	var any_dir := false
	for d in _registry_dirs():
		var da := DirAccess.open(d)
		if da == null:
			continue
		any_dir = true
		for f in da.get_files():
			if not f.is_valid_int():
				continue
			var p := f.to_int()
			# Others are left out on purpose: an exclusive server there must not
			# claim an editor that does not look for it.
			if found.has(p) or not (_allowed_ports.has(p) or _is_searched(p)):
				continue
			found[p] = FileAccess.get_file_as_string(d.path_join(f))
	if any_dir and not _registry_active:
		print_verbose("[MCP] Port registry found; dialling announced ports only")
	_registry_active = any_dir
	for p: int in found:
		# A port that is newly announced, or announced by a different server
		# process than before, is dialled at once rather than after its backoff.
		if _registered.get(p, null) != found[p]:
			_retry_delay[p] = RECONNECT_INTERVAL
			_fail_streak[p] = 0
			_timers[p] = RECONNECT_INTERVAL
	_registered = found
	_entry_info.clear()
	for p: int in found:
		_entry_info[p] = _parse_entry(str(found[p]))
	_drop_unpermitted_connections()


## The usual range, what allowed_ports adds to it, and ports that still have a
## socket after they were taken out of the setting.
func _ports_to_watch() -> Array[int]:
	var ports: Array[int] = []
	ports.assign(range(BASE_PORT, MAX_PORT + 1))
	for p: int in get_allowed_ports():
		if not _is_searched(p):
			ports.append(p)
	for p: int in _peers:
		if not _is_searched(p) and not _allowed_ports.has(p) and _peers[p] != null:
			ports.append(p)
	return ports


## Whether the plugin looks at port p without being told to.
func _is_searched(p: int) -> bool:
	return p >= BASE_PORT and p <= MAX_PORT


## Registry entry {"pid","port"[,"exclusive"][,"project"]} -> the parts that
## decide whether this editor may dial it. Unreadable entries claim nothing.
func _parse_entry(text: String) -> Dictionary:
	var info := {"exclusive": false, "project": "", "project_real": "", "checks_project": false}
	var data: Variant = JSON.parse_string(text)
	if data is Dictionary:
		info["exclusive"] = bool((data as Dictionary).get("exclusive", false))
		info["checks_project"] = (data as Dictionary).get("checks_project") == true
		for key: String in ["project", "project_real"]:
			var project: Variant = (data as Dictionary).get(key, "")
			if project is String:
				info[key] = _normalize_project_dir(project)
	return info


func _normalize_project_dir(path: String) -> String:
	var d := path.strip_edges().replace("\\", "/")
	if d.get_file().to_lower() == "project.godot":
		d = d.get_base_dir()
	d = d.trim_suffix("/")
	# Windows and macOS file systems ignore case.
	if OS.get_name() == "Windows" or OS.get_name() == "macOS":
		d = d.to_lower()
	return d


## Ports from the allowed_ports project setting or GODOT_MCP_ALLOWED_PORTS
## (environment wins). Empty when neither is set.
func _read_allowed_ports() -> Dictionary:
	var raw := ""
	if ProjectSettings.has_setting(ALLOWED_PORTS_SETTING):
		raw = str(ProjectSettings.get_setting(ALLOWED_PORTS_SETTING))
	var from := ALLOWED_PORTS_SETTING
	if OS.has_environment("GODOT_MCP_ALLOWED_PORTS"):
		raw = OS.get_environment("GODOT_MCP_ALLOWED_PORTS")
		from = "GODOT_MCP_ALLOWED_PORTS"
	var parsed := _parse_ports(raw)
	# This is read every second: say it once for each value.
	if raw != _ports_told:
		_ports_told = raw
		var warning := _ports_warning(from, parsed)
		if not warning.is_empty():
			push_warning(warning)
	_no_port_allowed = _limits_to_nothing(parsed)
	return parsed["ports"]


## A value with something in it, none of which is a port.
func _limits_to_nothing(parsed: Dictionary) -> bool:
	return parsed["ports"].is_empty() and not parsed["ignored"].is_empty()


## {"ports": port -> true, "ignored": what is no port number}
func _parse_ports(raw: String) -> Dictionary:
	var ports := {}
	var ignored := PackedStringArray()
	for part: String in raw.replace(";", ",").replace(" ", ",").split(",", false):
		var item := part.strip_edges()
		if item.is_empty():
			continue
		# More digits are no port, and to_int() would complain about too many.
		var p := item.to_int() if item.is_valid_int() and item.lstrip("+-0").length() <= 5 else -1
		if p >= 1 and p <= HIGHEST_PORT:
			ports[p] = true
		else:
			ignored.append(item)
	return {"ports": ports, "ignored": ignored}


func _ports_warning(from: String, parsed: Dictionary) -> String:
	if parsed["ignored"].is_empty():
		return ""
	var text := "[MCP] %s: %s ignored. A port is a whole number from 1 to %d; separate several with commas." % [from, ", ".join(parsed["ignored"]), HIGHEST_PORT]
	if _limits_to_nothing(parsed):
		return text + " No port is left, so this editor connects to no MCP server. Write the GODOT_MCP_PORT of your server there, for example 6591, or empty it to connect to the ports %d-%d as usual." % [BASE_PORT, MAX_PORT]
	return text + " This editor connects only to: %s." % ", ".join(parsed["ports"].keys().map(str))


## The exclusive server this editor is bound to, or -1 when none claims it.
func _exclusive_port() -> int:
	var best := -1
	for p: int in _entry_info:
		var info: Dictionary = _entry_info[p]
		if not info["exclusive"] or not _project_matches(p):
			continue
		if _fail_streak.get(p, 0) >= MAX_REGISTERED_FAILURES:
			continue  # left behind by a crashed server
		if best == -1 or p < best:
			best = p
	return best


func _project_matches(p: int) -> bool:
	var info: Dictionary = _entry_info.get(p, {})
	var project: String = info.get("project", "")
	return project.is_empty() or project == _project_dir or info["project_real"] == _project_dir


## Whether this editor may talk to port p at all, before registry/backoff.
func _is_permitted(p: int) -> bool:
	if _no_port_allowed:
		return false
	if not _project_matches(p) and not _entry_info[p]["checks_project"]:
		return false
	if not _allowed_ports.is_empty():
		return _allowed_ports.has(p)
	if not _is_searched(p):
		return false  # was in allowed_ports until now
	var exclusive := _exclusive_port()
	return exclusive == -1 or exclusive == p


## Closes connections the rules above no longer allow — for example when an
## exclusive server appears after this editor already joined another one.
func _drop_unpermitted_connections() -> void:
	# A dial under way to a port that was taken out of the setting: it could
	# still connect, and a command come through, before the next look here.
	for p: int in _peers.keys():
		if _peers[p] == null or _connected.get(p, false) or _is_permitted(p):
			continue
		if _no_port_allowed or not _allowed_ports.is_empty() or not _is_searched(p):
			_peers[p].close()
			_peers[p] = null
			_timers[p] = 0.0
			_handshake_timers[p] = 0.0
	for p: int in _connected.keys():
		if not _connected[p] or _is_permitted(p):
			continue
		var ws: WebSocketPeer = _peers.get(p)
		if ws:
			ws.close(4002, "Editor is bound to another MCP server")
		if _no_port_allowed:
			print("[MCP] Leaving port %d: no usable port in allowed_ports" % p)
		else:
			print("[MCP] Leaving port %d: this editor is bound to another MCP server (allowed_ports / exclusive server)" % p)
		_connected[p] = false
		_peers[p] = null
		_timers[p] = 0.0
		client_disconnected.emit()


## Without a registry (servers older than v1.17.2, or a temp folder we cannot
## see) every port is tried. With one, only announced ports are.
func _may_dial(p: int) -> bool:
	if not _is_permitted(p):
		return false
	if not _registry_active:
		return true
	return _registered.has(p) and _fail_streak.get(p, 0) < MAX_REGISTERED_FAILURES


func _back_off(p: int) -> void:
	_fail_streak[p] = _fail_streak.get(p, 0) + 1
	_retry_delay[p] = minf(_retry_delay.get(p, RECONNECT_INTERVAL) * 2.0, MAX_RECONNECT_INTERVAL)


func _process(delta: float) -> void:
	if not _running:
		return

	_registry_timer += delta
	if _registry_timer >= REGISTRY_POLL_INTERVAL:
		_registry_timer = 0.0
		_refresh_registry()

	for p in _ports:
		var ws: WebSocketPeer = _peers.get(p)

		# No peer - try reconnect on timer, but only where a server may be.
		if ws == null:
			if not _may_dial(p):
				_timers[p] = 0.0
				continue
			_timers[p] = _timers.get(p, 0.0) + delta
			if _timers[p] >= _retry_delay.get(p, RECONNECT_INTERVAL):
				_timers[p] = 0.0
				_try_connect(p)
			continue

		ws.poll()
		var state := ws.get_ready_state()

		match state:
			WebSocketPeer.STATE_OPEN:
				_handshake_timers[p] = 0.0
				if not _connected.get(p, false):
					_connected[p] = true
					_connect_times[p] = 0.0
					_last_activity[p] = 0.0
					_ping_timers[p] = 0.0
					_stale_ports[p] = false
					_timers[p] = 0.0
					_retry_delay[p] = RECONNECT_INTERVAL
					_fail_streak[p] = 0
					# With no token required this is true immediately, so the
					# whole mechanism is inert for existing setups.
					_authed[p] = _auth_token.is_empty()
					_auth_timers[p] = 0.0
					if not _authed[p]:
						ws.send_text(JSON.stringify({
							"jsonrpc": "2.0",
							"method": "auth_required",
							"params": {"scheme": "shared-token"},
						}))
					print_verbose("[MCP] Connected on port %d" % p)
					client_connected.emit()
				else:
					_connect_times[p] = _connect_times.get(p, 0.0) + delta
					_last_activity[p] = _last_activity.get(p, 0.0) + delta
					_ping_timers[p] = _ping_timers.get(p, 0.0) + delta

				var received_any := false
				while ws.get_available_packet_count() > 0:
					var packet := ws.get_packet()
					var text := packet.get_string_from_utf8()
					received_any = true
					_dispatch_message(text, p)

				if received_any:
					_last_activity[p] = 0.0
					if _stale_ports.get(p, false):
						_stale_ports[p] = false
						print("[MCP] Port %d recovered from stale state" % p)

				# Force-close if no message received for INACTIVITY_TIMEOUT.
				# The MCP server pings every 10s, so 30s of silence means the
				# connection is half-open and reconnect is the only way out.
				if _last_activity.get(p, 0.0) > INACTIVITY_TIMEOUT:
					push_warning("[MCP] Port %d silent for %.1fs — forcing reconnect" % [p, _last_activity[p]])
					_stale_ports[p] = true
					ws.close(4000, "Heartbeat timeout")
					_connected[p] = false
					_peers[p] = null
					_timers[p] = 0.0
					client_disconnected.emit()
					continue

				if not _authed.get(p, true):
					_auth_timers[p] = _auth_timers.get(p, 0.0) + delta
					if _auth_timers[p] >= AUTH_TIMEOUT:
						push_warning("[MCP] Port %d did not authenticate within %.0fs — closing" % [p, AUTH_TIMEOUT])
						ws.close(4001, "Authentication required")
						_connected[p] = false
						_peers[p] = null
						_timers[p] = 0.0
						# A server for another project that does not know the
						# token of this one: no more tries until it is restarted.
						if not _project_matches(p):
							_fail_streak[p] = MAX_REGISTERED_FAILURES
						client_disconnected.emit()
						continue

				# Send periodic ping so the server can detect our death too,
				# and so any reply resets our own inactivity timer.
				if _ping_timers.get(p, 0.0) >= PING_INTERVAL:
					_ping_timers[p] = 0.0
					ws.send_text(JSON.stringify({"jsonrpc": "2.0", "method": "ping", "params": {}}))

			WebSocketPeer.STATE_CLOSING, WebSocketPeer.STATE_CONNECTING:
				# Neither state resolves on its own if the far end went away
				# mid-handshake or mid-close. Without a deadline the port sits
				# in limbo for the rest of the session and never reconnects.
				_handshake_timers[p] = _handshake_timers.get(p, 0.0) + delta
				if _handshake_timers[p] >= HANDSHAKE_TIMEOUT:
					_handshake_timers[p] = 0.0
					# Most ports in the range simply have no server on them, so
					# this is the normal steady state — log it only at verbose
					# level rather than filling the Output panel every 10s.
					print_verbose("[MCP] Port %d stuck in %s for %.0fs — dropping the peer" % [
						p, "CLOSING" if state == WebSocketPeer.STATE_CLOSING else "CONNECTING", HANDSHAKE_TIMEOUT
					])
					_connected[p] = false
					_peers[p] = null
					_timers[p] = 0.0
					_back_off(p)

			WebSocketPeer.STATE_CLOSED:
				if _connected.get(p, false):
					_connected[p] = false
					print_verbose("[MCP] Disconnected from port %d" % p)
					if command_router:
						command_router.forget_client("port %d" % p)
					client_disconnected.emit()
				else:
					# Never reached OPEN: nobody useful is listening here.
					_back_off(p)
				_peers[p] = null
				_timers[p] = 0.0
				_last_activity[p] = 0.0
				_ping_timers[p] = 0.0
				_handshake_timers[p] = 0.0


## params may legitimately be absent on the auth message.
func params_or_empty(msg_dict: Dictionary) -> Dictionary:
	var raw: Variant = msg_dict.get("params", {})
	return raw if raw is Dictionary else {}


## Returns the token to require, or "" when the requirement is off (the
## default). Enabling it is opt-in via project setting or environment variable,
## so no existing client configuration changes behaviour.
func _prepare_auth_token() -> String:
	var required := false
	if ProjectSettings.has_setting(TOKEN_SETTING):
		required = bool(ProjectSettings.get_setting(TOKEN_SETTING))
	if OS.has_environment("GODOT_MCP_REQUIRE_TOKEN"):
		var env := OS.get_environment("GODOT_MCP_REQUIRE_TOKEN").strip_edges().to_lower()
		required = env != "" and env != "0" and env != "false"
	if not required:
		# Do not leave a stale token behind to confuse a later session.
		if FileAccess.file_exists(TOKEN_PATH):
			DirAccess.remove_absolute(ProjectSettings.globalize_path(TOKEN_PATH))
		return ""

	var token := _random_token()
	var file := FileAccess.open(TOKEN_PATH, FileAccess.WRITE)
	if file == null:
		push_error("[MCP] Connection token required but %s could not be written; refusing every connection." % TOKEN_PATH)
		return token
	file.store_string(token)
	file.close()
	print("[MCP] Connection token required. Servers must read %s (see SECURITY.md)." % ProjectSettings.globalize_path(TOKEN_PATH))
	return token


func _random_token() -> String:
	var bytes := PackedByteArray()
	for _i in 32:
		bytes.append(randi() % 256)
	return Marshalls.raw_to_base64(bytes)


func _send_to_port(p: int, text: String) -> bool:
	var ws: WebSocketPeer = _peers.get(p)
	if ws == null or not _connected.get(p, false):
		return false
	var err := ws.send_text(escape_json_control_chars(text))
	if err != OK:
		# A dropped response looks identical to a slow command from the other
		# end, so the caller waits out its timeout with no idea why. Say it
		# here at least.
		push_error("[MCP] Failed to send response on port %d: %s" % [p, error_string(err)])
		return false
	return true


## JSON.stringify leaves control characters other than \b \f \n \r \t raw
## inside strings, for example the ESC of ANSI colour codes in GUT or other
## subprocess output. Strict parsers such as JSON.parse in Node reject that, so
## the server dropped the whole response and the command timed out (issue #51).
## Compact JSON has no raw control characters outside strings, so escaping
## every one of them as \u00XX keeps the document valid and the parsed text
## unchanged. char(0) is skipped: it is an empty string in GDScript. The check
## per character is a native contains(), so a response without control
## characters (the usual case, large base64 screenshots included) only pays 31
## fast scans. Fix as suggested in the report of #51.
## String.json_escape() also turns a vertical tab into "\v", which is not a
## JSON escape either (Node and Godot's own JSON parser reject it), so an
## unescaped backslash followed by v becomes \u000b as well.
static func escape_json_control_chars(json_text: String) -> String:
	for code in range(1, 0x20):
		var control := char(code)
		if json_text.contains(control):
			json_text = json_text.replace(control, "\\u%04x" % code)
	if json_text.contains("\\v"):
		var re := RegEx.create_from_string("(?<!\\\\)((?:\\\\\\\\)*)\\\\v")
		json_text = re.sub(json_text, "$1\\u000b", true)
	return json_text


func send_message(text: String) -> void:
	# Broadcast to all connected peers
	for p in _peers:
		_send_to_port(p, text)


## Synchronous dispatch - parse JSON, handle ping/pong, queue command execution
func _dispatch_message(text: String, source_port: int) -> void:
	message_received.emit(text)

	var json := JSON.new()
	var err := json.parse(text)
	if err != OK:
		_send_response(source_port, null, null, {"code": -32700, "message": "Parse error"})
		return

	var msg: Variant = json.data
	if not msg is Dictionary:
		_send_response(source_port, null, null, {"code": -32600, "message": "Invalid request"})
		return

	var msg_dict: Dictionary = msg

	var id: Variant = msg_dict.get("id")

	# Type-check the method before comparing it to anything. GDScript raises on
	# `42 == "ping"` rather than returning false, which aborted the whole
	# dispatch — so a request with a numeric method hung the caller until its
	# timeout instead of being told the request was malformed.
	var raw_method: Variant = msg_dict.get("method")
	if not (raw_method is String) or (raw_method as String).is_empty():
		_send_response(source_port, id, null, {"code": -32600, "message": "Missing or non-string method"})
		return
	var method: String = raw_method

	if method == "ping":
		# A ping carrying an id is a request and needs a correlated reply, or
		# the sender waits for a response that never comes.
		if id == null:
			_send_to_port(source_port, JSON.stringify({"jsonrpc": "2.0", "method": "pong", "params": {}}))
		else:
			_send_response(source_port, id, {"pong": true}, null)
		return

	if method == "pong":
		return

	# Token handshake. Answered before the authentication gate below, since it
	# is how a peer gets through that gate in the first place.
	if method == "auth":
		var supplied := str(params_or_empty(msg_dict).get("token", ""))
		if _auth_token.is_empty() or supplied == _auth_token:
			_authed[source_port] = true
			_send_response(source_port, id, {"authenticated": true}, null)
		else:
			push_warning("[MCP] Port %d presented a wrong token" % source_port)
			_send_response(source_port, id, null, {"code": -32001, "message": "Invalid token"})
		return

	# Everything else waits until the peer has proven it knows the token. When
	# no token is configured _authed is true from the moment we connect, so
	# this costs existing setups nothing.
	if not _authed.get(source_port, true):
		_send_response(source_port, id, null, {
			"code": -32001,
			"message": "This editor requires a connection token. Send {\"method\":\"auth\",\"params\":{\"token\":...}} first; the token is in user://mcp_auth_token. See SECURITY.md.",
		})
		return

	# Which project is open here. Not a tool: those can be switched off.
	if method == "identify" and id != null:
		_send_response(source_port, id, {
			"project_path": ProjectSettings.globalize_path("res://"),
			"project_name": str(ProjectSettings.get_setting("application/config/name", "")),
		}, null)
		return

	# Assigning a non-Dictionary straight into a typed local raises, which
	# aborts before any response is sent and leaves the caller waiting out its
	# full timeout for what is really a malformed request.
	var raw_params: Variant = msg_dict.get("params", {})
	if raw_params == null:
		raw_params = {}
	if not raw_params is Dictionary:
		_send_response(source_port, id, null, {
			"code": -32602,
			"message": "params must be an object, got %s" % type_string(typeof(raw_params)),
		})
		return
	var params: Dictionary = raw_params

	# A well-formed request carrying no id is a JSON-RPC notification: execute
	# it, but send nothing back. (Parse and invalid-request errors above still
	# answer with id:null, as the spec requires — there the id is unknowable
	# rather than deliberately absent.)
	if id == null:
		_execute_notification.call_deferred(method, params, _who(msg_dict, source_port))
		return

	if not command_router:
		_send_response(source_port, id, null, {"code": -32603, "message": "No command router"})
		return

	_execute_command.call_deferred(source_port, id, method, params, _who(msg_dict, source_port), _peers.get(source_port))


## One server can work for several clients, and then says which one it is.
func _who(msg_dict: Dictionary, source_port: int) -> String:
	var client: Variant = msg_dict.get("client")
	return "client " + client if client is String and not client.is_empty() else "port %d" % source_port


## Runs a notification: same dispatch, no response.
func _execute_notification(method: String, params: Dictionary, who: String) -> void:
	if not command_router:
		return
	var cmd_result: Dictionary = await command_router.execute(method, params, who)
	var ok: bool = not cmd_result.has("error")
	command_executed.emit(method, ok)


## Whether this is still the connection of the port. Asked anew: nobody looked while
## the editor was busy.
func _is_still_open(p: int, ws: WebSocketPeer) -> bool:
	if ws == null or _peers.get(p) != ws:
		return false
	ws.poll()
	return ws.get_ready_state() == WebSocketPeer.STATE_OPEN


func _execute_command(source_port: int, id: Variant, method: String, params: Dictionary, who: String, from: WebSocketPeer) -> void:
	# Whoever sent it was told that the connection is lost, and may have sent it again.
	if not _is_still_open(source_port, from):
		print_verbose("[MCP] Not begun, its connection on port %d has ended: %s" % [source_port, method])
		return
	var cmd_result: Dictionary = await command_router.execute(method, params, who)
	# A command can outlive the plugin (restart_editor, plugin disabled while
	# it awaited); there is no connection left to answer on.
	if not is_instance_valid(self) or not is_inside_tree():
		return
	if cmd_result.has("error"):
		var err_data: Variant = cmd_result["error"]
		_send_response(source_port, id, null, err_data)
		var response_text := JSON.stringify(err_data)
		command_executed.emit(method, false)
		command_completed.emit(method, false, response_text, source_port)
	else:
		var result_data: Variant = cmd_result.get("result", {})
		_send_response(source_port, id, result_data, null)
		var response_text := JSON.stringify(result_data)
		command_executed.emit(method, true)
		command_completed.emit(method, true, response_text, source_port)


func _send_response(source_port: int, id: Variant, result: Variant, err: Variant) -> void:
	var response: Dictionary = {"jsonrpc": "2.0", "id": id}
	if err != null:
		response["error"] = err
	else:
		response["result"] = result if result != null else {}
	_send_to_port(source_port, JSON.stringify(response))
