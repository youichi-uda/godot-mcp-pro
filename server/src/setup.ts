#!/usr/bin/env node

/**
 * godot-mcp-setup — from the downloaded zip to a working connection.
 *
 *   setup          Everything in one go: plugin, AI client config, check
 *   doctor         Find out what is wrong (read-only)
 *   repair         Fix what doctor found
 *   undo           Put back every file the last run changed
 *   configure      Only write the AI client config
 *   install        Build the server from source (not needed with the zip)
 *   check-update   Check if a newer version is available on GitHub
 *
 * Every file is backed up before it is changed (setup/journal.ts), and a
 * config that cannot be parsed is never overwritten (setup/clients.ts).
 */

import { execSync } from "child_process";
import { existsSync, readFileSync, realpathSync } from "fs";
import { homedir } from "os";
import { resolve, dirname, join, relative } from "path";
import { createInterface } from "readline";
import { fileURLToPath } from "url";
import {
  CLIENT_IDS,
  ClientTarget,
  clientTargets,
  ConfigEdit,
  EntryRequest,
  isFullVersion,
  looksInstalled,
  planConfig,
  readConfig,
  shortPath,
  snippet,
} from "./setup/clients.js";
import { Check, compareVersions, diagnose, findPackagedPlugin, PackagePaths } from "./setup/doctor.js";
import { nodeCommand, nodeInPackage } from "./setup/node.js";
import { Journal, JournalManifest, listJournals, undoJournal } from "./setup/journal.js";
import {
  asProjectDir,
  enablePlugin,
  findProjectUpwards,
  godotRunningOn,
  installPlugin,
  knownProjects,
  pluginVersionIn,
  readProject,
  withoutPlugin,
} from "./setup/project.js";

// Set by the release build (scripts/bundle.mjs), where every dependency is
// compiled into the .js files and no npm install is needed.
declare const __GMP_BUNDLED__: boolean | undefined;
const BUNDLED = typeof __GMP_BUNDLED__ !== "undefined" && __GMP_BUNDLED__ === true;

// Server root is one level up from build/
const SERVER_DIR = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const PACKAGE_JSON = join(SERVER_DIR, "package.json");
const BUILD_INDEX = join(SERVER_DIR, "build", "index.js");
const SCRIPT_PATH = BUILD_INDEX.replace(/\\/g, "/");
const GITHUB_REPO = "youichi-uda/godot-mcp-pro";

// ─── Utilities ────────────────────────────────────────────────

function getVersion(): string {
  try {
    const pkg = JSON.parse(readFileSync(PACKAGE_JSON, "utf-8"));
    return pkg.version || "unknown";
  } catch {
    return "unknown";
  }
}

function packagePaths(): PackagePaths {
  return {
    server: SERVER_DIR,
    index: BUILD_INDEX,
    plugin: findPackagedPlugin(SERVER_DIR),
    version: getVersion(),
    bundled: BUNDLED,
  };
}

/** Reported without a stack trace; exit code 1. */
class SetupError extends Error {}

interface Options {
  project?: string;
  clients?: string[];
  yes: boolean;
  dryRun: boolean;
  noPlugin: boolean;
  force: boolean;
  json: boolean;
  list: boolean;
  unpinPort: boolean;
  rest: string[];
}

const BOOLEAN = ["--yes", "--dry-run", "--no-plugin", "--force", "--json", "--list", "--unpin-port"];

function parseOptions(args: string[]): Options {
  const o: Options = {
    yes: false,
    dryRun: false,
    noPlugin: false,
    force: false,
    json: false,
    list: false,
    unpinPort: false,
    rest: [],
  };
  for (let i = 0; i < args.length; i++) {
    const eq = /^--[a-z-]+=/.test(args[i]) ? args[i].indexOf("=") : -1;
    const name = eq < 0 ? args[i] : args[i].slice(0, eq);
    const value = (): string => {
      const v = eq < 0 ? args[++i] : args[i].slice(eq + 1);
      if (!v) throw new SetupError(`${name} needs a value`);
      return v;
    };
    if (eq >= 0 && BOOLEAN.includes(name)) throw new SetupError(`${name} takes no value`);
    switch (name) {
      case "--project":
        o.project = value();
        break;
      case "--client":
      case "--clients": {
        o.clients = value().split(",").map((x) => x.trim().toLowerCase()).filter(Boolean);
        const bad = o.clients.filter((c) => c !== "all" && !CLIENT_IDS.includes(c));
        if (bad.length > 0) {
          throw new SetupError(`Unknown client: ${bad.join(", ")}. Known: ${CLIENT_IDS.join(", ")}, all`);
        }
        break;
      }
      case "--yes":
      case "-y":
        o.yes = true;
        break;
      case "--dry-run":
        o.dryRun = true;
        break;
      case "--no-plugin":
        o.noPlugin = true;
        break;
      case "--force":
        o.force = true;
        break;
      case "--json":
        o.json = true;
        break;
      case "--list":
        o.list = true;
        break;
      case "--unpin-port":
        o.unpinPort = true;
        break;
      default:
        if (name.startsWith("-")) throw new SetupError(`Unknown option: ${name}`);
        o.rest.push(args[i]);
    }
  }
  return o;
}

