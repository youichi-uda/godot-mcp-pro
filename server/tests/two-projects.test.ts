import { createServer } from "node:http";
import type { AddressInfo } from "node:net";
import { httpHandler } from "../src/utils/http-sessions.js";
// Two projects open in Godot: a command must never end up in the one that was
// not meant. The editors here are stand-ins that speak the add-on's protocol.
import { afterEach, describe, expect, it } from "vitest";
import { mkdirSync, mkdtempSync, realpathSync, rmSync, symlinkSync, writeFileSync } from "fs";
import { tmpdir } from "os";
import { join, resolve } from "path";
import { WebSocket } from "ws";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { InMemoryTransport } from "@modelcontextprotocol/sdk/inMemory.js";
import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { GodotConnection } from "../src/godot-connection.js";
import { editorProject } from "../src/setup/project.js";
import { registerProjectTools } from "../src/tools/project-tools.js";
import { registerConnectionTools } from "../src/tools/connection-tools.js";
import { normalizeProjectDir, sameProject } from "../src/utils/port-registry.js";
import { checkParamNames } from "../src/utils/unknown-params.js";
import { freePort } from "./free-port.js";

const undo: Array<() => void> = [];
afterEach(() => {
  for (const f of undo.splice(0).reverse()) f();
  delete process.env.GODOT_MCP_PROJECT;
  delete process.env.GODOT_MCP_TOKEN;
});

const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));
async function until(what: () => boolean) {
  for (let i = 0; i < 200 && !what(); i++) await sleep(10);
  expect(what()).toBe(true);
}

async function server(options: { project?: string; returnMs?: number; connectWaitMs?: number } = {}) {
  if (options.project !== undefined) process.env.GODOT_MCP_PROJECT = options.project;
  const c = new GodotConnection(await freePort(), true, { returnMs: options.returnMs, connectWaitMs: options.connectWaitMs, log: () => {} });
  undo.push(() => c.disconnect());
  await c.connect();
  return c;
}

/** Where Godot says a project is: absolute on this system, with slashes. */
const at = (name: string) => resolve("/games", name).replace(/\\/g, "/");
const [A, B] = [at("a"), at("b")];

interface Stand { ws: WebSocket; got: string[]; closed: () => boolean }

/** An editor with this project. `got`: the commands that reached it. */
async function editor(c: { getPort(): number }, project: string, how: { token?: string; mute?: boolean; answer?: unknown; old?: "with the tool" | "without" } = {}): Promise<Stand> {
  const ws = new WebSocket(`ws://127.0.0.1:${c.getPort()}`);
  const got: string[] = [];
  let authed = !how.token;
  let asked = false;
  const send = (m: object) => ws.send(JSON.stringify({ jsonrpc: "2.0", ...m }));
  ws.on("message", (data) => {
    const { id, method, params } = JSON.parse(String(data));
    if (method === "auth") {
      authed = params.token === how.token;
      return send(authed ? { id, result: {} } : { id, error: { code: -32001, message: "Invalid token" } });
    }
    if (method === "ping" || method === "pong") return;
    if (!authed) return send({ id, error: { code: -32001, message: "This editor requires a connection token." } });
    const result = { project_path: `${project}/`, project_name: project.split("/").pop(), from: project };
    const question = how.old ? "get_project_info" : "identify";
    if (method === "identify" && how.old) return send({ id, error: { code: -32601, message: "Unknown method: identify", data: { available_methods: [] } } });
    if (method === question && (!asked || method === "identify" || how.old === "without")) {
      asked = true;
      if (how.mute) return;
      if (how.old === "without") return send({ id, error: { code: -32000, message: "Tool 'get_project_info' is disabled" } });
      return send({ id, result: "answer" in how ? how.answer : result });
    }
    got.push(method);
    send({ id, result });
  });
  await new Promise((done, fail) => { ws.once("open", done); ws.once("error", fail); });
  if (how.token) send({ method: "auth_required", params: {} });
  undo.push(() => ws.terminate());
  if (authed) await until(() => asked);
  return { ws, got, closed: () => ws.readyState === WebSocket.CLOSED };
}

