import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { spawn, spawnSync } from "child_process";
import { copyFileSync, cpSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, symlinkSync, writeFileSync } from "fs";
import { tmpdir } from "os";
import { dirname, join, resolve } from "path";

// The whole setup as a user runs it: a child process with its own home
// folder, a project in a folder with Japanese characters and a space.

// Each command starts servers and reads the process list.
vi.setConfig({ testTimeout: 120_000 });

const SERVER = resolve(import.meta.dirname!, "..");
const SETUP = join(SERVER, "build", "setup.js");
const INDEX = join(SERVER, "build", "index.js").replace(/\\/g, "/");
const PLUGIN = resolve(SERVER, "..", "addons", "godot_mcp");

const PROJECT_GODOT = `; Engine configuration file.

config_version=5

[application]

config/name="テスト \\"Game\\""
config/features=PackedStringArray("4.8", "Forward Plus")

[input]

jump={
"deadzone": 0.5,
"events": []
}
`;

let root: string;
let home: string;
let project: string;

function env(): NodeJS.ProcessEnv {
  const e: NodeJS.ProcessEnv = {
    ...process.env,
    HOME: home,
    USERPROFILE: home,
    APPDATA: join(home, "AppData", "Roaming"),
    XDG_DATA_HOME: join(home, ".local", "share"),
    TEMP: join(home, "tmp"),
    TMP: join(home, "tmp"),
    TMPDIR: join(home, "tmp"),
  };
  for (const k of Object.keys(e)) if (/^(GODOT_|CODEX_HOME|CLINE_)/.test(k)) delete e[k];
  return e;
}

function run(...args: string[]) {
  const r = spawnSync(process.execPath, [SETUP, ...args], {
    encoding: "utf8",
    env: env(),
    cwd: project,
    timeout: 60000,
  });
  return { out: r.stdout + r.stderr, code: r.status };
}

const read = (...p: string[]) => readFileSync(join(project, ...p), "utf8");
const write = (text: string, ...p: string[]) => {
  const f = join(...p);
  mkdirSync(dirname(f), { recursive: true });
  writeFileSync(f, text);
};
const entry = () => JSON.parse(read(".mcp.json")).mcpServers["godot-mcp-pro"];

beforeEach(() => {
  root = mkdtempSync(join(tmpdir(), "gmp-setup-"));
  home = join(root, "home");
  project = join(root, "ゲーム 開発", "my game");
  mkdirSync(join(home, "tmp"), { recursive: true });
  mkdirSync(project, { recursive: true });
  writeFileSync(join(project, "project.godot"), PROJECT_GODOT);
});
afterEach(() => rmSync(root, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 }));

