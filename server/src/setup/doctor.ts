import { execSync, spawn } from "child_process";
import { existsSync, readdirSync, readFileSync } from "fs";
import { createServer } from "net";
import { dirname, join, resolve } from "path";
import { GodotConnection } from "../godot-connection.js";
import { defaultRegistryDirs, normalizeProjectDir, sameProject } from "../utils/port-registry.js";
import {
  ClientTarget,
  clientTargets,
  isFullVersion,
  startFolder,
  readConfig,
  resolveScript,
  ServerEntry,
  shortPath,
} from "./clients.js";
import { commandProblem, nodeInPackage, usable, why } from "./node.js";
import { godotRunningOn, otherOpenProjects, parseAllowedPorts, pluginDifferences, pluginVersionIn, ProjectState, readProject } from "./project.js";

/** Read-only checks. Each one says what is wrong and which repair fixes it. */

export type Status = "ok" | "warn" | "fail" | "info";
/** What `repair` can do about it. */
export type Repair = "plugin" | "enable" | "config";

export interface Check {
  id: string;
  label: string;
  status: Status;
  detail?: string;
  hint?: string;
  repair?: Repair;
}

export interface PackagePaths {
  /** server/ folder. */
  server: string;
  index: string;
  /** The plugin that came with this server, if found. */
  plugin: string | null;
  version: string;
  bundled: boolean;
}

/** The plugin folder in the package (zip) or in the source checkout. */
export function findPackagedPlugin(serverDir: string): string | null {
  const dir = join(serverDir, "..", "addons", "godot_mcp");
  return existsSync(join(dir, "plugin.cfg")) ? resolve(dir) : null;
}

export interface Handshake {
  ok: boolean;
  tools?: number;
  version?: string;
  ms: number;
  error?: string;
}

const tail = (s: string) => s.trim().split(/\r?\n/).slice(-2).join(" | ").slice(0, 300);

function freePort(): Promise<number> {
  return new Promise((done, fail) => {
    const s = createServer();
    s.once("error", fail);
    s.listen(0, "127.0.0.1", () => {
      const port = (s.address() as { port: number }).port;
      s.close(() => done(port));
    });
  });
}

function portFree(port: number): Promise<boolean> {
  return new Promise((done) => {
    const s = createServer();
    s.once("error", () => done(false));
    s.listen(port, "127.0.0.1", () => s.close(() => done(true)));
  });
}

/**
 * Start a server the way an AI client does and ask for its tool list. The
 * child gets a port outside the range the editor dials, so this never takes a
 * port, or the editor, from a running session.
 */
export async function handshake(
  command: string,
  args: string[],
  cwd: string,
  timeoutMs = 20000
): Promise<Handshake> {
  const started = Date.now();
  const env: NodeJS.ProcessEnv = { ...process.env, GODOT_MCP_PORT: String(await freePort()) };
  return new Promise((done) => {
    let out = "";
    let err = "";
    let version: string | undefined;
    let settled = false;
    const child = spawn(command, args, {
      cwd,
      env,
      stdio: ["pipe", "pipe", "pipe"],
      windowsHide: true,
    });
    const finish = (r: Omit<Handshake, "ms">) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      child.stdin.end();
      const kill = setTimeout(() => child.kill(), 1500);
      child.once("exit", () => clearTimeout(kill));
      done({ ...r, ms: Date.now() - started });
    };
    const why = () => (err ? `: ${tail(err)}` : "");
    const timer = setTimeout(
      () => finish({ ok: false, error: `no answer within ${timeoutMs / 1000} s${why()}` }),
      timeoutMs
    );
    child.on("error", (e) => finish({ ok: false, error: e.message }));
    child.on("close", (code) => finish({ ok: false, error: `the server exited (code ${code})${why()}` }));
    child.stdin.on("error", () => {});
    child.stderr.on("data", (d) => (err += d));
    const send = (m: object) => child.stdin.write(JSON.stringify({ jsonrpc: "2.0", ...m }) + "\n");
    child.stdout.on("data", (d) => {
      out += d;
      for (let nl = out.indexOf("\n"); nl >= 0; nl = out.indexOf("\n")) {
        const line = out.slice(0, nl);
        out = out.slice(nl + 1);
        let msg: any;
        try {
          msg = JSON.parse(line);
        } catch {
          continue;
        }
        if (msg.id === 1) {
          version = msg.result?.serverInfo?.version;
          send({ method: "notifications/initialized" });
          send({ id: 2, method: "tools/list", params: {} });
        } else if (msg.id === 2) {
          finish({ ok: Array.isArray(msg.result?.tools), tools: msg.result?.tools?.length, version });
        }
      }
    });
    send({
      id: 1,
      method: "initialize",
      params: {
        protocolVersion: "2025-06-18",
        capabilities: {},
        clientInfo: { name: "godot-mcp-setup", version: "1" },
      },
    });
  });
}

