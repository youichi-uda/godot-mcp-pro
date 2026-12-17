import { describe, it, expect, afterEach } from "vitest";
import { WebSocket, WebSocketServer } from "ws";
import { GodotConnection } from "../src/godot-connection.js";

delete process.env.GODOT_MCP_PROJECT; // the shell may have one

// Use a port range well outside the production 6505-6509 to avoid colliding
// with any real MCP server running on the developer's machine while these
// tests execute.
const TEST_BASE = 16505;
const TEST_MAX = 16509;
const TEST_RANGE_SIZE = TEST_MAX - TEST_BASE + 1;

const opened: GodotConnection[] = [];

afterEach(() => {
  for (const conn of opened) conn.disconnect();
  opened.length = 0;
});

function spawn(): GodotConnection {
  const c = new GodotConnection(TEST_BASE, false, {
    basePort: TEST_BASE,
    maxPort: TEST_MAX,
  });
  opened.push(c);
  return c;
}

describe("GodotConnection.connect — port allocation", () => {
  it("first connection binds to the base port", async () => {
    const c = spawn();
    await c.connect();
    expect(c.getPort()).toBe(TEST_BASE);
  });

  it("second sequential connection falls through to the next free port", async () => {
    const c1 = spawn();
    await c1.connect();
    const c2 = spawn();
    await c2.connect();
    expect(c2.getPort()).toBe(TEST_BASE + 1);
    expect(c1.getPort()).not.toBe(c2.getPort());
  });

  it("simultaneous parallel connects all land on different ports (race regression)", async () => {
    // This is the exact scenario reported by CrusherEAGLE on Discord 2026-05-13:
    // two Claude Code sessions starting at the same time both saw 6505 as free,
    // both tried to bind, the loser threw EADDRINUSE and gave up without retry.
    const conns = Array.from({ length: TEST_RANGE_SIZE }, () => spawn());
    await Promise.all(conns.map((c) => c.connect()));
    const ports = conns.map((c) => c.getPort()).sort();
    expect(ports).toEqual(
      Array.from({ length: TEST_RANGE_SIZE }, (_, i) => TEST_BASE + i)
    );
    expect(new Set(ports).size).toBe(TEST_RANGE_SIZE);
  });

  it("rejects when the entire port range is exhausted", async () => {
    const conns = Array.from({ length: TEST_RANGE_SIZE }, () => spawn());
    await Promise.all(conns.map((c) => c.connect()));

    const overflow = spawn();
    await expect(overflow.connect()).rejects.toThrow(
      /Failed to bind WebSocket server/
    );
  });

  it("fixedPort=true does not auto-scan and fails fast on collision", async () => {
    const c1 = spawn();
    await c1.connect();
    const port = c1.getPort();

    const c2 = new GodotConnection(port, true, {
      basePort: TEST_BASE,
      maxPort: TEST_MAX,
    });
    opened.push(c2);
    await expect(c2.connect()).rejects.toThrow(/Failed to bind/);
  });
});

describe("GodotConnection.sendCommand — recovery from a failed bind", () => {
  it("blames the port range, not the editor, when no port could be bound", async () => {
    const holders = Array.from({ length: TEST_RANGE_SIZE }, () => spawn());
    await Promise.all(holders.map((c) => c.connect()));

    const starved = spawn();
    await starved.connect().catch(() => {});

    await expect(starved.sendCommand("get_project_info")).rejects.toThrow(
      /could not bind a port/
    );
  });

  it("blames the editor once a port is bound but nothing has connected", async () => {
    const c = spawn();
    await c.connect();

    await expect(c.sendCommand("get_project_info")).rejects.toThrow(
      /Godot editor is not connected on port/
    );
  });

  it("re-binds on a later call instead of staying dead for the session", async () => {
    const holders = Array.from({ length: TEST_RANGE_SIZE }, () => spawn());
    await Promise.all(holders.map((c) => c.connect()));

    const starved = spawn();
    await starved.connect().catch(() => {});
    await expect(starved.sendCommand("get_project_info")).rejects.toThrow(
      /could not bind a port/
    );

    // A stale server exits, freeing its slot.
    const freed = holders[2].getPort();
    holders[2].disconnect();
    await new Promise((r) => setTimeout(r, 200));

    // The next call self-heals: it binds, and the error changes to the
    // accurate one rather than repeating the port-range complaint.
    await expect(starved.sendCommand("get_project_info")).rejects.toThrow(
      /Godot editor is not connected on port/
    );
    expect(starved.getPort()).toBe(freed);
  }, 20000);

  it("concurrent connect() calls share one bind attempt", async () => {
    const c = spawn();
    await Promise.all([c.connect(), c.connect(), c.connect()]);
    expect(c.getPort()).toBe(TEST_BASE);
  });
});