describe("setup", () => {
  it("installs, enables, configures, checks, and undo removes every trace", () => {
    const r = run("setup", "--yes");
    expect(r.out).toContain("Next:");
    expect(r.code).toBe(0);
    expect(existsSync(join(project, "addons/godot_mcp/plugin.cfg"))).toBe(true);
    expect(read("project.godot")).toBe(
      PROJECT_GODOT + '\n[editor_plugins]\n\nenabled=PackedStringArray("res://addons/godot_mcp/plugin.cfg")\n'
    );
    expect(entry()).toEqual({ command: "node", args: [INDEX] });

    const again = run("setup", "--yes");
    expect(again.out).toContain("Everything is already in place.");
    expect(again.code).toBe(0);

    const doctor = run("doctor");
    expect(doctor.out).toContain("The setup is fine.");
    expect(doctor.code).toBe(0);

    const undo = run("undo");
    expect(undo.code).toBe(0);
    expect(read("project.godot")).toBe(PROJECT_GODOT);
    expect(existsSync(join(project, "addons"))).toBe(false);
    expect(existsSync(join(project, ".mcp.json"))).toBe(false);
    expect(run("undo").out).toContain("Nothing to undo");
  });

  it("guides through the choices on a terminal", async () => {
    write(`[${project.replace(/\\/g, "/")}]\n\nfavorite=false\n`, home, "AppData/Roaming/Godot/projects.cfg");
    write(`[${project.replace(/\\/g, "/")}]\n\nfavorite=false\n`, home, ".local/share/godot/projects.cfg");
    write(`[${project.replace(/\\/g, "/")}]\n\nfavorite=false\n`, home, "Library/Application Support/Godot/projects.cfg");
    const answers: Array<[string, string]> = [
      ["Number, or the folder", "7"], // not in the list: asks again
      ["Number, or the folder", "1"],
      ["Numbers separated by commas", "1, 4"],
      ["Go ahead? [Y/n]", ""],
      ["press Enter (s = skip)", "s"],
    ];
    const tty = "data:text/javascript,process.stdin.isTTY=true;process.stdout.isTTY=true";
    const child = spawn(process.execPath, ["--import", tty, SETUP, "setup"], { env: env(), cwd: home });
    let out = "";
    let from = 0;
    child.stderr.on("data", (d) => (out += d));
    child.stdout.on("data", (d) => {
      out += d;
      const next = answers[0];
      const at = next ? out.indexOf(next[0], from) : -1;
      if (at >= 0) {
        from = at + next[0].length;
        answers.shift();
        child.stdin.write(next[1] + "\n");
      }
    });
    const code = await new Promise((r) => child.on("close", r));
    expect(out).toContain("There is no project.godot there.");
    expect(answers).toEqual([]);
    expect(code).toBe(0);
    expect(entry().args).toEqual([INDEX]);
    expect(JSON.parse(read(".cursor", "mcp.json")).mcpServers["godot-mcp-pro"].type).toBe("stdio");
  });

  it("changes nothing in a dry run", () => {
    const r = run("setup", "--yes", "--dry-run");
    expect(r.out).toContain("Dry run");
    expect(read("project.godot")).toBe(PROJECT_GODOT);
    expect(existsSync(join(project, "addons"))).toBe(false);
    expect(existsSync(join(home, ".godot-mcp-pro"))).toBe(false);
  });

  it("updates an old plugin, keeps its .uid files and the user's arguments and env", () => {
    cpSync(PLUGIN, join(project, "addons/godot_mcp"), { recursive: true });
    const cfg = read("addons/godot_mcp/plugin.cfg").replace(/version="[^"]*"/, 'version="1.20.0"');
    write(cfg, project, "addons/godot_mcp/plugin.cfg");
    write("uid://mine\n", project, "addons/godot_mcp/plugin.gd.uid");
    write("old", project, "addons/godot_mcp/removed_long_ago.gd");
    write(
      JSON.stringify({
        mcpServers: {
          other: { command: "x", env: { KEY: "secret" } },
          "godot-mcp-pro": {
            command: "node",
            args: [join(root, "old", "godot-mcp-pro-v1.20.0", "server", "build", "index.js"), "--http-port=8123"],
            env: { GODOT_MCP_PORT: "6505", FOO: "1" },
          },
        },
      }),
      project, ".mcp.json"
    );
    const r = run("setup", "--yes");
    expect(r.out).toContain("v1.20.0 ->");
    expect(read("addons/godot_mcp/plugin.gd.uid")).toBe("uid://mine\n");
    expect(existsSync(join(project, "addons/godot_mcp/removed_long_ago.gd"))).toBe(false);
    expect(entry()).toEqual({
      command: "node", args: [INDEX, "--http-port=8123"], env: { GODOT_MCP_PORT: "6505", FOO: "1" },
    });
    expect(JSON.parse(read(".mcp.json")).mcpServers.other.env.KEY).toBe("secret");
    expect(run("doctor").out).toContain("pins GODOT_MCP_PORT=6505");

    expect(run("repair", "--unpin-port").code).toBe(0);
    expect(entry().env).toEqual({ FOO: "1" });
    expect(run("undo").code).toBe(0); // repair
    expect(run("undo").code).toBe(0); // setup
    expect(read("addons/godot_mcp/plugin.cfg")).toContain("1.20.0");
    expect(existsSync(join(project, "addons/godot_mcp/removed_long_ago.gd"))).toBe(true);
    expect(entry().args[0]).toContain("v1.20.0");
  });

  it("refuses to replace a newer plugin", () => {
    write('[plugin]\nversion="99.0.0"\n', project, "addons/godot_mcp/plugin.cfg");
    const r = run("setup", "--yes");
    expect(r.code).toBe(1);
    expect(r.out).toContain("newer plugin");
    expect(read("project.godot")).toBe(PROJECT_GODOT);
  });

  it("puts everything back when a later step fails", () => {
    // A folder where Cursor's config file should go: planned, then impossible.
    write("x", project, ".cursor");
    const r = run("setup", "--yes", "--client", "claude-code,cursor");
    expect(r.code).toBe(1);
    expect(r.out).toContain("put back");
    expect(read("project.godot")).toBe(PROJECT_GODOT);
    expect(existsSync(join(project, ".mcp.json"))).toBe(false);
    expect(existsSync(join(project, "addons/godot_mcp"))).toBe(false);
  });

  it("names the missing project instead of guessing", () => {
    const r = run("setup", "--yes", "--project", home);
    expect(r.code).toBe(1);
    expect(r.out).toContain("No project.godot");
  });
});

