import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { z } from "zod";
import { GodotConnection } from "../godot-connection.js";
import { formatErrorForMcp } from "../utils/errors.js";

export function registerAnimationTools(
  server: McpServer,
  godot: GodotConnection
): void {

  server.tool(
    "create_animation",
    "Create a new animation in an AnimationPlayer",
    {
      node_path: z.string().describe("Path to the AnimationPlayer node"),
      name: z.string().describe("Name for the new animation"),
      length: z.number().optional().describe("Animation length in seconds (default: 1.0)"),
      loop_mode: z.number().optional().describe("Loop mode: 0=none, 1=linear, 2=pingpong (default: 0)"),
    },
    async (params) => {
      try {
        const result = await godot.sendCommand("create_animation", params);
        return { content: [{ type: "text", text: JSON.stringify(result) }] };
      } catch (e) {
        return { content: [{ type: "text", text: formatErrorForMcp(e) }], isError: true };
      }
    }
  );

  server.tool(
    "add_animation_track",
    "Add a track to an animation (value, position, rotation, scale, method, bezier)",
    {
      node_path: z.string().describe("Path to the AnimationPlayer node"),
      animation: z.string().describe("Animation name"),
      track_path: z.string().describe("Node path and property for the track (e.g. 'Sprite2D:position')"),
      track_type: z.string().optional().describe("Track type: value, position_2d, rotation_2d, scale_2d (position, rotation or scale of the node at track_path), method, bezier, blend_shape (default: value)"),
      update_mode: z.string().optional().describe("Update mode for value tracks: continuous, discrete, capture"),
      interpolation: z
        .enum(["nearest", "linear", "cubic", "linear_angle", "cubic_angle", "makima", "makima_angle"])
        .optional()
        .describe("Track interpolation (default: Godot's, linear). 'makima' / 'makima_angle' (Godot 4.8+) are smooth like cubic but do not overshoot between keys."),
    },
    async (params) => {
      try {
        const result = await godot.sendCommand("add_animation_track", params);
        return { content: [{ type: "text", text: JSON.stringify(result) }] };
      } catch (e) {
        return { content: [{ type: "text", text: formatErrorForMcp(e) }], isError: true };
      }
    }
  );

  server.tool(
    "set_animation_keyframe",
    "Insert a keyframe into an animation track",
    {
      node_path: z.string().describe("Path to the AnimationPlayer node"),
      animation: z.string().describe("Animation name"),
      track_index: z.number().describe("Track index"),
      time: z.number().describe("Time position in seconds"),
      value: z.union([z.string(), z.number(), z.boolean()]).describe("Keyframe value. Strings auto-parsed for Vector2, Color, etc."),
      easing: z.number().optional().describe("Curve from this key to the next one, as in Godot's ease(). 1.0=linear, >1.0=ease-in (slow start), between 0 and 1=ease-out (slow end), 0=stays until the next key. Negative: below -1=ease-in-out, between -1 and 0=ease-out-in. (default: 1.0; a key that is already there keeps its curve)"),
    },
    async (params) => {
      try {
        const result = await godot.sendCommand("set_animation_keyframe", params);
        return { content: [{ type: "text", text: JSON.stringify(result) }] };
      } catch (e) {
        return { content: [{ type: "text", text: formatErrorForMcp(e) }], isError: true };
      }
    }
  );

  server.tool(
    "get_animation_info",
    "Get detailed info about an animation including all tracks and keyframes",
    {
      node_path: z.string().describe("Path to the AnimationPlayer node"),
      animation: z.string().describe("Animation name"),
    },
    async (params) => {
      try {
        const result = await godot.sendCommand("get_animation_info", params);
        return { content: [{ type: "text", text: JSON.stringify(result) }] };
      } catch (e) {
        return { content: [{ type: "text", text: formatErrorForMcp(e) }], isError: true };
      }
    }
  );
}
