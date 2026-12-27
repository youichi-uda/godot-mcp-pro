import { WebSocketServer, WebSocket } from "ws";
import { randomUUID } from "crypto";
import { existsSync, readFileSync } from "fs";
import type { IncomingMessage } from "http";
import { join } from "path";
import {
  JsonRpcRequest,
  JsonRpcResponse,
  PendingRequest,
} from "./utils/types.js";
import {
  ConnectionLostError,
  GodotConnectionError,
  GodotCommandError,
  TimeoutError,
} from "./utils/errors.js";
import { isLocalUrl } from "./utils/http-host.js";
import { claimsFromEnv, registerPort, RegistryClaims, sameProject, unregisterPort } from "./utils/port-registry.js";
import { checkpointTimeMs, READ_ONLY_TOOLS } from "./utils/read-only.js";

const BASE_PORT = 6505;
const MAX_PORT = 6509;
/** The plugin looks for servers on BASE_PORT to this one (the last five are for the command line), and elsewhere only where allowed_ports says so. */
const LAST_SEARCHED_PORT = 6514;
const COMMAND_TIMEOUT_MS = 30000;
const HEARTBEAT_INTERVAL_MS = 10000;
const HEARTBEAT_TIMEOUT_MS = HEARTBEAT_INTERVAL_MS * 3;
const TCP_KEEPALIVE_DELAY_MS = 5000;
// The editor retries a port every 3s (and reads the port registry every 1s),
// so a freshly bound server needs slightly longer than one retry interval
// before concluding nobody will dial in.
const REBIND_CLIENT_WAIT_MS = 4000;
// A single bind attempt must always settle; see bindWebSocketServer.
const BIND_TIMEOUT_MS = 3000;
// An editor that went away may be restarting. For this long another one that
// was open all the time does not take its place.
const RETURN_MS = 20000;
// Calls made together with the one that was told about another project are
// stopped, too: whoever made them could not know it yet.
const SWITCH_MS = 2000;
/** How long an answer takes to the client, at most, on one computer. */
const SENT_MS = 100;
// An editor that came later is not used before the earlier ones have said
// which project they have open, but waits no longer than this for them.
const FIRST_MS = 5000;

export type ParsedGodotMessage =
  | { ok: true; value: unknown; repaired: boolean }
  | { ok: false; reason: string; id?: string };

/**
 * Parses one message from the editor plugin.
 *
 * Godot's JSON.stringify escapes only \b \f \n \r \t and leaves the other
 * control characters (ESC from ANSI colour codes, for example) raw inside
 * strings, which JSON.parse rejects (issue #51). Add-ons up to v1.20.2 send
 * such text as is, so a failed parse is retried once with every raw control
 * character escaped. The plugin sends compact JSON, which has no control
 * characters outside strings, so the repair never changes the meaning.
 * When even that fails, the request id is pulled out with a regex so the
 * caller can fail that one request at once instead of waiting for its timeout.
 */
export function parseGodotMessage(data: string): ParsedGodotMessage {
  try {
    return { ok: true, value: JSON.parse(data), repaired: false };
  } catch (first) {
    // Godot's String.json_escape() also writes a vertical tab as "\v", which
    // is not a JSON escape; an unescaped backslash + v becomes \u000b.
    const repairedText = data
      // eslint-disable-next-line no-control-regex
      .replace(/[\u0000-\u001f]/g, (c) => "\\u" + c.charCodeAt(0).toString(16).padStart(4, "0"))
      .replace(/(?<!\\)((?:\\\\)*)\\v/g, "$1\\u000b");
    if (repairedText !== data) {
      try {
        return { ok: true, value: JSON.parse(repairedText), repaired: true };
      } catch {
        // fall through to the id salvage below
      }
    }
    const idMatch = /"id"\s*:\s*"([^"\\]+)"/.exec(data);
    return {
      ok: false,
      reason: first instanceof Error ? first.message : String(first),
      id: idMatch ? idMatch[1] : undefined,
    };
  }
}

/** An editor that has dialled in. Nothing but a question is sent before `project` is known. */
interface Editor {
  ws: WebSocket;
  since: number;
  project?: string;
  name?: string;
  asked: number; // how often; only the last answer counts
  /** Why it did not say which project it has open. */
  problem?: string;
  /** When the first ping went out that it has not answered. It takes messages in order, so it has not seen what was sent later. */
  unanswered?: number;
}

/** What one AI client was told. Over HTTP several of them share the connection. */
interface Caller {
  id: string; // tells the editor which client a command comes from
  last: Editor | null; // what it was last told about, or where its last command went
  // Another one took its place. `held`: nothing may be sent for this client
  // before an answer with the text has reached it (`said`).
  switched: { text: string; until: number; held: boolean; said: boolean } | null;
  running: number; // calls that have not ended
  counts: boolean; // whether it uses beginCall(), so that we know what it has seen
  lost: boolean; // an answer did not reach it; the calls that run now count as lost, too
  mentioned: string[]; // other projects that an answer has named
}