const interactive = (o: Options) => !o.yes && !!process.stdin.isTTY && !!process.stdout.isTTY;

function ask(question: string): Promise<string> {
  const stdin = process.stdin as typeof process.stdin & { ref?(): void; unref?(): void };
  stdin.ref?.();
  const rl = createInterface({ input: process.stdin, output: process.stdout });
  return new Promise((done, fail) => {
    let answered = false;
    rl.on("close", () => stdin.unref?.()); // or the last answer keeps the process alive
    // Ctrl+C or a closed window: stop, do not take it as "Enter".
    rl.on("close", () => {
      if (!answered) fail(new SetupError("\nStopped; nothing more was changed."));
    });
    rl.question(question, (a) => {
      answered = true;
      rl.close();
      done(a.trim());
    });
  });
}

const ICON = { ok: "✓", warn: "!", fail: "✗", info: "-" } as const;

function printCheck(c: Check): void {
  console.log(`  ${ICON[c.status]} ${c.detail ? `${c.label}: ${c.detail}` : c.label}`);
  if (c.hint && c.status !== "ok") console.log(`      ${c.hint}`);
}

/** This script as a command the user can paste. Without Node.js that is the launcher next to the server folder. */
function self(): string {
  if (nodeCommand(SERVER_DIR) === "node" || !nodeInPackage(SERVER_DIR)) {
    return `node "${join(SERVER_DIR, "build", "setup.js")}"`;
  }
  // A quoted path alone is no command in PowerShell, so it is a relative one.
  return process.platform === "win32" ? ".\\setup.cmd" : `sh "${join(SERVER_DIR, "..", "setup.sh")}"`;
}

/** Where a relative command has to be typed. */
const selfNote = () => (self().startsWith(".") ? `\n(Type that in ${dirname(SERVER_DIR)})` : "");

// ─── install / check-update ───────────────────────────────────

function cmdInstall(): void {
  if (BUNDLED) {
    console.log("Nothing to install: this package already contains everything the server needs.");
    console.log(`Version: ${getVersion()}`);
    console.log(`\nNext step: ${self()} setup${selfNote()}`);
    return;
  }
  console.log("Installing the Godot MCP Pro Free Edition server...\n");

  console.log("[1/2] Installing dependencies...");
  try {
    execSync("npm install", { cwd: SERVER_DIR, stdio: "inherit" });
  } catch {
    throw new SetupError("\nFailed to install dependencies. Make sure npm is available.");
  }

  console.log("\n[2/2] Building server...");
  try {
    execSync("npm run build", { cwd: SERVER_DIR, stdio: "inherit" });
  } catch {
    throw new SetupError("\nBuild failed. Check for TypeScript errors above.");
  }

  console.log(`\nDone! Server built at: ${BUILD_INDEX}`);
  console.log(`Version: ${getVersion()}`);
  console.log("\nNext step: Run 'node build/setup.js setup' to set up your project and AI client.");
}

