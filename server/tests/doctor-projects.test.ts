import { afterEach, beforeEach, expect, it, vi } from "vitest";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "fs";
import { tmpdir } from "os";
import { join } from "path";

// What doctor says when another project is open in Godot as well.
vi.mock("../src/setup/project.js", async (original) => ({
  ...(await original<typeof import("../src/setup/project.js")>()),
  godotRunningOn: () => "yes",
  otherOpenProjects: () => [{ name: "Other", dir: "/games/other" }],
}));
const { diagnose } = await import("../src/setup/doctor.js");

let dir: string;
beforeEach(() => {
  dir = mkdtempSync(join(tmpdir(), "mcp-doctor-"));
  for (const v of ["HOME", "USERPROFILE", "APPDATA", "LOCALAPPDATA", "XDG_CONFIG_HOME", "CODEX_HOME"]) vi.stubEnv(v, join(dir, "home"));
  mkdirSync(join(dir, "home"));
  mkdirSync(join(dir, ".cursor"));
  writeFileSync(join(dir, "project.godot"), "config_version=5\n");
});
afterEach(() => {
  vi.unstubAllEnvs();
  rmSync(dir, { recursive: true, force: true });
});

const write = (file: string, env: Record<string, string>, more = {}) =>
  writeFileSync(join(dir, file), JSON.stringify({ mcpServers: { "godot-mcp-pro": { command: "node", args: ["/x/server/build/index.js"], env, ...more } } }));
async function check() {
  const pkg = { server: dir, index: join(dir, "none.js"), plugin: null, version: "0", bundled: true };
  const all = await diagnose(pkg, { project: dir, connectMs: 0 });
  return all.find((c) => c.id === "other-editors")!;
}

it("warns unless every client keeps to one project, and names the one that does not", async () => {
  write(".mcp.json", { GODOT_MCP_PROJECT: dir });
  expect((await check()).status).toBe("info");
  write(join(".cursor", "mcp.json"), {});
  const mixed = await check();
  expect(mixed.status).toBe("warn");
  expect(mixed.hint).toContain(join(".cursor", "mcp.json"));
  expect(mixed.hint).not.toContain(".mcp.json");
  write(join(".cursor", "mcp.json"), {}, { disabled: true });
  expect((await check()).status).toBe("info");
});
