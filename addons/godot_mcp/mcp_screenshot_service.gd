## Autoload injected by Godot MCP Pro plugin at runtime.
## Monitors for screenshot requests from the editor and captures the game viewport.
extends Node

const REQUEST_PATH := "user://mcp_screenshot_request"
const SCREENSHOT_PATH := "user://mcp_screenshot.png"
const FIRST_FRAMES := 3
const RequestOwner := preload("res://addons/godot_mcp/utils/request_owner.gd")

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
	if not _requests.read(REQUEST_PATH).is_empty():
		_take_screenshot()


func _take_screenshot() -> void:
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

	image = as_shown(image, viewport)
	image.save_png(SCREENSHOT_PATH)


## The picture with the brightness that the player sees. With HDR 2D on, Forward+ and Mobile draw in linear
## colors, and a PNG of them is much too dark. Compatibility draws in sRGB, also with that setting on.
static func as_shown(image: Image, viewport: Viewport) -> Image:
	if not viewport.use_hdr_2d or RenderingServer.get_current_rendering_method() == "gl_compatibility":
		return image
	# RGBE9995 keeps the dark shades, which 8 bits of linear color would lose.
	image.convert(Image.FORMAT_RGBE9995)
	return image.rgbe_to_srgb()
