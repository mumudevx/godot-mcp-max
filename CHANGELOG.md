# Changelog

## 0.1.0 (unreleased)

The first release: an editor addon and an MCP server with 210 tools in 22 toolsets. Godot 4.5 or newer, Node.js 22 or newer.

- **M0, foundation.** The editor addon (a WebSocket server on 127.0.0.1 with a per-session token), the endpoint file, the stdio MCP server, the tool manifest with statuses and toolsets, the test harness. `wait_for_editor`, `get_project_info`.
- **M1, project, scene and node.** Project read and write tools, UIDs, autoloads, the input map; scene tools (create, open, save, play, instance, delete to the trash); node tools (add, delete, duplicate, move, rename, properties, resources, signals, groups, selection), each one undo step.
- **M2, script and editor.** Script files with diagnostics from the editor's GDScript language server, the class reference, script tabs; editor logs and errors, editor scripts, saving, reloading, dialogs, docks, the editor camera and screenshots.
- **M3, the running game.** The game bridge autoload; the game's node tree and properties, game scripts, performance monitors, screenshots and frame captures.
- **M4, resources, shaders, 3D and particles.** Resource files and imports; shader files and materials with compile checks; meshes, materials, lights, environment, camera, GridMap; particle systems and presets.
- **M5, input and playtesting.** Simulated keys, mouse and actions; recording and replay; finding and clicking UI by text; walking a character; assertions, scripted playtests, stress tests and reports.
- **M6, animation, physics, navigation, audio.** AnimationPlayer and AnimationTree tools, skeleton IK; collision shapes, layers, body types; navigation regions and agents; the audio bus layout and players.
- **M7, 2D, UI, batch and analysis.** TileSets and TileMapLayer cells; themes, control layout and a virtual joystick; batch edits and edits across scene files; read-only project analysis.
- **M8, without an editor.** Headless scene, script and GUT test runs; export presets, release, debug, pack and patch exports.
- **M9a, look development.** Off-screen captures from several views, turntables, effects over time, before and after comparisons, image measurements, shader checks, light rigs and look presets.
- **M9b, shader and effect library.** 38 commented shader templates (9 of them full-screen post effects) and 28 ready effects built as plain scenes.
- **M9c, polish and packaging.**
  - Library: the distortion template bends what is behind it visibly; the 2D effects are sized for a 1280 x 720 game (a `default_scale` per recipe, streaks, spinning paper strips for confetti); `fire_trail` is a small flame when still; `dust_motes` is visible on mid grey; `chromatic_aberration`, `color_grade` and `edge_outline` have visible defaults; the explosion's smoke billows upwards; look-dev captures frame meshes first and emitters by their emission shapes, and say which.
  - Toolset profiles (`--profile minimal|2d|3d|ci|full`), and the always-listed `list_toolsets` and `enable_toolsets` to change the toolsets during a session. Shorter tool descriptions and a smaller `tools/list`.
  - `godot-mcp-max install <project>` (copies the addon, enables it with a minimal edit of `project.godot`, prints the client configuration) and `godot-mcp-max doctor`. The npm package carries the addon.
  - One version for the package, the addon and the handshake.
- **M9d, minimal by default, with tool search.**
  - The default profile is `minimal` (70 tools, about 91 KB of `tools/list` instead of 410 KB); `--profile full` lists every tool as before.
  - `find_tools` (always listed) searches every tool, listed or not, by task words or part of a name: name matches first, then words weighted by field and rarity, with stemming, stop words and domain synonyms; no model. `enable: true` turns the found toolsets on; `schema: true` adds input schemas.
  - `call_tool` (always listed) runs any tool by name through the server's own `tools/call` handler, turning its toolset on first, for clients that do not re-read the tool list.
  - Server `instructions` at initialize say how many tools there are, how many are listed and how to find the rest. The `toolset_disabled` hint names `call_tool` and `find_tools`. `doctor` and `install` say which profile a session starts with.
