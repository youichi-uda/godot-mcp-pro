import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { execFileSync, spawn, spawnSync } from "child_process";
import { createHash } from "crypto";
import {
  chmodSync, copyFileSync, cpSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, renameSync, rmSync,
  symlinkSync, writeFileSync,
} from "fs";
import { createServer, Server } from "http";
import { AddressInfo } from "net";
import { tmpdir } from "os";
import { delimiter, join, resolve } from "path";
import { nodeCommand, usable } from "../src/setup/node.js";

// The package on a computer without Node.js: the launchers at the top of the
// zip, started with a PATH on which no node is found. The folder has Japanese
// characters, a space and an "&" in its name.

vi.setConfig({ testTimeout: 180_000, hookTimeout: 120_000 });

const SERVER = resolve(import.meta.dirname!, "..");
const WIN = process.platform === "win32";
const LAUNCHERS = resolve(SERVER, "..");

let root: string;
let pkg: string;
let home: string;
let project: string;
let sh: string | null;
let cleanPath: string;

const onPath = (file: string) => (process.env.PATH ?? "").split(delimiter).map((d) => join(d, file)).find((f) => existsSync(f)) ?? null;

/** A PATH with everything the launchers use, and no node. */
function pathWithoutNode(): string {
  if (WIN) {
    const git = sh ? [resolve(sh, "..")] : [];
    return [...git, ...(process.env.PATH ?? "").split(delimiter)].filter((d) => d && !existsSync(join(d, "node.exe")) && !existsSync(join(d, "node"))).join(delimiter);
  }
  const bin = join(root, "bin");
  mkdirSync(bin);
  for (const tool of ["sh", "dirname", "uname", "cut", "sha256sum", "shasum", "openssl", "perl", "curl", "wget", "tar", "gzip", "mktemp", "mkdir", "mv", "rm", "rmdir", "ps", "cat"]) {
    const real = onPath(tool);
    if (real) symlinkSync(real, join(bin, tool));
  }
  return bin;
}

interface Result {
  /** stdout and stderr as they came. */
  out: string;
  stdout: string;
  code: number | null;
}

/** Not spawnSync: the test itself serves the downloads. */
function launch(file: string, args: string[], extra: NodeJS.ProcessEnv = {}): Promise<Result> {
  const env: NodeJS.ProcessEnv = {};
  for (const [k, v] of Object.entries(process.env)) if (!/^(PATH|GODOT_.*|CODEX_HOME|CLINE_.*|GMP_.*)$/i.test(k)) env[k] = v;
  const temp = join(home, "tmp");
  Object.assign(env, {
    PATH: cleanPath, HOME: home, USERPROFILE: home, APPDATA: join(home, "AppData", "Roaming"),
    XDG_DATA_HOME: join(home, ".local", "share"), TEMP: temp, TMP: temp, TMPDIR: temp, ...extra,
  });
  const child = file.endsWith(".cmd")
    ? spawn(join(process.env.SystemRoot!, "System32", "cmd.exe"), ["/d", "/s", "/c", `""${file}" ${args.map((a) => `"${a}"`).join(" ")}"`], {
        env, cwd: project, windowsVerbatimArguments: true, stdio: ["ignore", "pipe", "pipe"],
      })
    : spawn(sh!, [file, ...args], { env, cwd: project, stdio: ["ignore", "pipe", "pipe"] });
  return new Promise((done, fail) => {
    let out = "";
    let stdout = "";
    child.stdout!.on("data", (d) => ((out += d), (stdout += d)));
    child.stderr!.on("data", (d) => (out += d));
    child.on("error", fail);
    child.on("close", (code) => done({ out, stdout, code }));
  });
}

const entry = () => JSON.parse(readFileSync(join(project, ".mcp.json"), "utf8")).mcpServers["godot-mcp-pro"];
const runtime = (...p: string[]) => join(pkg, "runtime", ...p);

