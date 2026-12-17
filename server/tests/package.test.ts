import { expect, it, vi } from "vitest";
import { spawn } from "child_process";
import { createHash } from "crypto";
import { existsSync, readFileSync } from "fs";
import { join, resolve } from "path";
import { FREE, FULL_ADDS, PRICE, STORE, VERSION, WEBSITE } from "../src/edition.js";
import { INSTRUCTIONS } from "../src/instructions.js";
import { freePort } from "./free-port.js";

// What a client is told when it connects, and whether the texts for people
// and for AI say the same as the server does.
vi.setConfig({ testTimeout: 60_000 });

const SERVER = resolve(import.meta.dirname!, "..");
const read = (...p: string[]) => readFileSync(join(SERVER, ...p), "utf8").replace(/\r/g, "");
const json = (file: string) => JSON.parse(read(file));

async function session(...calls: Array<{ name: string; arguments?: object }>) {
  const child = spawn(process.execPath, [join(SERVER, "build", "index.js")], {
    env: { ...process.env, GODOT_MCP_PORT: String(await freePort()) },
    cwd: process.env.HOME,
  });
  const exited = new Promise((done) => child.once("exit", done));
  let log = "";
  child.stderr.on("data", (d) => (log += d));
  const send = (message: object) => child.stdin.write(`${JSON.stringify({ jsonrpc: "2.0", ...message })}\n`);
  const answers: any[] = [];
  const requests = [
    { method: "initialize", params: { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "test", version: "1" } } },
    { method: "tools/list" },
    ...calls.map((params) => ({ method: "tools/call", params })),
  ];
  await new Promise<void>((done) => {
    let text = "";
    const next = () => (answers.length < requests.length ? send({ id: answers.length, ...requests[answers.length] }) : done());
    child.stdout.on("data", (d) => {
      text += d;
      const lines = text.split("\n");
      text = lines.pop()!;
      for (const line of lines) {
        answers.push(JSON.parse(line).result);
        if (answers.length === 1) send({ method: "notifications/initialized" });
        next();
      }
    });
    next();
  });
  await vi.waitFor(() => expect(log).toMatch(/started/), 10_000);
  child.stdin.end();
  await exited;
  const [hello, list, ...results] = answers;
  return { hello, tools: list.tools as any[], log, results: results.map((r) => JSON.parse(r.content[0].text)) };
}

it("introduces itself as the Free Edition and lists 63 tools", async () => {
  const { hello, tools, log } = await session();
  expect(hello.serverInfo).toMatchObject({ name: "godot-mcp-pro-free", version: VERSION });
  expect(hello.instructions).toBe(INSTRUCTIONS);
  expect(tools).toHaveLength(63);
  expect(log).toContain("(63 tools");
  expect(new Set(tools.map((t) => t.name)).size).toBe(63);
  // Some clients accept one type per schema only.
  expect(JSON.stringify(tools)).not.toContain('"type":[');
  // No tool advertises: only the one about the editions names the other one.
  for (const t of tools) if (t.name !== "get_edition_info") expect(JSON.stringify(t)).not.toMatch(/full version|paid|\$\d|itch\.io/i);
});

it("gives the package, its lock file and the plugin one version", () => {
  expect(json("package.json").version).toBe(VERSION);
  expect(json("package-lock.json").version).toBe(VERSION);
  expect(json("package-lock.json").packages[""].version).toBe(VERSION);
  const plugin = read("..", "addons", "godot_mcp", "plugin.cfg");
  expect(/^version="(.*)"$/m.exec(plugin)![1]).toBe(VERSION);
});

