@tool
extends RefCounted

## Colors of the MCP Pro panel that can be read in every editor theme. A fixed
## color is only good on a dark theme or on a light one, so they are made darker
## or lighter until they stand out from what is really behind them.

const READABLE := 4.6  # contrast; 4.5 is what WCAG asks for text

## name -> [for dark themes, for light themes]
const COLORS := {
	"warning": [Color(1.0, 0.7, 0.2), Color(0.62, 0.32, 0.0)],
	"added": [Color(0.5, 0.9, 0.5), Color(0.0, 0.42, 0.1)],
	"removed": [Color(1.0, 0.55, 0.55), Color(0.75, 0.08, 0.08)],
	"dim": [Color(0.7, 0.7, 0.7), Color(0.35, 0.35, 0.35)],
	"good": [Color(0.3, 0.9, 0.3), Color(0.0, 0.42, 0.1)],
	"bad": [Color(1.0, 0.5, 0.5), Color(0.75, 0.08, 0.08)],
}

const IN_LISTS := ["warning", "dim"]
const PANELS := [["panel", "TabContainer"], ["panel", "Tree"], ["normal", "RichTextLabel"], ["panel", "AcceptDialog"], ["panel", "PanelContainer"]]
const SELECTED := [["selected", "Tree"], ["selected_focus", "Tree"]]


static func of(control: Control) -> Dictionary:
	return on(backgrounds(control), backgrounds(control, SELECTED))


## The colors for text on all of these. `selected`: what is behind a selected row
## of a list; only the colors of IN_LISTS have to be readable there, too.
static func on(grounds: Array, selected: Array = []) -> Dictionary:
	var light := 0.0
	for ground: Color in grounds:
		light += _luminance(ground) / grounds.size()
	var out := {}
	for name: String in COLORS:
		out[name] = readable(COLORS[name][1 if light > 0.18 else 0], grounds + selected if name in IN_LISTS else grounds, Color.BLACK if light > 0.18 else Color.WHITE)
	return out


## `color`, moved towards `goal` as far as it has to be.
static func readable(color: Color, grounds: Array, goal: Color) -> Color:
	for i in 21:
		var tried := color.lerp(goal, i / 20.0)
		if grounds.all(func(ground: Color) -> bool: return contrast(tried, ground) >= READABLE):
			return tried
	return goal


static func contrast(a: Color, b: Color) -> float:
	var one := _luminance(a)
	var two := _luminance(b)
	return (maxf(one, two) + 0.05) / (minf(one, two) + 0.05)


static func _luminance(color: Color) -> float:
	var linear := color.srgb_to_linear()
	return 0.2126 * linear.r + 0.7152 * linear.g + 0.0722 * linear.b


## What can be behind the text of the panel and of its questions.
static func backgrounds(control: Control, boxes: Array = PANELS) -> Array:
	var base := control.get_theme_color("base_color", "Editor") if control.has_theme_color("base_color", "Editor") else Color(0.2, 0.2, 0.2)
	base.a = 1.0
	var out: Array = [base]
	for one: Array in boxes:
		if not control.has_theme_stylebox(one[0], one[1]):
			continue
		var box := control.get_theme_stylebox(one[0], one[1]) as StyleBoxFlat
		if box != null and box.draw_center:
			out.append(base.blend(box.bg_color))
	return out
