> **Language:** English | [日本語](skills.ja.md) | [Português (BR)](skills.pt-br.md) | [Español](skills.es.md) | [Русский](skills.ru.md) | [简体中文](skills.zh.md) | [हिन्दी](skills.hi.md)

# Godot MCP Pro — Skills for AI Assistants

> Copy this file to `.claude/skills.md` in your Godot project root to give Claude Code full context on how to use Godot MCP Pro effectively.

## What is Godot MCP Pro?

You have access to 209 MCP tools that connect directly to the Godot 4 editor. You can create scenes, write scripts, simulate player input, inspect running games, and more — all without the user leaving this conversation. Most changes in the open scene go through Godot's UndoRedo system, so the user can take them back with Ctrl+Z. What a tool writes into a file at once (scripts, shaders, `edit_resource`, audio buses, project settings) is not in Ctrl+Z: `checkpoint_restore` puts it back.

## Essential Workflows

### 1. Explore a Project

Always start by understanding the project before making changes:

```
get_project_info          → project name, Godot version, renderer, viewport size
get_filesystem_tree       → directory structure (use filter: "*.tscn" or "*.gd")
get_scene_tree            → node hierarchy of the currently open scene
read_script               → read any GDScript file
get_project_settings      → check project configuration
```

### 2. Build a 2D Scene

```
create_scene   → create .tscn file with root node type
add_node       → add child nodes with properties
create_script  → write GDScript for game logic
attach_script  → attach script to a node
update_property → set position, scale, modulate, etc.
save_scene     → save to disk
reload_scene_from_path → loads an open scene again from its file. After you changed the file yourself, open_scene and the next tool that changes the scene do that by themselves; over unsaved edits only with discard_unsaved=true
run_gut_tests  → run the project's GUT unit tests headlessly (full suite, scripts, or single tests; structured pass/fail results)
```

**Example — creating a player:**
1. `create_scene` with root_type `CharacterBody2D`, path `res://scenes/player.tscn`
2. `add_node` type `Sprite2D` with texture property
3. `add_node` type `CollisionShape2D`
4. `add_resource` to assign a shape (e.g., `RectangleShape2D`) to the CollisionShape2D
5. `create_script` with movement logic
6. `attach_script` to the root node
7. `save_scene`

### 3. Build a 3D Scene

```
create_scene         → root_type: Node3D
add_mesh_instance    → add primitives (box, sphere, cylinder, plane)
add_scene_instance   → add a .glb/.gltf model with its skeleton, animations and materials
setup_lighting       → add DirectionalLight3D, OmniLight3D, or SpotLight3D
setup_environment    → sky, ambient light, fog, tonemap
setup_camera_3d      → camera with optional SpringArm3D for third-person
set_material_3d      → PBR materials (albedo, metallic, roughness, emission)
setup_collision      → add collision shapes to physics bodies
setup_physics_body   → configure mass, friction, gravity
get_gridmap_info     → inspect a GridMap: MeshLibrary, used-cell bounds, per-item counts (filter cells by item/bounds)
add_trail_3d         → add a Trail3D ribbon drawn behind a moving object — sword swings, projectiles (Godot 4.8+)
```

### 4. Write & Edit Scripts

```
create_script  → create new .gd file (provide full content)
edit_script    → modify existing scripts
  - Use `replacements: [{search: "old code", replace: "new code"}]` for targeted edits
  - Use `content` for full file replacement
  - Use `insert_at_line` + `text` for inserting code
validate_script → check for syntax errors without running
lint_gdscript  → errors + analyzer warnings + indentation vs the project setting, with fixes
  - Pass `code` (and the target `path`) to check BEFORE writing; `path` alone to check a file
  - `apply_fixes: true` writes the safe fixes (whitespace, re-indent, unused names → _name)
get_class_reference → Godot's class reference for the editor's exact version
  - Look up an API before using it instead of guessing: `class_name` + `member`, or `search`
build_csharp   → C# (Godot .NET): build the project, compiler errors with file/line/code
  - Run after every .cs change; attach_script and play_scene need a successful build
read_script    → read current content before editing
reload_open_scripts → reload open script tabs from disk after external edits (Godot 4.7+; tabs with unsaved edits are kept)
close_script   → close a script tab (Godot 4.7+; refuses unsaved edits unless discard_unsaved=true)
```

### 5. Playtest & Debug

```
play_scene             → launch the game (mode: "current", "main", or file path)
get_game_screenshot    → see what the game looks like right now
capture_frames         → capture multiple frames to observe motion/animation
get_game_scene_tree    → inspect the live scene tree at runtime
get_game_node_properties → read runtime values (position, health, state, etc.)
set_game_node_property → modify values in the running game
simulate_key           → press keys (WASD, SPACE, etc.) with duration
simulate_mouse_click   → click at viewport coordinates
simulate_action        → trigger InputMap actions (move_left, jump, etc.)
get_editor_errors      → check for runtime errors
stop_scene             → stop the game
```