/** An AI client; returns what calls a tool. */
async function client(c: GodotConnection) {
  const mcp = new McpServer({ name: "test", version: "0" });
  registerProjectTools(mcp, c);
  registerConnectionTools(mcp, c);
  checkParamNames(mcp, c);
  const [x, y] = InMemoryTransport.createLinkedPair();
  const ai = new Client({ name: "test", version: "0" });
  await Promise.all([mcp.connect(x), ai.connect(y)]);
  return async (name = "get_project_info") => ((await ai.callTool({ name, arguments: {} })).content as { text: string }[]).map((t) => t.text);
}

const from = async (c: GodotConnection) => ((await c.sendCommand("create_script", {}, 3000)) as { from: string }).from;

describe("GODOT_MCP_PROJECT", () => {
  it("sends nothing to an editor with another project, and says which one is wanted and which is open", async () => {
    const c = await server({ project: at("wanted") });
    const b = await editor(c, at("other"));
    await sleep(50);
    const error = await from(c).catch((e) => e.message);
    expect(error).toContain(`GODOT_MCP_PROJECT is ${at("wanted")}`);
    expect(error).toContain(`"other" (${at("other")}). Nothing was sent to it`);
    expect(error).toContain("correct GODOT_MCP_PROJECT");
    expect(b.got).toEqual([]);
    expect(c.isConnected()).toBe(false);

    await editor(c, at("wanted"));
    expect(await from(c)).toBe(at("wanted"));
    expect(b.got).toEqual([]);
    expect(c.takeNotice()).toBeNull(); // it was chosen already
  });

  it("names the folder when it has no project", async () => {
    const c = await server({ project: join(tmpdir(), "no such game") });
    const error = await from(c).catch((e) => e.message);
    expect(error).toContain("no such game");
    expect(error).toContain("there is no project.godot in that folder");
  });

  it("takes the folder in any spelling", async () => {
    const root = realpathSync.native(mkdtempSync(join(tmpdir(), "gmp-two-")));
    undo.push(() => rmSync(root, { recursive: true, force: true }));
    const dir = join(root, "ゲーム 開発", "My Game (v2)");
    mkdirSync(dir, { recursive: true });
    writeFileSync(join(dir, "project.godot"), "");
    const link = join(root, "link");
    symlinkSync(dir, link, "junction");
    const godot = dir.replace(/\\/g, "/"); // how Godot names it
    const spellings = [dir, godot, `${godot}/`, `${godot}//`, join(dir, "project.godot"), ` ${dir} `, link];
    if (process.platform === "win32") spellings.push(dir.toUpperCase(), dir.toLowerCase(), `${dir}\\`);
    for (const spelling of spellings) {
      const c = await server({ project: spelling });
      await editor(c, godot);
      expect(await from(c), spelling).toBe(godot);
      c.disconnect();
    }
    // A name that only begins the same is another project.
    const c = await server({ project: dir });
    await editor(c, `${godot} 2`);
    await expect(from(c)).rejects.toThrow("Nothing was sent");
  });

  it("does not take a folder that is gone for one that only has a similar name", () => {
    const here = realpathSync.native(tmpdir()).replace(/\\/g, "/");
    expect(sameProject(here, `${here}/`)).toBe(true);
    expect(sameProject(here, `${here}-gone`)).toBe(false);
    const root = normalizeProjectDir("/");
    expect(root).toMatch(/^([A-Z]:)?\/$/i);
    expect(normalizeProjectDir("/project.godot")).toBe(root);
    expect(sameProject(root, process.cwd())).toBe(false);
  });

  it("knows the drives in WSL and tells letter case apart where the system does", () => {
    expect(sameProject("/mnt/c/Games/a", "C:/games/a")).toBe(true);
    expect(sameProject("/mnt/c/games/a", "D:/games/a")).toBe(false);
    if (process.platform === "linux") expect(sameProject("/home/a/Game", "/home/a/game")).toBe(false);
  });
});