async function cmdCheckUpdate(): Promise<void> {
  const current = getVersion();
  console.log(`Current version: ${current}\n`);
  console.log(`Checking GitHub releases for ${GITHUB_REPO}...`);

  try {
    const res = await fetch(`https://api.github.com/repos/${GITHUB_REPO}/releases/latest`, {
      headers: { "User-Agent": "godot-mcp-pro-setup" },
    });

    if (!res.ok) {
      if (res.status === 404) {
        console.log("No releases found on GitHub.");
        return;
      }
      console.error(`GitHub API error: ${res.status} ${res.statusText}`);
      return;
    }

    const data = (await res.json()) as { tag_name: string; html_url: string };
    const latest = data.tag_name.replace(/^v/, "");

    if (compareVersions(latest, current) > 0) {
      console.log(`\nUpdate available: v${latest} (current: v${current})`);
      console.log(`Download: ${data.html_url}`);
      console.log(
        "\nTo update: extract the new zip into its own folder and run setup from there (setup.cmd, or\n" +
          "'node server/build/setup.js setup'). It updates the plugin in your project and points your\n" +
          "AI client to the new server."
      );
    } else {
      console.log(`\nUp to date! (${current})`);
    }
  } catch (err) {
    console.error(`Failed to check for updates: ${(err as Error).message}`);
  }
}

// ─── Project and client choice ────────────────────────────────

function projectFromOptions(o: Options): string | null {
  const given = o.project ?? o.rest[0];
  if (!given) return findProjectUpwards(process.cwd());
  const dir = asProjectDir(given);
  if (!dir) throw new SetupError(`No project.godot in ${resolve(given)}`);
  return dir;
}

async function chooseProject(o: Options): Promise<string> {
  const found = projectFromOptions(o);
  if (found) return found;
  if (!interactive(o)) {
    throw new SetupError("Which Godot project? Run this in the project folder, or pass --project <folder>.");
  }
  const known = knownProjects();
  if (known.length > 0) {
    console.log("Your Godot projects:");
    known.forEach((dir, i) => console.log(`  ${i + 1}. ${dir}`));
  }
  for (;;) {
    const a = await ask(
      known.length > 0
        ? "\nNumber, or the folder of your project: "
        : "Folder of your Godot project (the one with project.godot): "
    );
    const dir = /^\d+$/.test(a) ? known[parseInt(a, 10) - 1] : a ? asProjectDir(a) : null;
    if (dir) return dir;
    console.log("  There is no project.godot there.");
  }
}

/** One edit per file: .mcp.json serves both Claude Code and VS Code. */
function dedupe(targets: ClientTarget[]): ClientTarget[] {
  const byPath = new Map<string, ClientTarget>();
  for (const t of targets) {
    const known = byPath.get(t.path);
    if (known && known.label !== t.label) {
      byPath.set(t.path, {
        ...known,
        label: `${known.label}, ${t.label}`,
        extra: { ...known.extra, ...t.extra },
      });
    } else if (!known) {
      byPath.set(t.path, t);
    }
  }
  return [...byPath.values()];
}

/** The same folder, however it is spelled or linked. */
function sameDir(a: string, b: string): boolean {
  const real = (dir: string) => {
    try {
      dir = realpathSync.native(dir);
    } catch {
      dir = resolve(dir);
    }
    return process.platform === "win32" ? dir.toLowerCase() : dir;
  };
  return real(a) === real(b);
}

/** With `look` off, only clients that are set up already (or named) count. */
async function chooseClients(o: Options, project: string, look = true): Promise<ClientTarget[]> {
  const all = clientTargets(project);
  const current = all.filter((t) => !t.legacy);
  const configured = all.filter((t) => readConfig(t).entries.length > 0);
  const pick = (ids: string[]) => {
    const legacy = configured.filter((t) => t.legacy && ids.includes(t.id));
    return dedupe([
      // A client already set up in an older location keeps that one entry.
      ...current.filter(
        (t) => ids.includes(t.id) && (configured.includes(t) || !legacy.some((l) => l.id === t.id))
      ),
      ...legacy,
    ]);
  };
  if (o.clients) return pick(o.clients.includes("all") ? CLIENT_IDS : o.clients);
  // Clients with a config file in this project. VS Code shares .mcp.json, so
  // only its own file says that it is used.
  const inProject = current
    .filter(
      (t) =>
        look &&
        !sameDir(project, homedir()) && // there they are the user's own files
        t.scope === "project" &&
        ((t.id !== "vscode" && existsSync(t.path)) ||
          all.some((l) => l.legacy && l.scope === "project" && l.id === t.id && existsSync(l.path)))
    )
    .map((t) => t.id);
  if (!interactive(o)) {
    // Unattended: what is configured already, else Claude Code's .mcp.json as
    // in earlier versions, and every client file found in the project.
    // User-wide files without our entry are named, never written unasked.
    const own = configured.filter((t) => !(t.id === "vscode" && !t.legacy));
    const targets = dedupe(own.length > 0 ? [...own, ...pick(inProject)] : pick(["claude-code", ...inProject]));
    const others = current.filter(
      (t) => !targets.some((x) => x.id === t.id || x.path === t.path) && looksInstalled(t, project)
    );
    if (look && others.length > 0) {
      console.log(
        `Also found, not changed: ${others.map((t) => t.label).join(", ")}. ` +
          `To set them up, add --client ${others.map((t) => t.id).join(",")}`
      );
    }
    return targets;
  }
  const preset = new Set([...(configured.length > 0 ? configured.map((t) => t.id) : ["claude-code"]), ...inProject]);
  console.log("\nWhich AI clients do you use?");
  current.forEach((t, i) => {
    const mark = preset.has(t.id)
      ? "  <- selected"
      : looksInstalled(t, project)
        ? "  (found on this computer)"
        : "";
    console.log(`  ${String(i + 1).padStart(2)}. ${t.label}${mark}`);
  });
  for (;;) {
    const a = await ask("Numbers separated by commas [Enter = the selected ones]: ");
    if (a === "") return pick([...preset]);
    const picked = a.split(/[\s,]+/).filter(Boolean).map((x) => current[parseInt(x, 10) - 1]);
    if (picked.length > 0 && picked.every(Boolean)) return pick(picked.map((t) => t.id));
    console.log("  Please enter numbers from the list.");
  }
}

