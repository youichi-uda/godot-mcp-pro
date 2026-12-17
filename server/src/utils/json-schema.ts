import type { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { ListToolsRequestSchema } from "@modelcontextprotocol/sdk/types.js";

/**
 * zod 4.6 writes a union of plain types as `type: ["string", "number"]`.
 * JSON Schema allows that, but some clients and model APIs accept one string
 * only, so it goes back to the `anyOf` that earlier versions sent.
 */
export function singleTypes<T>(schema: T): T {
  if (Array.isArray(schema)) return schema.map(singleTypes) as T;
  if (typeof schema !== "object" || schema === null) return schema;
  const out: Record<string, unknown> = {};
  for (const [key, value] of Object.entries(schema)) {
    if (key === "type" && Array.isArray(value)) out.anyOf = value.map((type) => ({ type }));
    else out[key] = singleTypes(value);
  }
  return out as T;
}

/** Applies singleTypes to what tools/list answers. Call after the tools are registered. */
export function listSingleTypes(server: McpServer): void {
  type Handler = (request: unknown, extra: unknown) => Promise<{ tools: Array<{ inputSchema: unknown }> }>;
  const handlers = (server.server as unknown as { _requestHandlers: Map<string, Handler> })._requestHandlers;
  const list = handlers.get("tools/list");
  if (!list) throw new Error("no tools are registered");
  server.server.setRequestHandler(ListToolsRequestSchema, async (request, extra) => {
    const result = await list(request, extra);
    return {
      ...result,
      tools: result.tools.map((t) => ({ ...t, inputSchema: singleTypes(t.inputSchema) })),
    } as never;
  });
}
