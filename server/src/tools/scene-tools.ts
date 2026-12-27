import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { z } from "zod";
import { GodotConnection } from "../godot-connection.js";
import { formatErrorForMcp } from "../utils/errors.js";

export function registerSceneTools(
  server: McpServer,
  godot: GodotConnection
): void {
  server.tool(
    "get_scene_tree",
    "Get the live scene tree of the currently edited scene, showing all nodes, types, and hierarchy",
    {
      max_depth: z.number().optional().describe("Max tree depth to return (-1 for unlimited)"),
    },
    async (params) => {
      try {
        const result = await godot.sendCommand("get_scene_tree", params);
        return { content: [{ type: "text", text: JSON.stringify(result) }] };
      } catch (e) {
        return { content: [{ type: "text", text: formatErrorForMcp(e) }], isError: true };
      }
    }
  );

  server.tool(
    "create_scene",
    "Create a new scene file with a specified root node type. Refuses to overwrite an existing scene unless force is set. With force=true an existing scene is overwritten even when it is open in the editor: its tab is then reloaded from the new file (unsaved edits in that tab are discarded) and the response has reloaded_open_scene=true. The new scene is then opened in the editor (open=true by default), so add_node and other node tools work on it straight away; the response's opened field says whether it is the active scene.",
    {
      path: z.string().describe("Path for the new scene (e.g. 'res://scenes/enemy.tscn')"),
      root_type: z.string().optional().describe("Root node type (default: Node2D). Must be a concrete Node subclass. Examples: Node2D, Node3D, Control, CharacterBody2D"),
      root_name: z.string().optional().describe("Root node name (defaults to filename)"),
      force: z.boolean().optional().describe("Overwrite the scene if it already exists, including a scene open in the editor, whose tab is reloaded and loses its unsaved edits (default: false)"),
      open: z.boolean().optional().describe("Open the new scene in the editor and make it the active scene (default: true). Pass false to only write the file"),
    },
    async (params) => {
      try {
        const result = await godot.sendCommand("create_scene", params);
        return { content: [{ type: "text", text: JSON.stringify(result) }] };
      } catch (e) {
        return { content: [{ type: "text", text: formatErrorForMcp(e) }], isError: true };
      }
    }
  );

  server.tool(
    "open_scene",
    "Open a scene file in the Godot editor. If it is open already and its file was changed outside the editor, it is loaded again, unless the editor has unsaved changes of it: then scene_changed_outside says what to do.",
    {
      path: z.string().describe("Path to the scene file (e.g. 'res://scenes/main.tscn')"),
      discard_unsaved: z
        .boolean()
        .optional()
        .describe("If the scene is open already: load it from its file even if that loses unsaved changes in the editor, which can be the user's (default: false)"),
    },
    async (params) => {
      try {
        const result = await godot.sendCommand("open_scene", params);
        return { content: [{ type: "text", text: JSON.stringify(result) }] };
      } catch (e) {
        return { content: [{ type: "text", text: formatErrorForMcp(e) }], isError: true };
      }
    }
  );

  server.tool(
    "add_scene_instance",
    "Add an existing scene as a child node (instancing) in the current scene",
    {
      scene_path: z.string().describe("Path to the scene to instance (e.g. 'res://scenes/enemy.tscn')"),
      parent_path: z.string().optional().describe("Parent node path (default: root '.')"),
      name: z.string().optional().describe("Custom name for the instance"),
    },
    async (params) => {
      try {
        const result = await godot.sendCommand("add_scene_instance", params);
        return { content: [{ type: "text", text: JSON.stringify(result) }] };
      } catch (e) {
        return { content: [{ type: "text", text: formatErrorForMcp(e) }], isError: true };
      }
    }
  );

  server.tool(
    "play_scene",
    "Run a scene in the Godot editor (main scene, current scene, or specific path)",
    {
      mode: z.string().optional().describe("'main' (default), 'current', or a scene file path"),
    },
    async (params) => {
      try {
        const result = await godot.sendCommand("play_scene", params);
        return { content: [{ type: "text", text: JSON.stringify(result) }] };
      } catch (e) {
        return { content: [{ type: "text", text: formatErrorForMcp(e) }], isError: true };
      }
    }
  );

  server.tool(
    "stop_scene",
    "Stop the currently playing scene",
    {},
    async () => {
      try {
        const result = await godot.sendCommand("stop_scene");
        return { content: [{ type: "text", text: JSON.stringify(result) }] };
      } catch (e) {
        return { content: [{ type: "text", text: formatErrorForMcp(e) }], isError: true };
      }
    }
  );

  server.tool(
    "save_scene",
    "Save the currently edited scene to disk. When another program changed the file since the editor loaded or saved it, the scene is loaded again first (scenes_taken_over) or, if it has unsaved changes in the editor, nothing is saved: open_scene with discard_unsaved=true takes the file, discard_outside_changes=true keeps the editor's scene. Resource files (.tres) that Godot writes along are checked, too: one that only another program changed is taken over by itself; one that was changed in the editor as well stops the save, and take_outside_changes or discard_outside_changes says which version stays.",
    {
      path: z.string().optional().describe("Optional path to save to (defaults to current scene path)"),
      drop_shader_values: z.boolean().optional().describe("Save even if a shader of the scene does not compile, losing the values of its materials (default: false)"),
      discard_outside_changes: z.boolean().optional().describe("Save even if the file was changed outside the editor, losing that change (default: false)"),
      take_outside_changes: z.boolean().optional().describe("For .tres files that were changed both outside and in the editor: take the file and lose the change in the editor (default: false). Together with discard_outside_changes: the editor's scenes and the .tres files as they are on the disk"),
    },
    async (params) => {
      try {
        const result = await godot.sendCommand("save_scene", params);
        return { content: [{ type: "text", text: JSON.stringify(result) }] };
      } catch (e) {
        return { content: [{ type: "text", text: formatErrorForMcp(e) }], isError: true };
      }
    }
  );
}
