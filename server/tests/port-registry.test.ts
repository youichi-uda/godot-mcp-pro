import { describe, it, expect, beforeEach, afterEach } from "vitest";
import { mkdtempSync, rmSync, existsSync, readFileSync, writeFileSync, mkdirSync } from "fs";
import { tmpdir } from "os";
import { join } from "path";
import {
  registerPort,
  unregisterPort,
  unregisterAllPorts,
  pruneStaleEntries,
  defaultRegistryDirs,
  claimsFromEnv,
  normalizeProjectDir,
} from "../src/utils/port-registry.js";

describe("port registry", () => {
  let root: string;
  let dirs: string[];

  beforeEach(() => {
    root = mkdtempSync(join(tmpdir(), "mcp-reg-test-"));
    dirs = [join(root, "a", "ports"), join(root, "b", "ports")];
  });

  afterEach(() => {
    unregisterAllPorts();
    rmSync(root, { recursive: true, force: true });
  });

  it("default dirs cover home and temp", () => {
    const d = defaultRegistryDirs();
    expect(d.some((p) => p.includes(".godot-mcp-pro"))).toBe(true);
    expect(d.some((p) => p.startsWith(tmpdir()))).toBe(true);
  });

  it("test runs are sandboxed away from the real registry", () => {
    // A real ~/.godot-mcp-pro/ports switches the plugin on a developer's
    // machine to registry-only mode, so no test may write there.
    const sandbox = process.env.GODOT_MCP_TEST_SANDBOX;
    expect(sandbox).toBeTruthy();
    for (const d of defaultRegistryDirs()) expect(d.startsWith(sandbox!)).toBe(true);
  });

  it("writes an entry with our pid in every dir and removes it on unregister", () => {
    registerPort(6507, dirs, {});
    for (const dir of dirs) {
      const file = join(dir, "6507");
      expect(existsSync(file)).toBe(true);
      expect(JSON.parse(readFileSync(file, "utf8"))).toEqual({ pid: process.pid, port: 6507 });
    }
    unregisterPort(6507);
    for (const dir of dirs) expect(existsSync(join(dir, "6507"))).toBe(false);
    // the directories stay: their presence tells the plugin the registry is in use
    for (const dir of dirs) expect(existsSync(dir)).toBe(true);
  });

  it("does not delete an entry another server has taken over", () => {
    registerPort(6508, dirs);
    writeFileSync(join(dirs[0], "6508"), JSON.stringify({ pid: process.pid + 1_000_000, port: 6508 }));
    unregisterPort(6508);
    expect(existsSync(join(dirs[0], "6508"))).toBe(true);
    expect(existsSync(join(dirs[1], "6508"))).toBe(false);
  });

  it("prunes entries whose process is gone and keeps live ones", () => {
    mkdirSync(dirs[0], { recursive: true });
    writeFileSync(join(dirs[0], "6505"), JSON.stringify({ pid: 999_999_999, port: 6505 }));
    writeFileSync(join(dirs[0], "6506"), "not json");
    writeFileSync(join(dirs[0], "6509"), JSON.stringify({ pid: process.ppid, port: 6509 }));
    writeFileSync(join(dirs[0], "README"), "ignored");
    pruneStaleEntries(dirs);
    expect(existsSync(join(dirs[0], "6505"))).toBe(false);
    expect(existsSync(join(dirs[0], "6506"))).toBe(false);
    expect(existsSync(join(dirs[0], "6509"))).toBe(true);
    expect(existsSync(join(dirs[0], "README"))).toBe(true);
  });

  it("never throws when a dir cannot be written", () => {
    const blocker = join(root, "file-not-dir");
    writeFileSync(blocker, "x");
    expect(() => registerPort(6510, [join(blocker, "ports"), dirs[0]])).not.toThrow();
    expect(existsSync(join(dirs[0], "6510"))).toBe(true);
  });
});

describe("port registry claims (exclusive / project)", () => {
  let root: string;
  let dirs: string[];

  beforeEach(() => {
    root = mkdtempSync(join(tmpdir(), "mcp-reg-claims-"));
    dirs = [join(root, "ports")];
  });

  afterEach(() => {
    unregisterAllPorts();
    rmSync(root, { recursive: true, force: true });
  });

  it("writes exclusive and project into the entry when claimed", () => {
    registerPort(6506, dirs, { exclusive: true, project: "D:/games/chest" });
    expect(JSON.parse(readFileSync(join(dirs[0], "6506"), "utf8"))).toEqual({
      pid: process.pid,
      port: 6506,
      exclusive: true,
      project: "D:/games/chest",
      project_real: "D:/games/chest",
      checks_project: true,
    });
  });

  it("leaves the entry unchanged when nothing is claimed", () => {
    registerPort(6506, dirs, {});
    expect(JSON.parse(readFileSync(join(dirs[0], "6506"), "utf8"))).toEqual({ pid: process.pid, port: 6506 });
  });

  it("reads claims from the environment", () => {
    expect(claimsFromEnv({})).toEqual({});
    expect(claimsFromEnv({ GODOT_MCP_EXCLUSIVE: "0" })).toEqual({});
    expect(claimsFromEnv({ GODOT_MCP_EXCLUSIVE: "false" })).toEqual({});
    expect(claimsFromEnv({ GODOT_MCP_EXCLUSIVE: "1" })).toEqual({ exclusive: true });
    const proj = claimsFromEnv({ GODOT_MCP_PROJECT: join(root, "game", "project.godot") });
    expect(proj.project).toBe(join(root, "game").split("\\").join("/"));
  });

  it("normalises project paths to an absolute directory with forward slashes", () => {
    const dir = join(root, "game");
    const expected = dir.split("\\").join("/");
    expect(normalizeProjectDir(dir)).toBe(expected);
    expect(normalizeProjectDir(dir + "/")).toBe(expected);
    expect(normalizeProjectDir(join(dir, "project.godot"))).toBe(expected);
    expect(normalizeProjectDir(join(dir, "Project.Godot"))).toBe(expected);
  });
});
