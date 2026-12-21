import { existsSync, readdirSync, readFileSync } from "node:fs";
import { createServer } from "node:net";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { z } from "zod";
import { VERSION } from "../edition.js";
import { GodotConnection } from "../godot-connection.js";
import { findProjectUpwards, godotRunningOn, parseAllowedPorts, ProjectState, readProject } from "../setup/project.js";
import { GodotCommandError, GodotConnectionError, TimeoutError } from "../utils/errors.js";
import { claimsFromEnv, defaultRegistryDirs, normalizeProjectDir, sameProject } from "../utils/port-registry.js";

export interface Problem {
  what: string;
  fix: string;
}

const PACKAGE = resolve(dirname(fileURLToPath(import.meta.url)), "..", "..");

/** The setup program as a command for the user's terminal, with the project filled in. */
function setupCommand(command: string, project: string | null): string {
  // build/index.js in the package, src/tools/ in the source
  const root = [PACKAGE, dirname(PACKAGE)].find((d) => existsSync(join(d, "setup.sh")));
  const where = ` --project "${project ?? "<project folder>"}"`;
  if (!root) return `setup ${command}${where} (from the Godot MCP Pro folder)`;
  return process.platform === "win32"
    ? `"${join(root, "setup.cmd")}" ${command}${where} (in PowerShell with & in front)`
    : `sh "${join(root, "setup.sh")}" ${command}${where}`;
}

/** "1.2.3" against "1.2.10" */
function older(a: string, b: string): boolean {
  const [x, y] = [a, b].map((v) => v.split(".").map((n) => parseInt(n, 10) || 0));
  for (let i = 0; i < 3; i++) if ((x[i] ?? 0) !== (y[i] ?? 0)) return (x[i] ?? 0) < (y[i] ?? 0);
  return false;
}

/** The ports that the plugin dials by itself; others only when its setting allowed_ports has them. */
const PLUGIN_PORTS = [6505, 6514];
const dialed = (port: number) => port >= PLUGIN_PORTS[0] && port <= PLUGIN_PORTS[1];

/** The port of another server that has the editor for itself: of those that claim it, the plugin takes the lowest. */
export function exclusiveServer(ownPort: number, project: string | null, dirs = defaultRegistryDirs()): number | null {
  const claims: number[] = [];
  for (const dir of dirs) {
    let names: string[];
    try {
      names = readdirSync(dir);
    } catch {
      continue;
    }
    for (const name of names) {
      try {
        const e = JSON.parse(readFileSync(join(dir, name), "utf8"));
        if (!e.exclusive || !dialed(e.port) || (e.project && project && !sameProject(e.project, project))) continue;
        process.kill(e.pid, 0); // throws when that process is gone
        claims.push(e.port);
      } catch {
        // unreadable, or left over
      }
    }
  }
  const first = Math.min(...claims);
  return claims.length === 0 || first === ownPort ? null : first;
}

/** Why the plugin in this project is not what this server needs. */
export function pluginProblems(p: ProjectState): Problem[] {
  if (p.pluginVersion === null) {
    return [{ what: "The plugin is not in this project (addons/godot_mcp is missing).", fix: `Close the project in Godot and run: ${setupCommand("setup", p.dir)}` }];
  }
  const out: Problem[] = [];
  if (!p.pluginEnabled) {
    out.push({ what: "The plugin is in the project, but it is not enabled.", fix: "In Godot: Project > Project Settings > Plugins, enable Godot MCP Pro." });
  }
  if (older(p.pluginVersion, VERSION)) {
    out.push({ what: `The plugin (v${p.pluginVersion}) is older than this server (v${VERSION}).`, fix: `Close the project in Godot and run: ${setupCommand("repair", p.dir)}` });
  } else if (older(VERSION, p.pluginVersion)) {
    out.push({ what: `This server (v${VERSION}) is older than the plugin (v${p.pluginVersion}). Most tools work anyway.`, fix: "Download the newest package and run its setup." });
  }
  return out;
}

const NOT_ANSWERING = "Look whether a dialog is open in Godot, or the editor is importing files. If it stays like this, restart the editor.";

const TOKEN_FIX =
  "Set GODOT_MCP_TOKEN_FILE in the client config to the full path of the file mcp_auth_token in the user data folder of the project (in Godot: Project > Open User Data Folder), remove GODOT_MCP_TOKEN there if it is set, and restart the AI client. Or switch off Project Settings > Godot MCP Pro > require_connection_token.";