interface PortOwner {
  port: number;
  pid: number;
  project?: string;
  exclusive?: boolean;
}

function registeredPorts(): PortOwner[] {
  const found = new Map<number, PortOwner>();
  for (const dir of defaultRegistryDirs()) {
    let names: string[];
    try {
      names = readdirSync(dir);
    } catch {
      continue;
    }
    for (const name of names) {
      try {
        const e = JSON.parse(readFileSync(join(dir, name), "utf8"));
        if (typeof e.port === "number" && typeof e.pid === "number") found.set(e.port, e);
      } catch {
        // unreadable entry
      }
    }
  }
  return [...found.values()];
}

export interface DoctorOptions {
  project?: string | null;
  /** Wait this long for an editor that is running to connect (0: do not try). */
  connectMs?: number;
  /** Files only: start no server and look at no port. */
  static?: boolean;
}

export async function diagnose(pkg: PackagePaths, options: DoctorOptions = {}): Promise<Check[]> {
  const checks: Check[] = [];
  const nodeOk = usable(process.versions.node);
  checks.push({
    id: "node",
    label: "Node.js",
    status: nodeOk ? "ok" : "fail",
    detail: process.version + (process.execPath === nodeInPackage(pkg.server) ? ", the copy in this folder" : "") + (nodeOk ? "" : `, ${why(process.versions.node)}`),
    hint: nodeOk ? undefined : "Start this with setup.cmd (Windows) or setup.sh, which bring their own, or install the LTS version from https://nodejs.org",
  });
  if (!pkg.bundled && !options.static) {
    let npm: string | null = null;
    try {
      npm = execSync("npm --version", {
        encoding: "utf8",
        stdio: ["ignore", "pipe", "ignore"],
        windowsHide: true,
      }).trim();
    } catch {
      // only needed to build from source
    }
    checks.push({
      id: "npm",
      label: "npm",
      status: npm ? "ok" : "warn",
      detail: npm ?? "not found",
      hint: npm ? undefined : "It is only needed to build the server from source.",
    });
  }
  const deps = pkg.bundled || existsSync(join(pkg.server, "node_modules"));
  checks.push({
    id: "deps",
    label: "Dependencies installed",
    status: deps ? "ok" : "fail",
    detail: pkg.bundled ? "included in the package" : undefined,
    hint: deps ? undefined : "Run: node build/setup.js install",
  });
  const built = existsSync(pkg.index);
  checks.push({
    id: "server",
    label: "Server built",
    status: built ? "ok" : "fail",
    detail: built ? pkg.index : undefined,
    hint: built ? undefined : "Run: node build/setup.js install",
  });
  if (built && deps && !options.static) {
    const h = await handshake(process.execPath, [pkg.index], pkg.server);
    checks.push({
      id: "server-start",
      label: "Server starts",
      status: h.ok ? "ok" : "fail",
      detail: h.ok ? `v${h.version}, ${h.tools} tools, ${h.ms} ms` : h.error,
      hint: h.ok
        ? undefined
        : "Extract the package again into a new folder; a virus scanner may have removed a file.",
    });
  }

  if (!options.project) {
    if (!options.static) {
      checks.push({
        id: "project",
        label: "Godot project",
        status: "info",
        detail: "not checked",
        hint: "Run this in your project folder, or pass --project <folder>.",
      });
    }
    return checks;
  }

  const project = readProject(options.project);
  checks.push({
    id: "project",
    label: "Godot project",
    status: "ok",
    detail: `${project.name} (${project.dir})`,
  });
  const engine = project.features.map((f) => /^(\d+)\.(\d+)/.exec(f)).find(Boolean);
  if (engine && Number(engine[1]) * 100 + Number(engine[2]) < 404) {
    checks.push({
      id: "godot-version",
      label: "Godot version",
      status: "warn",
      detail: `the project was last saved with ${engine[0]}`,
      hint: "Godot MCP Pro needs Godot 4.4 or later.",
    });
  }
  checks.push(...pluginChecks(pkg, project));
  checks.push(...(await configChecks(pkg, project)));
  checks.push(...(await connectionChecks(project, options.connectMs ?? 12000)));
  return checks;
}

