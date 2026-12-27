import { execFileSync } from "child_process";
import {
  copyFileSync,
  existsSync,
  lstatSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  realpathSync,
  renameSync,
  statSync,
} from "fs";
import { homedir } from "os";
import { basename, dirname, isAbsolute, join, resolve } from "path";
import { normalizeProjectDir, sameProject } from "../utils/port-registry.js";
import { Journal, contentOf, isFolder, removeAside, removePath, setAside } from "./journal.js";

/** Everything setup does inside a Godot project: find it, copy the plugin, enable it. */

export const PLUGIN_CFG = "res://addons/godot_mcp/plugin.cfg";

/** Accepts a project folder or its project.godot; null when there is none. */
export function asProjectDir(path: string): string | null {
  let dir = resolve(path.trim().replace(/^"(.*)"$/, "$1"));
  if (basename(dir).toLowerCase() === "project.godot") dir = dirname(dir);
  return existsSync(join(dir, "project.godot")) ? dir : null;
}

/** The project the current folder belongs to, if any. */
export function findProjectUpwards(from: string): string | null {
  let dir = resolve(from);
  for (;;) {
    if (existsSync(join(dir, "project.godot"))) return dir;
    const parent = dirname(dir);
    if (parent === dir) return null;
    dir = parent;
  }
}

/** Folder where Godot keeps projects.cfg (the Project Manager's list). */
function godotDataDir(): string {
  const home = homedir();
  if (process.platform === "win32") {
    return join(process.env.APPDATA ?? join(home, "AppData", "Roaming"), "Godot");
  }
  if (process.platform === "darwin") return join(home, "Library", "Application Support", "Godot");
  return join(process.env.XDG_DATA_HOME ?? join(home, ".local", "share"), "godot");
}

/** Projects known to Godot's Project Manager, most recently changed first. */
export function knownProjects(limit = 9): string[] {
  let text: string;
  try {
    text = readFileSync(join(godotDataDir(), "projects.cfg"), "utf8");
  } catch {
    return [];
  }
  const found: Array<{ dir: string; mtime: number }> = [];
  for (const line of text.split(/\r?\n/)) {
    const m = /^\[(.+)\]$/.exec(line.trim());
    if (!m) continue;
    try {
      found.push({ dir: resolve(m[1]), mtime: statSync(join(m[1], "project.godot")).mtimeMs });
    } catch {
      // moved or deleted project
    }
  }
  return found
    .sort((a, b) => b.mtime - a.mtime)
    .slice(0, limit)
    .map((p) => p.dir);
}

export interface ProjectState {
  dir: string;
  name: string;
  /** Plugin version in the project, null when it is not installed. */
  pluginVersion: string | null;
  pluginEnabled: boolean;
  /** addons/godot_mcp is a link (e.g. to a checkout): setup leaves it alone. */
  pluginIsLink: boolean;
  /** Leftover "[editor_plugins]" entry without the files, and the like. */
  allowedPorts: string;
  requireToken: boolean;
  features: string[];
}

export function pluginVersionIn(addonDir: string): string | null {
  try {
    const m = /^version\s*=\s*"([^"]*)"/m.exec(readFileSync(join(addonDir, "plugin.cfg"), "utf8"));
    return m ? m[1] : "unknown";
  } catch {
    return null;
  }
}

/**
 * Files of the package that are missing or different in the project. Line
 * endings do not count (Git may change them), nor do files that were added.
 */
export function pluginDifferences(source: string, addonDir: string): { missing: string[]; changed: string[] } {
  const out = { missing: [] as string[], changed: [] as string[] };
  const text = (p: string) => readFileSync(p, "latin1").replace(/\r\n/g, "\n");
  for (const [name, path] of contentOf(source)) {
    if (/\.(uid|import)$/.test(name)) continue;
    const there = join(addonDir, name);
    if (!existsSync(there)) {
      out.missing.push(name);
      continue;
    }
    let same = false;
    try {
      same = text(path) === text(there);
    } catch {
      // a folder of that name, or not readable: not what the package has
    }
    if (!same) out.changed.push(name);
  }
  return out;
}

