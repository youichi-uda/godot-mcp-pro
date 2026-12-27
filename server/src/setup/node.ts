import { spawnSync } from "child_process";
import { existsSync } from "fs";
import { delimiter, isAbsolute, join } from "path";

/**
 * Which Node.js the AI client should start the server with: the one on the
 * PATH when there is a usable one, else the copy in the package folder. The
 * Windows package brings that copy, setup.sh fetches it on macOS and Linux.
 */

const EXE = process.platform === "win32" ? "node.exe" : "node";

/** Our own copy, in this package folder or in another one. */
const OWN_COPY = /[\\/]runtime[\\/](win|darwin|linux)-(x64|arm64)[\\/]node(\.exe)?$/i;

export function nodeInPackage(serverDir: string): string | null {
  // Windows on Arm runs the x64 copy too.
  const platform = process.platform === "win32" ? "win-x64" : `${process.platform}-${process.arch}`;
  const exe = join(serverDir, "..", "runtime", platform, EXE);
  return existsSync(exe) ? exe : null;
}

/** Windows looks for a bare "node" in the working directory first; the PATH is what counts. */
function fromPath(command: string): string | null {
  if (process.platform !== "win32" || isAbsolute(command)) return command;
  const file = /\.exe$/i.test(command) ? command : `${command}.exe`;
  const dirs = (process.env.PATH ?? "").split(delimiter).map((d) => d.replace(/^"|"$/g, ""));
  return dirs.map((d) => join(d, file)).find((f) => isAbsolute(f) && existsSync(f)) ?? null;
}

const versions = new Map<string, string | null>();

/**
 * The version a Node.js command starts (e.g. "22.1.0"), or null when it does
 * not start one. Asked in `cwd`, the folder of the Godot project: version
 * managers choose by the folder they are started in.
 */
export function nodeVersion(command: string, cwd?: string): string | null {
  const dir = cwd && existsSync(cwd) ? cwd : undefined;
  const key = `${command}\0${dir ?? ""}`;
  let version = versions.get(key);
  if (version === undefined) {
    const exe = fromPath(command);
    const r = exe
      ? spawnSync(exe, ["-p", "process.versions.node"], { cwd: dir, encoding: "utf8", timeout: 15000, windowsHide: true })
      : null;
    version = r?.status === 0 ? r.stdout.trim() : null;
    versions.set(key, version);
  }
  return version;
}

/** 26.0.0 to 26.15.0: a critical fault in JSON.parse, corrected in 26.15.1 (CVE-2026-143945). */
export function faulty(version: string | null): boolean {
  const [major, minor, patch] = (version ?? "").split(".").map((n) => parseInt(n, 10));
  return major === 26 && (minor < 15 || (minor === 15 && patch < 1));
}

export const usable = (version: string | null): boolean => version !== null && parseInt(version, 10) >= 18 && !faulty(version);

/** What is wrong with a version that is not usable. */
export const why = (version: string): string =>
  faulty(version) ? "which has a critical fault (CVE-2026-143945), corrected in 26.15.1" : "and 18 or later is needed";

/** The command for a new entry in a client config. */
export function nodeCommand(serverDir: string, cwd?: string): string {
  if (usable(nodeVersion("node", cwd))) return "node";
  const own = nodeInPackage(serverDir);
  // A copy that an earlier version fetched can be a faulty one; the Node.js that runs this is then the better choice.
  return own && (usable(nodeVersion(own)) || !usable(process.versions.node)) ? own : process.execPath;
}

/** Why a client cannot start this command, as far as that can be told without trying. */
export function commandProblem(command: string, cwd?: string): string | null {
  if (command.includes("${")) return null; // the client fills it in
  if (/^node(\.exe)?$/i.test(command)) {
    const version = nodeVersion(command, cwd);
    if (version === null) return "starts Node.js, which is not installed (or not in the PATH)";
    if (!usable(version)) return `starts Node.js ${version}, ${why(version)}`;
  } else if (isAbsolute(command)) {
    if (!existsSync(command)) return `starts ${command}, which does not exist`;
    if (/[\\/]node(\.exe)?$/i.test(command)) {
      const version = nodeVersion(command, cwd);
      if (version === null) return `starts ${command}, which does not run`;
      if (!usable(version)) return `starts Node.js ${version} (${command}), ${why(version)}`;
    }
  }
  return null;
}

/** The command an existing entry keeps or gets: the user's own choice stays as long as it can work. */
export function keepCommand(existing: string | undefined, wanted: string, cwd?: string): string {
  if (!existing || (OWN_COPY.test(existing) && !existing.includes("${"))) return wanted;
  return commandProblem(existing, cwd) ? wanted : existing;
}