/** An editor is there, but did not say which project it has open, so nothing is sent to it. `reason`: its answer. */
export function whySilent(reason: string): Problem {
  if (/token/i.test(reason)) {
    return {
      what: "An editor connects, but its project requires a connection token, and this server has none or a wrong one. Which project it has open is not known.",
      fix: TOKEN_FIX,
    };
  }
  if (/disabled/i.test(reason)) {
    return {
      what: "An editor connects, but its plugin is older and get_project_info is switched off in it, so it is not known which project it has open. Nothing is sent to it.",
      fix: `In Godot, open the MCP Pro panel at the bottom and switch get_project_info on. Or close the project and update the plugin: ${setupCommand("repair", null)}`,
    };
  }
  return { what: `An editor connects, but does not say which project it has open, so nothing is sent to it: ${reason}`, fix: "Update the plugin and the server to the same version. If it stays like this, restart the editor." };
}

/** The editor in use did not answer a question. */
export function whyNoAnswer(error: unknown): Problem {
  const message = (error as Error).message;
  if (error instanceof GodotCommandError) {
    return { what: `The editor is connected but refuses: ${message}`, fix: "Update the plugin and the server to the same version. If it stays like this, restart the editor." };
  }
  if (error instanceof TimeoutError) return { what: "The editor is connected but does not answer.", fix: NOT_ANSWERING };
  return { what: `The editor was connected and then went away: ${message}`, fix: "If Godot was closed, open the project again. Otherwise wait a few seconds and try again: the plugin connects by itself." };
}

/** Reasons that can be found without the editor, the most likely one first. */
export function whyNotConnected(...args: Parameters<typeof projectReasons>): Problem[] {
  const [project, port, , , , taken = []] = args;
  const reasons = projectReasons(...args);
  const allowed = allowedPorts(project);
  if (dialed(port) || allowed.includes(port) || noPortAllowed(project)) return reasons;
  return [...reasons, allowed.length > 0
    ? { what: onlyTo(allowed, port), fix: usePort(allowed, taken) }
    : {
      what: `This server uses port ${port}, and the plugin only looks at ${PLUGIN_PORTS[0]} to ${PLUGIN_PORTS[1]}.`,
      fix: `Remove GODOT_MCP_PORT from the client config and restart the AI client. Or write ${port} into the project setting godot_mcp_pro/allowed_ports.`,
    }];
}

/** From the project: GODOT_MCP_ALLOWED_PORTS counts in the environment of Godot, which cannot be seen from here. */
const allowedPorts = (project: ProjectState | null) =>
  parseAllowedPorts(project?.allowedPorts ?? "").ports;

/** The setting has something in it, but no port: then the plugin connects to no server. */
const noPortAllowed = (project: ProjectState | null) =>
  allowedPorts(project).length === 0 && parseAllowedPorts(project?.allowedPorts ?? "").ignored.length > 0;

const onlyTo = (allowed: number[], port: number) =>
  `The project only lets its plugin connect to port ${allowed.join(", ")}, and this server uses ${port}.`;

/** How to get this server onto a port that the project allows. */
function usePort(allowed: number[], taken: number[]): string {
  const free = allowed.find((p) => !taken.includes(p));
  const unless = process.env.GODOT_MCP_ALLOWED_PORTS ? "If Godot sees GODOT_MCP_ALLOWED_PORTS, too, take a port from that list instead of these. " : "";
  return unless + (free !== undefined
    ? `Set GODOT_MCP_PORT=${free} for this server in the client config and restart the AI client.`
    : `Port ${allowed.join(", ")} is in use, probably by another AI session. Close that session, set GODOT_MCP_PORT=${allowed[0]} for this server in the client config and restart the AI client.`);
}

/** Those of the ports on which a server of this computer cannot start now. */
async function takenPorts(ports: number[]): Promise<number[]> {
  const taken = await Promise.all(ports.map((port) => new Promise<boolean>((done) => {
    const probe = createServer();
    probe.once("error", () => done(true));
    probe.listen({ port, host: "127.0.0.1" }, () => probe.close(() => done(false)));
  })));
  return ports.filter((_, i) => taken[i]);
}