/**
 * Without the files where the full version is set up, or may be: it does
 * everything that this edition does. --force takes them all.
 */
function withoutFullVersion(targets: ClientTarget[], project: string, o: Options): ClientTarget[] {
  if (o.force) return targets;
  const stay = new Map<ClientTarget, true | "unknown">();
  for (const t of targets) {
    for (const e of readConfig(t).entries) {
      const full = isFullVersion(e, t, project);
      if (full !== false && stay.get(t) !== true) stay.set(t, full);
    }
  }
  for (const [t, full] of stay) {
    console.log(
      full === true
        ? `${t.path} starts the full version of Godot MCP Pro. It does everything that the Free Edition does, so this file stays as it is.`
        : `${t.path} has an entry for Godot MCP Pro with a path or command that only the client can read. It may be the full version, so this file stays as it is.`
    );
  }
  const left = targets.filter((t) => !stay.has(t));
  if (stay.size > 0 && left.length === 0) {
    throw new SetupError(
      ([...stay.values()].includes(true)
        ? "The full version is already set up here; there is nothing that this edition could add."
        : "There is nothing else to set up.") +
        " Nothing was changed.\nTo use the Free Edition here all the same, add --force."
    );
  }
  return left;
}

/** Does a client use the plugin of this project with another server than ours, as far as can be seen? */
const neededByOthers = (project: string) =>
  clientTargets(project).some((t) => readConfig(t).entries.some((e) =>
    // A URL says nothing about the server behind it.
    (typeof e.raw.url === "string" && e.command === "") || isFullVersion(e, t, project) !== false));

/** Does the plugin in this project belong to the full version, as far as can be seen? Then its own repair is the right one. */
function notOurProject(project: string): boolean {
  const entries = clientTargets(project).flatMap((t) => readConfig(t).entries.map((e) => isFullVersion(e, t, project)));
  return entries.length > 0 && entries.every((full) => full !== false);
}

// ─── Plan and apply ───────────────────────────────────────────

interface Work {
  project: string;
  plugin: boolean;
  enable: boolean;
  configs: Array<{ target: ClientTarget; edit: ConfigEdit }>;
  /** Files setup must not touch, with what to paste. */
  manual: Array<{ target: ClientTarget; reason: string; text: string }>;
}

function makeWork(
  project: string,
  targets: ClientTarget[],
  o: Options,
  plugin: boolean,
  enable: boolean
): Work {
  const work: Work = { project, plugin, enable, configs: [], manual: [] };
  const req: EntryRequest = { script: SCRIPT_PATH, node: nodeCommand(SERVER_DIR, project), cwd: project, unpinPort: o.unpinPort };
  for (const target of targets) {
    try {
      const edit = planConfig(target, req);
      if (edit.changed) work.configs.push({ target, edit });
    } catch (err) {
      work.manual.push({ target, reason: (err as Error).message, text: snippet(target, req) });
    }
  }
  return work;
}

