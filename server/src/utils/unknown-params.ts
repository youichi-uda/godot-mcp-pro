import type { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { CallToolRequestSchema } from "@modelcontextprotocol/sdk/types.js";
import { z } from "zod";
import type { GodotConnection } from "../godot-connection.js";

/**
 * zod drops parameters a tool does not have without a word: add_node with
 * `parent` instead of `parent_path` would put the node below the root and
 * report success. So the names are compared with the schema before the call.
 */

type Schema = {
  type?: string | string[];
  properties?: Record<string, Schema>;
  additionalProperties?: unknown;
  items?: Schema;
  anyOf?: Schema[];
};

export interface UnknownParam {
  /** Where it was: "parent" or "nodes[1].parent". */
  path: string;
  /** Parameters that were probably meant and are not given. */
  meant: string[];
}

export function unknownParams(schema: Schema, value: unknown, path = ""): UnknownParam[] {
  if (schema.anyOf) {
    const typed = schema.anyOf.filter((s) => s.properties || s.items);
    return typed.length === 1 ? unknownParams(typed[0], value, path) : [];
  }
  if (typeof value === "string" && (schema.items || schema.properties)) {
    // Models also pass lists as JSON text; see zod-coerce.ts.
    try {
      value = JSON.parse(value);
    } catch {
      return [];
    }
  }
  if (Array.isArray(value)) {
    const items = schema.items;
    return items ? value.flatMap((v, i) => unknownParams(items, v, `${path}[${i}]`)) : [];
  }
  const known = schema.properties;
  if (typeof value !== "object" || value === null || !known) return [];
  const open = schema.additionalProperties !== undefined && schema.additionalProperties !== false;
  const given = value as Record<string, unknown>;
  const at = (key: string) => (path ? `${path}.${key}` : key);
  return Object.entries(given).flatMap(([key, inner]) => {
    if (Object.hasOwn(known, key)) return unknownParams(known[key], inner, at(key));
    if (open) return [];
    return [{ path: at(key), meant: Object.keys(known).filter((k) => !Object.hasOwn(given, k) && alike(key, k)) }];
  });
}

function parts(name: string): string[] {
  return name.replace(/([a-z])([A-Z])/g, "$1_$2").toLowerCase().split(/[^a-z0-9]+/).filter(Boolean);
}

/** parent / parent_path, nodePath / node_path, colour / color, file / file_path */
function alike(a: string, b: string): boolean {
  const [wordsA, wordsB] = [parts(a), parts(b)];
  if (wordsA.some((w) => w.length > 2 && wordsB.includes(w))) return true;
  const [x, y] = [wordsA.join(""), wordsB.join("")];
  return Math.min(x.length, y.length) >= 4 && distance(x, y) <= 2;
}

function distance(a: string, b: string): number {
  let row = Array.from({ length: b.length + 1 }, (_, i) => i);
  for (let i = 1; i <= a.length; i++) {
    const next = [i];
    for (let j = 1; j <= b.length; j++) {
      next[j] = Math.min(next[j - 1] + 1, row[j] + 1, row[j - 1] + (a[i - 1] === b[j - 1] ? 0 : 1));
    }
    row = next;
  }
  return row[b.length];
}

/** These do more when a parameter is missing, so they run with none that they do not know. */
const STRICT = new Set<string>();

/** The text of the refusal, or null when nothing given looks like a misspelt parameter. */
export function refusal(tool: string, schema: Schema, unknown: UnknownParam[]): string | null {
  const misspelt = STRICT.has(tool) ? unknown : unknown.filter((u) => u.meant.length > 0);
  if (misspelt.length === 0) return null;
  const what = misspelt.map((u) => `'${u.path}'${u.meant.length > 0 ? ` (did you mean ${u.meant.map((m) => `'${m}'`).join(" or ")}?)` : ""}`).join(", ");
  return `Nothing was done. ${tool} has no parameter ${what}. Its parameters: ${Object.keys(schema.properties ?? {}).join(", ")}`;
}

/**
 * Refuses calls with a misspelt parameter. Others that a tool does not have
 * (some clients add their own) do not stop the call; the answer names them.
 * `connection`: hears when a call begins and ends, and may have lines that the
 * next answer has to carry.
 * Call after the tools are registered.
 */
export function checkParamNames(server: McpServer, connection?: Pick<GodotConnection, "beginCall">): void {
  type Result = { content?: Array<{ type: string; text?: string }>; isError?: boolean };
  type Handler = (request: unknown, extra: unknown) => Promise<Result>;
  const inner = server as unknown as { _registeredTools: Record<string, { inputSchema?: z.ZodTypeAny }> };
  const handlers = (server.server as unknown as { _requestHandlers: Map<string, Handler> })._requestHandlers;
  const call = handlers.get("tools/call");
  if (!call) throw new Error("no tools are registered");

  const schemas = new Map<string, Schema | null>();
  const schemaOf = (name: string): Schema | null => {
    let schema = schemas.get(name);
    if (schema === undefined) {
      const zod = Object.hasOwn(inner._registeredTools, name) ? inner._registeredTools[name].inputSchema : undefined;
      schema = zod ? (z.toJSONSchema(zod, { io: "input", unrepresentable: "any" }) as Schema) : null;
      schemas.set(name, schema);
    }
    return schema;
  };

  server.server.setRequestHandler(CallToolRequestSchema, async (request, extra) => {
    const { name, arguments: args } = request.params;
    const schema = schemaOf(name);
    const unknown = schema ? unknownParams(schema, args ?? {}) : [];
    const refused = schema ? refusal(name, schema, unknown) : null;
    if (refused) return { content: [{ type: "text", text: refused }], isError: true };
    const end = connection?.beginCall();
    let result: Result | undefined;
    let lines: string[] = [];
    try {
      result = await call(request, extra);
    } finally {
      lines = end?.(Array.isArray(result?.content) && !extra.signal.aborted) ?? [];
    }
    if (unknown.length > 0 && Array.isArray(result.content)) {
      result.content.push({ type: "text", text: `Note: ${name} has no parameter ${unknown.map((u) => `'${u.path}'`).join(", ")}; it was ignored.` });
    }
    for (const line of lines) {
      // An error may say it already, without the full stop.
      if (!result.content!.some((c) => c.text?.includes(line.slice(0, -1)))) result.content!.push({ type: "text", text: line });
    }
    return result as never;
  });
}
