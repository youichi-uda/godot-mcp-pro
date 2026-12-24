import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { z } from "zod";
import { GodotConnection } from "../godot-connection.js";
import { formatErrorForMcp } from "../utils/errors.js";
import { coerceStringArray } from "../utils/zod-coerce.js";

export function registerRuntimeTools(
  server: McpServer,
  godot: GodotConnection
): void {
  server.tool(
    "get_game_scene_tree",
    "Get the scene tree of the currently running game (requires a scene to be playing). Supports filtering by script path, node type, or name.",
    {
      max_depth: z
        .number()
        .optional()
        .describe("Maximum tree depth (-1 for unlimited, default: -1)"),
      script_filter: z
        .string()
        .optional()
        .describe(
          "Only include nodes whose script path contains this string (e.g. 'enemy' matches 'enemy.gd', 'enemy_drone.gd')"
        ),
      type_filter: z
        .string()
        .optional()
        .describe(
          "Only include nodes of this Godot class (e.g. 'CharacterBody2D', 'Area2D')"
        ),
      named_only: z
        .boolean()
        .optional()
        .describe(
          "If true, exclude nodes with auto-generated names (names starting with '@'). Default: false"
        ),
    },
    async (params) => {
      try {
        const result = await godot.sendCommand("get_game_scene_tree", params);
        return {
          content: [
            { type: "text", text: JSON.stringify(result) },
          ],
        };
      } catch (e) {
        return {
          content: [{ type: "text", text: formatErrorForMcp(e) }],
          isError: true,
        };
      }
    }
  );

  server.tool(
    "get_game_node_properties",
    "Get properties of a node in the running game (requires a scene to be playing)",
    {
      node_path: z
        .string()
        .describe(
          "Absolute node path in the running game (e.g. '/root/Main/Player')"
        ),
      properties: coerceStringArray()
        .optional()
        .describe(
          "Specific property names to read (default: all editor-visible properties)"
        ),
    },
    async (params) => {
      try {
        const result = await godot.sendCommand(
          "get_game_node_properties",
          params
        );
        return {
          content: [
            { type: "text", text: JSON.stringify(result) },
          ],
        };
      } catch (e) {
        return {
          content: [{ type: "text", text: formatErrorForMcp(e) }],
          isError: true,
        };
      }
    }
  );

  server.tool(
    "execute_game_script",
    "Execute arbitrary GDScript code inside the running game process. Use _mcp_print() to output values. Code that takes longer than timeout_sec is not stopped: it goes on in the game, so do not send it a second time. Has access to the live scene tree and all game nodes. The code is always GDScript, also in a C# (Godot .NET) project: reach C# nodes by their C# names, e.g. node.call(\"TakeDamage\", 2), node.get(\"Hp\"), node.connect(\"Hit\", callable) for a [Signal] HitEventHandler.",
    {
      code: z
        .string()
        .describe(
          "GDScript code to execute in the running game. Use _mcp_print(value) to capture output. Code runs inside a run() function with access to the live game scene tree. `await` works (e.g. await get_tree().create_timer(0.5).timeout, await get_tree().process_frame, await some_signal): the result is returned when the code has finished."
        ),
      timeout_sec: z
        .number()
        .optional()
        .describe("How long to wait for the code to finish, in seconds (default 10, max 120). Raise it for code that awaits longer."),
    },
    async (params) => {
      try {
        const waitSec = Math.min(Math.max(Number(params.timeout_sec ?? 10), 1), 120);
        const result = await godot.sendCommand(
          "execute_game_script",
          params,
          (waitSec + 15) * 1000
        );
        return {
          content: [
            { type: "text", text: JSON.stringify(result) },
          ],
        };
      } catch (e) {
        return {
          content: [{ type: "text", text: formatErrorForMcp(e) }],
          isError: true,
        };
      }
    }
  );

  server.tool(
    "find_ui_elements",
    "Find the UI elements (Button, Label, LineEdit, CheckBox, Slider, etc.) in the running game, also those of an open dialog. Returns each element's text as it is translated on the screen (text_key: what it is translated from), type, position, and center point for clicking. on_screen: false with not_seen_because: a player does not see it now (transparent, scrolled away, not typed out yet, outside the screen). What lies in front of an element is not looked at.",
    {
      type_filter: z
        .string()
        .optional()
        .describe(
          "Only return elements of this type (e.g. 'Button', 'Label', 'CheckBox') or class_name. Default: all types. ProgressBar, images and the like are never listed"
        ),
    },
    async (params) => {
      try {
        const result = await godot.sendCommand("find_ui_elements", params);
        return {
          content: [
            { type: "text", text: JSON.stringify(result) },
          ],
        };
      } catch (e) {
        return {
          content: [{ type: "text", text: formatErrorForMcp(e) }],
          isError: true,
        };
      }
    }
  );
}
