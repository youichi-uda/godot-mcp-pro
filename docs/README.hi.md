> **Language:** [English](FULL-VERSION.md) | [日本語](README.ja.md) | [Português (BR)](README.pt-br.md) | [Español](README.es.md) | [Русский](README.ru.md) | [简体中文](README.zh.md) | हिन्दी

# Godot MCP Pro

AI-powered Godot गेम डेवलपमेंट के लिए प्रीमियम MCP (Model Context Protocol) सर्वर। Claude जैसे AI assistants को सीधे आपके Godot editor से जोड़ता है, **209 powerful tools** के साथ।

## Architecture

```
AI Assistant ←—stdio/MCP—→ Node.js Server ←—WebSocket:6505—→ Godot Editor Plugin
```

- **Real-time**: WebSocket connection से instant feedback मिलता है, file polling की जरूरत नहीं
- **Editor Integration**: Godot के editor API, UndoRedo system और scene tree तक पूरी access
- **JSON-RPC 2.0**: सही error codes और suggestions के साथ standard protocol

**Tested:** 1.25 को Windows 11 पर Godot 4.4.1, 4.5.1, 4.6.2, 4.8 stable और 4.7.2 .NET के साथ test किया गया। यह version macOS और Linux पर test नहीं हुआ। 1.24 के साथ macOS (Apple silicon) और Ubuntu (x64) पर सिर्फ setup test हुआ था, Godot के बिना।

## इस repo में क्या है

