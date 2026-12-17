import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { FREE, FULL_ADDS, LICENSE, PRICE, REPOSITORY, STORE, VERSION, WEBSITE } from "../edition.js";

export function registerEditionInfo(server: McpServer): void {
  server.tool(
    "get_edition_info",
    "What this Free Edition can do and what the paid full version of Godot MCP Pro adds, with price and links. Use it when the user asks about the difference, or when they ask for something that cannot be done with the tools here. Works without Godot and changes nothing.",
    {},
    async () => ({
      content: [{
        type: "text",
        text: JSON.stringify({
          edition: "Free Edition",
          license: LICENSE,
          version: VERSION,
          this_edition: FREE,
          full_version_adds: FULL_ADDS,
          not_having_a_tool: "Some of this can also be done here with general tools, e.g. a light with add_node and update_property, or a shader file written as text. Say so when that is enough for the task.",
          full_version: { price: PRICE, website: WEBSITE, store: STORE },
          switching: "The setup of the full version replaces this server in the client config. The Godot plugin is the same, so projects need no change.",
          source: REPOSITORY,
        }, null, 2),
      }],
    })
  );
}
