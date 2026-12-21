import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "fs";
import { createServer, type AddressInfo } from "net";
import { tmpdir } from "os";
import { join } from "path";
import { WebSocket } from "ws";
import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { VERSION } from "../src/edition.js";
import { GodotConnection } from "../src/godot-connection.js";
import { exclusiveServer, pluginProblems, registerCheckConnection, whyNoAnswer, whyNotConnected, whySilent } from "../src/tools/check-connection.js";
import { editorWithoutFolder, readProject } from "../src/setup/project.js";
import { GodotCommandError } from "../src/utils/errors.js";

// check_connection against a stand-in for the editor. With real editors:
// the connection part of the live tests.
vi.setConfig({ testTimeout: 40_000 });

let root: string;
let godot: GodotConnection | undefined;
let client: GodotConnection; // what the server gives to its tools
const editors: WebSocket[] = [];
const timers: NodeJS.Timeout[] = [];

function project(name: string, { version = VERSION, enabled = true, settings = "" } = {}): string {
  const dir = join(root, name);
  mkdirSync(join(dir, "addons", "godot_mcp"), { recursive: true });
  writeFileSync(join(dir, "addons", "godot_mcp", "plugin.cfg"), `[plugin]\nversion="${version}"\n`);
  writeFileSync(
    join(dir, "project.godot"),
    `config_version=5\n\n[application]\n\nconfig/name="${name}"\n\n${enabled ? '[editor_plugins]\n\nenabled=PackedStringArray("res://addons/godot_mcp/plugin.cfg")\n\n' : ""}${settings}`
  );
  return dir;
}

type Answer = { result: object } | { error: { code: number; message: string } } | null;
const open = (dir: string): Answer => ({ result: { project_name: dir.split(/[\\/]/).pop(), project_path: `${dir}/`, godot_version: { string: "4.8" } } });

/** What an editor says: which project it has (null: nothing), then the answers to get_project_info. */
interface Stand { dir: string; identify?: Answer; info?: Answer | "goes away"; delay?: number }

/** An editor that dials in after `delay` ms. */
function dial({ dir, identify = open(dir), info = open(dir), delay = 0 }: Stand): void {
  dialLive({ dir, identify, info, delay });
}

/** The same, but its answers are looked up when it is asked. */
function dialLive(stand: Stand): void {
  timers.push(setTimeout(() => {
    const ws = new WebSocket(`ws://127.0.0.1:${godot!.getPort()}`);
    editors.push(ws);
    ws.on("error", () => {});
    ws.on("message", (data) => {
      const m = JSON.parse(data.toString());
      const a = m.method === "identify" ? stand.identify : m.method === "get_project_info" ? (stand.info ?? open(stand.dir)) : null;
      if (a === "goes away") ws.close();
      else if (a) ws.send(JSON.stringify({ jsonrpc: "2.0", id: m.id, ...a }));
    });
  }, stand.delay ?? 0));
}

async function listen(wanted: string | undefined, connectWaitMs = 0) {
  if (wanted) vi.stubEnv("GODOT_MCP_PROJECT", wanted);
  godot = new GodotConnection(16545, false, { basePort: 16545, maxPort: 16549, connectWaitMs, log: () => {} });
  client = godot.forClient();
  await godot.connect();
}

async function ask(wait = 8) {
  let handler: (p: object) => Promise<{ content: { text: string }[] }>;
  const server = { tool: (...a: unknown[]) => (handler = a[3] as typeof handler) } as unknown as McpServer;
  registerCheckConnection(server, client);
  return JSON.parse((await handler!({ wait_sec: wait })).content[0].text);
}

async function check(wanted: string | undefined, stands: Stand[], { wait = 8, connectWaitMs = 0 } = {}) {
  await listen(wanted, connectWaitMs);
  stands.forEach(dial);
  return ask(wait);
}

beforeEach(() => {
  root = mkdtempSync(join(tmpdir(), "gmp-check-"));
});
afterEach(() => {
  timers.splice(0).forEach(clearTimeout);
  editors.splice(0).forEach((e) => e.terminate());
  godot?.disconnect();
  vi.unstubAllEnvs();
  rmSync(root, { recursive: true, force: true });
});

