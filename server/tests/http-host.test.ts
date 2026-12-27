import { afterEach, describe, expect, it } from "vitest";
import { ChildProcess, spawn } from "child_process";
import { connect } from "net";
import { networkInterfaces } from "os";
import { join } from "path";
import { freePort } from "./free-port.js";
import { httpHostFrom, inUrl, isLocalUrl, isLoopback } from "../src/utils/http-host.js";

// The shipped server itself: which addresses it answers on.
const INDEX = join(__dirname, "..", "build", "index.js");
const lan = Object.values(networkInterfaces())
  .flat()
  .find((a) => a && a.family === "IPv4" && !a.internal)?.address;
const running: ChildProcess[] = [];

afterEach(async () => {
  for (const p of running.splice(0)) {
    if (p.exitCode !== null) continue;
    const gone = new Promise((r) => p.once("exit", r));
    p.kill();
    await gone;
  }
});

/** Starts it on a port no Godot editor looks at; resolves once `until` was printed. */
async function start(args: string[], until: RegExp) {
  const godot = await freePort();
  const p = spawn(process.execPath, [INDEX, ...args], {
    env: { ...process.env, GODOT_MCP_PORT: String(godot) },
    stdio: ["pipe", "ignore", "pipe"],
  });
  running.push(p);
  let log = "";
  const code = await new Promise<number | null>((done) => {
    p.stderr!.on("data", (d) => {
      log += d;
      if (until.test(log)) setTimeout(() => done(null), 100);
    });
    p.once("exit", done);
  });
  return { log: () => log, code };
}

const portOf = (log: string) => Number(/HTTP transport on http:\/\/[^/]*:(\d+)\/mcp/.exec(log)![1]);

const reaches = (host: string, port: number) =>
  new Promise<boolean>((done) => {
    const s = connect({ host, port, timeout: 3000 });
    const end = (ok: boolean) => {
      s.destroy();
      done(ok);
    };
    s.once("connect", () => end(true));
    s.once("error", () => end(false));
    s.once("timeout", () => end(false));
  });

async function initialize(host: string, port: number): Promise<string> {
  const res = await fetch(`http://${host}:${port}/mcp`, {
    method: "POST",
    headers: { "content-type": "application/json", accept: "application/json, text/event-stream" },
    body: JSON.stringify({
      jsonrpc: "2.0",
      id: 1,
      method: "initialize",
      params: { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "t", version: "1" } },
    }),
  });
  return res.text();
}