export function compareVersions(a: string, b: string): number {
  const pa = a.split(".").map((x) => parseInt(x, 10) || 0);
  const pb = b.split(".").map((x) => parseInt(x, 10) || 0);
  for (let i = 0; i < 3; i++) {
    const diff = (pa[i] ?? 0) - (pb[i] ?? 0);
    if (diff !== 0) return diff;
  }
  return 0;
}

function pluginChecks(pkg: PackagePaths, project: ProjectState): Check[] {
  const label = "Plugin in the project";
  const version = project.pluginVersion;
  const shipped = pkg.plugin ? pluginVersionIn(pkg.plugin) : null;
  const out: Check[] = [];
  if (version === null) {
    out.push({
      id: "plugin",
      label,
      status: "fail",
      detail: "addons/godot_mcp is missing",
      repair: pkg.plugin ? "plugin" : undefined,
    });
  } else if (project.pluginIsLink) {
    out.push({ id: "plugin", label, status: "ok", detail: `v${version} (a link; setup never changes it)` });
  } else if (shipped && shipped !== version) {
    const older = compareVersions(version, shipped) < 0;
    out.push({
      id: "plugin",
      label,
      status: "warn",
      detail: `v${version}, but this server is v${shipped}`,
      hint: older ? undefined : "The plugin is newer: use the server folder of the newer package.",
      repair: older ? "plugin" : undefined,
    });
  } else {
    const { missing, changed } = pkg.plugin
      ? pluginDifferences(pkg.plugin, join(project.dir, "addons", "godot_mcp"))
      : { missing: [], changed: [] };
    const some = (files: string[]) => files.slice(0, 3).join(", ") + (files.length > 3 ? `, and ${files.length - 3} more` : "");
    if (missing.length > 0) {
      out.push({ id: "plugin", label, status: "fail", detail: `v${version}, but files are missing: ${some(missing)}`, repair: "plugin" });
    } else if (changed.length > 0) {
      out.push({
        id: "plugin",
        label,
        status: "warn",
        detail: `v${version}, but not as in the package: ${some(changed)}`,
        hint: "Fine if you changed them yourself. repair puts the originals back and keeps a copy of yours.",
        repair: "plugin",
      });
    } else {
      out.push({ id: "plugin", label, status: "ok", detail: `v${version}` });
    }
  }
  out.push({
    id: "plugin-enabled",
    label: "Plugin enabled",
    status: project.pluginEnabled ? "ok" : "fail",
    detail: project.pluginEnabled ? undefined : "no (Project > Project Settings > Plugins)",
    repair: project.pluginEnabled ? undefined : "enable",
  });
  // The editor's environment wins over the project. doctor cannot see it, only its own.
  for (const [id, from, value] of [
    ["allowed-ports", "godot_mcp_pro/allowed_ports", project.allowedPorts],
    ["allowed-ports-env", "GODOT_MCP_ALLOWED_PORTS here (an editor started with it uses it instead of the project setting)", process.env.GODOT_MCP_ALLOWED_PORTS ?? ""],
  ]) {
    const { ports, ignored } = parseAllowedPorts(value);
    if (ignored.length === 0) continue;
    out.push({
      id,
      label: "Allowed ports",
      status: "warn",
      detail:
        `${from}: ${ignored.join(", ")} ignored, a port is a whole number from 1 to 65535` +
        (ports.length > 0 ? `; the editor connects only to ${ports.join(", ")}` : "; no port is left, so the editor connects to no server"),
      hint: ports.length > 0
        ? "Correct it."
        : "Write the GODOT_MCP_PORT of your server there, for example 6591, or empty it to connect to the ports 6505-6514 as usual.",
    });
  }
  return out;
}

function sameFile(a: string, b: string): boolean {
  const n = (p: string) => (process.platform === "win32" ? resolve(p).toLowerCase() : resolve(p));
  return n(a) === n(b);
}