**Playtesting loop:**
1. `play_scene` → start the game
2. `get_game_screenshot` → see current state
3. `simulate_key` / `simulate_action` → interact with the game
4. `capture_frames` → observe behavior over time
5. `get_game_node_properties` → check specific values
6. `stop_scene` → stop when done
7. Fix issues in scripts → repeat

### 6. Animations

```
# Ensure an AnimationPlayer node exists in the scene
create_animation       → new animation with length and loop mode
add_animation_track    → add property/transform/method tracks
set_animation_keyframe → insert keyframes at specific times
get_animation_info     → inspect existing animations
```

**Example — bouncing sprite:**
1. `create_animation` name `bounce`, length `1.0`, loop_mode `1` (linear loop)
2. `add_animation_track` track_path `Sprite2D:position`, track_type `value`
3. `set_animation_keyframe` time `0.0`, value `Vector2(0, 0)`
4. `set_animation_keyframe` time `0.5`, value `Vector2(0, -50)`
5. `set_animation_keyframe` time `1.0`, value `Vector2(0, 0)`

### 7. UI / HUD

```
add_node          → Control, Label, Button, TextureRect, etc.
set_anchor_preset → position Controls (full_rect, center, bottom_wide, etc.)
set_theme_color   → change font_color, etc.
set_theme_font_size → adjust text size
set_theme_stylebox  → backgrounds, borders, rounded corners
connect_signal    → wire up button pressed, value_changed, etc.
add_virtual_joystick → on-screen touch joystick that presses input actions (Godot 4.7+; enable input_devices/pointing/emulate_touch_from_mouse to test with a mouse)
set_theme_sound   → set or remove a theme sound override on a Control: pressed_sound, hover_sound, focus_sound, … (Godot 4.8+)
```

### 8. TileMap

```
tilemap_get_info      → check tile set sources and atlas layout
tilemap_set_cell      → place individual tiles
tilemap_fill_rect     → fill rectangular regions
tilemap_get_used_cells → see what's already placed
tilemap_clear         → clear all cells
```

### 9. Audio

```
add_audio_bus        → create audio buses (SFX, Music, UI)
set_audio_bus        → adjust volume, solo, mute
add_audio_bus_effect → add reverb, delay, compressor, etc.
add_audio_player     → add AudioStreamPlayer(2D/3D) nodes
```

### 10. Project Configuration

```
set_project_setting  → change viewport size, physics settings, etc.
set_input_action     → define input mappings (move_left → KEY_A, etc.)
add_autoload         → register autoload singletons
set_physics_layers   → name collision layers (player, enemy, world, etc.)
```

## Important Rules & Pitfalls

### Prefer Inspector Properties Over Code
When changing visual properties (colors, sizes, theme overrides, transforms, etc.), use `update_property` to set them directly on the node. This keeps values visible in the Godot inspector and easy to tweak by hand. Only write GDScript when the property isn't available in the inspector or needs to be dynamic at runtime.

### Property Values
Properties are auto-parsed from strings. Use these formats:
- Vector2: `"Vector2(100, 200)"`
- Vector3: `"Vector3(1, 2, 3)"`
- Color: `"Color(1, 0, 0, 1)"` or `"#ff0000"`
- Bool: `"true"` / `"false"`
- Numbers: `"42"`, `"3.14"`
- Enums: Use integer values (e.g., `0` for the first enum value)

### Never Edit project.godot Directly
Godot editor constantly overwrites `project.godot`. Always use `set_project_setting` to change project settings.

### GDScript Type Annotations
When writing GDScript with `for` loops over untyped arrays, use explicit type annotations:
```gdscript
# BAD — will cause errors
for item in some_untyped_array:
    var x := item.value  # type inference fails

# GOOD
for i in range(some_untyped_array.size()):
    var item: Dictionary = some_untyped_array[i]
    var x: int = item.value
```

### Script Changes Need Reload
After creating or significantly modifying scripts, use `reload_project` to ensure Godot picks up the changes. This is especially important after `create_script`.

### simulate_key Tips
- Use **short durations** (0.3–0.5 seconds) for precise movement
- Long durations (1+ seconds) cause overshooting
- For gameplay testing, prefer `simulate_action` over `simulate_key` when InputMap actions are defined
- To type into a field, click into it (`simulate_mouse_click`), then `simulate_key` with `text: "Hello"`: any language, a line break is Enter. The answer (`focus`) says which control had the focus, and its text before and after: compare them

### Holding an input
- `simulate_key` with `duration` holds a key for that many seconds
- In `run_test_scenario`, an input step without `pressed` is a tap; `pressed: true` holds until `pressed: false` or the end of the scenario
- `simulate_sequence` returns at once; `wait_until_done: true` waits until the game has played it. Its frames are drawn frames, not time

### simulate_mouse_click
- Default `auto_release: true` sends both press and release — required for UI buttons
- UI buttons fire on release, so both events are needed

### execute_game_script Limitations
- No nested functions (`func` inside `func`) — causes compile error
- Use `.get("property")` instead of `.property` for dynamic access
- Runtime errors will pause the debugger (auto-continued, but avoid if possible)