describe("GodotConnection.disconnect — shutdown is final", () => {
  it("a later sendCommand does not resurrect the server", async () => {
    const c = spawn();
    await c.connect();
    const port = c.getPort();
    c.disconnect();

    await expect(c.sendCommand("get_project_info")).rejects.toThrow();

    // If the disconnected instance had re-bound, this bind would fail.
    const probe = new WebSocketServer({ port, host: "127.0.0.1" });
    await new Promise<void>((resolve, reject) => {
      probe.once("listening", () => resolve());
      probe.once("error", reject);
    });
    await new Promise<void>((resolve) => probe.close(() => resolve()));
  });

  it("a bind still in flight when disconnect lands does not install itself", async () => {
    const c = spawn();
    const connecting = c.connect();
    c.disconnect();
    await connecting.catch(() => {});

    const probe = new WebSocketServer({ port: TEST_BASE, host: "127.0.0.1" });
    await new Promise<void>((resolve, reject) => {
      probe.once("listening", () => resolve());
      probe.once("error", reject);
    });
    await new Promise<void>((resolve) => probe.close(() => resolve()));
  });
});

/** A stand-in for the editor plugin: dials the server and answers every request. */
function fakeEditor(port: number): Promise<WebSocket> {
  return new Promise((resolve, reject) => {
    const ws = new WebSocket(`ws://127.0.0.1:${port}`);
    ws.on("message", (data) => {
      const msg = JSON.parse(data.toString());
      if (msg.id && msg.method !== "ping") {
        ws.send(JSON.stringify({ jsonrpc: "2.0", id: msg.id, result: msg.method === "identify" ? { project_path: "C:/game/" } : { ok: true, method: msg.method } }));
      }
    });
    ws.once("open", () => resolve(ws));
    ws.once("error", reject);
  });
}

describe("GodotConnection — waiting for the editor to dial in", () => {
  const editors: WebSocket[] = [];
  afterEach(() => {
    for (const ws of editors) ws.close();
    editors.length = 0;
  });

  it("with connectWaitMs, a command sent before the editor connects waits and succeeds", async () => {
    const c = new GodotConnection(TEST_BASE, false, {
      basePort: TEST_BASE,
      maxPort: TEST_MAX,
      connectWaitMs: 3000,
    });
    opened.push(c);
    await c.connect();
    setTimeout(() => {
      fakeEditor(c.getPort()).then((ws) => editors.push(ws));
    }, 400);
    await expect(c.sendCommand("get_project_info")).resolves.toEqual({
      ok: true,
      method: "get_project_info",
    });
  });

  it("with connectWaitMs, still fails with the editor message when nobody dials in", async () => {
    const c = new GodotConnection(TEST_BASE, false, {
      basePort: TEST_BASE,
      maxPort: TEST_MAX,
      connectWaitMs: 300,
    });
    opened.push(c);
    await c.connect();
    const started = Date.now();
    await expect(c.sendCommand("get_project_info")).rejects.toThrow(
      /Godot editor is not connected on port/
    );
    expect(Date.now() - started).toBeGreaterThanOrEqual(250);
  });

  it("waitForEditor resolves true once the editor connects", async () => {
    const c = spawn();
    await c.connect();
    setTimeout(() => {
      fakeEditor(c.getPort()).then((ws) => editors.push(ws));
    }, 300);
    await expect(c.waitForEditor(5000)).resolves.toBe(true);
    expect(c.isConnected()).toBe(true);
  });

  it("waitForEditor binds the port itself when connect() was never called", async () => {
    const c = spawn();
    const waiting = c.waitForEditor(5000);
    // Give the bind a moment, then dial the port it announced.
    await new Promise((r) => setTimeout(r, 300));
    editors.push(await fakeEditor(c.getPort()));
    await expect(waiting).resolves.toBe(true);
  });

  it("waitForEditor resolves false after the timeout when nobody connects", async () => {
    const c = spawn();
    await c.connect();
    const started = Date.now();
    await expect(c.waitForEditor(400)).resolves.toBe(false);
    expect(Date.now() - started).toBeGreaterThanOrEqual(350);
  });

  it("waitForEditor returns promptly after disconnect()", async () => {
    const c = spawn();
    await c.connect();
    const waiting = c.waitForEditor(10000);
    setTimeout(() => c.disconnect(), 200);
    const started = Date.now();
    await expect(waiting).resolves.toBe(false);
    expect(Date.now() - started).toBeLessThan(3000);
  });
});
