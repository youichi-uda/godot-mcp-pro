// Regression tests for closed GitHub issues, server side.
import { describe, it, expect, afterEach } from "vitest";
import { WebSocket } from "ws";
import { GodotConnection, parseGodotMessage } from "../src/godot-connection.js";
import { registerRuntimeTools } from "../src/tools/runtime-tools.js";
import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";

delete process.env.GODOT_MCP_PROJECT; // the shell may have one

const TEST_BASE = 16525;
const TEST_MAX = 16529;

const opened: GodotConnection[] = [];
const editors: WebSocket[] = [];
afterEach(() => {
  for (const ws of editors) ws.close();
  editors.length = 0;
  for (const c of opened) c.disconnect();
  opened.length = 0;
});

// What Godot's JSON.stringify produces for a string holding ANSI colour codes:
// \n is escaped, but ESC (0x1B) and the other control characters stay raw.
function godotStyleResponse(id: string, text: string): string {
  const escaped = text
    .replace(/\\/g, "\\\\")
    .replace(/"/g, '\\"')
    .replace(/\n/g, "\\n")
    .replace(/\t/g, "\\t")
    .replace(/\r/g, "\\r")
    .replace(/\v/g, "\\v"); // Godot's String.json_escape() writes VT as \v
  return `{"jsonrpc":"2.0","id":"${id}","result":{"raw_output":"${escaped}"}}`;
}

function editorThatAnswers(port: number, answer: (id: string) => string): Promise<WebSocket> {
  return new Promise((resolve, reject) => {
    let asked = false;
    const ws = new WebSocket(`ws://127.0.0.1:${port}`);
    ws.on("message", (data) => {
      const msg = JSON.parse(data.toString());
      if (!msg.id) return;
      // The first question of the server is always which project is open.
      ws.send(asked ? answer(msg.id) : JSON.stringify({ jsonrpc: "2.0", id: msg.id, result: { project_path: "C:/game/" } }));
      asked = true;
    });
    ws.once("open", () => resolve(ws));
    ws.once("error", reject);
  });
}

async function connected(): Promise<GodotConnection> {
  const c = new GodotConnection(TEST_BASE, false, { basePort: TEST_BASE, maxPort: TEST_MAX });
  opened.push(c);
  await c.connect();
  return c;
}

describe("issue #51: raw control characters in a response", () => {
  // VT plus a literal backslash-v (a Windows path), which must survive as is.
  const ansi = "\u001b[1m[INFO]:  \u001b[0musing GUT\nbell\u0007 vt\u000b C:\\very\\v end";

  it("the raw text really is invalid JSON (the precondition of the bug)", () => {
    expect(() => JSON.parse(godotStyleResponse("x", ansi))).toThrow();
  });

  it("parseGodotMessage repairs it and keeps the text unchanged", () => {
    const parsed = parseGodotMessage(godotStyleResponse("abc", ansi));
    expect(parsed.ok).toBe(true);
    if (parsed.ok) {
      expect(parsed.repaired).toBe(true);
      expect((parsed.value as any).result.raw_output).toBe(ansi);
    }
  });

  it("valid JSON is parsed as is, without the repair path", () => {
    const parsed = parseGodotMessage('{"id":"1","result":{"a":"b\\u001bc"}}');
    expect(parsed.ok && parsed.repaired).toBe(false);
  });

  it("unrepairable text still yields the request id", () => {
    const parsed = parseGodotMessage('{"jsonrpc":"2.0","id":"req-9","result":{"a": oops}}');
    expect(parsed.ok).toBe(false);
    if (!parsed.ok) expect(parsed.id).toBe("req-9");
  });

  it("a command whose result holds ESC resolves instead of timing out (old add-on)", async () => {
    const c = await connected();
    editors.push(await editorThatAnswers(c.getPort(), (id) => godotStyleResponse(id, ansi)));
    const started = Date.now();
    const result = (await c.sendCommand("get_output_log", {}, 5000)) as any;
    expect(result.raw_output).toBe(ansi);
    expect(Date.now() - started).toBeLessThan(2000);
  });

  it("an add-on that escapes (v1.20.3+) is read the same way", async () => {
    const c = await connected();
    const escapedByAddon = (id: string) =>
      godotStyleResponse(id, ansi)
        .replace(/[\u0000-\u001f]/g, (ch) => "\\u" + ch.charCodeAt(0).toString(16).padStart(4, "0"))
        .replace(/(?<!\\)((?:\\\\)*)\\v/g, "$1\\u000b");
    expect(() => JSON.parse(escapedByAddon("y"))).not.toThrow();
    editors.push(await editorThatAnswers(c.getPort(), escapedByAddon));
    const result = (await c.sendCommand("get_output_log", {}, 5000)) as any;
    expect(result.raw_output).toBe(ansi);
  });

  it("a response that cannot be parsed at all fails fast with a parse error", async () => {
    const c = await connected();
    editors.push(
      await editorThatAnswers(c.getPort(), (id) => `{"jsonrpc":"2.0","id":"${id}","result":{"a": oops}}`)
    );
    const started = Date.now();
    await expect(c.sendCommand("get_project_info", {}, 5000)).rejects.toThrow(/could not parse/);
    expect(Date.now() - started).toBeLessThan(2000);
  });
});

// execute_game_script with `await`: the add-on now waits for the coroutine.
// Code that awaits can run longer, so the server has to wait as long as the
// caller's timeout_sec allows instead of a fixed default.

describe("execute_game_script with await (server side)", () => {
  function captureHandler(): { call: (p: Record<string, unknown>) => Promise<unknown>; sent: unknown[][] } {
    const sent: unknown[][] = [];
    const server = new McpServer({ name: "test", version: "0.0.0" });
    let handler: ((p: Record<string, unknown>) => Promise<unknown>) | undefined;
    server.tool = function (name: string, ...args: unknown[]) {
      if (name === "execute_game_script") handler = args[args.length - 1] as typeof handler;
      return undefined as never;
    } as typeof server.tool;
    const godot = { sendCommand: async (...a: unknown[]) => { sent.push(a); return { output: [] }; } };
    registerRuntimeTools(server, godot as never);
    return { call: (p) => handler!(p), sent };
  }

  it("waits timeout_sec + margin for the game", async () => {
    const h = captureHandler();
    await h.call({ code: "await get_tree().create_timer(20).timeout", timeout_sec: 30 });
    expect(h.sent[0][0]).toBe("execute_game_script");
    expect(h.sent[0][2]).toBe(45000);
  });

  it("defaults to 10 s (+ margin) and caps at 120 s", async () => {
    const h = captureHandler();
    await h.call({ code: "_mcp_print(1)" });
    await h.call({ code: "x", timeout_sec: 999 });
    expect(h.sent[0][2]).toBe(25000);
    expect(h.sent[1][2]).toBe(135000);
  });
});
