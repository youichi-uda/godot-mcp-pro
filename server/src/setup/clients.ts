import { existsSync, readFileSync, realpathSync } from "fs";
import { homedir } from "os";
import { basename, dirname, isAbsolute, join, resolve } from "path";
import * as jsonc from "jsonc-parser";
import { parse as parseToml } from "smol-toml";
import { keepCommand } from "./node.js";

/**
 * AI clients setup can register the server with, and how to edit each one's
 * config file without touching anything else in it: JSON is edited in place
 * (comments, order and indentation survive), TOML by replacing or appending
 * our own table. The result is parsed again and compared before it is
 * written; a file that cannot be parsed is never overwritten.
 *
 * Paths follow the vendors' docs as of December 2026.
 */

export const SERVER_KEY = "godot-mcp-pro";

export type Scope = "project" | "user";

export interface ClientTarget {
  /** Value for --client. */
  id: string;
  label: string;
  scope: Scope;
  format: "json" | "toml";
  path: string;
  /** Keys that lead to the table of servers. */
  root: string[];
  /** "command": ["node", "x.js"] instead of "command" + "args". */
  commandArray?: boolean;
  /** Name of the environment table ("env" unless stated). */
  envKey?: string;
  /** Extra fields a new entry gets. Existing entries are left as they are. */
  extra?: Record<string, unknown>;
  /** Only used when it already holds our entry (superseded location). */
  legacy?: boolean;
  /** The folder that relative paths start from; clientTargets() fills it in. */
  base?: string;
  note?: string;
}

function appData(): string {
  return process.env.APPDATA ?? join(homedir(), "AppData", "Roaming");
}

export function codexHome(): string {
  return process.env.CODEX_HOME || join(homedir(), ".codex");
}

function claudeDesktopConfig(): string {
  if (process.platform === "win32") return join(appData(), "Claude", "claude_desktop_config.json");
  if (process.platform === "darwin") {
    return join(homedir(), "Library", "Application Support", "Claude", "claude_desktop_config.json");
  }
  return join(homedir(), ".config", "Claude", "claude_desktop_config.json");
}

export function clientTargets(projectDir: string): ClientTarget[] {
  return allTargets(projectDir).map((t) => ({ ...t, base: t.scope === "project" ? projectDir : homedir() }));
}