const newCaller = (): Caller => ({ id: randomUUID(), last: null, switched: null, running: 0, counts: false, lost: false, mentioned: [] });

const told = (e: Editor) => (e.name ? `"${e.name}" (${e.project})` : e.project || "an unknown project");

export class GodotConnection {
  private wss: WebSocketServer | null = null;
  private client: WebSocket | null = null;
  private port: number;
  private fixedPort: boolean;
  private basePort: number;
  private maxPort: number;
  private pendingRequests: Map<string, PendingRequest> = new Map();
  private heartbeatTimer: ReturnType<typeof setInterval> | null = null;
  private lastPongAt: number = 0;
  private connectPromise: Promise<void> | null = null;
  private joinUntil = 0; // others wait for the editor until then; a command that comes meanwhile does, too
  private shutDown = false;
  // All that are connected, in the order they came. Commands go to `client`,
  // which is one of them; the others wait.
  private editors: Map<WebSocket, Editor> = new Map();
  private wanted: string | undefined;
  private returnMs: number;
  private claims: RegistryClaims;
  private log: (text: string) => void;
  private lastEditor: Editor | null = null; // where the last command of any client went, or the first one
  private gone: Array<{ editor: Editor; at: number }> = []; // the last ones that left
  private leftAt = 0; // when the editor in use went away
  private caller = newCaller(); // for those that do not use forClient()
  private bindFailure: string | null = null;
  private connectWaitMs: number;
  private startWaitMs: number;
  private boundAt = 0; // when the port was taken
  private refused = ""; // the last connection that was refused, to say it once

  /**
   * `connectWaitMs`: when a command arrives while the port is bound but the
   * editor has not dialled in yet (typically right after this server
   * started), wait up to this long for it before failing. 0 (the default)
   * fails at once, as before. Set from GODOT_MCP_CONNECT_WAIT_MS.
   * `startWaitMs`: a command in the first moments after the port was taken waits
   * until this much time has passed since then: the editor needs a few seconds
   * to find a new server, and the first call of an AI client often comes sooner.
   * `returnMs`: how long another project waits after the editor in use left.
   * `log`: where messages about the connection go (default: stderr).
   */
  constructor(
    port: number = BASE_PORT,
    fixedPort: boolean = false,
    options: { basePort?: number; maxPort?: number; connectWaitMs?: number; startWaitMs?: number; returnMs?: number; log?: (text: string) => void } = {}
  ) {
    this.port = port;
    this.fixedPort = fixedPort;
    this.basePort = options.basePort ?? BASE_PORT;
    this.maxPort = options.maxPort ?? MAX_PORT;
    this.connectWaitMs = Math.max(0, options.connectWaitMs ?? 0);
    this.startWaitMs = Math.max(0, options.startWaitMs ?? 0);
    this.returnMs = options.returnMs ?? RETURN_MS;
    this.log = options.log ?? ((text) => console.error(text));
    this.claims = claimsFromEnv();
    this.wanted = this.claims.project;
  }

  /**
   * Start WebSocket server, retrying on the next port if the first bind races.
   * Safe to call repeatedly; concurrent calls share one in-flight attempt.
   */
  async connect(): Promise<void> {
    if (this.shutDown) return;
    if (this.wss) return;
    if (this.connectPromise) return this.connectPromise;

    this.connectPromise = this.connectOnce().finally(() => {
      this.connectPromise = null;
    });
    return this.connectPromise;
  }