describe("check_connection with an editor", () => {
  it("is content with the right project, also when another one is open", async () => {
    const [a, b] = [project("A"), project("B")];
    expect(await check(a, [{ dir: a }])).toMatchObject({ ok: true, connected: true, project: { name: "A", godot: "4.8" } });
    dial({ dir: b });
    await vi.waitFor(() => expect(godot!["others"]()).toHaveLength(1), 3000);
    expect(await ask()).toMatchObject({ ok: true, project: { name: "A" }, other_open_projects: [{ name: "B" }] });
  });

  it("says that the project of GODOT_MCP_PROJECT is not the one that is open", async () => {
    const [a, b] = [project("A"), project("B")];
    const r = await check(a, [{ dir: b }], { wait: 1 });
    expect(r).toMatchObject({ ok: false, connected: false, other_open_projects: [{ name: "B" }] });
    expect(r.problems[0].what).toMatch(/is not connected.*"B".*nothing is sent there/);
  });

  it("goes by the folder that the client was started in, and says how to choose", async () => {
    const [a, b] = [project("A"), project("B")];
    const cwd = vi.spyOn(process, "cwd").mockReturnValue(a);
    try {
      let r = await check(undefined, [{ dir: b }]);
      expect(r).toMatchObject({ ok: false, connected: true, project: { name: "B" } });
      expect(r.problems[0].what).toContain("another project");
      dial({ dir: a });
      await vi.waitFor(() => expect(godot!["others"]()).toHaveLength(1), 3000);
      r = await ask();
      expect(r.problems[0].fix).toContain("GODOT_MCP_PROJECT=");
      cwd.mockReturnValue(tmpdir());
      r = await ask();
      expect(r.problems[0].what).toContain("Several Godot projects are open");
    } finally {
      cwd.mockRestore();
    }
  });

  it("does not wait as long as GODOT_MCP_CONNECT_WAIT_MS", async () => {
    const started = Date.now();
    expect(await check(project("A"), [], { wait: 0, connectWaitMs: 60_000 })).toMatchObject({ connected: false });
    expect(Date.now() - started).toBeLessThan(25_000);
  }, 30_000);

  it("does not call a connection good that is gone at the end", async () => {
    const a = project("A");
    const r = await check(a, [{ dir: a, info: "goes away" }]);
    expect(r).toMatchObject({ ok: false, connected: false });
    expect(r.problems[0].what).toContain("went away");
  });

  it("does not mind that get_project_info is switched off", async () => {
    const a = project("A");
    const info = { error: { code: -32603, message: "Tool 'get_project_info' is disabled in MCP Server settings" } };
    expect(await check(a, [{ dir: a, info }])).toMatchObject({ ok: true, project: { name: "A" } });
  });

  it("knows an editor that hangs from one that is not there", async () => {
    const a = project("A");
    const r = await check(a, [{ dir: a, identify: null }], { wait: 1 });
    expect(r).toMatchObject({ ok: false, connected: false });
    expect(r.problems[0].what).toContain("does not answer yet");
  });

  it("remembers why an editor refused that has hung up since, also without a wait", async () => {
    const a = project("A");
    const error = { code: -32001, message: "This editor requires a connection token." };
    await listen(a);
    dial({ dir: a, identify: { error } });
    setTimeout(() => editors[0].close(), 600);
    expect((await ask(2)).problems[0].what).toContain("token");
    dial({ dir: a, identify: { error } });
    await vi.waitFor(() => expect(godot!.editorProblem()).toBeTruthy(), 3000);
    expect((await ask(0)).problems[0].what).toContain("token");
  });

  it("says that the first project has gone, and sends nothing to the other one", async () => {
    const [a, b] = [project("A"), project("B")];
    vi.spyOn(process, "cwd").mockReturnValue(b);
    try {
      expect(await check(undefined, [{ dir: a }])).toMatchObject({ connected: true });
      dial({ dir: b });
      await vi.waitFor(() => expect(godot!["others"]()).toHaveLength(1), 3000);
      editors[0].close();
      await vi.waitFor(() => expect(godot!.isConnected()).toBe(false), 3000);
      const r = await ask(0);
      expect(r).toMatchObject({ ok: false, connected: false });
      expect(r.problems[0].what).toContain("has closed its connection");
    } finally {
      vi.restoreAllMocks();
    }
  });

  it("connects for all, not only for this check", async () => {
    // Its port is taken at first, and free when check_connection tries again.
    const a = project("A");
    const taken = createServer();
    const port = await new Promise<number>((done) => taken.listen(0, "127.0.0.1", () => done((taken.address() as AddressInfo).port)));
    vi.stubEnv("GODOT_MCP_PROJECT", a);
    godot = new GodotConnection(port, true, { log: () => {} });
    client = godot.forClient();
    await godot.connect().catch(() => {});
    await new Promise((done) => taken.close(done));
    await ask(1);
    dial({ dir: a });
    expect(await ask()).toMatchObject({ ok: true, project: { name: "A", godot: "4.8" } });
    expect(godot.isConnected()).toBe(true);
    await expect(godot.forClient().sendCommand("get_project_info")).resolves.toMatchObject({ project_name: "A" });
  });

  it("uses an editor that refused first and says its project when asked again", async () => {
    const a = project("A");
    await listen(a);
    const stand: Stand = { dir: a, identify: { error: { code: -32001, message: "This editor requires a connection token." } } };
    const answers = [stand.identify!, open(a)];
    Object.defineProperty(stand, "identify", { get: () => answers[0] });
    dialLive(stand);
    await vi.waitFor(() => expect(godot!.editorProblem()).toBeTruthy(), 3000);
    answers.shift();
    expect(await ask(3)).toMatchObject({ ok: true, project: { name: "A", godot: "4.8" } });
    expect(godot!.isConnected()).toBe(true);
  });

  it("tells a refusal of a project nobody knows apart from the project that is not open", async () => {
    const [a, b, c] = [project("A"), project("B"), project("C")];
    const r = await check(a, [{ dir: b }, { dir: c, identify: { error: { code: -32001, message: "This editor requires a connection token." } } }], { wait: 2 });
    expect(r.problems[0].what).toMatch(/is not connected.*"B"/);
    expect(r.problems[1].what).toContain("token");
  });

  it("does not say that an editor has gone while the first one is still being asked", async () => {
    const [a, b] = [project("A"), project("B")];
    await listen(undefined);
    dial({ dir: a, identify: null });
    await vi.waitFor(() => expect(godot!["undecided"]()).toHaveLength(1), 3000);
    dial({ dir: b });
    await vi.waitFor(() => expect(godot!["others"]()).toHaveLength(1), 3000);
    const r = await ask(0);
    expect(r).toMatchObject({ ok: false, connected: false, other_open_projects: [{ name: "B" }] });
    expect(JSON.stringify(r.problems)).not.toContain("closed");
    expect(r.problems[0].what).toContain("does not answer yet");
  });

  it("waits no longer than asked when another client waits longer", async () => {
    await listen(project("A"), 60_000);
    void godot!.sendCommand("get_project_info").catch(() => {});
    const started = Date.now();
    expect((await ask(1)).connected).toBe(false);
    expect(Date.now() - started).toBeLessThan(25_000);
  });

  it("says when project.godot cannot be read", async () => {
    const dir = join(root, "odd");
    mkdirSync(join(dir, "project.godot"), { recursive: true });
    expect((await check(dir, [], { wait: 0 })).problems[0].what).toContain("cannot be read");
  });

  it.each([
    [{ code: -32001, message: "This editor requires a connection token." }, /token/, /GODOT_MCP_TOKEN_FILE/],
    [{ code: -32603, message: "Tool 'get_project_info' is disabled in MCP Server settings" }, /switched off/, /switch get_project_info on/],
    [{ code: -32000, message: "x" }, /does not say which project/, /same version/],
  ])("tells a refusal from silence (%o)", async (error, what, fix) => {
    const a = project("A");
    const r = await check(a, [{ dir: a, identify: { error } }], { wait: 1 });
    expect(r).toMatchObject({ ok: false, connected: false });
    expect(r.problems).toHaveLength(1);
    expect(r.problems[0].what).toMatch(what);
    expect(r.problems[0].fix).toMatch(fix);
  });

  it("names an older plugin", async () => {
    const a = project("A", { version: "1.2.10" });
    const r = await check(a, [{ dir: a }]);
    expect(r.ok).toBe(false);
    expect(r.problems[0].what).toContain("v1.2.10) is older");
    expect(r.problems[0].fix).toContain("repair");
  });
});

