import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { z } from "zod";
import { GodotConnection } from "../godot-connection.js";
import { formatErrorForMcp } from "../utils/errors.js";

export function registerPhysicsTools(
  server: McpServer,
  godot: GodotConnection
): void {
  server.tool(
    "setup_collision",
    "Add a CollisionShape2D/3D child to a physics body or area node with a specified shape. Auto-detects 2D/3D from the parent node type.",
    {
      node_path: z.string().describe("Path to the parent physics body or area node (e.g. CharacterBody2D, StaticBody3D, Area2D)"),
      shape: z.string().describe("Shape type: 'rectangle'/'rect', 'circle', 'capsule', 'segment' (2D only), 'cylinder' (3D only), 'custom'/'convex'. For 3D: 'box'/'sphere' also work."),
      width: z.number().optional().describe("Width for rectangle/box shape (default: 32 for 2D, 1 for 3D)"),
      height: z.number().optional().describe("Height for rectangle/box/capsule/cylinder shape"),
      depth: z.number().optional().describe("Depth for 3D box shape (default: 1)"),
      radius: z.number().optional().describe("Radius for circle/sphere/capsule/cylinder shape"),
      ax: z.number().optional().describe("Segment start X (2D segment only)"),
      ay: z.number().optional().describe("Segment start Y (2D segment only)"),
      bx: z.number().optional().describe("Segment end X (2D segment only)"),
      by: z.number().optional().describe("Segment end Y (2D segment only)"),
      points: z.array(z.array(z.number())).optional().describe("Convex polygon points as [[x,y],...] for 2D or [[x,y,z],...] for 3D"),
      disabled: z.boolean().optional().describe("Create the collision shape disabled (default: false)"),
      one_way_collision: z.boolean().optional().describe("Enable one-way collision (2D only, default: false)"),
      dimension: z.string().optional().describe("Force '2d' or '3d' if auto-detection fails"),
    },
    async (params) => {
      try {
        const result = await godot.sendCommand("setup_collision", params);
        return { content: [{ type: "text", text: JSON.stringify(result, null, 2) }] };
      } catch (e) {
        return { content: [{ type: "text", text: formatErrorForMcp(e) }], isError: true };
      }
    }
  );
}