describe("client configs", () => {
  it("never overwrites a file it cannot parse, and says what to paste", () => {
    const broken = '{ "mcpServers": { "other": { "command": "x" ';
    write(broken, project, ".mcp.json");
    const r = run("configure", "--client", "claude-code");
    expect(r.code).toBe(1);
    expect(r.out).toContain("not valid JSON");
    expect(r.out).toContain('"godot-mcp-pro"');
    expect(read(".mcp.json")).toBe(broken);
  });

  it("keeps comments, tabs, CRLF, BOM and trailing commas", () => {
    const text =
      '\ufeff{\r\n\t// my servers\r\n\t"mcpServers": {\r\n\t\t"other": { "command": "x" }, // keep\r\n\t},\r\n}\r\n';
    write(text, project, ".mcp.json");
    expect(run("configure", "--client", "claude-code").code).toBe(0);
    const after = read(".mcp.json");
    expect(after.startsWith("\ufeff{\r\n\t// my servers\r\n")).toBe(true);
    expect(after).toContain("// keep");
    expect(after).toContain(INDEX);
    expect(after.replace(/\r\n/g, "")).not.toContain("\n");
    expect(run("undo").code).toBe(0);
    expect(read(".mcp.json")).toBe(text);
  });

  it("does not take another server for ours because setup runs in our folder", () => {
    const other = { mcpServers: { other: { command: "node", args: ["build/index.js"], cwd: join(root, "other") } } };
    write(JSON.stringify(other), project, ".mcp.json");
    const r = spawnSync(process.execPath, [SETUP, "setup", "--yes", "--client", "claude-code", "--project", project], { encoding: "utf8", env: env(), cwd: SERVER });
    expect(r.status, r.stdout + r.stderr).toBe(0);
    expect(JSON.parse(read(".mcp.json")).mcpServers.other).toEqual(other.mcpServers.other);
    expect(entry().args).toEqual([INDEX]);
  });

  it("edits only our table in Codex's config.toml", () => {
    const toml =
      'model = "gpt"\n\n[mcp_servers.other]\ncommand = "x" # keep\n\n[mcp_servers.godot-mcp-pro]\ncommand = "node"\nargs = [\n  "/old/godot-mcp-pro/server/build/index.js", # old\n  "--http-port=8123",\n]\nstartup_timeout_sec = 30\n\n[mcp_servers.godot-mcp-pro.env]\nFOO = "1"\n\n[tui]\ntheme = "a"\n';
    const file = join(home, ".codex", "config.toml");
    write(toml, file);
    expect(run("configure", "--client", "codex").code).toBe(0);
    const after = readFileSync(file, "utf8");
    expect(after).toContain(`args = ["${INDEX}", "--http-port=8123"]`);
    expect(after).toContain('command = "x" # keep');
    expect(after).toContain('[mcp_servers.godot-mcp-pro.env]\nFOO = "1"');
    expect(after.endsWith('[tui]\ntheme = "a"\n')).toBe(true);
    expect(existsSync(join(project, ".mcp.json"))).toBe(false);
  });

  it("writes every client once and doctor accepts all of them", () => {
    expect(run("setup", "--yes", "--client", "all").code).toBe(0);
    const j = JSON.parse(run("doctor", "--json").out);
    expect(j.ok).toBe(true);
    const configs = j.checks.filter((c: any) => c.id.startsWith("config:"));
    expect(configs.length).toBe(10); // 11 clients, .mcp.json is shared
    expect(configs.every((c: any) => c.status === "ok")).toBe(true);
    expect(JSON.parse(read("opencode.json")).mcp["godot-mcp-pro"].command).toEqual(["node", INDEX]);
    expect(run("undo").code).toBe(0);
    expect(existsSync(join(home, ".codex", "config.toml"))).toBe(false);
  });

  it("also writes the client files it finds in the project, and keeps what is in them", () => {
    write('{\n  // mine\n  "mcpServers": { "other": { "command": "x" } }\n}\n', project, ".cursor", "mcp.json");
    write('{ "theme": "dark" }\n', project, ".gemini", "settings.json");
    write('{ "mcpServers": {} }\n', home, ".cursor", "mcp.json");
    write('model = "gpt"\n', home, ".codex", "config.toml");
    const r = run("configure");
    expect(r.code).toBe(0);
    expect(entry().args).toEqual([INDEX]);
    const cursor = read(".cursor", "mcp.json");
    expect(cursor).toContain("// mine");
    expect(cursor).toMatch(/"other": \{\s*"command": "x"\s*\}/);
    expect(cursor).toContain(INDEX);
    const gemini = JSON.parse(read(".gemini", "settings.json"));
    expect(gemini.theme).toBe("dark");
    expect(gemini.mcpServers["godot-mcp-pro"].args).toEqual([INDEX]);
    // The user's own files are named, not written.
    expect(r.out).toMatch(/not changed: .*Codex.*--client .*codex/);
    expect(readFileSync(join(home, ".codex", "config.toml"), "utf8")).toBe('model = "gpt"\n');
    expect(readFileSync(join(home, ".cursor", "mcp.json"), "utf8")).toBe('{ "mcpServers": {} }\n');
    // Nothing more to do the second time; undo takes it all back.
    expect(run("configure").out).toContain("Already configured");
    expect(run("undo").code).toBe(0);
    expect(existsSync(join(project, ".mcp.json"))).toBe(false);
    expect(read(".cursor", "mcp.json")).toContain("// mine");
    expect(read(".cursor", "mcp.json")).not.toContain("godot-mcp-pro");
  });

  it("adds a client found later, and no second entry next to a user-wide one", () => {
    run("configure");
    write('{ "mcpServers": {} }\n', project, ".cursor", "mcp.json");
    expect(run("configure").code).toBe(0);
    expect(read(".cursor", "mcp.json")).toContain(INDEX);
    write('{ "mcpServers": {} }\n', project, ".cursor", "mcp.json");
    write(JSON.stringify({ mcpServers: { "godot-mcp-pro": { command: "node", args: [INDEX] } } }), home, ".cursor", "mcp.json");
    expect(run("configure").code).toBe(0);
    expect(read(".cursor", "mcp.json")).not.toContain(INDEX);
  });

  it("takes nothing for a project file in the home folder", () => {
    write("{}\n", home, ".cursor", "mcp.json");
    write("{}\n", home, ".gemini", "settings.json");
    const link = join(dirname(home), "link-to-home");
    symlinkSync(home, link, "junction");
    const spellings = process.platform === "win32" ? [home, home.toUpperCase(), link] : [home, link];
    for (const spelling of spellings) {
      const r = run("configure", spelling);
      expect(r.code, r.out).toBe(0);
      expect(readFileSync(join(home, ".cursor", "mcp.json"), "utf8")).toBe("{}\n");
      expect(readFileSync(join(home, ".gemini", "settings.json"), "utf8")).toBe("{}\n");
    }
  });

  it("does not take an .mcp.json as a sign of VS Code", () => {
    write('{ "mcpServers": { "other": { "command": "x" } } }\n', project, ".mcp.json");
    expect(run("configure").code).toBe(0);
    expect(entry().tools).toBeUndefined();
  });

});

