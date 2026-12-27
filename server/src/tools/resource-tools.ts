import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { z } from "zod";
import { GodotConnection } from "../godot-connection.js";
import { formatErrorForMcp } from "../utils/errors.js";

export function registerResourceTools(
  server: McpServer,
  godot: GodotConnection
): void {
  server.tool(
    "read_resource",
    "Read a .tres resource file and return its properties. Works with any Godot Resource type (StyleBox, Font, Theme, Material, etc.)",
    {
      path: z.string().describe("Path to the resource file (e.g. 'res://themes/main_theme.tres')"),
    },
    async (params) => {
      try {
        const result = await godot.sendCommand("read_resource", params);
        return { content: [{ type: "text", text: JSON.stringify(result) }] };
      } catch (e) {
        return { content: [{ type: "text", text: formatErrorForMcp(e) }], isError: true };
      }
    }
  );

  server.tool(
    "edit_resource",
    "Edit properties of an existing .tres resource file. Changes are saved to disk immediately and are not in Ctrl+Z: to go back, set the old values from the answer. Unsaved changes that somebody made in the Inspector are saved with them, and named in also_saved. Refuses when the file names something that Godot cannot read (missing, or not imported yet), because saving would drop that reference; a call that replaces it is fine.",
    {
      path: z.string().describe("Path to the resource file (e.g. 'res://themes/main_theme.tres')"),
      properties: z.record(z.string(), z.union([z.string(), z.number(), z.boolean()])).describe("Properties to set as key-value pairs. Values auto-parsed for Vector2, Color, etc."),
    },
    async (params) => {
      try {
        const result = await godot.sendCommand("edit_resource", params);
        return { content: [{ type: "text", text: JSON.stringify(result) }] };
      } catch (e) {
        return { content: [{ type: "text", text: formatErrorForMcp(e) }], isError: true };
      }
    }
  );

  server.tool(
    "create_resource",
    "Create a new .tres resource file of a given type with optional initial properties",
    {
      path: z.string().describe("Path to save the resource (e.g. 'res://resources/player_stats.tres')"),
      type: z.string().describe("Resource type to create (e.g. 'StyleBoxFlat', 'LabelSettings', 'Environment')"),
      properties: z.record(z.string(), z.union([z.string(), z.number(), z.boolean()])).optional().describe("Initial properties to set"),
      overwrite: z.boolean().optional().describe("Overwrite if file exists (default: false)"),
    },
    async (params) => {
      try {
        const result = await godot.sendCommand("create_resource", params);
        return { content: [{ type: "text", text: JSON.stringify(result) }] };
      } catch (e) {
        return { content: [{ type: "text", text: formatErrorForMcp(e) }], isError: true };
      }
    }
  );
}
