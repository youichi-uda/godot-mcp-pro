import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { z } from "zod";
import { GodotConnection } from "../godot-connection.js";
import { formatErrorForMcp } from "../utils/errors.js";

export function registerProjectTools(
  server: McpServer,
  godot: GodotConnection
): void {
  server.tool(
    "get_project_info",
    "Get Godot project metadata including name, version, viewport settings, renderer, and autoloads",
    {},
    async () => {
      try {
        const result = await godot.sendCommand("get_project_info");
        return { content: [{ type: "text", text: JSON.stringify(result, null, 2) }] };
      } catch (e) {
        return { content: [{ type: "text", text: formatErrorForMcp(e) }], isError: true };
      }
    }
  );

  server.tool(
    "get_filesystem_tree",
    "Get the project's file/directory tree with optional filtering by extension (e.g. *.gd, *.tscn)",
    {
      path: z.string().optional().describe("Root path to scan (default: res://)"),
      filter: z.string().optional().describe("Glob filter pattern (e.g. '*.gd', '*.tscn')"),
      max_depth: z.number().optional().describe("Maximum directory depth to scan (default: 10)"),
    },
    async (params) => {
      try {
        const result = await godot.sendCommand("get_filesystem_tree", params);
        return { content: [{ type: "text", text: JSON.stringify(result, null, 2) }] };
      } catch (e) {
        return { content: [{ type: "text", text: formatErrorForMcp(e) }], isError: true };
      }
    }
  );

  server.tool(
    "search_files",
    "Search for files by name: a case-insensitive substring or a glob pattern. With fuzzy=true (Godot 4.8+) files are ranked by Godot's fuzzy matcher instead, so an abbreviation like 'plyrctl' finds player_controller.gd.",
    {
      query: z.string().describe("Search query (substring or glob pattern; any abbreviation with fuzzy=true)"),
      path: z.string().optional().describe("Root path to search (default: res://)"),
      file_type: z.string().optional().describe("Filter by file extension (e.g. 'gd', 'tscn')"),
      max_results: z.number().optional().describe("Maximum results to return (default: 50)"),
      fuzzy: z.boolean().optional().describe("Godot 4.8+: rank whole paths with the engine's FuzzySearch, best match first, and return their scores. .uid sidecar files are skipped unless file_type is 'uid'."),
    },
    async (params) => {
      try {
        const result = await godot.sendCommand("search_files", params);
        return { content: [{ type: "text", text: JSON.stringify(result, null, 2) }] };
      } catch (e) {
        return { content: [{ type: "text", text: formatErrorForMcp(e) }], isError: true };
      }
    }
  );

  server.tool(
    "search_in_files",
    "Search for text content inside project files (grep-like). Skips every dot-prefixed file and directory, and skips addons/ unless include_addons is true — though an explicit path inside addons/ is searched regardless.",
    {
      query: z.string().describe("Text to search for (plain text or regex pattern)"),
      path: z.string().optional().describe("Root path to search (default: res://)"),
      regex: z.boolean().optional().describe("Use regex matching (default: false)"),
      file_type: z.string().optional().describe("Filter by file extension (e.g. 'gd', 'tscn'). Without it, only these extensions are searched: gd, tscn, tres, cfg, godot, gdshader, md, txt, json — pass file_type explicitly for anything else."),
      max_results: z.number().int().positive().optional().describe("Maximum results to return (default: 50)"),
      include_addons: z.boolean().optional().describe("Also search addons/ (default: false). Needed when debugging vendored third-party addon code."),
    },
    async (params) => {
      try {
        const result = await godot.sendCommand("search_in_files", params);
        return { content: [{ type: "text", text: JSON.stringify(result, null, 2) }] };
      } catch (e) {
        return { content: [{ type: "text", text: formatErrorForMcp(e) }], isError: true };
      }
    }
  );

  server.tool(
    "get_project_settings",
    "Read project.godot settings by section or specific key. Set non_default_only=true to list only settings that differ from the engine default — a compact view of what a project actually configures.",
    {
      section: z.string().optional().describe("Settings section prefix (e.g. 'display/window')"),
      key: z.string().optional().describe("Specific setting key (e.g. 'display/window/size/viewport_width')"),
      non_default_only: z.boolean().optional().describe("Only return settings whose value differs from the engine default (default: false). Custom keys always count as non-default. The response adds a 'defaults' map with each returned setting's default value. Combine with 'section' to narrow further. Ignored when 'key' is given."),
    },
    async (params) => {
      try {
        const result = await godot.sendCommand("get_project_settings", params);
        return { content: [{ type: "text", text: JSON.stringify(result, null, 2) }] };
      } catch (e) {
        return { content: [{ type: "text", text: formatErrorForMcp(e) }], isError: true };
      }
    }
  );

  server.tool(
    "set_project_setting",
    "Set a project setting value (e.g. viewport size, main scene). Saves to project.godot via the editor API. For an existing key the declared type is preserved, so a string setting stays a String even when its value looks numeric. Container types are set by passing an array. Refuses to write 'editor_plugins/enabled' — use EditorInterface.set_plugin_enabled() instead.",
    {
      key: z.string().describe("Setting key (e.g. 'display/window/size/viewport_width', 'application/run/main_scene')"),
      value: z
        .union([
          z.string(),
          z.number(),
          z.boolean(),
          z.array(z.union([z.string(), z.number(), z.boolean()])),
          z.array(z.array(z.number())),
          z.record(z.string(), z.unknown()),
        ])
        .describe(
          "Value to set. Arrays build container types: [x, y] for vector2/vector2i, [r, g, b, a] for color, ['a', 'b'] for packed_string_array, and nested arrays for packed_vector2_array ([[0, 0], [1, 2]]) and packed_color_array ([[1, 0, 0, 1]]). Values that cannot be represented in the target type are rejected rather than coerced."
        ),
      type: z
        .enum([
          "string", "string_name", "int", "float", "bool",
          "vector2", "vector2i", "vector3", "vector3i",
          "rect2", "rect2i", "color", "array", "dictionary",
          "packed_string_array", "packed_int32_array", "packed_int64_array",
          "packed_float32_array", "packed_float64_array",
          "packed_vector2_array", "packed_color_array",
        ])
        .optional()
        .describe("Force the stored type. Required to create a NEW key with a non-default type, and the only way to force a String for a numeric-looking value. Existing keys keep their declared type when omitted."),
    },
    async (params) => {
      try {
        const result = await godot.sendCommand("set_project_setting", params);
        return { content: [{ type: "text", text: JSON.stringify(result, null, 2) }] };
      } catch (e) {
        return { content: [{ type: "text", text: formatErrorForMcp(e) }], isError: true };
      }
    }
  );
}