describe("next to the full version", () => {
  // Stands in for it: setup goes by the name in the package.json. The server is ours.
  let full: string;
  beforeEach(() => {
    const dir = join(root, "full", "server");
    write('{ "name": "godot-mcp-pro" }', dir, "package.json");
    mkdirSync(join(dir, "build"));
    copyFileSync(INDEX, join(dir, "build", "index.js"));
    full = join(dir, "build", "index.js").replace(/\\/g, "/");
  });
  const config = (command = "node") => JSON.stringify({ mcpServers: { "godot-mcp-pro": { command, args: [full] } } });

  it.each(["setup", "configure", "repair"])("%s leaves its entry alone and says why", (command) => {
    write(config(), project, ".mcp.json");
    const r = run(command, ...(command === "setup" ? ["--yes"] : []), "--client", "claude-code");
    expect(r.out).toContain("full version");
    expect(read(".mcp.json")).toBe(config());
    expect(read("project.godot")).toBe(PROJECT_GODOT);
    expect(existsSync(join(project, "addons"))).toBe(false);
  });

  it("sets up the other clients", () => {
    write(config(), project, ".mcp.json");
    expect(run("setup", "--yes", "--client", "claude-code,cursor").code).toBe(0);
    expect(read(".mcp.json")).toBe(config());
    expect(read(".cursor", "mcp.json")).toContain(INDEX);
  });

  it("knows its entry under another name, too", () => {
    const text = JSON.stringify({ mcpServers: { godot: { command: "node", args: [full] } } });
    write(text, project, ".mcp.json");
    expect(run("setup", "--yes", "--client", "claude-code").code).toBe(1);
    expect(read(".mcp.json")).toBe(text);
  });

  it("doctor is content with it", () => {
    run("setup", "--yes", "--client", "claude-code");
    write(config(), project, ".mcp.json");
    const r = run("doctor");
    expect(r.out).toContain("starts the full version");
    expect(r.code, r.out).toBe(0);
  });

  it.each([
    { command: "node", args: ["${HOME}/godot-mcp-pro/server/build/index.js"] },
    { command: "./start-godot-mcp.sh", args: [] },
    { command: "node", args: ["build/index.js"] },
  ])("leaves an entry that only the client can read (%o)", (raw) => {
    const text = JSON.stringify({ mcpServers: { "godot-mcp-pro": raw } });
    write(text, project, ".mcp.json");
    const r = run("setup", "--yes", "--client", "claude-code");
    expect(r.code).toBe(1);
    expect(r.out).toContain("may be the full version");
    expect(read(".mcp.json")).toBe(text);
    expect(existsSync(join(project, "addons"))).toBe(false);
  });

  it("finds it from the folder that the entry names", () => {
    const text = JSON.stringify({ mcpServers: { "godot-mcp-pro": { command: "node", args: ["build/index.js"], cwd: join(root, "full", "server") } } });
    write(text, project, ".mcp.json");
    const r = run("setup", "--yes", "--client", "claude-code");
    expect(r.out).toContain("already set up here");
    expect(read(".mcp.json")).toBe(text);
  });

  it("doctor starts it from that folder, too", () => {
    run("setup", "--yes", "--client", "claude-code");
    write(JSON.stringify({ mcpServers: { "godot-mcp-pro": { command: "node", args: ["build/index.js"], cwd: join(root, "full", "server") } } }), project, ".mcp.json");
    const r = run("doctor");
    expect(r.out).toContain("starts the full version");
    expect(r.out).toContain("starts with 63 tools");
    expect(r.code, r.out).toBe(0);
  });

  it("undo leaves the plugin to it when it was set up later", () => {
    run("setup", "--yes", "--client", "claude-code");
    write(config(), project, ".mcp.json");
    const r = run("undo");
    expect(r.code).toBe(1);
    expect(r.out).toContain("uses the plugin in");
    expect(existsSync(join(project, "addons", "godot_mcp", "plugin.cfg"))).toBe(true);
  });

  it("undo leaves the plugin to it when only another client uses it", () => {
    run("setup", "--yes", "--client", "claude-code");
    write(config(), project, ".cursor", "mcp.json");
    expect(run("undo").code).toBe(1);
    expect(existsSync(join(project, "addons", "godot_mcp", "plugin.cfg"))).toBe(true);
    expect(entry().args).toEqual([INDEX]);
    expect(run("undo", "--force").code).toBe(0);
    expect(existsSync(join(project, "addons"))).toBe(false);
  });

  it("undo leaves the plugin when a client connects by URL", () => {
    run("setup", "--yes", "--client", "claude-code");
    write('{"mcpServers":{"godot-mcp-pro":{"url":"http://127.0.0.1:8001/mcp"}}}', project, ".cursor", "mcp.json");
    expect(run("undo").code).toBe(1);
    expect(existsSync(join(project, "addons", "godot_mcp", "plugin.cfg"))).toBe(true);
  });

  it("knows it while its build is missing", () => {
    rmSync(join(root, "full", "server", "build"), { recursive: true });
    write(config(), project, ".mcp.json");
    expect(run("setup", "--yes", "--client", "claude-code").code).toBe(1);
    expect(read(".mcp.json")).toBe(config());
  });

  it("keeps an entry whose script is there but belongs to no package that it knows", () => {
    const text = config().replace(full, join(root, "bin", "index.js").replace(/\\/g, "/"));
    write("", root, "bin", "index.js");
    write(text, project, ".mcp.json");
    expect(run("setup", "--yes", "--client", "claude-code").code).toBe(1);
    expect(read(".mcp.json")).toBe(text);
  });

  it("finds it under another name with a path from the project folder", () => {
    cpSync(join(root, "full", "server"), join(project, "tools", "server"), { recursive: true });
    const text = JSON.stringify({ mcpServers: { godot: { command: "node", args: ["./tools/server/build/index.js"] } } });
    write(text, project, ".mcp.json");
    expect(run("setup", "--yes", "--client", "claude-code").out).toContain("already set up here");
    expect(read(".mcp.json")).toBe(text);
  });

  it("repair leaves the plugin alone when the entry may be the full version", () => {
    const text = config().replace(full, "${HOME}/godot-mcp-pro/server/build/index.js");
    write(text, project, ".mcp.json");
    expect(run("repair").code).toBe(1);
    expect(existsSync(join(project, "addons"))).toBe(false);
  });

  it("repair leaves the plugin to the full version, whatever is wrong with it", () => {
    write(config(), project, ".mcp.json");
    const r = run("repair"); // the plugin is missing
    expect(r.code).toBe(1);
    expect(r.out).toContain("Run the repair of the package it belongs to");
    expect(read("project.godot")).toBe(PROJECT_GODOT);
    expect(existsSync(join(project, "addons"))).toBe(false);
  });

  it("takes over with --force", () => {
    write(config(), project, ".mcp.json");
    expect(run("setup", "--yes", "--client", "claude-code", "--force").code).toBe(0);
    expect(entry().args).toEqual([INDEX]);
  });

  it("takes over the entry when the full version is gone", () => {
    write(config(), project, ".mcp.json");
    rmSync(join(root, "full"), { recursive: true });
    expect(run("setup", "--yes", "--client", "claude-code").code).toBe(0);
    expect(entry().args).toEqual([INDEX]);
  });
});