describe("two projects and none chosen", () => {
  it("stays with the first, and tells about the other once", async () => {
    const c = await server();
    const a = await editor(c, A);
    expect(await from(c)).toBe(A);
    const b = await editor(c, B);
    await sleep(50);
    for (let i = 0; i < 5; i++) expect(await from(c)).toBe(A);
    expect(b.got).toEqual([]);
    expect(a.closed() || b.closed()).toBe(false);
    expect(c.takeNotice()).toBe(
      `Note: connected to "a" (${A}). "b" (${B}) is open in Godot, too. To choose one, set GODOT_MCP_PROJECT to its folder.`
    );
    expect(c.takeNotice()).toBeNull();
  });

  it("puts the note under the next answer of a tool", async () => {
    const c = await server();
    await editor(c, A);
    const call = await client(c);
    expect(await call()).toHaveLength(1);
    await editor(c, B);
    await sleep(50);
    const answer = await call();
    expect(answer).toHaveLength(2);
    expect(answer[1]).toContain('Note: connected to "a"');
    expect(await call()).toHaveLength(1);
    expect(JSON.parse((await call("wait_for_editor"))[0])).toMatchObject({ connected: true, project: A });
  });

  it("takes a new connection of the same project, as after a restart", async () => {
    const c = await server();
    const old = await editor(c, A);
    await editor(c, B);
    await from(c);
    const again = await editor(c, A);
    await until(old.closed);
    expect(await from(c)).toBe(A);
    expect(again.got).toContain("create_script");
  });

  it("does not go to the other project while the first one restarts", async () => {
    const c = await server({ returnMs: 60_000 });
    const a = await editor(c, A);
    const b = await editor(c, B);
    await from(c);
    a.ws.close();
    await until(() => !c.isConnected());
    const error = await from(c).catch((e) => e.message);
    expect(error).toContain(`The editor with "a" (${A}) has closed its connection`);
    expect(error).toContain(`"b" (${B}) is open, too; nothing was sent to it`);
    await editor(c, A);
    expect(await from(c)).toBe(A);
    expect(b.got).toEqual([]);
  });

  it("stops every call that was made before the change could be known", async () => {
    const c = await server({ returnMs: 100 });
    const a = await editor(c, A);
    const b = await editor(c, B);
    await from(c);
    a.ws.close();
    await until(() => !c.isConnected());
    await until(() => c.getProject() === B);
    const all = await Promise.allSettled([from(c), from(c), from(c)]);
    for (const r of all) {
      expect(r.status).toBe("rejected");
      expect((r as PromiseRejectedResult).reason.message).toMatch(/"a" .* is gone.*"b" .*Nothing was sent to it/);
    }
    expect(b.got).toEqual([]);
    await sleep(2100);
    expect(await from(c)).toBe(B); // meant, after having been told
    // The first one is the other one now.
    const back = await editor(c, A);
    await sleep(50);
    expect(await from(c)).toBe(B);
    expect(back.got).toEqual([]);
  }, 15_000);

  it("goes back to the first one when no call went elsewhere", async () => {
    const c = await server({ returnMs: 0 });
    const a = await editor(c, A);
    const b = await editor(c, B);
    await from(c);
    a.ws.close();
    await until(() => c.getProject() === B);
    await editor(c, A);
    await until(() => c.getProject() === A);
    expect(await from(c)).toBe(A);
    expect(b.got).toEqual([]);
  });

  it("asks an older plugin with the tool, and says what to do when that is switched off", async () => {
    const c = await server();
    const how = { old: "without" } as { old: "with the tool" | "without" };
    const none = await editor(c, B, how);
    await sleep(50);
    await expect(from(c)).rejects.toThrow("Tool 'get_project_info' is disabled. Nothing was sent to it.");
    expect(none.got).toEqual([]);
    how.old = "with the tool"; // switched on again in the panel
    expect(await from(c)).toBe(B);
    const other = await server();
    await editor(other, A, { old: "with the tool" });
    expect(await from(other)).toBe(A);
  });

  it("waits for the one that came first, when it is slower to answer", async () => {
    const c = await server();
    const slow = await editor(c, A, { mute: true });
    const b = await editor(c, B);
    let id = "";
    slow.ws.on("message", (d) => (id ||= JSON.parse(String(d)).id));
    await sleep(300);
    expect(c.isConnected()).toBe(false);
    const call = from(c);
    slow.ws.terminate(); // gone without an answer: now the second one is the first
    expect(await call).toBe(B);
    expect(b.got).toEqual(["create_script"]);
  });

  it("tells every client of an HTTP server for itself", async () => {
    const c = await server({ returnMs: 50 });
    const [one, two] = [c.forClient(), c.forClient()];
    const a = await editor(c, A);
    const b = await editor(c, B);
    expect([await from(one), await from(two)]).toEqual([A, A]);
    expect(one.takeNotice()).toContain("is open in Godot, too");
    expect(two.takeNotice()).toContain("is open in Godot, too");
    expect(one.takeNotice()).toBeNull();
    a.ws.close();
    await until(() => c.getProject() === B);
    await expect(from(one)).rejects.toThrow("is gone");
    await sleep(2100);
    expect(await from(one)).toBe(B);
    await expect(from(two)).rejects.toThrow("is gone");
    expect(b.got).toEqual(["create_script"]);
  }, 15_000);

  it("keeps to the project that wait_for_editor named, before any command", async () => {
    const c = await server({ returnMs: 60_000 });
    const a = await editor(c, A);
    const b = await editor(c, B);
    expect(await c.waitForEditor(1000)).toBe(true);
    expect(c.getProject()).toBe(A);
    a.ws.close();
    await until(() => !c.isConnected());
    await expect(from(c)).rejects.toThrow("has closed its connection");
    expect(b.got).toEqual([]);
  });

  it("names the new project when wait_for_editor finds another one, and then keeps to that", async () => {
    const c = await server({ returnMs: 100 });
    const a = await editor(c, A);
    const b = await editor(c, B);
    const call = await client(c);
    expect(JSON.parse((await call("wait_for_editor"))[0])).toMatchObject({ project: A });
    a.ws.close();
    await until(() => !c.isConnected());
    const answer = await call("wait_for_editor");
    const found = JSON.parse(answer[0]);
    expect(found).toMatchObject({ connected: true, project: B });
    expect(answer[1]).toContain(`The editor with "a" (${A}) is gone. The one that is connected now has "b" (${B})`);
    const back = await editor(c, A);
    await sleep(150);
    expect(await from(c)).toBe(B); // what it was told last
    expect(b.got).toEqual(["create_script"]);
    expect(back.got).toEqual([]);
  });

  it("remembers the project that only the note named", async () => {
    const c = await server({ returnMs: 60_000 });
    const a = await editor(c, A);
    const b = await editor(c, B);
    await sleep(50);
    expect(c.takeNotice()).toContain('connected to "a"');
    a.ws.close();
    await until(() => !c.isConnected());
    await expect(from(c)).rejects.toThrow("has closed its connection");
    expect(b.got).toEqual([]);
  });

  it("sends nothing to the new project in the call in which the change was found", async () => {
    const c = await server({ returnMs: 50 });
    const a = await editor(c, A);
    const b = await editor(c, B);
    await from(c);
    let end = c.beginCall(); // a tool that catches errors and goes on
    a.ws.close();
    await until(() => c.getProject() === B);
    await expect(from(c)).rejects.toThrow("is gone");
    await sleep(2100);
    await expect(from(c)).rejects.toThrow("is gone");
    expect(await c.waitForEditor(100)).toBe(true);
    await expect(from(c)).rejects.toThrow("is gone");
    expect(end(false)).toEqual([]); // given up by the client: it has not seen anything
    end = c.beginCall();
    await expect(from(c)).rejects.toThrow("is gone");
    expect(end(true).join()).toContain("is gone"); // whatever the script made of the error
    await expect(from(c)).rejects.toThrow("is gone"); // sent before that answer can have arrived
    await sleep(150);
    expect(await from(c)).toBe(B);
    expect(b.got).toEqual(["create_script"]);
  }, 15_000);

  it("holds back when the change was found after the call had ended", async () => {
    const c = await server({ returnMs: 50 });
    const a = await editor(c, A);
    await from(c);
    const end = c.beginCall();
    a.ws.close();
    await until(() => !c.isConnected());
    const left = c.waitForEditor(5000); // the script ran out of time, this goes on
    expect(end(true)).toEqual([]);
    const b = await editor(c, B);
    expect(await left).toBe(true);
    const next = c.beginCall();
    await expect(from(c)).rejects.toThrow("is gone");
    expect(next(true).join()).toContain("is gone");
    expect(b.got).toEqual([]);
    await sleep(150);
    expect(await from(c)).toBe(B);
  });

  it("says it again when the answer did not get through", async () => {
    for (const when of ["before", "after"]) {
      const c = await server({ returnMs: 50 });
      const a = await editor(c, A);
      const b = await editor(c, B);
      await from(c);
      const end = c.beginCall();
      a.ws.close();
      await until(() => c.getProject() === B);
      expect(await c.waitForEditor(100)).toBe(true);
      if (when === "before") c.answerLost();
      expect(end(true)).toHaveLength(when === "before" ? 0 : 1);
      if (when === "after") c.answerLost();
      const next = c.beginCall();
      await expect(from(c)).rejects.toThrow("is gone");
      expect(next(true).join()).toContain("is gone");
      expect(b.got).toEqual([]);
      await sleep(150);
      expect(await from(c)).toBe(B);
      c.answerLost(); // has nothing to do with it any more
      expect(await from(c)).toBe(B);
    }
  });

  it("says it again to an HTTP client whose connection broke", async () => {
    const c = await server({ returnMs: 50 });
    const a = await editor(c, A);
    const http = createServer(httpHandler(() => {
      const [mcp, mine] = [new McpServer({ name: "test", version: "0" }), c.forClient()];
      registerProjectTools(mcp, mine);
      registerConnectionTools(mcp, mine);
      checkParamNames(mcp, mine);
      return { server: mcp, lost: () => mine.answerLost() };
    }, () => true));
    await new Promise<void>((done) => http.listen(0, "127.0.0.1", done));
    try {
      const url = `http://127.0.0.1:${(http.address() as AddressInfo).port}/mcp`;
      let session = "";
      const post = (method: string, params: unknown, signal?: AbortSignal) => fetch(url, {
        method: "POST", signal,
        headers: { "content-type": "application/json", accept: "application/json, text/event-stream", ...(session ? { "mcp-session-id": session } : {}) },
        body: JSON.stringify({ jsonrpc: "2.0", id: 1, method, params }),
      });
      const info = async () => (await post("tools/call", { name: "get_project_info", arguments: {} })).text();
      const first = await post("initialize", { protocolVersion: "2025-03-26", capabilities: {}, clientInfo: { name: "t", version: "0" } });
      session = first.headers.get("mcp-session-id")!;
      await first.text();
      expect(await info()).toContain(A);
      a.ws.close();
      await until(() => !c.isConnected());
      const broken = new AbortController();
      const waiting = post("tools/call", { name: "wait_for_editor", arguments: {} }, broken.signal).then((r) => r.text());
      waiting.catch(() => {});
      await sleep(200);
      broken.abort();
      await expect(waiting).rejects.toThrow();
      const b = await editor(c, B);
      await until(() => c.getProject() === B);
      await sleep(400); // the wait has ended, for nobody
      expect(await info()).toContain("is gone");
      expect(b.got).toEqual([]);
      await sleep(2100);
      expect(await info()).not.toContain("is gone");
      expect(b.got).toEqual(["get_project_info"]);
    } finally {
      http.closeAllConnections();
      http.close();
    }
  }, 15_000);

  it("keeps the place of the first one also before any command", async () => {
    const c = await server({ returnMs: 60_000 });
    const a = await editor(c, A);
    const b = await editor(c, B);
    await until(() => c.isConnected());
    a.ws.close();
    await until(() => !c.isConnected());
    await sleep(50);
    expect(c.isConnected()).toBe(false);
    await editor(c, A);
    expect(await from(c)).toBe(A);
    expect(b.got).toEqual([]);
  });

  it("does not send a command that waited while another call heard of the change", async () => {
    const c = await server({ returnMs: 50, connectWaitMs: 5000 });
    const a = await editor(c, A);
    await from(c);
    a.ws.close();
    await until(() => !c.isConnected());
    const waits = [c.waitForEditor(5000), from(c)];
    waits[1].catch(() => {});
    const b = await editor(c, B);
    expect(await waits[0]).toBe(true);
    await expect(waits[1]).rejects.toThrow(/Nothing was sent to it/);
    expect(b.got).toEqual([]);
  });

  it("nor the first command, when the one that came first has gone", async () => {
    const c = await server({ returnMs: 300, connectWaitMs: 5000 });
    const a = await editor(c, A);
    const b = await editor(c, B);
    await until(() => c.isConnected());
    a.ws.close();
    await until(() => !c.isConnected());
    await expect(from(c)).rejects.toThrow(/meant for "a".*Nothing was sent to it/);
    expect(b.got).toEqual([]);
    expect(await from(c)).toBe(B);
  });

  it("does not hold back a client that goes on asking", async () => {
    const c = await server({ returnMs: 50 });
    const a = await editor(c, A);
    await from(c);
    await editor(c, B);
    a.ws.close();
    await until(() => c.getProject() === B);
    let sent = "";
    for (let i = 0; i < 12 && !sent; i++) {
      const end = c.beginCall();
      await c.waitForEditor(100);
      sent = await from(c).catch(() => "");
      end(true);
      await sleep(50);
    }
    expect(sent).toBe(B);
  });

  it("says it once in an answer that is the error itself", async () => {
    const c = await server({ returnMs: 50 });
    const a = await editor(c, A);
    await editor(c, B);
    const call = await client(c);
    await call();
    a.ws.close();
    await until(() => c.getProject() === B);
    const answer = await call();
    expect(answer).toHaveLength(1);
    expect(answer[0]).toContain("is gone");
  });

  it("counts a project as told when a note about a third one names it", async () => {
    const c = await server({ returnMs: 50 });
    const a = await editor(c, A);
    await from(c);
    await editor(c, B);
    a.ws.close();
    await until(() => c.getProject() === B);
    await editor(c, at("c"));
    await sleep(50);
    const lines = c.beginCall()(true); // both
    expect(lines[0]).toContain(`connected now has "b" (${B})`);
    expect(lines[1]).toContain(`"c" (${at("c")}) is open in Godot, too`);
    await editor(c, A);
    await sleep(150);
    expect(await from(c)).toBe(B);
  });

  it("keeps the place free also when the other editor connects anew", async () => {
    const c = await server({ returnMs: 60_000 });
    const a = await editor(c, A);
    const b = await editor(c, B);
    await from(c);
    a.ws.close();
    await until(() => !c.isConnected());
    b.ws.close();
    await until(b.closed);
    const again = await editor(c, B);
    await sleep(50);
    expect(c.isConnected()).toBe(false);
    expect(again.got).toEqual([]);
    // One that was not open before was opened by somebody: no need to wait, but to tell.
    await editor(c, at("new"));
    await until(() => c.isConnected());
    await expect(from(c)).rejects.toThrow('"new"');
  });

  it("fails only the calls of the editor that went away", async () => {
    const c = await server();
    const a = await editor(c, A);
    const b = await editor(c, B);
    const going = from(c);
    b.ws.close();
    await until(b.closed);
    expect(await going).toBe(A);
    a.ws.terminate();
    await until(() => !c.isConnected());
  });
});