- **Godot 4.5, 4.6 and 4.7, tested; CI.**
  - The addon now compiles and runs on Godot 4.5, 4.6 and 4.7; every suite passes on 4.5-stable, 4.6-stable and 4.7.2-stable. Newer engine API is called only after checking it exists. Where a feature needs a newer Godot, the tool refuses with `unsupported_version` (naming the version) or returns a documented fallback. [Godot versions](docs/wiki/Install.md#godot-versions) lists every such feature.
  - Needs 4.6: the IK solver types and `aim` of `setup_ik_modifier`, `binds` with `unbinds` in `connect_signal`, docks and bottom panels in `show_editor_dock`, and on macOS headless games from a `.app` bundle in `play_scene`. Needs 4.7: blend point names, script editor unsaved state, `close_script`, `reload_open_scripts`, reloading script tabs in `reload_project`, and the built-in `VirtualJoystick`.
  - Fixed on Godot 4.5 and 4.6:
    - unsaved scene state is read from the scene tabs;
    - `set_editor_camera` and `clear_output` find menu shortcuts by name;
    - floats such as 1e-300 are no longer written as 0;
    - U+0000 is escaped;
    - the compile fallback of `lint_gdscript` no longer reports a script's own `class_name`;
    - closing a scene no longer crashes the 4.5 editor;
    - `cross_scene_set_property` reloads several open scenes one per frame (on 4.5 a second reload in the same frame kept the old scene).
  - Fixed everywhere:
    - `codec` sampling waits for the editor's startup scene restore;
    - the language server connection waits for a slow editor and reconnects once when the server drops it;
    - `read_script` reports `unsaved_in_editor: false` for a script that is not open;
    - script tools wait up to 10 s, not 120 frames, for a new `class_name` to be registered;
    - `play_scene` with `restart: true`, or right after `stop_scene`, no longer comes back with `exited_early`: a stop now waits until the editor's debugger has also ended the session, whose late end used to stop the next game;
    - `play_scene` waits for the game bridge's hello, so the runtime tools answer as soon as it returns;
    - a file written into a new folder while another scan runs (the editor's first scan, for example) is still indexed: `create_shader` and the other file tools no longer return `uid: null` then, and `wait_for_import` no longer waits for such a file until its timeout;
    - `replay_recording` with `timing: "physics_tick"` is exact also when a frame runs several physics ticks (a slow machine, a low frame rate): it sends each event at the end of the right physics tick instead of in the next frame, which was a tick late;
    - `get_project_info` no longer reports `main_scene` as null when it is asked before the editor's first scan has made the project's UIDs known (it waits for the scan then);
    - the compile fallback of the script diagnostics (used while the language server does not answer, for example on a loaded machine) no longer leaves its throwaway copy in GDScript's script cache under the real path: `ResourceLoader.load` of the file then returned the checked text instead of the file, so a script tab opened or reopened by `edit_script`, `create_script` or `reload_open_scripts` could show an older text. Writes also refresh the scripts of open tabs that are missing from the resource cache;
    - `get_class_reference` retries the class reference dump once and says why it failed (exit code and output of the engine) in `descriptions_unavailable`.
  - Fixed on Godot 4.5 on macOS: `get_class_reference` had no descriptions when the engine crashed while dumping them (a 4.5 bug in the iOS export platform's device poll thread, frequent on a loaded machine); it now dumps without descriptions there and reads them from the editor's help cache.
  - CI (`.github/workflows/ci.yml`) runs typecheck, build, unit, integration and end-to-end tests on Linux and macOS with each of the three versions, headless. `GODOT_MCP_MAX_TEST_WORKERS` and `GODOT_MCP_MAX_TEST_SLOW` adapt the suites to slow machines. Timing-based tests now measure what they wait for instead of assuming a fast machine. `docs/ci-example.yml` is gone.