  private async connectOnce(): Promise<void> {
    if (this.wss) return;

    const candidates = this.fixedPort
      ? [this.port]
      : Array.from({ length: this.maxPort - this.basePort + 1 }, (_, i) => this.basePort + i);

    let lastError: Error | null = null;
    for (const port of candidates) {
      try {
        const wss = await this.bindWebSocketServer(port);
        // disconnect() may have run while this bind was in flight. Assigning
        // this.wss now would resurrect a server nobody can shut down.
        if (this.shutDown) {
          wss.close();
          return;
        }
        this.wss = wss;
        this.boundAt = Date.now();
        this.port = port;
        this.attachConnectionHandler(wss);
        // Announce the port so the editor dials it right away and never has
        // to probe the empty ones (see utils/port-registry.ts).
        registerPort(port, undefined, this.claims);
        this.log(
          `[MCP] WebSocket server listening on ws://127.0.0.1:${port}`
        );
        return;
      } catch (err) {
        lastError = err as Error;
        // EADDRINUSE means another MCP server (likely a parallel Claude session)
        // won the bind race. Silently try the next port. Other errors are
        // logged so we don't swallow real config problems.
        if ((err as NodeJS.ErrnoException).code !== "EADDRINUSE") {
          this.log(
            `[MCP] Bind failed on port ${port}: ${(err as Error).message}`
          );
        }
      }
    }

    const range = this.fixedPort
      ? String(this.port)
      : `${this.basePort}-${this.maxPort}`;
    // Only blame occupied ports when that is what actually happened; a
    // permission or configuration failure needs a different fix entirely.
    const lastCode = (lastError as NodeJS.ErrnoException | null)?.code;
    let hint: string;
    if (this.fixedPort) {
      hint =
        "Try removing GODOT_MCP_PORT from your client config to enable auto-scanning, or kill the process holding the port.";
    } else if (lastCode === "EADDRINUSE" || lastCode === undefined) {
      hint =
        "All ports are occupied — likely too many parallel Claude Code sessions or stale node MCP processes.";
    } else {
      hint = `The last attempt failed with ${lastCode}, which is not a port collision — check permissions and any local firewall or network configuration.`;
    }
    const message =
      `Failed to bind WebSocket server on port range ${range}. ` +
      `Last error: ${lastError?.message ?? "unknown"}. ${hint}`;
    this.bindFailure = message;
    throw new GodotConnectionError(message);
  }

  /**
   * Called before giving up on a command. If this server never bound a port —
   * every slot was held at startup — retry the bind now, then give the editor
   * a moment to dial in (it rescans every 3s). Without this a single startup
   * bind failure kills the whole session even after the blocking process exits.
   */
  private async ensureConnected(): Promise<void> {
    if (this.isConnected()) return;

    this.askAgain();
    // It has dialled in and is about to say which project it has open. A busy
    // editor takes as long for that as for a command.
    const deadline = Date.now() + COMMAND_TIMEOUT_MS;
    while (!this.isConnected() && !this.shutDown && Date.now() < deadline && this.undecided().length > 0) {
      await new Promise((r) => setTimeout(r, 20));
    }
    if (this.isConnected()) return;

    if (this.wss) {
      // Bound, but no editor attached. Give it time to dial in right after the
      // start, and later only when asked to, or when another command has just
      // bound the port and waits: the editor is not absent then.
      const now = Date.now();
      const start = this.lastEditor ? 0 : this.boundAt + this.startWaitMs - now;
      await this.waitForClient(Math.max(this.connectWaitMs, start, this.joinUntil - now));
      return;
    }

    try {
      await this.connect();
      this.bindFailure = null;
    } catch {
      return; // bindFailure holds the reason; sendCommand reports it
    }

    const wait = Math.max(REBIND_CLIENT_WAIT_MS, this.connectWaitMs);
    this.joinUntil = Math.max(this.joinUntil, Date.now() + wait);
    await this.waitForClient(wait);
  }

  /**
   * Wait until the Godot editor is connected, binding the port first if
   * needed. Resolves true once connected, false when `timeoutMs` passes (or
   * the server shuts down) first. Used by the wait_for_editor tool.
   */
  async waitForEditor(timeoutMs: number, caller: Caller = this.caller): Promise<boolean> {
    const deadline = Date.now() + Math.max(0, timeoutMs);
    if (!this.isConnected()) this.askAgain();
    while (!this.isConnected() && !this.shutDown) {
      const remaining = deadline - Date.now();
      if (remaining <= 0) break;
      if (!this.wss) {
        try {
          await this.connect();
          this.bindFailure = null;
        } catch {
          // Every port is taken; try again shortly until the deadline.
          await new Promise((r) => setTimeout(r, Math.min(500, remaining)));
          continue;
        }
      }
      const wait = Math.min(remaining, 1000);
      this.joinUntil = Math.max(this.joinUntil, Date.now() + wait);
      await this.waitForClient(wait);
    }
    if (!this.isConnected()) return false;
    // The caller hears which project it is, so from now on a change is one.
    this.tell(caller, 0);
    return true;
  }

  private waitForClient(timeoutMs: number): Promise<void> {
    return new Promise<void>((resolve) => {
      if (this.isConnected() || timeoutMs <= 0) return resolve();
      const started = Date.now();
      const poll = setInterval(() => {
        const there = this.isConnected();
        if (there || this.shutDown || Date.now() - started >= timeoutMs) {
          if (there) this.joinUntil = 0; // whoever comes after it has left again does not wait for this
          clearInterval(poll);
          resolve();
        }
      }, 200);
    });
  }