function projectReasons(
  project: ProjectState | null,
  port: number,
  running: ReturnType<typeof godotRunningOn>,
  exclusive: number | null,
  env: NodeJS.ProcessEnv = process.env,
  taken: number[] = []
): Problem[] {
  if (!project) {
    return [{
      what: "It is not known which Godot project is meant: this server was not started in a project folder.",
      fix: "Open the project in Godot with the plugin enabled. To have the project checked here too, start the AI client in the project folder, or set the environment variable GODOT_MCP_PROJECT to it in the client config.",
    }];
  }
  const out = pluginProblems(project);
  if (project.pluginVersion === null || !project.pluginEnabled) return out;
  if (running === "no") {
    out.unshift({ what: `The project is not open in Godot: ${project.dir}`, fix: "Open it in the Godot editor. The plugin connects within a few seconds." });
    return out;
  }
  const allowed = allowedPorts(project);
  if (allowed.length > 0 && dialed(port) && !allowed.includes(port)) {
    out.unshift({
      what: onlyTo(allowed, port),
      fix: `${usePort(allowed, taken)} Or clear the project setting godot_mcp_pro/allowed_ports.`,
    });
  }
  if (noPortAllowed(project)) {
    out.unshift({
      what: `The project setting godot_mcp_pro/allowed_ports has no usable port (${project.allowedPorts}), so the plugin connects to no server.`,
      fix: `Write the port of this server there: ${port}.${dialed(port) ? " Or clear the setting." : ""}`,
    });
  }
  if (project.requireToken && !env.GODOT_MCP_TOKEN?.trim() && !env.GODOT_MCP_TOKEN_FILE) {
    out.unshift({ what: "The project requires a connection token, and this server has none.", fix: TOKEN_FIX });
  }
  if (exclusive !== null && allowed.length === 0 && !noPortAllowed(project)) { // the setting comes before such a claim
    out.unshift({ what: `Another AI session (port ${exclusive}) has the editor for itself (GODOT_MCP_EXCLUSIVE).`, fix: "Close that session, or remove GODOT_MCP_EXCLUSIVE from its config." });
  }
  if (out.length === 0 && (dialed(port) || allowed.includes(port))) {
    out.push({
      what: running === "yes" ? "The project is open and the plugin is enabled, but it did not connect." : "The plugin is enabled, but it did not connect. Whether the project is open in Godot could not be found out.",
      fix: "In Godot, open the MCP Pro panel at the bottom. If it is missing or shows no connection, restart the editor and look for errors in the Output panel. If GODOT_MCP_ALLOWED_PORTS is set where Godot runs, it has to contain the port of this server.",
    });
  }
  return out;
}

const pause = (ms: number) => new Promise((r) => setTimeout(r, ms));

/**
 * Waits for the editor, never longer than asked: other clients may be in a
 * longer wait of their own. Returns why an editor did not say which project it
 * has; the connection forgets that when the editor hangs up.
 */
async function wait(client: GodotConnection, ms: number): Promise<string | null> {
  // What a client gets from forClient() only stands in front of the connection
  // that all share. Connecting has to happen on that one.
  const behind: unknown = Object.getPrototypeOf(client);
  const godot = behind instanceof GodotConnection ? behind : client;
  let refused = godot.editorProblem();
  if (!godot.isConnected()) godot["askAgain"]();
  const until = Date.now() + ms;
  // One that has just dialled in gets a moment for its answer.
  while (!godot.isConnected() && Date.now() < until + (godot["undecided"]().length > 0 ? 1000 : 0)) {
    void godot.connect().catch(() => {}); // when there was no free port before
    await pause(Math.min(100, Math.max(10, until - Date.now())));
    refused = godot.editorProblem() ?? refused;
  }
  return godot.editorProblem() ?? refused;
}

/** The project as it is on the disk, or what is wrong with reading it. */
function look(dir: string): ProjectState | Problem {
  try {
    return readProject(dir);
  } catch (e) {
    return { what: `${join(dir, "project.godot")} cannot be read: ${(e as Error).message}`, fix: "Look whether the file is there and whether this user may read it." };
  }
}