### Collision & Pickup Areas
- For collectible items, use Area3D/Area2D with radius ≥ 1.5
- Smaller radii are nearly impossible to trigger with simulated input

### Save Frequently
Call `save_scene` after making significant changes. Unsaved changes can be lost if the editor reloads.

Before editing files that are open in the editor, or when finishing a task, call `get_unsaved_state` to see what is unsaved, then `save_all` to save every open scene and modified script buffer. On Godot 4.5/4.6 `unsaved_scenes` is read from the scene tabs' "(*)" marker (`unsaved_scenes_source: "scene_tabs"`) and is `null` only when the tabs cannot be matched; `unsaved_scripts` is `null` (unknown, not "all saved") and only scenes are saved; scenes that were never saved need `save_scene` with a path.

## Analysis & Debugging Tools

When something goes wrong, use these tools to investigate:

```
get_editor_errors          → check for script errors and runtime exceptions
get_output_log             → read print() output and warnings
analyze_scene_complexity   → find performance bottlenecks
analyze_signal_flow        → visualize signal connections
detect_circular_dependencies → find circular script/scene references
find_unused_resources      → candidates for a clean-up: check each with find_script_references, and ask, before you delete it
find_broken_references     → files that were moved or deleted: where they are used, and candidates
repair_references          → show the repair as a diff; apply: true writes it, with a backup
checkpoint_create          → name a starting point before larger work (one is also made by itself)
checkpoint_diff            → what changed since then, and who changed it
checkpoint_restore         → undo what tools changed; leaves the user's own changes alone
get_performance_monitors   → FPS, memory, draw calls, physics stats
show_editor_dock           → bring an editor dock or main screen to the front (2D, 3D, Script, Output, …); call without a name to list them (docks other than main screens need Godot 4.6+)
```

## Testing & QA

```
run_test_scenario   → define and run automated test sequences
assert_node_state   → verify node properties match expected values
assert_screen_text  → verify text is displayed on screen
compare_screenshots → visual regression testing (use file paths, not base64)
run_stress_test     → spawn many nodes to test performance
run_smoke_test      → play the whole game once by itself: errors with file and line, dead buttons, endless falls, freezes, a picture of the screens (starts the game itself)
repro_record        → record a bug: every input by frame (starts the game itself)
repro_finish        → end the recording, replay it once, return the first failure (pass checks)
repro_replay        → play the same input after the fix: passes / still_fails / inconclusive, before/after pictures
set_game_speed      → set Engine.time_scale while playing: 0.25 = slow motion for capture_frames, 4 = fast-forward long waits
```

## Advanced Patterns

### Cross-Scene Operations
```
cross_scene_set_property → modify nodes in scenes that aren't currently open
find_node_references     → find all files referencing a pattern
batch_set_property       → set a property on all nodes of a type
```

### Shader Workflow
```
create_shader        → write GLSL-like shader code
assign_shader_material → apply to a node
set_shader_param     → adjust uniforms at runtime
get_shader_params    → inspect current values
```

### Navigation (3D)
```
setup_navigation_region → define walkable area
bake_navigation_mesh   → generate navmesh
setup_navigation_agent → add pathfinding to characters
```

### AnimationTree & State Machines
```
create_animation_tree           → set up AnimationTree with state machine or blend tree
add_state_machine_state         → add states (idle, walk, run, jump)
add_state_machine_transition    → define transitions between states
set_tree_parameter              → control blend parameters
setup_ik_modifier               → add an IK modifier (TwoBoneIK3D, CCDIK3D, FABRIK3D, …) to a Skeleton3D (Godot 4.6+)
```

### Code-to-Inspector Migration

Move hardcoded visual properties from GDScript to the inspector for easier tweaking:

```
read_script          → find hardcoded property assignments
get_node_properties  → check current inspector values
update_property      → set values as node properties
edit_script          → remove hardcoded lines from script
save_scene           → persist inspector changes
validate_script      → verify script still compiles
```

Example — a script sets `modulate = Color(1, 0, 0, 1)` in `_ready()`:
1. `read_script` to find the line
2. `update_property` with `node_path`, `property: "modulate"`, `value: "Color(1, 0, 0, 1)"`
3. `edit_script` to remove the `modulate = ...` line from `_ready()`
4. `save_scene` + `validate_script`

This applies to: colors, positions, sizes, theme overrides, material properties, visibility, margins, anchors, and any property that doesn't need to change at runtime.

## Recommended Workflow Order

When building a new game from scratch:

1. **Project setup** — `get_project_info`, `set_project_setting` (viewport, physics)
2. **Input mapping** — `set_input_action` for all player controls
3. **Main scene** — `create_scene`, set as main scene
4. **Player** — create player scene with sprite, collision, script
5. **Level/World** — build environment (TileMap, 3D meshes, etc.)
6. **Game logic** — scripts for enemies, items, UI
7. **Audio** — set up buses, add audio players
8. **Playtest** — `play_scene`, test with simulated input, fix bugs
9. **Polish** — animations, particles, shaders, themes
10. **Export** — `list_export_presets`, `export_project`