describe("the reasons", () => {
  const why = (dir: string, port = 6505, running: "yes" | "no" | "unknown" = "yes", exclusive: number | null = null, env = {}) =>
    whyNotConnected(readProject(dir), port, running, exclusive, env)[0];

  it("finds the plugin missing, disabled, newer", () => {
    const missing = project("A");
    rmSync(join(missing, "addons"), { recursive: true });
    expect(why(missing).what).toContain("not in this project");
    expect(why(project("B", { enabled: false })).what).toContain("not enabled");
    expect(pluginProblems(readProject(project("C", { version: "99.0.0" })))[0].what).toContain("older than the plugin");
  });

  it("says when the project is not open, the token is missing or another session has the editor", () => {
    expect(why(project("A"), 6505, "no").what).toContain("not open in Godot");
    const token = project("B", { settings: "[godot_mcp_pro]\n\nrequire_connection_token=true\n" });
    expect(why(token).what).toContain("token");
    expect(why(token, 6505, "yes", null, { GODOT_MCP_TOKEN: "x" }).what).not.toContain("token");
    expect(why(project("C"), 6505, "yes", 6507).what).toContain("port 6507");
  });

  it("goes by the ports that the plugin dials", () => {
    const some = project("A", { settings: '[godot_mcp_pro]\n\nallowed_ports="8001, 6507"\n' });
    expect(why(some).fix).toContain("GODOT_MCP_PORT=8001");
    for (const port of [6507, 8001]) expect(why(some, port).what).toContain("did not connect");
    expect(why(some, 7000)).toMatchObject({ what: expect.stringContaining("only lets its plugin connect to port 8001, 6507"), fix: expect.stringContaining("GODOT_MCP_PORT=8001") });
    const none = project("B");
    expect(why(none, 7000).fix).toMatch(/Remove GODOT_MCP_PORT.*7000 into the project setting/);
    // Something that is no port: the plugin connects to nothing, whatever this server has.
    const auto = project("D", { settings: '[godot_mcp_pro]\n\nallowed_ports="auto"\n' });
    for (const port of [6505, 7000]) {
      const all = whyNotConnected(readProject(auto), port, "yes", 6507, {});
      expect(all).toHaveLength(1);
      expect(all[0].what).toContain("no usable port (auto)");
    }
    // Not a port that another session has.
    const two = readProject(project("C", { settings: '[godot_mcp_pro]\n\nallowed_ports="6505,6507"\n' }));
    const fix = (taken: number[], port = 6506) => whyNotConnected(two, port, "yes", null, {}, taken)[0].fix;
    expect(fix([])).toContain("GODOT_MCP_PORT=6505");
    expect(fix([6505])).toContain("GODOT_MCP_PORT=6507");
    expect(fix([6505], 7000)).toContain("GODOT_MCP_PORT=6507");
    expect(fix([6505, 6507])).toContain("Port 6505, 6507 is in use");
    // Also when there is something else to do first, or no project is known.
    expect(whyNotConnected(readProject(none), 7000, "no", null, {}).map((p) => p.what).join()).toMatch(/not open.*port 7000/);
    expect(whyNotConnected(null, 7000, "unknown", null, {}).map((p) => p.what).join()).toMatch(/not known.*port 7000/);
  });

  it("knows which session has the editor for itself, as the plugin does", () => {
    const entry = (port: number, more = {}) => writeFileSync(join(root, String(port)), JSON.stringify({ port, pid: process.pid, exclusive: true, ...more }));
    const a = project("A");
    expect(exclusiveServer(6505, a, [root])).toBe(null);
    entry(6508);
    entry(6507, { project: join(root, "other") });
    entry(6504);
    entry(6506, { exclusive: undefined });
    expect(exclusiveServer(6505, a, [root])).toBe(6508);
    entry(6505);
    expect(exclusiveServer(6505, a, [root])).toBe(null);
    expect(exclusiveServer(6508, a, [root])).toBe(6505);
    // With allowed_ports the plugin does not look at such claims.
    const some = project("B", { settings: '[godot_mcp_pro]\n\nallowed_ports="6507"\n' });
    expect(whyNotConnected(readProject(some), 6506, "yes", 6505, {})).toHaveLength(1);
    expect(why(some, 6506, "yes", 6505).fix).toContain("GODOT_MCP_PORT=6507");
  });

  it("knows an editor that does not say which project it has open", () => {
    for (const l of ["godot --editor", "/usr/bin/godot4 -e", "godot --path . --editor", "godot --editor --verbose", "godot --editor project.godot", "/usr/bin/godot -e sub/project.godot"]) expect(editorWithoutFolder(l), l).toBe(true);
    for (const l of ["godot", "godot --path /home/a/game --editor", "godot --headless --script x.gd", "godot -e /home/a/game/project.godot", 'godot -e "C:/Games/My Game - Copy/project.godot"', 'godot --path "C:/my game" -e']) expect(editorWithoutFolder(l), l).toBe(false);
  });

  it("has a way out for every refusal", () => {
    for (const e of [new GodotCommandError(-32000, "x"), new Error("y")]) expect(whyNoAnswer(e).fix.length).toBeGreaterThan(20);
    expect(whySilent("z").fix.length).toBeGreaterThan(20);
  });
});