  /** Explains *why* there is no usable connection, without blaming the editor wrongly. */
  private disconnectedReason(): string {
    if (this.wss === null) {
      const range = this.fixedPort
        ? String(this.port)
        : `${this.basePort}-${this.maxPort}`;
      return (
        `This MCP server could not bind a port in ${range} — every port is occupied, ` +
        `most likely by other MCP client sessions (live or stale). The Godot editor itself is probably fine. ` +
        `Close an unused session, or quit stale node processes holding those ports; this server retries the bind on every call.` +
        (this.bindFailure ? ` Details: ${this.bindFailure}` : "")
      );
    }
    const wrong = this.projectProblem();
    if (wrong) return wrong;
    return (
      `Godot editor is not connected on port ${this.port}. ` +
      (this.wanted ? `This server only takes the one with the project ${this.wanted} (GODOT_MCP_PROJECT). ` : "") +
      `Make sure the Godot MCP Pro plugin is enabled and the editor is running. ` +
      (this.port < BASE_PORT || this.port > LAST_SEARCHED_PORT
        ? `The editor only looks for port ${this.port} when it is in the project setting godot_mcp_pro/allowed_ports, and the plugin there has to be as new as this server. `
        : "") +
      `Right after this server starts the editor may need a few seconds to dial in: ` +
      `call wait_for_editor, or set GODOT_MCP_CONNECT_WAIT_MS to wait automatically.`
    );
  }

  /** Why an editor that is there is not used, or null when there is none. */
  projectProblem(): string | null {
    if (this.undecided().length > 0) return null; // it may be the right one
    const others = this.others();
    const list = others.map(told).join(" and ");
    const wanted = this.wanted;
    const problem = this.editorProblem();
    const silent = problem && `${others.length > 0 ? " Another" : "A"} Godot editor connected, but did not say which project it has open: ${problem} Nothing was sent to it.`;
    if (silent && others.length === 0) return silent;
    if (wanted && (others.length > 0 || !existsSync(join(wanted, "project.godot")))) {
      return (
        `GODOT_MCP_PROJECT is ${wanted}` +
        (others.length > 0 ? `, but the project open in Godot is ${list}. Nothing was sent to it. ` : ", but there is no project.godot in that folder, so nothing was sent. ") +
        `Open the project ${wanted} in Godot, or correct GODOT_MCP_PROJECT in the configuration of your AI client and restart the client. Without it, the first editor that connects is used.` +
        (silent ?? "")
      );
    }
    if (this.lastEditor && others.length > 0) {
      return (
        `The editor with ${told(this.lastEditor)} has closed its connection. It may be restarting: wait_for_editor waits for it. ` +
        `${list} is open, too; nothing was sent to it. If the first one stays away, calls after ${this.returnMs / 1000} seconds go there.` +
        (silent ?? "")
      );
    }
    return null;
  }

  /** Why an editor did not say which project it has open, or null. */
  editorProblem(): string | null {
    return [...this.editors.values()].find((e) => e.problem)?.problem ?? null;
  }

  /** Editors that have not said yet which project they have open. */
  private undecided(): Editor[] {
    return [...this.editors.values()].filter((e) => e.project === undefined && !e.problem);
  }

  /** Editors that wait, with another project than the one in use. */
  private others(): Editor[] {
    const used = this.client && this.editors.get(this.client);
    return [...this.editors.values()].filter((e) => e.project !== undefined && e !== used && !(used && sameProject(e.project, used.project!)));
  }

  /**
   * One line for the next answer when another project is open as well and
   * nobody has said which one is meant. Each project is named once.
   */
  takeNotice(caller: Caller = this.caller): string | null {
    const used = this.client && this.editors.get(this.client);
    if (!used || this.wanted) return null;
    const fresh = this.others().filter((e) => !caller.mentioned.includes(e.project!));
    if (fresh.length === 0) return null;
    this.tell(caller, 0); // the note names the one in use
    caller.mentioned.push(...fresh.map((e) => e.project!));
    return `Note: connected to ${told(used)}. ${fresh.map(told).join(" and ")} ${fresh.length > 1 ? "are" : "is"} open in Godot, too. To choose one, set GODOT_MCP_PROJECT to its folder.`;
  }

  /**
   * This connection for one more AI client: each one has to hear for itself
   * that the project changed. Only for sending and asking; connect() and
   * disconnect() belong to the connection itself.
   */
  forClient(): GodotConnection {
    const caller = newCaller();
    const mine: Partial<GodotConnection> = {
      sendCommand: (method, params, timeoutMs) => this.sendCommand(method, params, timeoutMs, caller),
      waitForEditor: (timeoutMs) => this.waitForEditor(timeoutMs, caller),
      takeNotice: () => this.takeNotice(caller),
      beginCall: () => this.beginCall(caller),
      answerLost: () => this.answerLost(caller),
    };
    return Object.assign(Object.create(this), mine);
  }