export function registerCheckConnection(server: McpServer, godot: GodotConnection): void {
  server.tool(
    "check_connection",
    "Find out whether the Godot editor is connected and, if not, why and how to fix it: plugin missing, disabled or of another version, project not open, port or token settings, another AI session. When it is connected, names the project and the Godot version, other projects that are open, and warns when the connection is to another project than the one expected here. Use it when a call fails with 'not connected' or an answer is about the wrong project. Takes up to 30 seconds and changes nothing.",
    {
      wait_sec: z.number().optional().describe("Wait this long for the editor to connect before looking for reasons, 0-120 (default: 8)"),
    },
    async (params) => {
      const waitMs = Math.min(Math.max(params.wait_sec ?? 8, 0), 120) * 1000;
      const given = claimsFromEnv().project;
      const wanted = given ?? findProjectUpwards(process.cwd());
      const silent = await wait(godot, waitMs);
      const current = () => (godot.isConnected() ? godot["editors"].get(godot["client"]!) : undefined);
      let used = current();
      let answer: unknown;
      for (let i = 0; used && i < 3; i++) {
        // Sent at once, or refused when this client has not heard yet that the project is another one now.
        answer = await godot.sendCommand("get_project_info", {}, 10000).catch((e: Error) => e);
        const now = current();
        if (!now || now === used) break;
        used = now;
      }
      const hanging = () => godot["undecided"]().length > 0;
      const others = godot["others"]().map((e) => ({ name: e.name, folder: e.project! }));
      const result: Record<string, unknown> = { ok: false, connected: godot.isConnected(), server_version: VERSION, port: godot.getPort() };
      let problems: Problem[] = [];

      if (used) {
        const folder = used.project!;
        if (answer instanceof GodotConnectionError && /Nothing was sent/.test(answer.message)) {
          problems.push({ what: answer.message, fix: "Ask the user which project is meant before anything is changed." });
        } else if (answer instanceof Error && !(answer instanceof GodotCommandError && /disabled/i.test(answer.message))) {
          problems.push(whyNoAnswer(answer));
        }
        const version = answer instanceof Error ? undefined : (answer as { godot_version?: { string?: string } } | null)?.godot_version?.string;
        result.project = { name: used.name, folder, godot: version };
        if (others.length > 0) result.other_open_projects = others;

        const choose = (dir: string) => `To stay with one project, set GODOT_MCP_PROJECT=${dir} in the "env" of this server in the client config and restart the AI client.`;
        if (wanted && !sameProject(folder, wanted)) {
          problems.push({
            what: `The editor in use has another project open than the one expected here (${wanted}).`,
            fix: others.some((o) => sameProject(o.folder, wanted))
              ? `Both are open, and the first one that connects is used. ${choose(wanted)}`
              : "Open the right project in Godot and close the other one.",
          });
        } else if (!wanted && others.length > 0) {
          problems.push({
            what: `Several Godot projects are open, and it is not known which one is meant. The first one that connected is used: ${folder}`,
            fix: choose("<project folder>"),
          });
        }
        // The editor may run on another computer, or in another file system.
        if (existsSync(join(folder, "project.godot"))) {
          const state = look(normalizeProjectDir(folder));
          if ("what" in state) problems.push(state);
          else if (state.pluginVersion !== null && state.pluginEnabled) problems.push(...pluginProblems(state));
        }
      } else {
        const dir = wanted && existsSync(join(wanted, "project.godot")) ? wanted : null;
        const found = dir ? look(dir) : null;
        const project = found && !("what" in found) ? found : null;
        if (project) result.project = { name: project.name, folder: project.dir, plugin: project.pluginVersion };
        if (others.length > 0) result.other_open_projects = others;
        const reason = godot["disconnectedReason"]();
        if (given && !dir) {
          problems.push({ what: `GODOT_MCP_PROJECT is ${given}, and there is no project.godot in it.`, fix: "Correct the path in the client config." });
        } else if (/could not bind/i.test(reason)) {
          // This server itself has no port.
          problems.push({ what: reason, fix: "Close AI sessions that are no longer needed, then try again." });
        } else if (found && "what" in found) {
          problems.push(found);
        } else if (others.length === 0 && (silent || hanging())) {
          if (silent) problems.push(whySilent(silent));
          if (hanging()) problems.push({ what: "An editor has connected, but does not answer yet.", fix: NOT_ANSWERING });
        } else {
          const running = project ? godotRunningOn(project.dir) : "unknown";
          const unnamed = [...(silent ? [whySilent(silent)] : []), ...(hanging() ? [{ what: "Another editor has connected, but does not answer yet.", fix: NOT_ANSWERING }] : [])];
          if (others.length > 0 && given && running === "yes" && unnamed.length > 0) {
            problems = unnamed; // most likely the project that is meant
          } else if (others.length > 0 && (!given || running !== "yes")) {
            const open = others.map((o) => `"${o.name}" (${o.folder})`).join(" and ");
            const gone = godot["lastEditor"];
            if (given || gone) problems.push(given
              ? { what: `The project of GODOT_MCP_PROJECT (${given}) is not connected. Open in Godot is ${open}, and nothing is sent there.`, fix: "Open the right project in Godot, or correct GODOT_MCP_PROJECT in the client config and restart the AI client." }
              : { what: `The editor in use has closed its connection. Open in Godot is ${open}, and nothing was sent there.`, fix: "If the first one is restarting, call wait_for_editor. If the other project is the right one, try again in 20 seconds." });
            problems.push(...unnamed);
            if (problems.length === 0) problems.push({ what: `Open in Godot is ${open}. It has just connected.`, fix: "Call check_connection again." });
          } else {
            const taken = await takenPorts(allowedPorts(project).filter((p) => p !== godot.getPort()));
            problems = whyNotConnected(project, godot.getPort(), running, exclusiveServer(godot.getPort(), project?.dir ?? null), process.env, taken);
          }
        }
      }
      result.ok = result.connected === true && problems.length === 0;
      if (problems.length > 0) result.problems = problems;
      return { content: [{ type: "text", text: JSON.stringify(result, null, 2) }] };
    }
  );
}