describe("an editor that does not say its project", () => {
  it("is waited for while it is busy, and gets no command before", async () => {
    const c = await server();
    const slow = await editor(c, A, { mute: true });
    let id = "";
    slow.ws.on("message", (d) => (id ||= JSON.parse(String(d)).id));
        const call = c.sendCommand("create_script", {}, 3000).catch((e) => e.message);
    await sleep(300);
    expect(slow.got).toEqual([]);
    slow.ws.close();
    expect(await call).toContain("not connected");
  });

  it("is not used when its answer names none", async () => {
    for (const answer of [{}, null, { project_path: 5 }]) {
      const c = await server();
      const a = await editor(c, A, { answer });
      await sleep(50);
      await expect(from(c)).rejects.toThrow("Its answer has no project folder. Nothing was sent to it.");
      expect(a.got).toEqual([]);
    }
  });

  it("gets the token first when it wants one", async () => {
    process.env.GODOT_MCP_TOKEN = "secret";
    const c = await server();
    await editor(c, A, { token: "secret" });
    expect(await from(c)).toBe(A);
  });

  it("keeps its place as the first one while the token is checked", async () => {
    process.env.GODOT_MCP_TOKEN = "secret";
    const c = await server();
    const b = editor(c, A, { token: "secret" });
    const a = await editor(c, B);
    await b;
    expect(await from(c)).toBe(A);
    expect(a.got).toEqual([]);
  });

  it("is named with its reason when the token is missing or wrong", async () => {
    for (const token of [undefined, "wrong"]) {
      if (token) process.env.GODOT_MCP_TOKEN = token;
      const c = await server();
      const a = await editor(c, A, { token: "secret" });
      await sleep(50);
      await expect(from(c)).rejects.toThrow("This editor requires a connection token. Nothing was sent to it.");
      expect(a.got).toEqual([]);
    }
  });
});