function describe(work: Work): string[] {
  const lines: string[] = [];
  if (work.plugin) {
    const old = readProject(work.project).pluginVersion;
    lines.push(
      old === getVersion()
        ? "Put the plugin files of this package back into addons/godot_mcp (yours are kept)"
        : old
        ? `Replace the plugin in addons/godot_mcp (v${old} -> v${getVersion()})`
        : "Copy the plugin to addons/godot_mcp"
    );
  }
  if (work.enable) lines.push("Enable the plugin in project.godot");
  for (const { target, edit } of work.configs) {
    lines.push(`${edit.created ? "Create" : "Update"} ${shortPath(target.path, work.project)} (${target.label})`);
  }
  return lines;
}

function apply(work: Work, command: string): Journal {
  const journal = new Journal(command, getVersion(), work.project);
  try {
    if (work.plugin) installPlugin(packagePaths().plugin!, work.project, journal);
    if (work.enable) enablePlugin(work.project, journal);
    for (const { target, edit } of work.configs) {
      const now = existsSync(target.path) ? readFileSync(target.path, "utf8") : "";
      if (now !== edit.before) throw new Error(`${target.path} changed while setup was running. Run it again.`);
      journal.writeFile(target.path, edit.after);
    }
  } catch (err) {
    // All or nothing: a half-applied setup is harder to understand than none.
    const message = (err as Error).message;
    if (journal.isEmpty) throw new SetupError(message);
    undoJournal(journal.id, { force: true });
    throw new SetupError(`${message}\nEverything this run had changed was put back.`);
  }
  return journal;
}

function printManual(work: Work): void {
  for (const m of work.manual) {
    console.log(`\n! ${m.target.path} was left alone: ${m.reason}.`);
    console.log("  Fix the file and run this again, or add this yourself:\n");
    console.log(m.text.replace(/^/gm, "    "));
  }
}

const UNSEEN =
  "A Godot editor is open, and it cannot be seen which project it has open. If it has this one, it would overwrite project.godot.";

/** The plugin steps need the editor closed: it would write its own project.godot back. */
async function waitForEditorClosed(o: Options, project: string): Promise<void> {
  while (!o.force) {
    const running = godotRunningOn(project);
    if (running === "maybe") {
      if (!interactive(o)) throw new SetupError(`${UNSEEN}\nClose it and run this again, or add --force if it has another project open.`);
      await ask(`\n${UNSEEN}\nIf it has, save your work and close it. Then press Enter... `);
      return;
    }
    if (running !== "yes") return;
    if (!interactive(o)) {
      throw new SetupError(
        "This project is open in Godot. Close it and run this again: the editor would overwrite\n" +
          "project.godot and keep using the old plugin files. (Only the client config? Add --no-plugin.)"
      );
    }
    await ask("\nThis project is open in Godot. Save your work, close the editor, then press Enter... ");
  }
}

// ─── setup ────────────────────────────────────────────────────