async function configChecks(pkg: PackagePaths, project: ProjectState): Promise<Check[]> {
  const out: Check[] = [];
  const started = new Map<string, Handshake>();
  const seen = new Set<string>();
  let usable = false;
  for (const target of clientTargets(project.dir)) {
    if (seen.has(target.path)) continue; // .mcp.json serves two clients
    seen.add(target.path);
    const state = readConfig(target);
    if (!state.exists) continue;
    const where = shortPath(target.path, project.dir);
    const label = `${target.label} config`;
    if (state.problem) {
      out.push({
        id: `config:${where}`,
        label,
        status: target.scope === "project" ? "fail" : "warn",
        detail: `${where} is ${state.problem}`,
        hint: "Fix the file by hand; setup never overwrites a config it cannot read.",
      });
      continue;
    }
    for (const entry of state.entries) {
      const check = checkEntry(pkg, project, target, entry, where);
      out.push(check);
      const cmd = [entry.command, ...entry.args];
      if (check.status === "ok" && !cmd.some((c) => c.includes("${"))) {
        // Start what the client would start, once per distinct command line.
        const folder = startFolder(entry, target, project.dir);
        const id = JSON.stringify([folder, ...cmd]);
        const h = started.get(id) ?? (await handshake(entry.command, entry.args, folder));
        started.set(id, h);
        if (h.ok) {
          check.detail += `, starts with ${h.tools} tools`;
        } else {
          check.status = "fail";
          check.detail = `${where}: "${cmd.join(" ")}" does not start the server: ${h.error}`;
        }
      }
      if (check.status !== "fail") usable = true;
      const chosen = projectOf(entry, project.dir);
      if (chosen && !sameProject(chosen, project.dir)) {
        out.push({
          id: `other-project:${where}`,
          label: "GODOT_MCP_PROJECT",
          status: target.scope === "project" ? "fail" : "warn",
          detail: `${where} says ${entry.env.GODOT_MCP_PROJECT}, but this project is ${project.dir}`,
          hint: "That server sends nothing to this project. Correct the folder there, or remove the line.",
        });
      }
      if (entry.env.GODOT_MCP_PORT && parseAllowedPorts(project.allowedPorts).ports.length === 0 && portsHere().length === 0) {
        out.push({
          id: `port:${where}`,
          label: "Pinned port",
          status: "warn",
          detail: `${where} pins GODOT_MCP_PORT=${entry.env.GODOT_MCP_PORT}`,
          hint: "A second AI session then finds no port. To remove it: repair --unpin-port",
        });
      }
      const missed = missedPorts(project, entry);
      if (missed) {
        out.push({
          id: `allowed-ports:${where}`,
          label: "Allowed ports",
          status: "warn",
          detail: `the editor only connects to port(s) ${missed.join(", ")} (godot_mcp_pro/allowed_ports), but ${where} ` +
            (entry.env.GODOT_MCP_PORT ? `has GODOT_MCP_PORT=${entry.env.GODOT_MCP_PORT}` : "has no GODOT_MCP_PORT, so the server takes one from 6505-6509"),
          hint: `Use the same port in both places: "env": { "GODOT_MCP_PORT": "${missed[0]}" }`,
        });
      }
    }
    if (state.entries.length > 1) {
      out.push({
        id: `duplicate:${where}`,
        label: "Duplicate entry",
        status: "warn",
        detail: `${where} starts Godot MCP Pro ${state.entries.length} times (${state.entries.map((e) => e.key).join(", ")})`,
        hint: "Keep one of them.",
      });
    }
  }
  if (!usable && !out.some((c) => c.status === "fail")) {
    out.push({
      id: "config",
      label: "AI client config",
      status: "fail",
      detail: "no client is set up to start this server",
      hint: "repair adds it to .mcp.json (Claude Code, VS Code); for another client use --client <name>.",
      repair: "config",
    });
  }
  return out;
}

const switchedOff = (entry: ServerEntry) => entry.raw.disabled === true || entry.raw.enabled === false;

/** The setting names a port outside the usual range 6505-6514. */
const beyond = (ports: number[]) => ports.some((p) => p < 6505 || p > 6514);

/** The ports that the editor looks for, when this server never uses one of them; else null. */
function missedPorts(project: ProjectState, entry: ServerEntry): number[] | null {
  const { ports } = parseAllowedPorts(project.allowedPorts);
  const pinned = entry.env.GODOT_MCP_PORT?.trim();
  // An editor started with GODOT_MCP_ALLOWED_PORTS does not read the setting.
  if (!beyond(ports) || switchedOff(entry) || pinned?.includes("${") || process.env.GODOT_MCP_ALLOWED_PORTS) return null;
  const reached = pinned ? ports.includes(Number(pinned)) : ports.some((p) => p >= 6505 && p <= 6509);
  return reached ? null : ports;
}

