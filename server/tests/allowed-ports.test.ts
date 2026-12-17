import { afterEach, beforeEach, expect, it, vi } from "vitest";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "fs";
import { tmpdir } from "os";
import { join } from "path";

// What doctor says about a port in godot_mcp_pro/allowed_ports that no server uses.
vi.mock("../src/setup/project.js", async (original) => ({
  ...(await original<typeof import("../src/setup/project.js")>()),
  godotRunningOn: () => "yes",
  otherOpenProjects: () => [],
}));
const { diagnose } = await import("../src/setup/doctor.js");
const { parseAllowedPorts } = await import("../src/setup/project.js");

let dir: string;
beforeEach(() => {
  dir = mkdtempSync(join(tmpdir(), "mcp-ports-"));
  for (const v of ["HOME", "USERPROFILE", "APPDATA", "LOCALAPPDATA", "XDG_CONFIG_HOME", "CODEX_HOME"]) vi.stubEnv(v, join(dir, "home"));
  vi.stubEnv("GODOT_MCP_ALLOWED_PORTS", undefined);
  mkdirSync(join(dir, "home"));
  const server = { command: "node", args: ["/x/server/build/index.js"], env: { GODOT_MCP_PORT: "6505" } };
  writeFileSync(join(dir, ".mcp.json"), JSON.stringify({ mcpServers: { "godot-mcp-pro": server } }));
});
afterEach(() => {
  vi.unstubAllEnvs();
  rmSync(dir, { recursive: true, force: true });
});

async function checks(allowed: string, connectMs = 0) {
  writeFileSync(join(dir, "project.godot"), `config_version=5\n\n[godot_mcp_pro]\n\nallowed_ports="${allowed}"\n`);
  const pkg = { server: dir, index: join(dir, "none.js"), plugin: null, version: "0", bundled: true };
  const all = await diagnose(pkg, { project: dir, connectMs });
  return { full: all.find((c) => c.id === "ports")?.status === "fail", env: all.find((c) => c.id === "allowed-ports-env"), editor: all.find((c) => c.id === "editor"), ports: all.find((c) => c.id === "allowed-ports"), pinned: all.some((c) => c.id.startsWith("port:")) };
}

it("reads the setting as the plugin does", () => {
  expect(parseAllowedPorts("6505; 6506,6514")).toEqual({ ports: [6505, 6506, 6514], ignored: [] });
  expect(parseAllowedPorts("6505\u00a06506, \t6507")).toEqual({ ports: [6507], ignored: ["6505\u00a06506"] });
  expect(parseAllowedPorts(" , ;")).toEqual({ ports: [], ignored: [] });
  expect(parseAllowedPorts("6504 6515 auto -1")).toEqual({ ports: [], ignored: ["6504", "6515", "auto", "-1"] });
});

it("warns that the editor connects to every server when no port is left", async () => {
  const { ports, pinned } = await checks("7000");
  expect(ports?.status).toBe("warn");
  expect(ports?.detail).toContain("7000 ignored");
  expect(ports?.detail).toContain("it limits nothing");
  expect(ports?.hint).toContain("next version");
  expect(pinned).toBe(true); // as without the setting
});

it("warns about the one that is ignored and names the rest", async () => {
  const { full, editor, ports, pinned } = await checks("7000, 6506", 1);
  if (!full) expect(editor?.detail).toContain("only connects to port(s) 6506 (");
  expect(ports?.detail).toContain("7000 ignored");
  expect(ports?.detail).toContain("connects only to 6506");
  expect(pinned).toBe(false);
});

it("names its own environment variable beside the project's setting, not instead of it", async () => {
  vi.stubEnv("GODOT_MCP_ALLOWED_PORTS", "7001");
  expect((await checks("6506")).env?.detail).toContain("7001 ignored");
  vi.stubEnv("GODOT_MCP_ALLOWED_PORTS", "6506");
  const { full, editor, env, ports, pinned } = await checks("7000", 1);
  expect(env).toBeUndefined();
  expect(ports?.detail).toContain("7000 ignored");
  // That editor may need the pinned port, and may not answer on another one.
  expect(pinned).toBe(false);
  if (!full) expect(editor?.detail).toContain("is set here");
});

it("says nothing about a correct or empty setting", async () => {
  expect((await checks("6506")).ports).toBeUndefined();
  expect((await checks("")).ports).toBeUndefined();
});