/** Body of one [section] of a project.godot, as [start, end) offsets; null when absent. */
function sectionRange(text: string, name: string): [number, number] | null {
  const head = new RegExp(`^\\[${name}\\][ \\t]*\\r?$`, "m").exec(text);
  if (!head) return null;
  const start = head.index + head[0].length;
  // Multi-line values (input events) never start a line with "[name]".
  const next = /^\[[A-Za-z0-9_./-]+\][ \t]*\r?$/m.exec(text.slice(start));
  return [start, next ? start + next.index : text.length];
}

function projectValue(text: string, section: string, key: string): string | null {
  const range = sectionRange(text, section);
  if (!range) return null;
  const escaped = key.replace(/[.*+?^${}()|[\]\\/]/g, "\\$&");
  const m = new RegExp(`^${escaped}[ \\t]*=[ \\t]*(.*?)\\r?$`, "m").exec(text.slice(...range));
  return m ? m[1] : null;
}

/** What the plugin makes of allowed_ports (_parse_ports in websocket_server.gd). */
export function parseAllowedPorts(value: string): { ports: number[]; ignored: string[] } {
  const ports = new Set<number>();
  const ignored: string[] = [];
  for (const item of value.split(/[,; ]/).map((part) => part.trim()).filter(Boolean)) {
    const port = /^[+-]?\d+$/.test(item) ? Number(item) : NaN;
    if (port >= 1 && port <= 65535) ports.add(port);
    else ignored.push(item);
  }
  return { ports: [...ports], ignored };
}