it("lists the same tools in the README, and names no unknown one anywhere", async () => {
  const { tools } = await session();
  const names = tools.map((t) => t.name).sort();
  const readme = read("..", "README.md");
  const table = readme.slice(readme.indexOf("## The 63 tools"), readme.indexOf("`add_node` and `update_property` work"));
  const rows = [...table.matchAll(/^\| \*\*.*?\*\* \((\d+)\) \| (.*) \|$/gm)];
  expect(rows.flatMap((r) => r[2].match(/[a-z0-9_]+/g)!).sort()).toEqual(names);
  for (const r of rows) expect(r[2].split(" ")).toHaveLength(Number(r[1]));
  const word = /\b(?:get|set|add|create|open|close|save|find|simulate|tilemap|wait|check|run|read|edit|setup|validate|build|reload|execute|play|stop|delete|move|rename|duplicate|attach|connect|disconnect|update|search)_[a-z0-9_]+\b/g;
  const texts = [INSTRUCTIONS, readme, read("..", "llms.txt"), read("SECURITY.md"), ...tools.map((t) => JSON.stringify(t))];
  const known = new Set([...names, ...tools.flatMap((t) => Object.keys(t.inputSchema.properties ?? {}))]);
  for (const text of texts) {
    for (const [w] of text.matchAll(word)) {
      if (known.has(w) || new RegExp(`\\b${w}\\(`).test(text)) continue;
      expect.soft(EXPECTED_OTHER_WORDS, w).toContain(w);
    }
  }
});
/** Words in the texts that look like a tool: an example action, an engine method. */
const EXPECTED_OTHER_WORDS = ["move_left", "move_and_slide"];

it("says the same about the editions everywhere", async () => {
  const { results: [info] } = await session({ name: "get_edition_info" });
  expect(info.this_edition).toEqual(FREE);
  expect(info.full_version_adds).toEqual(FULL_ADDS);
  expect(info.full_version).toEqual({ price: PRICE, website: WEBSITE, store: STORE });
  const price = /^\$\d+ once/.exec(PRICE)![0];
  for (const text of [read("..", "README.md"), read("..", "llms.txt")]) {
    expect(text).toContain(price);
    expect(new Set(text.match(/\$\d+/g))).toEqual(new Set([price.split(" ")[0]]));
    expect(text).toContain(WEBSITE);
    expect(text).toContain(STORE);
  }
  expect(INSTRUCTIONS).toContain(PRICE);
});

it("check_connection works without Godot and names what to do", async () => {
  const { results: [r] } = await session({ name: "check_connection", arguments: { wait_sec: 0 } });
  expect(r.ok).toBe(false);
  expect(r.connected).toBe(false);
  expect(r.problems.length).toBeGreaterThan(0);
  for (const p of r.problems) expect(p.fix).toMatch(/\S/);
});

it("comes with its license and those of the included packages", () => {
  const [notice, gap, ...terms] = read("LICENSE").split("\n");
  expect(notice).toBe("Required Notice: Copyright (c) 2026 Youichi Uda (https://godot-mcp.abyo.net)");
  expect(gap).toBe("");
  // PolyForm-Shield-1.0.0.md of github.com/polyformproject/polyform-licenses, to the letter: its Git blob.
  const text = terms.join("\n");
  expect(createHash("sha1").update(`blob ${Buffer.byteLength(text)}\0${text}`).digest("hex")).toBe("23fe8ce74304713bddc1b79b1fc2707f3bbd6be6");
  expect(json("package.json").license).toBe("SEE LICENSE IN LICENSE");
  const top = read("..", "LICENSE").replace(/\s+/g, " ");
  expect(top).toContain("1. The Godot editor plugin, addons/godot_mcp/: the MIT License, below.");
  expect(top).toContain("the PolyForm Shield License 1.0.0, in server/LICENSE. The MIT License does not apply to them.");
  const third = read("THIRD_PARTY_LICENSES.txt");
  for (const name of ["@modelcontextprotocol/sdk", "ws", "zod", "jsonc-parser", "smol-toml"]) expect(third).toContain(`${name} `);
  // Licenses that only ask for their text to come along, so they go with any license of the server.
  const kinds = [...third.matchAll(/^\S+ \d\S* \((.+)\)\n-{72}$/gm)].map((m) => m[1]);
  expect(kinds.length).toBeGreaterThan(10);
  for (const kind of kinds) expect(["MIT", "ISC", "BSD-2-Clause", "BSD-3-Clause"]).toContain(kind);
  expect(existsSync(join(SERVER, "build", "index.js.map"))).toBe(false);
});
