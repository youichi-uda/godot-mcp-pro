import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";

/**
 * Tools that change nothing: not the project, not the editor, not the running
 * game. Clients show them as such (readOnlyHint).
 */
export const READ_ONLY_TOOLS = new Set([
  "find_ui_elements",
  "get_animation_info",
  "get_class_reference",
  "get_editor_errors",
  "get_filesystem_tree",
  "get_game_node_properties",
  "get_game_scene_tree",
  "get_input_actions",
  "get_node_properties",
  "get_output_log",
  "get_project_info",
  "get_project_settings",
  "get_scene_tree",
  "get_signals",
  "read_resource",
  "read_script",
  "search_files",
  "search_in_files",
  "tilemap_get_info",
  "wait_for_editor",
  "check_connection",
  "get_edition_info",
]);

/** Read-only unless one of these parameters is used. */
export const READ_ONLY_WITHOUT: Record<string, string[]> = {
  get_editor_screenshot: ["save_path"],
  get_game_screenshot: ["save_path"],
};

/**
 * The add-on copies files before a tool changes them, and looks at them
 * afterwards. That comes on top of what the tool itself may take: at most 10 s
 * of waiting for the first copies, and some seconds in a large project. A tool
 * that only reads gets no copies.
 */
export const checkpointTimeMs = (method: string): number =>
  READ_ONLY_TOOLS.has(method) ? 0 : 15000;

/** Adds readOnlyHint to the registrations of READ_ONLY_TOOLS. */
export function createAnnotatingServer(server: McpServer): McpServer {
  return new Proxy(server, {
    get(target, prop, receiver) {
      if (prop === "tool") {
        return function annotatingTool(name: string, ...args: unknown[]) {
          if (READ_ONLY_TOOLS.has(name)) {
            args.splice(args.length - 1, 0, { readOnlyHint: true });
          }
          return (target.tool as Function).call(target, name, ...args);
        };
      }
      return Reflect.get(target, prop, receiver);
    },
  });
}