function allTargets(projectDir: string): ClientTarget[] {
  const p = (...parts: string[]) => join(projectDir, ...parts);
  const home = homedir();
  const servers = ["mcpServers"];
  return [
    {
      id: "claude-code", label: "Claude Code", scope: "project", format: "json",
      path: p(".mcp.json"), root: servers,
      note: "Claude Code asks once whether to trust the project's .mcp.json.",
    },
    {
      id: "codex", label: "OpenAI Codex", scope: "user", format: "toml",
      path: join(codexHome(), "config.toml"), root: ["mcp_servers"],
      // Codex gives a tool call 60 s by default; a replay or an export can take longer.
      extra: { tool_timeout_sec: 600 },
    },
    {
      id: "claude-desktop", label: "Claude Desktop", scope: "user", format: "json",
      path: claudeDesktopConfig(), root: servers,
      note: "Quit Claude Desktop completely and reopen it. ",
    },
    {
      id: "cursor", label: "Cursor", scope: "project", format: "json",
      path: p(".cursor", "mcp.json"), root: servers, extra: { type: "stdio" },
    },
    {
      id: "vscode", label: "VS Code (GitHub Copilot)", scope: "project", format: "json",
      path: p(".mcp.json"), root: servers, extra: { type: "stdio", tools: ["*"] },
      note: "VS Code reads the same .mcp.json as Claude Code.",
    },
    {
      id: "antigravity", label: "Google Antigravity", scope: "project", format: "json",
      path: p(".agents", "mcp_config.json"), root: servers,
    },
    {
      id: "gemini", label: "Gemini CLI", scope: "project", format: "json",
      path: p(".gemini", "settings.json"), root: servers,
    },
    {
      id: "windsurf", label: "Windsurf / Devin Desktop", scope: "project", format: "json",
      path: p(".devin", "mcp_config.json"), root: servers,
    },
    {
      id: "junie", label: "JetBrains Junie", scope: "project", format: "json",
      path: p(".junie", "mcp", "mcp.json"), root: servers,
    },
    {
      id: "opencode", label: "OpenCode", scope: "project", format: "json",
      path: existsSync(p("opencode.jsonc")) ? p("opencode.jsonc") : p("opencode.json"),
      // The v1 shape: OpenCode v2 still reads it, v1 cannot read the v2 one.
      root: ["mcp"], commandArray: true, envKey: "environment",
      extra: { type: "local", enabled: true },
    },
    {
      id: "cline", label: "Cline", scope: "user", format: "json",
      path: process.env.CLINE_MCP_SETTINGS_PATH ||
        join(home, ".cline", "data", "settings", "cline_mcp_settings.json"),
      root: servers,
    },
    // Where earlier versions of this setup, the README or the clients
    // themselves kept the entry. Updated when present, never created.
    {
      id: "vscode", label: "VS Code (.vscode/mcp.json)", scope: "project", format: "json",
      path: p(".vscode", "mcp.json"), root: ["servers"], legacy: true,
    },
    {
      id: "windsurf", label: "Windsurf (old location)", scope: "user", format: "json",
      path: join(home, ".codeium", "windsurf", "mcp_config.json"), root: servers, legacy: true,
    },
    {
      id: "windsurf", label: "Windsurf (project, old location)", scope: "project", format: "json",
      path: p(".windsurf", "mcp.json"), root: servers, legacy: true,
    },
    {
      id: "cursor", label: "Cursor (user)", scope: "user", format: "json",
      path: join(home, ".cursor", "mcp.json"), root: servers, legacy: true,
    },
    {
      id: "codex", label: "OpenAI Codex (project)", scope: "project", format: "toml",
      path: p(".codex", "config.toml"), root: ["mcp_servers"], legacy: true,
    },
    {
      id: "antigravity", label: "Google Antigravity (user)", scope: "user", format: "json",
      path: join(home, ".gemini", "config", "mcp_config.json"), root: servers, legacy: true,
    },
    {
      id: "opencode", label: "OpenCode (user)", scope: "user", format: "json",
      path: join(home, ".config", "opencode", "opencode.json"),
      root: ["mcp"], commandArray: true, envKey: "environment", legacy: true,
    },
  ];
}

export const CLIENT_IDS = [...new Set(clientTargets(".").map((t) => t.id))];

/** Is the client likely used on this machine / in this project? */
export function looksInstalled(target: ClientTarget, projectDir: string): boolean {
  const home = homedir();
  const any = (...paths: string[]) => paths.some((x) => existsSync(x));
  switch (target.id) {
    case "claude-code": return any(target.path, join(home, ".claude"), join(home, ".claude.json"));
    case "codex": return any(codexHome());
    case "claude-desktop": return any(dirname(target.path));
    case "cursor": return any(join(projectDir, ".cursor"), join(home, ".cursor"));
    case "vscode": return any(join(projectDir, ".vscode"), join(home, ".copilot"));
    case "antigravity": return any(join(projectDir, ".agents"), join(home, ".gemini", "config"));
    case "gemini": return any(join(projectDir, ".gemini"), join(home, ".gemini", "settings.json"));
    case "windsurf": return any(join(projectDir, ".devin"), join(home, ".codeium", "windsurf"), join(home, ".config", "devin"));
    case "junie": return any(join(projectDir, ".junie"), join(home, ".junie"));
    case "opencode": return any(target.path, join(home, ".config", "opencode"));
    case "cline": return any(join(home, ".cline"));
    default: return false;
  }
}

// ── Entries ──────────────────────────────────────────────────────────────────

export interface ServerEntry {
  key: string;
  raw: Record<string, unknown>;
  command: string;
  args: string[];
  env: Record<string, string>;
  /** The index.js the entry starts, as written. */
  script: string | null;
}

