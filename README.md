# Godot MCP Pro

A free [MCP](https://modelcontextprotocol.io/) server and editor plugin for Godot 4.4 and later. Your AI assistant works in the Godot editor you have open: it builds scenes, writes GDScript or C#, starts the game, plays it with simulated input, looks at it, reads the errors and fixes them.

- **63 tools**, for scenes, nodes, scripts, project settings, the running game, input, tile maps, UI layout, materials, collision shapes and animations
- **It looks inside the running game.** The AI reads the values of nodes and script variables while the game runs, and changes them with a line of GDScript (`execute_game_script`) to try an idea. A changed value is gone when the game stops; the fix itself goes into the script
- **Godot itself checks the scripts.** After an edit the AI gets Godot's own errors with the line.
- **Nothing to install first.** The Windows download includes Node.js; on macOS and Linux the setup offers to fetch it. No Python, no uv, no `npm install`
- **It can say why it does not work.** `check_connection` finds out why the AI does not reach the editor, and how to fix it; `setup.cmd doctor` does the same without an AI
- **What the AI changed can be undone.** The plugin makes a checkpoint when the editor has copied the project after it started, or else before the first change. Its History tab shows what tools changed, line by line, and puts back all of it or the files you choose
- Works with Claude Code, Codex, Claude Desktop, Cursor, VS Code, Antigravity, Gemini CLI, Windsurf, Junie, OpenCode, Cline and other MCP clients. You bring the AI
- No account, no telemetry. The server runs on your computer and listens there only

This repository holds the **Free Edition**: the server in [`server/`](server) and the plugin in [`addons/godot_mcp/`](addons/godot_mcp). There is also a paid [full version](#the-full-version) with more tools, which uses the same plugin.

## Quick start

1. Download `godot-mcp-pro-free-v….zip` from the [latest release](https://github.com/youichi-uda/godot-mcp-pro/releases/latest) and extract it to a place where it can stay. (*Code > Download ZIP* and the *Source code* files there are not ready to use.)
2. Windows: double-click **`setup.cmd`**. If Windows says that the publisher could not be verified, choose **Run**. macOS / Linux: `sh setup.sh`. Choose the project and your AI clients.
3. Open the project in Godot and start your AI client in the project folder.

Then ask for something, for example: *"Make a small 2D platformer level with a player that can run and jump. Play it and check that the jump works."*

The setup copies the plugin into the project and enables it, adds the server to the configuration of your clients (other entries stay), and checks the result.

| Command | |
|---|---|
| `setup.cmd doctor --project <dir>` | looks for the cause when something does not work; changes nothing |
| `setup.cmd repair --project <dir>` | fixes what it can |
| `setup.cmd undo` | puts back the files that the last run changed |
| `setup.cmd --help` | all commands and options |

On macOS and Linux: `sh setup.sh doctor --project <dir>`, and so on. **Updating:** close Godot, extract the new zip over the old folder, run the setup again, and start Godot. If Godot was open meanwhile, close it and start it again.

### From source

```bash
git clone https://github.com/youichi-uda/godot-mcp-pro.git
cd godot-mcp-pro/server
npm ci
npm run build
node build/setup.js setup --project /path/to/your/game
```

### By hand

Copy `addons/godot_mcp` into your project, enable it in *Project > Project Settings > Plugins*, and add this to the configuration of your client:

```json
{
  "mcpServers": {
    "godot-mcp-pro": {
      "command": "node",
      "args": ["/path/to/server/build/index.js"]
    }
  }
}
```

## The 63 tools

| | |
|---|---|
| **Project** (8) | `get_project_info` `get_project_settings` `set_project_setting` `get_filesystem_tree` `search_files` `search_in_files` `get_input_actions` `set_input_action` |
| **Scenes** (7) | `get_scene_tree` `create_scene` `open_scene` `save_scene` `add_scene_instance` `play_scene` `stop_scene` |
| **Nodes** (11) | `add_node` `delete_node` `duplicate_node` `move_node` `rename_node` `get_node_properties` `update_property` `add_resource` `get_signals` `connect_signal` `disconnect_signal` |
| **Scripts** (7) | `read_script` `create_script` `edit_script` `attach_script` `validate_script` `build_csharp` `get_class_reference` |
| **Resources** (3) | `read_resource` `create_resource` `edit_resource` |
| **2D, 3D, UI, animation** (10) | `setup_collision` `set_material_3d` `setup_control` `tilemap_get_info` `tilemap_set_cell` `tilemap_fill_rect` `create_animation` `add_animation_track` `set_animation_keyframe` `get_animation_info` |
| **Running game** (4) | `get_game_scene_tree` `get_game_node_properties` `find_ui_elements` `execute_game_script` |
| **Input** (5) | `simulate_key` `simulate_mouse_click` `simulate_mouse_move` `simulate_action` `simulate_sequence` |
| **Errors, pictures, editor** (5) | `get_editor_errors` `get_output_log` `get_editor_screenshot` `get_game_screenshot` `reload_project` |
| **Connection** (3) | `check_connection` `wait_for_editor` `get_edition_info` |

There are no breakpoints, and the AI does not go through the code line by line; use Godot's own script editor for that.

`add_node` and `update_property` work with every node type and property, so lights, cameras, particles or audio players can be built with them too, one property at a time.

**Undo:** scene edits can mostly be taken back with Ctrl+Z. For the rest there is the **History** tab in the MCP Pro panel of the editor: scripts, scenes, resources and project settings that tools changed, created or deleted. What you changed yourself is listed separately and stays as it is unless you choose it. You do this in the panel; the AI has no tool for it in this edition. Files that the AI writes with its own file tools, past Godot MCP Pro, get no checkpoint of their own. When there was one before, they are listed as changed outside Godot: look through them and select them yourself. The copies are in `.godot_mcp/` in your project (Git ignores it, at most 1 GB): leave that folder out when you give the project folder to somebody. In a large project the first copies take a while, about 30 to 45 seconds for 10,000 files. It is no backup and does not replace Git.

**C#** needs a Godot .NET editor and the .NET SDK (8 or later for Godot 4.4 to 4.7, 10 or later for Godot 4.8).

## The full version

[Godot MCP Pro](https://godot-mcp.abyo.net/), the full version, costs $15 once, updates included. It has 209 tools, among them all of the above except `check_connection` (there `setup.cmd doctor` does this) and `get_edition_info`. What it has tools for and the Free Edition does not:

- **Bug replay**: records a bug with its input and plays the same input again after the fix; the answer is passes, still fails or inconclusive, with pictures
- **Testing**: test scenarios with pass/fail checks, random input stress tests, comparing screenshots, running GUT suites
- **Watching the game**: pictures over several frames, property values and signals over time
- **Broken references** to files that were moved or deleted outside Godot: finds them and repairs them after showing the changes
- **The AI undoes its own changes**: it sets checkpoints, lists what changed since, and puts files back. (The History tab, where you do this yourself, is in both editions)
- **Analysis** of a whole project: unused resources, circular dependencies, signal flow; GDScript analyzer warnings with safe automatic fixes
- **One call instead of many** for AnimationTree, navigation, particles, shaders, audio buses, themes, physics layers, lights, cameras, environments and GridMaps
- **Export and automation**: export presets, patch packs, Android install and start, runs without a window, a command line program
- **Smaller tool lists** for clients with little context, down to three tools that reach all of them

If you build scenes, write scripts and check the game by playing it, the Free Edition is enough. The full version is for replaying bugs, repeatable tests, work on large projects and the special areas above.

[All its tools and how it works](https://github.com/youichi-uda/godot-mcp-pro/blob/master/docs/FULL-VERSION.md). It is sold on [itch.io](https://y1uda.itch.io/godot-mcp-pro), where it has been purchased more than 3,700 times and is rated 4.4/5 from 16 ratings (December 20, 2026). [Games built with it](https://godot-mcp.abyo.net/showcase/), with the prompts and videos. Its setup replaces the Free Edition in the configuration of your clients; the projects need no change. Clients with a small limit of tools (Windsurf, Junie, Gemini CLI, OpenCode) then get the full list: run `setup.cmd setup --mode lite` there, or `--mode minimal` for OpenCode. If the full version is set up already, the setup of the Free Edition changes nothing and says so.

## When the AI does not reach the editor

Ask it to use `check_connection`, or run `setup.cmd doctor --project <dir>`. The usual causes: the project is not open in Godot, the plugin is not enabled, or the AI client was not restarted after the setup.

How it works: the client starts the server (stdio). The server listens on the first free port from 6505 to 6509 on 127.0.0.1, and the plugin connects to it. One editor can serve several clients at a time.

| Environment variable | |
|---|---|
| `GODOT_MCP_PROJECT` | the project folder: nothing is sent to an editor that has another project open. Without it, the first editor that connects is used, so **set it when you have several projects open** |
| `GODOT_MCP_PORT` | use exactly this port. The plugin looks at 6505 to 6514 by itself; for any other number write the same one into Project Settings > Godot MCP Pro > `allowed_ports`. The editor then connects to that port only, so every project can have its own |
| `GODOT_MCP_CONNECT_WAIT_MS` | when a tool is called before the editor has connected, wait up to this many ms. Without this setting only calls in the first 5 seconds after the server started wait, until those are over; `0` never waits |
| `GODOT_MCP_EXCLUSIVE` | `1`: the editor talks to this server only |

For clients that connect by URL: `node server/build/index.js --http` and `http://127.0.0.1:8001/mcp`. Several clients can use it at a time.

**Security:** the server can run code in your project and has no password. It is reachable from your computer only. See [server/SECURITY.md](server/SECURITY.md) before you use `--http-host`.

## Tested on

Version 1.32.0: the addon, which both editions share, with Godot 4.4.1 and 4.8 on Ubuntu 22.04, Windows 11 and macOS (Apple silicon), and in part with 4.5.1, 4.6.2 and 4.7.2 on Ubuntu. The Free Edition itself with 4.4.1 and 4.8 on Windows 11, C# with Godot .NET included, and with 4.8 on macOS: every tool was called in an editor without a window, from an empty project to a game that is played, fails, is fixed and works. The setup was tested on Windows 11 without Node.js.

Not tested for this version: C# on macOS and Linux, Windows on Arm.

## Help and contributing

Bugs: [issues](https://github.com/youichi-uda/godot-mcp-pro/issues), with the output of `setup.cmd doctor`. Questions: [Discord](https://discord.gg/zJ2u5zNUBZ). Guides: [godot-mcp.abyo.net](https://godot-mcp.abyo.net/guides/).

Tests of the server: `npm test` in `server/`.

## License

| Part | License |
|---|---|
| The Godot plugin, `addons/godot_mcp/` | MIT: [LICENSE](LICENSE) |
| The server, `server/`, with `setup.cmd` and `setup.sh` | PolyForm Shield 1.0.0: [server/LICENSE](server/LICENSE) |
| Packages inside `server/build/` in the zip | their own: `server/THIRD_PARTY_LICENSES.txt` |
| Node.js for Windows in the zip | its own: `runtime/win-x64/LICENSE` |

In short, for the server: you can use it for free, at work too. The games you make with it are yours, and you can sell them freely. You may not use the server to offer a product that takes the place of Godot MCP Pro or of this Free Edition. This is only a summary; what counts is the text in [server/LICENSE](server/LICENSE).

Godot is a trademark of the Godot Foundation. This project is not affiliated with it.
