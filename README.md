# godot-mcp-max

An [MCP](https://modelcontextprotocol.io) server for the Godot 4 editor: 210 tools that let an MCP client read, build, run, test, look at and export a Godot project through the live editor.
An editor addon (`addons/godot_mcp_max/`) runs a local, token-protected WebSocket server inside the editor; the MCP server (`server/`, Node.js) talks to it over stdio for the client.
The `headless` and `export` tools need no editor: the server starts a headless Godot itself.

## Requirements

- Godot 4.5 or newer (standard build; tested on 4.5-stable, 4.6-stable and 4.7.2-stable). A few features need 4.6 or 4.7: [Godot versions](docs/wiki/Install.md#godot-versions) lists them and what each tool does on an older Godot.
- Node.js 22 or newer.
- Optional: Godot's export templates (for `export_project` and `export_patch_pck`), and [GUT](https://github.com/bitwes/Gut) in `res://addons/gut` (for `run_gut_tests`).

## Quick start

```sh
npx -y https://github.com/mumudevx/godot-mcp-max/releases/download/v0.1.0/godot-mcp-max-0.1.0.tgz install /path/to/your/game    # copies and enables the addon, prints the client configuration
npx -y https://github.com/mumudevx/godot-mcp-max/releases/download/v0.1.0/godot-mcp-max-0.1.0.tgz doctor --project /path/to/your/game
```

The package is the tarball attached to each [GitHub release](https://github.com/mumudevx/godot-mcp-max/releases); `npx` downloads and runs it, so nothing is installed globally. To move to a newer release, change the version in the address (twice). From a clone instead: `cd server && npm ci && npm run build`, then `node server/dist/index.js install /path/to/your/game`.

Put the printed configuration into your MCP client, for example:

```json
{
  "mcpServers": {
    "godot": {
      "command": "npx",
      "args": ["-y", "https://github.com/mumudevx/godot-mcp-max/releases/download/v0.1.0/godot-mcp-max-0.1.0.tgz", "--project", "/path/to/your/game", "--profile", "2d"]
    }
  }
}
```

Then open the project in the Godot editor. Details, every `doctor` check and updating: [docs/wiki/Install.md](docs/wiki/Install.md).

## Set up with an AI agent

If you work with an AI coding agent that can run shell commands and edit its own MCP configuration, paste this prompt into it, with the path of your project:

```text
Set up the godot-mcp-max MCP server for my Godot project at /path/to/your/game.

1. Check the requirements: Node.js 22 or newer (`node --version`) and Godot 4.5 or newer (`godot --version`). If one is missing or too old, stop and tell me.
2. Run `npx -y https://github.com/mumudevx/godot-mcp-max/releases/download/v0.1.0/godot-mcp-max-0.1.0.tgz install /path/to/your/game`. It copies the addon into the project, enables the plugin and the game bridge autoload in project.godot, and prints an MCP client configuration. Do not edit project.godot by hand.
3. Add the printed configuration to this client's MCP server settings under the name "godot". Keep the default profile unless I ask for another one.
4. Run `npx -y https://github.com/mumudevx/godot-mcp-max/releases/download/v0.1.0/godot-mcp-max-0.1.0.tgz doctor --project /path/to/your/game` and show me every line that is not "ok".
5. Tell me to open the project in the Godot editor and to restart or reload this client so the new server is loaded. Do not start the editor yourself.
6. After I confirm, call `wait_for_editor`, then `get_project_info`, and tell me the Godot version and the project name you see.
```

The agent needs the editor open for most tools; only the `headless` and `export` tools work without it.

## Guide for agents

Rules worth giving an agent that uses this server, for example in its project instructions file. They are written to the agent:

```markdown
## Working with the Godot editor (godot-mcp-max)

- Start every session with `wait_for_editor`, then `get_project_info`. If the editor is not connected, ask the user to open the project; do not start an editor yourself.
- The session lists only part of the 210 tools. When no listed tool fits the task, call `find_tools` with words about the task (`{"query": "outline shader"}`), then `enable_toolsets` for the toolset it names. If the tool list does not refresh, run the tool through `call_tool {"name", "arguments"}`.
- Read before you write: `get_scene_tree` and `get_node_properties` for scenes, `read_script` for scripts. Node paths are relative to the scene root.
- Change scenes, nodes and resources with the tools, not by editing `.tscn` or `.tres` files as text: tool changes go through the editor's undo history and keep the open scene in step with the file.
- After every script change call `validate_script`; after every batch of changes call `get_editor_errors`. Fix what they report before going on.
- Prove that a change works by running it: `play_scene`, then `get_game_screenshot`, `get_game_scene_tree` or `assert_node_state`, then `get_output_log` for runtime errors, then `stop_scene`. A scene needs a camera for a useful screenshot.
- Look at your own visual work. After lighting, material, shader or effect changes take `get_editor_screenshot` or a `capture_*` picture and check it; `analyze_image` gives numbers (brightness, contrast, saturation) when a picture is hard to judge.
- Save with `save_scene` or `save_all` when a step is done, and say which scenes and files you changed.
- An error answer has `code`, `message` and `hint`. Read the hint: it usually names the fix, such as the valid values or the toolset to enable.
- For tests and exports with no editor open, use the `headless` and `export` toolsets (`run_headless_scene`, `run_gut_tests`, `export_project`).
```

## Toolsets and profiles

The tools are grouped into toolsets; a profile picks the toolsets a session starts with (`--profile`, or `GODOT_MCP_MAX_PROFILE`). The default is `minimal`: 70 tools, about 23k tokens. Four tools are listed in every session, so a client can reach the rest when it needs them: `find_tools` searches all 210 tools by what they do (`{"query": "outline shader"}`) and can turn their toolsets on, `list_toolsets` and `enable_toolsets` show and change the toolsets, and `call_tool` runs any tool by name, for clients that do not re-read the tool list. Sizes are the server's `tools/list` answer.

| Profile | Toolsets | Tools | About |
|---|---|---|---|
| `minimal` (default) | `core`, `scene`, `script`, `editor` | 70 | 23k tokens |
| `2d` | minimal + `runtime`, `input`, `animation`, `physics`, `tilemap`, `ui`, `vfx` | 141 | 66k tokens |
| `3d` | minimal + `runtime`, `input`, `animation`, `physics`, `visual`, `shader`, `lookdev`, `vfx` | 153 | 73k tokens |
| `ci` | `headless`, `export`, `testing`, `analysis` | 23 | 10k tokens |
| `full` | all 22 | 210 | 102k tokens |

| Toolset | Tools | What it covers | Profiles |
|---|---|---|---|
| `core` | 17 | Connection, project info and settings, files, autoloads, the input map, the toolset switches and the tool search. | minimal, 2d, 3d, full |
| `scene` | 27 | Scenes and nodes: read, create, open, save, play and stop scenes; add, edit, move and wire nodes. | minimal, 2d, 3d, full |
| `script` | 11 | GDScript files: read, write, edit, attach, check and lint; the class reference; script editor tabs. | minimal, 2d, 3d, full |
| `editor` | 15 | The editor itself: logs and errors, editor scripts, saving, reloading, dialogs, docks, camera, screenshots. | minimal, 2d, 3d, full |
| `runtime` | 21 | The running game: its node tree and properties, game scripts, performance, pictures, UI and world helpers. | 2d, 3d, full |
| `resource` | 5 | Resource files: read, create, edit, preview and wait for imports. | full |
| `shader` | 6 | Shader files and shader materials: create, read, edit, assign, set and get parameters. | 3d, full |
| `visual` | 13 | 3D scene helpers (meshes, materials, lights, environment, camera, GridMap) and particles. | 3d, full |
| `input` | 8 | Simulated keys, mouse and actions in the running game; recording and replaying input. | 2d, 3d, full |
| `testing` | 5 | Assertions, scripted playtests, stress tests and test reports against the running game. | ci, full |
| `animation` | 15 | AnimationPlayer animations and tracks, AnimationTree state machines and blend trees, skeleton IK. | 2d, 3d, full |
| `physics` | 6 | Collision shapes, physics layers, ray casts, body types and contacts. | 2d, 3d, full |
| `navigation` | 5 | Navigation regions, baking, agents, layers and paths. | full |
| `audio` | 6 | The audio bus layout, bus effects and audio players. | full |
| `tilemap` | 7 | TileMapLayer cells and TileSets made from a PNG. | 2d, full |
| `ui` | 8 | Themes, control layout and an on-screen joystick. | 2d, full |
| `batch` | 7 | Finding and changing many nodes, references and dependencies, edits across scene files. | full |
| `analysis` | 6 | Read-only project analysis: unused files, signal flow, complexity, references, cycles, statistics. | ci, full |
| `headless` | 4 | Scenes, GDScript and GUT tests in a headless Godot the server starts; no editor needed. | ci, full |
| `export` | 4 | Export presets, release, debug, pack and patch exports; no editor needed. | ci, full |
| `lookdev` | 8 | Look development: view sets, turntables, effects over time, comparisons, image measurements, light rigs. | 3d, full |
| `vfx` | 6 | The shader and effect library: shader templates, post effects and ready effects built as scenes. | 2d, 3d, full |

More: [docs/wiki/Toolsets.md](docs/wiki/Toolsets.md).

## Status

Milestones M0 (foundation), M1 (M1a project read tools, M1b project write tools, M1c scene tools, M1d node tools), M2a (script tools and editor logs), M2b (editor tools), M3 (the running game), M4a (resources and shaders), M4b (3D scene helpers and particles), M5a (input simulation, the input map, values and signals over time) M5b (playtesting: input recording and replay, UI and world helpers, assertions, scripted playtests, stress tests, reports) M6a (animation: AnimationPlayer animations, AnimationTree state machines and blend trees, skeleton IK), M6b (physics, navigation and audio: collision shapes, layers, body types, navigation regions and agents, the audio bus layout and players) M7a (TileMap and UI: TileSets from a PNG, painting and reading tilemap cells, themes, control layout and an on-screen joystick) M7b (batch editing, refactoring and project analysis: finding nodes and references, changing many nodes or scene files at once, unused files, signal flow, cycles, statistics) M8 (without an editor: headless scene, script and GUT test runs, export presets, release, debug, pack and patch exports), M9a (look development: rendering what the game draws from several views, over time and before and after, measuring images, checking shaders, light rigs and look presets), M9b (a shader and effect library: shader templates, full-screen post effects and ready effects built as scenes) M9c (polish and packaging: toolset profiles, `install` and `doctor`, the npm package) and M9d (minimal by default, with tool search: `find_tools` and `call_tool`). Two hundred and ten tools are available. In the `core` toolset:

| Tool | What it does |
|---|---|
| `wait_for_editor` | Waits until the editor for the project is open and reachable; returns its versions and project path. |
| `get_project_info` | Returns the project's name, version, Godot version, main scene, features, display settings, autoloads and enabled plugins. |
| `get_filesystem_tree` | Lists folders and files as a tree, with the resource type of each file. |
| `search_files` | Finds files by path: substring, glob or fuzzy, filtered by resource type or extension. |
| `search_in_files` | Finds text or a regular expression in project files, with line, column and context. |
| `get_project_settings` | Reads project settings with their types and engine defaults. |
| `uid_to_project_path` | Resolves a `uid://` to its `res://` path. |
| `project_path_to_uid` | Returns the `uid://` of a file. |
| `set_project_setting` | Changes or resets one project setting; saved to `project.godot` and shown in the editor without a restart. |
| `add_autoload` | Registers a script or scene as an autoload; the editor and scripts see it without a restart. |
| `remove_autoload` | Removes an autoload. |
| `get_input_actions` | Lists the input map: actions with deadzones and events, in the project or the running game. |
| `set_input_action` | Creates, changes or removes an input action; saved at once, shown in the Input Map tab and sent to running games. |
| `list_toolsets` | Lists the toolsets with their purpose and tool count, which are on in this session, and the profiles. Always listed. |
| `enable_toolsets` | Turns toolsets on or off, or switches to a profile, for this session; the client is told the tool list changed. Always listed. |
| `find_tools` | Searches every tool, listed or not, by what it does or by part of its name, ranked without a model; can turn the toolsets of what it finds on and give their input schemas. Always listed. |
| `call_tool` | Runs any tool by name, turning its toolset on first, with the tool's own validation and result. Always listed. |

In the `scene` toolset:

| Tool | What it does |
|---|---|
| `get_scene_tree` | Returns the node tree of an open scene, including unsaved changes. |
| `get_scene_file_content` | Returns the text of a `.tscn` file as it is on disk. |
| `get_scene_exports` | Lists the `@export` variables of every scripted node in a scene file, with values and defaults. |
| `create_scene` | Creates and saves a new scene or inherited scene, and opens it. |
| `open_scene` | Opens a scene in the editor, or switches to its tab. |
| `save_scene` | Saves an open scene, or saves it under a new path. |
| `add_scene_instance` | Adds an instance of a scene file to the edited scene, as one undo step. |
| `delete_scene` | Deletes a scene file, by default to the system trash; refuses the main scene and scenes others depend on unless forced. |
| `play_scene` | Runs the main, the current or a given scene from the editor and reports how the game started. |
| `stop_scene` | Stops the game started from the editor. |
| `add_node` | Creates a node of an engine class or a `class_name` script class, with properties. |
| `delete_node` | Deletes a node and its descendants; undo restores groups, connections and position. |
| `duplicate_node` | Copies a node with its descendants, as the editor's Duplicate does. |
| `move_node` | Reparents or reorders a node, keeping its global transform; fixes NodePaths and animation tracks that point at it. |
| `rename_node` | Renames a node, with the editor's name rules; fixes references like `move_node`. |
| `update_property` | Sets one or several properties in one undo step, also inside vectors and built-in resources. |
| `get_node_properties` | Reads properties as the Inspector shows them, with defaults, categories and enum options. |
| `add_resource` | Creates a resource (shape, mesh, material, ...) on a property, or assigns a resource file. |
| `set_anchor_preset` | Applies a layout preset to a Control. |
| `connect_signal` | Connects a signal to a method with flags, binds and unbinds; saved with the scene. |
| `disconnect_signal` | Removes a saved signal connection. |
| `get_node_groups` | Lists a node's groups and whether each comes from the scene, an instance or a base scene. |
| `set_node_groups` | Replaces, adds or removes a node's groups. |
| `find_nodes_in_group` | Lists the nodes of the scene in a group. |
| `get_editor_selection` | Returns the nodes selected in the Scene dock. |
| `select_nodes` | Selects nodes and shows one in the Inspector. |
| `clear_editor_selection` | Deselects every node. |

In the `script` toolset:

| Tool | What it does |
|---|---|
| `list_scripts` | Lists the GDScript files of a folder with `class_name`, base class, `@tool` and line count. |
| `read_script` | Returns lines of a script as they are on disk, with a revision hash. |
| `create_script` | Writes a new script; its UID and `class_name` are usable at once; reports errors and warnings. |
| `edit_script` | Changes a script by exact text replacements, line ranges or whole content, all or nothing, keeping line endings; open script tabs follow. |
| `attach_script` | Sets or removes the script of a node, as one undo step that restores the old script's values. |
| `validate_script` | Checks that a script compiles, with line and column of each error. |
| `lint_gdscript` | Errors, warnings (following the project's warning settings) and indentation of a file or of unsaved text. |
| `get_class_reference` | Methods, properties, signals, constants, enums and theme items of an engine, built-in or project class, with the editor version's descriptions. |
| `get_open_scripts` | Lists the script editor's tabs and which have unsaved edits. |
| `close_script` | Closes a script tab, refusing unsaved edits unless told to drop them (Godot 4.7). |
| `reload_open_scripts` | Makes open tabs show their files as they are on disk, keeping tabs with unsaved edits, without dialogs (Godot 4.7). |

In the `editor` toolset:

| Tool | What it does |
|---|---|
| `get_output_log` | Reads the editor's log and the running game's output, with a cursor, kind, source and text filters. |
| `get_editor_errors` | Errors and warnings of the editor and the game with script file, line and stack; identical ones folded. |
| `clear_output` | Clears the log the tools read and the editor's Output panel. |
| `execute_editor_script` | Runs GDScript inside the editor: the escape hatch, with the editor's full rights and no undo unless the code uses it. |
| `get_signals` | A node's signals with arguments, declaring class and connections. |
| `get_unsaved_state` | Which open scenes and script buffers have unsaved changes. |
| `save_all` | Saves every unsaved scene and script buffer without dialogs; never-saved scenes are listed. |
| `reload_project` | Rescans and reloads files changed on disk, or restarts the editor (same command line) and waits for it. |
| `reload_plugin` | Disables and enables this plugin so changed plugin code runs, after checking it compiles. |
| `set_auto_dismiss` | Closes blocking editor dialogs as they appear and records them. |
| `show_editor_dock` | Brings a main screen, dock or bottom panel to the front. |
| `get_editor_camera` | Reads the 3D or 2D editor view. |
| `set_editor_camera` | Moves the 3D or 2D editor view with the editor's own navigation. |
| `get_editor_screenshot` | Screenshot of the editor window, the 3D view or the 2D view, as an image. Needs a windowed editor. |
| `compare_screenshots` | Pixel comparison of two images with changed ratio, bounding box, regions and a diff image. |

In the `runtime` toolset, for the game the editor runs (see [docs/wiki/Runtime.md](docs/wiki/Runtime.md)):

| Tool | What it does |
|---|---|
| `get_game_scene_tree` | The running game's live node tree, with filters by type and group. |
| `get_game_node_properties` | A node's current property values in the game, script variables included. |
| `batch_get_properties` | Properties of up to 100 nodes, read in the same frame. |
| `set_game_node_property` | Changes a property in the running game (not saved). |
| `execute_game_script` | Runs GDScript inside the running game; runtime errors are reported and the game is resumed. |
| `wait_for_node` | Waits until a node exists, is gone, or has a property value. |
| `find_nodes_by_script` | Nodes that use a script or a script class, subclasses included. |
| `get_autoload` | The autoloads as the game has them, or one autoload's properties. |
| `get_performance_monitors` | The game's Performance monitors, once or over several frames. |
| `get_editor_performance` | The editor's own Performance monitors. |
| `get_game_screenshot` | Screenshot of the running game, as an image. Needs a windowed game. |
| `capture_frames` | A few frames of the running game, a set number of frames apart, as images. Needs a windowed game. |
| `record_frames` | Records the running game to numbered PNG files. Needs a windowed game. |
| `monitor_properties` | Samples node properties every frame for a time, with first, last, changes, min and max. |
| `watch_signals` | Records signal emissions with their arguments, until a time, a signal or a count. |
| `set_game_speed` | Changes the time scale, pauses the tree or changes the physics rate; `reset` restores. |
| `find_ui_elements` | Lists the controls a player can see and use, with text, rectangle, visibility, on-screen, covered, disabled and focus state, values and items (also in popups, windows and SubViewports, and Label3D). |
| `click_button_by_text` | Finds a visible button, tab or list item by its text and clicks it through the real input path; refuses a disabled, covered or off-screen match. |
| `find_nearby_nodes` | Nodes within a radius of a node or position, nearest first, in 2D or 3D, with type and group filters. |
| `navigate_to` | Walks a character to a position or node with simulated movement input, around obstacles along the navigation path or straight; reports arrived, stuck, timeout or unreachable. |
| `move_to` | Teleports a node (a test set-up shortcut, with a physics reset) or walks it there with input. |

In the `input` toolset, simulated input in the game the editor runs (see [docs/wiki/Input.md](docs/wiki/Input.md)). Events go through `Input.parse_input_event`, so polling and input callbacks both see them; positions are viewport coordinates, converted for every stretch mode and window size; the real mouse pointer and keyboard are never touched:

| Tool | What it does |
|---|---|
| `simulate_key` | Taps, presses or releases a key or a combination such as `Shift+A`, or types text into the focused control. |
| `simulate_mouse_click` | Clicks at a position or on a node (Control, 2D through its camera, 3D through the current camera); double, right, wheel, press, release. |
| `simulate_mouse_move` | Moves the pointer to a position or node, glides, drags with buttons held, or moves by a relative amount for mouse-look. |
| `simulate_action` | Presses or taps an input map action with a strength. |
| `simulate_sequence` | Runs up to 500 steps (keys, clicks, moves, actions, waits, waits for nodes, screenshots) inside the game with frame-exact timing. |
| `start_recording` | Records every input event the game receives (simulated and real), with frame, physics tick and time. |
| `stop_recording` | Ends the recording and returns it inline or writes it to a JSON file. |
| `replay_recording` | Replays a recording on physics ticks (default), frames or wall time, at a speed, with checkpoints. |

Held inputs are released by `release_all`, when the game stops, and when the plugin is disabled or its last client disconnects.

In the `testing` toolset, assertions and playtests in the game the editor runs (see [docs/wiki/Testing.md](docs/wiki/Testing.md)):

| Tool | What it does |
|---|---|
| `assert_node_state` | Checks a node's properties (equals, ranges, approximate, regex, exists), groups and visibility; a failure is a result with expected and actual. |
| `assert_screen_text` | Checks that a text is (or is not) on screen, from the game's UI, without OCR. |
| `run_test_scenario` | Runs a scripted playtest of up to 500 steps (input, clicks by text, navigation, assertions, screenshots) and stores the result. |
| `run_stress_test` | Runs the game under random input and spawned instances and measures frame times, memory, nodes and orphans against a budget. |
| `get_test_report` | Reports the scenarios and stress tests of the editor session as JSON, Markdown or JUnit XML. |

In the `resource` toolset (see [docs/wiki/Resource.md](docs/wiki/Resource.md)):

| Tool | What it does |
|---|---|
| `read_resource` | Properties and sub-resources of a resource file, the files that use it, and whether the editor holds unsaved changes. |
| `create_resource` | Creates a `.tres` or `.res` of an engine class or a project `class_name`, with initial values. |
| `edit_resource` | Changes properties of a resource file (nested built-in sub-resources too) as one undo step; open scenes using it follow. |
| `get_resource_preview` | The editor's thumbnail of a material, mesh, texture or other resource, as an image. Needs a windowed editor. |
| `wait_for_import` | Waits until copied-in assets are imported and reports each one as imported, failed or pending. |

In the `shader` toolset (see [docs/wiki/Shader.md](docs/wiki/Shader.md)):

| Tool | What it does |
|---|---|
| `create_shader` | Writes a shader from text or one of 21 templates, and compiles it: errors with lines, uniforms. |
| `read_shader` | Lines of a shader or include, its includes, compile errors and uniforms with types, hints and defaults. |
| `edit_shader` | Changes a shader like `edit_script`; materials in open scenes show the new code at once. |
| `assign_shader_material` | Gives a node a `ShaderMaterial` with a shader (type checked against the slot), optionally with values; one undo step. |
| `set_shader_param` | Sets uniforms in the editor (undoable) or, with `game: true`, in the running game. |
| `get_shader_params` | The uniforms of a material with their current values, in the editor or the game. |

In the `visual` toolset (see [docs/wiki/Visual.md](docs/wiki/Visual.md)):

| Tool | What it does |
|---|---|
| `add_mesh_instance` | Adds a mesh (a primitive or a mesh file) with a new or file material and static collision; one undo step. |
| `set_material_3d` | Edits or creates the `StandardMaterial3D` of a mesh with friendly keys, or assigns a material file. |
| `setup_lighting` | Lights a scene from a preset (sunny day, sunset, night, studio, ...) and overrides; calling twice gives the same scene. |
| `setup_environment` | Sets sky, ambient light, tonemap and effects of the scene's `WorldEnvironment` from a preset and grouped overrides; warns about features the renderer ignores. |
| `setup_camera_3d` | Creates or updates a `Camera3D`, aimed at a point or copied from the editor view. |
| `add_gridmap` | Creates a `GridMap` and paints cells and boxes by item name or id, with orientations. |
| `get_gridmap_info` | A `GridMap`'s items with use counts, bounds and cells. |
| `focus_node` | Selects a node and moves the 2D or 3D editor view so the node fills it. |
| `create_particles` | Adds a GPU or CPU, 3D or 2D particle system that shows soft, coloured particles at once, optionally from one of ten presets. |
| `set_particle_material` | Changes particle settings with the same friendly keys for all four particle classes, the draw setup (shapes such as soft or glow), or a particles shader; grows the visibility bounds to fit. |
| `set_particle_color_gradient` | Sets the colour ramp over lifetime or the initial colour ramp, with alpha fades. |
| `apply_particle_preset` | Turns a particle system into a preset (fire, smoke, sparks, explosion, rain, snow, ...), scaled and tinted. |
| `get_particle_info` | Settings, ramps, draw setup, bounds and the Scene dock's configuration warnings of a particle system. |

In the `animation` toolset (see [docs/wiki/Animation.md](docs/wiki/Animation.md)):

| Tool | What it does |
|---|---|
| `list_animations` | The AnimationPlayers of a scene with their libraries and animations; imported ones marked read-only. |
| `create_animation` | A new animation with all its tracks and keys in one undo step; overwrite, copy, autoplay, or create the player too. |
| `add_animation_track` | A value, 3D, blend shape, method, bezier, audio or animation track, checked against its node and property. |
| `set_animation_keyframe` | Inserts, replaces or removes keys by time, clears a track, changes length, loop and step. |
| `get_animation_info` | Settings, tracks, keys, interpolated values at a time and problems (missing nodes, keys after the end). |
| `remove_animation` | Removes an animation, a track or a library, and reports the trees and tracks that still use it. |
| `create_animation_tree` | An AnimationTree for a player, with a whole state machine (states, transitions, conditions) in one call. |
| `get_animation_tree_structure` | A tree's graph, parameters and problems, or the running game's current states. |
| `add_state_machine_state` | Adds an animation, nested machine, blend tree or blend space state. |
| `remove_state_machine_state` | Removes a state with its transitions. |
| `add_state_machine_transition` | Adds or updates a transition with switch mode, conditions, expression and crossfade. |
| `remove_state_machine_transition` | Removes a transition, both ways if wanted. |
| `set_blend_tree_node` | Adds, changes, replaces or removes a blend tree node and its connections, refusing cycles. |
| `set_tree_parameter` | Sets tree parameters in the editor (undoable) or the running game, with state machine travel. |
| `setup_ik_modifier` | Adds an IK or look-at modifier under a Skeleton3D with its bones, target and pole. |

In the `physics` toolset (see [docs/wiki/Physics.md](docs/wiki/Physics.md)):

| Tool | What it does |
|---|---|
| `setup_collision` | Adds or replaces a collision shape fitted to what the body shows (meshes, CSG, sprites, polygons, controls), with its scale. |
| `set_physics_layers` | Sets the layer and mask of nodes by number or name, and names layers in the project settings. |
| `get_physics_layers` | The named layers, which nodes are on each and which scan it, and layers nothing scans. |
| `add_raycast` | Adds a RayCast or ShapeCast, 2D or 3D, with its target, mask and exceptions. |
| `setup_physics_body` | Turns a node into a static, rigid, character, animatable body or area, keeping children, script, groups, connections and shared properties; sets body settings. |
| `get_collision_info` | Layers, masks, shapes and the Scene dock's warnings of the bodies of a scene, or the running game's contacts, overlaps and ray hits. |

In the `navigation` toolset (see [docs/wiki/Navigation.md](docs/wiki/Navigation.md)):

| Tool | What it does |
|---|---|
| `setup_navigation_region` | Adds or updates a 2D or 3D navigation region with what it bakes from and its agent settings. |
| `bake_navigation_mesh` | Bakes one or every region with a timeout; one undo step; reports polygons, bounds and why a bake made nothing. |
| `setup_navigation_agent` | Adds a navigation agent to a body with its radius, speed and distances, and says how the parent's script moves it. |
| `set_navigation_layers` | Sets the navigation layers of regions, agents and links by number or name. |
| `get_navigation_info` | Regions, agents, links and problems in the editor, or maps, agents and a path between two points in the running game. |

In the `audio` toolset (see [docs/wiki/Audio.md](docs/wiki/Audio.md)):

| Tool | What it does |
|---|---|
| `get_audio_bus_layout` | The buses with their volume, sends and effects, which players use each, and players on buses that do not exist. |
| `add_audio_bus` | Adds a bus with volume, send and effects; the layout file is saved and the change is undoable. |
| `set_audio_bus` | Renames (moving players of open scenes with it), moves, removes or changes a bus and its effects. |
| `add_audio_bus_effect` | Adds an effect by short name or class, with presets for reverb, delay, compressor and limiter. |
| `add_audio_player` | Adds a 2D, 3D or plain audio player with a stream, a randomizer or a playlist, on a bus. |
| `get_audio_info` | The players and listeners of a scene with their problems, or what plays in the running game with bus levels. |

In the `tilemap` toolset (see [docs/wiki/TileMap.md](docs/wiki/TileMap.md)):

| Tool | What it does |
|---|---|
| `tilemap_setup_tileset` | Makes or edits a TileSet: atlas tiles cut from a PNG, full-cell collision, terrain sets and custom data; built into the scene or saved as a file. |
| `tilemap_set_cell` | Sets or erases one cell or up to 10000, including terrain painting that fits the neighbours. |
| `tilemap_fill_rect` | Fills a rectangle or its outline with one tile, a pattern, random tiles by weight or a terrain. |
| `tilemap_get_cell` | Reads cells (tile, terrain, custom data, collision) or the cell at a position. |
| `tilemap_clear` | Erases a rectangle or the cells of one tile; the whole layer only with confirm. |
| `tilemap_get_info` | A layer and its TileSet: sources, tiles, terrains, physics and data layers, and problems such as stale cells. |
| `tilemap_get_used_cells` | The painted cells as a list or as a text picture of the map. |

In the `ui` toolset (see [docs/wiki/UI.md](docs/wiki/UI.md)):

| Tool | What it does |
|---|---|
| `create_theme` | Writes a theme, optionally from the dark or light preset, with items and type variations; assigns it to a control or the project. |
| `set_theme_color` | Sets colours on a theme file (saved, undoable, shown in open scenes at once) or as a control's override. |
| `set_theme_constant` | Sets constants (separations, margins, outline size) the same way. |
| `set_theme_font_size` | Sets font sizes the same way. |
| `set_theme_stylebox` | Sets flat, texture, line or empty styleboxes, saved ones or copies with changes, for several states at once. |
| `get_theme_info` | What a theme defines, or which value a control uses and where it comes from. |
| `setup_control` | Sets a control's layout preset, size, size flags, focus neighbours, theme, overrides and container settings in one undo step. |
| `add_virtual_joystick` | Adds an on-screen joystick that presses input actions: the engine's VirtualJoystick or a script one that also takes the mouse. |

In the `batch` toolset (see [docs/wiki/Batch.md](docs/wiki/Batch.md)):

| Tool | What it does |
|---|---|
| `find_nodes_by_type` | Finds nodes of a class or script class in the open scene, another scene or every scene file, filtered by subtree, group, script and property conditions. |
| `find_signal_connections` | Lists saved signal connections and `connect()` calls in scripts, with connections to missing methods or signals. |
| `batch_set_property` | Sets, scales or offsets properties on many nodes of a scene (a list or a selector) in one undo step, with a dry run. |
| `batch_add_nodes` | Adds a tree of nodes, or a generated row, grid or circle of copies, in one undo step. |
| `find_node_references` | Lists what refers to a node (NodePaths, animation tracks, connections, script paths, other scenes) before deleting or renaming it. |
| `get_scene_dependencies` | Lists every file a scene, resource or script depends on (or that depends on it), with missing files. |
| `cross_scene_set_property` | Sets a property on matching nodes in many scene files, planned first, editing only the property lines. |

In the `analysis` toolset (see [docs/wiki/Analysis.md](docs/wiki/Analysis.md)):

| Tool | What it does |
|---|---|
| `find_unused_resources` | Lists the files nothing in the project reaches, with the roots it started from. |
| `analyze_signal_flow` | Shows each signal from its emitters to its handlers, with problems and an optional Mermaid chart. |
| `analyze_scene_complexity` | Measures a scene (or ranks all) and points out deep trees, heavy built-in data, shadowed lights and more. |
| `find_script_references` | Lists what uses a script or one of its members. |
| `detect_circular_dependencies` | Finds scene, script and resource cycles. |
| `get_project_statistics` | Summarises files, scenes, scripts, assets, autoloads, input actions, addons and key settings. |

These tools read scene and script files as text: nothing is loaded, compiled or run, and paths built at run time are not seen.

In the `headless` toolset, Godot runs the server starts itself, with no editor needed (see [docs/wiki/Headless.md](docs/wiki/Headless.md)):

| Tool | What it does |
|---|---|
| `get_godot_executable` | Finds the Godot executable the tools use, its version and where its export templates go. |
| `run_headless_scene` | Runs a scene for some frames or seconds of game time; output, parsed errors and property values. |
| `run_headless_script` | Runs a GDScript body (or a SceneTree script) on the project and returns its value, with errors on lines of the code. |
| `run_gut_tests` | Runs the project's GUT tests and returns passing, failing, pending and risky tests with lines. |

In the `export` toolset, also with no editor needed (see [docs/wiki/Export.md](docs/wiki/Export.md)):

| Tool | What it does |
|---|---|
| `list_export_presets` | Lists the presets of `export_presets.cfg` with what keeps each from exporting. |
| `get_export_info` | Shows Godot, the export templates and one preset in detail; credentials are never returned. |
| `export_project` | Exports a release or debug build, or a pack (`.pck` / `.zip`) that needs no templates; checks the output file. |
| `export_patch_pck` | Exports a `.pck` with only the files that changed since earlier packs. |

In the `lookdev` toolset, seeing and changing how a 3D scene looks (see [docs/wiki/Lookdev.md](docs/wiki/Lookdev.md)). The captures render off screen in a windowed editor as the game draws the scene (no grid, gizmos or editor preview light), and leave the scene, the selection, the editor camera and the undo history as they were:

| Tool | What it does |
|---|---|
| `capture_view_set` | Renders a node from several named or custom views as one labelled sheet or separate images, in the scene's light or a neutral studio. |
| `capture_turntable` | Frames all round a node, turning the camera or the light. |
| `capture_time_sequence` | Particles and animations at chosen times after a restart, deterministic, in the editor or the running game. |
| `capture_comparison` | Before and after (files, captures, or a stored mark rendered again with the same camera) side by side, as a difference or split, with the share of changed pixels and where. |
| `analyze_image` | Luminance, clipping, contrast, colours, a brightness grid, sharpness and noise of an image or a capture, with findings and their thresholds. |
| `validate_shader` | Compiles a shader, material or inline code without the shader editor (headless too): errors with lines and included files, unused declarations, uniforms, varyings, functions. |
| `setup_light_rig` | Adds a three-point, studio, outdoor, rim or moonlight rig placed and scaled around a node; one undo step. |
| `apply_look_preset` | Applies one of seven looks (environment and sun) at a strength, skipping and naming what the renderer cannot draw; one undo step. |

In the `vfx` toolset, a library of shaders and effects (see [docs/wiki/VFX.md](docs/wiki/VFX.md)). What it writes into the project is plain Godot content (commented shaders, effect scenes with a small controller script, textures made by code) that needs nothing from the addon when the game runs:

| Tool | What it does |
|---|---|
| `list_shader_templates` | Lists 38 shader templates (surfaces, stylized, effects, water, 2D sprites, post effects) with their parameters and renderer support; no editor needed. |
| `create_shader_from_template` | Writes a template as a `.gdshader`, optionally with a material saved or put on a node (override, overlay, next pass, a surface, a 2D node); one undo step. |
| `add_post_process` | Adds vignette, chromatic aberration, film grain, pixelate, color grade, CRT, blur, edge outline or underwater to one ordered full-screen stack; one undo step. |
| `list_vfx_recipes` | Lists 28 effect recipes (impacts, fire, magic, weather, ambience, 2D) with their parts and parameters; no editor needed. |
| `create_vfx` | Builds a recipe as its own scene with a controller (`play()`, `finished`, auto-free) and places it, replacing what the renderer cannot draw; one undo step. |
| `set_vfx_params` | Changes an effect's size, colour, brightness, duration or particle count across all its layers, keeping values changed by hand. |

Values that are not plain JSON (vectors, colors, resources, nodes) use a documented [value encoding](docs/wiki/Values.md), in results and in the values tools accept; `{"$new": "Class", "properties": {...}}` creates a new resource wherever a resource is accepted.

The full plan is in [docs/PLAN.md](docs/PLAN.md); the per-tool tracker is [docs/TOOLS.md](docs/TOOLS.md). Tool documentation lives in [docs/wiki](docs/wiki/Home.md). Changes are in [CHANGELOG.md](CHANGELOG.md); the release steps (none run yet) in [docs/RELEASING.md](docs/RELEASING.md).

## Install

`godot-mcp-max install <project>` does both steps below for you (see [Quick start](#quick-start)); this section is what it does, and how to do it by hand.

### 1. The editor plugin

Copy `addons/godot_mcp_max` into your project's `addons/` folder, open the project in Godot, and enable **Godot MCP Max** under Project > Project Settings > Plugins. (`install` copies the addon that comes with the server and enables the plugin with a minimal edit of `project.godot`, with the editor closed.)

On start the Godot output shows a line like:

```
[godot-mcp-max] Listening on 127.0.0.1:6570 (plugin 0.1.0).
```

and the plugin writes `<project>/.godot/mcp_max/endpoint.json` with the port and token. The port is chosen automatically from 6570 to 6589; set the project setting `godot_mcp_max/port` (integer) to pin one.

#### The game bridge autoload

Enabling the plugin also adds an autoload, `GodotMcpMaxBridge` (`res://addons/godot_mcp_max/runtime/game_bridge.gd`), and saves `project.godot`; disabling the plugin removes it. The runtime tools talk to the game through it, over the editor's debugger connection. In a game started without the editor's debugger, such as an exported build, it does nothing: no nodes, no processing, nothing else of the addon is loaded. If the plugin was enabled before the bridge existed, call the `reload_plugin` tool (or disable and enable the plugin) once to add it.

To keep the addon out of an export, either leave it in (it is inert), or exclude everything but the bridge script in the export preset's Resources tab ("Filters to exclude files/folders"):

```
addons/godot_mcp_max/commands/*, addons/godot_mcp_max/core/*, addons/godot_mcp_max/headless/*, addons/godot_mcp_max/plugin.gd, addons/godot_mcp_max/runtime/game_commands.gd, addons/godot_mcp_max/runtime/game_exec.gd, addons/godot_mcp_max/runtime/game_capture.gd, addons/godot_mcp_max/runtime/game_logger.gd, addons/godot_mcp_max/runtime/performance_monitors.gd
```

or disable the plugin before exporting. Excluding the whole folder while the autoload is registered makes the exported game log a missing-script error at startup (it still runs). Details: [docs/wiki/Runtime.md](docs/wiki/Runtime.md#keeping-the-addon-out-of-an-export).

### 2. The MCP server

From a release: `npx -y https://github.com/mumudevx/godot-mcp-max/releases/download/v0.1.0/godot-mcp-max-0.1.0.tgz`. From a clone:

```sh
cd server
npm ci
npm run build    # compiles to dist/ and copies ../addons/godot_mcp_max into server/addons/ for install and the package
```

Register it with your MCP client as a stdio server. Most clients take a JSON entry like this:

```json
{
  "mcpServers": {
    "godot": {
      "command": "node",
      "args": ["/absolute/path/to/godot-mcp-max/server/dist/index.js", "--project", "/absolute/path/to/your/game"]
    }
  }
}
```

`--project` may be left out if the client starts the server inside the project folder (the server walks up to the first folder with a `project.godot`), or if `GODOT_PROJECT` is set.

### Server options

| Option / variable | Meaning |
|---|---|
| `--project <dir>` / `GODOT_PROJECT` | Project folder, or the path to its `project.godot`. |
| `--profile <name>` / `GODOT_MCP_MAX_PROFILE` | The toolsets a session starts with: `minimal`, `2d`, `3d`, `ci` or `full`. Default: `full`. See [Toolsets](docs/wiki/Toolsets.md). |
| `--toolsets a,b` / `GODOT_MCP_MAX_TOOLSETS` | Alone: list only these toolsets. With a profile: these toolsets in addition to the profile's. |
| `GODOT_MCP_MAX_INCLUDE_WIP=1` | Also register tools that are still in progress. |
| `GODOT_MCP_MAX_TIMEOUT_MS` | Default timeout for one editor request (30000). |
| `--godot <path>` / `GODOT_BIN` or `GODOT` | The Godot executable the `headless` and `export` tools run. Default: the connected editor's own executable, then `godot` on `PATH`, then the usual install places. |

Subcommands: `godot-mcp-max install <project> [--force] [--no-enable]` and `godot-mcp-max doctor [--project <dir>] [--godot <path>]` ([docs/wiki/Install.md](docs/wiki/Install.md)); `--help` and `--version`.

The server writes nothing but MCP messages to stdout; diagnostics go to stderr.

### Without an editor

The `headless` and `export` tools do not use the editor. With no editor open (or in CI) they still work: the server starts Godot with `--headless` on the project, waits for it, and returns its output and results. Every other tool answers that no editor is connected. The `ci` profile lists these tools with `testing` and `analysis` (which need an editor or a game):

```sh
node server/dist/index.js --project /path/to/game --godot /path/to/godot --profile ci
```

Runs are stopped by process id at their timeout and when the server stops; a Godot you started yourself is never touched. Beside an open editor a run does not touch the editor's endpoint file or its open scenes, and the editor is asked to rescan when a run wrote files into the project. Details: [docs/wiki/Headless.md](docs/wiki/Headless.md).

## How it connects

See [docs/wiki/Connection.md](docs/wiki/Connection.md) for project discovery, the endpoint file, the token handshake, timeouts and every connection error with its fix.

## Development

Layout:

```
addons/godot_mcp_max/      editor plugin
server/src/                MCP server
server/test/unit/          unit tests against an in-process fake editor
server/test/integration/   tests against a real headless Godot editor
server/test/e2e/           an MCP client over stdio against the built server and a real editor
test/fixtures/project/     the Godot project the tests use
test/fixtures/scenes/      scenes and scripts the scene tests add to it
test/fixtures/nodes/       scenes, scripts and resources the node tests add to it
test/fixtures/scripts/     scripts and scenes the script and log tests add to it
test/fixtures/runtime/     the game the runtime tests run
server/scripts/            build steps (copy-addon.mjs) and the GUT download
docs/                      analysis, plan, tool tracker, wiki, releasing
.github/workflows/ci.yml   CI: every suite but the windowed one, Linux and macOS, Godot 4.5, 4.6 and 4.7.2
```

### Running the tests

All commands run in `server/`.

```sh
npm test                   # unit tests, no Godot needed
npm run test:integration   # starts real headless Godot editors
npm run test:e2e           # builds the server, then runs MCP over stdio against a real editor
npm run test:windowed      # pixel and window tests, opens editor and game windows
npm run typecheck          # TypeScript, sources and tests
```

The integration and e2e suites need Godot. They use `godot` from `PATH`, or the executable named by `GODOT_BIN`:

```sh
GODOT_BIN=/path/to/Godot npm run test:integration
```

The suites pass on Godot 4.5, 4.6 and 4.7. A test of a feature that needs a newer Godot than the one under test is skipped, and its name says what it needs (`[skipped: needs Godot 4.7+ (...); this is 4.5]`); where the tool answers differently on an older Godot (a refusal or a fallback), the test checks that answer instead (`server/test/helpers/version-gate.ts`, `godot-version.ts`).

On macOS, Godot 4.5 cannot start the headless test games from inside its `.app` bundle (see [`play_scene`](docs/wiki/Scene.md#play_scene)); the suites refuse to start with such a binary and say what to do: copy the executable out of the bundle and sign the copy ad hoc.

```sh
cp /path/to/Godot.app/Contents/MacOS/Godot /tmp/godot45
codesign --remove-signature /tmp/godot45 && codesign --force -s - /tmp/godot45
GODOT_BIN=/tmp/godot45 npm run test:integration
```

Two settings help on slow machines (the CI workflow sets both): `GODOT_MCP_MAX_TEST_WORKERS` is how many integration test files (each with its own editor) run at once (default 4), and `GODOT_MCP_MAX_TEST_SLOW` multiplies the time limits of the speed checks (default 1).

Each test file copies `test/fixtures/project` and the addon to a fresh temp folder, imports it once with `godot --headless --import`, and starts `godot --headless --editor` with `GODOT_MCP_MAX_TEST=1` (which enables test-only `internal.*` methods in the plugin). No windowed editor is opened. The exceptions are the pixel and window tests in `test/windowed/` (`editor-screenshots`, `runtime-pixels`, `shader-pixels`, `visual-pixels`, `input-windowed` and the windowed parts of the M4, M5 and M6a acceptance tests). They are their own vitest project, which `npm run test:integration` leaves out; they open normal editor and game windows to check real pixels and run one file at a time:

```sh
npm run test:windowed
```

Test windows are opened always on top, with the dummy audio driver; another window in front of a game window can still stop it drawing, so a call that fails with `game_not_drawing` is retried once and the retry is logged (`[windowed retry n]`). Editors are stopped by process id; a Godot process or temp project left behind after a run fails the suite.

Games started by the scene and runtime tests run with `--headless` (the test project sets `editor/run/main_run_args`), so no game window opens either; they are stopped by process id too. The runtime picture tools are tested with a generated stand-in image (`GODOT_MCP_MAX_TEST_SCREENSHOT=generated`); their tests with a real game window run only in `npm run test:windowed`.

Tests run with an isolated home folder: every Godot process the tests start (import, editors, the analyzer, probes) gets `HOME` (and the XDG folders; `USERPROFILE`, `APPDATA` and `LOCALAPPDATA` on Windows) pointing at a temp folder made for the run and removed afterwards. Editor settings, `app_userdata` and caches therefore go there, never into your own Godot configuration; a test checks this. The `delete_scene` test that uses the real system trash runs only on macOS: macOS moves files on the boot volume to your own Trash whatever `HOME` says, so that test creates a small disk image, mounts it inside the test project, and deletes a file on it, which lands in the image's own trash folder; the image is detached and removed afterwards.

Integration test files run in parallel (four at a time unless `GODOT_MCP_MAX_TEST_WORKERS` says otherwise; each has its own temp project and editor port). Every test editor also gets a free port of its own for the GDScript language server (`--lsp-port`), so parallel editors never share one and none talks to an editor you have open on the default port 6005. End-to-end tests run one after another.

The integration suite also runs the GDScript analyzer over the addon with every warning, including the static-typing ones, treated as an error.

The headless and export tests start Godot through the MCP server itself (in process, or the built server over stdio), with the same isolated home folder, so the server's child processes inherit it; they run in the test's temp project and the leak check sees them. The GUT tests need a pinned GUT release (9.7.1, from the official GitHub repository, checked against its SHA-256) in the git-ignored `server/.cache/gut`:

```sh
npm run fetch:gut
```

Without it those tests are skipped with a message saying so. One export test needs real export templates; it runs only when `GODOT_MCP_MAX_EXPORT_TEMPLATES` names a templates folder of the Godot version under test.

## License

[MIT](LICENSE).