const isRecord = (v: unknown): v is Record<string, unknown> =>
  typeof v === "object" && v !== null && !Array.isArray(v);

function toEntry(key: string, raw: Record<string, unknown>, target: ClientTarget): ServerEntry {
  const list = (v: unknown): string[] => (Array.isArray(v) ? v.map(String) : []);
  const whole = Array.isArray(raw.command)
    ? list(raw.command)
    : [String(raw.command ?? ""), ...list(raw.args)];
  const env: Record<string, string> = {};
  const rawEnv = raw[target.envKey ?? "env"];
  if (isRecord(rawEnv)) for (const [k, v] of Object.entries(rawEnv)) env[k] = String(v);
  const args = whole.slice(1);
  return {
    key, raw, command: whole[0] ?? "", args, env,
    script: args.find((a) => /(^|[\\/])index\.m?js$/.test(a)) ?? null,
  };
}

/** The name in the package.json of the server that a script belongs to. */
function packageName(script: string): string | null {
  try {
    const file = existsSync(script) ? realpathSync(script) : script; // it may be a link, or not be built now
    return JSON.parse(readFileSync(join(dirname(file), "..", "package.json"), "utf8")).name ?? null;
  } catch {
    return null;
  }
}

/**
 * Does this entry start the full version? It does everything that this edition
 * does, so setup leaves it alone. "unknown": only the client can say what it
 * starts (a path with variables, a command of the user's own), so it may be.
 * (The other way round, the setup of the full version takes over the entry of
 * this one.)
 */
export function isFullVersion(entry: ServerEntry, target: ClientTarget, projectDir: string): boolean | "unknown" {
  if (typeof entry.raw.url === "string" && entry.command === "") return false; // starts nothing
  const script = resolveScript(entry, target, projectDir);
  if (script === null) return "unknown";
  const name = packageName(script);
  if (name === "godot-mcp-pro") return true;
  if (name === "godot-mcp-pro-free") return false;
  // Something else is there. Or nothing: then a relative path may still be right for the client.
  return existsSync(script) || !isAbsolute(entry.script ?? "") ? "unknown" : false;
}

/** Does this entry start a copy of Godot MCP Pro, of either edition, whatever it is called? */
export function isOurs(entry: ServerEntry, target: ClientTarget): boolean {
  if (entry.key === SERVER_KEY) return true;
  if (!entry.script) return false;
  if (/godot[-_ ]?mcp[-_ ]?pro/i.test(entry.script)) return true;
  // From the folder of the client, never from the one this setup runs in.
  const script = isAbsolute(entry.script) ? entry.script : target.base ? resolveScript(entry, target, target.base) : null;
  return script !== null && /^godot-mcp-pro(-free)?$/.test(packageName(script) ?? "");
}

export class ConfigProblem extends Error {}

const stripBom = (text: string) => (text.charCodeAt(0) === 0xfeff ? text.slice(1) : text);

function parseConfig(text: string, target: ClientTarget): Record<string, unknown> {
  const body = stripBom(text);
  if (body.trim() === "") return {};
  if (target.format === "toml") {
    try {
      return parseToml(body) as Record<string, unknown>;
    } catch (err) {
      throw new ConfigProblem(`not valid TOML: ${(err as Error).message.split("\n")[0]}`);
    }
  }
  const errors: jsonc.ParseError[] = [];
  const value: unknown = jsonc.parse(body, errors, { allowTrailingComma: true });
  if (errors.length > 0) {
    const e = errors[0];
    const before = body.slice(0, e.offset).split("\n");
    throw new ConfigProblem(
      `not valid JSON: ${jsonc.printParseErrorCode(e.error)} at line ${before.length}, column ${before[before.length - 1].length + 1}`
    );
  }
  if (!isRecord(value)) throw new ConfigProblem("the top level is not an object");
  return value;
}