beforeAll(() => {
  root = mkdtempSync(join(tmpdir(), "gmp-no-node-"));
  const git = WIN ? onPath("git.exe") : null;
  sh = WIN
    ? [git && resolve(git, "..", "..", "usr", "bin", "sh.exe"), git && resolve(git, "..", "..", "..", "usr", "bin", "sh.exe"), "C:\\Program Files\\Git\\usr\\bin\\sh.exe"].find((f) => f && existsSync(f)) || null
    : onPath("sh");
  cleanPath = pathWithoutNode();
  const bundled = join(root, "server");
  execFileSync(process.execPath, [join(SERVER, "scripts", "bundle.mjs"), bundled]);
});
afterAll(() => rmSync(root, { recursive: true, force: true, maxRetries: 10, retryDelay: 300 }));

let n = 0;
beforeEach(() => {
  const dir = join(root, `t${++n}`);
  pkg = join(dir, "配布 & 物", "Godot MCP Pro Free");
  home = join(dir, "home");
  project = join(dir, "ゲーム 開発", "my game");
  for (const d of [pkg, join(home, "tmp"), project]) mkdirSync(d, { recursive: true });
  writeFileSync(join(project, "project.godot"), 'config_version=5\n\n[application]\n\nconfig/name="T"\n');
  extract();
});

/** What extracting the zip over the folder does. */
function extract(): void {
  cpSync(join(root, "server"), join(pkg, "server"), { recursive: true });
  cpSync(resolve(SERVER, "..", "addons"), join(pkg, "addons"), { recursive: true });
  for (const f of ["setup.cmd", "setup.sh"]) {
    const text = readFileSync(join(LAUNCHERS, f), "utf8").replace(/\r/g, "");
    writeFileSync(join(pkg, f), f.endsWith(".cmd") ? text.replace(/\n/g, "\r\n") : text);
  }
}