> इस repository में [Free Edition](../README.md) (63 tools: server और plugin) और वह plugin है जिसे दोनों editions इस्तेमाल करते हैं। Free Edition [Releases](https://github.com/youichi-uda/godot-mcp-pro/releases/latest) से download होता है। यह page full version (209 tools) के बारे में है; उसका server paid package में है — **one-time purchase**, lifetime updates:
>
> - **Buy Me a Coffee**: <https://buymeacoffee.com/y1uda/extras>
> - **itch.io**: <https://y1uda.itch.io/godot-mcp-pro>
>
> यहाँ का `server/` folder Free Edition का server है।

## Quick Start

Godot 4.4+ चाहिए। Windows package के साथ Node.js आता है; macOS और Linux पर, अगर आपके पास Node.js नहीं है, तो setup आधिकारिक Node.js को अपने folder में ले आता है। (Windows on Arm x64 copy use करता है, इसे test नहीं किया गया है।) Full paid package के साथ:

1. Zip को ऐसी जगह extract करें जहाँ वह बना रह सके।
2. Windows: **`setup.cmd`** पर double-click करें। macOS / Linux: `sh setup.sh`। Project और अपने AI clients चुनें।
3. Project को Godot में खोलें और अपना AI client project folder में शुरू करें।

Setup plugin को install और enable करता है, server को आपके clients की configuration में जोड़ता है (बाकी entries जैसी हैं वैसी रहती हैं), और नतीजा जाँचता है। `setup.cmd doctor --project <dir>` समस्याएँ ढूँढता है, `repair --project <dir>` उन्हें ठीक करता है, `undo` पिछली बार बदली गई फ़ाइलें वापस रख देता है। `npm install` नहीं, build नहीं। Details, update और हाथ से करने के लिए: [INSTALL.md](../INSTALL.md)।

**Claude Desktop** बिना setup के: zip में से `godot-mcp-pro.mcpb` पर double-click करें; plugin फिर भी project में जाता है।

### 1. अपना Mode चुनें

Godot MCP Pro हर client की सीमाओं के हिसाब से कई modes देता है:

| Mode | Tools | किसके लिए सबसे अच्छा |
|------|-------|----------|
| **Full** (default) | 209 | Claude Code, Codex, Cursor, VS Code Copilot, Cline |
| **Code** (`--code`) | 3 | ऐसे clients जो हर tool definition को context में रख देते हैं |
| **3D** (`--3d`) | 100 | Antigravity और 3D की जरूरत वाले अन्य 100-tool-limit clients |
| **Lite** (`--lite`) | 94 | Windsurf, JetBrains Junie, Gemini CLI |
| **Minimal** (`--minimal`) | 35 | OpenCode, छोटे context वाले local LLMs |

**Code** AI को 209 की जगह तीन tools देता है: `godot_search` tools और उनके parameters ढूँढता है, `godot_run` उन्हें बुलाने वाला JavaScript चलाता है, `godot_inspect` वही उन tools के साथ करता है जो कुछ बदलते नहीं। सभी 209 tools उपलब्ध रहते हैं। AI को करीब 220,000 की जगह करीब 5,000 characters पढ़ने पड़ते हैं।

`--3d` में core tools के साथ physics, AnimationTree और navigation शामिल हैं, लेकिन 100-tool cap के अंदर रहने के लिए `uid_to_project_path`, `project_path_to_uid`, `compare_screenshots`, `clear_output`, `close_script`, `reload_open_scripts`, `set_anchor_preset`, `click_button_by_text`, `clear_editor_selection`, `reload_plugin`, `build_csharp` और `show_editor_dock` को छोड़ दिया गया है।

```json
{
  "mcpServers": {
    "godot-mcp-pro": {
      "command": "node",
      "args": ["/path/to/server/build/index.js", "--lite"]
    }
  }
}
```

सबसे छोटे footprint के लिए `--lite` को `--minimal` से replace करें।

- **Lite** में शामिल: project, scene, node, script, editor, input, runtime और input_map tools।
- **Minimal** में शामिल: 35 essential tools — project info, scene management, node CRUD, script editing, editor errors, input simulation और runtime inspection।

अगर Godot में कई projects खुले हैं, तो server की configuration में `"env": { "GODOT_MCP_PROJECT": "C:/games/my-game" }` जोड़ें। तब server किसी दूसरे project को कुछ नहीं भेजता। इसके बिना वह सबसे पहले connect हुए editor को use करता है, जो शायद वह न हो जो आप चाहते हैं।

### 2. CLI Mode (MCP का विकल्प)

MCP support न रखने वाले clients के लिए, या जब आप zero context overhead चाहते हैं, terminal/bash tool से सीधे CLI use करें। CLI को build की ज़रूरत नहीं: zip का server चलने के लिए तैयार है। अगर Node.js इंस्टॉल नहीं है, तो `node` की जगह package में रखी कॉपी इस्तेमाल करें: Windows पर `runtime/win-x64/node.exe`, बाकी पर `runtime/<system>/node`।

```bash
# Top-level help — shows all command groups
node /path/to/server/build/cli.js --help

# Group help — shows commands in a group
node /path/to/server/build/cli.js node --help

# Command help — shows options for a command
node /path/to/server/build/cli.js node add --help

# Execute
node /path/to/server/build/cli.js project info
node /path/to/server/build/cli.js scene play
node /path/to/server/build/cli.js node add --type CharacterBody3D --name Player
```

`/path/to/` को उस actual path से replace करें जहाँ आपने files extract की हैं।

CLI WebSocket के जरिए सीधे Godot editor plugin से connect होता है। इसके लिए जरूरी है:
- MCP plugin enabled के साथ Godot editor चल रहा हो
- Server को build करने की ज़रूरत नहीं: zip का server चलने के लिए तैयार है
- 6510-6514 range में एक available port

**फायदा**: LLMs सभी tool definitions पहले से load करने की बजाय `--help` के जरिए capabilities को धीरे-धीरे discover करते हैं। यह terminal access वाले किसी भी LLM client के साथ काम करता है, tool count limits चाहे जो हों।

### 3. Client Compatibility

| Client | Recommended Mode | Notes |
|--------|-----------------|-------|
| Claude Code | Full (default) | Deferred tool loading — minimal context cost |
| VS Code Copilot | Full | Virtual Tools, tools को auto-group करते हैं |
| OpenAI Codex CLI | Full | MCPSearch overflow को defer करता है |
| Cline | Full | कोई hard limit नहीं; whitelist के लिए `enabledTools` use करें |
| Roo Code | Full | कोई hard limit नहीं |
| Windsurf | Lite | 100 tool limit |
| JetBrains Junie | Lite | 100 tool limit |
| Gemini CLI | Lite | ~100 client limit; finer control के लिए `excludeTools` use करें |
| Cursor | Full | Tool limit हटा दी गई (Dynamic Context Discovery) |
| OpenCode | Minimal or CLI | ~40 tools के बाद models degrade होते हैं |
| Local LLMs (LM Studio, etc.) | Minimal or CLI | Context window bottleneck है |

### 4. Use करना शुरू करें

Plugin enabled state में अपना Godot project खोलें, फिर editor के साथ interact करने के लिए Claude Code use करें।

## AI के बदलाव वापस लें

कोई tool पहली बार आपका project बदले, उससे पहले plugin खुद एक checkpoint बनाता है। MCP Pro panel का **History** tab दिखाता है कि उसके बाद क्या बदला, lines के साथ, और किसने बदला: किसी tool ने, आपने editor में, या Godot के बाहर किसी चीज़ ने। Tools के सारे बदलाव वापस लें, या सिर्फ चुनी हुई files। आपके अपने बदलाव कभी अपने आप select नहीं होते। वापस लेने से पहले मौजूदा state की copy बनती है, इसलिए इस undo को भी वापस लिया जा सकता है।

Full और Code mode में AI भी अपने बदलाव वापस ले सकता है। Lite, 3D और Minimal में भी checkpoints बनते हैं, और आप panel से बदलाव वापस लेते हैं।

**यह Git की जगह नहीं लेता।** Copies project के अंदर `.godot_mcp/` में रहती हैं (Git इन्हें ignore करता है), कुल मिलाकर ज़्यादा से ज़्यादा 1 GB। इनमें आपकी files जैसी हैं वैसी ही होती हैं, इसलिए project folder किसी को देते समय यह folder शामिल न करें। 20 MB से बड़ी, या कुल 500 MB से ऊपर की binary files copy नहीं होतीं। बड़े project में पहली copies में समय लगता है (हमारे computer पर 10,000 files के लिए 30 से 45 सेकंड); तब तक बदलाव करने वाले tools जवाब देते हैं कि उन्हें इंतज़ार करना है। पहले checkpoint से पहले की state पर नहीं लौटा जा सकता, और project folder के बाहर की चीज़ें शामिल नहीं हैं। बाकी सीमाएँ: [Known limits](FULL-VERSION.md#known-limits-of-125) (English में)।

## सभी 209 Tools

### Project Tools (10)
| Tool | विवरण |
|------|-------------|
| `get_project_info` | Project metadata, version, viewport, autoloads |
| `get_filesystem_tree` | Filtering के साथ recursive file tree |
| `search_files` | Fuzzy/glob file search (Godot 4.8+ पर `fuzzy` के साथ engine FuzzySearch ranking) |
| `search_in_files` | Project files में content search करें |
| `get_project_settings` | project.godot settings पढ़ें |
| `set_project_setting` | Editor API से project settings set करें |
| `uid_to_project_path` | UID → res:// conversion |
| `project_path_to_uid` | res:// → UID conversion |
| `add_autoload` | Autoload singleton register करें |
| `remove_autoload` | Autoload singleton remove करें |

### Scene Tools (11)
| Tool | विवरण |
|------|-------------|
| `get_scene_tree` | Hierarchy के साथ live scene tree |
| `get_scene_file_content` | .tscn file का raw content |
| `create_scene` | नई scene files बनाएं |
| `open_scene` | Editor में scene खोलें |
| `reload_scene_from_path` | Editor के बाहर बदली गई file से खुले हुए scene को फिर से load करें |
| `delete_scene` | Scene file delete करें |
| `add_scene_instance` | Scene को child node के रूप में instance करें |
| `play_scene` | Scene run करें (main/current/custom) |
| `stop_scene` | Running scene stop करें |
| `save_scene` | Current scene disk पर save करें |
| `get_scene_exports` | Scene file के सभी scripted nodes के @export variables list करें |

### Node Tools (17)
| Tool | विवरण |
|------|-------------|
| `add_node` | Type और properties के साथ node add करें |
| `delete_node` | Node delete करें (undo support के साथ) |
| `duplicate_node` | Node और children duplicate करें |
| `move_node` | Node move/reparent करें |
| `update_property` | कोई भी property set करें (auto type parsing) |
| `get_node_properties` | Node की सभी properties पाएं |
| `add_resource` | Node में Shape/Material/etc add करें |
| `set_anchor_preset` | Control anchor preset set करें |
| `rename_node` | Scene में node rename करें |
| `connect_signal` | Nodes के बीच signal connect करें |
| `disconnect_signal` | Signal connection disconnect करें |
| `get_node_groups` | Node किन groups में है, यह पाएं |
| `set_node_groups` | Node group membership set करें |
| `find_nodes_in_group` | Group के सभी nodes खोजें |
| `get_editor_selection` | Scene dock में selected nodes पाएं |
| `select_nodes` | Scene dock में nodes select करें (और optionally focus/inspect करें) |
| `clear_editor_selection` | Scene dock selection clear करें |

### Script Tools (12)
| Tool | विवरण |
|------|-------------|
| `list_scripts` | Class info के साथ सभी scripts list करें |
| `read_script` | Script content पढ़ें |
| `create_script` | Template के साथ नई script बनाएं |
| `edit_script` | Search/replace या full edit |
| `attach_script` | Node में script attach करें |
| `validate_script` | GDScript syntax validate करें |
| `lint_gdscript` | Check GDScript before or after writing: errors, analyzer warnings, indentation against the project setting, fixes |
| `get_class_reference` | Godot's class reference for the editor's exact version, offline (signatures and docs) |
| `build_csharp` | Build the project's C# code (Godot .NET) with the dotnet CLI; compiler errors and warnings with file, line and code |
| `close_script` | Script editor tab close करें; unsaved edits होने पर मना करता है, जब तक discard करने को न कहा जाए (Godot 4.7+) |
| `reload_open_scripts` | Unsaved buffers रखते हुए open scripts को disk से reload करें (Godot 4.7+) |
| `get_open_scripts` | Editor में open scripts list करें |

### Editor Tools (16)
| Tool | विवरण |
|------|-------------|
| `get_editor_errors` | Errors और stack traces पाएं |
| `get_output_log` | Output panel content पाएं |
| `get_editor_screenshot` | Editor viewport capture करें |
| `get_game_screenshot` | Running game capture करें |
| `execute_editor_script` | Editor में arbitrary GDScript run करें |
| `clear_output` | Output panel clear करें |
| `get_signals` | Connections के साथ node के सभी signals पाएं |
| `reload_plugin` | MCP plugin reload करें (auto-reconnect) |
| `reload_project` | Filesystem rescan करें और scripts reload करें |
| `compare_screenshots` | दो screenshots compare करें |
| `set_auto_dismiss` | Blocking editor dialogs ("Reload from disk?" आदि) को auto-dismiss करें |
| `get_editor_camera` | 3D editor camera की position/rotation/FOV पाएं (4.6+ पर snap settings भी) |
| `set_editor_camera` | View frame करने के लिए 3D editor camera move करें |
| `get_unsaved_state` | Unsaved changes वाले open scenes/scripts report करें (unsaved lists के लिए Godot 4.7+ जरूरी) |
| `save_all` | सभी open scenes और modified script buffers save करें, क्या save हुआ यह report करें (scripts के लिए Godot 4.7+ जरूरी) |
| `show_editor_dock` | Editor dock या main screen को front पर लाएं (2D, 3D, Script, Game, FileSystem, Inspector, Output, ...), या बिना name के call करने पर उनकी list दें (main screens के अलावा docks के लिए Godot 4.6+ जरूरी) |

### Input Tools (5)
| Tool | विवरण |
|------|-------------|
| `simulate_key` | Keyboard key press/release simulate करें |
| `simulate_mouse_click` | Position पर mouse click simulate करें |
| `simulate_mouse_move` | Mouse movement simulate करें |
| `simulate_action` | Godot Input Action simulate करें |
| `simulate_sequence` | Frame delays के साथ input events का sequence |

### Input Map Tools (2)
| Tool | विवरण |
|------|-------------|
| `get_input_actions` | सभी input actions list करें |
| `set_input_action` | Input action create/modify करें |

### Runtime Tools (20)
| Tool | विवरण |
|------|-------------|
| `get_game_scene_tree` | Running game का scene tree |
| `get_game_node_properties` | Running game में node properties |
| `set_game_node_property` | Running game में node property set करें |
| `execute_game_script` | Game context में GDScript run करें |
| `capture_frames` | Multi-frame screenshot capture |
| `record_frames` | कई frames को disk पर PNG files में record करें |
| `monitor_properties` | समय के साथ property values record करें |
| `watch_signals` | एक duration तक nodes पर signal emissions log करें |
| `start_recording` | Input recording शुरू करें |
| `stop_recording` | Input recording बंद करें |
| `replay_recording` | Recorded input replay करें |
| `find_nodes_by_script` | Script से game nodes खोजें |
| `get_autoload` | Autoload node properties पाएं |
| `find_ui_elements` | Game में UI elements खोजें |
| `click_button_by_text` | Text content से button click करें |
| `wait_for_node` | Node के appear होने का इंतजार करें |
| `find_nearby_nodes` | Position के पास nodes खोजें |
| `navigate_to` | Target position पर navigate करें |
| `move_to` | Character को target तक चलाएं |
| `batch_get_properties` | एक साथ कई node properties पाएं |

### Animation Tools (6)
| Tool | विवरण |
|------|-------------|
| `list_animations` | AnimationPlayer की सभी animations list करें |
| `create_animation` | नई animation बनाएं |
| `add_animation_track` | Track add करें (value/position/rotation/method/bezier), interpolation mode के साथ (Godot 4.8+ पर makima) |
| `set_animation_keyframe` | Track में keyframe insert करें |
| `get_animation_info` | सभी tracks/keys के साथ detailed animation info |
| `remove_animation` | Animation remove करें |

### TileMap Tools (6)
| Tool | विवरण |
|------|-------------|
| `tilemap_set_cell` | एक tile cell set करें |
| `tilemap_fill_rect` | Rectangular region को tiles से भरें |
| `tilemap_get_cell` | Cell का tile data पाएं |
| `tilemap_clear` | सभी cells clear करें |
| `tilemap_get_info` | TileMapLayer info और tile set sources |
| `tilemap_get_used_cells` | Used cells की list |

### Theme & UI Tools (9)
| Tool | विवरण |
|------|-------------|
| `create_theme` | Theme resource file बनाएं |
| `set_theme_color` | Theme color override set करें |
| `set_theme_constant` | Theme constant override set करें |
| `set_theme_font_size` | Theme font size override set करें |
| `set_theme_stylebox` | StyleBoxFlat override set करें |
| `setup_control` | एक call में Control/Container layout configure करें (Godot 4.8+ पर `fit_text` font resize-to-fit) |
| `add_virtual_joystick` | Input actions से bound on-screen VirtualJoystick add करें (Godot 4.7+) |
| `set_theme_sound` | Control पर theme sound override set या remove करें (pressed_sound, hover_sound, focus_sound, ...) (Godot 4.8+) · `theme_path` + `theme_type` → Theme resource |
| `get_theme_info` | Theme overrides info पाएं (Godot 4.8+ पर sound overrides) |

### Profiling Tools (2)
| Tool | विवरण |
|------|-------------|
| `get_performance_monitors` | सभी performance monitors (FPS, memory, physics, etc.) |
| `get_editor_performance` | Quick performance summary |

### Batch & Refactoring Tools (7)
| Tool | विवरण |
|------|-------------|
| `find_nodes_by_type` | किसी type के सभी nodes खोजें |
| `find_signal_connections` | Scene में सभी signal connections खोजें |
| `batch_set_property` | किसी type के सभी nodes पर property set करें |
| `batch_add_nodes` | एक call में पूरा node tree add करें |
| `find_node_references` | Project files में pattern search करें |
| `get_scene_dependencies` | Resource dependencies पाएं |
| `cross_scene_set_property` | सभी scenes में property set करें |

### Shader Tools (6)
| Tool | विवरण |
|------|-------------|
| `create_shader` | Template के साथ shader बनाएं |
| `read_shader` | Shader file पढ़ें |
| `edit_shader` | Shader edit करें (replace/search-replace) |
| `assign_shader_material` | Node को ShaderMaterial assign करें |
| `set_shader_param` | Shader parameter set करें |
| `get_shader_params` | सभी shader parameters पाएं |

### Export Tools (4)
| Tool | विवरण |
|------|-------------|
| `list_export_presets` | Export presets list करें |
| `export_project` | Preset के लिए export command पाएं |
| `export_patch_pck` | दिए गए base packs के बाद बदली हुई files वाला patch PCK export करें |
| `get_export_info` | Export से जुड़ी project info |

### Resource Tools (5)
| Tool | विवरण |
|------|-------------|
| `read_resource` | .tres resource properties पढ़ें |
| `edit_resource` | Resource properties edit करें |
| `create_resource` | नया .tres resource बनाएं |
| `get_resource_preview` | Resource thumbnail पाएं |
| `wait_for_import` | दिए गए files import होने तक scan करें और wait करें (per-file state, timeout) |

### Physics Tools (6)
| Tool | विवरण |
|------|-------------|
| `setup_collision` | Nodes में collision shapes add करें |
| `set_physics_layers` | Collision layer/mask set करें |
| `get_physics_layers` | Collision layer/mask info पाएं |
| `add_raycast` | RayCast2D/3D node add करें |
| `setup_physics_body` | Physics body properties configure करें |
| `get_collision_info` | Collision shape details पाएं |

### 3D Scene Tools (9)
| Tool | विवरण |
|------|-------------|
| `add_mesh_instance` | Primitive mesh के साथ MeshInstance3D add करें |
| `setup_lighting` | Light nodes add/configure करें (Godot 4.8+ पर contact shadows) |
| `set_material_3d` | StandardMaterial3D properties set करें |
| `setup_environment` | WorldEnvironment configure करें |
| `setup_camera_3d` | Camera3D properties configure करें |
| `add_gridmap` | GridMap node set up करें |
| `get_gridmap_info` | GridMap inspect करें: MeshLibrary, bounds, per-item counts, filtered cells (4.7+ पर octant summary) |
| `add_trail_3d` | Moving object के पीछे draw होने वाला Trail3D ribbon add करें (Godot 4.8+) |
| `focus_node` | 3D editor camera को node की ओर point करें ताकि वह view भर दे (preset angles, fill ratio) |

### Particle Tools (5)
| Tool | विवरण |
|------|-------------|
| `create_particles` | GPUParticles2D/3D बनाएं |
| `set_particle_material` | ParticleProcessMaterial configure करें (Godot 4.8+ पर `preserve_color`) |
| `set_particle_color_gradient` | Particles के लिए color gradient set करें |
| `apply_particle_preset` | Preset apply करें (fire, smoke, sparks, etc.) |
| `get_particle_info` | Particle system details पाएं |

### Navigation Tools (5)
| Tool | विवरण |
|------|-------------|
| `setup_navigation_region` | NavigationRegion configure करें |
| `bake_navigation_mesh` | Navigation mesh bake करें |
| `setup_navigation_agent` | NavigationAgent configure करें |
| `set_navigation_layers` | Navigation layers set करें |
| `get_navigation_info` | Navigation setup info पाएं |

### Audio Tools (6)
| Tool | विवरण |
|------|-------------|
| `get_audio_bus_layout` | Audio bus layout info पाएं |
| `add_audio_bus` | Audio bus add करें |
| `set_audio_bus` | Audio bus properties configure करें |
| `add_audio_bus_effect` | Audio bus में effect add करें |
| `add_audio_player` | AudioStreamPlayer node add करें |
| `get_audio_info` | Audio से जुड़ी node info पाएं |

### AnimationTree Tools (9)
| Tool | विवरण |
|------|-------------|
| `create_animation_tree` | AnimationTree बनाएं |
| `get_animation_tree_structure` | Tree structure पाएं |
| `add_state_machine_state` | State machine में state add करें |
| `remove_state_machine_state` | State machine से state remove करें |
| `add_state_machine_transition` | States के बीच transition add करें |
| `remove_state_machine_transition` | State transition remove करें |
| `set_blend_tree_node` | Blend tree nodes configure करें |
| `set_tree_parameter` | AnimationTree parameter set करें |
| `setup_ik_modifier` | Skeleton3D पर IK SkeletonModifier3D (TwoBoneIK3D, CCDIK3D, FABRIK3D, ...) add और configure करें (Godot 4.6+) |

### Analysis & Search Tools (6)
| Tool | विवरण |
|------|-------------|
| `find_unused_resources` | Unreferenced resources खोजें |
| `analyze_signal_flow` | Signal connections map करें |
| `analyze_scene_complexity` | Scene performance analyze करें |
| `find_script_references` | Script/resource कहाँ use हुआ है, यह खोजें |
| `detect_circular_dependencies` | Circular scene dependencies खोजें |
| `get_project_statistics` | Project-wide statistics पाएं |

### Testing & QA Tools (6)
| Tool | विवरण |
|------|-------------|
| `run_test_scenario` | Automated test scenario run करें |
| `assert_node_state` | Node property values assert करें |
| `assert_screen_text` | Screen पर text check करें |
| `run_stress_test` | Performance stress test run करें |
| `set_game_speed` | Running game का Engine.time_scale पढ़ें/set करें (slow motion / fast-forward) |
| `get_test_report` | Test results report पाएं |

### Smoke Test (1)
| Tool | विवरण |
|------|-------------|
| `run_smoke_test` | पूरा game एक बार अपने आप खेलें: buttons दबाएं, input actions इस्तेमाल करें, हर scene खोलें। Script errors (file, line और उससे पहले के input के साथ), crash, freeze, काम न करने वाले या ढके हुए buttons, अंतहीन गिरना और screens की तस्वीर लौटाता है |

### Bug Reproduction Tools (4)
| Tool | विवरण |
|------|-------------|
| `repro_record` | Game शुरू करें और सारा input frame के हिसाब से record करें, fixed time step और random seed के साथ |
| `repro_finish` | Recording खत्म करें, उसे एक बार replay करें और पहली failure लौटाएँ: value, उससे पहले का input, script errors और picture |
| `repro_replay` | वही input फिर चलाएँ (जैसे fix के बाद): passes / still_fails / inconclusive, before/after pictures के साथ |
| `repro_list` | Record किए गए bugs को उनके आख़िरी verdict के साथ list करें |

### Reference Tools (2)
| Tool | विवरण |
|------|-------------|
| `find_broken_references` | उन files के references जो मौजूद नहीं हैं, file, line और candidates (same name, Git में rename) के साथ; वे files जिनका import fail हुआ |
| `repair_references` | Repair को diff के रूप में दिखाएँ; backup के साथ apply करें, फिर से import करें और जाँचें कि files load होती हैं; undo |

### Checkpoint Tools (4)
| Tool | विवरण |
|------|-------------|
| `checkpoint_create` | Project का नाम वाला checkpoint बनाएं, editor का unsaved काम भी शामिल |
| `checkpoint_list` | Checkpoints list करें |
| `checkpoint_diff` | Checkpoint के बाद क्या बदला, lines के साथ, और किसने बदला: tool ने, आपने editor में, या Godot के बाहर किसी चीज़ ने |
| `checkpoint_restore` | दिखाएं कि क्या वापस रखा जाएगा; `apply: true` के साथ tools के बदलाव वापस लें। आपके बदलाव वैसे ही रहते हैं |

### Headless Tools (4)
| Tool | विवरण |
|------|-------------|
| `run_headless_scene` | अलग headless Godot process में scene run करें (जैसे किसी project का test suite) |
| `run_headless_script` | `godot --headless --script` से `extends SceneTree` script run करें |
| `get_godot_executable` | Editor के Godot binary का path, project path और platform |
| `run_gut_tests` | Project के GUT unit tests headless चलाएं (full suite, selected scripts या single tests); GUT के JUnit XML से structured results |

### Android Tools (3)
| Tool | विवरण |
|------|-------------|
| `list_android_devices` | adb को दिखने वाले Android devices list करें |
| `get_android_preset_info` | Android export preset का package name/export path पढ़ें |
| `deploy_to_android` | APK export करें, adb से install करें और launch करें (Remote Deploy की तरह) |

### Connection Tools (1)
| Tool | विवरण |
|------|-------------|
| `wait_for_editor` | Godot editor के इस server से connect होने तक wait करें (server-side, timeout) |

## मुख्य Features

- **Undo**: ज़्यादातर scene edits Godot के UndoRedo से होकर जाते हैं और Ctrl+Z support करते हैं। Scripts, दूसरी files और project settings नहीं, इसलिए project को Git में रखें
- **Checkpoints**: AI ने जो बदला उसे वापस लें, files और project settings भी। ये Git की जगह नहीं लेते
- **Smart Type Parsing**: `"Vector2(100, 200)"`, `"#ff0000"`, `"Color(1,0,0)"` auto-convert होते हैं
- **Auto-Reconnect**: Exponential backoff reconnection (1s → 2s → 4s ... → 60s max)
- **Heartbeat**: 10s ping/pong connection को alive रखता है
- **Helpful Errors**: Error responses में next steps के लिए suggestions शामिल होते हैं

## तुलना

Godot के लिए अच्छे free MCP servers मौजूद हैं। हमने वही काम [xo](https://github.com/xibbon/xo) 0.1.0 और [godot-ai](https://github.com/hi-godot/godot-ai) 4.6.1 से भी करवाया, script से और बिना AI के, हर एक पर 5 बार (15 दिसंबर 2026, Windows 11, Godot 4.8): install, fixed input से play, failure दिखाना, code बदलना, वही input फिर से चलाना। तीनों ने हर run पूरा किया।

| | Godot MCP Pro | xo | godot-ai |
|---|---|---|---|
| कीमत | $15, एक बार | free, open source | free, open source |
| Install | एक command | source से build (उस दिन download नहीं था), फिर 2 commands | unzip, uv या Python, 2 clicks |
| शुरू में AI को मिलने वाला text | करीब 220,000 characters; Code mode में करीब 5,000 (1.25) | 3,800 | 127,100 |
| इंसान का खेला हुआ record करता है | हाँ | नहीं | नहीं |
| पहला failure ढूँढता है और fix को जाँचता है | हाँ | आप या आपका AI | आप या आपका AI |
| Random से चलने वाला crate पाँचों replays में एक ही जगह रुका | हाँ | नहीं | नहीं |

**Free वाला चुनें** अगर inputs की एक fixed list आपके bugs दिखाने के लिए काफी है: दोनों ने उसे भरोसे से दोहराया। xo में AI को सबसे कम पढ़ना पड़ता है और breakpoints हैं; godot-ai को compiler नहीं चाहिए और वह कई clients support करता है। **Godot MCP Pro चुनें** अगर आप bug दिखने तक खेलना चाहते हैं और recording, failure का पल और fix के बाद का नतीजा चाहते हैं।

## License

Full version proprietary है; शर्तें खरीदे गए package की `LICENSE` file में हैं। Purchase में lifetime updates शामिल हैं। Plugin MIT license पर है ([LICENSE](../LICENSE)), Free Edition का server PolyForm Shield 1.0.0 पर ([server/LICENSE](../server/LICENSE))।

Server का TypeScript source zip में है (`server/src`), इसलिए आप पढ़ सकते हैं कि वह क्या करता है। Zip का LICENSE आपको package को अपने कितने भी projects में, commercial projects सहित, इस्तेमाल करने और अपनी कितनी भी machines पर install करने देता है। यह आपको उसे या उसके source code के किसी भी हिस्से को redistribute या share करने की, या बदले हुए version को competing product के रूप में redistribute करने की अनुमति नहीं देता।