function serverTable(config: Record<string, unknown>, target: ClientTarget): Record<string, unknown> {
  let at: unknown = config;
  for (const key of target.root) {
    if (!isRecord(at) || at[key] === undefined) return {};
    at = at[key];
  }
  if (!isRecord(at)) throw new ConfigProblem(`"${target.root.join(".")}" is not a table of servers`);
  return at;
}

export interface ConfigState {
  exists: boolean;
  /** Why the file cannot be edited, if so. */
  problem?: string;
  /** Our entries in it (normally none or one). */
  entries: ServerEntry[];
}

export function readConfig(target: ClientTarget): ConfigState {
  if (!existsSync(target.path)) return { exists: false, entries: [] };
  try {
    const table = serverTable(parseConfig(readFileSync(target.path, "utf8"), target), target);
    const entries = Object.entries(table)
      .filter((kv): kv is [string, Record<string, unknown>] => isRecord(kv[1]))
      .map(([key, raw]) => toEntry(key, raw, target))
      .filter((e) => isOurs(e, target));
    return { exists: true, entries };
  } catch (err) {
    return { exists: true, problem: (err as Error).message, entries: [] };
  }
}

/** The args with our script path applied; everything else kept. */
export function mergeArgs(args: string[], script: string): string[] {
  const i = args.findIndex((a) => /(^|[\\/])index\.m?js$/.test(a));
  return i < 0 ? [script, ...args] : args.map((a, n) => (n === i ? script : a));
}

export interface EntryRequest {
  script: string;
  /** What starts the script: "node", or the path of one. */
  node: string;
  /** The Godot project: where the client starts it. */
  cwd?: string;
  /** Remove a pinned GODOT_MCP_PORT from the entry. */
  unpinPort?: boolean;
}

function wantedEntry(
  target: ClientTarget, existing: ServerEntry | undefined, req: EntryRequest
): Record<string, unknown> {
  const command = keepCommand(existing?.command, req.node, req.cwd);
  const args = mergeArgs(existing?.args ?? [], req.script);
  const entry: Record<string, unknown> = existing ? { ...existing.raw } : { ...(target.extra ?? {}) };
  if (target.commandArray || Array.isArray(existing?.raw.command)) {
    entry.command = [command, ...args];
  } else {
    entry.command = command;
    entry.args = args;
  }
  const envKey = target.envKey ?? "env";
  if (req.unpinPort && isRecord(entry[envKey])) {
    const env = { ...(entry[envKey] as Record<string, unknown>) };
    delete env.GODOT_MCP_PORT;
    if (Object.keys(env).length > 0) entry[envKey] = env;
    else delete entry[envKey];
  }
  return entry;
}

const sameJson = (a: unknown, b: unknown): boolean => canonical(a) === canonical(b);
function canonical(v: unknown): string {
  if (Array.isArray(v)) return `[${v.map(canonical).join(",")}]`;
  if (isRecord(v)) {
    return `{${Object.keys(v).sort().map((k) => `${JSON.stringify(k)}:${canonical(v[k])}`).join(",")}}`;
  }
  return typeof v === "bigint" ? String(v) : JSON.stringify(v) ?? "null";
}

/** The config minus our entry, to prove that nothing else changed. */
function without(config: Record<string, unknown>, target: ClientTarget, key: string): unknown {
  const copy = structuredClone(config);
  let at: Record<string, unknown> = copy;
  const trail: Array<[Record<string, unknown>, string]> = [];
  for (const k of target.root) {
    if (!isRecord(at[k])) return copy;
    trail.push([at, k]);
    at = at[k] as Record<string, unknown>;
  }
  delete at[key];
  // A server table that only held us counts as absent.
  for (const [parent, k] of trail.reverse()) {
    if (Object.keys(parent[k] as object).length === 0) delete parent[k];
  }
  return copy;
}

export interface ConfigEdit {
  before: string;
  after: string;
  key: string;
  changed: boolean;
  created: boolean;
}