const unquote = (v: string | null): string => {
  const m = /^"(.*)"$/.exec(v ?? "");
  return m ? m[1].replace(/\\(["\\])/g, "$1") : "";
};

/** A setting that the plugin reads with str(): allowed_ports=6591 counts like allowed_ports="6591". */
const asText = (v: string | null): string => (v === null || v === "null" ? "" : v.startsWith('"') ? unquote(v) : v);

export function readProject(dir: string): ProjectState {
  const text = readFileSync(join(dir, "project.godot"), "utf8");
  const addon = join(dir, "addons", "godot_mcp");
  let link = false;
  for (const p of [addon, dirname(addon)]) {
    try {
      link = link || lstatSync(p).isSymbolicLink();
    } catch {
      // not there
    }
  }
  return {
    dir,
    name: unquote(projectValue(text, "application", "config/name")) || basename(dir),
    pluginVersion: pluginVersionIn(addon),
    pluginEnabled: (projectValue(text, "editor_plugins", "enabled") ?? "").includes(`"${PLUGIN_CFG}"`),
    pluginIsLink: link,
    allowedPorts: asText(projectValue(text, "godot_mcp_pro", "allowed_ports")),
    requireToken: projectValue(text, "godot_mcp_pro", "require_connection_token") === "true",
    features: [...(projectValue(text, "application", "config/features") ?? "").matchAll(/"([^"]*)"/g)].map(
      (m) => m[1]
    ),
  };
}

// The quoted paths of an array. A path may hold commas and brackets itself:
// "res://addons/Puzzle (Pro)/plugin.cfg".
const ENABLED = /^(enabled[ \t]*=[ \t]*(?:PackedStringArray|PoolStringArray)\()((?:\s*"(?:[^"\\]|\\.)*"\s*,?)*\s*)\)/m;

/** project.godot text with the plugin enabled; the rest stays byte for byte. */
export function enablePluginInText(text: string): string {
  const eol = text.includes("\r\n") ? "\r\n" : "\n";
  const range = sectionRange(text, "editor_plugins");
  if (!range) {
    const gap = text.length === 0 || /\r?\n\r?\n$/.test(text) ? "" : /\n$/.test(text) ? eol : eol + eol;
    return `${text}${gap}[editor_plugins]${eol}${eol}enabled=PackedStringArray("${PLUGIN_CFG}")${eol}`;
  }
  const [start, end] = range;
  const body = text.slice(start, end);
  const m = ENABLED.exec(body);
  if (!m) {
    if (/^enabled[ \t]*=/m.test(body)) {
      throw new Error("the [editor_plugins] section of project.godot has a value setup does not understand");
    }
    return `${text.slice(0, start)}${eol}${eol}enabled=PackedStringArray("${PLUGIN_CFG}")${
      body.startsWith(eol) ? "" : eol
    }${text.slice(start)}`;
  }
  if (m[2].includes(`"${PLUGIN_CFG}"`)) return text;
  const list = m[2].trim() === "" ? `"${PLUGIN_CFG}"` : `${m[2].trimEnd().replace(/,$/, "")}, "${PLUGIN_CFG}"`;
  const at = start + m.index;
  return `${text.slice(0, at)}${m[1]}${list})${text.slice(at + m[0].length)}`;
}

/**
 * Undo for a project.godot that Godot or the user has saved since: take out
 * what setup and the plugin added, keep everything else.
 */
export function withoutPlugin(text: string, original: string): string {
  let out = text;
  if (!original.includes(`"${PLUGIN_CFG}"`)) {
    out = out.replace(
      ENABLED,
      (_all, head: string, list: string) =>
        `${head}${(list.match(/"(?:[^"\\]|\\.)*"/g) ?? []).filter((x) => x !== `"${PLUGIN_CFG}"`).join(", ")})`
    );
    // An empty list is what Godot itself would not have written.
    if (!/^\[editor_plugins\]/m.test(original)) {
      out = out.replace(/^\[editor_plugins\]\r?\n(?:\r?\n)*enabled=PackedStringArray\(\)\r?\n?(?:\r?\n)*/m, "");
    }
  }
  out = out.replace(/^(\w+)="\*?res:\/\/addons\/godot_mcp\/[^"]*"\r?\n/gm, (line, name: string) =>
    new RegExp(`^${name}=`, "m").test(original) ? line : ""
  );
  if (!/^\[autoload\]/m.test(original)) {
    out = out.replace(/^\[autoload\]\r?\n(?:\r?\n)*(?=\[|$(?![\s\S]))/m, "");
  }
  return out;
}

/** Command lines of the running Godot programs; null when the process list cannot be read. */
function godotCommandLines(): string[] | null {
  try {
    if (process.platform === "win32") {
      const out = execFileSync(
        "powershell.exe",
        [
          "-NoProfile",
          "-NonInteractive",
          "-Command",
          "[Console]::OutputEncoding=[Text.Encoding]::UTF8; Get-CimInstance Win32_Process -Filter \"Name like '%godot%'\" | ForEach-Object { $_.CommandLine }",
        ],
        { encoding: "utf8", timeout: 20000, stdio: ["ignore", "pipe", "ignore"], windowsHide: true }
      );
      return out.split(/\r?\n/);
    }
    const out = execFileSync("ps", ["-axww", "-o", "command="], {
      encoding: "utf8",
      timeout: 20000,
      stdio: ["ignore", "pipe", "ignore"],
      maxBuffer: 32 * 1024 * 1024,
    });
    return out.split("\n").filter((l) => /godot/i.test(l));
  } catch {
    return null;
  }
}

/** The project folder an editor was started with, or null for anything else, such as a running game. */
export function editorProject(commandLine: string): string | null {
  // First the program. On macOS and Linux the list also has text editors with a
  // project.godot and servers in a folder called godot-…, and ps prints paths
  // with spaces as they are.
  const program = /^\s*(?:"[^"]*godot[^"\\/]*"|[^"]*?godot[^"\\/\s]*)(?=\s|$)/i.exec(commandLine);
  if (!program) return null;
  const rest = commandLine.slice(program[0].length);
  // A double click on the file. Else a path ends at the next option.
  const file = /\s(?:"([^"]+)"|((?:[A-Za-z]:|\/)[^"]*))\s*$/.exec(rest);
  const path = file?.[1] ?? file?.[2] ?? "";
  if (/[\\/]project\.godot$/i.test(path) && (file![1] || !/\s--?[a-z]/i.test(path))) return path.replace(/[\\/]project\.godot$/i, "");
  if (!/\s(--editor|-e)(\s|$)/.test(rest)) return null;
  const option = /\s--path\s+(?:"([^"]+)"|(.+?)(?=\s+--?[A-Za-z]|\s+--\s|\s*$))/.exec(rest);
  return option ? (option[1] ?? option[2]) : null;
}

