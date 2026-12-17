import { PRICE, WEBSITE } from "./edition.js";

/** Sent to the client when it connects. */
export const INSTRUCTIONS = `# Godot MCP Pro (Free Edition)

These tools work in the Godot editor that the user has open: build scenes, write GDScript or C#, run the game, play it with simulated input, look at it and fix what is wrong.

## Two kinds of tools
- **Editor tools** work on the scene that is open in the editor.
- **Tools for the running game** need play_scene first: get_game_scene_tree, get_game_node_properties, find_ui_elements, execute_game_script, get_game_screenshot and simulate_*.

## Order of work
- Scene: create_scene or open_scene, add_node, update_property, save_scene.
- Script: get_class_reference when you are not sure of an engine API (it answers for the Godot version that is running), create_script or edit_script, validate_script, attach_script.
- C# (Godot .NET): build_csharp after each change; a class exists for Godot only after a build without errors, so build before attach_script.
- Test: play_scene, simulate_* input, then get_game_screenshot (right after the start it can still be blank: take another), get_game_node_properties and get_editor_errors. Fix, stop_scene, and run it again. Do not say that something works before you have seen it run.

## Good to know
- Change project settings with set_project_setting. Godot overwrites project.godot when it is edited from outside.
- Values can be given as text: "Vector2(100, 200)", "Color(1, 0, 0)". Files are given as "res://..." paths.
- simulate_key with a short duration (0.3 to 0.5 s) moves a character in small steps. Without duration, release the key yourself.
- A button: find_ui_elements gives its position, simulate_mouse_click clicks there.
- The names of the animations in a saved scene: search_in_files with query 'SubResource("Animation_' and file_type "tscn".
- To clear a tile, use tilemap_set_cell with source_id -1.
- execute_game_script returns what the code gives to _mcp_print(value).
- Write scripts, scenes and resources with the tools here rather than with your own file tools: the user can then undo them as your changes. Your own file tools make no checkpoint: what they change can only be undone when there was one before, and is listed as changed outside Godot. If you have to use them for changes that matter, ask the user to press "New checkpoint" in the History tab first. Call reload_project afterwards.
- At a script error Godot's debugger stops the game: it no longer moves and tools for the running game time out. Read get_editor_errors, fix the script, stop_scene and play again.
- edit_script refuses a script that is open in Godot's script editor, for example after an error in the running game. If the user has no unsaved changes in it, pass force: true.
- Before the first change the plugin copies the files of the project (a checkpoint), unless the user has switched that off. Very large files are left out. In a large project that can take a minute, and tools that change something say so until then: wait a little and call again.
- To take back what was changed, also scripts and settings: there is no tool for it here, so tell the user how and do not look through .godot_mcp/. In the MCP Pro panel at the bottom of the editor, the tab History (only its name is translated, 履歴 in Japanese; the buttons below are in English) lists what changed since the checkpoint on the left. What these tools changed is already selected. The button "Undo … selected" shows what will happen and asks. "Also outside Godot" adds what you wrote with your own file tools after the checkpoint, and what others wrote. It is no backup.
- With several projects open in Godot, GODOT_MCP_PROJECT in the client config says which one is meant.
- When a call says that Godot is not connected, use check_connection: it finds the reason and says how to fix it.
- The plugin also serves the full version, so an answer may name a tool that is not in your list. Use one that is, or ask the user to do the step in the editor (for example: save all with Ctrl+Shift+S).

## The full version
There is a paid version (${PRICE}, ${WEBSITE}) with more tools. get_edition_info lists the differences. Bring it up only when the user asks about it, or when they ask for something that cannot be done with the tools here. If it can be done here with a few more steps, do it here.
`;