/** The folder in GODOT_MCP_PROJECT of a client's entry; null without one, or when it has variables or is switched off. */
function projectOf(entry: ServerEntry, dir: string): string | null {
  const given = entry.env.GODOT_MCP_PROJECT?.trim();
  return given && !switchedOff(entry) && !given.includes("${") ? normalizeProjectDir(resolve(dir, given)) : null;
}

function checkEntry(
  pkg: PackagePaths,
  project: ProjectState,
  target: ClientTarget,
  entry: ServerEntry,
  where: string
): Check {
  const base = { id: `config:${where}`, label: `${target.label} config` };
  if (switchedOff(entry)) {
    return { ...base, status: "warn", detail: `${where}: "${entry.key}" is switched off in the client` };
  }
  if (!entry.script) {
    if (typeof entry.raw.url === "string") {
      return { ...base, status: "info", detail: `${where}: uses ${entry.raw.url}` };
    }
    return {
      ...base,
      status: "fail",
      detail: `${where}: "${entry.key}" does not start a server script`,
      repair: "config",
    };
  }
  const script = resolveScript(entry, target, project.dir);
  if (script === null) {
    return { ...base, status: "info", detail: `${where}: ${entry.script} (has variables; not checked)` };
  }
  if (!existsSync(script)) {
    return {
      ...base,
      status: "fail",
      detail: `${where} points to ${entry.script}, which does not exist`,
      repair: "config",
    };
  }
  if (isFullVersion(entry, target, project.dir) === true) {
    return {
      ...base,
      status: "ok",
      detail: `${where} starts the full version, which does everything that this edition does. Nothing to set up here`,
    };
  }
  if (!sameFile(script, pkg.index)) {
    let version = "unknown version";
    try {
      version = `v${JSON.parse(readFileSync(join(dirname(script), "..", "package.json"), "utf8")).version}`;
    } catch {
      // not a copy of ours
    }
    return {
      ...base,
      status: "warn",
      detail: `${where} starts another copy (${version}): ${script}`,
      repair: "config",
    };
  }
  const problem = commandProblem(entry.command, project.dir);
  if (problem) return { ...base, status: "fail", detail: `${where} ${problem}`, repair: "config" };
  return { ...base, status: "ok", detail: where };
}

/** Valid ports in doctor's own GODOT_MCP_ALLOWED_PORTS. The editor may have them, too. */
const portsHere = () => parseAllowedPorts(process.env.GODOT_MCP_ALLOWED_PORTS ?? "").ports;