async function cmdSetup(o: Options): Promise<void> {
  const pkg = packagePaths();
  console.log(`Godot MCP Pro Free Edition v${pkg.version} setup\n`);
  const broken = (await diagnose(pkg, { static: true })).filter((c) => c.status === "fail");
  if (broken.length > 0) {
    broken.forEach(printCheck);
    throw new SetupError("\nFix this first; nothing was changed.");
  }

  const project = await chooseProject(o);
  const state = readProject(project);
  console.log(`Project: ${state.name} (${project})`);
  const targets = withoutFullVersion(await chooseClients(o, project), project, o);

  let plugin = false;
  if (!o.noPlugin) {
    if (!pkg.plugin) {
      throw new SetupError("addons/godot_mcp is not next to the server folder. Extract the whole zip and run setup there.");
    }
    if (state.pluginIsLink) {
      console.log("addons/godot_mcp is a link: left as it is.");
    } else {
      const shipped = pluginVersionIn(pkg.plugin)!;
      if (state.pluginVersion !== null && compareVersions(state.pluginVersion, shipped) > 0 && !o.force) {
        throw new SetupError(
          `The project has a newer plugin (v${state.pluginVersion}) than this package (v${shipped}).\n` +
            "Run setup from the newer package, or add --force to go back."
        );
      }
      plugin = state.pluginVersion !== shipped || o.force;
    }
  }
  const work = makeWork(project, targets, o, plugin, !o.noPlugin && !state.pluginEnabled);

  const steps = describe(work);
  if (steps.length === 0) {
    if (work.manual.length === 0) console.log("\nEverything is already in place.");
  } else {
    console.log("\nSetup will:");
    steps.forEach((s) => console.log(`  - ${s}`));
    console.log("Every file is backed up first; 'undo' puts it all back.");
  }
  if (o.dryRun) {
    printManual(work);
    console.log("\nDry run: nothing was changed.");
    return;
  }
  if (steps.length > 0) {
    if (interactive(o) && /^n/i.test(await ask("\nGo ahead? [Y/n] "))) {
      console.log("Nothing was changed.");
      return;
    }
    if (work.plugin || work.enable) await waitForEditorClosed(o, project);
    const journal = apply(work, "setup");
    console.log(`\nDone. Backup: ${journal.dir}`);
  }
  printManual(work);

  console.log("\nChecking:");
  const checks = (await diagnose(pkg, { project, connectMs: 0 })).filter((c) => c.status !== "info");
  checks.forEach(printCheck);
  if (work.manual.length > 0 || checks.some((c) => c.status === "fail")) {
    console.log(`\nNot finished yet. After fixing the points above:  ${self()} doctor --project "${project}"${selfNote()}`);
    process.exitCode = 1;
    return;
  }

  console.log("\nNext:");
  console.log("  1. Open the project in Godot. The MCP Pro panel appears at the bottom.");
  console.log('  2. Start your AI client in the project folder and ask: "What is in my Godot project?"');
  for (const t of targets) if (t.note) console.log(`     ${t.note}`);
  console.log(`\nKeep this folder: your AI client starts the server from it.\n  ${dirname(SERVER_DIR)}`);
  console.log(`\nTrouble?       ${self()} doctor --project "${project}"`);
  console.log(`Take it back:  ${self()} undo${selfNote()}`);
  if (interactive(o)) await testFirstConnection(project);
}

async function testFirstConnection(project: string): Promise<void> {
  const a = await ask("\nTo test the connection, open the project in Godot and press Enter (s = skip): ");
  if (/^s/i.test(a)) return;
  const checks = await diagnose(packagePaths(), { project, connectMs: 60000 });
  const editor = checks.find((c) => c.id === "editor");
  if (editor) printCheck(editor);
  if (editor?.status === "ok") console.log("\nGodot answered. You're all set!");
}

// ─── configure (client config only, as before 1.24) ───────────

async function cmdConfigure(o: Options): Promise<void> {
  if (!existsSync(BUILD_INDEX)) {
    throw new SetupError("Server not built yet. Run 'node build/setup.js install' first.");
  }
  const given = o.project ?? o.rest[0];
  const dir = given ? asProjectDir(given) ?? resolve(given) : process.cwd();
  const targets = withoutFullVersion(await chooseClients({ ...o, yes: true }, dir), dir, o);
  const work = makeWork(dir, targets, o, false, false);
  if (o.dryRun) {
    describe(work).forEach((s) => console.log(s));
    printManual(work);
    console.log("Dry run: nothing was changed.");
    return;
  }
  if (work.configs.length > 0) {
    const journal = apply(work, "configure");
    for (const { target, edit } of work.configs) {
      console.log(`${edit.created ? "Wrote" : "Updated"} config: ${target.path} (${target.label})`);
    }
    console.log(`Backup: ${journal.dir}`);
  } else if (work.manual.length === 0) {
    targets.forEach((t) => console.log(`Already configured: ${t.path} (${t.label})`));
  }
  console.log(`Server path: ${SCRIPT_PATH}`);
  printManual(work);
  if (work.manual.length > 0) process.exitCode = 1;
  else console.log("\nYou're all set! Start your AI assistant to begin using Godot MCP Pro.");
}

// ─── doctor / repair ──────────────────────────────────────────

async function cmdDoctor(o: Options): Promise<void> {
  const project = projectFromOptions(o);
  const checks = await diagnose(packagePaths(), { project });
  const failed = checks.some((c) => c.status === "fail");
  if (failed) process.exitCode = 1;
  if (o.json) {
    console.log(JSON.stringify({ version: getVersion(), project, ok: !failed, checks }, null, 2));
    return;
  }
  console.log("Godot MCP Pro Free Edition — Environment Check\n");
  checks.forEach(printCheck);
  console.log(`\n  Version: ${getVersion()}`);
  const warned = checks.some((c) => c.status === "warn");
  // "All good!" only when Godot has answered.
  const answered = checks.some((c) => c.id === "editor" && c.status === "ok");
  console.log(
    failed ? "\nSome issues found."
    : warned ? '\nIt should work; see the points marked "!".'
    : answered ? "\nAll good!"
    : project ? "\nThe setup is fine. The connection to Godot was not tested."
    : "\nThe server is fine. No Godot project was checked."
  );
  if (project && checks.some((c) => c.repair)) {
    console.log(`To fix them:  ${self()} repair --project "${project}"${selfNote()}`);
  }
}

