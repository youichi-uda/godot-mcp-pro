import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { z } from "zod";
import { GodotConnection } from "../godot-connection.js";
import { formatErrorForMcp } from "../utils/errors.js";

export function registerTilemapTools(
  server: McpServer,
  godot: GodotConnection
): void {
  server.tool(
    "tilemap_set_cell",
    "Set a single cell in a TileMapLayer (or a deprecated multi-layer TileMap node)",
    {
      node_path: z.string().describe("Path to the TileMapLayer or deprecated TileMap node"),
      x: z.number().describe("Cell X coordinate"),
      y: z.number().describe("Cell Y coordinate"),
      source_id: z.number().optional().describe("Tile source ID (default: 0)"),
      atlas_x: z.number().optional().describe("Atlas X coordinate (default: 0)"),
      atlas_y: z.number().optional().describe("Atlas Y coordinate (default: 0)"),
      alternative: z.number().optional().describe("Alternative tile ID (default: 0)"),
      layer: z.number().optional().describe("Layer index for deprecated multi-layer TileMap nodes (default: 0; TileMapLayer has one implicit layer and only accepts 0)"),
    },
    async (params) => {
      try {
        const result = await godot.sendCommand("tilemap_set_cell", params);
        return { content: [{ type: "text", text: JSON.stringify(result, null, 2) }] };
      } catch (e) {
        return { content: [{ type: "text", text: formatErrorForMcp(e) }], isError: true };
      }
    }
  );

  server.tool(
    "tilemap_fill_rect",
    "Fill a rectangular region of a TileMapLayer (or a deprecated multi-layer TileMap node) with tiles",
    {
      node_path: z.string().describe("Path to the TileMapLayer or deprecated TileMap node"),
      x1: z.number().describe("Start X coordinate"),
      y1: z.number().describe("Start Y coordinate"),
      x2: z.number().describe("End X coordinate"),
      y2: z.number().describe("End Y coordinate"),
      source_id: z.number().optional().describe("Tile source ID (default: 0)"),
      atlas_x: z.number().optional().describe("Atlas X coordinate (default: 0)"),
      atlas_y: z.number().optional().describe("Atlas Y coordinate (default: 0)"),
      alternative: z.number().optional().describe("Alternative tile ID (default: 0)"),
      layer: z.number().optional().describe("Layer index for deprecated multi-layer TileMap nodes (default: 0; TileMapLayer has one implicit layer and only accepts 0)"),
    },
    async (params) => {
      try {
        const result = await godot.sendCommand("tilemap_fill_rect", params);
        return { content: [{ type: "text", text: JSON.stringify(result, null, 2) }] };
      } catch (e) {
        return { content: [{ type: "text", text: formatErrorForMcp(e) }], isError: true };
      }
    }
  );

  server.tool(
    "tilemap_get_info",
    "Get TileMapLayer (or deprecated multi-layer TileMap) info including tile set sources, per-layer breakdown, and cell count",
    {
      node_path: z.string().describe("Path to the TileMapLayer or deprecated TileMap node"),
    },
    async (params) => {
      try {
        const result = await godot.sendCommand("tilemap_get_info", params);
        return { content: [{ type: "text", text: JSON.stringify(result, null, 2) }] };
      } catch (e) {
        return { content: [{ type: "text", text: formatErrorForMcp(e) }], isError: true };
      }
    }
  );
}