  /**
   * A call of the client begins. The returned function is for its end: it gives
   * the lines that the answer has to carry. `delivered`: false when the client
   * gave the call up, so that it will not see the answer.
   *
   * A script in Code mode can send many commands in one call and catch what
   * they say, so only the answer of the call itself counts as told.
   */
  beginCall(caller: Caller = this.caller): (delivered: boolean) => string[] {
    caller.running++;
    caller.counts = true;
    return (delivered) => {
      caller.running--;
      const lines: string[] = [];
      if (delivered && !caller.lost) {
        const note = this.takeNotice(caller);
        if (caller.switched && !caller.switched.said) {
          caller.switched.said = true;
          lines.push(caller.switched.text);
        }
        if (note) lines.push(note);
      }
      if (caller.running === 0) {
        caller.lost = false;
        if (caller.switched?.said && caller.switched.held) {
          caller.switched.held = false;
          // The answer is still on its way; what comes now was sent without it.
          caller.switched.until = Math.max(caller.switched.until, Date.now() + SENT_MS);
        }
      }
      return lines;
    };
  }

  /** The connection to the client broke before an answer was through: what that said has to be said again. */
  answerLost(caller: Caller = this.caller): void {
    caller.lost = caller.running > 0;
    if (caller.switched) Object.assign(caller.switched, { held: true, said: false });
  }

  /** The project folder of the editor in use. */
  getProject(): string | undefined {
    return (this.client && this.editors.get(this.client)?.project) || undefined;
  }

  /**
   * Asks an editor for its project. Only then it can become the one in use:
   * two editors may dial the same server, and a command must not end up in the
   * game that nobody meant.
   */
  private async identify(editor: Editor): Promise<void> {
    const turn = ++editor.asked;
    const ask = (method: string) => this.request(editor.ws, method, {}, HEARTBEAT_TIMEOUT_MS) as Promise<Record<string, unknown> | null>;
    try {
      // Plugins before 1.25 only have the tool, which can be switched off there.
      const info = await ask("identify").catch((err) => {
        if (err instanceof GodotCommandError && err.code === -32601) return ask("get_project_info");
        throw err;
      });
      if (turn !== editor.asked) return;
      const path = typeof info?.project_path === "string" ? info.project_path.replace(/(?<=[^/:])\/+$/, "") : "";
      if (!path) throw new Error("Its answer has no project folder.");
      editor.project = path;
      editor.name = String(info?.project_name ?? "");
      editor.problem = undefined;
    } catch (err) {
      if (turn !== editor.asked) return;
      editor.problem = (err as Error).message.replace(/[.\s]*$/, ".");
      // It dials again, and may be less busy then.
      if (err instanceof TimeoutError) editor.ws.terminate();
      else if (!this.shutDown) this.choose(); // another one may have waited for its answer
      return;
    }
    // One that only lost its connection was open before.
    const before = this.gone.find((g) => Date.now() - g.at < this.returnMs && sameProject(g.editor.project!, editor.project!));
    if (before) editor.since = Math.min(editor.since, before.editor.since);
    const used = this.client && this.editors.get(this.client);
    if (used && used !== editor && this.isConnected() && sameProject(used.project!, editor.project)) {
      // The same project again: the old connection is dead or about to be.
      this.use(editor);
      used.ws.close(1000, "Replaced by new connection");
    } else {
      this.choose();
      if (this.client !== editor.ws) this.log(`[MCP] Not used: the editor with ${told(editor)}`);
    }
  }

  /** Asks those once more that did not say it: the tool may be switched on by now. */
  private askAgain(): void {
    for (const editor of this.editors.values()) {
      if (!editor.problem) continue;
      editor.problem = undefined;
      void this.identify(editor);
    }
  }

  /** Decides which of the connected editors gets the commands. */
  private choose(): void {
    const used = this.isConnected() ? this.editors.get(this.client!) : undefined;
    const last = this.lastEditor;
    const open = [...this.editors.values()].filter(
      (e) => e.project !== undefined && e.ws.readyState === WebSocket.OPEN && (!this.wanted || sameProject(e.project, this.wanted))
    );
    const home = last && open.find((e) => sameProject(e.project!, last.project!));
    if (used) {
      // The one that commands went to is back before any went to another one.
      if (home && !sameProject(used.project!, last.project!)) this.use(home);
      return;
    }
    let next = home;
    if (!next && open.length > 0) {
      const now = Date.now();
      const first = open.find((e) => !last || e.since > this.leftAt || now - this.leftAt >= this.returnMs);
      // Both are in the order they came.
      const order = [...this.editors.values()];
      const before = this.wanted || !first ? undefined : this.undecided().find((e) => order.indexOf(e) < order.indexOf(first) && now - first.since < FIRST_MS);
      if (first && !before) next = first;
      else {
        const wait = before ? first!.since + FIRST_MS - now : this.leftAt + this.returnMs - now;
        setTimeout(() => !this.shutDown && this.choose(), wait + 10).unref();
      }
    }
    if (next) this.use(next);
  }

