import { describe, it, expect } from "vitest";
import {
  GodotConnectionError,
  GodotCommandError,
  TimeoutError,
  formatErrorForMcp,
} from "../src/utils/errors.js";
import { GodotConnection } from "../src/godot-connection.js";
import { freePort } from "./free-port.js";

describe("Error classes", () => {
  it("GodotConnectionError has correct name", () => {
    const err = new GodotConnectionError("not connected");
    expect(err.name).toBe("GodotConnectionError");
    expect(err.message).toBe("not connected");
    expect(err).toBeInstanceOf(Error);
  });

  it("says that the plugin is older when it does not know a command", () => {
    const text = formatErrorForMcp(new GodotCommandError(-32601, "Method not found: newer_command", { available_methods: ["add_node"] }));
    expect(text).toContain("older than the server");
    expect(text).toContain("repair");
    expect(formatErrorForMcp(new GodotCommandError(-32601, "some_command requires Godot 4.7+"))).not.toContain("older");
  });

  it("GodotCommandError stores code and data", () => {
    const err = new GodotCommandError(404, "not found", { suggestion: "check path" });
    expect(err.name).toBe("GodotCommandError");
    expect(err.code).toBe(404);
    expect(err.message).toBe("not found");
    expect(err.data?.suggestion).toBe("check path");
  });

  it("TimeoutError formats message correctly", () => {
    const err = new TimeoutError("get_scene_tree", 30000);
    expect(err.name).toBe("TimeoutError");
    expect(err.message).toBe("Command 'get_scene_tree' timed out after 30000ms");
  });
});

describe("formatErrorForMcp", () => {
  it("formats GodotCommandError with suggestion", () => {
    const err = new GodotCommandError(404, "Node not found", {
      suggestion: "Check the node path",
    });
    const msg = formatErrorForMcp(err);
    expect(msg).toContain("Godot error (404)");
    expect(msg).toContain("Node not found");
    expect(msg).toContain("Suggestion: Check the node path");
  });

  it("formats GodotCommandError without suggestion", () => {
    const err = new GodotCommandError(500, "Internal error");
    const msg = formatErrorForMcp(err);
    expect(msg).toBe("Godot error (500): Internal error");
    expect(msg).not.toContain("Suggestion");
  });

  it("includes runtime_errors when present (timeout caused by a script error)", () => {
    const err = new GodotCommandError(
      -32000,
      "Game command timed out after 5.0s, but the game IS running.",
      {
        game_running: true,
        debugger_paused: true,
        runtime_errors: [
          "res://player.gd:42 - Invalid get index 'foo' on Nil",
          "Stack frame - player.gd:42",
        ],
        suggestion: "This is NOT a connection or autoload problem. Fix the error.",
      }
    );
    const msg = formatErrorForMcp(err);
    expect(msg).toContain("the game IS running");
    expect(msg).toContain("Runtime errors:");
    expect(msg).toContain("  - res://player.gd:42 - Invalid get index 'foo' on Nil");
    expect(msg).toContain("Suggestion: This is NOT a connection or autoload problem.");
  });

  it("omits runtime errors block when the list is empty", () => {
    const err = new GodotCommandError(-32000, "Game command timed out after 5.0s.", {
      game_running: true,
      runtime_errors: [],
      suggestion: "Retry with a longer timeout.",
    });
    const msg = formatErrorForMcp(err);
    expect(msg).not.toContain("Runtime errors:");
    expect(msg).toContain("Suggestion: Retry with a longer timeout.");
  });

  it("formats GodotConnectionError", () => {
    const err = new GodotConnectionError("WebSocket closed");
    const msg = formatErrorForMcp(err);
    expect(msg).toContain("Connection error");
    expect(msg).toContain("WebSocket closed");
    expect(msg).toContain("plugin is enabled");
  });

  it("says it once, with one full stop, when the editor is not connected", async () => {
    const godot = new GodotConnection(await freePort(), true);
    await godot.connect();
    const err = await godot.sendCommand("get_scene_tree").then(() => null, (e: unknown) => e);
    godot.disconnect();
    const msg = formatErrorForMcp(err);
    expect(msg).toContain("is not connected on port");
    expect(msg.match(/plugin is enabled/g)).toHaveLength(1);
    expect(msg).not.toMatch(/\.\s*\./);
    expect(msg.endsWith("automatically.")).toBe(true);
  });

  it("does not blame the plugin when the port is taken", () => {
    const msg = formatErrorForMcp(new GodotConnectionError("This MCP server could not bind a port in 6505-6509. Details: in use"));
    expect(msg).toBe("Connection error: This MCP server could not bind a port in 6505-6509. Details: in use.");
  });

  it("formats TimeoutError", () => {
    const err = new TimeoutError("play_scene", 30000);
    const msg = formatErrorForMcp(err);
    expect(msg).toBe("Command 'play_scene' timed out after 30000ms");
  });

  it("formats generic Error", () => {
    const err = new Error("something broke");
    expect(formatErrorForMcp(err)).toBe("something broke");
  });

  it("formats non-Error values", () => {
    expect(formatErrorForMcp("string error")).toBe("string error");
    expect(formatErrorForMcp(42)).toBe("42");
    expect(formatErrorForMcp(null)).toBe("null");
  });
});
