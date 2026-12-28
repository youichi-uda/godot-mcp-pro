# Changelog

All notable changes to Godot MCP Pro will be documented in this file.

---

## v1.32.0 — December 2026

**Minor** — Working together with Git, a text editor and the AI's own file tools: what they write into your project is now taken over by itself, and it no longer gets lost with the next save. Text can be typed into the running game, and the AI gets clearer answers when it runs code there. No new tools (209), no new settings. **Update the addon and the server together, and start Godot again after the update.**

**Version 1.31.0 was not released on its own.** All of it is in 1.32.0. If you come from 1.30.3 or earlier, this section and the one for 1.31.0 below are both new to you. This list covers both:

> **What behaves differently from 1.30.3**
> - **An open scene that another program changed is loaded again by itself**, before a tool changes it, saves it or starts the game. The answer says so (`scenes_taken_over`). Only when the scene also has unsaved changes in the editor, one of the two has to be chosen: the answer names both ways. Before, the tools worked in the older scene, and only the save refused.
> - `open_scene` with a scene that is open already takes the newer file, too, and has `discard_unsaved: true` for the case that it has unsaved changes.
> - `edit_script` with the whole `content` refuses when somebody else changed the script after the AI read it, and shows the lines that would be lost.
> - `run_test_scenario` refuses a step with a misnamed key (such as `op` for `operator`) and tells the right name. Before, it ran another test without a word.
> - `setup_environment` refuses to replace a panorama, physical or shader sky, unless `replace_sky: true`.
> - `create_particles` below a Node3D makes 3D particles. It always made 2D ones. In a HUD of a 3D scene, particles, rays and navigation agents are 2D.
> - `set_blend_tree_node` on a node of the same name and type changes only what you give. Before, it was replaced by a new one.
> - `move_to` no longer turns the whole level when the camera is directly in it. The first call then does not arrive, and the answer names the `camera_path` to give.
> - `reload_plugin` does nothing when the same project setting was changed in the editor and in project.godot. It names the setting.
> - **A key that is sent to the game now carries its character**, as on a real keyboard. `simulate_key` with `KEY_A` therefore writes an "a" when a text field has the focus, and code that reads `event.unicode` gets it. Before, such a key did nothing in a field. Actions, `Input.is_key_pressed()` and everything else about the event are as before.
> - `simulate_key` takes either `keycode` or the new `text`. With both, nothing is sent and the answer says so.
> - `execute_game_script`: when the game's own scripts keep failing while the code waits, or when the game stands at a breakpoint that you set, the call ends at once and says where the game stands. Before, it waited until its time was up.
> - An input step of `run_test_scenario` whose `shift`, `ctrl`, `alt` or `meta` is not `true` or `false` is refused. `meta` with anything but a key is refused, too.
> - The instruction files for AI clients (`AGENTS.md`, `instructions/`) begin with what matters most, because some clients read only the first part of a long text. The rules are the same. Copy the file into your project again to get the new order.

### Changed: execute_game_script
- **`var x := node.value` works when the type of the value is not known.** GDScript refuses such a line. Nothing has run by then, so the code is run with `var x = node.value` instead, and the answer names the variables (`changed`).
- **An error names the line of the code that was sent, and the values of the variables there**, those of that line first. Before, the line was counted in a file that nobody sees.
- When a script of the game itself fails while the code waits, the error is part of the answer and the game goes on. After three such errors, the call ends with the reason.
- When the call ends early in one of these ways, the answer says whether the code has begun, so that the AI does not run it twice.

### Added
- `simulate_key`, `simulate_sequence` and the input steps of `run_test_scenario` take `meta`: Cmd on a Mac, the Windows key on Windows. With an older addon, `simulate_key` and `simulate_sequence` say that the key was sent without it.

### Fixed
- **A recorded Cmd+S was a plain S in the replay.** `start_recording` now keeps Cmd, and `replay_recording` sends it. Recordings from earlier versions play as before.
- A call to the running game that ran out of time no longer says that a script error stopped the game when none did. What the game has reported is still in the answer, and is not called the reason.
- **A picture or sound whose import failed is imported again after you replace the file**, by `wait_for_import` and `reload_project`. Godot itself does not try such a file again. A file that is still the same is not tried again.
- A resource that waits for a picture is read again when only the imported content came back, for example after the `.godot` folder was restored.
- **On Windows, the output of a run that was stopped at its time limit was often missing**, although `run_headless_scene` and `run_headless_script` said that it was included. The file with the output was still in use for a moment, mostly when the disk was busy. It is now waited for, up to 0.8 seconds, also for `run_gut_tests`, `build_csharp` and the other tools that start Godot. If a run had printed nothing, or its output cannot be read, the answer says so.
- `run_headless_scene`, `run_headless_script` and `run_gut_tests`: a run that was cut off after very many lines says that writing them can have taken the time.
- `get_game_screenshot` with two editors on the same project: one no longer replaces the request that the other has just made.

### Known limits
- When the computer is very busy, code with a long calculation can still run out of time instead of naming its error.
- With an editor that answers very slowly, a request for a game screenshot counts as left over after 11 seconds.
- A picture that is damaged and restored within the same second is not noticed at once.
- Those listed under 1.31.0 below.

---

## v1.31.0 — not released on its own, part of 1.32.0

What was made for 1.31.0. You get it with 1.32.0. What behaves differently is in the list at the top of 1.32.0.

### Fixed: work that was lost
- **A scene that another program changed, and that cannot be loaded because its script has a mistake, is no longer changed in its older form.** The tool says what to correct. Before, it added its change to the old scene, and then either that change or the one in the file had to go.
- **Values of a new `@export` stay in the scene or `.tres` file.** When a field was added to a script, to its base class or to a shader outside the editor, and the file already had a value for it, opening and saving the file dropped the value. The script is now read again first. When it does not compile, the tool stops and names it, but only if a value would be lost.
- **A material keeps the values of a new shader uniform.** When another program or `edit_shader` wrote a shader that does not compile yet, and the Godot window got the focus before it was corrected, Godot read the material without the value of the new uniform. The next save answered "ok" and wrote the default of the shader over the value in the file. The value in the file is now taken over, or, when the material was changed in the editor too, the save stops and names both values. 1.30.3 and earlier have this.
- `open_scene` also refuses a scene with values for a shader that does not compile when Godot has read that shader by itself. A scene that is open already is still shown.
- A script that is read again while it is in use gives its new fields their defaults. Godot leaves them at 0, "" or null, and the next save wrote that.
- **Loading a scene again no longer crashes Godot** when an empty scene tab stands before the last one.
- Code for `execute_editor_script` that has `save_scene`, `save_all_scenes` or another method in it that saves scenes or starts a game: when another program changed an open scene, the editor takes the new file over first. When it cannot (unsaved changes, a script that does not compile), the code is not run, and the message says what to do. That also holds for a scene in another tab, and for code that only has such a name in it.
- A `.tres` file that was read before its picture was imported no longer loses the picture with the next save.
- `take_outside_changes: true` also takes a `.tres` file from which another program removed metadata. Before, the editor kept its version, and Godot 4.4 could write that over the file. When nobody had changed the file in the editor, `save_scene` no longer reports a conflict there.
- `duplicate_node`: the copy of an instanced scene follows later changes of that scene, and its groups are copied. Before, its values and shapes were saved as fixed values in the copy, and some of your changes could be lost.
- After `git checkout`, changing a project setting no longer takes the plugin's own autoloads out of project.godot, and the loading order of the autoloads stays as it is in the file.
- `repair_references`, `lint_gdscript` and `edit_shader` leave files alone that are not UTF-8, instead of damaging their letters. A byte order mark is kept.
- `repair_references` no longer writes over a shader that has unsaved changes in the shader editor.
- `apply_particle_preset` keeps its colors when `set_particle_material` is sent at the same time. On Godot 4.4, changing a particle material no longer saves a copy of its pictures inside the scene.
- **Setup, update and undo leave a complete plugin folder when a file of it is in use.** The old folder is now put aside in one step before the new one takes its place. Before, an update while another program had a file open could leave a part of the old plugin. The message says what to close.
- **A tool that asks the running game no longer fails with "Could not read game response file"** when a virus scanner has the answer open for a moment (Windows). The game had done its work by then, so a second call did it twice. When the answer cannot be read at all, the error now says that the work may be done already.
- A plugin folder with links in it: `undo` also puts back links to a folder of the plugin itself and to other links, relative links stay as they are written (macOS, Linux) and no longer stop an update, and an update writes nothing through a link.
- Two editors with the same project (or the same `user://` folder), or two calls at the same time: each one gets its own answers and game screenshots. Before, one could take away what the other had not read yet, and that one said that the game made no picture. A game that ends and starts again while a tool waits for it: that call fails and says so. Before, it could get the picture of the new game, or its answer.
- **A script in a folder with a `.gdignore` that a tool creates or edits is no longer registered with its `class_name`.** Before, that class was known in the project, although Godot leaves such a folder out, until all files were read again. 1.30.3 and earlier have this.
- A tool that saved a resource, a scene, a theme, a bus layout or a shader in the moment in which Godot ended its look at the files made Godot register the changed scripts twice (`Task 'update_scripts_classes' already exists` in the output). A new shader was then missing in the FileSystem dock until the next look. These tools now wait until that look has ended, 8 seconds at most. 1.30.3 and earlier have this. It takes two or more scripts that changed outside of the editor just before.
- On Windows, a file that a tool replaces stays as it was when another program has the new one open for too long. Before, it could be gone.
- When the connection is lost while the editor is busy, a call that had not begun is not carried out later, so trying again does not do it twice. The error says what may have happened and what to check.

### Fixed: undo
- Undo and redo of theme overrides, `setup_control` and blend tree nodes also work after the plugin was reloaded.
- Undo of `move_node` into a container brings back rotation, scale and visibility. Undo of `delete_node` in a TabContainer brings back the tab that was in front.
- Undo of `remove_state_machine_state` and of a replaced blend tree node brings the parameter values back, too, in the open scene.
- On Godot 4.4, adding or removing an AnimationTree state no longer resets the values of other states whose names begin the same.
- `edit_resource` and `set_audio_bus` say that Ctrl+Z does not undo them, and how to go back.

### Fixed: "done" that was not true
- `set_node_groups` no longer says that it removed a group that comes from an inherited scene: it refuses and names that scene.
- `delete_node` lists the fields, node paths, animation tracks and signal connections of other nodes that led to the deleted one.
- `setup_environment`, `setup_physics_body` and `set_material_3d` say so when what you set has no effect: ambient light with another source, `contact_monitor` with `max_contacts_reported` 0, a transparent color without `transparency`, a material that a `material_override` covers.
- `run_headless_scene` and `run_headless_script` tell about script errors in the output, a run that was cut off, and editor changes that were not saved and so were not in the run.
- A run of `run_headless_scene`, `run_headless_script` or `run_gut_tests` ends when the editor is closed or `reload_plugin` is called. Before, nothing watched its time limit then, and Godot could go on in the background without end.
- `run_gut_tests` with `junit: false` no longer passes when no test was run.
- `get_test_report` counts checks that could not be carried out, and two AIs in one editor no longer get each other's results.
- `run_stress_test` names the files in `user://` that were changed while it pressed buttons in your game.
- `replay_recording` and `run_test_scenario` can take up to 10 minutes instead of timing out after 45 or 60 seconds.
- `set_game_node_property` says so when the game puts the old value back at once.
- `validate_script` no longer says that a C# file is valid when the build stopped before it was compiled.
- `export_project` and `export_patch_pck` name scenes with unsaved changes, on Godot 4.4 to 4.6, too.
- `add_state_machine_transition` refuses a transition from a state to itself, which Godot does not make.
- `add_mesh_instance`, `setup_collision` and the other 3D tools: a second node of the same name is called `Crate2`, not `@MeshInstance3D@21226`.
- `get_project_settings`, `get_project_info` and `get_input_actions` show what is in project.godot after another program changed it.
- `get_signals` works for a node with a signal that is connected to something other than a node, such as a resource, and names what it is. On Godot 4.4 it stopped with an internal error.
- `read_script` and `lint_gdscript` say when the script editor shows another text than the file.
- `set_input_action` lists a joypad button or axis in `removed_events` when only its device changed.

### Changed: fewer refusals, and answers that say what to do
- When another scene is in front, the refusal says what the AI did last and what to call next, not "you work in X". It no longer names a scene that the AI never worked in, or a file that does not exist.
- When a changed file stops a save or a game, the answer names the scene and a way out that every mode has (`open_scene`), and says that the unsaved changes can be yours.
- `open_scene` that is sent together with an earlier change or save waits for it. Before, the next change could go into the wrong scene.
- `play_scene` with mode `current` says which scene it plays.
- `save_all` loads scenes again that only another program changed, instead of stopping. It is no longer stopped by a broken shader in a scene without changes (Godot 4.5+).
- `save_scene`: `discard_outside_changes` and `take_outside_changes` together keep the editor's scene and take the resource files. A conflict names the properties with both values.
- `files_not_compared` says why, for each file, and what to correct.
- `edit_shader` no longer needs `force: true` just because the shader is open in the shader editor. Text that you typed and did not save is still protected.
- `delete_scene` closes the tab of a saved scene that is in front (Godot 4.5+).
- `open_scene` says when a picture is only not imported yet, instead of calling it missing.
- `checkpoint_restore` and `checkpoint_diff` without an id name the earlier checkpoint when a new one began by itself.
- More or fewer empty lines at the end of a scene file no longer count as a change.
- Before Godot 4.7, an empty scene tab no longer hides which scenes have unsaved changes.

### Typing into a field of the running game
- **`simulate_key` has `text`**: `text: "José 日本 !1"` types it into the field that has the focus, in any language, up to 500 characters. A line break is Enter. `simulate_sequence` has the same as an event, `{type: "text", text: "..."}`, so one call can click into a field, fill it in and go on to the next one.
- **The answer says where the text went** (`focus`): each control that had the focus while the keys were sent, with its text before and after, and at Enter for a field that empties itself. When no control had the focus, or the text of the field is the same as before, it says so instead of only "sent". For a password field, the answer has only the length of the text.
- A recording and a bug recording keep the characters and play them again.

### Panel
- **"Check for updates"** in the MCP Pro panel asks GitHub for the number of the newest version, only when you press it. It sends nothing about you, your project or your version, and it does not download or change anything.

### New options
- `add_autoload` has `replace`: a new file in the place of an autoload, with the loading order kept.
- `add_animation_track` and `set_animation_keyframe` work on animations in an AnimationLibrary file (`.tres`).
- `get_game_screenshot` says how to turn a place in the picture into a click when the game is stretched to its window.
- `godot-cli`: `scene reload`, `scene save --drop_shader_values` and `scene create --force`. Yes/no options now work.

### Known limits
- `repro_finish` can say `confirmed: true` when the replay fails only after it has gone another way than the recorded game (a game that reads the clock or calls `randomize()`): look at `divergence` in the same answer.
- Undo of `set_animation_keyframe` does nothing after the plugin was reloaded.
- When `set_blend_tree_node` changes a blend tree with a file of its own, what another open scene has set for that node goes back to the default there. The answer says so.
- `edit_script` with the whole `content` does not notice when a line that another program deleted comes back in a changed form.
- `move_to` stops after about a second when the player cannot walk yet, for example in a cutscene, and says so. Call it again then.
- `run_headless_scene` and `run_headless_script` count script errors from the text of the output, so what the project prints in the form of an error is counted, too.
- Undo of `create_animation` and `remove_animation` in a library with a file of its own is a step of that file, not of the scene.
- Loading a scene again empties its undo history, as Scene > Reload Saved Scene in Godot does.
- Text can be typed only into the running game, not into a field of the editor. The draft of an input method (IME) is not shown: the finished characters arrive.
- A field that the game itself shows in clear letters before the text is typed counts as a normal field, even when it is for a password.
- `set_input_action` replaces all events of the action, and names those that went. `edit_resource` and `set_audio_bus` have no step for Ctrl+Z.
- An editor without a window (`--headless`) does not compile shaders, so the tools cannot find a broken one there.
- An `@tool` script that is in use is not read again while a scene that uses it is open in a tab that has not been in front yet. The answer names the script.
- Not covered: a save by hand (Ctrl+S, the play button), code in `execute_editor_script` that saves in another way than with the methods named above, and `.tres` files larger than 2 MB.
- Whether a scene was changed outside the editor is known from the moment the plugin runs.

### Verified
- See "What was tested" in the release notes.

---

## v1.30.3 — December 2026

**Security** — A newer Node.js. Both editions have it. Nothing else changed: the addon and the tools (209) are the same as in 1.30.2, apart from the version number.