async function cmdRepair(o: Options): Promise<void> {
  const pkg = packagePaths();
  const project = projectFromOptions(o);
  if (!project) {
    throw new SetupError("Which Godot project? Run this in the project folder, or pass --project <folder>.");
  }
  const needs = new Set((await diagnose(pkg, { project, connectMs: 0 })).map((c) => c.repair));
  if (!o.force && notOurProject(project)) {
    throw new SetupError(
      "This project uses the full version of Godot MCP Pro, or an entry that only the client can read. Run the repair of the package it belongs to. Nothing was changed.\n" +
        "To use the Free Edition here all the same, add --force."
    );
  }
  const editConfig = needs.has("config") || o.unpinPort || o.clients !== undefined;
  const targets = editConfig ? withoutFullVersion(await chooseClients({ ...o, yes: true }, project, false), project, o) : [];
  const work = makeWork(
    project,
    targets,
    o,
    !o.noPlugin && needs.has("plugin"),
    !o.noPlugin && needs.has("enable")
  );
  const steps = describe(work);
  if (steps.length > 0) {
    console.log("Repair will:");
    steps.forEach((s) => console.log(`  - ${s}`));
    if (o.dryRun) {
      console.log("\nDry run: nothing was changed.");
      return;
    }
    if (interactive(o) && /^n/i.test(await ask("\nGo ahead? [Y/n] "))) {
      console.log("Nothing was changed.");
      return;
    }
    if (work.plugin || work.enable) await waitForEditorClosed(o, project);
    const journal = apply(work, "repair");
    console.log(`\nDone. Backup: ${journal.dir}`);
  } else {
    console.log("There is nothing that repair can fix.");
  }
  printManual(work);
  const left = (await diagnose(pkg, { project, connectMs: 0 })).filter(
    (c) => c.status === "fail" || c.status === "warn"
  );
  if (left.length === 0) {
    console.log("\nThe setup is fine. Open the project in Godot: the MCP panel shows there when an AI connects.");
    return;
  }
  console.log("\nStill open:");
  left.forEach(printCheck);
  if (left.some((c) => c.status === "fail")) process.exitCode = 1;
}

// ─── undo ─────────────────────────────────────────────────────

function cmdUndo(o: Options): void {
  const journals = listJournals();
  if (o.list) {
    if (journals.length === 0) console.log("No backups yet.");
    for (const j of journals) {
      console.log(`${j.id}  ${j.command}${j.undone ? "  (undone)" : ""}`);
      for (const e of j.entries) console.log(`    ${e.path}`);
    }
    return;
  }
  const wanted = o.rest[0];
  // With --project: the last run that changed something in that project.
  const inProject = (j: JournalManifest) =>
    !o.project || (j.project !== undefined && relative(resolve(o.project.replace(/[\\/]project\.godot$/, "")), resolve(j.project)) === "");
  const journal = wanted ? journals.find((j) => j.id === wanted) : journals.filter((j) => !j.undone && inProject(j)).pop();
  if (!journal) {
    throw new SetupError(
      wanted ? `No backup with the id ${wanted}. See: undo --list` : `Nothing to undo${o.project ? ` in ${o.project}` : ""}.`
    );
  }
  if (!o.force && !o.dryRun) {
    for (const e of journal.entries) {
      if (e.undone) continue;
      const project =
        e.kind === "dir" ? resolve(e.path, "..", "..") : e.path.endsWith("project.godot") ? dirname(e.path) : null;
      if (!project) continue;
      // One client with the full version is enough: both editions use this plugin.
      if (neededByOthers(project)) {
        throw new SetupError(
          `The full version of Godot MCP Pro, or an entry of which that cannot be seen, uses the plugin in ${project}. Nothing was changed.\n` +
            "To undo what the Free Edition did all the same, add --force."
        );
      }
      const running = godotRunningOn(project);
      if (running === "yes") throw new SetupError(`${project} is open in Godot. Close it first (or add --force).`);
      if (running === "maybe") throw new SetupError(`${UNSEEN}\nClose it first, or add --force if it has another project open.`);
    }
  }
  const results = undoJournal(journal.id, {
    force: o.force,
    dryRun: o.dryRun,
    mergeBack: (path, now, original) => (path.endsWith("project.godot") ? withoutPlugin(now, original) : null),
  });
  console.log(`${o.dryRun ? "Dry run, nothing is changed. " : ""}Undo of "${journal.command}" from ${journal.created}:`);
  const text = {
    restored: "put back",
    removed: "removed (did not exist before)",
    unchanged: "already as before",
    edited: "took out what setup and the plugin had added; your later changes stay",
    kept: "left alone",
  };
  for (const r of results) {
    const icon = r.action === "kept" ? ICON.warn : ICON.ok;
    console.log(`  ${icon} ${r.path}: ${text[r.action]}${r.reason ? `, ${r.reason}` : ""}`);
  }
  if (results.some((r) => r.action === "kept")) process.exitCode = 1;
}