  private use(editor: Editor): void {
    this.lastEditor ??= editor; // it keeps its place when it restarts before the first command
    this.client = editor.ws;
    this.lastPongAt = Date.now();
    this.startHeartbeat();
    this.log(`[MCP] Connected to the editor with ${told(editor)}`);
  }

  /** Notes which project the caller deals with now. When that is another one than before, nothing may be sent until it knows. */
  private tell(caller: Caller, forMs: number): void {
    const used = this.editors.get(this.client!)!;
    const { last } = caller;
    if (last && !sameProject(last.project!, used.project!)) {
      caller.switched = {
        text:
          `The editor with ${told(last)} is gone. The one that is connected now has ${told(used)}. Nothing was sent to it. ` +
          `If you mean this project, call again. To stay with one project, set GODOT_MCP_PROJECT to its folder.`,
        until: Date.now() + forMs,
        held: caller.counts,
        said: false,
      };
    }
    caller.last = this.lastEditor = used;
  }

  /** Stops the first command, and those made together with it, when it would go to another project than the one before. */
  private stopAtSwitch(caller: Caller): void {
    this.tell(caller, SWITCH_MS);
    if (caller.switched && (caller.switched.held || Date.now() < caller.switched.until)) throw new GodotConnectionError(caller.switched.text);
    caller.switched = null; // the client knows, and goes on
  }

  /**
   * Try to bind a single WebSocketServer. Resolves once 'listening' fires,
   * rejects on bind error or if neither event arrives.
   *
   * The timeout matters: sendCommand now reaches connect() on every call, so a
   * socket that never fires either event would hang the tool call forever
   * rather than merely failing startup once.
   */
  private bindWebSocketServer(port: number): Promise<WebSocketServer> {
    return new Promise<WebSocketServer>((resolve, reject) => {
      const wss = new WebSocketServer({
        port,
        host: "127.0.0.1",
        verifyClient: ({ req }: { req: IncomingMessage }, answer: (ok: boolean, status?: number, text?: string) => void) => {
          const why = this.noEditor(req);
          if (why && why !== this.refused) this.log(`[MCP] Refused a connection that is not from Godot: ${why}`);
          this.refused = why ?? this.refused;
          answer(!why, 403, "Forbidden");
        },
      });

      const timer = setTimeout(() => {
        wss.off("listening", onListening);
        wss.off("error", onError);
        wss.close();
        reject(
          new Error(`Bind on port ${port} did not settle within ${BIND_TIMEOUT_MS}ms`)
        );
      }, BIND_TIMEOUT_MS);

      const onError = (err: Error) => {
        clearTimeout(timer);
        wss.off("listening", onListening);
        wss.close();
        reject(err);
      };
      const onListening = () => {
        clearTimeout(timer);
        wss.off("error", onError);
        // Re-attach a runtime error handler now that the server is live.
        // Pre-bind errors fail the connect attempt; post-bind errors are logged.
        wss.on("error", (err: Error) => {
          this.log(`[MCP] WebSocket server error: ${err.message}`);
        });
        resolve(wss);
      };

      wss.once("error", onError);
      wss.once("listening", onListening);
    });
  }

  /**
   * Why a connection cannot be an editor's, or null. A browser reaches this
   * address, too, but it always says which page a connection comes from. Godot
   * says nothing like that, and dials 127.0.0.1 under this name.
   */
  private noEditor({ headers }: IncomingMessage): string | null {
    if (headers.origin !== undefined) return `it came from a web page (${JSON.stringify(headers.origin.slice(0, 200))}).`;
    if (!isLocalUrl(`http://${headers.host}`)) return `it asked for ${JSON.stringify(String(headers.host).slice(0, 200))}, which is not this computer.`;
    return null;
  }

