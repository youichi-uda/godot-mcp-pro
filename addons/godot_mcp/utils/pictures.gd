extends RefCounted

## Pictures of a viewport, as the screen shows them.


## Call with what viewport.get_texture().get_image() returned, after making it
## smaller. With HDR 2D on, Forward+ and Mobile draw in linear colors, and Godot
## converts them only on the way to the screen: saved as they are they are much too
## dark. Compatibility always draws in sRGB. Found and first solved by Myarcer.
static func as_shown(image: Image, viewport: Viewport) -> Image:
	if not viewport.use_hdr_2d or RenderingServer.get_current_rendering_method() == "gl_compatibility":
		return image
	if viewport.transparent_bg:
		# A window that one can see through. RGBE9995 has no room for that, so the
		# darkest shades are a little coarser here.
		image.convert(Image.FORMAT_RGBA8)
		image.linear_to_srgb()
		return image
	# Not with 8 bits per color: that would lose the dark shades. The three colors
	# share one exponent: next to a red many times brighter than white, a weak green
	# is lost.
	image.convert(Image.FORMAT_RGBE9995)
	return image.rgbe_to_srgb()