// ─── Main ─────────────────────────────────────────────────────

function showHelp(): void {
  console.log(`godot-mcp-setup — Setup and management for Godot MCP Pro Free Edition

Usage: node build/setup.js <command> [options]

Commands:
  setup          Install the plugin into your project, set up your AI client, check it
  doctor         Find out what is wrong (changes nothing)
  repair         Fix what doctor found
  undo [id]      Put back every file the last run changed (--list shows all runs)
  configure      Only write the AI client configs (default: .mcp.json and the ones this folder has)
  install        Install dependencies and build the server from source
  check-update   Check if a newer version is available on GitHub

Options:
  --project <dir>   Godot project (default: the one this folder is in)
  --client <names>  ${CLIENT_IDS.join(", ")}, or all
  --yes, -y         Do not ask: use the options and the client configs this project has
  --dry-run         Show what would change
  --no-plugin       Leave the Godot project alone, only set up the AI client
  --unpin-port      Remove a pinned GODOT_MCP_PORT from the client config
  --force           Overrule a refusal (newer plugin, open editor, file edited since, full version)
  --json            doctor: machine-readable output
  --help            Show this help
  --version         Show current version

Examples:
  node build/setup.js setup
  node build/setup.js setup --project ~/games/mygame --client claude-code,codex --yes
  node build/setup.js doctor --project ~/games/mygame
  node build/setup.js undo`);
}

async function main(): Promise<void> {
  const args = process.argv.slice(2);
  // "setup.cmd --yes": options alone mean the setup, as no arguments do there.
  const optionsOnly = /^-/.test(args[0] ?? "") && !["--version", "-v"].includes(args[0]);
  if (optionsOnly) args.unshift("setup");
  const cmd = args[0];

  if (!cmd || args.includes("--help") || args.includes("-h")) {
    showHelp();
    return;
  }
  if (cmd === "--version" || cmd === "-v") {
    console.log(getVersion());
    return;
  }
  const commands: Record<string, (o: Options) => Promise<void> | void> = {
    setup: cmdSetup,
    doctor: cmdDoctor,
    repair: cmdRepair,
    undo: cmdUndo,
    configure: cmdConfigure,
    install: cmdInstall,
    "check-update": cmdCheckUpdate,
  };
  if (!Object.hasOwn(commands, cmd)) {
    console.error(`Unknown command: ${cmd}`);
    showHelp();
    process.exitCode = 1;
    return;
  }
  const o = parseOptions(args.slice(1));
  // "--project <dir> doctor" must not become a setup that ignores "doctor".
  const late = o.rest.find((a) => Object.hasOwn(commands, a) && !existsSync(a));
  if (late) throw new SetupError(`Put "${late}" first, before the options. Nothing was changed.`);
  const extra = o.rest[cmd !== "undo" && o.project ? 0 : 1];
  if (extra) throw new SetupError(`What is "${extra}" for? A path with spaces needs quotation marks. Nothing was changed.`);
  if (optionsOnly && (o.json || o.list)) {
    throw new SetupError(`${o.json ? "--json belongs to doctor" : "--list belongs to undo"}: name the command first. Nothing was changed.`);
  }
  await commands[cmd](o);
}

main().catch((err) => {
  console.error(err instanceof SetupError ? err.message : `Fatal: ${err?.stack ?? err}`);
  process.exitCode = 1;
});
