// Only an editor may dial the server. A browser names the page that a
// connection comes from ("Origin"); Godot does not.
import { afterEach, describe, expect, it } from "vitest";
import { WebSocket } from "ws";
import { GodotConnection } from "../src/godot-connection.js";
import { freePort } from "./free-port.js";

delete process.env.GODOT_MCP_PROJECT; // the shell may have one

const undo: Array<() => void> = [];
afterEach(() => {
  for (const f of undo.splice(0).reverse()) f();
  delete process.env.GODOT_MCP_TOKEN;
});

const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));

async function server() {
  const said: string[] = [];
  const c = new GodotConnection(await freePort(), true, { log: (text) => said.push(text) });
  undo.push(() => c.disconnect());
  await c.connect();
  return { c, said };
}

/** Dials the server, answers what an editor answers, and asks for the token. */
async function dial(c: GodotConnection, headers: Record<string, string>, project = "/games/a") {
  const ws = new WebSocket(`ws://127.0.0.1:${c.getPort()}`, { headers });
  const got: Array<{ method: string; params: Record<string, unknown> }> = [];
  undo.push(() => ws.terminate());
  ws.on("message", (data) => {
    const msg = JSON.parse(String(data));
    got.push(msg);
    if (msg.id) ws.send(JSON.stringify({ jsonrpc: "2.0", id: msg.id, result: { project_path: project, project_name: "x", from: project } }));
  });
  const status = await new Promise<number>((done) => {
    ws.once("open", () => {
      ws.send(JSON.stringify({ jsonrpc: "2.0", method: "auth_required", params: {} }));
      done(101);
    });
    ws.once("unexpected-response", (_req, res) => done(res.statusCode ?? 0));
    ws.once("error", () => done(0));
  });
  await sleep(100);
  return { ws, got, status };
}

describe("a page in the browser is no editor", () => {
  for (const origin of ["https://example.com", "http://localhost:3000", "http://127.0.0.1", "null", "file://"]) {
    it(`refuses a connection with the origin ${origin}`, async () => {
      process.env.GODOT_MCP_TOKEN = "secret";
      const { c, said } = await server();
      const page = await dial(c, { Origin: origin });
      expect(page.status).toBe(403);
      expect(page.got).toEqual([]); // no question, no token
      expect(c.isConnected()).toBe(false);
      expect(c.projectProblem()).toBeNull();
      expect(said.join("\n")).toContain("web page");
      expect(said.join("\n")).not.toContain("Godot editor connected");
      await expect(c.sendCommand("create_script", { content: "text" })).rejects.toThrow("not connected");
    });
  }

  it("refuses a connection under the name of another computer", async () => {
    const { c } = await server();
    for (const host of ["example.com", `example.com:${c.getPort()}`, "127.0.0.1.example.com", "localhost.example.com", "user@example.com"]) {
      const page = await dial(c, { Host: host });
      expect(page.status, host).not.toBe(101);
      expect(page.got, host).toEqual([]);
    }
    expect(c.isConnected()).toBe(false);
  });

  it("leaves the editor in use alone", async () => {
    const { c } = await server();
    const editor = await dial(c, {});
    expect(c.isConnected()).toBe(true);
    const page = await dial(c, { Origin: "https://example.com" }); // says it has the same project
    expect(page.status).toBe(403);
    expect(editor.ws.readyState).toBe(WebSocket.OPEN);
    await c.sendCommand("get_scene_tree");
    expect(editor.got.at(-1)?.method).toBe("get_scene_tree");
    expect(page.got).toEqual([]);
  });

  it("takes an editor as before, also under the names of this computer", async () => {
    process.env.GODOT_MCP_TOKEN = "secret";
    const { c } = await server();
    for (const host of [`127.0.0.1:${c.getPort()}`, `localhost:${c.getPort()}`, `[::1]:${c.getPort()}`]) {
      const editor = await dial(c, { Host: host });
      expect(editor.status, host).toBe(101);
      expect(c.isConnected(), host).toBe(true);
      expect(editor.got.some((m) => m.method === "auth" && m.params.token === "secret"), host).toBe(true);
    }
  });
});
