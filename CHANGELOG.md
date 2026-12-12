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
