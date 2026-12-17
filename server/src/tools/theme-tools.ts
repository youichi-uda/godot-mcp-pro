import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { z } from "zod";
import { GodotConnection } from "../godot-connection.js";
import { formatErrorForMcp } from "../utils/errors.js";

/** A Vector2 given as 'Vector2(x, y)', {x, y} or [x, y]. */
const vector2Param = z.union([
  z.string(),
  z.object({ x: z.number(), y: z.number() }),
  z.array(z.number()).length(2),
]);

export function registerThemeTools(
  server: McpServer,
  godot: GodotConnection
): void {

  server.tool(
    "setup_control",
    "Configure a Control/Container node's layout properties in one call. Sets anchor preset, margins, min size, size flags, and container-specific properties like separation — much faster than multiple update_property calls. Newer Control properties are only set when passed: pivot_offset_ratio (Godot 4.6+), max_size and offset_transform (Godot 4.7+); on older versions passing them returns an error. Undoable as one action.",
    {
      node_path: z.string().describe("Path to the Control node"),
      anchor_preset: z.string().optional().describe("Anchor preset: 'top_left', 'top_right', 'bottom_left', 'bottom_right', 'center_left', 'center_top', 'center_right', 'center_bottom', 'center', 'left_wide', 'top_wide', 'right_wide', 'bottom_wide', 'vcenter_wide', 'hcenter_wide', 'full_rect'"),
      min_size: z.string().optional().describe("Minimum size as 'Vector2(w, h)'"),
      size_flags_h: z.string().optional().describe("Horizontal size flags: 'fill', 'expand', 'fill_expand', 'shrink_center', 'shrink_end'"),
      size_flags_v: z.string().optional().describe("Vertical size flags: 'fill', 'expand', 'fill_expand', 'shrink_center', 'shrink_end'"),
      margins: z.object({
        left: z.number().optional(),
        top: z.number().optional(),
        right: z.number().optional(),
        bottom: z.number().optional(),
      }).optional().describe("Margin overrides for MarginContainer (sets theme constants margin_left/right/top/bottom)"),
      separation: z.number().optional().describe("Separation for VBox, HBox, Grid and FlowContainer (theme constant override)"),
      grow_h: z.string().optional().describe("Horizontal grow direction: 'begin', 'end', 'both'"),
      grow_v: z.string().optional().describe("Vertical grow direction: 'begin', 'end', 'both'"),
      pivot_offset_ratio: vector2Param.optional().describe("Godot 4.6+. Pivot for rotation/scale as a fraction of the size, e.g. 'Vector2(0.5, 0.5)' = centre. Added to pivot_offset (pixels); unlike it, follows resizes."),
      max_size: vector2Param.optional().describe("Godot 4.7+. Sets custom_maximum_size, e.g. 'Vector2(400, 300)'. A negative axis (the default -1) means no maximum."),
      offset_transform: z.object({
        position: vector2Param.optional().describe("Offset in pixels"),
        position_ratio: vector2Param.optional().describe("Offset as a fraction of the size"),
        scale: vector2Param.optional(),
        rotation_degrees: z.number().optional(),
        pivot: vector2Param.optional().describe("Pivot in pixels"),
        pivot_ratio: vector2Param.optional().describe("Pivot as a fraction of the size"),
        visual_only: z.boolean().optional().describe("true (Godot's default): only drawing moves, input still hits the untransformed rect; false: input follows the transform"),
        enabled: z.boolean().optional().describe("Defaults to true when any other key is given"),
      }).optional().describe("Godot 4.7+. Control offset transform (offset_transform_* properties): moves/rotates/scales a Control after layout without fighting its container — handy for hover/press animations inside containers."),
      fit_text: z.object({
        enabled: z.boolean().optional().describe("Defaults to true when a size is given"),
        min_font_size: z.number().int().positive().optional().describe("Smallest font size the text may shrink to (Godot default: 10)"),
        max_font_size: z.number().int().positive().optional().describe("Largest font size the text may grow to (Godot default: 60)"),
      }).optional().describe("Godot 4.8+, Label and RichTextLabel only. Resize the font so the text fits the node's rect (resize_font_to_fit, minimum_font_size, maximum_font_size) — for titles, buttons and localized strings of varying length. Give the node a fixed size or let a container size it."),
    },
    async (params) => {
      try {
        const result = await godot.sendCommand("setup_control", params);
        return { content: [{ type: "text", text: JSON.stringify(result, null, 2) }] };
      } catch (e) {
        return { content: [{ type: "text", text: formatErrorForMcp(e) }], isError: true };
      }
    }
  );
}