/** Other projects that are open in a Godot editor and have the plugin enabled. */
export function otherOpenProjects(dir: string): ProjectState[] {
  const found: ProjectState[] = [];
  for (const line of godotCommandLines() ?? []) {
    const open = editorProject(line);
    if (!open || !isAbsolute(open) || sameProject(open, dir) || found.some((p) => sameProject(p.dir, open))) continue;
    try {
      const project = readProject(normalizeProjectDir(open));
      if (project.pluginEnabled) found.push(project);
    } catch {
      // no project there
    }
  }
  return found;
}

/**
 * Is a Godot editor (or game) running on this project? "unknown" when the
 * process list cannot be read. While an editor is open it owns project.godot:
 * it writes its own copy back, so an edit made from outside gets lost.
 */
export function godotRunningOn(dir: string): "yes" | "no" | "maybe" | "unknown" {
  const lines = godotCommandLines();
  if (!lines) return "unknown";
  const norm = (s: string) => {
    const t = s.replace(/\\/g, "/").replace(/\/+/g, "/");
    return process.platform === "linux" ? t : t.toLowerCase();
  };
  const wanted = new Set([norm(dir)]);
  try {
    wanted.add(norm(realpathSync(dir)));
  } catch {
    // keep the plain path
  }
  for (const line of lines) {
    const text = norm(line);
    // This setup, an MCP server or a shell may name the folder too.
    if (process.platform !== "win32" && /node["']?\s|setup\.(js|sh)/.test(text)) continue;
    for (const w of wanted) {
      const i = text.indexOf(w);
      if (i < 0) continue;
      const next = text[i + w.length] ?? "";
      if (next === "" || next === '"' || next === "'" || next === " " || next === "/") return "yes";
    }
  }
  return lines.some(editorWithoutFolder) ? "maybe" : "no";
}

/** Is this the command line of an editor that was started in the project folder, so that it does not name it? */
export function editorWithoutFolder(line: string): boolean {
  if (process.platform !== "win32" && !/^\S*godot\S*\s/i.test(line)) return false;
  return /\s(-e|--editor)(\s|$)/.test(line) &&
    !/--path["']?[\s=]+["']?([a-z]:|[\\/])|["']([a-z]:)?[\\/][^"']*project\.godot|\s([a-z]:)?[\\/]((?!\s-)[^"'])*project\.godot/i.test(line);
}

/** Copy the plugin into the project (keeping the old one in the journal). */
export function installPlugin(source: string, dir: string, journal: Journal): void {
  const target = join(dir, "addons", "godot_mcp");
  const staging = join(dir, "addons", `.godot_mcp_new_${process.pid}`);
  mkdirSync(dirname(target), { recursive: true });
  removePath(staging);
  try {
    for (const [name, path] of contentOf(source)) {
      mkdirSync(dirname(join(staging, name)), { recursive: true });
      copyFileSync(path, join(staging, name));
    }
    const { missing, changed } = pluginDifferences(source, staging);
    if (missing.length + changed.length > 0) {
      throw new Error("the copied plugin does not match the package (disk full, or a virus scanner removed a file?)");
    }
    if (existsSync(target)) {
      // Projects commit Godot's .uid files: keep the ones whose script stays,
      // or every reference by UID would change with each update.
      keepSidecars(target, staging);
    }
    const entry = journal.protect(target, "dir");
    const aside = entry.existed ? setAside(target) : "";
    try {
      renameSync(staging, target);
    } catch (err) {
      if (aside) renameSync(aside, target);
      throw err;
    }
    journal.settle(entry);
    if (aside) removeAside(aside);
  } finally {
    removePath(staging);
  }
}

function keepSidecars(from: string, to: string): void {
  for (const name of readdirSync(from)) {
    const src = join(from, name);
    const dst = join(to, name);
    if (isFolder(src)) {
      if (isFolder(dst)) keepSidecars(src, dst); // not through a link, into a folder of somebody else
    } else if (/\.(uid|import)$/.test(name) && existsSync(dst.replace(/\.(uid|import)$/, ""))) {
      if (lstatSync(dst, { throwIfNoEntry: false })?.isSymbolicLink()) continue;
      if (existsSync(src)) copyFileSync(src, dst);
    }
  }
}

export function enablePlugin(dir: string, journal: Journal): boolean {
  const file = join(dir, "project.godot");
  const before = readFileSync(file, "utf8");
  const after = enablePluginInText(before);
  if (after === before) return false;
  journal.writeFile(file, after);
  return true;
}