  private attachConnectionHandler(wss: WebSocketServer): void {
    wss.on("connection", (ws: WebSocket) => {
      this.log("[MCP] Godot editor connected");

      // Enable OS-level TCP keepalive so half-open sockets surface faster
      // than the Windows default (~2 hours). Application-level heartbeat
      // below is still the primary detection mechanism.
      const sock = (ws as unknown as { _socket?: { setKeepAlive?: (enable: boolean, initialDelay: number) => void } })._socket;
      sock?.setKeepAlive?.(true, TCP_KEEPALIVE_DELAY_MS);

      const editor: Editor = { ws, since: Date.now(), asked: 0 };
      this.editors.set(ws, editor);

      ws.on("message", (data: Buffer) => {
        this.handleMessage(editor, data.toString());
      });

      ws.on("close", () => {
        this.log("[MCP] Godot editor disconnected");
        this.editors.delete(ws);
        if (editor.project !== undefined) this.gone = [...this.gone.slice(-9), { editor, at: Date.now() }];
        this.rejectPending(new ConnectionLostError("Godot disconnected"), ws);
        if (this.client === ws) {
          this.client = null;
          this.leftAt = Date.now();
          this.stopHeartbeat();
        }
        if (!this.shutDown) this.choose(); // another one may have waited for it
      });

      ws.on("error", (err: Error) => {
        this.log(`[MCP] WebSocket error: ${err.message}`);
      });

      void this.identify(editor);
    });
  }

  disconnect(): void {
    // Set before tearing anything down: a bind still in flight checks this and
    // closes its socket instead of installing it after shutdown. Without it,
    // sendCommand's lazy re-bind could also start a fresh server post-close.
    this.shutDown = true;
    this.stopHeartbeat();
    for (const ws of this.editors.keys()) ws.close(1000, "Server shutting down");
    this.client = null;
    if (this.wss) {
      unregisterPort(this.port);
      this.wss.close();
      this.wss = null;
    }
    this.rejectPending(new GodotConnectionError("Server shut down"));
  }

  isConnected(): boolean {
    return this.client?.readyState === WebSocket.OPEN;
  }

  getPort(): number {
    return this.port;
  }

  /**
   * `timeoutMs` overrides the default per-command deadline. Needed by commands
   * that legitimately run for minutes — a headless test suite, for instance —
   * which would otherwise be reported as failed while still running.
   */
  async sendCommand(
    method: string,
    params: Record<string, unknown> = {},
    timeoutMs: number = COMMAND_TIMEOUT_MS,
    caller: Caller = this.caller
  ): Promise<unknown> {
    const meant = caller.last ?? (this.isConnected() ? null : this.lastEditor);
    if (!this.isConnected()) {
      await this.ensureConnected();
    }
    if (!this.isConnected()) {
      throw new GodotConnectionError(this.disconnectedReason());
    }
    this.stopAtSwitch(caller);
    // While this one waited, another call may have heard of the change.
    if (meant && !sameProject(meant.project!, caller.last!.project!)) {
      throw new GodotConnectionError(`This command was meant for ${told(meant)}, but the editor that is connected now has ${told(caller.last!)}. Nothing was sent to it.`);
    }
    return this.request(this.client!, method, params, timeoutMs + checkpointTimeMs(method), caller.id);
  }

  private async request(ws: WebSocket, method: string, params: Record<string, unknown>, timeoutMs: number, client?: string): Promise<unknown> {
    const id = randomUUID();
    const request: JsonRpcRequest = {
      jsonrpc: "2.0",
      method,
      params,
      id,
      client,
    };

    // Serialize before registering the request, so a payload that cannot be
    // encoded fails immediately instead of leaving a pending entry and a live
    // timer behind to expire as a bogus timeout.
    let payload: string;
    try {
      payload = JSON.stringify(request);
    } catch (err) {
      throw new GodotConnectionError(
        `Could not serialize parameters for ${method}: ${(err as Error).message}`
      );
    }

    return new Promise<unknown>((resolve, reject) => {
      const timer = setTimeout(() => {
        this.pendingRequests.delete(id);
        reject(new TimeoutError(method, timeoutMs));
      }, timeoutMs);

      const sentAt = Date.now();
      const editor = this.editors.get(ws);

      const fail = (err: Error) => {
        clearTimeout(timer);
        this.pendingRequests.delete(id);
        reject(err);
      };

      this.pendingRequests.set(id, {
        resolve: resolve as (value: JsonRpcResponse) => void,
        reject: (err) => {
          if (!(err instanceof ConnectionLostError)) return reject(err);
          const unseen = editor?.unanswered !== undefined && editor.unanswered < sentAt;
          reject(err.about(method, READ_ONLY_TOOLS.has(method), unseen ? "no" : "unknown"));
        },
        timer,
        ws,
      });

      // Report a send failure as such. Without the callback an async write
      // error is swallowed and the caller waits out the full timeout, which
      // reads as "Godot is slow" rather than "the message never left".
      ws.send(payload, (err?: Error) => {
        if (err) {
          fail(
            new GodotConnectionError(
              `Failed to send ${method} to Godot: ${err.message}`
            )
          );
        }
      });
    });
  }

