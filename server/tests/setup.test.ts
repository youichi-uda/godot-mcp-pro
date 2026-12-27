import { describe, it, expect } from "vitest";
import { execFileSync } from "child_process";
import { resolve } from "path";

const SETUP = resolve(import.meta.dirname!, "../build/setup.js");

function run(...args: string[]): { stdout: string; stderr: string; exitCode: number } {
  try {
    const stdout = execFileSync("node", [SETUP, ...args], {
      encoding: "utf-8",
      timeout: 15000,
    });
    return { stdout, stderr: "", exitCode: 0 };
  } catch (err: any) {
    return {
      stdout: err.stdout || "",
      stderr: err.stderr || "",
      exitCode: err.status ?? 1,
    };
  }
}

describe("setup --help", () => {
  it("shows help with no args", () => {
    const { stdout, exitCode } = run("--help");
    expect(exitCode).toBe(0);
    expect(stdout).toContain("godot-mcp-setup");
    expect(stdout).toContain("install");
    expect(stdout).toContain("check-update");
    expect(stdout).toContain("configure");
    expect(stdout).toContain("doctor");
  });

  it("shows help with no command", () => {
    const { stdout, exitCode } = run();
    expect(exitCode).toBe(0);
    expect(stdout).toContain("Commands:");
  });
});

describe("setup --version", () => {
  it("shows version number", () => {
    const { stdout, exitCode } = run("--version");
    expect(exitCode).toBe(0);
    expect(stdout.trim()).toMatch(/^\d+\.\d+\.\d+$/);
  });
});

describe("setup doctor", () => {
  it("checks environment successfully", () => {
    const { stdout, exitCode } = run("doctor");
    expect(exitCode).toBe(0);
    expect(stdout).toContain("Node.js");
    expect(stdout).toContain("Server");
    expect(stdout).toContain("The server is fine. No Godot project was checked.");
  });
});

describe("setup unknown command", () => {
  it("rejects unknown command", () => {
    const { stderr, exitCode } = run("foobar");
    expect(exitCode).toBe(1);
    expect(stderr).toContain("Unknown command");
  });
});