describe.runIf(WIN)("setup.cmd", () => {
  const cmd = (...args: string[]) => launch(join(pkg, "setup.cmd"), args);
  const addRuntime = () => {
    mkdirSync(runtime("win-x64"), { recursive: true });
    copyFileSync(process.execPath, runtime("win-x64", "node.exe"));
  };

  const csc = join(process.env.SystemRoot ?? "", "Microsoft.NET", "Framework64", "v4.0.30319", "csc.exe");
  const oldNode = () => {
    const old = join(home, "old");
    mkdirSync(old);
    writeFileSync(join(old, "node.cs"), 'class P { static int Main(string[] a) { if (a.Length > 0 && a[0] == "-p") { System.Console.WriteLine("16.20.2"); return 0; } return 1; } }');
    execFileSync(csc, ["/nologo", `/out:${join(old, "node.exe")}`, join(old, "node.cs")]);
    return join(old, "node.exe");
  };

  it("sets up, checks, survives an update and undoes with the copy in the package", async () => {
    addRuntime();
    const r = await cmd("setup", "--yes");
    expect(r.code, r.out).toBe(0);
    expect(entry()).toEqual({ command: runtime("win-x64", "node.exe"), args: [join(pkg, "server/build/index.js").replace(/\\/g, "/")] });
    expect(r.out).toContain("the copy in this folder");
    expect(r.out).toContain(".\\setup.cmd undo");
    expect(r.out).not.toMatch(/\bnode "/);

    const doctor = await cmd("doctor");
    expect(doctor.out).toContain("The setup is fine.");
    expect(doctor.out).toMatch(/\.mcp\.json, starts with 63 tools/);

    extract();
    const again = await cmd("setup", "--yes");
    expect(again.out).toContain("Everything is already in place.");
    expect(again.code, again.out).toBe(0);

    const undo = await cmd("undo");
    expect(undo.code, undo.out).toBe(0);
    expect(existsSync(join(project, ".mcp.json"))).toBe(false);
    expect(existsSync(runtime("win-x64", "node.exe"))).toBe(true);
  });

  it("repairs a config that starts a Node.js that is gone, and one from a folder that moved", async () => {
    addRuntime();
    const index = join(pkg, "server/build/index.js").replace(/\\/g, "/");
    const before = { mcpServers: { "godot-mcp-pro": { command: "node", args: [index, "--http-port=8123"], env: { A: "1" } } } };
    expect((await cmd("setup", "--yes")).code).toBe(0);
    writeFileSync(join(project, ".mcp.json"), JSON.stringify(before));
    const doctor = await cmd("doctor");
    expect(doctor.code).toBe(1);
    expect(doctor.out).toContain("starts Node.js, which is not installed");
    const repair = await cmd("repair");
    expect(repair.code, repair.out).toBe(0);
    expect(entry()).toEqual({ command: runtime("win-x64", "node.exe"), args: [index, "--http-port=8123"], env: { A: "1" } });

    // An old Node.js named by its full path counts too; a path with variables is the client's business.
    if (existsSync(csc)) {
      writeFileSync(join(project, ".mcp.json"), JSON.stringify({ mcpServers: { "godot-mcp-pro": { command: oldNode(), args: [index] } } }));
      expect((await cmd("doctor")).out).toContain("starts Node.js 16.20.2");
      expect((await cmd("repair")).code).toBe(0);
      expect(entry().command).toBe(runtime("win-x64", "node.exe"));
    }
    const variable = { command: "C:/Users/${env:USERNAME}/runtime/win-x64/node.exe", args: [index] };
    writeFileSync(join(project, ".mcp.json"), JSON.stringify({ mcpServers: { "godot-mcp-pro": variable } }));
    expect((await cmd("--yes")).code).toBe(0);
    expect(entry()).toEqual(variable);
    rmSync(join(project, ".mcp.json"));
    expect((await cmd("--yes")).code).toBe(0);

    const moved = join(pkg, "..", "moved");
    for (let tries = 1; ; tries++) {
      try {
        renameSync(pkg, moved);
        break;
      } catch (e) {
        // On Windows another program, such as a virus scanner, may hold the folder for a moment.
        if (!["EPERM", "EBUSY"].includes((e as NodeJS.ErrnoException).code ?? "") || tries >= 20) throw e;
        await new Promise((resolve) => setTimeout(resolve, 250));
      }
    }
    pkg = moved;
    expect((await cmd("doctor")).code).toBe(1);
    expect((await cmd("repair")).code).toBe(0);
    expect(entry().command).toBe(runtime("win-x64", "node.exe"));
    expect((await cmd("doctor")).out).toContain("The setup is fine.");
  });

  it("prefers the Node.js of the computer, and leaves the user's own command alone", async () => {
    addRuntime();
    const withNode = { PATH: `${resolve(process.execPath, "..")}${delimiter}${cleanPath}` };
    const file = join(pkg, "setup.cmd");
    const first = await launch(file, ["setup", "--yes"], withNode);
    expect(first.code, first.out).toBe(0);
    expect(entry().command).toBe("node");

    const own = { mcpServers: { "godot-mcp-pro": { command: process.execPath, args: entry().args } } };
    writeFileSync(join(project, ".mcp.json"), JSON.stringify(own));
    expect((await cmd("setup", "--yes")).code).toBe(0);
    expect(entry().command).toBe(process.execPath);
  });

  it("does not run a node.exe that lies in the project", async () => {
    addRuntime();
    copyFileSync(process.execPath, join(project, "node.exe"));
    const r = await cmd("setup", "--yes");
    expect(r.out).toContain("the copy in this folder");
    expect(r.code).toBe(0);
    expect(entry().command).toBe(runtime("win-x64", "node.exe"));
  });

  it("does not turn a misplaced command into a setup", async () => {
    addRuntime();
    for (const args of [
      ["--project", project, "doctor", "--json"], ["--yes", "doctor"], ["--yes", "--json"], ["--yes", "--list"],
      ["setup", "--project", project, "more", "--yes"], ["--yes", "--dry-run=false"],
    ]) {
      const r = await cmd(...args);
      expect(r.code, args.join(" ") + r.out).toBe(1);
      expect(existsSync(join(project, ".mcp.json")), args.join(" ")).toBe(false);
      expect(existsSync(join(project, "addons"))).toBe(false);
    }
    expect((await cmd("--yes")).code).toBe(0);
    expect(entry().command).toBe(runtime("win-x64", "node.exe"));
  });

  it.runIf(existsSync(csc))("does not use a Node.js older than 18", async () => {
    addRuntime();
    const r = await launch(join(pkg, "setup.cmd"), ["setup", "--yes"], { PATH: `${resolve(oldNode(), "..")}${delimiter}${cleanPath}` });
    expect(r.code, r.out).toBe(0);
    expect(entry().command).toBe(runtime("win-x64", "node.exe"));
  });

  it("says what to do when node.exe is missing or does not start", async () => {
    const missing = await cmd("doctor");
    expect(missing.code).toBe(1);
    expect(missing.out).toContain("node.exe is missing");
    expect(missing.out).toContain("https://nodejs.org");
    mkdirSync(runtime("win-x64"), { recursive: true });
    writeFileSync(runtime("win-x64", "node.exe"), "not a program");
    const blocked = await cmd("doctor");
    expect(blocked.code).toBe(1);
    expect(blocked.out).toContain("did not start");
    expect(blocked.out).toContain("https://nodejs.org");
  });
});

describe("setup.sh", () => {
  let site: Server;
  let mirror: string;
  let archive: Buffer;
  let serve: "file" | "cut" | "missing";
  let asked: number;

  beforeAll(async () => {
    // Stands in for the official archive: "node" starts the one of this test.
    const name = `node-v${/^version=(.*)$/m.exec(readFileSync(join(LAUNCHERS, "setup.sh"), "utf8").replace(/\r/g, ""))![1]}-linux-x64`;
    const dir = join(root, "archive");
    mkdirSync(join(dir, name, "bin"), { recursive: true });
    writeFileSync(join(dir, name, "bin", "node"), `#!/bin/sh\nexec "${process.execPath.replace(/\\/g, "/")}" "$@"\n`);
    chmodSync(join(dir, name, "bin", "node"), 0o755);
    writeFileSync(join(dir, name, "LICENSE"), "license\n");
    writeFileSync(join(dir, name, "README.md"), "x".repeat(200_000));
    if (sh) spawnSync(sh, ["-c", `tar -czf a.tar.gz ${name}`], { cwd: dir, env: { ...process.env, PATH: cleanPath } });
    archive = existsSync(join(dir, "a.tar.gz")) ? readFileSync(join(dir, "a.tar.gz")) : Buffer.alloc(0);
    site = createServer((_req, res) => {
      asked++;
      if (serve === "missing") return void res.writeHead(404).end();
      res.writeHead(200, { "content-length": archive.length });
      if (serve === "file") return void res.end(archive);
      res.write(archive.subarray(0, archive.length >> 1), () => setTimeout(() => res.destroy(), 100));
    });
    await new Promise<void>((done) => site.listen(0, "127.0.0.1", done));
    mirror = `http://127.0.0.1:${(site.address() as AddressInfo).port}`;
  });
  afterAll(() => void site.close());

  beforeEach(() => {
    serve = "file";
    asked = 0;
  });

  /** The launcher, on "Linux x64", expecting the archive above. */
  function prepare(sum = createHash("sha256").update(archive).digest("hex")): void {
    const file = join(pkg, "setup.sh");
    const text = readFileSync(file, "utf8");
    const changed = text.replace(/(platform=linux-x64 size=\d+ sha256=)\w+/, `$1${sum}`).replace('"$(uname -s)/$(uname -m)"', '"Linux/x86_64"');
    expect(changed).not.toBe(text);
    writeFileSync(file, changed);
  }
  const run = (args: string[], extra: NodeJS.ProcessEnv = {}) =>
    launch(join(pkg, "setup.sh"), args, { GMP_NODE_MIRROR: mirror, ...extra });
  const nothingLeft = () => expect(existsSync(runtime())).toBe(false);

  it("fetches Node.js into the package once, and starts the setup with it", async ({ skip }) => {
    if (!sh) skip();
    prepare();
    const r = await run(["--version", "--yes"]);
    expect(r.out).toContain("Node.js is not installed.");
    expect(r.out).toMatch(/^1\.\d+\.\d+$/m);
    expect(r.code).toBe(0);
    expect(readdirSync(runtime())).toEqual(["linux-x64"]);
    expect(readdirSync(runtime("linux-x64")).sort()).toEqual(["LICENSE", "node"]);
    extract();
    prepare();
    const again = await run(["--version"]);
    expect(again.code, again.out).toBe(0);
    expect(asked).toBe(1);
  });

  it("downloads nothing without a yes", async ({ skip }) => {
    if (!sh) skip();
    prepare();
    const r = await run(["doctor"]);
    expect(r.code).toBe(1);
    expect(r.out).toContain("Nothing was downloaded");
    expect(r.out).toContain("https://nodejs.org");
    for (const option of ["--dry-run", "--dry-run=true"]) {
      const dry = await run(["setup", option, "--yes"]);
      expect(dry.code).toBe(1);
      expect(dry.out).toContain("a dry run changes nothing");
    }
    expect(asked).toBe(0);
    nothingLeft();
  });

  it("keeps other files in the folder, and stdout for the answer", async ({ skip }) => {
    if (!sh) skip();
    prepare();
    mkdirSync(runtime("linux-x64"), { recursive: true });
    writeFileSync(runtime("linux-x64", "mine.txt"), "x");
    const r = await run(["--version", "--yes"]);
    expect(r.stdout.trim()).toMatch(/^1\.\d+\.\d+$/);
    expect(readdirSync(runtime("linux-x64")).sort()).toEqual(["LICENSE", "mine.txt", "node"]);
  });

  it("does not write through a link, or over a folder", async ({ skip }) => {
    if (!sh) skip();
    prepare();
    const shared = join(home, "shared");
    mkdirSync(shared);
    writeFileSync(join(shared, "node"), "theirs");
    mkdirSync(runtime());
    symlinkSync(shared, runtime("linux-x64"), "junction");
    const r = await run(["--version", "--yes"]);
    expect(r.code).toBe(1);
    expect(r.out).toContain("Remove it first");
    expect(readdirSync(shared)).toEqual(["node"]);
    expect(readFileSync(join(shared, "node"), "utf8")).toBe("theirs");
    rmSync(runtime("linux-x64"));
    mkdirSync(runtime("linux-x64", "node"), { recursive: true });
    writeFileSync(runtime("linux-x64", "LICENSE"), "old");
    expect((await run(["--version", "--yes"])).code).toBe(1);
    expect(readFileSync(runtime("linux-x64", "LICENSE"), "utf8")).toBe("old");
    expect(asked).toBe(0);
  });

  it("deletes a file with another checksum", async ({ skip }) => {
    if (!sh) skip();
    prepare("0".repeat(64));
    const r = await run(["setup", "--yes"]);
    expect(r.code).toBe(1);
    expect(r.out).toContain("not the expected file");
    nothingLeft();
  });

  it.each(["cut", "missing", "offline"])("leaves nothing behind when the download fails (%s)", async (how) => {
    if (!sh) return;
    prepare();
    if (how !== "offline") serve = how as typeof serve;
    const r = await run(["setup", "--yes"], how === "offline" ? { GMP_NODE_MIRROR: "http://127.0.0.1:9" } : {});
    expect(r.code).toBe(1);
    expect(r.out).toContain("The download did not finish.");
    expect(r.out).toContain("nothing was left behind");
    expect(r.out).toContain("https://nodejs.org");
    nothingLeft();
  });

  it("replaces a Node.js that is too old, and uses a newer one as it is", async ({ skip }) => {
    if (!sh) skip();
    prepare();
    const bin = join(home, "bin");
    mkdirSync(bin);
    const fake = (version: string) => {
      writeFileSync(join(bin, "node"), `#!/bin/sh\n[ "$1" = -p ] && { case "$2" in *">= 18") [ ${version} -ge 18 ] && echo true;; esac; exit; }\n[ "$1" = --version ] && { echo v${version}.0.0; exit; }\necho "own node $2"\n`);
      chmodSync(join(bin, "node"), 0o755);
    };
    const PATH = `${bin}${delimiter}${cleanPath}`;
    fake("16");
    const old = await run(["doctor"], { PATH });
    expect(old.out).toContain("Your Node.js (v16.0.0) is too old");
    fake("22");
    const own = await run(["doctor"], { PATH });
    expect(own.out).toContain("own node doctor");
    expect(asked).toBe(0);
  });

  it("does not use Node.js 26.0.0 to 26.15.0 (CVE-2026-143945), also not an older copy in the folder", async ({ skip }) => {
    if (!sh) skip();
    prepare();
    // The Node.js of this test, which answers as if it were another version.
    const as = (dir: string, version: string) => {
      mkdirSync(dir, { recursive: true });
      const real = process.execPath.replace(/\\/g, "/");
      writeFileSync(join(dir, "node"), `#!/bin/sh
[ "$1" = -p ] && exec "${real}" -p "const process = { versions: { node: '${version}' } }; $2"
[ "$1" = --version ] && { echo v${version}; exit; }
echo "own node $2"
`);
      chmodSync(join(dir, "node"), 0o755);
    };
    const bin = join(home, "bin");
    const PATH = `${bin}${delimiter}${cleanPath}`;
    for (const version of ["26.0.0", "26.9.1", "26.15.0"]) {
      as(bin, version);
      const r = await run(["doctor"], { PATH });
      expect(r.code, version).toBe(1);
      expect(r.out).toContain(`Your Node.js (v${version}) has a critical fault (CVE-2026-143945)`);
    }
    for (const version of ["18.0.0", "24.15.0", "25.2.0", "26.15.1", "26.16.0", "27.0.0"]) {
      as(bin, version);
      expect((await run(["doctor"], { PATH })).out, version).toContain("own node doctor");
    }
    expect(asked).toBe(0);
    as(runtime("linux-x64"), "26.15.0");
    const r = await run(["--version", "--yes"]);
    expect(r.out).toContain("The Node.js in this folder (v26.15.0) has a critical fault");
    expect(r.stdout.trim()).toMatch(/^1\.\d+\.\d+$/);
    expect(asked).toBe(1);
    // With a good copy in the folder it still says what is wrong with the other one.
    as(bin, "26.15.0");
    as(runtime("linux-x64"), "26.15.1");
    const again = await run(["doctor"], { PATH });
    expect(again.out).toContain("Your Node.js (v26.15.0) has a critical fault (CVE-2026-143945)");
    expect(again.out).toContain("own node doctor");
    expect(asked).toBe(1);
  });
});

describe("Node.js versions", () => {
  // Windows starts no script under the name node.exe.
  it.skipIf(WIN)("a client does not get a faulty copy that is still in the folder", () => {
    const path = process.env.PATH;
    const put = (file: string, version: string) => {
      mkdirSync(resolve(file, ".."), { recursive: true });
      writeFileSync(file, `#!/bin/sh\necho ${version}\n`);
      chmodSync(file, 0o755);
    };
    const own = runtime(`${process.platform}-${process.arch}`, "node");
    try {
      process.env.PATH = `${join(home, "bin")}${delimiter}${cleanPath}`;
      put(join(home, "bin", "node"), "26.15.0");
      put(own, "26.15.0");
      expect(nodeCommand(join(pkg, "server"))).toBe(process.execPath);
      const other = join(home, "other");
      put(join(other, "runtime", `${process.platform}-${process.arch}`, "node"), "26.15.1");
      expect(nodeCommand(join(other, "server"))).toBe(join(other, "runtime", `${process.platform}-${process.arch}`, "node"));
    } finally {
      process.env.PATH = path;
    }
  });

  const versions: [string, boolean][] = [
    ["16.20.2", false], ["18.0.0", true], ["22.22.0", true], ["24.15.0", true], ["26.0.0", false], ["26.9.1", false],
    ["26.15.0", false], ["26.15.1", true], ["26.16.0", true], ["27.0.0", true],
  ];
  it.each(versions)("%s: usable %s, in the setup and in setup.cmd", (version, good) => {
    expect(usable(version)).toBe(good);
    const code = /-e "(var v=.*?)" >nul/.exec(readFileSync(join(LAUNCHERS, "setup.cmd"), "utf8"))![1];
    let exit = -1;
    new Function("process", code)({ versions: { node: version }, exit: (n: number) => (exit = n) });
    expect(exit).toBe(good ? 0 : version.startsWith("26.") ? 26 : 1);
  });
});
