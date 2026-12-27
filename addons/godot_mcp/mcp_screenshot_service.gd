## Autoload injected by Godot MCP Pro plugin at runtime.
## Monitors for screenshot requests from the editor and captures the game viewport.
extends Node

const REQUEST_PATH := "user://mcp_screenshot_request"
## %s: the request_id. So two calls never get each other's picture.
const SCREENSHOT_PATH := "user://mcp_picture_%s.png"
## The size of the game in its own coordinates, for the editor. It is there before the
## picture is. plain: they only differ from the places in the picture by a factor.
const VIEW_PATH := "user://mcp_picture_%s.view"
const FIRST_FRAMES := 3
const RequestOwner := preload("res://addons/godot_mcp/utils/request_owner.gd")
const Pictures := preload("res://addons/godot_mcp/utils/pictures.gd")

var _requests := RequestOwner.new()


func _ready() -> void:
	# This service only exists to serve the editor-driven MCP workflow. In an
	# exported game it would poll user:// every frame for nothing, so shut it
	# down entirely there.
	if not OS.has_feature("editor") or OS.has_environment("GODOT_MCP_HEADLESS_CHILD"):
		process_mode = Node.PROCESS_MODE_DISABLED
		set_process(false)
		return
	process_mode = Node.PROCESS_MODE_ALWAYS


func _process(_delta: float) -> void:
	var request: Variant = _requests.read(REQUEST_PATH)
	if request.is_empty():
		return
	request = JSON.parse_string(request) if request.begins_with("{") else null
	if request is Dictionary and str(request.get("request_id", "")).is_valid_filename():
		_take_screenshot(str(request["request_id"]))


func _take_screenshot(id: String) -> void:
	# Wait one frame so the viewport has a fully rendered image
	# process_always=true (default) so the timer ticks even when tree is paused;
	# and in real time, or a game in slow motion (a small Engine.time_scale)
	# would not answer before the editor gives up.
	await get_tree().create_timer(0.05, true, false, true).timeout

	# Right after the start nothing is drawn yet, and the picture would be empty.
	# A window that is minimized draws nothing at all, so not for long.
	var give_up := Time.get_ticks_msec() + 1500
	while Engine.get_frames_drawn() < FIRST_FRAMES and Time.get_ticks_msec() < give_up:
		await get_tree().process_frame

	var viewport := get_viewport()
	if viewport == null:
		return

	var image := viewport.get_texture().get_image()
	if image == null:
		return

	var size := viewport.get_visible_rect().size
	var file := FileAccess.open(VIEW_PATH % id, FileAccess.WRITE)
	if file != null:
		file.store_string(JSON.stringify({"width": size.x, "height": size.y, "plain": viewport.global_canvas_transform == Transform2D.IDENTITY}))
		file.close()
	Pictures.as_shown(image, viewport).save_png(SCREENSHOT_PATH % id)
