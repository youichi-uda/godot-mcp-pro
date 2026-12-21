/** The version of this server; the same as the plugin it comes with (tests/package.test.ts). */
export const VERSION = "1.27.0";
export const LICENSE = "server: PolyForm Shield License 1.0.0 (server/LICENSE), plugin: MIT";

export const PRICE = "$15 once, updates included";
export const WEBSITE = "https://godot-mcp.abyo.net/";
export const STORE = "https://y1uda.itch.io/godot-mcp-pro";
export const REPOSITORY = "https://github.com/youichi-uda/godot-mcp-pro";

/** What this edition does, for people and for the AI. */
export const FREE: Record<string, string> = {
  project: "read and change project settings and the Input Map, look at the file tree, search files and text",
  scenes: "create, open and save scenes, put a scene into another one, run and stop the game",
  nodes: "add, delete, duplicate, move and rename nodes, read and set any property, add resources, connect signals",
  scripts: "read, write, edit and attach GDScript and C#, check that a script compiles, build C# and get the compiler errors, look up the class reference of the running Godot version",
  "errors and pictures": "editor errors, Output panel, screenshots of the editor and of the running game",
  "running game": "scene tree and properties while it runs, visible UI elements, GDScript in the game process",
  input: "keys, mouse, Input Map actions, and sequences of them",
  resources: "read, create and edit .tres files",
  basics: "Control layout, tile maps, StandardMaterial3D, collision shapes, AnimationPlayer animations",
  undo: "the plugin makes checkpoints (on by default, without very large files), and the user puts back what tools changed in the History tab of the MCP Pro panel; the AI has no tool for it here",
  connection: "check why the editor is not connected and how to fix it",
};

/** What the full version has tools for and this edition does not. */
export const FULL_ADDS: Record<string, string> = {
  "bug replay": "records a bug with its input and plays the same input again after the fix; the answer is passes, still fails or inconclusive, with pictures",
  testing: "test scenarios with pass/fail checks, random input stress tests, comparing screenshots, running GUT suites, game speed",
  "watching the game": "pictures over several frames, property values and signals over time, waiting for a node, walking a 3D character to a place",
  "broken references": "finds references to files that were moved or deleted outside Godot, and repairs them after showing the changes",
  "undo by the AI": "tools that set a checkpoint, show what changed since and who changed it, and put files back; the History tab for the user is in both editions",
  "project analysis": "unused resources, circular dependencies, signal flow, scene complexity, one change over many scenes",
  "GDScript analysis": "analyzer warnings with line numbers, and safe automatic fixes",
  "special areas": "AnimationTree, navigation, particles, shaders, audio buses, themes, physics layers and bodies, lights, cameras, environments and GridMaps in one call",
  "export and automation": "export presets, builds, patch packs, Android install and start, runs without a window, a command line program",
  editor: "GDScript in the editor process, several nodes in one call, performance monitors",
  "smaller tool lists": "modes with fewer tools, and a mode with three tools that reach all of them, for clients with little context",
};
