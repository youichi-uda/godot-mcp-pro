import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { z } from "zod";
import { GodotConnection } from "../godot-connection.js";

/** Server-side tools about the editor connection itself; they never reach Godot. */
export function registerConnectionTools(
  server: McpServer,
  godot: GodotConnection
): void {
  server.tool(
    "wait_for_editor",
    "Wait until the Godot editor plugin has connected to this MCP server. Useful right after the server starts (the editor dials in within a few seconds) or after the project was reopened, instead of retrying calls that fail with 'not connected'. Returns {connected, port, waited_ms, project}; the call is an error if the editor did not connect within timeout_sec.",
    {
      timeout_sec: z.number().optional().describe("Maximum seconds to wait, 0-600 (default: 30)"),
    },
    async (params) => {
      const timeoutSec = Math.min(Math.max(params.timeout_sec ?? 30, 0), 600);
      const started = Date.now();
      const connected = await godot.waitForEditor(timeoutSec * 1000);
      const result: Record<string, unknown> = {
        connected,
        port: godot.getPort(),
        waited_ms: Date.now() - started,
        project: godot.getProject(),
      };
      if (!connected) {
        result.suggestion =
          godot.projectProblem() ??
          "Make sure the Godot editor is running with the Godot MCP Pro plugin enabled.";
      }
      return {
        content: [{ type: "text", text: JSON.stringify(result, null, 2) }],
        ...(connected ? {} : { isError: true }),
      };
    }
  );
}