describe("doctor, repair and undo", () => {
  it("finds a config that points nowhere and repairs it", () => {
    run("setup", "--yes");
    write(read(".mcp.json").replace(INDEX, "/gone/godot-mcp-pro/build/index.js"), project, ".mcp.json");
    write(read("project.godot").replace(/\[editor_plugins\][\s\S]*/, ""), project, "project.godot");
    const d = run("doctor");
    expect(d.code).toBe(1);
    expect(d.out).toContain("does not exist");
    expect(d.out).toContain("Plugin enabled: no");
    expect(run("repair").code).toBe(0);
    expect(run("doctor").code).toBe(0);
  });

  it("finds plugin files that are missing or damaged, and puts them back", () => {
    run("setup", "--yes");
    const file = ["addons", "godot_mcp", "plugin.gd"] as const;
    const good = read(...file);
    write(good.replace(/\r?\n/g, "\r\n"), project, ...file);
    expect(run("doctor").out).toContain("The setup is fine."); // Git may change line endings
    write("broken", project, ...file);
    const changed = run("doctor");
    expect(changed.code).toBe(0);
    expect(changed.out).toContain("not as in the package: plugin.gd");
    rmSync(join(project, ...file));
    mkdirSync(join(project, ...file));
    expect(run("doctor").out).toContain("not as in the package: plugin.gd");
    rmSync(join(project, ...file), { recursive: true });
    const missing = run("doctor");
    expect(missing.code).toBe(1);
    expect(missing.out).toContain("files are missing: plugin.gd");
    expect(run("repair").code).toBe(0);
    expect(read(...file)).toBe(good);
    expect(run("doctor").out).toContain("The setup is fine.");
  });

  it("finds a GODOT_MCP_PROJECT that names another project", () => {
    run("setup", "--yes");
    const config = (dir: string) => {
      const j = JSON.parse(read(".mcp.json"));
      j.mcpServers["godot-mcp-pro"].env = { GODOT_MCP_PROJECT: dir };
      write(JSON.stringify(j), project, ".mcp.json");
    };
    config(join(root, "another game"));
    const d = run("doctor");
    expect(d.code).toBe(1);
    expect(d.out).toContain("another game, but this project is");
    config(`${project.replace(/\\/g, "/")}/`);
    expect(run("doctor").code).toBe(0);
  });

  it("does not undo over a later edit unless forced", () => {
    run("setup", "--yes");
    const edited = read(".mcp.json").replace("{", '{ "mine": 1,');
    write(edited, project, ".mcp.json");
    const r = run("undo");
    expect(r.code).toBe(1);
    expect(r.out).toContain("left alone");
    expect(read(".mcp.json")).toBe(edited);
    expect(run("undo", "--force").code).toBe(0);
    expect(existsSync(join(project, ".mcp.json"))).toBe(false);
  });

  it("undoes a project.godot that Godot has saved since, keeping later settings", () => {
    run("setup", "--yes");
    // What an editor session does: adds the plugin's autoloads, rewrites the file.
    const saved = read("project.godot")
      .replace("[input]", '[autoload]\n\nMCPScreenshot="*res://addons/godot_mcp/mcp_screenshot_service.gd"\n\n[input]')
      .replace("[application]", '[application]\n\nrun/main_scene="res://main.tscn"');
    write(saved, project, "project.godot");
    const r = run("undo");
    expect(r.code).toBe(0);
    expect(r.out).toContain("your later changes stay");
    const after = read("project.godot");
    expect(after).not.toContain("godot_mcp");
    expect(after).not.toContain("[autoload]");
    expect(after).not.toContain("[editor_plugins]");
    expect(after).toContain('run/main_scene="res://main.tscn"');
    expect(after).toContain('"deadzone": 0.5');
  });

  it("reads plugin paths with brackets and commas, also when undoing", () => {
    const other = '"res://addons/Puzzle (Pro)/plugin.cfg", "res://addons/a, b/plugin.cfg"';
    const text = `${PROJECT_GODOT}\n[editor_plugins]\n\nenabled=PackedStringArray(${other})\n`;
    write(text, project, "project.godot");
    expect(run("setup", "--yes", "--client", "claude-code").code).toBe(0);
    expect(read("project.godot")).toContain(`enabled=PackedStringArray(${other}, "res://addons/godot_mcp/plugin.cfg")`);
    write(`${read("project.godot")}\n[rendering]\n\nx=1\n`, project, "project.godot"); // saved since
    run("undo");
    expect(read("project.godot")).toContain(`enabled=PackedStringArray(${other})\n`);
    expect(read("project.godot")).toContain("x=1");
  });

  it("previews an undo, and undoes the project it is asked for", () => {
    const second = join(project, "demo"); // a project inside the other
    write(PROJECT_GODOT, second, "project.godot");
    for (const p of [project, second]) expect(run("setup", "--yes", "--client", "claude-code", "--project", p).code).toBe(0);
    const preview = run("undo", "--dry-run");
    expect(preview.out).toContain("nothing is changed");
    expect(existsSync(join(second, "addons", "godot_mcp"))).toBe(true);
    expect(run("undo", "--project", project).code).toBe(0);
    expect(existsSync(join(project, "addons"))).toBe(false);
    expect(existsSync(join(second, "addons", "godot_mcp"))).toBe(true);
    expect(run("undo", "--project", project).out).toContain("Nothing to undo in");
  });

  it("leaves an entry that connects by URL as it is", () => {
    const config = '{"mcpServers":{"godot-mcp-pro":{"type":"http","url":"http://127.0.0.1:8001/mcp"}}}';
    write(config, project, ".mcp.json");
    expect(run("setup", "--yes", "--client", "claude-code").code).toBe(0);
    expect(read(".mcp.json")).toBe(config);
  });

  it("leaves a linked plugin folder alone", () => {
    mkdirSync(join(project, "addons"));
    symlinkSync(PLUGIN, join(project, "addons", "godot_mcp"), "junction");
    const r = run("setup", "--yes");
    expect(r.code).toBe(0);
    expect(r.out).toContain("is a link");
    expect(existsSync(join(PLUGIN, "plugin.cfg"))).toBe(true);
  });

  it("rejects bad options before doing anything", () => {
    expect(run("setup", "--client", "nope").out).toContain("Unknown client: nope");
    expect(run("setup", "--mode", "lite").out).toContain("Unknown option");
    expect(run("setup", "--what").out).toContain("Unknown option");
    expect(run("setup", "--project").out).toContain("needs a value");
  });
});