- **The included Node.js is now 26.15.1 (before: 26.15.0).** It corrects a critical vulnerability of Node.js in `JSON.parse()`, CVE-2026-143945 ([notice of the Node.js project](https://nodejs.org/en/blog/vulnerability/december-2026-json-parse-vulnerability)). On macOS and Linux, `setup.sh` fetches 26.15.1 when it needs a Node.js.
- **The setup no longer uses an installed Node.js from 26.0.0 to 26.15.0.** It says so and takes 26.15.1 instead: the included copy on Windows; on macOS and Linux it asks before it fetches one. `doctor` reports such a version. Node.js 22 and 24 do not have this vulnerability and are used as before.
- **How to update:** close Godot and your AI client, extract the new zip over the old folder, and run the setup again (`setup.cmd`, or `sh setup.sh`). If you installed Node.js 26 yourself, update that one, too.
- The Claude Desktop bundle (`.mcpb`) contains no Node.js.

---

## v1.30.2 — December 2026

**Patch** — One fix in the addon: Godot could crash while a tool worked. Both editions have it. No tool was added, renamed or removed (209). Only the version number of the server changed. **Close Godot, update, and start it again.**

### Fixed: a crash of Godot
- **Godot no longer crashes when a tool saves, or writes a script, right after scripts were changed.** An example: some `edit_script` calls, a `create_script`, then `save_scene`. The same happened with `save_all`, and with `play_scene` when a scene had unsaved changes. The whole editor closed, and what was not saved was lost. Files that the tools had written, and scenes that were saved before, were still there. Godot draws its window while it takes in changed scripts, and a tool that saved in that moment made it do the same work twice ([godotengine/godot#115460](https://github.com/godotengine/godot/issues/115460)). 1.30.1, 1.30.0 and 1.28.0 have this, with Godot 4.4.1 and 4.8 (seen on Windows, macOS and Linux).
- Tools that write files, save or start a game now wait until Godot has finished that work. In most cases that takes less than a second. When it takes too long (a large import, for example), the answer says that nothing was done and that you can try again.

### Known limits
- As listed for 1.30.1 and 1.30.0 below.
- Only what the tools do is covered. A save by hand (Ctrl+S) in that moment is up to Godot.

---

## v1.30.1 — December 2026

**Patch** — A fix in the addon for work that could be lost, and one for the setup on Windows. Both editions have them. No tool was added, renamed or removed (209). **Update the addon and the server together, and start Godot again after the update:** until then, Godot keeps the marks that the older addon left.

### Fixed: work that was lost
- **After a tool has written or read again a shader or script, `save_scene` no longer writes that older text over a newer one from another program.** After a tool had written a shader (`edit_shader`, `create_shader`, `checkpoint_restore`) or had read it again (such as `set_shader_param`, after an included file was added), Godot took it for "not saved", although it was. When Git, a text editor or the AI's own file tools then changed the same `.gdshader` or `.gdshaderinc` file, the next save of a scene that uses it put the older text back, and the answer said nothing about it. The same happened to a `.gd` script with Godot 4.5 and later, after `reload_project` had read it again and another program changed it once more. This was so in 1.30.0 and in earlier versions.
- **The same for a shader that you opened in Godot's shader editor and closed there again.** Godot goes on taking it for "not saved", also without any tool, and wrote its older text over a change from another program at the next save of a scene. Now `save_scene`, `save_all` and the start of a game give it the text of the file first. What you typed there before you closed the tab is treated as before (see "Known limits").
- Text that you typed into the script editor or the shader editor and did not save is still marked as unsaved, and is still not replaced without `force`.

### Fixed: setup on Windows
- **The setup no longer stops without a word, or leaves the older version in the project, when a folder name has letters such as "é" or "ゲーム".** This happened with an update and with `undo`, when Node.js 22.17 to 22.22, 24.0 to 24.14 or 25.2 is installed on the computer and such a letter is in the name of the project folder or of the Windows user. With 24.0 to 24.13 and 25.2, and with some names such as "ゲーム", a first setup stopped, too. Those versions of Node.js have faults in copying and removing folders there; the setup does without these functions now. If an update did not arrive for you, run the setup of this version again.
- **On Windows, a plugin folder that has a link (junction) to another folder in it can be updated.** The setup stopped with "EISDIR" and changed nothing. `undo` puts the link back; what it points to is never touched.

### Known limits
- As listed for 1.30.0 below. In particular: a script that is open in the script editor with unsaved text, and that another program changes, is still overwritten when Godot saves the scripts.
- A shader that was opened in the shader editor and closed again: only saves through the tools are covered. When you save the scene by hand (Ctrl+S), Godot still writes its older text. And when you typed into it and closed the tab without saving, Godot keeps that text, also after "Discard". It writes it over the file with the next scene, also over a change from another program. In an included file (`.gdshaderinc`), such text is replaced by the text of the file when a shader that uses it does not compile. All of this was so in 1.30.0, too.

---

## v1.30.0 — December 2026

**Minor** — All 209 tools were checked for one thing: does the answer "done" match what is really in the scene, in the file and in the running game? The worst cases where work was lost, and many where the answer was wrong, are corrected here; what is still open is under "Known limits". Changes that something else made to your `.tres` files are kept, and pictures of games with HDR 2D are as bright as the screen. No tool was added, renamed or removed (209). **Update the addon and the server together.**

> **What behaves differently**
> - A `.tres` file that was changed in the editor *and* outside, before it was saved, stops `save_scene`, `save_all` and the start of a game. The answer names the file and the two ways on (`take_outside_changes`, `discard_outside_changes`). Before 1.30, the change from outside was overwritten without a word.
> - `play_scene`, `repro_record` and `run_test_scenario` with a scene do not start while a scene that is open was changed outside the editor and Godot would write over it. The answer says what to do. Before 1.30, starting the game wrote the old scene over the change. On Godot 4.4 this counts for all open scenes, because 4.4 writes them all.
> - `set_auto_dismiss` only answers windows that lose nothing. Others stay open and are named. It turns itself off after 10 minutes, or when no AI is connected any more.
> - `setup_camera_3d` with `current: true` takes `current` away from the other cameras of the same viewport and names them.
> - `setup_environment` refuses a second WorldEnvironment that would have no effect, because another one of the same world stands before it in the scene tree.
> - **When another scene has come to the front, changes are refused until the AI says which scene it means.** The tools work in the scene that is in front. When a person clicked another scene tab, or another AI opened a scene, the change went into the wrong scene, or `save_scene` saved the wrong one, with the answer "done". Now nothing is changed, and the answer names both scenes: with `open_scene` the AI goes back, or stays in the new one. Tools that only read are not refused (code in `execute_editor_script` that touches the scene is), and neither is an AI that has opened the scene itself with `open_scene` or `create_scene`. After code in `execute_editor_script` that switches scenes, or after an `open_scene` that failed, call `open_scene` for the scene that you mean.
> - `find_broken_references` finds more: paths in the values of nodes and resources, in built-in scripts and in all project settings. They are marked `kind: "string"` and are not repaired without `fixes`.
> - `add_mesh_instance` with a glTF uses the size that the mesh has in the file. A `scale` that made up for that until now counts on top of it.

### Fixed: work that was lost
- **Every tool that changes or saves the open scene says which one it was** (`scene`), and does nothing when that is not the scene the AI works in. Each connected AI has a scene of its own. Tools that read the scene in front say in `scene_note` when it is another one.
  - Not covered: subagents that share one connection also share its scene. The command line tool connects anew with every call, so there only the `scene` in the answer tells. After a restart of the editor, the scene in front counts.
- **A change that was made to a resource file (`.tres`) outside the editor is no longer lost.** Godot writes every resource that it takes for changed together with any scene, from its memory and without saying so. For files with built-in parts (an Environment with a sky, a TileSet, a Theme with styles, a material with a gradient) it is enough that the editor has read them. So a file that Git, a text editor or the AI's own file tools had changed went back to its old content with the next `save_scene`, or when a game was started.
  - Now every tool that changes something starts from what is in the files. A file that only another program changed is taken over, also when the tool has nothing to do with it, and the answer says so in `files_taken_over`.
  - **New:** a `.tres` file that was changed in the editor *and* outside, before it was saved, stops `save_scene`, `save_all`, `play_scene`, `repro_record` and `run_test_scenario` with a scene. Nothing is written, the answer names the file. `save_scene` or `save_all` with `take_outside_changes: true` takes the file, with `discard_outside_changes: true` it keeps the editor's version. The same when the file cannot be read, for example because a merge is not finished.
  - **When it is not certain, nothing is taken over and nothing is refused.** That is so when a script or shader that the file uses has changed since the editor read it, or when the file has values that the editor does not know, for example of an `@export` that was just added. The editor then goes on with what it has, as in 1.28.0, and the answer names the file once in `files_not_compared`. The next save can then write over a value that only the file has: look at the file when its name appears there.
  - Not covered: a save by hand (Ctrl+S, the play button), code in `execute_editor_script` that saves, and files larger than 2 MB.
- `edit_resource` and `set_theme_sound` no longer take a file that Godot had only read again for one with unsaved changes. In Godot 4.4 and 4.5 they no longer throw away changes that a person made in the Inspector and did not save.
- `set_animation_keyframe`: a key in an animation with a file of its own (`.tres`) was visible in the editor, but `save_scene` did not write it.
- **Undo of a change to a node also brings back what Godot changed along with it.** Setting one property often changes others: `value` with the `max_value` of a ProgressBar, all anchors and margins with `anchors_preset`, the exported values with the script. They stayed changed after Ctrl+Z. The same for the place of a Control that `move_node` puts into a container. The answer now names them in `also_changed`.
- **A replay no longer plays with your real saves.** `repro_finish` and `repro_replay` spent the money, overwrote or deleted the save that the recording did, once more with each replay. They now use a copy of `user://` from the moment the recording began (kept in the recording, ignored by Git, up to 200 MB). A bug that depends on the save is found again, and one that only went away because the save had moved on is no longer called fixed: without the copy the verdict is `inconclusive`. What the game itself writes while it starts, for example the time, does not change the verdict. Where the game cannot be given a copy, nothing is played unless you pass `use_saves: true`.
- **A shader with a mistake no longer costs the values of its materials.** Godot drops all shader parameters of a scene when it is saved while the shader does not compile. `create_shader` and `edit_shader` now say `compiles` with the errors, and `save_scene`, `save_all` and `play_scene` stop and name the values (`drop_shader_values: true` saves all the same). A shader that is corrected in its file, by Git, a text editor or the AI's own file tools, counts at once. An edit of a shader that is open in the shader editor is shown there, so the next save does not undo it. The same for a shader that is open there without unsaved text and that another program changed.
- **Keys of an input action.** `set_input_action` replaces all events of the action, and now names in `removed_events` those that went. `set_project_setting` refuses `input/...` and names `set_input_action`; before, it replaced the keys without a word.
- **Unsaved changes stay marked as unsaved** when a scene that is used in the open one is saved. Godot forgot them, and `save_all` and `get_unsaved_state` said that there was nothing to save.
- `checkpoint_restore` also reloads the open scenes that use a restored one. Before, the next save wrote the state from before the restore.
- `repair_references` no longer takes a file that only has the same name when the UID or Git says that it is another one.
- `edit_script` with line numbers returns the `replaced_lines`, so that a second edit with old numbers is noticed.
- `assign_shader_material` with the shader that is there already keeps its values. `set_theme_stylebox` on a node that has such a style already changes only the values that are passed.
- `set_audio_bus` with `rename`: the players of the open scene follow, and the answer lists the other files that still have the old name.

### Fixed: "done" that was not true
- **Pictures are as bright as the screen when HDR 2D is on** (`rendering/viewport/hdr_2d`, with Forward+ or Mobile). `get_game_screenshot`, `capture_frames`, the pictures of a replay and of `run_smoke_test`, and also `get_editor_screenshot` were much too dark, so an AI could see a dark scene that nobody else saw. A transparent window stays transparent. Found, measured and first solved by **Myarcer** in pull request 53 of the public repository.
- **`find_unused_resources` listed files that are in use:** translated pictures, materials chosen in the import window, textures of `.gltf`, `.obj` and maps, files that an add-on's own formats name, pictures that Godot takes out of a 3D file such as `.glb`, and everything when `path` was empty or given without `res://`. `find_script_references` now looks into the same files.
- **`validate_script`, `lint_gdscript` and `edit_script` said that a script is correct** although another program had changed the script that it calls.
- **`assert_screen_text` and `run_test_scenario` passed for text that a player cannot see:** outside the window, transparent, cut off, or with the translation key instead of the words on the screen. `find_ui_elements` says `on_screen` and why not. Text below an opaque panel still counts as visible.
- **`execute_game_script` that takes too long is no longer called a crash.** The answer says that the code still runs, and that it should not be sent again.
- `create_particles` and `apply_particle_preset`: 3D particles had no mesh, so nothing was visible. They get a small quad with the colours of the particles. A preset also turns the emission on again, and undo turns it back. `get_particle_info` has `not_visible_because`.
- `bake_navigation_mesh` with an `outline` went straight through walls. Static colliders below the region are now cut out, with the radius of the agent around them. The outline itself stays as it is given, so that regions side by side are connected.
- `add_mesh_instance` keeps the place and size that a glTF gives the mesh, and says what does not come along.
- `setup_camera_3d` said `current: true` while the game showed another camera.
- `add_state_machine_transition` from `Start` now plays by itself. `set_anchor_preset` and `setup_control` no longer make a panel 0 pixels large.
- Typed dictionaries are no longer empty in the game. A number for a text property is `100`, not `100.0`. A child with the name of the root is found instead of the root.
- `watch_signals` no longer stops the game when a watched node is removed. `simulate_action` has `duration`, and without it says that the action is still held. Simulated and replayed mouse moves have `screen_relative`. With a real window Godot reads the mouse of the computer in `get_global_mouse_position()`, and the answer of `simulate_mouse_move` says so.
- Tools that change a material, an animation, a state machine or a navigation mesh name the other nodes that share it.

### Known limits
- Still open, as in 1.28.0: `set_input_action` replaces all events of that action, also the keys that Godot or you gave it. So pass all that should remain. `edit_script` with the whole `content` replaces what is in the file, also lines that were added since the AI read it: `replacements` keep them. `edit_resource` and `set_audio_bus` have no step for Ctrl+Z; the History tab brings the file back.
- A script that is open in the script editor with unsaved text, and that another program changes, is still overwritten when Godot saves the scripts. After `save_scene` under another name, reading the scene again can lose nodes that were not saved. Both as in 1.28.0.
- New in 1.30: after `save_scene` under another name, a change to the first file can stop `play_scene` although that scene is not open any more; `save_scene` once more ends it. When `create_scene` fails, the next change is refused once: call `open_scene` for the scene that you mean.
- `repair_references` no longer takes a file of the same name for the one that is gone when its UID is another one. That is also so for a file that was moved without its `.uid` or `.import` file, as long as no commit in Git says that it was moved. It is then under `undecided`: name it in `fixes`.
- An older addon with this server, or an older server with this addon, does not protect `.tres` files as described. When the server says that it does not know `take_outside_changes`, update it; `discard_outside_changes` is not the same, it overwrites the file. The addon is in every project of its own.
- Whether a scene was changed outside the editor is known from the moment the plugin runs. A change from before it was enabled is not noticed, because nothing says what the file was like. This was so before.
- As in 1.28.0: when a script gets a new `@export` in its file, and a scene or `.tres` file already has a value for it, `open_scene`, `reload_scene_from_path` and `edit_resource` can still read that file with the old script, and the next save drops the value. Call `reload_project` after the script was written, or change the script with `edit_script`: both keep the value.
- `validate_script` and `lint_gdscript` read changed scripts again that the checked one may call. A resource or node that `execute_editor_script` made with `new()` and that is in the open scene then has 0 or an empty value in a field that was just added, not its default. `validate_script` for the script itself did that before, too. Scripts with `@tool` that are in use, and those that they extend, are not read again.
- `find_broken_references` and `repair_references` with `path` "" or "/" look at no file and find nothing (`files_checked: 0`). Leave `path` out, or pass `res://`, for the whole project.
- `assert_screen_text` looks at the first 50,000 characters of a `RichTextLabel`. Before, it was the first 4,000.
- The values of a broken shader are kept for materials in the scene and for materials that are a `.tres` file of their own. A material inside of another resource file, for example in the file of a mesh, is not looked at. Neither is a material file in which only the built-in `next_pass` was changed. Godot can still drop these values, as before. Godot 4.4 and 4.5 do not tell which files have unsaved changes, so there the tools compare the material with its file: one that was changed and changed back is missed, and in rare cases a save is refused although nothing would be lost. Correcting the shader ends that.

### Verified
- See "What was tested" in the release notes.

---

## v1.28.0 — 2026-12-23

**Minor** — `run_smoke_test` plays your whole game once by itself and lists what breaks. The most used answers are shorter. One new tool (209), none renamed or removed. **Update the addon and the server together.**

### Added
- **`run_smoke_test`: the game is played through once, without a test script.** It presses the buttons a player could press, uses the project's input actions, opens every scene and loads every script. Then it reports:
  - script errors with file, line and the input before them; crashes; a game that does not react any more, with the button that caused it
  - signals that a scene connects to a function that does not exist (Godot says nothing about those), buttons that nothing is connected to, buttons under another control, bodies that fall without end, a pause that nothing ends, screens of one colour
  - scenes and scripts that do not load, for example because a file was renamed
  - one picture with the screens it saw, what is new since the last call, and what was **not** tested

  It takes about 30 seconds (`max_sec`). The game runs in a process and window of its own, muted, and gets an empty `user://`: save games are not read or changed (`use_saves: true` uses the real ones). Files that the game itself writes into `res://` are changed, as when you play it. **What it does not find:** wrong rules, numbers, words and sounds, a level that cannot be won, collisions that let things through, saves that get lost, and errors that need skill, a certain order of inputs or more than 90 seconds of play. "No errors seen" is not "the game works", and an error that does not show again is not proven to be gone. In Full, Code and Lite mode; `--3d` is at its limit of 100 tools and does not have it. Command line: `godot-cli smoke run`.

### Changed
- **Shorter answers.** JSON is sent without indentation. `get_filesystem_tree` names the folder of Godot MCP Pro without listing its files (pass the folder as `path` to see them). `get_editor_errors` leaves out errors of scripts that compile by now, and writes a repeated line once with its count. `execute_game_script` returns `return_value` only when the code returned something.
- **`edit_script` and `edit_shader` also take the names that other editing tools use:** `search` / `replace`, `find` / `replace` and `old_string` / `new_string`, alone or in the list, and `edits` for the list. Until now such a call was refused and had to be sent again.
- **`execute_editor_script` takes functions of its own and code indented with spaces**, as `execute_game_script` did. Both also run code that consists only of functions, one of them named `run`, `_run` or `main`. When nothing calls the functions, the answer says so: until now such a call failed, or did nothing and reported success.
- **The instructions for the AI begin with the four rules that matter most.** Some clients cut long instructions, and the part about testing was behind the cut.
- `validate_script` returns the reasons in `parse_errors` instead of sending the AI to the log. `execute_game_script` names the line when the code does not compile.

### Fixed
- **Another running game of the same project no longer answers in place of yours.** Games of one project share `user://`, where the requests for pictures, input and scripts are written. A second game (a forgotten window, another editor, a test run) took some of them: a key was pressed in the wrong game, or a picture came from it. Now only the game that the asking editor started answers. Found and first solved by **aallnneess** in pull request 46 of the public repository.
- **The server refuses connections that come from a page in the browser.** Only Godot connects to it. Nothing to set, and editors with an older addon connect as before.
- **`save_scene` and `save_all` no longer write over a change that was made to the `.tscn` outside the editor** (by Git, a text editor, or the AI's own file tools) since the editor loaded or saved it. They stop, save nothing and name the two ways on: `reload_scene_from_path` (in the Free Edition Scene > Reload Saved Scene in Godot) takes the file, `discard_outside_changes: true` keeps the editor's scene. Not covered: when a game is started, Godot saves the open scenes by itself, as before.
- **Tools that write a file again no longer drop references that Godot could not read.** A picture that was just copied into the project and is not imported yet, one that came with `git pull`, or a missing file has nothing in its place in the editor's memory, and saving took the reference out of the file without a word.
  - `edit_resource`, `cross_scene_set_property` and `set_theme_sound` (with `theme_path`) now leave such a file as it is, name what cannot be read and say what to do. A call that replaces the broken reference itself works.
  - `reload_scene_from_path` waits for the import of new files that the scene uses (up to 15 seconds). When one still cannot be read, it does not load the scene, because the next `save_scene` would have written the gap into the file.
- **`edit_script` with `regex: true` no longer empties a script** when the replacement has a `$` that is no reference, for example `$"$1"` or `$Player`. Only `$1`, `${1}` and the names of groups in the expression are references, `$$` is a dollar sign as before, and any other `$` stays as it is.
- **`attach_script` in place of another script keeps the exported values** that both scripts have (same name and type), as Godot does when a script is dropped on a node. Until now all of them were lost, node references included, and undo did not bring them back. The answer names in `values_dropped` what the new script has no variable for.
- **`duplicate_node` also copies nodes that this scene added below an instance.** They were visible in the editor and missing in the saved file.
- **A list for one kind of resource** (`Array[Texture2D]`) **is no longer emptied** when one of the given items is of another kind. The call is refused and names the item.
- **`set_material_3d` with the `save_path` of a file that exists is refused.** It replaced the whole material, shader materials included, for everything that uses it. To change a material, use `edit_resource`.
- **A theme does not go back to an older state** when a scene is saved after `create_theme` with `force`, or by `set_theme_sound` after another program changed the file.
- `get_editor_screenshot` and `get_game_screenshot` only write to files that end in `.png`. With the path of a script they replaced it with the picture.
- `repro_record` and `run_smoke_test`: when one of their own folders in `.godot_mcp/` is a link to another place, only the link is removed, not what it points to.
- `set_animation_keyframe`: the description of `easing` had ease-in and ease-out the wrong way round. Between 0 and 1 is ease-out, above 1 is ease-in. What a value does has not changed.
- After `add_autoload`, correct scripts that use the new autoload were reported as not compiling until the editor was opened again.
- On macOS, `run_headless_script` said `success` for a script that does not compile: Godot ends with exit code 0 there. With Godot 4.4 it did not say why, because of the colours in the output.
- On Linux, `create_shader`, `edit_shader` and `lint_gdscript` with `apply_fixes` overwrote files that are write-protected.
- `get_editor_screenshot` and `get_game_screenshot` make the folder of `save_path` when it is in `res://` or `user://`.

### Free Edition
- The changes and fixes above for the tools it has. `run_smoke_test` is in the full version only.

### Verified
- See "What was tested" in the release notes.

---

## v1.27.0 — 2026-12-21

**Minor** — Every project can have a port of its own: `allowed_ports` takes any port from 1 to 65535. No tool was added, renamed or removed (208). **Update the addon and the server together.**

> **Check this if you use `godot_mcp_pro/allowed_ports`** (Project Settings, or `GODOT_MCP_ALLOWED_PORTS`). With an empty setting nothing changes.
>
> - **If nothing in it is a port** (`auto`, `0`, `6505-6530`), the editor now connects to **no server**, as announced in 1.25.0. Until now it connected to all of them.
>   **To fix it:** empty the setting to use every server on 6505 to 6514 again, or write the ports one by one, for example `6505,6506`.
> - **If it has a port outside 6505-6514**, that port was ignored until now. The editor now connects to the ports in the setting only, this one included.
>   **To fix it:** remove that port if you do not want it, or write the same number into `GODOT_MCP_PORT` of the project's server.
>
> The editor is not connected after the update? Godot's output names the value it could not use, and `setup doctor` compares the setting with your client's configuration.

### Added
- **Any port can be used, so every project can have a port of its own.** `godot_mcp_pro/allowed_ports` (and `GODOT_MCP_ALLOWED_PORTS`) takes every port from 1 to 65535, not only 6505-6514. Write the same number into `GODOT_MCP_PORT` of the project's server. The editor then connects to that port only. This is for people with more AI sessions at a time than the five ports 6505-6509, see "A port for each project" in the README. **Update the addon:** an older one ignores such a port.
  - Ports outside the range are found as the others are: only when a server has announced them, less and less often when it does not answer, and given up after five tries.
  - The tab Clients of the MCP Pro panel shows the ports of the setting, the usual ones without it. The editor's log names them when one is outside 6505-6514.
  - `godot-cli` uses 6510-6514, where such an editor does not look: add a second port to the setting and call it with `--port`. The CLI and the MCP server say so when no editor comes.
  - `setup doctor` warns when the setting and `GODOT_MCP_PORT` in the client's configuration do not match, and no longer reports "all ports in use" for a project that does not use them.

### Changed
- **`allowed_ports` with nothing in it that is a port: the editor connects to no server** (see above), and Godot's output says what to write. Connecting to every server also meant those of other projects. One difference from what 1.25.0 announced: ports outside 6505-6514 were to count as such values, and they work now instead. So `7000` means port 7000.
- With ports from 6505 to 6514 in the setting, only the tab Clients is different: it shows these ports instead of 6505-6509.

### Free Edition
- The same change: it has the same addon. `check_connection` and `setup doctor` know the ports of the setting.

### Verified
- See "What was tested" in the release notes.

---

## v1.26.0 — 2026-12-19

**Minor** — Load an open scene again after its file was changed outside the editor (208 tools), the first checkpoint as soon as the editor has copied the project, and the MCP Pro panel in Japanese. **Update the addon and the server together.**

### Added
- **`reload_scene_from_path`** loads a scene that is open in the editor again from its file, after the `.tscn` was changed by hand, by `git checkout` or by your AI's own file tools. Until then the editor and `get_scene_tree` keep the old tree. Godot throws unsaved edits of that scene away without asking, so the tool refuses when there are some, unless `discard_unsaved: true`; those edits are in a checkpoint first, while automatic checkpoints are on. A scene that is not open is left alone. Contributed by **Vektor8298** (GitHub pull request #45), with the two points of the review by aallnneess: "not found" is told before "not a scene", and `discarded_unsaved` is only true when there really were unsaved edits. Before Godot 4.7 the title of the scene's tab tells it; when nothing can tell, the tool says so. A tab that is behind stays behind (Godot 4.4 and 4.5 brought it to the front).
  - In Full, Lite (now 93 tools) and Code mode. Not in 3D mode, which stays at 100.
- **The MCP Pro panel in Japanese** when Godot's editor is in Japanese. The tab History keeps its name: Godot's own History dock is called 履歴. The checkpoints that are made by themselves have a Japanese name in the panel; in the stored data and for the AI it stays "Before the AI's changes". Names that you or the AI chose are not translated, and messages that come from the plugin's tools stay English.

### Checkpoints
- **The first checkpoint is made as soon as the editor has copied the project after it started**, not only right before the first tool changes something. What an AI writes with its own file tools before it calls a tool can then be undone in the History tab. It costs the time of one checkpoint in the background (0.8 seconds with 10,000 files on our computer) and hardly any room: the copies were made at the start already.
  - One that no tool and no undo used is not kept: it goes when it ends (after 10 minutes without tools) or at the next start. An editor that is opened often without an AI keeps none.
  - The wait for the first copies in a large project is the same as before (30 to 50 seconds with 10,000 files).
  - `GODOT_MCP_CHECKPOINT_AT_START=0` in the editor's environment switches this off.

### Instructions for AI assistants
- After writing the file of an open scene with its own tools, the AI calls `reload_scene_from_path`. Copy the new instruction file into your project if you use one.

### Verified
- See "What was tested" in the release notes.

---

## v1.25.1 — 2026-12-18

**Patch** — A History tab that shows more and lets you select nothing, a screenshot tool that says why there is no picture, and no more crash when a script ends the editor of Godot 4.4 or 4.5. No tool was added, renamed or removed. **Update the addon and the server together.**

### The History tab
- **"Select none"** next to "Select AI tools' changes": unmark everything, then mark only what you want to undo.
- **The list shows about six changes instead of one or two** when the Godot window is high enough. In a low window it is as before.
- **The list follows the tools by itself.** When you have marked something or look at a file, it stays as it is, and the button says "Refresh (changed)". What comes in after you made a choice is not marked.
- **An undo is named after what it put back** ("Undo: player.gd and 4 more") instead of "Before undoing:" and the name of the other checkpoint, which were hard to tell apart. Taking an undo back is no longer called "undone".
- With Godot in another language the panel mixed both languages, and its History tab had the same name as Godot's own History dock. The panel is in English throughout.
- "Copies" has a tooltip: there are copies before anything has changed.

### Fixed
- **Godot 4.4 and 4.5 crashed when a script or `--quit-after` ended the editor** (`get_tree().quit()`, for example in `execute_editor_script`) with the plugin on. It has been so since 1.3.0. Closing the window, with or without unsaved work, was never affected, nor were Godot 4.6 and later or an editor without a window.
  - What was lost: text typed into the script editor and changes to the Editor Settings that were not saved yet; Godot writes both at the very end. `project.godot` was intact, the plugin's autoloads were out of it, and the next start was normal.
  - Unsaved scenes are still lost when a script ends the editor. Godot does not ask then, with or without the plugin: use `save_all` first.
  - The cause: the plugin took its autoloads out of `project.godot` while Godot's windows were already gone.
- **`get_game_screenshot` said only "timed out" when an error or a breakpoint had stopped the game.** It now answers at once with the error, the file, the line and the function. Other tools that need the game name the place, too, when it had been stopped.
- `get_game_screenshot` works when `Engine.time_scale` is very small.
- **The first screenshot right after `play_scene` could be empty**; the same for `capture_frames`. They wait until the game has drawn, at most 1.5 seconds.
- **`execute_editor_script` and `execute_game_script` put tabs into texts over several lines** (`"""…"""`), so files written that way were indented.
- **The first call right after the server started could fail with "not connected".** In the first 5 seconds it waits for the editor. `GODOT_MCP_CONNECT_WAIT_MS=0` switches that off.
- Godot's Audio panel shows the volume, mute, solo and bypass that `add_audio_bus` and `set_audio_bus` set. Before, the sliders kept the old values although the sound was right.
- `set_editor_camera` warns when the 3D view is hidden: Godot puts the camera back when you open it.

### Instructions for AI assistants
- The instruction files tell the AI to change project files with the tools, or to call `checkpoint_create` before it writes files itself: otherwise those changes cannot be undone. Copy the new file into your project if you use one.

### Verified
- Windows 11 with Godot 4.4.1, 4.5.1, 4.6.2, 4.7.2 .NET and 4.8, with the plugin and the server source from the zip: the answers of all tools against the real state, the checkpoint tests, two projects, record and replay, broken references, closed issues. 267 server tests. C# on Godot .NET 4.4.1, 4.7.2 and 4.8 (with the .NET 10 SDK).
- The zip itself on 4.4.1, 4.5.1, 4.6.2 and 4.8, with an editor that has a window: `setup.cmd` without Node.js in the PATH, in a new project and over 1.25.0. The checkpoints that 1.25.0 made can still be put back.
- The end of the editor on 4.4.1 and 4.5.1, by the window and by a script, with unsaved work, compared with an editor without the plugin. The panel on 4.8 in English and Japanese, dark and light, at 100% and 200%.
- **Not verified for this version:** macOS and Linux with Godot, Windows on Arm, and the `.mcpb` file in Claude Desktop.

---

## v1.25.0 — 2026-12-17

**Minor** — Undo for everything the AI changed: checkpoints of the project, with a History tab in the panel and four tools (207 tools). With several projects open, commands stay with the project you name. Renaming and moving a node keeps its animations, and the 76 wrong answers that 1.24 had left are corrected. **Update the addon and the server together.**

### Added: undo what the AI changed
- **Checkpoints.** Before a tool changes your project for the first time, the plugin makes a checkpoint by itself. From there on it knows what tools changed, what you changed in the editor, and what was changed outside Godot: scenes, scripts, resources, images and their import settings, project settings, autoloads and input actions, also files that were renamed or deleted, and scene edits that are not saved yet.
- **The History tab in the MCP Pro panel** lists these changes with their lines. Put back everything, or only the files you choose. What tools changed is selected; what you changed is not. Where you and a tool changed the same script or text file, you can take out the tool's lines only, if they do not touch yours. Before anything is put back the present state is copied, so you can take the undo back.
- **`checkpoint_create`, `checkpoint_list`, `checkpoint_diff`, `checkpoint_restore`** let the AI do the same for its own changes. `checkpoint_restore` shows the plan first and writes with `apply: true`. It does not touch what you or another program changed as well; that is your decision, in the panel. The CLI has a group `undo`.
- The tools are in Full and Code mode. With Lite, 3D and Minimal the checkpoints are made as well, and you put back in the panel.
- **The copies are in your project, in `.godot_mcp/`** (Git ignores them), at most 1 GB together. They hold your files as they are: leave that folder out when you give the project folder to somebody. Binary files above 20 MB each, or above 500 MB together, are not copied; they are named.
- **When no copy can be made** (the disk is full, the limit is reached), a tool stops before it changes anything. In the History tab you can let tools go on without copies, or switch automatic checkpoints off.
- **The first copies take a while** in a large project: 30 to 45 seconds for 10,000 files on our computer. Until then, tools that change something answer that they have to wait.

What it cannot do:
- Go back to before the first checkpoint, or cover what is outside the project folder (`user://`, installed programs, online services). It is no backup and does not replace Git.
- Tell whether you or your AI client's own file tools changed a file outside Godot. Such changes are listed, and only you can put them back, in the panel.
- Put back a part of a scene that both you and a tool edited: a scene goes back as a whole. Its Ctrl+Z history is cleared.
- Copy text that you typed into a script inside a scene file, or changes to a resource in the Inspector, before you save them. Such files are left alone until you do.
- Close a scene tab on Godot 4.4: if a scene that the AI made is open, close its tab first.

### Compatibility: `GODOT_MCP_PROJECT` is always obeyed
- **With two projects open in Godot, commands could change the wrong one**, and the tool reported success. The server took the editor that connected last and never asked which project it had. `GODOT_MCP_PROJECT` did not help when the other project had `godot_mcp_pro/allowed_ports`. `godot-cli` had the same fault.
  - The server now asks every editor for its project before anything else is sent. With `GODOT_MCP_PROJECT`, an editor with another project gets nothing, and the error names both folders.
  - Without it, the first editor that connects is used, and another project no longer pushes it out. The next answer says in one line that a second project is open. **The first one may still be the one you did not mean: with several projects open, set `GODOT_MCP_PROJECT`.**
  - When the editor in use goes away, the other project does not take its place for 20 seconds (a plugin reload or editor restart), and the first command after that fails and says which project is connected now.
- **What to do:** if `GODOT_MCP_PROJECT` in your configuration names a wrong or old folder and it worked only because of `allowed_ports`, the server no longer connects. The error says which folder it expects and which one is open: correct the line or remove it. Letter case (Windows, macOS), slashes, a trailing slash, `project.godot` at the end and links do not matter.
- **Update the addon and the server together.** With an older addon the server has to use the `get_project_info` tool for the question; when that one is switched off in the MCP Pro panel, it does not connect.
- `doctor` shows other projects that are open and a `GODOT_MCP_PROJECT` that names another folder. `wait_for_editor` returns the project.

### Compatibility: `--http` answers only under the name of this computer
- **A web page could use the tools** while the server ran with `--http`, by leading its own name to `127.0.0.1` (DNS rebinding). Requests whose `Host` or `Origin` is not `127.0.0.1`, `localhost` or `[::1]` are now refused, unless the server was started with `--http-host` for other computers.
- **What to do:** if you reach the server through a proxy or tunnel with another host name, let that send `Host: 127.0.0.1:8001`.

### Compatibility: more wrong calls are refused
As in 1.24: where a tool answered "success" or an empty list although the call could not mean anything, it now returns an error that names the correction.
- A folder, node, type or category that does not exist, a value outside its range, and a number with a fraction where a whole one is needed are errors.
- `connect_signal` and `disconnect_signal` refuse connections that belong to an instanced or inherited scene: the change would not be saved.
- `read_resource` refuses a scene and names the scene tools. `get_scene_file_content` and `read_script` refuse files that are no text.
- `simulate_mouse_click` refuses a place outside the game's screen. `simulate_mouse_move` and the events of `simulate_sequence` that name no place stay where the pointer is; before, they went to 0, 0.
- The answers of some tools have another form: `get_scene_dependencies` (`path` is always the file, the UID is in `uid`), `detect_circular_dependencies` (each ring as `[a, b, a]`), `analyze_signal_flow` (`signals_connected_to` stands at the node that receives), `find_nodes_by_type` with `recursive: false` (the root and its direct children).

### Corrected answers
All 76 cases that 1.24 had left are corrected. The ones you are most likely to notice:
- **`rename_node` and `move_node` keep what points to the node**: animation tracks, node paths, viewport textures, AnimationTree filters and replication settings in the open scene are corrected in the same undo step. What cannot be corrected is listed in `lost_paths` with the reason.
- `get_export_info` looks for the export templates in the right folder. On Windows it always said they were missing.
- `find_nodes_by_type` finds your own `class_name` types, `list_scripts` reads `class_name` and `extends` as Godot does, and `analyze_signal_flow` no longer shows signals the wrong way round.
- `find_broken_references` also finds short paths such as `preload("pic.png")`, shader includes and C# loads, and names files that could not be read (`not_read`).
- `reload_project` waits until the project is read again and says which scripts were reloaded, which have errors, and which tabs it left alone because of unsaved text.
- `save_all` and `get_unsaved_state` name scenes that could not be saved.
- `set_editor_camera` and `focus_node`: the 3D view stays where it was put.

### Fixed
- **A project setting without a `/` in its name that another program had changed** (Git, a text editor) was written over with the old value when a tool saved the project settings. The file's value is now taken over first, as 1.24 did for all other settings.
- **Audio buses you had changed in the Audio panel and Godot had not saved yet**: an audio tool now saves and copies them before it changes anything, or refuses.
- **A `class_name` could get lost** when two files had the same one and one of them was deleted: Godot did not go back to the remaining file, and scripts that used the name no longer loaded. After a tool or a restore the plugin now has Godot read the remaining file again.
- **`--http` took one client, once.** A second client, or the same one after a restart, got "Server already initialized" until the server was restarted. Each client has its own session now.
- **C# projects with a name that is not ASCII did not build** (`MSB5013`): the `.sln` file that the plugin made had no byte order mark. If you have such a file, delete the `.sln`: the next `create_script` for a `.cs` file writes a new one.
- **`run_headless_script` no longer puts a message box on your screen.** Godot shows one, also with `--headless`, when the script does not extend `SceneTree` or `MainLoop`, and waits for a click until the timeout. The script is now checked first, through every file it extends: one that cannot run is refused at once, with the reason and what to change. A script that does not compile gets the reason in `message`.
  - The same for a project whose setting `application/run/main_loop_type` names a class that is missing or no main loop: `run_headless_scene`, `play_scene`, `run_test_scenario` and `repro_record` say so and start nothing.
- **`godot_mcp_pro/allowed_ports` (and `GODOT_MCP_ALLOWED_PORTS`) says when a value is ignored.** MCP servers only use the ports 6505-6514. Other values were dropped without a word, and with nothing else in the setting the editor connected as if it were empty. It still does, so nothing stops working, but Godot's output and `doctor` warn now. **Planned for the next version:** with only such values, the editor will connect to no server. Correct or empty the setting before that. `doctor` also said "it only connects to port(s) 7000" in this case, which was wrong.
- `godot-cli` can use a project that requires a connection token (`GODOT_MCP_TOKEN`, `GODOT_MCP_TOKEN_FILE`).
- **The plugin folder has its own license file now** (`addons/godot_mcp/LICENSE`, MIT), so whoever gets only the plugin gets the license, too. The licenses themselves have not changed.

### Verified
- **Windows 11, Godot 4.4.1, 4.5.1, 4.6.2, 4.7.2 .NET and 4.8 stable**: the whole regression run (`addon_tests/run_regressions.sh`) on this version, none failed: 185 to 188 add-on tests, 33 live editor checks, 39 for the script tools, 37 for record and replay, 43 to 45 for broken references, 27 for `open_scene`, 26 with two projects open. The C# run on Godot .NET 4.7.2: 40 of 40. The 263 server tests passed, too. In this run the editors had no window (`--headless`).
- The answers of the tools against the real state (`addon_tests/truth`), on the same five versions: 2,232 to 2,282 checks each, none failed and none left as a known case.
- Checkpoints, on the same five versions: 870 to 900 checks each in a running editor (`addon_tests/live_checkpoints.mjs`) and 121 of the parts. Among them: a person saves the same file before, during and after a tool or while something is put back; both edit the same file or scene; a full disk, a locked file, the size limits; putting back is interrupted; two editors with the same project.
- By hand on a screen, Windows 11 with Godot 4.8: the History tab with the mouse (the list, the lines of a change, taking out only the tool's lines, undo, taking the undo back, unsaved edits, Ctrl+S and Ctrl+Z, deleting a checkpoint, changes in the Audio panel). The list and its buttons also with the dark and the light theme at 100, 150 and 200% display scale. With Godot 4.4.1: the list and the lines, undo and taking it back with the dark theme at 100%, the list with the light theme at 150%. At 200% Godot 4.4.1 itself does not fit on the 1920 x 1080 screen we used.
- With editor windows on Godot 4.8: recording and replay (46 checks) and `open_scene` (27).
- The release zip on Windows 11, extracted to a folder with Japanese characters and spaces, with Node.js taken out of the PATH: `setup`, the project opened in Godot 4.8, `doctor` with the connection to the editor, a script changed through the server and put back.
- **Not verified:** macOS and Linux with Godot; putting back on a file system that tells letter case apart; the History tab on a screen with Godot 4.5, 4.6 and 4.7; setup without Node.js on macOS and Linux, and the `.mcpb` file in Claude Desktop were not repeated for this version; Godot .NET other than 4.7.2; GUT end to end.

---

## v1.24.0 — 2026-12-16

**Minor** — One path from installing to a proven bug fix: a setup that installs and repairs itself, record-and-replay for bugs, repair of broken references, and a small Code mode (203 tools). **Update the addon and the server.** Existing configurations keep working, with one exception: `--http` used from WSL, Docker or another computer now needs `--http-host`. Tools now refuse what they used to ignore in silence (see *An answer you can believe*), and in `run_test_scenario`, `pressed: true` holds the input.

### Compatibility: `--http` listens on this computer only
- **`--http` was open to the whole network.** It printed `127.0.0.1`, but accepted connections on every network interface, without authentication: anybody on the same network could control the open editor, which includes running any GDScript. Now it listens on `127.0.0.1`.
- **What to do:** if you connect to it from WSL, Docker or another computer, add `--http-host <address>` with the address of this computer that they use (`0.0.0.0` for all of them). The server prints the address it really listens on and warns when others can reach it. If your client uses `http://localhost:…` and no longer connects, write `127.0.0.1`.
- Without `--http` (nearly every installation: the AI client starts the server) nothing changes.

### Added
- **Setup in one step.** `setup.cmd` (double-click) or `sh setup.sh` at the top of the zip installs and enables the plugin in your project, registers the server with your AI clients, and checks the result by starting the server as the client would. The server comes ready to run: no `npm install`, no build.
  - `doctor` finds out what is wrong (also plugin files that are missing or damaged) and changes nothing, `repair` fixes it, `undo` puts back every file the last run changed. Every file is kept before it is written, other servers and settings in a client's configuration stay, and a configuration that cannot be read is left alone instead of being replaced.
  - **No Node.js needed beforehand.** The zip brings the official, unmodified and signed `node.exe` for Windows (26.15.0, in `runtime/win-x64`), so the zip is now about 37 MB. On macOS and Linux the setup offers to fetch the official one into the package folder, compares it with the SHA-256 written in `setup.sh` and deletes it when it differs. A Node.js 18+ on your computer is used instead, and configurations with `"command": "node"` stay as they are. `doctor` tells when a configuration starts a Node.js that is gone, `repair` corrects it.
  - Clients: Claude Code, Codex, Claude Desktop, Cursor, VS Code, Antigravity, Gemini CLI, Windsurf / Devin Desktop, JetBrains Junie, OpenCode, Cline. An existing entry keeps its mode, port, environment and extra fields.
- **Record a bug and prove the fix** — `repro_record`, `repro_finish`, `repro_replay`, `repro_list`.
  - A recording runs the game with a fixed time step and random seed and keeps every key, mouse, touch and gamepad event with its frame, whether a person plays or the AI does.
  - `repro_finish` replays it once and returns the first failure: the moment, the value that broke your check and how it got there, the input just before, script errors with file and line, and a picture.
  - After the fix, `repro_replay` plays the same input in a separate process and answers `passes`, `still_fails` or `inconclusive` with the reason, the changed files, and before/after pictures. It does not say `passes` when the replay took another path than the recording or never reached the moment of the failure.
  - Recordings are files in `res://.godot_mcp/repros/<name>`, so they can be kept as regression tests and shared with the project.
- **Broken references** — `find_broken_references` lists references to files that are gone, in scenes, resources, scripts and project settings, with file, line and candidates: same name elsewhere, other letter case, a rename in the Git history. `repair_references` shows the changes as a diff and writes them with `apply: true`: with a backup, a new import and a load check of every changed file, and `undo`. It decides by itself only when exactly one solid candidate is left; a rename in Git is a hint, not proof.
- **Code mode** (`--code`) — three tools instead of 203 definitions: `godot_search` finds tools and their parameters, `godot_run` runs JavaScript that calls them, `godot_inspect` does the same without being able to change anything. For clients that put every definition into the context. The default stays Full, and Full, 3D, Lite and Minimal have not changed. In our runs both ways finished the same tasks; Code mode read less and took about as long or a little longer.
- Read-only tools are marked as such (`readOnlyHint`), so clients that ask before every change can let them pass.
- CLI: `repro` and `refs` groups.

### Compatibility: `pressed: true` in `run_test_scenario` holds the input
- An input step with `pressed: true` was released one frame later, so `{type: "input", action: "move_right", pressed: true}` followed by a wait moved the player a few pixels. Nothing said that `auto_release: false` was needed. It now stays down until a step with `pressed: false`, or the end of the scenario, where it is released and named in `released_at_end`.
- A step without `pressed` is a tap as before. `auto_release` still decides where it is given.
- **What to do:** a scenario that presses a button with `pressed: true` and expects the release to follow: leave `pressed` out.

### An answer you can believe
After a customer's report about `open_scene` every one of the 203 tools was tried with wrong names, wrong values, missing and damaged files, write-protected files and nodes of other scenes, on Godot 4.4.1 and 4.8, and the real state was read back after each call. 288 answers were not true: "success" with nothing changed, with a part of it changed, or with something destroyed. 212 of them are repaired, among them all 82 heavy ones but one: `rename_node` and `move_node` do not correct animation tracks and node paths that lead to the node, but now list them. The 75 others are light or rare and are not corrected in this version. The rules now:
- **A value that cannot be read is refused**, with the reason, and the old value stays. Before, a misspelled color became black and a word became 0. A property that does not exist, a resource of the wrong class and a value that Godot does not take are refused too.
- **All or nothing.** When one part of a call cannot be done, nothing is changed, or the answer names the part that is missing.
- **No silent overwrite.** `create_script`, `create_theme` and `create_shader` refuse an existing file without `force: true`.
- **`edit_script`**: when one of several replacements does not match, nothing is written. A text that is in the file more than once is refused with the line numbers, unless the replacement has `replace_all: true`.
- **What another program changed stays.** Saving a project setting, or only closing the editor, wrote the whole `project.godot` from memory and undid what Git or a text editor had changed in it. `edit_resource` and `cross_scene_set_property` did the same with resources and scenes. What was changed in the editor only and is not saved yet stays too; when both sides changed the same setting, the call is refused and names it.
- **Nodes that belong to another scene.** Changes inside an instanced scene without *Editable Children* looked fine and were gone when the scene was opened again. They are refused, with the scene to open instead.
- **Audio buses** are saved to the project's bus layout. Before, they were gone when the editor was closed. A layout file that another program changed or that cannot be read is not replaced.
- **Undo of `delete_node` and `move_node`** puts the node back where it was, with all its children. Children lost their owner before, and the next save dropped them.
- **The running game.** `click_button_by_text` sends a real press and release, so check boxes and lists react, takes "Start" and not "Restart", and refuses a button that is hidden, disabled, covered or off the screen: a player could not press it either. Simulated input refuses keys and actions that do not exist. `execute_game_script` and `execute_editor_script` return an error when the code stopped half-way.
- **No pass without a check.** `run_test_scenario` without an `assert` step, a check on a property that does not exist, a GUT run without a test and a headless scene whose script does not compile counted as passed. `repro_finish` and `repro_replay` say when a check could not be read.
- **Errors are found** in an editor in any language and on Godot 4.4, where `get_editor_errors` answered "0 errors".
- **Misspelled parameters**: a parameter that the tool does not know but that looks like one of its own is refused with the right name; any other is named as ignored. The CLI refuses unknown options; `node add --parent` and `input key --duration`, which the documentation showed, now exist.

**What to do:** if a prompt, a script or a saved workflow stops at one of these errors, the call did not do what it said before either. The error names the correction.

### Fixed
- **`setup.js configure` and `setup --yes` wrote only `.mcp.json`**, even when the project had `.cursor/mcp.json` or the file of another client. They now add the server to every client file in the project and keep what is in it. Clients set up for the whole computer are named, with the option that adds them, and not changed.
- The "not connected" error had two full stops and said twice that the plugin has to be enabled. It no longer says so when the cause is an occupied port.
- **The server in the 1.23.0 zip introduced itself as 1.22.0.** The release script now starts the packed servers, the one in the `.mcpb` included, and stops when a version or the logged number of tools is wrong.
- **`simulate_key` and replayed keys did not trigger actions from the Input Map** when the action holds the physical key, as everything made in *Project Settings > Input Map* does. They now match the way a real key does. Keypad key names work too.
- **`open_scene` reported success without looking** (reported by a customer). When the scene misses a file, is damaged or is no scene, the editor shows a dialog or nothing and stays where it is, and the next edits went into the wrong scene. It now answers when the editor really shows the scene, and after 5 seconds without that returns an error with the scene that is still active and the dialog that came up. A request that Godot 4.4 drops because it is still changing to another scene is made again.
- **`record_frames` never worked**: the plugin had no such command. It now saves up to 600 pictures to a new folder in `user://mcp_recorded_frames/` and returns their paths.
- `navigate_to` took left for right, `wait_for_node` gave up too early on fast screens, `repro_record` with `overwrite` deleted the old recording before the new one had started.
- `start_recording` kept nothing when another game command came in between.
- `run_headless_scene`, `run_headless_script` and `run_gut_tests` work on Windows when the project path has characters such as 日本語.

### Changed
- `simulate_sequence` has `wait_until_done`: the answer comes when the game has played the last event. Without it the answer comes at once, as before; the description now says so, and that frames are drawn frames, which are shorter than 1/60 s where nothing limits the frame rate.
- Dependencies updated. `npm audit` listed 20 entries for the server's source folder (2 critical, 14 high). Most were in packages that are not in the server you run; see [SECURITY.md](SECURITY.md#dependencies) for which were, and for the one that is left.
- `npm install` and `npm run build` are no longer part of an installation: `server/build` in the zip holds everything. The path `server/build/index.js` in existing client configurations stays valid, and a zip can be extracted over the old folder.
- INSTALL is rewritten, with a Japanese version (`INSTALL.ja.md`).

### Limits of a replay
`randomize()`, a `RandomNumberGenerator` with its own seed, the real time of day, threads, the timing of sounds, saves in `user://` and network play are not repeated. Tools that change the running game directly (`set_game_node_property`, `execute_game_script`, `set_game_speed`) are noted in a recording, but a replay does not repeat them. A game that depends on such things can take another path; the result says so where it can tell.

### Verified
- **Windows 11, Godot 4.4.1, 4.5.1, 4.6.2 and 4.8 stable, and 4.7.2 .NET**: the whole regression run (`addon_tests/run_regressions.sh`), with 194 server tests, 146 to 149 add-on tests, 33 live editor checks, 39 for the script tools, 37 for record and replay, 43 to 45 for broken references. The C# run on Godot .NET 4.4.1 and 4.7.2: 36 of 36.
- The answers of all 203 tools against the real state (`addon_tests/truth`), on the same five versions: 1,906 to 1,958 checks each, none failed. 119 to 124 more stand for the known cases that are not corrected in this version.
- `open_scene` on 4.4.1, 4.5.1, 4.6.2, 4.7.2 .NET and 4.8, and with editor windows on all of them but 4.7.2: 27 of 27 each (`addon_tests/live_open_scene.mjs`). Among them a scene open in another tab, the active one with unsaved changes, the question whether to save on the screen, a missing file, a damaged file, and several requests at once.
- Record and replay with real editor and game windows on 4.4.1, 4.5.1, 4.6.2 and 4.8, with keys and clicks sent through Windows: 46 of 46 each. The positions of all bodies in the replay equal the recording to the last digit.
- The release zip, extracted to a folder with Japanese characters and spaces: `setup`, record a bug, fix it, `passes`, repair a reference, Code mode, `doctor`, `repair`.
- Setup without Node.js on macOS (Apple silicon) and Ubuntu (x64): the zip extracted on the real machine, the question answered with no and with yes, the official file fetched and checked, `setup`, the zip extracted again over the folder, `doctor`, `repair`, `undo`. Godot was not started there. On Windows 11 with Node.js taken out of the PATH: from extracting the zip to the running Godot 4.8 editor, a recorded bug, the fix and the replay, with the `node.exe` of the package running the server; by automatic tests also with a Node.js that is too old. A wrong checksum, an interrupted download and no connection leave nothing behind.
- `--http` on Windows 11: by default it answers on `127.0.0.1` and not on the address of the network card (1.23 did); with `--http-host` it answers there. Not tried from WSL, Docker or a second computer.
- Configurations made for 1.23 with a fixed port: the new server with the 1.23 add-on in every mode, and the 1.23 server with the new add-on.
- **Not verified (未確認):** macOS and Linux with Godot; setup without Node.js on a Mac with an Intel processor, Linux arm64 and Windows on ARM; Godot .NET 4.5, 4.6 and 4.8 with this version; recording with a real gamepad or touch screen; larger games. Of the AI clients, only Claude Code and Codex were started with the server, for the others the format of the configuration was checked; the `.mcpb` file was not installed in Claude Desktop. The GUT end-to-end test was not repeated.

---

## v1.23.0 — 2026-12-11

**Minor** — Godot 4.8 stable: verified, with theme sounds in a Theme resource and two fixes (197 tools). **Update the addon and the server.**

### Added
- **`set_theme_sound` into a Theme resource** (Godot 4.8+): with `theme_path` + `theme_type` (e.g. `Button`) instead of `node_path`, the sound is set in the Theme `.tres`, so every control of that type using the theme plays it — one click sound for all buttons when it is the project theme (`gui/theme/custom`; the result says so when it is not). An unknown item lists the ones the type has; an empty `stream` removes it. With `node_path` it is the per-node override as before.

### Fixed
- **`set_editor_camera`** with `position` / `rotation_degrees` / `look_at` as `[x, y, z]` arrays (e.g. from the CLI) failed inside the editor and returned an empty result without moving the camera. Arrays and `{"x", "y", "z"}` objects both work now; any other shape is refused with a clear error.
- **`build_csharp`** with a .NET SDK older than the Godot version needs (e.g. .NET 9 with Godot 4.8): the message now names the SDK to install (".NET 10 SDK or newer") with its download link.

### Verified
- **Godot 4.8 stable** (official 4.8-stable, SHA-512 checked), Windows 11:
  - The engine API is identical to 4.8-rc3 (`--dump-extension-api`). Against 4.7.2, none of the methods that were removed or changed in 4.8 is used by the addon.
  - Full 250-step live smoke test in the GUI editor: the same results as on 4.8-rc3. The only errors are the 11 intentional negative cases. 222/250 steps return identical results; the rest differ only in versions, paths and timings.
  - Godot 4.7+ / 4.8+ tools work on 4.8 stable: `add_trail_3d`, `set_theme_sound`, makima interpolation, `fit_text`, contact shadows, `preserve_color`, fuzzy `search_files`, `show_editor_dock` (main screens are docks in 4.8), `close_script`, `reload_open_scripts`, `save_all`, `get_unsaved_state`, `add_virtual_joystick`, `setup_ik_modifier`.
  - Regression suites: server 98/98, headless 46/46, live editor 19/19, `lint_gdscript` / `get_class_reference` 39/39.
  - C# on Godot 4.8 stable .NET with the .NET 10.0.405 SDK: 36/36 (create, build, attach, play, runtime tools on a C# node). A standard 4.8 editor: 4/4.
- **No regressions** on 4.4.1, 4.5.1, 4.6.2 and 4.7.2 (all suites; C# on 4.4.1 and 4.7.2 .NET 36/36). On 4.7.2 the 250-step GUI smoke test gives the same 11 intentional negative cases.
- New checks in `addon_tests/`: `set_editor_camera` vectors, theme sounds in a Theme resource (on older versions, the "needs 4.8" error), and the target framework per Godot version in the C# test.
- **Not verified (未確認):** macOS and Linux on 4.8 stable; a GUI .NET editor; exporting C# projects.

---

## v1.22.0 — 2026-12-10

**Minor** — C# support for Godot .NET: write, build, attach and test C# scripts (196 → 197 tools), and two fixes. **Update the addon and the server.**

**This release also brings v1.21.0 and v1.20.3**, which were not published on their own: their entries below are part of this update (`get_class_reference` and `lint_gdscript`; `run_gut_tests` no longer timing out, #51; regression tests).

### Fixed
- **`get_input_actions` returned 0 actions for a project that defines some.** It read the InputMap of the editor process, which holds the editor's own actions, not the project's. It now reads the project's input settings (the `[input]` section of project.godot): each action with its deadzone and events; the built-in `ui_*` actions only with `include_builtin` (marked `builtin`).
- **`execute_game_script` failed ("Command crashed") when the code used `await`.** The code ran as a coroutine that nobody waited for: the call answered at the first `await` and the helper node was freed under it. The result now comes back when the code has finished, so `await get_tree().create_timer(0.5).timeout`, `await get_tree().process_frame` or `await some_signal` work. New `timeout_sec` (default 10, max 120) for code that waits longer.

### Added
- **`build_csharp`** (new tool) — builds the project's C# code with the dotnet CLI: the same solution / `.csproj` and output folder (`.godot/mono/temp/bin/Debug`) as the editor's Build button, so the .NET editor picks up the new assembly by itself. Returns the compiler's errors and warnings as data — `file` (res://), `line`, `column`, `code` (`CS1002`, `CS0219`, ...), `message` — plus the exit code and duration. The editor keeps running while it builds. Clear messages when the dotnet CLI is missing and when the installed .NET SDK does not match the Godot version (Godot 4.8 needs .NET 10). `dotnet` is looked up in its usual install folders (a GUI editor on macOS does not see the shell's PATH) and on PATH; `dotnet_path` overrides it.
- **C# scripts** (`.cs`) in the script tools:
  - `create_script` writes `public partial class <FileName> : <extends>`; a `class_name` other than the file name is refused, because Godot finds a C# class by its file name, and content without that class gets a warning. The first `.cs` file also creates the `.csproj` and `.sln` that *Project > Tools > C# > Create C# solution* writes (`Godot.NET.Sdk` of the running editor, `net8.0` up to Godot 4.7, `net10.0` from 4.8) and records the assembly name.
  - `validate_script` on a `.cs` file builds the project and returns that file's compiler errors (`errors_in_other_files` counts the rest).
  - `edit_script` on a `.cs` file no longer runs the GDScript check, which reported every edit as a parse failure; it points to `build_csharp`.
  - `list_scripts` reads a C# file's class and base class.
- **CLI**: `script build`.

### Changed
- **`attach_script`** refuses a script whose base class does not fit the node (Godot used to reject it silently while the tool reported success), a C# class that is not in the built assembly yet (run `build_csharp`), and `.cs` in an editor that is not a Godot .NET build.
- `search_in_files`, `find_script_references`, `find_unused_resources`, `get_project_statistics` (script line count) and `find_node_references` include `.cs` files.
- `lint_gdscript` on a `.cs` file says to use `validate_script` / `build_csharp`. `execute_game_script`, `execute_editor_script` and `run_gut_tests` say in their descriptions that their code / tests are GDScript (C# members are reached by their C# names: `node.call("TakeDamage", 2)`).
- **Tool modes**: `build_csharp` is a core tool, so `--lite` has 92 tools. `--3d` leaves it out to stay at 100 (`validate_script` on a `.cs` file runs the same build).
- **AI instructions** (`instructions/*`, `AGENTS.md`, `skills.md`): a "Writing C# (Godot .NET)" workflow.

### Verified
- Windows 11, headless Godot .NET editor 4.4.1 and 4.7.2, .NET SDK 8.0.428 / 9.0.318: `addon_tests/live_csharp.mjs` passes 36/36 checks on each — create (template, `.csproj`, `.sln`, assembly name), refusals, edit, build errors and warnings as data, `validate_script` on good and broken files, a missing dotnet, attach (and its two refusals), then `play_scene` and the runtime tools on the C# node: scene tree with the script, reading and writing an `[Export]` property, calling a C# method and receiving a C# `[Signal]` through `execute_game_script`, `find_nodes_by_script`. A standard (non-.NET) 4.7.2 editor answers with clear errors (4/4). The v1.21.0 tests still pass.
- The two fixes: regression checks in all three layers — `test_regressions.gd` (38/38; with the previous code the 3 new checks fail), `live_regressions.mjs` (16/16: an action from project.godot, a played game running code with `await`), server tests (98/98) — in `addon_tests/`, run by `run_regressions.sh`.
- Godot 4.8-rc3 .NET: the build stops with `NETSDK1045` and the message that this Godot needs .NET 10, because only the .NET 8 and 9 SDKs are installed here.
- **Not verified (未確認):** macOS and Linux; Godot 4.5 and 4.6 .NET; a successful C# build and run on Godot 4.8 .NET (needs the .NET 10 SDK); a GUI editor; exporting C# projects; Android/iOS with C#; `[GlobalClass]` C# types as `add_node` types; solutions with several C# projects.

---

## v1.21.0 — 2026-12-10 (released as part of v1.22.0)

**Minor** — two tools that keep an AI from guessing: Godot's class reference for the exact version you run, and a GDScript checker that works before and after a script is written (194 → 196 tools). **Update the addon and the server.**

### Added — new tools (194 → 196)
- **`get_class_reference`** — the class reference of the editor's own Godot version, offline: a class's description and inheritance; methods with full signatures (argument names, types, defaults, return type, const/static/virtual); properties with type, default, setter and getter; signals with arguments; constants, enums and theme items; each with its documentation. `member` returns one member in full, `kind` one category, `include_inherited` adds base-class members (marked `declared_in`), `search` finds classes and members by name across the whole API. Works for `@GlobalScope` / `@GDScript` and for the project's `class_name` scripts (members only). `language: "csharp"` shows C# member names. Signatures come from ClassDB; descriptions from the documentation cache the editor itself writes (what the built-in help shows). If that cache does not exist yet, signatures are still returned and the response says descriptions are missing.
- **`lint_gdscript`** — checks GDScript **before** it is written (`code`, nothing is written) or **after** (`path`). Errors and the analyzer's warnings (UNUSED_VARIABLE, NARROWING_CONVERSION, UNSAFE_METHOD_ACCESS, ... as enabled in the project's GDScript warning settings) come from the editor's built-in GDScript language server, the same analysis the script editor shows, each with line, column, warning code, a suggestion and the `@warning_ignore` line. Style: indentation against the project's setting (`.editorconfig`, else the editor's indent setting; see #37), mixed indentation, trailing whitespace, final newline, CRLF, lines over 100 characters. `fixed_content` holds the safe fixes (re-indentation, whitespace, an unused variable or parameter renamed to `_name`), re-checked so a fix never adds an error; `apply_fixes: true` writes it. The language server is the one of the editor the addon runs in (port from Editor Settings > Network > Language Server; `lsp_port` or the `GODOT_MCP_LSP_PORT` environment variable when the editor was started with `--lsp-port`). A language server that belongs to another open editor (another project) is refused, never used. Without the language server it falls back to a compile-only check and says so (`analyzer: "compile_only"`, with the reason).

### Changed
- **`validate_script`** stays the quick yes/no compile check of a file on disk; its description now points to `lint_gdscript` for warnings, style and code that is not written yet.
- **Tool modes**: both new tools are core tools, so `--lite` has 91 tools (was 89). `--3d` additionally leaves out `clear_editor_selection` and `reload_plugin` to stay at 100.
- **CLI**: `script lint` and `script docs`.
- **AI instructions** (`instructions/*`, which the server sends to clients, and `skills.md`): a "Writing GDScript" workflow (look up the API, lint the code, write, lint the file). The files in `instructions/` were older copies of `AGENTS.md` and are now in sync with it.

### Verified
- Windows, headless editor, Godot 4.4.1, 4.5.1, 4.6.2, 4.7.2 and 4.8-rc3: `addon_tests/live_script_tools.mjs` passes 39/39 checks on each (exact signatures, descriptions from the doc cache, inherited members, enums, search, a `class_name` script, C# names; warnings with codes from the language server, parse errors in unwritten code, 2-space files against a 2-space and a tab setting, `.editorconfig`, `apply_fixes`, multi-line strings left alone; no language server on the port gives `compile_only`; another editor's language server is refused). The v1.20.3 regression suite still passes.
- **Not verified here:** a GUI editor (the tests use a headless editor, which runs the same language server); the fallback for a missing documentation cache; a language server on another host; macOS and Linux.

---

## v1.20.3 — 2026-12-10 (released as part of v1.22.0)

**Patch** — fixes `run_gut_tests` always timing out (#51), and adds regression tests for the bugs fixed so far. **Update the addon and the server** (either one alone already fixes #51; both together is the tested setup).

### Fixed
- **`run_gut_tests` timed out every time, and so did any command whose result held raw control characters** (#51). GUT prints ANSI colour codes (ESC, 0x1B) even with colours off. Godot's `JSON.stringify` leaves control characters other than `\b \f \n \r \t` raw inside strings and writes a vertical tab as `\v`, which is not a JSON escape; the server's `JSON.parse` rejected the response, dropped it, and the call waited for its timeout. The addon now escapes every control character as `\u00XX` before sending (fix suggested in the report, extended to `\v`), and the server repairs such a message when an older addon sends one. A response that still cannot be parsed now fails that one call at once with a parse error, instead of a timeout. Thanks to **@Gillmog** for the diagnosis and the patch.

### Added
- **Regression tests for closed issues** in `addon_tests/` of the release zip (not part of the addon): #17/#48 (committed MCP autoloads survive editor sessions; a crashed session's leftovers are still removed), #37 (`edit_script` keeps 2-space indentation and never reindents), #39 (project names with a period), #40 (no invented compile errors in `get_editor_errors`), #43 (no unused member in the `execute_game_script` wrapper) and #51. Three layers: server unit tests (`vitest`), a headless Godot script, and a live run against a headless editor that only uses port 6514, so editors and MCP servers you have open are left alone. `run_regressions.sh <godot> [addons/gut]` runs all three.

### Verified
- Windows, Godot 4.5.1, 4.6.2, 4.7.2 and 4.8-rc3: all three layers pass (96 server tests, 30 headless checks, 14 live checks including `run_gut_tests` with GUT 9.7.1 returning in about 3 s). Godot 4.4.1: everything passes except the GUT result checks, which are skipped because GUT 9.7.1 itself does not load on 4.4 (script errors); `run_gut_tests` still returns, with GUT's errors, when its `timeout_sec` ends.
- The tests fail where the bugs were: with the v1.20.2 addon the "addon sends strict JSON" check fails; with the v1.19.0 addon the committed-autoload check fails too.
- **Not verified here:** macOS and Linux; GUT versions other than 9.7.1.

---

## v1.20.2 — 2026-12-09

**Patch** — two fixes found while testing on macOS (Godot 4.7.2). **Update the addon and the server** (the server gains the `open` parameter for `create_scene`).

### Fixed
- **`create_scene` left the new scene closed**, so the next `add_node` failed with "No scene is currently open" unless `open_scene` ran in between. `create_scene` now opens the scene it created and makes it the active scene; the response has `opened`. New parameter `open` (default `true`); pass `false` to only write the file, as before. Calling `open_scene` afterwards still works.
- **Every `save_scene` and `play_scene` logged editor errors**: "Do not use progress dialog (task) while flushing the message queue or using call_deferred()!" and `Condition "!tasks.has(p_task)"` (the save itself succeeded). Commands are dispatched with `call_deferred`, so the save or play ran inside Godot's message-queue flush. `save_scene`, `play_scene`, `save_all` and the play step of `run_test_scenario` now wait one frame first; the response still arrives only after the save or play is done.

### Verified
- Godot 4.8-rc3 on Windows, cross-version smoke (250 steps): the same 11 intentional errors as before, and none of the progress-dialog errors in the editor log (24 lines with v1.20.1). `create_scene` directly followed by `add_node` and `save_scene` works; `open: false` leaves the active scene alone; `force: true` on the open scene reloads and stays active; `play_scene`, `stop_scene` and `save_all` log no errors.
- macOS, where both bugs were found: `create_scene` followed by `add_node` works without `open_scene`, and `save_scene` / `play_scene` no longer log the progress-dialog errors.
- **Not verified here:** Linux.

---

## v1.20.1 — 2026-12-08

Packaging release: the download zip now includes **`godot-mcp-pro.mcpb`**, a Claude Desktop extension bundle. No changes to the addon or the server code since v1.20.0; see v1.20.0 below for the last feature and fix release.

### Added
- **`godot-mcp-pro.mcpb`** at the root of the release zip: double-click it (or open it from Claude Desktop's Extensions settings) to install the MCP server in one step, with no Node.js install and no `claude_desktop_config.json` editing (Claude Desktop ships its own Node). Install options: tool mode (full / 3d / lite / minimal), an optional fixed port (blank = auto-scan 6505-6509) and an optional connection token. You still copy `addons/godot_mcp` into your project and enable the plugin. Other clients (Claude Code, Cursor, ...) keep using `server/` as before.

### Verified
- Installed from the `.mcpb` in Claude Desktop on Windows on 2026-12-08 and used with Godot 4.6.2 in full mode (the server connected to the editor and tools ran).
- **Not verified here:** switching the tool mode (lite and others) in the extension settings; macOS and Linux installs.

---

## v1.20.0 — 2026-12-08

Two community contributions: a fix for committed MCP autoloads being removed on every editor close (#48, PR #50 by **@nidarian**) and a new `run_gut_tests` tool for GUT unit tests (#44, PR #47 by **@aallnneess**). Thank you both. **Update the addon and the server** (the new tool needs both).

### Fixed
- **Committed MCP autoloads were removed from `project.godot` on every editor close** (#48, a regression of #17 since v1.16.0's crash-leftover cleanup). The plugin now records which autoloads it added in `.godot/editor/mcp_injected_autoloads.json` (per project folder, not under version control) and only reclaims an existing entry when that record lists it. Leftovers from a crashed or killed session are still removed on the next start; entries your project put there itself are left alone, and the editor prints one warning naming them. Fix designed and contributed by @nidarian (PR #50).

### Added
- **Project setting `godot_mcp_pro/manage_autoloads`** (default `true`). Set it to `false` if your project commits the MCP autoloads: the plugin then never adds or removes them, and the warning above goes away. Turning it off mid-session keeps what that session added. Contributed by @nidarian (PR #50).
- **`run_gut_tests`** (#44): runs the project's GUT unit tests in a separate headless Godot process — the whole suite (`dirs`, the project's `.gutconfig.json`, or `res://tests`), chosen scripts (`scripts`), a file-name filter (`select`) or single tests (`unit_test_name`). Results are structured: `passed` (from GUT's exit code; pending tests do not fail a run), `totals`, and one suite per test script with each test's status and, for failures, GUT's message and detail with the source line, read from GUT's JUnit XML export. GUT is used through its own command line, unmodified. A clear error when GUT is not installed. Addon command contributed by @aallnneess (PR #47); registered as a server tool in this release (193 → 194 tools). The JUnit parser no longer logs an engine error for each failed or pending test (CDATA is read by node type).

### Verified
- Autoloads, in a headless editor on Godot 4.5.1, with the v1.19.0 `plugin.gd` as control: fresh project (added on open, removed on close, no marker or setting written to `project.godot`); committed entries kept byte-identical (v1.19.0 removed all three); editor process killed mid-session, then reopened (entries and marker left by the kill are removed); `manage_autoloads = false` with and without committed entries (file byte-identical, nothing added). The committed and fresh cases also on 4.4.1, 4.6.2 and 4.8 beta 5.
- `run_gut_tests` on 4.4.1, 4.5.1 and 4.8 beta 5 against a stand-in `gut_cmdln.gd` that writes GUT 9.x-format JUnit XML: arguments, totals, per-test details, temp-file cleanup, the `res://tests` fallback and the "GUT not installed" error. The server lists the tool with its schema.
- **Not verified here:** a run against a real GUT install (the contributor reports 15/15 logic checks against GUT 9.7.x on 4.7.2, in `mcp/addon_tests/test_gut_runner.gd`); switching `manage_autoloads` off from the Project Settings dialog in a GUI editor.

---

## v1.19.0 — 2026-12-07

Found while chaining MCP Pro servers into an asset pipeline (import a model and its textures, build a scene, take a screenshot) on Godot 4.5.1. **Update the server together with the addon.** Verified in a running Godot 4.5.1 editor (`wait_for_editor`, `wait_for_import`, `set_material_3d` with `orm_texture` and `save_path`, `focus_node`, `get_editor_screenshot` with `source: "viewport_3d"`); the addon loads on 4.4.1, 4.5.1, 4.6.2 and 4.8 beta 5. Not yet verified live: `create_scene` with `force: true` on an open scene, and `GODOT_MCP_EXCLUSIVE` / `GODOT_MCP_PROJECT`.

### Added — new tools (190 → 193)
- **`focus_node`** — points a 3D editor viewport camera at a node so the bounds of all visible geometry under it fill a chosen fraction of the frame (`fill`, default 0.8), from the current angle or a preset `view` (`front`, `three_quarter`, `top`, ...) or explicit yaw/pitch. Switches to the 3D screen and waits two frames so a following screenshot shows it.
- **`wait_for_import`** — triggers a filesystem scan and waits until the given files are imported and up to date (`.import`, imported files, and the source md5 Godot records in `.godot/imported/*.md5`) and the editor is idle. Rescans once and then requests reimport if the editor idles with files pending. Per-file state; an error result on timeout.
- **`wait_for_editor`** (server-side) — waits until the editor plugin has connected, instead of retrying calls that fail with "not connected".

### Changed
- **`get_editor_screenshot`** waits (up to `idle_timeout_sec`, default 20 s) while the filesystem is scanning or a progress dialog such as "(Re)Importing Assets" is open, so it no longer captures that dialog; `wait_for_idle: false` restores the old behaviour. New `source` option captures only the 3D or 2D viewport.
- **`create_scene` with `force: true`** now overwrites a scene that is open in the editor, as its description said, and reloads that tab from the new file (unsaved edits in it are discarded; the response has `reloaded_open_scene`). Without `force` the open-scene guard is unchanged.
- **`set_material_3d`**: `orm_texture` (packed R=AO, G=roughness, B=metallic), `ao_texture`, `ao_texture_channel`, `ao_light_affect`, `metallic_texture_channel`, `roughness_texture_channel`, `normal_scale`, `target: "override"` (sets `material_override`), `save_path` (saves the material as `.tres`). With a metallic map and no `metallic` value, metallic now defaults to 1.0 so the map takes effect. Textures that cannot be loaded are listed in `missing_textures`.
- **`simulate_sequence`** accepts pause steps `{"type": "wait", "frames": N}` (default 30 frames) on top of `frame_delay`.
- **`get_unsaved_state`** on Godot < 4.7 reads `unsaved_scenes` from the scene tabs' "(*)" marker instead of returning null (`unsaved_scenes_source` says which source was used).
- **Connection**: `GODOT_MCP_CONNECT_WAIT_MS` makes a tool call wait for the editor to dial in instead of failing at once (default 0, unchanged).
- **One editor, one server**: project setting `godot_mcp_pro/allowed_ports` (env `GODOT_MCP_ALLOWED_PORTS`) limits the ports the editor connects to; a server started with `GODOT_MCP_EXCLUSIVE=1` claims the editor (it drops other servers while the claim stands), and `GODOT_MCP_PROJECT` limits a server to the editor with that project open. See README.

---

## v1.18.1 — 2026-12-02

**Patch** — fixes instanced scenes being saved with duplicated children. **Update the addon** (server unchanged apart from the version number).

### Fixed
- **`add_scene_instance` saved the instance's children as extra local nodes.** After the instance was added, every node inside the sub-scene was re-owned to the edited scene's root, so saving wrote them into the parent `.tscn` a second time (for example `CollisionShape2D` and `Camera2D` under an instanced `Player`, with the same `unique_id`s as in the sub-scene) and pinned a redundant `type=` / `script =` on the instance node. At runtime every load created duplicate orphan nodes, and Godot printed "ObjectDB instances leaked" / "RID allocations leaked" at exit. Only the instance root is now owned by the edited scene, and the instance is created with `GEN_EDIT_STATE_INSTANCE`, the same way the editor's own *Instantiate Child Scene* does, so only real overrides are saved.
- **`duplicate_node` and `move_node`** no longer re-own the nodes inside an instanced sub-scene when the node they handle is an instance or contains one (shared `set_owner_recursive()` fix). Known limitation: a duplicated instance can still carry a redundant `type=` / `script =` line on the copy itself; its children are correct.

### If your scenes are already affected
Open the parent `.tscn` in a text editor and, under the instanced node, delete the `[node ...]` blocks that re-declare the sub-scene's own children (they have the sub-scene's node names and `unique_id`s), plus the `type="..."` and `script = ...` on the instance line if the script is the sub-scene's own. Alternatively delete the instance in the editor and add it again after updating.

---

## v1.18.0 — 2026-11-26

**Minor** — Godot 4.8 support work, done against **Godot 4.8 beta 5** (stable is not out yet): three new tools and several upgrades built on the new engine APIs, plus five bug fixes found while testing. The whole tool set was compared between Godot 4.7.2 and 4.8 beta 5 with a 250-step live test in the editor (every category, including running a game and driving it), and no tool behaved differently on 4.8. Every addon script parses on Godot 4.4.1, 4.5.1, 4.6.2, 4.7.2 and 4.8 beta 5. As before, APIs that only exist on newer Godot are looked up at runtime, so the addon still loads on older versions and those features answer with an error naming the version they need.

**Update the server together with the addon** (see the port registry fix below).

### Added — new tools (187 → 190)
- **`add_trail_3d`** (4.8+) — adds a `Trail3D`, the new ribbon drawn behind a moving object (sword swings, projectiles, tire marks). Limit by lifetime or length, width, color or a color gradient along the trail, billboard or local alignment, mix/add blending, texture tiling. Undoable.
- **`set_theme_sound`** (4.8+) — sets or removes a theme sound override on a Control: the sound it plays on a UI event (`pressed_sound`, `hover_sound`, `focus_sound`, ...). An unknown name returns the sound items that control type has. Undoable.
- **`show_editor_dock`** — brings an editor dock or main screen to the front (2D, 3D, Script, Game, asset library, FileSystem, Inspector, Output, Animation, ...), for example before `get_editor_screenshot`; without a name it lists what can be shown and what is visible. Main screens work on every version, other docks on 4.6+. On 4.8, where main screens became docks, they are still switched through `set_main_screen_editor()` because `make_visible()` does not bring them forward.

### Added — upgrades to existing tools
- **`setup_control`**: `fit_text` (4.8+, Label and RichTextLabel) resizes the font so the text fits the node, between `min_font_size` and `max_font_size`. Undoable with the rest of the call.
- **`setup_lighting`**: `contact_shadows` and `contact_shadows_blur` (4.8+) for the new screen-space contact shadows. The per-light switch is only part of it — Godot draws them for a DirectionalLight3D with shadows, in Forward+, once the project setting `rendering/lights_and_shadows/contact_shadow/enabled` is on — so the result reports that setting and lists whatever is still missing.
- **`add_animation_track`**: `interpolation` (nearest, linear, cubic, linear_angle, cubic_angle, and on 4.8+ `makima` / `makima_angle`, which are smooth without overshooting).
- **`set_particle_material`**: `preserve_color` (4.8+), which keeps the color given by a manual emission or a sub-emitter.
- **`search_files`**: `fuzzy=true` (4.8+) ranks files with the engine's own `FuzzySearch`, so an abbreviation such as `thmcmd` finds `theme_commands.gd`. Scores are returned; `.uid` sidecar files are skipped.
- **`get_theme_info`**: lists theme sound overrides on 4.8+.
- New 4.8 properties that need no dedicated parameter work through `update_property` and show up in `get_node_properties` (verified: `SpinBox.format`, which replaces the deprecated `prefix`/`suffix`, and `TabBar.tab_sizing`).

### Fixed
- **`bake_navigation_mesh` with an `outline` froze the editor.** Calling `make_polygons_from_outlines()` on the polygon a NavigationRegion2D in the scene tree already holds never returns (reproduced on 4.7.2 and 4.8 beta 5); the connection then died with a heartbeat timeout. The polygons are now built on a copy and assigned, which also makes the change undoable.
- **Auto-dismiss pressed "Open Anyway" on the missing-dependency dialog.** Loading a scene with a broken dependency — which read-only tools such as `cross_scene_set_property` in dry-run do — raises Godot's "Error loading" dialog, and accepting it opened that scene and made it the edited scene, so the following commands changed and saved the wrong scene. That dialog is now closed instead of accepted.
- **`get_theme_info` returned an empty result** for any control with an unset color override, which is nearly all of them. It now lists the overrides that are actually set.
- **`setup_camera_3d` ignored `look_at` when creating a camera**, because `look_at()` fails on a node that is not in the tree yet. A new camera is now aimed by hand, also under a moved parent.
- **`reload_plugin` left `project.godot` saying the plugin is disabled** for a second or more (longer in a busy editor): Godot writes the file at once on disable but only after a delay on enable, so an editor crash in that window left the plugin off. The enabled state is now written immediately.
- **macOS 27: "Unable to set TCP no delay option" printed over and over while the editor is idle.** The plugin dialled every port in 6505-6514 every 3 seconds, and each attempt at a port with no server can make Godot print this warning on macOS 27. MCP servers now announce their port in a registry (`~/.godot-mcp-pro/ports/` and the temp directory) and the plugin dials only announced ports, giving up on a port after five failures in a row; with no registry it falls back to scanning with a back-off from 3 to 30 seconds. This fix could not be reproduced without the affected setup and is still awaiting confirmation there.
- The stdio MCP server now exits when its client closes stdin, instead of lingering and holding its port.
- The CLI waits up to 35 seconds for the editor, to cover the slower fallback scan.

Once any v1.18.0+ server has run on a machine, the plugin stops scanning ports, so an older server would no longer be found — hence updating both together.

### Changed
- **Tool count**: Full 190, Lite 88, 3D 100, Minimal 35. `show_editor_dock` is left out of 3D mode to stay within its 100-tool cap.

### Godot 4.8 compatibility notes
- The three 4.8 changes that could have affected an editor plugin did not: main screens becoming docks (the plugin never used the main-screen API), `ScriptEditor` now extending `EditorDock` (the script tools give the same results), and `ClassDB.can_instantiate` no longer knowing script `class_name`s (`add_node` resolves those separately).
- Packs written by 4.8 pass `export_patch_pck` validation.

### Notes
- Verified: parse checks of all 36 addon scripts on 4.4.1, 4.5.1, 4.6.2, 4.7.2 and 4.8 beta 5; the 250-step live comparison on 4.7.2 and 4.8 beta 5 before and after the changes; live tests of every new tool and parameter on 4.8 beta 5 including undo/redo, and of their version errors on 4.7.2; `tsc` clean and 79 server tests passing.
- Not verified on 4.8: `export_project` with export templates, Android deployment, the .NET build, macOS and Linux. Live testing on 4.4-4.6 was limited to the parse checks this cycle.
- 4.8 is a beta. This release will be re-checked against the release candidate and the stable build.
- Not done: the new `AnimationNodeObserver` classes expose no methods or properties yet, and runtime CanvasItem editing in the running game, symbol renaming and the Android SDK manager have no API a plugin can call.

---

## v1.17.1 — 2026-09-25

**Patch** — v1.17.0 was published on GitHub only; this is the first store release of the 1.17 line and includes everything below plus all of v1.17.0. It is the result of an adversarial review of everything changed since v1.16.0, run with the Codex CLI in 39 rounds until it returned no findings. 98 findings were fixed; each was reproduced or checked against the engine, and verified live on Godot 4.7.2 where it could be. Every addon script still parses on 4.4.1, 4.5.1, 4.6.2 and 4.7.2.

### Fixed — Security
- **Windows command injection through a bare line feed.** The line-break guard for headless-runner arguments and export paths compared against literal CR/LF bytes that had been embedded in the string literals, so a scene path containing a bare LF could run a second command in the generated batch file. Shipped in v1.17.0.
- **An input acknowledgement id could name any `user://` file.** `simulate_sequence` forwarded caller-supplied `ack_id`/`hold_sec`, and the game wrote `user://mcp_input_ack_<id>`; an id such as `x/../save.dat` overwrote that file. Ids are now validated in the game and stripped from caller events.

### Fixed — Data safety
- **`export_patch_pck` never destroys an existing pack.** It exports to a temp file, validates the result (header, file directory and every stored file's extent, including encrypted files' padding; Godot 4.4 exits 0 after a failed write, e.g. a full disk) and only then replaces the destination, keeping the old one until the new one is in place. It refuses destinations that are a base pack by content (junctions, symlinks), passes the validated base list explicitly, serialises exports, and never lets an unverifiable (encrypted-directory) pack replace an existing file.
- **Script edits left by a failed save are protected.** Godot clears a script's modified flag even when writing it fails (read-only file) and after implicit saves (scene save, play). Such buffers are now tracked; `reload_open_scripts`, forced `edit_script`/`create_script` syncs and `close_script` will not discard them, and `get_unsaved_state` reports `buffers_differ_from_disk`.
- **`save_all` reports what actually reached disk.** It detects scripts and scenes that did not save (read-only files, unwritable directories, built-in scripts in `.tscn` and `.scn`), keeps reporting a failed scene until its file changes or it is closed, refuses combinations Godot cannot honour (scripts-only with built-in scripts open, scenes-only with modified buffers), and reports scripts Godot rewrote through save-time formatting.

### Fixed — Input and runtime
- **Input is delivered once, in order, and to the right game.** All input goes through one writer: it never overwrites unread input, publishes atomically, carries its editor's id, and is refused once its play session has ended (stop, restart, or saving, which stops the game). The game queues payloads with their own timing, never sends a sequence's first two events in one frame, and acknowledges only after events are delivered. Timed key holds are measured from delivery and released on a later frame.
- **Game commands share one serialised, deadline-bound channel.** Runtime and test commands used private copies without the lock; requests and responses are now atomic, carry absolute expiries, give up when the game restarts, and only read or delete this editor's own files.
- **`run_stress_test`** applies backpressure, stops when the game falls behind, cancels only its own queued input (releasing what it pressed), and fits inside the caller's timeout; `run_test_scenario` counts unsent input as an error.
- **`move_to`**, `watch_signals` and `wait_for_node` get server timeouts that outlast the addon's own; `move_to` times out on the wall clock and within the caller's budget.

### Fixed — Other
- `get_gridmap_info`: no longer freezes on huge bounds; `{position,size}` bounds are half-open like an AABB.
- Blend spaces: bounds applied without Godot's clamping order problem, 32-bit tolerant verification, the 64-point limit enforced, generated point names that survive reload.
- `get_collision_info` reports the physics engine with platform overrides applied.
- `play_scene` validates the scene before ending the running session and reports failure when nothing starts; `get_safe_dir_name` completes the port of Godot's rules (`..` -> `twodots`, trailing periods).
- The plugin stays inert during command-line exports, clears static locks on start, and aborts an in-flight patch export (killing its child) when it exits.

### Known limitations
- A safe-save whose final rename fails after Godot reports the scene saved (e.g. EPERM on Linux sticky directories) is not detected.
- Restarting a game with the editor's own Run button while simulated input is unread cannot be observed by a plugin.
- Several editors or games sharing one `user://` directory at the same time get best-effort isolation only (ownership stamps, cross-process locks, no-clobber publication).

---

## v1.17.0 — 2026-09-24

**Minor** — Godot 4.6 and 4.7 support work: nine new tools and several upgrades built on the new engine APIs, plus fixes for every open bug report and two community pull requests. Every addon script parses on Godot 4.4.1, 4.5.1, 4.6.2 and 4.7.2; the new features were exercised live in the editor on 4.7.2, with a smoke test on 4.4.1. APIs that only exist on newer Godot are looked up at runtime, so the addon still loads on 4.4 and those features answer with an error naming the version they need.

Thanks to @aallnneess (PR #42) and @oxeron (PR #41), and to @mpergami (#39), @nidarian (#40), @gikari (#38) and @emirhanaydin (#43) for the reports.

### Added — new tools (178 → 187)
- **`get_unsaved_state`** — unsaved scenes and scripts, plus open scenes and scripts. The unsaved lists need Godot 4.7+; on older versions they are `null` (unknown), never an empty list that would read as "clean".
- **`save_all`** — saves every open scene (all versions) and every script buffer (4.7+), reporting what was unsaved before and what is still unsaved after.
- **`close_script`** (4.7+) — closes a script tab. Godot discards unsaved buffer edits on close without asking, so the tool refuses a modified buffer unless `discard_unsaved=true`.
- **`reload_open_scripts`** (4.7+) — reloads open script buffers from disk; buffers with unsaved edits are kept and listed.
- **`get_gridmap_info`** — GridMap summary: mesh library, cell size, bounds, per-item counts, an optional filtered and capped cell list, and on 4.7 an octant summary, so large maps do not flood the context.
- **`setup_ik_modifier`** (4.6+) — adds TwoBoneIK3D, CCDIK3D, FABRIK3D, JacobianIK3D or SplineIK3D under a Skeleton3D, validating that the bones exist and form a chain. Undoable.
- **`set_game_speed`** — reads or sets the running game's `Engine.time_scale` (clamped to 0.05–20) for slow-motion inspection or fast-forwarded tests. Physics tick rate is deliberately left alone and reported.
- **`add_virtual_joystick`** (4.7+) — adds a VirtualJoystick bound to four Input Map actions, warning about actions that do not exist and about touch-only input. Undoable.
- **`export_patch_pck`** — exports a patch PCK against one or more base packs through Godot's own `--export-patch` in a headless child process. A plugin cannot reach the configured preset object from script, so the CLI is the only way to honour the real preset. Release mode only, as the CLI has no debug variant. Refuses to write over any base pack (explicit or from the preset), rejects paths a batch command line cannot carry, and says plainly when nothing changed since the base packs.

### Added — upgrades to existing tools
- **`edit_script` / `create_script`**: a forced write to a script that is open in the editor now reloads its buffer on 4.7+ and reports `editor_buffer_reloaded`, so the editor shows what is on disk instead of a stale buffer or a "files changed" prompt. A buffer with unsaved edits is never reloaded; the response warns instead.
- **`setup_lighting`**: `AreaLight3D` (4.7+) with `area_size`, `area_range`, `area_attenuation`, `area_normalize_energy` and `area_texture`.
- **AnimationTree**: 1D/2D blend-space states and blend-tree nodes with points; named points and cyclic sync modes on 4.7; OneShot `abort_on_reset` on 4.6+. `get_animation_tree_structure` reports all of them.
- **`set_particle_material`**: 4.7 per-axis 3D scale and rotation and `inherit_emitter_scale`.
- **`setup_control`**: `pivot_offset_ratio` (4.6+), `max_size` and `offset_transform` (4.7+).
- **`get_project_settings`**: `non_default_only` returns only settings that differ from the engine default, with a `defaults` map. Implemented by comparing against each setting's revert value, because 4.6's `get_changed_settings()` only lists keys changed since the last frame, not changes from the default.
- **`get_collision_info`**: reports the physics engine actually in use. `DEFAULT` resolves to Godot Physics on 4.5–4.7; the 4.6+ editor writes Jolt explicitly into new projects.
- **`get_editor_camera`**: includes the 3D snap settings (`snap_3d`) on 4.6+.
- **`set_input_action`**: new `device` field; `get_input_actions` reports each event's device.
- **MCP Pro panel**: a real editor dock on 4.6+ (bottom panel by default, can be floated), with an icon (issue #38).

### Fixed — High
- **Every runtime command timed out for projects whose name contains a period** (issue #39, reported by mpergami). `get_game_user_dir()` rebuilt the running game's `user://` directory from `application/config/name` with `validate_filename().replace(".", "_")`, which is not how Godot derives it: "MyGame_V0.04" really lives under `app_userdata/MyGame_V0.04`, but request files were written to `MyGame_V0_04`, so the game never saw them. The sanitisation is now a port of Godot's own `OS::get_safe_dir_name` (replace `: * ? " < > | / \` with `-`, trim whitespace, keep everything else), which also fixes names containing `%` or the other characters `validate_filename` handled differently.
- **`get_editor_errors` reported compile errors that did not exist** (issue #40, reported by nidarian). The scan paired the focused tab's path with the line numbers and text of whichever `CodeEdit` came first in the tree, and treated any red-ish line background as an error, so a warning in one tab surfaced as `COMPILE ERROR` in another, sometimes on a blank line. That scan is gone; errors and warnings now come only from each open editor's analyzer panels, which already attribute them to the right file.
- **`edit_script` could report success for an edit that never persisted** (PR #42, aallnneess). The write path called `store_string()`, counted the replacements and validated the new text — but nothing ever looked at the file again, so a second writer that overwrote the file right after the write (a parallel MCP session riding the same editor through another server port, a stale duplicate tool call, an editor buffer save) silently reverted the edit while the caller had been told it landed. Reported against a live setup with four MCP server processes attached to one editor, where edits vanished intermittently with the file's mtime advancing but its md5 staying identical to the pre-edit content. `edit_script` / `create_script` / `edit_shader` / `create_shader` now read the file back after writing and return a `-32003` error carrying `md5_expected` / `md5_on_disk` when the bytes on disk do not match what was just written; a fire-and-forget re-check ~5s later logs a diagnosis to the editor Output when a late overwrite still happens; and `edit_script` answers include `disk_verified: true` to say the result was proven, not assumed.
- **Concurrent text-file edits could interleave into a lost update** (PR #42, aallnneess). Several MCP sessions can be attached to one editor at once (each through its own server port), and command handlers run as overlapping coroutines — two read-modify-write cycles on the same file could race. `edit_script` and `edit_shader` now run their read-to-write section exclusively per file path (`run_path_serialized`), so one session's edit completes before the next one reads the file.
- **The delayed persistence re-check no longer reports the addon's own follow-up writes.** A `create_script` followed within 5s by an `edit_script` of the same file is the normal workflow, not a lost edit; the check is skipped when a later MCP write has superseded it, and a genuine late overwrite is reported as a warning (not an error) carrying both md5s.
- **Synthetic input was silently dropped when two input tools were called back to back.** Editor and game exchange input through a single file that the game reads and deletes once per frame, so a `simulate_key` followed immediately by `simulate_mouse_click` overwrote the key before the game had read it. Reproduced live: the key never reached `_input`. Writers now wait for the previous payload to be consumed (up to 1s), and the game queues each new payload behind a running sequence with its own timing instead of replacing or flattening it. A timed `simulate_key` hold (`duration`) is now released by the game, measured from when the press is actually dispatched, so a hold queued behind another sequence keeps its length; the server still releases the key itself when talking to an older addon. The same wait covers `run_test_scenario` input steps and `run_stress_test`.
- **Input Map bindings created through MCP only matched the first joypad.** `set_input_action` left each event on the constructor default device 0 (and on 4.7, 16/32 for keyboard/mouse), whereas Godot's own Input Map editor saves "All Devices" (-1). Events now default to -1, matching the editor.
- **`--3d` mode exceeded the 100-tool cap it exists for.** It had grown to 103 tools in v1.15.0 when the selection tools joined the core set, and would have reached 108 with this release. It now omits eight core tools with direct alternatives or little 3D relevance and is back to exactly 100; a test enforces the cap.

### Fixed — Medium
- **The headless runner now checks every argument, not only the caller's extra args, for characters a Windows batch command line cannot carry.** Arguments built from tool parameters (scene paths, export paths, preset names) share that command line, so an embedded quote could have ended the quoted value early.
- **The plugin stays inert during command-line exports** (`--export-release`, `--export-debug`, `--export-pack`, `--export-patch`), such as the command `export_project` returns or the child `export_patch_pck` starts. Those runs load editor plugins, so the plugin used to connect to the MCP server ports (where it could take commands meant for the live editor), re-inject autoloads into `project.godot`, and on exit delete the live editor's IPC temp files, which share the same `user://` directory. Per-frame polling is switched off there too, so an export child cannot consume a debugger-continue request meant for the live editor.
- **Simulated keyboard and mouse events carry Godot 4.7's device ids** (`DEVICE_ID_KEYBOARD` = 16, `DEVICE_ID_MOUSE` = 32) explicitly, matching real input so game code that filters on `event.device` sees what a player would produce. Earlier versions keep device 0.

### Changed
- **`execute_game_script` wrapper no longer declares an unused `_mcp_error`** (PR #41, oxeron; issue #43, emirhanaydin), which raised `UNUSED_PRIVATE_CLASS_VARIABLE` in the debugger on every call.
- **`edit_script` internals:** the read-modify-write helper returns the same `success()` / error shape as every other handler.
- **Tool count**: Full 187, Lite 88, 3D 100, Minimal 35.

### Notes
- Verified: parse checks of all 36 addon scripts on 4.4.1, 4.5.1, 4.6.2 and 4.7.2; live tests of every new tool and upgrade on 4.7.2, including undo/redo; a live smoke test on 4.4.1; `tsc` clean and 73 server tests passing; two Codex review passes.
- Not done: the Godot 4.6 "ObjectDB snapshot", embedded-game speed control and unique node IDs have no public API a plugin can call.

---

## v1.16.0 — 2026-08-01

**Minor** — a follow-up audit from the same reporter as v1.15.1, then a sweep of every file the audit touched and several it did not. 44 commits. Adds a headless execution path, an optional connection token, and a `SECURITY.md`.

Thanks again to the reporter of the external audit, and to @Hkattelu for issue #37.

### Added
- **`run_headless_scene` / `run_headless_script` / `get_godot_executable`** — run a scene or an `extends SceneTree` script in a separate headless Godot process and get back stdout/stderr, the exit code and the duration. This is how to run a project's own CLI test suite, which the editor-driven tools could never see. Output goes through a generated runner script (a pipe deadlocks a verbose child), the deadline is measured against the clock, and a timeout kills the whole process tree and reports whether the kill was confirmed.
- **Optional connection token**, default off. Enable via the new `godot_mcp_pro/require_connection_token` project setting or `GODOT_MCP_REQUIRE_TOKEN=1`; servers present it via `GODOT_MCP_TOKEN` or `GODOT_MCP_TOKEN_FILE`. Inert unless enabled — existing client configurations are unaffected.
- **`SECURITY.md`** — states the trust model plainly, including the dial-out topology users cannot reasonably infer, and the limits of the `execute_editor_script` guard.
- `search_in_files` gained `include_addons`, matching its four sibling analysis tools.
- `edit_script` now reports `valid_after_edit`, `parse_errors` and `indentation_warning`.

### Fixed — Critical
- **`set_project_setting` silently changed value types.** Any numeric-looking string became an int or float with no way to force a String, and container types could not be written at all — an array smuggled through as a string was stored as a quoted String while the tool reported success. This corrupted `editor_plugins/enabled` on a user's project, which would have disabled every plugin including this one. Existing keys now keep their declared type, a `type` parameter covers new keys, arrays build container types, and anything that cannot be represented is rejected instead of degraded. `editor_plugins/enabled` is refused outright.
- **A malformed request hung the caller instead of erroring.** GDScript raises on `42 == "ping"` rather than returning false, and the method was compared before its type was checked — so a request with a numeric method aborted dispatch with no response at all. Non-object `params`, a handler returning a non-Dictionary, and roughly 160 unchecked `int()`/`float()`/`bool()` conversions across all 27 command files had the same effect. All now answer with a specific error.
- **`delete_scene` deleted any file.** It checked only that the path existed, so a mistyped path permanently removed a script, an image or `project.godot`. It now requires `.tscn`/`.scn` and refuses a scene open in the editor. `create_shader`, `create_theme` and `create_resource` had the same hole and now refuse a destination whose extension does not match.
- **The POSIX process-tree kill never worked**, and reported success while doing nothing. `OS.execute` destroys `$1`, `$c` and `$#` in a script passed inline, so `pgrep -P ""` killed nothing. Verified fixed on Linux.

### Fixed — High
- **`validate_script` failed on every `class_name` script**, and then, after the first fix, on every script with live instances (`@tool`, autoloads, plugin code). It uses `CACHE_MODE_IGNORE` + `reload(keep_state=true)`, returns the real parser message, and reports `valid: null` with `indeterminate: true` when Godot skips the compile rather than guessing.
- **Port exhaustion killed the whole session.** `connect()` ran once at startup; if 6505–6509 were all held, every later call reported that the editor was not connected. `sendCommand` re-binds lazily and the error now distinguishes "could not bind a port" from "no editor attached". `disconnect()` is also final — a bind still in flight can no longer resurrect the server.
- **The injected autoloads ran in exported games**, stat'ing `user://` every frame. They guard on `OS.has_feature("editor")` now, and stand down inside a headless child so they cannot race the editor's own session.
- **Stale autoloads were never reclaimed.** A crashed editor left its three entries in `project.godot` forever, producing the "Can't autoload" spam reported in v1.15.1. They are reclaimed and cleaned up, while an autoload pointing at someone else's script is left alone with a warning.
- **`godot-cli project set-setting` had never worked** — it sent `setting` where the addon reads `key` — and its `autoType()` reintroduced the v1.15.1 type-punning through a second door. Six more CLI commands sent parameter names the addon does not read, including `input key`, which could never have worked.

### Fixed — Medium
- `execute_editor_script` returned its output twice; the sentinel is now an object identity that no caller value can collide with, and an explicit `return null` stays distinguishable from no return.
- `get_performance_monitors` reported throttled FPS without saying so. It reports `fps_throttled` explicitly — `false` in a separate window, focus-derived when embedded, and `null` in a floating Game workspace whose focus cannot be read.
- Colors did not round-trip: reading one and writing it straight back set the property to white. All five structured types round-trip now, and JSON text is accepted for clients that stringify structured arguments.
- `duplicate_node` on the scene root produced a node attached outside the scene and lost on save.
- The game IPC channel had no correlation or mutual exclusion; two runtime commands at once could consume each other's replies.
- Open-resource guards compared paths case-sensitively, so on Windows and macOS a differently cased path slipped past them.
- The status panel stacked duplicate signal connections on every reload.
- Windows runner quoting: an argument ending in a backslash swallowed its closing quote and merged with the next; delayed expansion was not disabled.

### Notes
- Tool count is now **178** (Full mode). Minimal, Lite and 3D modes are unchanged.
- POSIX behaviour was verified on Linux (WSL Ubuntu, Godot 4.6.2) this cycle. macOS remains untested; the code paths are shared with Linux.
- Known limitation: a grandchild whose own parent has already exited is reparented to init before a timeout kill runs, so no parent-walking approach can reach it.

---

## v1.15.1 — 2026-07-19

**Patch** — 15 fixes from an external user's full-toolset audit (all 174 tools tested against a live editor). Huge thanks to the reporter.

### Fixed — Critical
- **`set_particle_color_gradient` infinite loop / editor hang**: clearing a fresh `Gradient` point-by-point never terminates because `Gradient.remove_point` refuses to drop below 2 points. Gradients are now built by assigning `offsets` / `colors` wholesale. The same root cause also produced a spurious opaque-black stop at offset 0 in every `apply_particle_preset` color ramp — both fixed via the same change.
- **`connect_signal` connections were never saved to the `.tscn`**: `Object.connect()` was called without `CONNECT_PERSIST`, so `PackedScene.pack()` dropped the connection on save. Connections are now persistent; new optional `deferred` / `one_shot` parameters, and the response echoes `flags` / `persistent`.
- **`update_property` destroyed Resource-typed properties**: assigning e.g. `texture` by `"res://..."` path passed the raw String through, which the engine coerced to `null` — silently wiping the existing value. `PropertyParser` now loads `res://` / `uid://` paths into Resources (also fixes `batch_add_nodes` properties), and `update_property` fails loudly when a string cannot be resolved instead of committing a `null`.

### Fixed — High
- **`create_theme` returned `{}` and never wrote the file**: a `!= null` check on a `Dictionary` guard made the guard branch unconditional. Now uses `is_empty()` like every other call site. Also creates parent directories.
- **`get_performance_monitors` reported the editor process's metrics as the game's**: `Performance` is per-process. The tool now routes through the game IPC channel (requires a playing scene) and returns `"process": "game"`; use `get_editor_performance` for editor metrics.
- **`get_test_report` counted passing assertions as failures**: non-assertion steps (input/wait/screenshot) were scored as failed, and game replies were stored still double-wrapped so their `passed` key was never found. Only assertion results are stored now, and the envelope is unwrapped defensively. Empty reports return `no_results: true` instead of a misleading `all_passed: false`.
- **`run_test_scenario` reported `all_passed: false` on green runs**: same double-wrapped envelope, unwrapped one level too few in `_execute_assert_step`. Assertion results now surface `passed` at the top level with a consistent shape.

### Fixed — Medium
- **`get_scene_tree` returned editor-internal absolute paths** (`/root/@EditorNode@.../...`): paths are now scene-relative (root = `"."`), directly usable as `node_path` input for other tools, and ~10× smaller.
- **`analyze_signal_flow` dumped editor-internal connections** (~8k tokens of dock bookkeeping): now filters to persistent connections targeting nodes inside the edited scene.
- **`find_unused_resources` ignored `uid://` references**: `preload("uid://…")` and `uid=` references are now resolved back to their `res://` paths (self-referencing file-header uids excluded). References held via `ProjectSettings` defaults (main scene, audio bus layout, icon, autoloads) are also seeded, so `default_bus_layout.tres` and friends are no longer reported deletable.
- **`get_input_actions(include_builtin: false)` leaked 16 editor actions** (`spatial_editor/*`): actions not declared in the project's `ProjectSettings` are now excluded.
- **`create_resource` failed on missing parent directories**: directories are created recursively; the error message now includes the path.
- **`run_test_scenario` `keycode` input steps never released the key**, corrupting later assertions: keycode steps now auto-release like `action` steps (disable with `auto_release: false`).

### Fixed — Minor
- **`set_particle_material`**: emission sub-parameters (`emission_sphere_radius`, box extents, ring radii/height) are now listed in `changes[]`.
- `run_test_scenario` screen-text assertions no longer lose their result type to a key collision (`assert_type` field).

---

## v1.14.1 — 2026-05-24

**Patch** — `assert_node_state` regression fix

### Fixed
- **`assert_node_state` "Unknown command" regression**: The game-side handler in `mcp_game_inspector_service.gd` had been removed during the v1.7.0 refactor (`4ea3989`, 2026-03-29) that introduced `batch_add_nodes` / `watch_signals` / `setup_control`. The TypeScript server and editor-side GDScript still routed the call, but the runtime match statement no longer recognized it — so `assert_node_state` (and any `type:"assert"` step inside `run_test_scenario`) returned `Unknown command: assert_node_state` on every call from v1.7.0 through v1.14.0. Restored the handler with all 8 operators (`eq`, `neq`, `gt`, `lt`, `gte`, `lte`, `contains`, `type_is`) and sub-property access via `get_indexed()` (e.g. `position:y`). Reported by **Z_runner [CRWN]** on Discord.

---

## v1.14.0 — 2026-05-18

**Feature / Safety** — File-conflict safety overhaul (community contribution)

This release is a coordinated overhaul of how the addon interacts with editor-owned resources. It prevents the "external change" dialog and silent in-memory/disk divergence that could occur when MCP commands wrote scenes, scripts, shaders, or resources while Godot still had them open. Contributed by **[@aallnneess](https://github.com/aallnneess)** (PR #31), with the design and patch reviewed and tested locally with GitHub Copilot using GPT-5.5 xhigh. Reported and validated against the previous v1.13.x behavior.

### Added — safety primitives in `base_command.gd`
- `guard_offline_scene_save(path)`: blocks `ResourceSaver.save(...)` to a `.tscn`/`.scn` path when that scene is currently open in the editor. Returns a structured conflict error (JSON-RPC code `-32009`) including the path, open-scenes list, and a recovery suggestion.
- `guard_text_resource_write(path, force)`: blocks writes to a script/shader file that is currently open in Godot's script editor (or, for shaders, currently loaded/cached in `ResourceLoader`). Override with `force=true`.
- `add_child_with_undo(...)` / `set_property_with_undo(...)`: register live scene mutations through `EditorUndoRedoManager` with correct `add_do_reference` / `add_undo_reference` retention for `Resource` values so they survive GC across the undo history.
- `get_open_scene_paths()` / `is_scene_path_open()` / `is_active_scene_path()` / `is_text_resource_open_in_script_editor()`: shared checks so per-command code never re-implements the same logic.
- `normalize_project_path()`: consistent comparison key for `res://`, project-relative, and absolute paths.

### Changed — scene saves go through `EditorInterface`
- `save_scene`: when the target path matches the active edited scene, calls `EditorInterface.save_scene()`; when the target differs or the active scene has no path yet, calls `EditorInterface.save_scene_as(path)`. Refuses to save an inactive open scene tab. No more silent `ResourceSaver.save` to an open path.
- `create_scene` / `create_theme` / `edit_resource`: all guarded against accidentally targeting an open scene path.

### Changed — broad cross-scene edits are opt-in
- **`cross_scene_set_property` defaults to `dry_run=true`** (breaking change). Real writes now require `dry_run=false` **and** `force=true`. The response includes a per-scene `mode` field (`dry_run` / `offline_saved` / `live_open_scene`) and a `skipped_open_scenes` list so callers can see exactly what happened.
- The active open scene is live-edited via `EditorUndoRedoManager` instead of being offline-overwritten, so changes are visible in the editor and undoable.
- Inactive open scenes are skipped and reported rather than silently overwritten.

### Changed — live scene mutations participate in UndoRedo
- `batch_add_nodes`, `batch_set_property`: routed through the shared UndoRedo helpers.
- `node_commands`: node creation, `set_anchor_preset` (computed on a duplicate Control before applying), signal connect/disconnect, group add/remove — all undoable.
- `animation_commands`: animation create/remove, track add, and keyframe edits. `_upsert_animation_key` / `_restore_animation_key` give round-trip undo for keyframe edits (including the previously-present-key replacement case) using `is_equal_approx` time matching.
- `animation_tree_commands`: AnimationTree create, state machine state/transition edits, blend tree node changes, tree parameter edits.
- `tilemap_commands`: single-cell set, rect fill, and clear capture the affected cells' old state and apply via UndoRedo. Round-trip undoable.
- `theme_commands`: color, constant, font-size, and stylebox theme overrides; `setup_control` computes target state on a duplicate Control before applying.
- `audio_commands`, `navigation_commands`, `particle_commands`: node creation and resource assignment go through UndoRedo. Navigation bake also marks the active scene unsaved.
- `shader_commands`: shader material assignment via `set_property_with_undo`.

### Fixed — open script/shader writes
- `create_script` / `edit_script`: refuse to write when the target is open in the script editor, unless `force=true` is explicitly passed. Also restricted to `.gd` / `.cs` extensions — scene and shader paths are rejected with a clear suggestion (added in `6d8d650`).
- `edit_script` now actually implements the 1-based inclusive `start_line` / `end_line` range replacement that the CLI had been advertising. The TypeScript `edit_script` schema and CLI `script edit` both expose the new parameters.
- `create_shader` / `edit_shader`: same open-file guard, with `force=true` to override.
- Shader cache refresh fixed: `_refresh_loaded_shader` uses `take_over_path()` + `emit_changed()` to update any cached/live `Shader` resource, replacing the unreliable `Shader.reload_from_file()` call. Live materials referencing the shader now pick up edits immediately.

### Fixed — `execute_editor_script` escape hatch
- Submitted code is scanned for direct file/resource write APIs (`ResourceSaver.save`, `FileAccess WRITE`, `ProjectSettings.save`, `ConfigFile.save`, `DirAccess` filesystem mutations). If present, the call is refused with a structured conflict error unless `allow_unsafe_editor_io=true` is explicitly passed. Closes the obvious workaround where an AI client could route around the per-command guards by submitting raw script.

### Changed — server schemas
- `create_script` / `edit_script` / `create_shader` / `edit_shader`: added optional `force` parameter and updated tool descriptions.
- `cross_scene_set_property`: added optional `dry_run` / `force` parameters and a description that reflects the new dry-run-by-default semantics.
- `execute_editor_script`: added optional `allow_unsafe_editor_io` parameter.
- `cli.ts`: `script create` and `script edit` accept `--force` flag.

### Migration notes
- **Breaking**: scripts/agents that previously relied on `cross_scene_set_property` writing on first call now need to add `dry_run=false force=true` to perform writes. Without those, the call returns a dry-run preview. This is intentional — silent project-wide writes were a footgun.
- **Soft-breaking**: scripts/agents that previously overwrote open files (scenes, scripts, shaders) without checking now hit a `-32009` conflict error. The fix is to either close the file in the editor first, save through the editor (for scenes), or pass `force=true` (for scripts/shaders, when you've verified no buffer holds unsaved changes).
- Existing wire-compatible calls that did *not* target open resources continue to work unchanged.

---

## v1.13.2 — 2026-05-13

**Bug Fix** — Port allocation race when multiple Claude Code sessions start at the same time

### Fixed
- **Parallel-session port collision** (Discord report by CrusherEAGLE): Two Claude Code sessions starting nearly simultaneously could both pre-check port 6505 as free, both attempt to bind, the loser would get `EADDRINUSE` and give up without retrying the next port. The session that lost the race had a server that never started, so every tool call failed for the remainder of that session with no way to recover short of restart. The fallback path in `index.ts` claimed it would "retry on first command" but no such retry existed.
- The fix replaces the racy pre-check + single bind with a proper bind-retry loop: each port in `6505–6509` is tried in turn, and `EADDRINUSE` triggers a fall-through to the next port. Only when the entire range is exhausted does `connect()` reject, with a clear error message and remediation hint.
- Cleaned up the misleading "will retry on first command" log line in `index.ts`.

### Tests
- New `tests/godot-connection.test.ts` covers: first-port allocation, sequential fall-through, **simultaneous parallel connects** (the exact regression scenario), range exhaustion, and `fixedPort=true` fail-fast behavior. 5 new tests, 62 total.

---

## v1.13.1 — 2026-05-12

**Bug Fix** — Silent disconnect / dead-connection recovery

### Fixed
- **Heartbeat now actually detects dead connections** (Discord report by CrusherEAGLE): The `ping`/`pong` heartbeat was being sent every 10s but neither side tracked whether responses were arriving, so a half-open TCP connection (common on Windows after sleep/wake, VPN toggle, or a brief editor hang) left both sides holding a dead socket. `isConnected()` continued to return `true`, every command timed out at 30s, and the only way back was to restart Claude Code **and** the Godot editor. Fixed on both sides:
  - **Server**: tracks the last `pong` timestamp; if 30s passes with no pong, forcibly destroys the socket (`terminate()`, vs `close()` which waits for a FIN ack that never comes on a dead link). Pending requests are rejected immediately rather than hanging for 30s.
  - **Editor**: sends its own `ping` every 5s, tracks per-port inactivity, and after 30s of inbound silence force-closes the peer so the existing 3s reconnect cycle takes over.
  - **OS-level TCP keepalive** enabled on the server socket (5s initial delay), surfacing half-open links faster than Windows' ~2-hour default.
- **Status panel surfaces stale state**: New yellow ⚠ indicator when a port is reconnecting from a stale state, plus per-port idle time (seconds since last received message) in the Clients tab. No more "looks fine while everything is broken" UI.

### Notes
- Recovery is automatic within ~30s after the connection dies. Watch the Output panel for `[MCP] Port NNNN silent for X.Xs — forcing reconnect` if you want to see it happen.
- No API or tool changes — same 172 tools, same behavior in the healthy path.

---

## v1.13.0 — 2026-05-05

**Bug Fixes & Polish** — Mouse motion dispatch, setup config, site pricing

### Fixed
- **`simulate_mouse_move` honors explicit `unhandled: false`** (#24, #25): Drag motions (`button_mask > 0`) auto-promote to `push_input` so camera-pan use cases bypass GUI consumption. But callers writing UI drag-and-drop tests need events to reach the GUI dispatcher (so `_get_drag_data` / `_drop_data` fire). Now: if the caller explicitly passes `unhandled: false`, that wins; auto-promotion only happens when `unhandled` was omitted. Default behavior preserved.
- **v1.12.0 build blocker**: Restored missing `mcp/server/src/utils/load-instructions.ts` referenced by `index.ts` since v1.12.0. Fresh clones of v1.12.0 failed `npm run build` with `Cannot find module './utils/load-instructions.js'`. v1.13.0 now builds clean.

### Changed
- **`setup` no longer pins `GODOT_MCP_PORT`** (#27): Generated MCP client config (Claude Desktop, Cursor, etc.) omits the `GODOT_MCP_PORT` env var so the server can auto-scan ports `6505–6509`. Pinning a fixed port caused silent failures when a stale process held the port. Users who need a fixed port can still set it manually.
- **Site JSON-LD price → $15** (#26): Structured data on the landing page now reflects the current price.

### Improved
- **README clarity** (issue #7 follow-up): More prominent note that the public repo ships the addon only — the MCP server is distributed via Buy Me a Coffee / itch.io.
- **`build-release.sh` portability**: Falls back to system `zip` and `python3` when 7-Zip is not on PATH.

---

## v1.12.0 — 2026-04-19

**Feature** — Android Remote Deploy · **Bug Fix** — Runtime IPC on custom user dirs

### Added
- **Android Remote Deploy** (3 tools, Full mode only — #20):
  - `list_android_devices` — wraps `adb devices -l`, returns serial/state/model/product. Resolves adb from Editor Settings > Export > Android > Adb, falling back to `adb` on PATH.
  - `get_android_preset_info` — reads metadata (package name, export path, runnable) from an Android preset in `export_presets.cfg`.
  - `deploy_to_android` — one-shot pipeline: Godot CLI export → `adb install -r` → `adb shell monkey` launch. Options: `preset_name`, `device_serial`, `debug`, `launch`, `skip_export`. Synchronous; export step can take tens of seconds.
- Full mode tool count: **169 → 172**. LITE / 3D / MINIMAL modes are unchanged.

### Fixed
- **`get_game_user_dir()`** (`commands/base_command.gd`) — #21: Runtime IPC commands (`get_game_scene_tree`, `get_game_node_properties`, `simulate_*`, etc.) failed with `Could not create game request file` when the project used `application/config/use_custom_user_dir=true`, or when `application/config/name` contained characters illegal on the host OS (e.g. `:` on Windows). Editor and game now resolve to the same dir: early-return `OS.get_user_data_dir()` for custom user dirs, and sanitize `config/name` via `xml_unescape().validate_filename().replace(".", "_")` — matching Godot's own logic in `ProjectSettings::_init`. Thanks @asim9834 for the detailed repro + patch.

---

## v1.11.0 — 2026-04-15

**Feature** — New `--3d` mode for 100-tool-limit clients

### Added
- **`--3d` mode**: Registers exactly 100 tools — the 81 core LITE tools plus Physics (6), AnimationTree (8), and Navigation (5). Designed for clients with a 100-tool cap (e.g. Google Antigravity with Claude Code proxy) that need full 3D game development capabilities. Usage: `node build/index.js --3d`

### Improved
- **Troubleshooting docs**: Clarified port conflict advice in INSTALL.md — recommends letting the server auto-scan ports 6505–6509 instead of setting a fixed `GODOT_MCP_PORT`, which can cause silent failures with stale processes

### Mode comparison

| Flag | Tools | Use case |
|------|-------|----------|
| *(none)* | 169 | Full mode — all tools |
| `--3d` | 100 | 3D game dev under 100-tool limit |
| `--lite` | 81 | Tight tool limits (Cursor, etc.) |
| `--minimal` | 35 | Ultra-tight limits (local LLMs) |

---

## v1.10.3 — 2026-04-11

**Bug Fixes** — Autoload preservation, Windows build, port conflict warning

### Fixed
- **Autoload deletion on `--import` / shutdown**: Plugin no longer removes pre-existing MCP autoloads from `project.godot`. Previously, `_remove_autoloads()` deleted all managed autoload keys unconditionally — even if they were project-owned. Now only autoloads injected by the current plugin session are removed. (#17)
- **Windows build failure**: Removed Unix-only `chmod -R a+x build || true` from the `build` script in `package.json`. The `chmod` and `true` commands don't exist on Windows cmd/PowerShell, causing `node build/setup.js install` to fail with "Build failed" even though TypeScript compilation succeeded. The fix is simply `"build": "tsc"` — execute permissions are not needed since the server runs via `node`. (#Discord)

### Improved
- **Port conflict warning for explicit port**: When `GODOT_MCP_PORT` is set and the port is already occupied (e.g. by a stale process), the server now logs a clear warning with remediation steps instead of silently failing to bind. (#15)

---

## v1.10.2 — 2026-04-11

**Fix** — Linux permission issue for build files

### Fixed
- **Linux permission denied**: Added `chmod -R a+x` to build process so that `build/index.js` and other compiled files have execute permission out of the box on Linux/macOS. Previously, users had to manually run `chmod -R a+x build` after installation. (Thanks to kflamsted for reporting!)

---

## v1.10.1 — 2026-04-08

**UX Improvement** — Bottom panel renamed, INSTALL.md rewritten

### Improved
- **Bottom panel renamed**: "MCP Server" → "MCP Pro" for consistency with the product name. Status label also updated.
- **INSTALL.md rewritten**: Added zip structure diagram, clear separation of addon vs server, Claude Desktop config paths, and better troubleshooting. Clarified that `configure` must be run from the Godot project directory.

---

## v1.10.0 — 2026-04-07

**New Tools & Quality Sweep** — Editor camera control, 169 tools, comprehensive audit fixes

### New Tools
- **`get_editor_camera`**: Get the 3D editor viewport camera position, rotation, and FOV. Useful for understanding the current view before taking screenshots.
- **`set_editor_camera`**: Move the 3D editor viewport camera to a specific position and orientation. Supports position, rotation, look_at target, and FOV. Use this to frame a view before screenshots to validate changes visually.

### Fixed
- **`plugin.gd` version display**: Was hardcoded to "v1.6.0" since initial release. Now dynamically reads from `plugin.cfg` — always shows the correct version.
- **Tool count inconsistency**: Was showing 162/163/167 across different files. All references now correctly say 169.
- **`node setup.js` path**: All docs and help text now correctly say `node build/setup.js`.
- **`configure` cwd issue**: INSTALL.md now clearly separates `install` (run from server/) and `configure` (run from Godot project root) to avoid `.mcp.json` being placed in the wrong directory.
- **INSTALL.md**: Fixed step numbering skip, stale tool count (49→169), port range (6505-6514).
- **README.md**: Replaced hardcoded dev paths with `/path/to/` placeholders.

### Improved
- **"v1.x" wording removed**: All pricing and marketing text now says "lifetime updates" without version scope.
- **Plugin port range**: WebSocket comment and connection range expanded to 6505-6514 (6510-6514 reserved for CLI).
- **Pre-built JS in release zip**: `build/setup.js` and `build/cli.js` work immediately after extract + `npm install`.
- **Claude Desktop support**: Confirmed working, added to configure auto-detection.

---

## v1.9.4 — 2026-04-06

**Bug Fixes** — State enum type regression, zip plugin version

### Fixed
- **`mcp_game_inspector_service.gd` State enum type error (regression)**: `var _state: State = State.IDLE` caused "Cannot assign a value of type mcp_game_inspector_service.gd.State to variable with specified type State" in some Godot versions. Changed back to `var _state := State.IDLE` (type inference). This was originally fixed in v1.6.4 but regressed. (Thanks @kalish)
- **Release zip contained wrong plugin version**: v1.9.3 zip shipped with plugin.cfg showing v1.9.2 due to a build order issue. Fixed build pipeline to ensure public repo is synced before zip creation.

---

## v1.9.3 — 2026-04-06

**Improvement** — Pre-built JS in release zip, docs cleanup

### Improved
- **Pre-built JS files included in release zip**: `build/setup.js`, `build/cli.js`, and all other compiled files are now included. Users can run `node build/setup.js install` immediately after extracting — no need to manually run `npm run build` first.
- **CLI naming unified in docs**: Removed `godot-cli` shorthand. All docs consistently use `node build/cli.js`. Added note that server must be built before CLI use.
- **CLI help port range fixed**: `--help` output now correctly shows 6510-6514 (CLI range), not 6505-6509 (MCP server range).

---

## v1.9.2 — 2026-04-06

**New Features** — Setup CLI, code-to-inspector workflow, CLI click fix

### New Features
- **Setup CLI (`setup.js`)**: One-command server setup and management. Commands: `install` (npm install + build), `check-update` (GitHub release check with semver comparison), `configure` (auto-detect AI client and generate .mcp.json), `doctor` (environment diagnostics).
- **Code-to-inspector migration workflow**: New guideline in AGENTS.md and skills.md instructing AI to prefer `update_property` over hardcoded GDScript for visual properties (colors, sizes, theme overrides). Includes step-by-step migration pattern.

### Fixed
- **CLI `input click --button` mapping**: The CLI sent string values ("left", "right", "middle") but the plugin expects numeric indices (1, 2, 3). Now correctly maps `left`→1, `right`→2, `middle`→3. (Thanks @Gogomy)

### Improved
- **INSTALL.md**: Added quick setup flow using `setup.js` for both fresh install and updates.
- **Instruction files**: All 12 client instruction files updated with new workflow patterns.

---

## v1.9.1 — 2026-04-05

**Bug Fix** — GODOT_MCP_PORT env var now respected + Cursor Full mode

### Fixed
- **`GODOT_MCP_PORT` env var ignored**: The server always scanned ports 6505-6509 for the first free port, ignoring the explicitly configured port. Now when `GODOT_MCP_PORT` is set, the server uses that port directly without scanning. (Fixes #13)

### Changed
- **Cursor moved to Full mode**: Cursor removed its 40-tool limit with Dynamic Context Discovery — all 167 tools now work in Full mode. (Thanks to @CrossBread for PR #14)

---

## v1.9.0 — 2026-04-05

**Universal Compatibility** — Minimal mode, CLI tool, and test suite

### New Features
- **Minimal mode (`--minimal`)**: Registers only 35 essential tools for clients with tight tool limits (Cursor ~40, OpenCode, local LLMs with small context windows). Covers project info, scene management, node CRUD, script editing, editor errors, input simulation, and runtime inspection.
- **CLI tool (`godot-cli`)**: Command-line interface for controlling Godot directly from a terminal. LLMs discover capabilities progressively via `--help` instead of loading all tool definitions upfront — zero context overhead, works with any client that has bash/terminal access. 7 command groups: project, scene, node, script, editor, input, runtime.
- **Test suite**: Added vitest with 47 unit tests covering tool-filter, error utilities, zod coercion, and CLI help/error handling.

### Improved
- **Client compatibility guide**: README and landing page now include a compatibility matrix for 12+ MCP clients with recommended mode for each (Full/Lite/Minimal/CLI).
- **Landing page**: Added "Choose Your Mode" setup step, CLI documentation, and new FAQ entry for tool count limits.
- **`print_verbose` for connect/disconnect**: WebSocket connect/disconnect messages in the Godot plugin now use `print_verbose()` instead of `print()`, eliminating terminal spam during normal operation.
- **Per-client instruction files**: `instructions/` folder with ready-to-copy instruction files for 12 AI clients (Claude Code, Cursor, Cline, Windsurf, Gemini CLI, Codex CLI, OpenCode, Roo Code, JetBrains/Junie, Amazon Q, Continue, Augment). Includes CLI usage documentation.

---

## v1.8.1 — 2026-04-04

**Bug Fix** — @export node reference support in update_property

### Fixed
- **`update_property` @export node references**: Setting `@export var` node references (e.g. `@export var hud: HUD`) via `update_property` now correctly resolves string paths to actual node references. Previously, `typeof(old_value)` returned `TYPE_NIL` for unset exports and `TYPE_OBJECT` for set ones, neither of which resolved the path string to a node. The fix checks `PROPERTY_HINT_NODE_TYPE` from the property's metadata to detect node reference exports and resolve accordingly. (Fixes #12)

---

## v1.8.0 — 2026-04-02

**New Features** — HTTP transport, screenshot file saving, custom class support

### New Features
- **Streamable HTTP transport**: New `--http` and `--http-port` flags for MCP clients that need HTTP instead of stdio. Starts an HTTP server at `http://127.0.0.1:8001/mcp` (default port).
- **Screenshot `save_path` option**: `get_editor_screenshot` and `get_game_screenshot` now accept an optional `save_path` parameter (e.g. `res://screenshot.png`) to save directly to disk instead of returning base64, avoiding MCP response cache bloat.
- **`add_node` custom class support**: `add_node` now resolves script-defined classes (`class_name`) in addition to built-in ClassDB types via `ProjectSettings.get_global_class_list()`.

### Improved
- **INSTALL.md**: Added "Updating to a New Version" section with step-by-step upgrade instructions.

---

## v1.7.2 — 2026-03-31

**Bug Fixes & Improvements** — execute_game_script robustness + auto-dismiss control

### Fixed
- **`execute_game_script` mixed indentation error**: User code with space indentation was prepended with tabs, causing "Mixed use of tabs and spaces" parse errors. Now auto-detects indent width and normalizes all leading spaces to tabs before wrapping.
- **`execute_game_script` standalone lambda error**: Top-level `func` definitions in user code were nested inside the wrapper's `run()` function, triggering "Standalone lambdas cannot be accessed" parse errors. Now extracts top-level functions to class level.
- **`command_router` crash on missing config section**: `_load_tool_config()` called `get_section_keys("disabled_tools")` without checking if the section exists, causing "Cannot get keys from nonexistent section" errors on fresh installs.

### Changed
- **Auto-dismiss dialogs now opt-in**: Previously auto-dismissed blocking editor dialogs whenever an MCP client was connected. Now disabled by default — AI must explicitly enable via the new `set_auto_dismiss` tool before operations that trigger reload/save dialogs.

### New Tools
- **`set_auto_dismiss`**: Enable or disable automatic dismissal of blocking editor dialogs (e.g., "Reload from disk?", "Save changes?"). Use before external file modifications, disable when done.

---

## v1.7.1 — 2026-03-30

**Bug Fixes** — Scene transition crash fix and deprecated API cleanup

### Fixed
- **`click_button_by_text` crash on scene transition**: Clicking a button that triggers a scene change (e.g., navigating from main menu to options) caused "Cannot get path of node as it is not in a scene tree" errors. Now caches button info before emitting the pressed signal and guards with `is_instance_valid()` / `is_inside_tree()` after the click.
- **Deprecated `push_unhandled_input()` warning**: Replaced with `push_input()` in `mcp_input_service.gd` per Godot 4.x API updates.

---

## v1.7.0 — 2026-03-29

**New Tools & Multi-Client Support** — 3 new tools for faster scene building, runtime signal debugging, and UI layout + instructions for non-Claude AI clients

### New Tools
- **`batch_add_nodes`**: Add multiple nodes in a single call. Nodes are processed in order so earlier nodes can be referenced as parents — build entire node trees in one shot instead of calling `add_node` repeatedly.
- **`watch_signals`**: Monitor signal emissions on specified nodes in the running game for a set duration. Returns a timestamped log of every signal fired with arguments — great for debugging event flow and verifying signal connections.
- **`setup_control`**: Configure a Control/Container node's layout in one call: anchor preset, min size, size flags, margins (MarginContainer), separation (VBox/HBoxContainer), and grow direction. Replaces 5+ `update_property` calls.

### New
- **`AGENTS.md` template**: Custom instructions for non-Claude AI clients (OpenAI Codex, opencode/ollama, Cursor, etc.). Includes editor vs runtime tool categorization, workflow patterns, formatting rules, and common pitfalls. Included in release zip.

---

## v1.6.5 — 2026-03-27

**assert_node_state Fix** — Game-side handler was missing, causing "Unknown command" error

### Fixed
- **`assert_node_state` missing game-side handler**: The command was registered in the TypeScript server and editor-side GDScript, but `mcp_game_inspector_service.gd` had no handler — returning "Unknown command" at runtime. This also broke node assertions within `run_test_scenario`. All 8 operators (eq, neq, gt, lt, gte, lte, contains, type_is) now work correctly.
- **Sub-property access in assertions**: Properties like `position:y` now use `get_indexed()` instead of `get()`, enabling assertions on vector components and nested properties.

---

## v1.6.4 — 2026-03-25

**Enum Type Fix** — Fixes script error on play in certain Godot versions

### Fixed
- **`mcp_game_inspector_service.gd` State enum type error**: Explicit `State` type annotation on `_state` variable caused "Cannot assign a value of type mcp_game_inspector_service.gd.State to variable with specified type State" errors in some Godot versions. Changed to type inference (`:=`) which resolves the mismatch.

---

## v1.6.3 — 2026-03-24

**Camera Pan Fix** — Mouse drag events now bypass GUI layer to reach `_unhandled_input()`

### Fixed
- **Mouse drag not reaching `_unhandled_input()`**: `simulate_mouse_move` with `button_mask` (drag simulation) was consumed by GUI Controls (`mouse_filter=STOP`) before reaching `_unhandled_input()`. Camera pan, drag-to-select, and other drag-based mechanics that rely on `_unhandled_input()` now work correctly. Events with `button_mask > 0` automatically use `push_unhandled_input()` to bypass the GUI layer.

### New
- **`simulate_mouse_move` `unhandled` parameter**: Optional `unhandled` flag to force any mouse motion event to bypass GUI and go directly to `_unhandled_input()`. Auto-enabled when `button_mask > 0`.
- **`simulate_sequence` `unhandled` support**: Sequence `mouse_motion` events also support the `unhandled` flag.

---

## v1.6.2 — 2026-03-24

**Animation Easing & Mouse Drag Simulation** — Community-requested fixes

### New
- **`set_animation_keyframe` easing parameter**: Optional `easing` param (default 1.0) to control keyframe transition curves. Values: 1.0=linear, >1.0=ease-in, between 0 and 1=ease-out, below -1=ease-in-out, between -1 and 0=ease-out-in. (Corrected in 1.28: ease-in and ease-out were the wrong way round here.)
- **`get_animation_info` easing field**: Each keyframe now returns its `easing` value.
- **`simulate_mouse_move` button_mask**: New `button_mask` parameter (1=left, 2=right, 4=middle) enables drag simulation. Required for games that check `InputEventMouseMotion.button_mask` (e.g. camera pan with mouse drag).
- **`simulate_sequence` button_mask**: Sequence events also support `button_mask` for drag operations.

### Fixed
- **Mouse sequence events**: `simulate_sequence` now correctly handles flat key format (`relative_x`, `relative_y`, `x`, `y`) in addition to nested format. Previously, mouse motion events in sequences had `relative=(0,0)` because the flat-to-nested conversion was missing.

---

## v1.6.1 — 2026-03-21

**Permission Presets** — Auto-approve tool permissions for Claude Code

### New
- **`settings.local.json`** (conservative): Pre-configured permission file that auto-approves 152 of 163 tools. Destructive tools (`delete_node`, `delete_scene`, `execute_editor_script`, etc.) still require manual approval.
- **`settings.local.permissive.json`**: Allows all 163 tools and all Bash commands, with an explicit deny list for dangerous shell commands (`rm -rf`, `git push --force`, `git reset --hard`, etc.) and destructive MCP tools.
- Copy either file to `~/.claude/settings.local.json` to skip per-tool permission prompts.

---

## v1.6.0 — 2026-03-21

**Enhanced Editor Panel** — Activity log with response details, client monitor, and tool management

### New
- **Activity tab**: Full command log showing method name, status, port, and timestamp. Toggle "Show Response Details" to inspect the JSON responses sent back to AI clients. Clear button to reset the log.
- **Clients tab**: Real-time view of all 5 WebSocket ports (6505-6509) with connection status and elapsed time since connection.
- **Tools tab**: Searchable list of all 163 tools with individual enable/disable checkboxes. Bulk "Enable All" / "Disable All" buttons. Disabled tools are persisted across sessions (`user://mcp_tool_config.cfg`) and return a clear error message to AI clients.

### Changed
- Status panel rebuilt with TabContainer (Activity / Clients / Tools)
- WebSocket server now emits `command_completed` signal with full response data and source port
- Connection time tracking per port for uptime display

---

## v1.5.3 — 2026-03-15

**New tool** — `record_frames` for long-running debug observation

### New
- **`record_frames`**: Capture up to 600 screenshots saved as PNG files to `user://mcp_recorded_frames/`. Unlike `capture_frames` (which returns base64 images directly, max 30), this tool saves to disk and returns file paths — ideal for long-running debug sessions without flooding the AI context with image data. Supports optional `node_data` tracking for per-frame property snapshots (position, velocity, etc.).

---

## v1.5.2 — 2026-03-13

**Bugfix** — Screenshot capture now works when the SceneTree is paused

### Fixed
- **`mcp_screenshot_service.gd`**: Added `process_mode = Node.PROCESS_MODE_ALWAYS` so the file-polling loop in `_process()` keeps running during pause. The other two autoloads (`mcp_input_service.gd`, `mcp_game_inspector_service.gd`) already had this — screenshot service was the only one missing it.
- **`mcp_screenshot_service.gd`**: Replaced `await get_tree().process_frame` with `await get_tree().create_timer(0.05).timeout` — `process_frame` never fires when the tree is paused, but `create_timer()` with default `process_always=true` does.

Thanks to **mrkielbasa** for reporting this bug!

---

## v1.5.1 — 2026-03-08

**Patch release** — AI Skills file for better out-of-the-box experience

### New
- **`skills.md`**: Added `addons/godot_mcp/skills.md` — a comprehensive guide for AI assistants covering all 162 tools, 10 practical workflows, best practices, and common pitfalls. Users can copy this to `.claude/skills.md` in their project root so Claude Code knows how to use the MCP tools effectively from the start.
- **README**: Added setup step for copying `skills.md` to `.claude/skills.md`.

---

## v1.5.0 — 2026-03-04

**Feature** — Lite mode for MCP clients with tool count limits

### New Features
- **Lite mode (`--lite`)**: Launch with `--lite` flag to register only 76 core tools instead of 162. Designed for MCP clients with tool count limits (Windsurf: 100, Cursor: ~40, Antigravity: 100).
  - Core categories (always loaded): project, scene, node, script, editor, input, runtime, input_map
  - Extended categories (Full mode only): animation, animation_tree, audio, batch, export, navigation, particle, physics, profiling, resource, scene_3d, shader, test, theme, tilemap, analysis
  - Usage: Add `"--lite"` to args in your MCP config

---

## v1.4.5 — 2026-03-04

**Patch release** — Godot 4.3 compatibility fix

### Bug Fixes
- **Godot 4.3 compatibility**: Fixed `scene_3d_commands.gd` parse error caused by `Environment.TONE_MAPPER_AGX` enum (added in Godot 4.4). Now uses integer value for backward compatibility. This was a blocking error that prevented the entire plugin from loading on Godot 4.3.

---

## v1.4.4 — 2026-03-04

**Patch release** — Revert Output panel filter expansion

### Bug Fixes
- **`get_editor_errors`**: Removed `W `, `WARN`, `GDScript` Output panel filters added in v1.4.3 — these patterns don't actually appear in Godot's Output panel (`push_warning` uses `WARNING:` prefix) and caused false positives on normal text.

---

## v1.4.3 — 2026-03-04

**Patch release** — Comprehensive error/warning detection

### Improvements
- **`get_editor_errors`**: Now reads runtime errors from the debugger Errors tab (ScriptEditorDebugger), returned with `DEBUGGER:` prefix including stack traces. Previously only static analysis and Output panel errors were captured.

### Bug Fixes
- **`get_editor_errors`**: Fixed debugger Errors tab not being found because the tab name includes a count suffix (e.g. "Errors (1)") — now uses prefix matching.

---

## v1.4.2 — 2026-03-04

**Patch release** — Improved error detection in script editor

### Improvements
- **`get_editor_errors`**: Now reads GDScript analyzer errors and warnings from the script editor's error/warning panels (VSplitContainer RichTextLabels), in addition to the Output panel and CodeEdit line highlights. Catches static analysis messages like type mismatches and autoload name conflicts that were previously missed.

---

## v1.4.1 — 2026-03-02

**Patch release** — Bug fixes found during comprehensive tool audit

### Bug Fixes
- **`replay_recording`**: Fixed false crash recovery error (`_pending_command` flag not cleared for async replay loop)
- **`wait_for_node`**: Fixed false crash recovery error when polling for node appearance
- **`apply_particle_preset`**: Fixed editor crash in `gl_compatibility` renderer caused by immediate `GradientTexture1D` assignment — now uses `set_deferred` and reduced texture width

---

## v1.4.0 — 2026-03-01

**162 tools** across 23 categories (+15 new tools)

### New Tools
- **`move_to`** — Autopilot: automatically walk a character to target coordinates using pathfinding
- **`navigate_to`** — High-level navigation command for AI-driven movement
- **`find_nearby_nodes`** — Find nodes within a radius of a given position
- **`get_node_groups`** / **`set_node_groups`** — Read and write node group memberships
- **`find_nodes_in_group`** — Query all nodes belonging to a specific group
- **`get_output_log`** — Retrieve Godot's Output panel contents
- **`get_input_actions`** / **`set_input_action`** — Read and configure Input Map actions
- **`search_in_files`** — Full-text search across project files
- **`validate_script`** — Check GDScript for errors without running
- **`get_resource_preview`** — Get thumbnail previews of resources
- **`get_scene_exports`** — List exported variables in a scene's root script
- **`add_autoload`** / **`remove_autoload`** — Manage autoload singletons

### Bug Fixes & Improvements
- **Crash recovery**: `capture_frames` no longer triggers false crash recovery (`_pending_command` flag fix)
- **`capture_frames` node_data**: Optional per-frame property snapshots via `node_data` parameter
- **Debugger auto-continue**: Automatically presses Continue when runtime errors pause the debugger
- **`simulate_key` duration**: Now accepts fractional seconds (e.g., 0.3s) for precise movement
- **Command router fix**: All 8 command classes now properly registered (~47 tools were previously unreachable)

---

## v1.3.1 — 2026-02-27

**Patch release**

### Bug Fixes
- **`get_editor_errors`**: Now reads from Output panel and CodeEdit error gutter (previously returned empty results)
- **Tonemap enum**: Fixed environment tonemap mode enum name mapping

---

## v1.3.0 — 2026-02-26

**147 tools** across 23 categories (+63 new tools)

### New Tool Categories

#### AnimationTree & State Machine (8 tools)
- `create_animation_tree`, `get_animation_tree_structure`, `set_tree_parameter`
- `add_state_machine_state`, `remove_state_machine_state`
- `add_state_machine_transition`, `remove_state_machine_transition`
- `set_blend_tree_node`

#### Physics & Collision (6 tools)
- `setup_collision`, `setup_physics_body`, `get_collision_info`
- `get_physics_layers`, `set_physics_layers`, `add_raycast`

#### 3D Scene (6 tools)
- `add_mesh_instance`, `setup_lighting`, `set_material_3d`
- `setup_environment`, `setup_camera_3d`, `add_gridmap`

#### Particles (5 tools)
- `create_particles`, `set_particle_material`, `set_particle_color_gradient`
- `get_particle_info`, `apply_particle_preset` (8 built-in presets: fire, smoke, sparks, rain, snow, explosion, magic, dust)

#### Navigation (5 tools)
- `setup_navigation_region`, `bake_navigation_mesh`, `setup_navigation_agent`
- `set_navigation_layers`, `get_navigation_info`

#### Audio (6 tools)
- `get_audio_bus_layout`, `add_audio_bus`, `set_audio_bus`
- `add_audio_bus_effect`, `add_audio_player`, `get_audio_info`

#### Testing & QA (5 tools)
- `run_test_scenario`, `assert_node_state`, `assert_screen_text`
- `run_stress_test`, `get_test_report`

#### Project Analysis (6 tools)
- `find_unused_resources`, `analyze_signal_flow`, `analyze_scene_complexity`
- `detect_circular_dependencies`, `get_scene_dependencies`, `get_project_statistics`

### Expanded: Runtime Analysis
- `find_ui_elements`, `click_button_by_text`, `wait_for_node`
- Runtime tools expanded from 4 to 15 tools

### Other Additions
- `add_resource`, `create_resource`, `edit_resource`, `read_resource` — Resource management tools

---

## v1.2.0 — 2026-02-24

**84 tools** across 14 categories (+34 new tools)

### New Tool Categories

#### Animation (6 tools)
- `list_animations`, `create_animation`, `add_animation_track`
- `set_animation_keyframe`, `get_animation_info`, `remove_animation`

#### TileMap (6 tools)
- `tilemap_set_cell`, `tilemap_fill_rect`, `tilemap_get_cell`
- `tilemap_clear`, `tilemap_get_info`, `tilemap_get_used_cells`

#### Theme & UI (6 tools)
- `create_theme`, `set_theme_color`, `set_theme_constant`
- `set_theme_font_size`, `set_theme_stylebox`, `get_theme_info`

#### Profiling (2 tools)
- `get_performance_monitors`, `get_editor_performance`

#### Batch Operations & Refactoring (5 tools)
- `find_nodes_by_type`, `find_signal_connections`, `batch_set_property`
- `find_node_references`, `get_scene_dependencies`

#### Shader (6 tools)
- `create_shader`, `read_shader`, `edit_shader`
- `assign_shader_material`, `set_shader_param`, `get_shader_params`

#### Export (3 tools)
- `list_export_presets`, `export_project`, `get_export_info`

### Bug Fixes
- Fixed game IPC connection when project name changes
- Added `set_project_setting` tool for safe project.godot modifications via EditorSettings API
- Fixed script reload behavior

---

## v1.1.0 — 2026-02-23

**49 tools** across 8 categories (+16 new tools)

### New Tool Categories

#### Input Simulation (4 tools)
- `simulate_key`, `simulate_mouse_click`, `simulate_mouse_move`, `simulate_sequence`

#### Runtime Analysis (4 tools)
- `play_scene`, `stop_scene`, `get_game_scene_tree`, `get_game_screenshot`
- `execute_game_script`, `get_game_node_properties`, `set_game_node_property`
- `monitor_properties`, `capture_frames`

### Other
- Added `build-release.sh` for reproducible release packaging
- `start_recording` / `stop_recording` / `replay_recording` for input recording

---

## v1.0.0 — 2026-02-22

**~33 tools** across 6 categories — Initial release

### Tool Categories
- **Scene Management**: `create_scene`, `open_scene`, `save_scene`, `get_scene_tree`, `delete_scene`, `get_scene_file_content`, `add_scene_instance`
- **Node Operations**: `add_node`, `delete_node`, `rename_node`, `move_node`, `duplicate_node`, `update_property`, `get_node_properties`, `batch_get_properties`, `connect_signal`, `disconnect_signal`, `get_signals`
- **Script**: `create_script`, `read_script`, `edit_script`, `attach_script`, `list_scripts`, `find_nodes_by_script`, `find_script_references`, `get_open_scripts`
- **Editor**: `get_editor_screenshot`, `get_editor_errors`, `clear_output`, `execute_editor_script`, `reload_plugin`
- **Project**: `get_project_info`, `get_project_settings`, `get_filesystem_tree`, `search_files`
- **UI**: Anchor presets (`set_anchor_preset`)

### Architecture
- WebSocket-based communication between Godot editor plugin and MCP TypeScript server
- Supports Claude Code, Cursor, Windsurf, and any MCP-compatible AI coding tool
- Screenshot capture from both editor and game viewports