describe("--http", () => {
  it("answers on 127.0.0.1 and on no other address", async () => {
    const s = await start(["--http", "--http-port", "0"], /HTTP transport on/);
    const port = portOf(s.log());
    expect(s.log()).toContain(`http://127.0.0.1:${port}/mcp`);
    expect(s.log()).not.toContain("WARNING");
    expect(await initialize("127.0.0.1", port)).toContain('"name":"godot-mcp-pro-free"');
    if (lan) expect(await reaches(lan, port)).toBe(false);
    expect(await reaches("::1", port)).toBe(false);
  }, 30_000);

  it("takes a client that comes back, and several at a time", async () => {
    const s = await start(["--http", "--http-port", "0"], /HTTP transport on/);
    const url = `http://127.0.0.1:${portOf(s.log())}/mcp`;
    const post = (body: object, headers = {}) =>
      fetch(url, { method: "POST", body: JSON.stringify({ jsonrpc: "2.0", ...body }), headers: { "content-type": "application/json", accept: "application/json, text/event-stream", ...headers } });
    const hello = { id: 1, method: "initialize", params: { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "t", version: "1" } } };
    const ids: string[] = [];
    for (let i = 0; i < 3; i++) {
      const r = await post(hello);
      expect(r.status).toBe(200);
      await r.text();
      ids.push(r.headers.get("mcp-session-id")!);
    }
    expect(new Set(ids).size).toBe(3);
    const list = (id: string) => post({ id: 2, method: "tools/list", params: {} }, { "mcp-session-id": id });
    for (const id of ids) expect(await (await list(id)).text()).toContain("get_edition_info");
    expect((await fetch(url, { method: "DELETE", headers: { "mcp-session-id": ids[0] } })).status).toBe(200);
    expect((await list(ids[0])).status).toBe(404);
    expect((await list(ids[1])).status).toBe(200);
    // One that still listens is kept, however long ago its last question was.
    const listening = await (async () => {
      const r = await post(hello);
      await r.text();
      const id = r.headers.get("mcp-session-id")!;
      const stop = new AbortController();
      const stream = await fetch(url, { headers: { accept: "text/event-stream", "mcp-session-id": id }, signal: stop.signal });
      expect(stream.status).toBe(200);
      return { id, stop, stream }; // kept: a response that nobody holds is closed when Node.js frees memory
    })();
    // Forgets the one not used for longest, not the one in use.
    for (let i = 0; i < 48; i++) await (await post(hello)).text();
    expect((await list(ids[2])).status).toBe(404);
    for (let i = 0; i < 60; i++) await (await post(hello)).text();
    expect((await list(ids[1])).status).toBe(404);
    expect((await list(listening.id)).status).toBe(200);
    expect(listening.stream.bodyUsed).toBe(false);
    listening.stop.abort();
  }, 60_000);

  it("refuses web pages", async () => {
    const s = await start(["--http", "--http-port", "0"], /HTTP transport on/);
    const url = `http://127.0.0.1:${portOf(s.log())}/mcp`;
    const status = async (headers: object) => {
      const { request } = await import("http");
      return new Promise((done) => request(url, { method: "POST", headers: { "content-type": "application/json", ...headers } }, (r) => done(r.resume().statusCode)).end("{}"));
    };
    expect(await status({ origin: "https://example.com" })).toBe(403);
    expect(await status({ host: "example.com" })).toBe(403);
    expect(await status({ origin: "http://localhost:3000" })).not.toBe(403);
  }, 30_000);

  it.skipIf(!lan)("answers on the address of --http-host, says so and warns", async () => {
    const s = await start(["--http", "--http-port", "0", "--http-host", lan!], /WARNING[^\n]*\n/);
    const port = portOf(s.log());
    expect(s.log()).toContain(`http://${lan}:${port}/mcp`);
    expect(s.log()).toMatch(/no authentication.*control the open Godot editor.*any GDScript/);
    expect(await initialize(lan!, port)).toContain('"name":"godot-mcp-pro-free"');
    expect(await reaches("127.0.0.1", port)).toBe(false);
  }, 30_000);

  it("stops with a clear message when the address is missing or not of this computer", async () => {
    for (const args of [["--http-host"], ["--http-host", "--http"], ["--http-host="]]) {
      const s = await start(["--http", ...args], /$^/);
      expect(s.code).toBe(1);
      expect(s.log()).toContain("--http-host needs an address");
    }
    const other = await start(["--http", "--http-port", "0", "--http-host", "192.0.2.1"], /$^/);
    expect(other.code).toBe(1);
    expect(other.log()).toContain("Cannot listen on 192.0.2.1");
  }, 60_000);

  it("changes nothing without --http", async () => {
    for (const args of [[], ["--http-host", "0.0.0.0"], ["--http-host"]]) {
      const s = await start(args, /started/);
      expect(s.log()).toContain("stdio transport");
      expect(s.log()).not.toMatch(/HTTP|WARNING/);
    }
  }, 60_000);
});

describe("the address", () => {
  it("is 127.0.0.1 unless given", () => {
    expect(httpHostFrom(["--http"])).toBe("127.0.0.1");
    expect(httpHostFrom(["--http-host", "0.0.0.0"])).toBe("0.0.0.0");
    expect(httpHostFrom(["--http-host=[::1]"])).toBe("::1");
    // Node would listen on every interface for an empty one.
    for (const a of ["", " ", "[]", "[ ]"]) expect(() => httpHostFrom(["--http-host", a])).toThrow("needs an address");
  });

  it("is told apart from one that others can reach", () => {
    for (const a of ["127.0.0.1", "127.0.0.2", "::1", "::ffff:127.0.0.1"]) expect(isLoopback(a)).toBe(true);
    for (const a of ["0.0.0.0", "::", "192.168.1.20", "::ffff:10.0.0.1", "127.example.com"]) expect(isLoopback(a)).toBe(false);
    for (const u of ["http://localhost:8001", "http://127.0.0.1", "http://[::1]:8001", "http://[::ffff:127.0.0.1]:8001", "https://LOCALHOST"]) expect(isLocalUrl(u), u).toBe(true);
    for (const u of ["http://example.com", "http://127.0.0.1.example.com", "http://192.168.1.20:8001", "null", "http://undefined", "http://localhost.example.com"]) expect(isLocalUrl(u), u).toBe(false);
    expect(inUrl("::1")).toBe("[::1]");
  });
});