async function connectionChecks(project: ProjectState, connectMs: number): Promise<Check[]> {
  const out: Check[] = [];
  const owners = registeredPorts();
  const { ports, ignored } = parseAllowedPorts(project.allowedPorts);
  const own = beyond(ports); // then 6505-6509 say nothing about this project
  const range = own ? ports : [6505, 6506, 6507, 6508, 6509];
  const busy: number[] = [];
  for (const p of range) if (!(await portFree(p))) busy.push(p);
  const who = busy
    .map((p) => {
      const o = owners.find((x) => x.port === p);
      return o ? `${p} (process ${o.pid}${o.project ? `, project ${o.project}` : ""})` : `${p}`;
    })
    .join(", ");
  const full = !own && busy.length === range.length;
  out.push({
    id: "ports",
    label: own ? `Allowed ports ${ports.join(", ")}` : "Ports 6505-6509",
    status: full ? "fail" : "ok",
    detail: own
      ? busy.length > 0 ? `in use: ${who}` : "no server on them now"
      : full ? `all in use: ${who}` : busy.length > 0 ? `${5 - busy.length} free; in use: ${who}` : "all free",
    hint: own
      ? "A server takes such a port when its GODOT_MCP_PORT names it."
      : "Each running AI session keeps one port. Close the sessions you no longer need.",
  });
  const exclusive = owners.find((o) => o.exclusive && busy.includes(o.port));
  if (exclusive) {
    out.push({
      id: "exclusive",
      label: "Exclusive server",
      status: "warn",
      detail: `the server on port ${exclusive.port} claims the editor for itself (GODOT_MCP_EXCLUSIVE)`,
      hint: "Other sessions cannot reach the editor while it runs.",
    });
  }

  const running = godotRunningOn(project.dir);
  const others = otherOpenProjects(project.dir);
  if (others.length > 0) {
    const free = clientTargets(project.dir).flatMap((target) => {
      const entries = readConfig(target).entries.filter((e) => !switchedOff(e));
      return entries.map((e) => (e.env.GODOT_MCP_PROJECT?.trim() ? null : target.path));
    });
    const pinned = free.length > 0 && free.every((path) => path === null);
    const where = [...new Set(free.filter((path) => path !== null))];
    out.push({
      id: "other-editors",
      label: "Other projects open",
      status: running === "yes" && !pinned ? "warn" : "info",
      detail: others.map((p) => `${p.name} (${p.dir})`).join(", "),
      hint: `An AI session without GODOT_MCP_PROJECT uses the editor that connects first. To keep it to this project, add GODOT_MCP_PROJECT=${project.dir} to the "env" of the server in ${where.join(", ") || "your client's config"}.`,
    });
  }

  const editor = { id: "editor", label: "Godot editor" };
  if (running !== "yes") {
    out.push({
      ...editor,
      status: "info",
      detail: running === "no" ? "this project is not open in Godot" : "cannot tell whether the project is open",
      hint: "Open it in Godot and run doctor again to test the connection.",
    });
    return out;
  }
  if (connectMs <= 0 || full) return out;
  if (ports.length > 0) {
    out.push({
      ...editor,
      status: "info",
      detail: `open; it only connects to port(s) ${ports.join(", ")} (godot_mcp_pro/allowed_ports), so the connection was not tested`,
    });
    return out;
  }

  if (portsHere().length > 0) {
    out.push({
      ...editor,
      status: "info",
      detail: `open; GODOT_MCP_ALLOWED_PORTS is set here, and an editor started with it only connects to port(s) ${portsHere().join(", ")}, so the connection was not tested`,
    });
    return out;
  }

  if (ignored.length > 0) {
    out.push({
      ...editor,
      status: "fail",
      detail: "open, but it connects to no server: no usable port in godot_mcp_pro/allowed_ports",
      hint: "Correct or empty the setting; the editor notices it within a second when you change it in Godot.",
    });
    return out;
  }
  const here = parseAllowedPorts(process.env.GODOT_MCP_ALLOWED_PORTS ?? "");
  if (here.ignored.length > 0) {
    out.push({
      ...editor,
      status: "info",
      detail: "open; GODOT_MCP_ALLOWED_PORTS is set here without a usable port, and an editor started with it connects to no server, so the connection was not tested",
    });
    return out;
  }

  // Be a server for a moment. Only the editor of this project dials it.
  const saved = process.env.GODOT_MCP_PROJECT;
  process.env.GODOT_MCP_PROJECT = project.dir;
  const conn = new GodotConnection(undefined, undefined, { log: () => {} });
  try {
    const started = Date.now();
    if (!(await conn.waitForEditor(connectMs))) {
      const silent = conn.editorProblem();
      out.push({
        ...editor,
        status: "fail",
        detail: `open, but its plugin did not connect within ${Math.round(connectMs / 1000)} s` +
          (silent ? `; an editor that did connect did not say which project it has: ${silent}` : ""),
        hint: silent && project.requireToken
          ? "The project requires a connection token; see SECURITY.md."
          : project.pluginEnabled
          ? "Restart the editor. If the MCP Pro panel is missing at the bottom, look for errors in Output."
          : "Enable the plugin: Project > Project Settings > Plugins > Godot MCP Pro.",
      });
      return out;
    }
    const ms = Date.now() - started;
    const info = (await conn.sendCommand("get_project_info", {}, 10000)) as Record<string, unknown>;
    const engine = info.godot_version as { string?: string } | undefined;
    const version = engine?.string ? ` (Godot ${engine.string})` : "";
    out.push({ ...editor, status: "ok", detail: `connected in ${ms} ms and answered${version}` });
  } catch (err) {
    out.push({
      ...editor,
      status: "fail",
      detail: `connected, but did not answer: ${(err as Error).message}`,
      hint: project.requireToken ? "The project requires a connection token; see SECURITY.md." : undefined,
    });
  } finally {
    conn.disconnect();
    if (saved === undefined) delete process.env.GODOT_MCP_PROJECT;
    else process.env.GODOT_MCP_PROJECT = saved;
  }
  return out;
}
