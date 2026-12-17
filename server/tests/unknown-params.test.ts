import { describe, it, expect } from "vitest";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { InMemoryTransport } from "@modelcontextprotocol/sdk/inMemory.js";
import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import type { GodotConnection } from "../src/godot-connection.js";
import { registerTools } from "../src/tools/register-all.js";
import { checkParamNames } from "../src/utils/unknown-params.js";
import { listSingleTypes } from "../src/utils/json-schema.js";

type Sent = { method: string; params: Record<string, unknown> };

async function connect() {
  const sent: Sent[] = [];
  const godot = new Proxy({} as GodotConnection, {
    get: (_t, prop) =>
      prop === "sendCommand"
        ? async (method: string, params: Record<string, unknown>) => {
            sent.push({ method, params });
            return { ok: true };
          }
        : undefined,
  });
  const server = new McpServer({ name: "t", version: "0" });
  registerTools(server, godot);
  listSingleTypes(server);
  checkParamNames(server);
  const client = new Client({ name: "c", version: "0" });
  const [a, b] = InMemoryTransport.createLinkedPair();
  await Promise.all([server.connect(a), client.connect(b)]);
  const call = async (name: string, args: Record<string, unknown>) => {
    const r = (await client.callTool({ name, arguments: args })) as { isError?: boolean; content: { text?: string }[] };
    return { error: r.isError === true, text: r.content.map((c) => c.text ?? "").join("\n") };
  };
  return { sent, client, call };
}

describe("parameters a tool does not have", () => {
  it("refuses a misspelt one, names the right one and does not call Godot", async () => {
    const { sent, call } = await connect();
    for (const [args, key, meant] of [
      [{ type: "Node2D", parent: "World" }, "parent", "parent_path"],
      [{ type: "Node2D", parentPath: "World" }, "parentPath", "parent_path"],
      [{ type: "Node2D", nmae: "A" }, "nmae", "name"],
    ] as const) {
      const r = await call("add_node", args);
      expect(r.error).toBe(true);
      expect(r.text).toContain(`'${key}'`);
      expect(r.text).toContain(`'${meant}'`);
    }
    expect(sent).toEqual([]);
  });

  it("looks into lists, also when they are passed as JSON text", async () => {
    const { sent, call } = await connect();
    const events = [{ type: "key", keycode: "A" }, { type: "key", keycode: "B", presed: true }];
    for (const value of [events, JSON.stringify(events)]) {
      const r = await call("simulate_sequence", { events: value });
      expect(r.error).toBe(true);
      expect(r.text).toContain("events[1].presed");
    }
    expect(sent).toEqual([]);
  });

  it("does not look at free objects such as properties", async () => {
    const { sent, call } = await connect();
    const r = await call("add_node", { type: "Label", properties: { anything: 1, text: "x" } });
    expect(r).toMatchObject({ error: false });
    expect(r.text).not.toContain("Note:");
    expect(sent).toHaveLength(1);
  });

  it("runs the call and says so when the name is like none of the tool's", async () => {
    const { sent, call } = await connect();
    const r = await call("add_node", { type: "Node2D", explanation: "why" });
    expect(r.error).toBe(false);
    expect(r.text).toContain("'explanation'; it was ignored");
    expect(sent).toHaveLength(1);
    expect(sent[0].params).not.toHaveProperty("explanation");
  });

  it("says so for a tool without parameters too", async () => {
    const { call } = await connect();
    const r = await call("stop_scene", { filter: "errors" });
    expect(r.error).toBe(false);
    expect(r.text).toContain("'filter'; it was ignored");
  });

  it("leaves the listed schemas as they were", async () => {
    const { client } = await connect();
    const { tools } = await client.listTools();
    expect(tools.length).toBe(63);
    for (const t of tools) expect(JSON.stringify(t.inputSchema)).not.toContain('"additionalProperties":false');
  });
});