describe("editorProject: which project an editor has open", () => {
  it.each([
    ['"C:\\Godot 4\\Godot_v4.8.exe" --path "D:/my games/ゲーム" --editor', "D:/my games/ゲーム"],
    ["C:\\Godot.exe --editor --path D:/games/a", "D:/games/a"],
    ["/opt/godot --path /home/me/my game --editor", "/home/me/my game"],
    ["/opt/godot -e --path /home/me/my game", "/home/me/my game"],
    ['"C:\\Godot.exe" "D:\\my games\\a\\project.godot"', "D:\\my games\\a"],
    ["C:\\Godot.exe D:\\games\\a\\project.godot", "D:\\games\\a"],
    ["C:\\Godot.exe --path D:/games/a --remote-debug tcp://127.0.0.1:6007 --editor-pid 5", null], // the game itself
    ["C:\\Godot.exe --project-manager", null],
    ["/Applications/Godot 4.app/Contents/MacOS/Godot /Users/me/My Game/project.godot", "/Users/me/My Game"],
    ["/opt/godot --editor --path /games/demo -- custom", "/games/demo"],
    ["/opt/godot --path /games/My Game - Copy --editor", "/games/My Game - Copy"],
    ['"C:\\Godot.exe" "D:/games/My Game -Copy/project.godot"', "D:/games/My Game -Copy"],
    ["vim /home/me/godot/game/project.godot", null],
    ["/usr/bin/node /opt/godot-mcp-pro/server/build/index.js --editor --path /home/me/a", null],
    ["/Applications/Godot 4.app/Contents/MacOS/Godot /Users/me/a/project.godot", "/Users/me/a"],
    ["", null],
  ])("%s", (line, dir) => expect(editorProject(line)).toBe(dir));
});
