# Godot MCP Pro, the full version

> Language: English | [日本語](README.ja.md) | [Português (BR)](README.pt-br.md) | [Español](README.es.md) | [Русский](README.ru.md) | [简体中文](README.zh.md) | [हिन्दी](README.hi.md)
>
> This page is about the full version (209 tools, $15 once). The Free Edition (63 tools) is described in the [README of this repository](../README.md).

Premium MCP (Model Context Protocol) server for AI-powered Godot game development. Your AI assistant works in your open Godot editor: it builds scenes, writes scripts, plays the game, **records a bug and plays the same input again after the fix**.

As of December 20, 2026, Godot MCP Pro has been purchased more than 3,700 times on itch.io and is the [#1 top-selling tool on itch.io](https://itch.io/tools/top-sellers/tag-mcp) under the "mcp" and "ai" tags, and #2 under "godot". It is rated 4.4/5 from 16 ratings [there](https://y1uda.itch.io/godot-mcp-pro).

## See it in action

[![Fangs on the Line: a red snowplow train chased by a beast of ice](fangs-on-the-line.jpg)](https://youtu.be/YdTdys6e_4E)

**[Fangs on the Line](https://youtu.be/YdTdys6e_4E)** — a finished 2D boss chase in pure GDScript. Codex CLI wrote the scenes, scripts and shaders in the Godot editor through Godot MCP Pro, over more than 20 rounds of direction, testing and fixing; the pictures come from OpenAI's image generation. The [whole project is a $5 template](https://y1uda.itch.io/fangs-on-the-line-template).

Games built in the Godot editor by Claude Code through Godot MCP Pro, from plain-English prompts — each with the build video, the exact prompts and the bugs the AI found and fixed itself by playtesting:

- **[Showcase: 7 AI-built games](https://godot-mcp.abyo.net/showcase/)** — survivors-like, tower defense, platformer, match-3, bullet hell, 3D ball roller
- **[Pop Survivors PLUS](https://y1uda.itch.io/pop-survivors-plus)** — a survivors-like grown over 5 prompts, playable in your browser

**Guides:** [Claude Code + Godot](https://godot-mcp.abyo.net/guides/claude-code-godot.html) · [Cursor + Godot](https://godot-mcp.abyo.net/guides/cursor-godot.html) · [AI playtesting](https://godot-mcp.abyo.net/guides/godot-ai-playtesting.html) · [Windows setup & fixes](https://godot-mcp.abyo.net/guides/godot-mcp-windows-setup.html) · [all guides](https://godot-mcp.abyo.net/guides/)

## Architecture

```
AI Assistant ←—stdio/MCP—→ Node.js Server ←—WebSocket:6505—→ Godot Editor Plugin
```

- **Real-time**: WebSocket connection means instant feedback, no file polling
- **Editor Integration**: Works through Godot's editor API, scene tree and undo history
- **JSON-RPC 2.0**: Standard protocol with proper error codes and suggestions

**Platforms:** 1.32.0 was tested with Godot on Windows 11, macOS (Apple silicon) and Linux (Ubuntu 22.04). See [INSTALL.md](../INSTALL.md#tested-on).

**Godot versions:** 4.4 or later. 1.32.0 was tested with 4.4.1 and **4.8 stable** (the regression run on Linux, Windows and macOS), and with 4.5.1, 4.6.2 and 4.7.2 (the tests of scenes, nodes and files, on Linux). C# was tested on Godot .NET 4.4.1 and 4.8, on Windows 11. A few tools need 4.6+, 4.7+ or 4.8+ and say so on older versions.

## What's in this repo

> This repository holds the [Free Edition](../README.md) (63 tools: server and plugin) and the plugin, which both editions use. The server of the full version (209 tools) is in the paid package, **$15 once**, updates included:
>
> - **itch.io**: <https://y1uda.itch.io/godot-mcp-pro>
> - **Buy Me a Coffee**: <https://buymeacoffee.com/y1uda/extras>
>
> The `server/` folder here is the server of the Free Edition.

## Quick Start

Needs Godot 4.4+. The Windows package brings Node.js; on macOS and Linux the setup fetches the official one into its folder if you have none. (Windows on Arm uses the x64 copy and has not been tried.) With the full paid package:

1. Extract the zip to a place where it can stay.
2. Windows: double-click **`setup.cmd`**. If Windows says that the publisher could not be verified, choose **Run**. macOS / Linux: `sh setup.sh`. Choose the project and your AI clients.
3. Open the project in Godot and start your AI client in the project folder.

The setup installs and enables the plugin, adds the server to the configuration of your clients (other entries stay), and checks the result. `setup.cmd doctor --project <dir>` looks for problems, `repair --project <dir>` fixes what it can, `undo` puts back the files the last run changed. No `npm install`, no build. Details, updating and doing it by hand: [INSTALL.md](../INSTALL.md) ([日本語](../INSTALL.ja.md)).

**Claude Desktop** without the setup: double-click `godot-mcp-pro.mcpb` from the zip; the plugin still goes into the project.

## Record a bug, fix it, replay it

1. **Record.** "Record this bug: the player falls off the bridge." `repro_record` starts the game and keeps every key, mouse, touch and gamepad event with the frame it came in. You play, or the AI does.
2. **Find.** `repro_finish` replays the recording once and shows where it goes wrong first: the moment, the value, the input just before, script errors with file and line, a picture.
3. **Fix.** You or the AI change the code.
4. **Replay.** `repro_replay` plays the same input in a separate game process and answers `passes`, `still_fails` or `inconclusive`, with before/after pictures of the moment it used to fail. What the recording never showed is not reported as fixed.

A recording runs with a fixed time step and random seed. In our tests the positions came out the same. Recordings are files in `res://.godot_mcp/repros/<name>` and can be replayed later.

**What a replay cannot repeat:** `randomize()`, a `RandomNumberGenerator` with its own seed, the real time of day, threads, sound timing, and network play. A game that depends on them may take another path; the result then says so where it can tell (`divergence`, `inconclusive`). Saves in `user://` are replayed from a copy made when the recording began.

## Look inside the running game, check scripts with Godot

- **Values while the game runs.** The AI reads the properties of nodes and the variables of their scripts (`get_game_node_properties`), follows them over several frames (`monitor_properties`), and changes one to try an idea (`set_game_node_property`, or any GDScript with `execute_game_script`). A changed value is gone when the game stops; the fix itself goes into the script.
- **Errors from Godot itself.** After an edit the AI gets Godot's own errors with the line (`validate_script`). `lint_gdscript` adds the warnings of Godot's script editor, with suggested fixes, also for code that is not in a file yet. A C# file is checked by building the project.
- **Not included:** breakpoints and going through the code line by line. Use Godot's own script editor for that.

## Broken references

Files moved or deleted outside Godot leave scenes that do not open. `find_broken_references` lists each one with file and line and the possible replacements: renames in the Git history, files of the same name. `repair_references` shows the changes as a diff, writes them only when told to, keeps a backup, and loads every changed file to see whether it works. With several candidates it never chooses by itself.

## Undo what the AI changed

The plugin makes a checkpoint by itself as soon as it has copied your project after the editor started (in a large project that takes a while), and otherwise before a tool changes your project for the first time. One that nothing used is not kept. The **History** tab of the MCP Pro panel shows what changed since then, with the lines, and who changed it: a tool, you in the editor, or something outside Godot.

- Put back everything the tools changed, or only the files you choose. What you changed yourself is never selected for you.
- Before anything is put back the present state is copied, so you can take the undo back.
- Scenes, scripts, resources, images and their import settings, project settings, autoloads and input actions are covered, also renamed and deleted files, and scene edits that are not saved yet.
- In Full and Code mode the AI can undo its own changes, too. It shows the plan first. A file that you changed as well is your decision, in the panel. With Lite, 3D and Minimal the checkpoints are made all the same, and you use the panel.

**It does not replace Git.** The copies are inside the project, in `.godot_mcp/` (Git ignores them), at most 1 GB together. They hold your files as they are, so leave that folder out when you give the project folder to somebody. Binary files above 20 MB each, or above 500 MB together, are not copied; they are named. In a large project the first copies take a while: 30 to 45 seconds for 10,000 files on our computer. Until then, tools that change something answer that they have to wait. More under [Known limits](#known-limits-of-125).

## Modes

| Mode | Tools | For |
|------|-------|----------|
| **Full** (default) | 209 | Claude Code, Codex, Cursor, VS Code Copilot, Cline |
| **Code** (`--code`) | 3 | Clients that put every tool definition into the context |
| **3D** (`--3d`) | 100 | Antigravity and other clients with a limit of 100 tools, for 3D |
| **Lite** (`--lite`) | 94 | Windsurf, JetBrains Junie, Gemini CLI |
| **Minimal** (`--minimal`) | 35 | OpenCode, local models with a small context |

`setup.cmd setup --mode <name>` switches; by hand, put the option behind the path in `args`.

- **Code** gives the AI three tools instead of 209: `godot_search` finds tools and their parameters, `godot_run` runs JavaScript that calls them, `godot_inspect` does the same with tools that change nothing. All 209 tools stay available. Your AI reads about 5,000 characters at the start (definitions and instructions) instead of about 220,000.
- **Lite** has the project, scene, node, script, editor, input, runtime and input map tools.
- **3D** has the Lite tools plus physics, AnimationTree and navigation, without `uid_to_project_path`, `project_path_to_uid`, `compare_screenshots`, `clear_output`, `close_script`, `reload_open_scripts`, `set_anchor_preset`, `click_button_by_text`, `show_editor_dock`, `clear_editor_selection`, `reload_plugin`, `build_csharp`, `reload_scene_from_path` and `run_smoke_test`.
- **Minimal** has 35: project info, scenes, nodes, scripts, editor errors, input and a look into the running game.

Bug recording, broken references, checkpoints, animation, audio, shaders and the other groups are in Full and Code.

## HTTP instead of stdio

For clients that connect by URL, start the server yourself: `node /path/to/server/build/index.js --http` (port 8001, or `--http-port <port>`) and use `http://127.0.0.1:8001/mcp`.

**Changed in 1.24:** it accepts connections from this computer only. To connect from WSL, Docker or another computer over the network, add `--http-host <address>` with the address of this computer that they use (`0.0.0.0` for all of them). There is no authentication: whoever reaches that address can control the open editor, which includes running any GDScript. See [SECURITY.md](../SECURITY.md).

Several clients can connect at the same time, and again after they have closed. Without `--http-host`, requests for another name than `127.0.0.1` or `localhost`, and those from web pages of other sites, are refused.

## Environment variables

| Variable | Effect |
|---|---|
| `GODOT_MCP_PORT` | Use exactly this port instead of the first free one from 6505 to 6509. Leave it out unless you need it: a port that is taken cannot be replaced by another one |
| `GODOT_MCP_CONNECT_WAIT_MS` | When a tool is called before the editor has connected, wait up to this many ms instead of failing at once. Without this setting, only calls in the first 5 seconds after the server started wait, until those are over; `0` never waits. `wait_for_editor` does the same on demand |
| `GODOT_MCP_PROJECT` | Project directory (or its `project.godot`). This server sends nothing to an editor with another project. Set it when you have several projects open |
| `GODOT_MCP_EXCLUSIVE` | `1`: while this server runs, a Godot editor talks to it alone. If several servers claim, the lowest port wins |

**Several projects open in Godot.** Set `GODOT_MCP_PROJECT` in the `env` of the server in your AI client's configuration:

```json
"env": { "GODOT_MCP_PROJECT": "C:/games/my-game" }
```

- **With it**, commands only go to that project. When another one is open instead, the tool fails and names both folders. **Changed in 1.25:** a wrong or old folder is always refused, also when `allowed_ports` is set. Correct the line or remove it.
- **Without it**, the server uses the editor that connects first, which may not be the one you mean. The first answer after a second project has connected says so in one line.

**Several AI sessions, one editor.** By default the plugin connects to every MCP server it finds (one per client session), so two sessions can drive the same editor. To keep an editor to one server, start that server with `GODOT_MCP_EXCLUSIVE=1` and `GODOT_MCP_PROJECT`. Or set the project setting `godot_mcp_pro/allowed_ports` (e.g. `6506`; the editor's environment variable `GODOT_MCP_ALLOWED_PORTS` overrides it) together with `GODOT_MCP_PORT`. This only says which servers the editor looks for, not which project a server may change: set `GODOT_MCP_PROJECT` as well.

**A port for each project.** With more than five AI sessions at a time, the ports 6505 to 6509 are not enough. Give every project a port of its own, any number from 1 to 65535:

1. In Godot, Project Settings > Godot MCP Pro > `allowed_ports`: for example `6591`. Several are separated by commas.
2. In the AI client's configuration of that project: `"env": { "GODOT_MCP_PORT": "6591", "GODOT_MCP_PROJECT": "C:/games/my-game" }`

- The editor connects only to the ports in the setting, within a second after you changed it. The tab Clients of the MCP Pro panel shows them. Empty means 6505 to 6514, as usual.
- What is not a port number is ignored with a warning in Godot's output. **If nothing else is in the setting, the editor connects to no server.** Ranges such as `6505-6530` are not understood: write every port.
- Editors without the setting still connect to every server on 6505 to 6514. A port outside that range keeps them away.
- `godot-cli` uses 6510 to 6514, where an editor with this setting does not look. Add a second port for it, `6591,7591`, and call it with `--port 7591`. The port of a running MCP server cannot be used by both at once.
- `setup.cmd doctor --project <dir>` says when the two numbers do not match.

## Command line

Any AI with a terminal, or you, can use the same functions without MCP:

```bash
node /path/to/server/build/cli.js --help
node /path/to/server/build/cli.js node add --type CharacterBody3D --name Player
node /path/to/server/build/cli.js repro replay --name falls-off-bridge
node /path/to/server/build/cli.js refs find
```

Groups: project, scene, node, script, editor, input, repro, refs, undo, runtime. The Godot editor has to be open with the plugin on; the CLI uses ports 6510 to 6514. With several projects open, set the environment variable `GODOT_MCP_PROJECT` (see above).

## All 209 Tools

### Project Tools (10)
| Tool | Description |
|------|-------------|
| `get_project_info` | Project metadata, version, viewport, autoloads |
| `get_filesystem_tree` | Recursive file tree with filtering |
| `search_files` | Fuzzy/glob file search (engine FuzzySearch ranking with `fuzzy` on Godot 4.8+) |
| `search_in_files` | Search content in project files |
| `get_project_settings` | Read project.godot settings |
| `set_project_setting` | Set project settings via editor API |
| `uid_to_project_path` | UID → res:// conversion |
| `project_path_to_uid` | res:// → UID conversion |
| `add_autoload` | Register autoload singleton |
| `remove_autoload` | Remove autoload singleton |

### Scene Tools (11)
| Tool | Description |
|------|-------------|
| `get_scene_tree` | Live scene tree with hierarchy |
| `get_scene_file_content` | Raw .tscn file content |
| `create_scene` | Create new scene files |
| `open_scene` | Open scene in editor |
| `delete_scene` | Delete scene file |
| `add_scene_instance` | Instance scene as child node |
| `play_scene` | Run scene (main/current/custom) |
| `stop_scene` | Stop running scene |
| `save_scene` | Save current scene to disk |
| `get_scene_exports` | List @export variables of all scripted nodes in a scene file |
| `reload_scene_from_path` | Load an open scene again from its file after it was changed outside the editor; refuses over unsaved changes unless `discard_unsaved=true` |

### Node Tools (17)
| Tool | Description |
|------|-------------|
| `add_node` | Add node with type and properties |
| `delete_node` | Delete node (with undo support) |
| `duplicate_node` | Duplicate node and children |
| `move_node` | Move/reparent node |
| `update_property` | Set any property (auto type parsing) |
| `get_node_properties` | Get all node properties |
| `add_resource` | Add Shape/Material/etc to node |
| `set_anchor_preset` | Set Control anchor preset |
| `rename_node` | Rename a node in the scene |
| `connect_signal` | Connect signal between nodes |
| `disconnect_signal` | Disconnect signal connection |
| `get_node_groups` | Get groups a node belongs to |
| `set_node_groups` | Set node group membership |
| `find_nodes_in_group` | Find all nodes in a group |
| `get_editor_selection` | Get nodes selected in the Scene dock |
| `select_nodes` | Select (and optionally focus/inspect) nodes in the Scene dock |
| `clear_editor_selection` | Clear the Scene dock selection |

### Script Tools (12)
| Tool | Description |
|------|-------------|
| `list_scripts` | List all scripts with class info |
| `read_script` | Read script content |
| `create_script` | Create a new script (.gd, or .cs for Godot .NET) with a template |
| `edit_script` | Search/replace or full edit |
| `attach_script` | Attach a script to a node (checks the base class; for C#, that the class is built) |
| `validate_script` | Quick compile check of a script on disk (errors only); a .cs file is checked by building the C# project |
| `lint_gdscript` | Check GDScript before or after writing: errors, analyzer warnings with codes and suggestions, indentation against the project setting (.editorconfig / editor setting), whitespace; returns fixed code and can apply safe fixes |
| `get_class_reference` | Godot's class reference for the editor's exact version, offline: methods with full signatures, properties, signals, constants, enums, with their docs; also the project's class_name scripts and a name search |
| `build_csharp` | Build the project's C# code (Godot .NET) with the dotnet CLI; compiler errors and warnings with file, line and code |
| `close_script` | Close a script editor tab; refuses on unsaved edits unless told to discard (Godot 4.7+) |
| `reload_open_scripts` | Reload open scripts from disk, keeping unsaved buffers (Godot 4.7+) |
| `get_open_scripts` | List scripts open in editor |

### Editor Tools (16)
| Tool | Description |
|------|-------------|
| `get_editor_errors` | Get errors and stack traces |
| `get_output_log` | Get output panel content |
| `get_editor_screenshot` | Capture the editor window, or only the 3D/2D viewport; waits for imports/progress dialogs to finish first |
| `get_game_screenshot` | Capture running game |
| `execute_editor_script` | Run arbitrary GDScript in editor |
| `clear_output` | Clear output panel |
| `get_signals` | Get all signals of a node with connections |
| `reload_plugin` | Reload the MCP plugin (auto-reconnect) |
| `reload_project` | Rescan filesystem and reload scripts |
| `compare_screenshots` | Compare two screenshots |
| `set_auto_dismiss` | Auto-dismiss blocking editor dialogs ("Reload from disk?" etc.) |
| `get_editor_camera` | Get 3D editor camera position/rotation/FOV (+ snap settings on 4.6+) |
| `set_editor_camera` | Move the 3D editor camera to frame a view |
| `get_unsaved_state` | Report open scenes/scripts with unsaved changes (unsaved scripts need Godot 4.7+; before 4.7 unsaved scenes are read from the scene tabs) |
| `save_all` | Save all open scenes and modified script buffers, report what was saved (scripts need Godot 4.7+) |
| `show_editor_dock` | Bring an editor dock or main screen to the front (2D, 3D, Script, Game, FileSystem, Inspector, Output, ...), or list them when called without a name (docks other than main screens need Godot 4.6+) |

### Input Tools (5)
| Tool | Description |
|------|-------------|
| `simulate_key` | Simulate keyboard key press/release |
| `simulate_mouse_click` | Simulate mouse click at position |
| `simulate_mouse_move` | Simulate mouse movement |
| `simulate_action` | Simulate Godot Input Action |
| `simulate_sequence` | Sequence of input events with frame delays; `wait_until_done` waits until the game has played it |

### Input Map Tools (2)
| Tool | Description |
|------|-------------|
| `get_input_actions` | List all input actions |
| `set_input_action` | Create/modify input action |

### Runtime Tools (20)
| Tool | Description |
|------|-------------|
| `get_game_scene_tree` | Scene tree of running game |
| `get_game_node_properties` | Properties and script variables of a node in the running game |
| `set_game_node_property` | Set node property in running game |
| `execute_game_script` | Run GDScript inside the running game: read and change script variables, call functions, print values back |
| `capture_frames` | Multi-frame screenshot capture |
| `record_frames` | Record many frames to PNG files on disk |
| `monitor_properties` | Record property values over time |
| `watch_signals` | Log signal emissions on nodes over a duration |
| `start_recording` | Start input recording |
| `stop_recording` | Stop input recording |
| `replay_recording` | Replay recorded input |
| `find_nodes_by_script` | Find game nodes by script |
| `get_autoload` | Get autoload node properties |
| `find_ui_elements` | Find UI elements in game |
| `click_button_by_text` | Click button by text content |
| `wait_for_node` | Wait for node to appear |
| `find_nearby_nodes` | Find nodes near position |
| `navigate_to` | Navigate to target position |
| `move_to` | Walk character to target |
| `batch_get_properties` | Batch get multiple node properties |

### Animation Tools (6)
| Tool | Description |
|------|-------------|
| `list_animations` | List all animations in AnimationPlayer |
| `create_animation` | Create new animation |
| `add_animation_track` | Add track (value/position/rotation/method/bezier) with an interpolation mode (makima on Godot 4.8+) |
| `set_animation_keyframe` | Insert keyframe into track |
| `get_animation_info` | Detailed animation info with all tracks/keys |
| `remove_animation` | Remove an animation |

### TileMap Tools (6)
| Tool | Description |
|------|-------------|
| `tilemap_set_cell` | Set a single tile cell |
| `tilemap_fill_rect` | Fill rectangular region with tiles |
| `tilemap_get_cell` | Get tile data at cell |
| `tilemap_clear` | Clear all cells |
| `tilemap_get_info` | TileMapLayer info and tile set sources |
| `tilemap_get_used_cells` | List of used cells |

### Theme & UI Tools (9)
| Tool | Description |
|------|-------------|
| `create_theme` | Create Theme resource file |
| `set_theme_color` | Set theme color override |
| `set_theme_constant` | Set theme constant override |
| `set_theme_font_size` | Set theme font size override |
| `set_theme_stylebox` | Set StyleBoxFlat override |
| `setup_control` | Configure Control/Container layout in one call (`fit_text` font resize-to-fit on Godot 4.8+) |
| `add_virtual_joystick` | Add an on-screen VirtualJoystick bound to input actions (Godot 4.7+) |
| `set_theme_sound` | Set or remove a theme sound (pressed_sound, hover_sound, focus_sound, ...) as an override on one Control, or in a Theme resource for every control of a type (Godot 4.8+) |
| `get_theme_info` | Get theme overrides info (sound overrides on Godot 4.8+) |

### Profiling Tools (2)
| Tool | Description |
|------|-------------|
| `get_performance_monitors` | All performance monitors (FPS, memory, physics, etc.) |
| `get_editor_performance` | Quick performance summary |

### Batch & Refactoring Tools (7)
| Tool | Description |
|------|-------------|
| `find_nodes_by_type` | Find all nodes of a type |
| `find_signal_connections` | Find all signal connections in scene |
| `batch_set_property` | Set property on all nodes of a type |
| `batch_add_nodes` | Add a whole node tree in one call |
| `find_node_references` | Search project files for pattern |
| `get_scene_dependencies` | Get resource dependencies |
| `cross_scene_set_property` | Set property across all scenes |

### Shader Tools (6)
| Tool | Description |
|------|-------------|
| `create_shader` | Create shader with template |
| `read_shader` | Read shader file |
| `edit_shader` | Edit shader (replace/search-replace) |
| `assign_shader_material` | Assign ShaderMaterial to node |
| `set_shader_param` | Set shader parameter |
| `get_shader_params` | Get all shader parameters |

### Export Tools (4)
| Tool | Description |
|------|-------------|
| `list_export_presets` | List export presets |
| `export_project` | Get export command for preset |
| `export_patch_pck` | Export a patch PCK with only files changed since given base packs |
| `get_export_info` | Export-related project info |

### Resource Tools (5)
| Tool | Description |
|------|-------------|
| `read_resource` | Read .tres resource properties |
| `edit_resource` | Edit resource properties |
| `create_resource` | Create new .tres resource |
| `get_resource_preview` | Get resource thumbnail |
| `wait_for_import` | Scan and wait until given files are imported (per-file state, timeout) |

### Physics Tools (6)
| Tool | Description |
|------|-------------|
| `setup_collision` | Add collision shapes to nodes |
| `set_physics_layers` | Set collision layer/mask |
| `get_physics_layers` | Get collision layer/mask info |
| `add_raycast` | Add RayCast2D/3D node |
| `setup_physics_body` | Configure physics body properties |
| `get_collision_info` | Get collision shape details |

### 3D Scene Tools (9)
| Tool | Description |
|------|-------------|
| `add_mesh_instance` | Add MeshInstance3D with primitive mesh |
| `setup_lighting` | Add/configure light nodes (contact shadows on Godot 4.8+) |
| `set_material_3d` | Set StandardMaterial3D properties (incl. packed ORM texture, AO, texture channels, save as .tres) |
| `setup_environment` | Configure WorldEnvironment |
| `setup_camera_3d` | Configure Camera3D properties |
| `add_gridmap` | Set up GridMap node |
| `get_gridmap_info` | Inspect a GridMap: MeshLibrary, bounds, per-item counts, filtered cells (octant summary on 4.7+) |
| `add_trail_3d` | Add a Trail3D ribbon drawn behind a moving object (Godot 4.8+) |
| `focus_node` | Point the 3D editor camera at a node so it fills the view (preset angles, fill ratio) |

### Particle Tools (5)
| Tool | Description |
|------|-------------|
| `create_particles` | Create GPUParticles2D/3D |
| `set_particle_material` | Configure ParticleProcessMaterial (`preserve_color` on Godot 4.8+) |
| `set_particle_color_gradient` | Set color gradient for particles |
| `apply_particle_preset` | Apply preset (fire, smoke, sparks, etc.) |
| `get_particle_info` | Get particle system details |

### Navigation Tools (5)
| Tool | Description |
|------|-------------|
| `setup_navigation_region` | Configure NavigationRegion |
| `bake_navigation_mesh` | Bake navigation mesh |
| `setup_navigation_agent` | Configure NavigationAgent |
| `set_navigation_layers` | Set navigation layers |
| `get_navigation_info` | Get navigation setup info |

### Audio Tools (6)
| Tool | Description |
|------|-------------|
| `get_audio_bus_layout` | Get audio bus layout info |
| `add_audio_bus` | Add audio bus |
| `set_audio_bus` | Configure audio bus properties |
| `add_audio_bus_effect` | Add effect to audio bus |
| `add_audio_player` | Add AudioStreamPlayer node |
| `get_audio_info` | Get audio-related node info |

### AnimationTree Tools (9)
| Tool | Description |
|------|-------------|
| `create_animation_tree` | Create AnimationTree |
| `get_animation_tree_structure` | Get tree structure |
| `add_state_machine_state` | Add state to state machine |
| `remove_state_machine_state` | Remove state from state machine |
| `add_state_machine_transition` | Add transition between states |
| `remove_state_machine_transition` | Remove state transition |
| `set_blend_tree_node` | Configure blend tree nodes |
| `set_tree_parameter` | Set AnimationTree parameter |
| `setup_ik_modifier` | Add and configure an IK SkeletonModifier3D (TwoBoneIK3D, CCDIK3D, FABRIK3D, ...) on a Skeleton3D (Godot 4.6+) |

### Analysis & Search Tools (6)
| Tool | Description |
|------|-------------|
| `find_unused_resources` | Find unreferenced resources |
| `analyze_signal_flow` | Map signal connections |
| `analyze_scene_complexity` | Analyze scene performance |
| `find_script_references` | Find where script/resource is used |
| `detect_circular_dependencies` | Find circular scene dependencies |
| `get_project_statistics` | Get project-wide statistics |

### Testing & QA Tools (6)
| Tool | Description |
|------|-------------|
| `run_test_scenario` | Run automated test scenario |
| `assert_node_state` | Assert node property values |
| `assert_screen_text` | Check for text on screen |
| `run_stress_test` | Run performance stress test |
| `set_game_speed` | Read/set the running game's Engine.time_scale (slow motion / fast-forward) |
| `get_test_report` | Get test results report |

### Smoke Test (1)
| Tool | Description |
|------|-------------|
| `run_smoke_test` | Play the whole game once by itself: press the buttons, use the input actions, open every scene. Returns script errors with file, line and the input before them, crashes, freezes, dead or covered buttons, endless falls, and a picture of the screens |

### Bug Reproduction Tools (4)
| Tool | Description |
|------|-------------|
| `repro_record` | Start the game and record all input by frame, with a fixed time step and random seed |
| `repro_finish` | End the recording, replay it once and return the first failure with value, input before it, script errors and picture |
| `repro_replay` | Replay the same input (e.g. after a fix): passes / still_fails / inconclusive, with before/after pictures |
| `repro_list` | List the recorded bugs with their last verdict |

### Reference Tools (2)
| Tool | Description |
|------|-------------|
| `find_broken_references` | References to files that are not there, with file, line and candidates (same name, rename in Git); files whose import failed |
| `repair_references` | Show the repair as a diff; apply it with a backup, import again and check that the files load; undo |

### Checkpoint Tools (4)
| Tool | Description |
|------|-------------|
| `checkpoint_create` | Make a named checkpoint of the project, unsaved work in the editor included |
| `checkpoint_list` | List the checkpoints |
| `checkpoint_diff` | What changed since a checkpoint, with the lines and who changed it: a tool, you in the editor, or something outside Godot |
| `checkpoint_restore` | Show what would be put back; with `apply: true` undo what tools changed. What you changed is left alone |

### Headless Tools (4)
| Tool | Description |
|------|-------------|
| `run_headless_scene` | Run a scene in a separate headless Godot process (e.g. a project's test suite) |
| `run_headless_script` | Run an `extends SceneTree` script with `godot --headless --script` |
| `get_godot_executable` | Path of the editor's Godot binary, project path and platform |
| `run_gut_tests` | Run the project's GUT unit tests headlessly (full suite, selected scripts or single tests); structured results parsed from GUT's JUnit XML |

### Android Tools (3)
| Tool | Description |
|------|-------------|
| `list_android_devices` | List Android devices visible to adb |
| `get_android_preset_info` | Read an Android export preset's package name/export path |
| `deploy_to_android` | Export APK, install via adb and launch (like Remote Deploy) |

### Connection Tools (1)
| Tool | Description |
|------|-------------|
| `wait_for_editor` | Wait until the Godot editor has connected to this server (server-side, timeout) |

## C# (Godot .NET)

Godot MCP Pro works in a Godot .NET editor with C# scripts (v1.22.0+):

- `create_script` with a `.cs` path writes `public partial class <FileName> : <extends>` (Godot requires the class to be named after the file) and, when the project has none yet, the `.csproj` and `.sln` that the editor's *Project > Tools > C# > Create C# solution* writes. `read_script` and `edit_script` work on `.cs` as on `.gd`.
- `build_csharp` builds the project with the dotnet CLI (the same solution and output folder as the editor's Build button) and returns the compiler's errors and warnings with file, line and code (`CS1002`, ...). The .NET editor reloads the new assembly by itself. `validate_script` on a `.cs` file runs this build and reports that file's errors.
- `attach_script` refuses a C# class that is not built yet, and a script whose base class does not fit the node.
- Runtime tools work on C# nodes: the scene tree, reading and writing `[Export]` properties, `find_nodes_by_script`. `execute_game_script` code is GDScript: call C# methods and connect C# signals by their C# names.
- Needs the .NET SDK: 8.0+ for Godot 4.4 to 4.7, 10.0+ for Godot 4.8 (its packages target `net10.0`). `dotnet` is looked up in its usual install folders and on PATH; pass `dotnet_path` otherwise.
- GDScript-only: `lint_gdscript` (on a `.cs` file it points to `validate_script` / `build_csharp`), `run_gut_tests` (GUT), and the code of `execute_editor_script` / `execute_game_script`.

**Verified:** Windows 11, headless Godot .NET editor 4.4.1 and 4.8 stable with v1.30.0, 4.7.2 with v1.26.0 (`addon_tests/live_csharp.mjs`: create, edit, build errors, attach, `play_scene`, then reading and writing a C# property, calling a C# method and receiving a C# signal in the running game); a standard (non-.NET) 4.7.2 or 4.8 editor answers C# requests with a clear error, and an SDK too old for the Godot version (e.g. .NET 9 with Godot 4.8) is named with the version to install.

**Not verified (未確認):** macOS and Linux; Godot 4.5 and 4.6 .NET; a GUI editor; exporting C# projects; Android/iOS with C#; `[GlobalClass]` C# types as `add_node` types; C# projects with several `.csproj` files.

## Key Features

- **Undo**: Most scene edits go through Godot's UndoRedo and support Ctrl+Z. Scripts, other files and project settings do not, so keep the project in Git
- **Checkpoints**: Put back what the AI changed, also files and project settings. They do not replace Git
- **Smart Type Parsing**: `"Vector2(100, 200)"`, `"#ff0000"`, `"Color(1,0,0)"` auto-converted
- **Auto-Reconnect**: Exponential backoff reconnection (1s → 2s → 4s ... → 60s max)
- **Heartbeat**: 10s ping/pong keeps connection alive
- **Helpful Errors**: Error responses include suggestions for next steps

## How it compares

There are good free Godot MCP servers. We ran the same job through [xo](https://github.com/xibbon/xo) 0.1.0 and [godot-ai](https://github.com/hi-godot/godot-ai) 4.6.1 with a script and no AI, 5 times each (15 December 2026, Windows 11, Godot 4.8): install, play with a fixed input, show the failure, change the code, play the same input again. All three finished every run.

| | Godot MCP Pro | xo | godot-ai |
|---|---|---|---|
| Price | $15 once | free, open source | free, open source |
| Install | one command | build it from source (no download on that day), then 2 commands | unzip, uv or Python, 2 clicks |
| Text your AI gets at the start (tool definitions and instructions) | about 220,000 characters, about 5,000 in Code mode (version 1.25) | 3,800 | 127,100 |
| Records what a person plays | yes | no | no |
| Finds the first failing moment, judges the fix | yes | you or your AI do | you or your AI do |
| A crate moved by random numbers ended at the same place in all 5 replays | yes | no | no |

**Choose a free one** when a fixed list of inputs is enough to show your bugs: both replayed it reliably. xo reads lightest and can set breakpoints; godot-ai needs no compiler, supports many clients and has many users. **Choose Godot MCP Pro** when you want to play until the bug shows and have the recording, the moment of the failure and the verdict on the fix.

## Known limits of 1.25

For 1.24 every tool was tried with wrong names, values and files, and 288 answers were not true. 1.24 corrected 212 of them, 1.25 the other 76. These limits remain:

- **Renaming and moving nodes.** `rename_node` and `move_node` correct animation tracks, node paths and viewport textures in the open scene. Paths written in scripts are not corrected. Other paths that could not be corrected, such as those in a file that other scenes may use, are listed in `lost_paths` with the reason.
- **Checkpoints** cannot:
  - go back to before the first checkpoint, or cover what is outside the project folder (`user://`, installed programs, online services).
  - tell whether you or your AI client's own file tools changed a file outside Godot. Such changes are listed, and only you can put them back, in the panel.
  - put back a part of a scene that both you and a tool edited: a scene goes back as a whole. Its Ctrl+Z history is cleared.
  - copy text that you typed into a script inside a scene file, or changes to a resource in the Inspector, before you save them. Such files are left alone until you do.
  - close a scene tab on Godot 4.4: if a scene that the AI made is open, close its tab first.
- Save what you changed in a `.tres` file in the Inspector before you go on in another program: when that program writes the same file and you come back to the Godot window, Godot itself reads the file again, and your unsaved change is gone.
- **When no copy can be made** (the disk is full, the limit is reached), a tool stops before it changes anything. In the History tab you can let tools go on without copies, or switch automatic checkpoints off.
- **Several projects open in Godot:** without `GODOT_MCP_PROJECT` the server may work with the one you did not mean.
- **Replays** do not repeat everything, see [What a replay cannot repeat](#record-a-bug-fix-it-replay-it).
- **Not verified for 1.25 (未確認):** macOS and Linux with Godot; putting back on a file system that tells letter case apart; the History tab on a screen with Godot 4.5, 4.6 and 4.7; setup without Node.js on macOS and Linux, and the `.mcpb` file in Claude Desktop, were not repeated for this version; Godot .NET 4.5 and 4.6; GUT end to end.

All changes and what was tested: [CHANGELOG.md](../CHANGELOG.md).

## License

The editor plugin in this repository is MIT-licensed ([LICENSE](../LICENSE)). The server of the Free Edition has [its own license](../server/LICENSE) (PolyForm Shield 1.0.0). The full package with its server is proprietary; its purchase includes lifetime updates.

The TypeScript source of the server is in the zip (`server/src`), so you can read what it does. The LICENSE in the zip lets you use the package in any number of your own projects, commercial ones included, and install it on any number of your own machines. It does not let you redistribute or share it or any part of its source code, or redistribute a modified version as a competing product.