/**
 * The file's new text with our entry added or updated. Throws ConfigProblem
 * when the file cannot be edited safely.
 */
export function planConfig(target: ClientTarget, req: EntryRequest): ConfigEdit {
  const exists = existsSync(target.path);
  const before = exists ? readFileSync(target.path, "utf8") : "";
  const config = parseConfig(before, target);
  const table = serverTable(config, target);
  const ours = Object.entries(table)
    .filter((kv): kv is [string, Record<string, unknown>] => isRecord(kv[1]))
    .map(([key, raw]) => toEntry(key, raw, target))
    .filter((e) => isOurs(e, target));
  const existing = ours.find((e) => e.key === SERVER_KEY) ?? ours[0];
  const key = existing?.key ?? SERVER_KEY;
  // The user runs the server with --http and connects by URL: that entry
  // starts nothing, so there is no path to update.
  if (existing && typeof existing.raw.url === "string" && existing.command === "") {
    return { before, after: before, key, changed: false, created: false };
  }
  const entry = wantedEntry(target, existing, req);
  if (existing && sameJson(existing.raw, entry)) {
    return { before, after: before, key, changed: false, created: false };
  }
  const after =
    target.format === "toml" ? editToml(before, target, key, entry) : editJson(before, target, key, entry);

  const check = parseConfig(after, target);
  if (!sameJson(serverTable(check, target)[key], entry)) {
    throw new ConfigProblem("the edited text does not read back as intended; the file was left alone");
  }
  if (!sameJson(without(check, target, key), without(config, target, key))) {
    throw new ConfigProblem("the edit would have changed other settings; the file was left alone");
  }
  return { before, after, key, changed: true, created: !exists };
}

function editJson(before: string, target: ClientTarget, key: string, entry: unknown): string {
  const bom = before.length !== stripBom(before).length ? "﻿" : "";
  let body = stripBom(before);
  const fresh = body.trim() === "";
  if (fresh) body = "{}";
  const eol = body.includes("\r\n") ? "\r\n" : "\n";
  const indent = /^([ \t]+)\S/m.exec(body)?.[1] ?? "  ";
  const tabs = indent.startsWith("\t");
  const edits = jsonc.modify(body, [...target.root, key], entry, {
    formattingOptions: { insertSpaces: !tabs, tabSize: tabs ? 1 : Math.min(indent.length, 8), eol },
  });
  const text = jsonc.applyEdits(body, edits);
  return bom + (fresh && !text.endsWith(eol) ? text + eol : text);
}

const tomlString = (s: string) => JSON.stringify(s).replace(/\u007f/g, "\\u007f");
const tomlKey = (k: string) => (/^[A-Za-z0-9_-]+$/.test(k) ? k : tomlString(k));
function tomlValue(v: unknown): string {
  if (typeof v === "string") return tomlString(v);
  if (typeof v === "number" || typeof v === "boolean" || typeof v === "bigint") return String(v);
  if (Array.isArray(v)) return `[${v.map(tomlValue).join(", ")}]`;
  if (isRecord(v)) {
    return `{ ${Object.entries(v).map(([k, x]) => `${tomlKey(k)} = ${tomlValue(x)}`).join(", ")} }`;
  }
  throw new ConfigProblem(`cannot write a ${typeof v} value to TOML`);
}

