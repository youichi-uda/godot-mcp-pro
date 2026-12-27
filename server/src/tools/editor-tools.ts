import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { z } from "zod";
import { GodotConnection } from "../godot-connection.js";
import { formatErrorForMcp } from "../utils/errors.js";

export function registerEditorTools(
  server: McpServer,
  godot: GodotConnection
): void {
  server.tool(
    "get_editor_errors",
    "Get recent errors and stack traces from the Godot editor log",
    {
      max_lines: z.number().optional().describe("Maximum log lines to scan for errors (default: 50)"),
    },
    async (params) => {
      try {
        const result = await godot.sendCommand("get_editor_errors", params);
        return { content: [{ type: "text", text: JSON.stringify(result) }] };
      } catch (e) {
        return { content: [{ type: "text", text: formatErrorForMcp(e) }], isError: true };
      }
    }
  );

  server.tool(
    "get_output_log",
    "Read the full Godot editor Output panel content. Unlike get_editor_errors which filters for errors only, this returns all output including print() statements and warnings.",
    {
      max_lines: z.number().optional().describe("Maximum number of lines to return from the end (default: 100)"),
      filter: z.string().optional().describe("Filter lines containing this substring (case-sensitive)"),
    },
    async (params) => {
      try {
        const result = await godot.sendCommand("get_output_log", params);
        return { content: [{ type: "text", text: JSON.stringify(result) }] };
      } catch (e) {
        return { content: [{ type: "text", text: formatErrorForMcp(e) }], isError: true };
      }
    }
  );

  server.tool(
    "get_editor_screenshot",
    "Capture a screenshot of the Godot editor window, or only its 3D or 2D viewport (source). By default it first waits while the editor is scanning the filesystem or showing an import/progress dialog (up to idle_timeout_sec), so the capture does not show the '(Re)Importing Assets' dialog. With source 'viewport_3d' or 'viewport_2d' it captures what that viewport shows at the moment.",
    {
      save_path: z.string().optional().describe("Optional res:// or user:// path to save the screenshot as PNG file (e.g. 'res://screenshot.png'). It has to end in .png; a picture that is there is replaced. When provided, the image is saved to disk and the file path is returned instead of base64 data."),
      source: z.enum(["editor", "viewport_3d", "viewport_2d"]).optional().describe("What to capture: the whole editor window (default), only the 3D viewport, or only the 2D canvas viewport. The 3D/2D viewports only render while their main screen is shown in the editor."),
      viewport_index: z.number().optional().describe("3D viewport index 0-3 for source 'viewport_3d' (default: 0)"),
      wait_for_idle: z.boolean().optional().describe("Wait for filesystem scans and progress dialogs (e.g. asset import) to finish before capturing (default: true)"),
      idle_timeout_sec: z.number().optional().describe("Maximum seconds to wait for the editor to become idle, 0-120 (default: 20). If it runs out, the capture is taken anyway and the response has busy_at_capture=true."),
    },
    async (params) => {
      try {
        const waitSec = params.wait_for_idle === false ? 0 : Math.min(Math.max(params.idle_timeout_sec ?? 20, 0), 120);
        const result = await godot.sendCommand(
          "get_editor_screenshot",
          params,
          waitSec * 1000 + 30000
        ) as Record<string, unknown>;
        const notes: string[] = [];
        if (typeof result?.waited_for_idle_ms === "number") notes.push(`waited ${result.waited_for_idle_ms} ms for the editor to become idle`);
        if (result?.warning) notes.push(String(result.warning));
        const suffix = notes.length ? ` — ${notes.join("; ")}` : "";
        if (result && typeof result === "object" && "saved_path" in result) {
          return {
            content: [
              {
                type: "text" as const,
                text: `Screenshot saved: ${result.saved_path} (${result.width}x${result.height})${suffix}`,
              },
            ],
          };
        }
        if (result && typeof result === "object" && "image_base64" in result) {
          return {
            content: [
              {
                type: "image" as const,
                data: result.image_base64 as string,
                mimeType: "image/png",
              },
              {
                type: "text" as const,
                text: `Screenshot captured: ${result.width}x${result.height}${suffix}`,
              },
            ],
          };
        }
        return { content: [{ type: "text", text: JSON.stringify(result) }] };
      } catch (e) {
        return { content: [{ type: "text", text: formatErrorForMcp(e) }], isError: true };
      }
    }
  );

  server.tool(
    "get_game_screenshot",
    "Capture a single screenshot of the running game (requires a scene to be playing). Good for checking static visual state (UI layout, scene composition, colors). One picture cannot show whether something moves: take two with a pause between them, or read the position twice with get_game_node_properties.",
    {
      save_path: z.string().optional().describe("Optional res:// or user:// path to save the screenshot as PNG file (e.g. 'res://screenshot.png'). It has to end in .png; a picture that is there is replaced. When provided, the image is saved to disk and the file path is returned instead of base64 data."),
    },
    async (params) => {
      try {
        const result = await godot.sendCommand("get_game_screenshot", params) as Record<string, unknown>;
        if (result && typeof result === "object" && "saved_path" in result) {
          return {
            content: [
              {
                type: "text" as const,
                text: `Game screenshot saved: ${result.saved_path} (${result.width}x${result.height})${result.note ? ` (${result.note})` : ""}`,
              },
            ],
          };
        }
        if (result && typeof result === "object" && "image_base64" in result) {
          return {
            content: [
              {
                type: "image" as const,
                data: result.image_base64 as string,
                mimeType: "image/png",
              },
              {
                type: "text" as const,
                text: `Game screenshot: ${result.width}x${result.height}${result.note ? ` (${result.note})` : ""}`,
              },
            ],
          };
        }
        return { content: [{ type: "text", text: JSON.stringify(result) }] };
      } catch (e) {
        return { content: [{ type: "text", text: formatErrorForMcp(e) }], isError: true };
      }
    }
  );

  server.tool(
    "get_signals",
    "Get all signals of a node, including current connections",
    {
      node_path: z.string().describe("Path to the node to inspect"),
    },
    async (params) => {
      try {
        const result = await godot.sendCommand("get_signals", params);
        return { content: [{ type: "text", text: JSON.stringify(result) }] };
      } catch (e) {
        return { content: [{ type: "text", text: formatErrorForMcp(e) }], isError: true };
      }
    }
  );

  server.tool(
    "reload_project",
    "Rescan the Godot project filesystem and reload scripts and project settings that changed on disk (no reconnection needed). Waits for the scan, up to 15 s, and lists scripts_reloaded and kept_unsaved (left alone: the script editor has unsaved changes in them). If a large asset cannot be loaded yet, call it again after a few seconds.",
    {},
    async () => {
      try {
        const result = await godot.sendCommand("reload_project");
        return { content: [{ type: "text", text: JSON.stringify(result) }] };
      } catch (e) {
        return { content: [{ type: "text", text: formatErrorForMcp(e) }], isError: true };
      }
    }
  );
}