  /**
   * Token the editor may demand before accepting commands. Optional and off by
   * default: when the editor does not ask, none of this runs.
   */
  private resolveAuthToken(): string | null {
    const inline = process.env.GODOT_MCP_TOKEN;
    if (inline && inline.trim()) return inline.trim();
    const file = process.env.GODOT_MCP_TOKEN_FILE;
    if (file) {
      try {
        return readFileSync(file, "utf-8").trim();
      } catch (err) {
        this.log(`[MCP] Could not read GODOT_MCP_TOKEN_FILE: ${(err as Error).message}`);
      }
    }
    return null;
  }

  private sendAuth(ws: WebSocket): void {
    const token = this.resolveAuthToken();
    if (!token) {
      this.log(
        "[MCP] The editor requires a connection token, but neither GODOT_MCP_TOKEN nor GODOT_MCP_TOKEN_FILE is set. " +
        "The token is in the project's user://mcp_auth_token — see SECURITY.md."
      );
      return;
    }
    ws.send(JSON.stringify({
      jsonrpc: "2.0",
      method: "auth",
      params: { token },
      id: randomUUID(),
    }));
  }

  private handleMessage(editor: Editor, data: string): void {
    const { ws } = editor;
    const parsed = parseGodotMessage(data);
    if (!parsed.ok) {
      this.log(`[MCP] Failed to parse message from Godot: ${data.slice(0, 500)}`);
      // Dropping the message silently left the caller waiting for its whole
      // timeout (issue #51). When the id can still be read, fail that call now.
      if (parsed.id) {
        const pending = this.pendingRequests.get(parsed.id);
        if (pending) {
          clearTimeout(pending.timer);
          this.pendingRequests.delete(parsed.id);
          pending.reject(
            new GodotCommandError(
              -32700,
              `The editor sent a response the server could not parse as JSON: ${parsed.reason}`,
              { preview: data.slice(0, 300) }
            )
          );
        }
      }
      return;
    }
    const msg = parsed.value as JsonRpcResponse;

    // The editor asks for a token only when its owner opted in.
    if ((msg as unknown as { method?: string }).method === "auth_required") {
      this.sendAuth(ws);
      // The question that went out before was refused.
      if (this.resolveAuthToken()) void this.identify(editor);
      return;
    }

    const method = (msg as unknown as { method?: string }).method;
    if (method === "pong") {
      editor.unanswered = undefined;
      if (ws === this.client) this.lastPongAt = Date.now();
      return;
    }

    // Godot may also send unsolicited pings — reply so its inactivity timer resets
    if (method === "ping") {
      if (ws === this.client) this.lastPongAt = Date.now();
      if (ws.readyState === WebSocket.OPEN) {
        ws.send(JSON.stringify({ jsonrpc: "2.0", method: "pong", params: {} }));
      }
      return;
    }

    if (!msg.id) return;

    const pending = this.pendingRequests.get(msg.id);
    if (!pending) return;

    clearTimeout(pending.timer);
    this.pendingRequests.delete(msg.id);

    if (msg.error) {
      pending.reject(
        new GodotCommandError(
          msg.error.code,
          msg.error.message,
          msg.error.data
        )
      );
    } else {
      pending.resolve(msg.result as unknown as JsonRpcResponse);
    }
  }

  /** Fails what was sent to this editor, or to all. */
  private rejectPending(error: Error, ws?: WebSocket): void {
    for (const [id, pending] of this.pendingRequests) {
      if (ws && pending.ws !== ws) continue;
      clearTimeout(pending.timer);
      this.pendingRequests.delete(id);
      pending.reject(error);
    }
  }

  private startHeartbeat(): void {
    this.stopHeartbeat();
    this.heartbeatTimer = setInterval(() => {
      if (!this.isConnected()) return;

      // If Godot has been silent for too long, the socket is likely half-open.
      // terminate() forcibly destroys the TCP socket (vs close() which waits
      // for a FIN ack that will never arrive on a dead link).
      if (Date.now() - this.lastPongAt > HEARTBEAT_TIMEOUT_MS) {
        this.log(
          `[MCP] Heartbeat timeout (no pong for ${HEARTBEAT_TIMEOUT_MS}ms) — terminating dead connection`
        );
        this.rejectPending(new ConnectionLostError(`The connection to Godot was lost (no sign of the editor for ${HEARTBEAT_TIMEOUT_MS / 1000} s)`), this.client!);
        this.client!.terminate(); // "close" does the rest
        return;
      }

      const editor = this.editors.get(this.client!);
      if (editor) editor.unanswered ??= Date.now();
      this.client!.send(
        JSON.stringify({ jsonrpc: "2.0", method: "ping", params: {} })
      );
    }, HEARTBEAT_INTERVAL_MS);
  }

  private stopHeartbeat(): void {
    if (this.heartbeatTimer) {
      clearInterval(this.heartbeatTimer);
      this.heartbeatTimer = null;
    }
  }
}