/** Header path of a "[a.b.\"c d\"]" line, or null. */
function tomlHeader(line: string): string[] | null {
  const m = /^\s*\[([^[\]].*?)\]\s*(#.*)?$/.exec(line);
  if (!m) return null;
  const parts = [...m[1].matchAll(/\s*(?:"((?:[^"\\]|\\.)*)"|'([^']*)'|([A-Za-z0-9_-]+))\s*(?:\.|$)/g)];
  return parts.map((x) => x[1] ?? x[2] ?? x[3]);
}

function editToml(before: string, target: ClientTarget, key: string, entry: Record<string, unknown>): string {
  const eol = before.includes("\r\n") ? "\r\n" : "\n";
  const lines = before.split(/\r?\n/);
  const path = [...target.root, key];
  const isSelf = (h: string[] | null) => !!h && h.length === path.length && path.every((p, i) => h[i] === p);
  const start = lines.findIndex((l) => isSelf(tomlHeader(l)));
  if (start < 0) {
    if (Object.keys(serverTable(parseConfig(before, target), target)).includes(key)) {
      throw new ConfigProblem(
        `[${path.map(tomlKey).join(".")}] is written in a form setup does not edit (inline or dotted)`
      );
    }
    const block = [`[${path.map(tomlKey).join(".")}]`];
    for (const [k, v] of Object.entries(entry)) block.push(`${tomlKey(k)} = ${tomlValue(v)}`);
    const body = before.replace(/\s*$/, "");
    return `${body}${body === "" ? "" : eol + eol}${block.join(eol)}${eol}`;
  }
  // Replace only the keys that differ, one line each, inside our own table.
  let end = lines.findIndex((l, i) => i > start && /^\s*\[/.test(l) && tomlHeader(l) !== null);
  if (end < 0) end = lines.length;
  const current = serverTable(parseConfig(before, target), target)[key] as Record<string, unknown>;
  const next = [...lines];
  for (const [k, v] of Object.entries(entry)) {
    if (sameJson(current[k], v)) continue;
    const at = next.findIndex(
      (l, i) => i > start && i < end && new RegExp(`^\\s*(?:${k}|"${k}")\\s*=`).test(l)
    );
    if (at < 0) {
      next.splice(start + 1, 0, `${tomlKey(k)} = ${tomlValue(v)}`);
      end++;
      continue;
    }
    // An array may span lines: extend until the value parses on its own.
    let last = at;
    while (last < end) {
      try {
        parseToml(next.slice(at, last + 1).join("\n"));
        break;
      } catch {
        last++;
      }
    }
    if (last >= end) throw new ConfigProblem(`could not find the end of "${k}" in our table`);
    next.splice(at, last - at + 1, `${tomlKey(k)} = ${tomlValue(v)}`);
    end -= last - at;
  }
  if (isRecord(current.env) && entry.env === undefined) {
    throw new ConfigProblem("remove GODOT_MCP_PORT from the env table by hand");
  }
  return next.join(eol);
}

/** What to paste by hand when a file cannot be edited. */
export function snippet(target: ClientTarget, req: EntryRequest): string {
  const entry = wantedEntry(target, undefined, req);
  if (target.format === "toml") {
    return editToml("", target, SERVER_KEY, entry).trimEnd();
  }
  let value: unknown = { [SERVER_KEY]: entry };
  for (const k of [...target.root].reverse()) value = { [k]: value };
  return JSON.stringify(value, null, 2);
}

/** The folder in which the client starts an entry. */
export function startFolder(entry: ServerEntry, target: ClientTarget, projectDir: string): string {
  const cwd = entry.raw.cwd;
  if (typeof cwd !== "string" || /\$\{|^~/.test(cwd)) return projectDir;
  return resolve(target.scope === "project" ? projectDir : homedir(), cwd);
}

/** Resolve the script an entry starts, the way the client would. */
export function resolveScript(entry: ServerEntry, target: ClientTarget, projectDir: string): string | null {
  if (!entry.script) return null;
  if (/\$\{|^~/.test(entry.script)) return null; // client-side variables
  const base = target.scope === "project" ? projectDir : homedir();
  const cwd = entry.raw.cwd;
  if (typeof cwd !== "string" || isAbsolute(entry.script)) return resolve(base, entry.script);
  return /\$\{|^~/.test(cwd) ? null : resolve(base, cwd, entry.script);
}

export const shortPath = (p: string, projectDir: string): string => {
  const rel = resolve(p).startsWith(resolve(projectDir)) ? resolve(p).slice(resolve(projectDir).length + 1) : "";
  return rel !== "" ? rel : p.startsWith(homedir()) ? join("~", p.slice(homedir().length)) : p || basename(p);
};
