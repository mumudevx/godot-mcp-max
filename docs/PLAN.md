# Development plan

Read [ANALYSIS.md](ANALYSIS.md) first. The tool-by-tool tracker is [TOOLS.md](TOOLS.md).

## Repository layout

```
addons/godot_mcp_max/      Godot editor plugin (GDScript)
  plugin.gd                lifecycle, autoload registration
  transport/               WebSocket server, auth, endpoint file
  core/                    command router, value parser, undo helpers, errors, log buffers
  commands/                one file per tool category
  runtime/                 game autoload and its command handlers
server/                    MCP server (TypeScript, Node 22+)
  src/tools/               one file per category: schema, description, toolset, status
  src/bridge/              editor discovery, WebSocket client, reconnect, timeouts
  test/unit/               vitest, fake editor
  test/integration/        vitest against a real Godot editor
  test/e2e/                real MCP client over stdio
test/fixtures/project/     Godot project used by the tests
docs/wiki/                 one page per tool category, plus guides
```

## How each tool is built

1. **Spec.** Name, toolset, parameters, result, errors, undo behaviour, version gate, test cases.
2. **Implementation.** Plugin command, server tool definition, tests. Status in the manifest is `wip`, so the tool is hidden.
3. **Verification.** The test suite is run independently of the implementer. The diff is reviewed. Screenshots are looked at where the tool produces pixels.
4. **Documentation.** The wiki page gets purpose, parameters, an example call with its real result, and limits.
5. **Release.** Status becomes `stable`, the tool appears in `tools/list`, TOOLS.md is updated, a short report goes to the owner.

### Definition of done

- Typed schema and a model-facing description.
- Integration tests pass: happy path, each invalid-input path, and for edits: applied, undone, redone, saved and re-read from disk.
- The tool is reachable through a real MCP client in the e2e suite.
- No editor errors are logged during the tests other than the ones a test provokes on purpose.
- Wiki page written with a real example.

## Test layers

| Layer | Runs against | Covers |
|---|---|---|
| Unit | Fake editor in Node | Schemas, discovery, reconnect, timeouts, error mapping, output sanitising |
| Integration, headless | `godot --headless --editor` on the fixture project | All non-rendering tools, and runtime tools (the game still gets a real window) |
| Integration, windowed | `godot --editor` | Editor screenshots, editor camera, docks, selection focus |
| End to end | MCP SDK client over stdio | `tools/list`, `tools/call`, toolset flags, image content |
| Acceptance | Scripted scenario per milestone | Builds a small scene or game with the tools of that milestone only |

The fixture project is copied to a temp folder for each test file, so tests cannot affect each other.

## Milestones

Counts are tools from the parity list. Tools that need software missing on the development machine are listed under "Deferred".

### M0. Foundation (2 tools)

Protocol, WebSocket transport with token handshake, endpoint discovery, command router, value parser, error model, log buffers, tool manifest with statuses and toolsets, test harness for all layers, fixture project, wiki skeleton.

Tools: `wait_for_editor`, `get_project_info`. They prove the whole chain from MCP client to editor and back.

Exit: a real MCP client lists and calls both tools; killing and restarting the editor mid-session recovers cleanly.

### M1. Project, scene and node (36 tools)

- Project (9 remaining): filesystem tree, file search, content search, settings read and write, UID conversion, autoloads.
- Scene (10): tree, file content, create, open, delete, instance, play, stop, save, exports.
- Node (17): add, delete, duplicate, move, rename, properties, resources, anchors, signals, groups, selection.

Exit: an acceptance script builds a 3D scene with a node hierarchy, saves it, reopens it and undoes every step.

### M2. Script and editor (26 tools)

- Script (11): list, read, create, edit, attach, validate, lint, class reference, open tabs, close, reload.
- Editor (15): errors, output log, clear, editor screenshot, signals, reload plugin, reload project, compare screenshots, dialogs, editor camera get and set, unsaved state, save all, docks, execute editor script.

Exit: write a script with a deliberate error, read the error back with file and line, fix it, see a clean log. Editor screenshot of the fixture scene matches a reference.

### M3. Runtime core (13 tools)

Game autoload over the debugger channel. Behaviour when the game crashes, is paused in the debugger, or is stopped mid-call.

Tools: `get_game_screenshot`, `get_game_scene_tree`, `get_game_node_properties`, `set_game_node_property`, `batch_get_properties`, `execute_game_script`, `wait_for_node`, `find_nodes_by_script`, `get_autoload`, `capture_frames`, `record_frames`, `get_performance_monitors`, `get_editor_performance`.

Exit: play the fixture scene, read and change a property at runtime, capture a screenshot that shows the change.

### M4. Visual: 3D, shader, particle, resource (24 tools)

This milestone completes the look-dev loop the project was started for.

- 3D scene (8): mesh instance, lighting, material, environment, camera, GridMap add and info, focus node.
- Shader (6): create, read, edit, assign material, set and get parameters.
- Particle (5): create, process material, colour gradient, presets, info.
- Resource (5): read, edit, create, preview, wait for import.

Exit: an acceptance script lights a scene, assigns a custom shader, adds a particle effect, and the screenshots before and after differ in the expected regions.

### M5. Input, interaction and QA (23 tools)

- Input (5) and Input Map (2).
- Runtime, remaining (10): monitor properties, watch signals, input recording start, stop and replay, find UI elements, click button by text, find nearby nodes, navigate to, move to.
- Testing and QA (6): test scenario, assert node state, assert screen text, stress test, game speed, test report.

Exit: a scripted playtest drives a character with simulated input, asserts state and screen text, and produces a report.

### M6. Animation, physics, navigation, audio (32 tools)

Animation (6), AnimationTree (9, `setup_ik_modifier` needs Godot 4.6+), Physics (6), Navigation (5), Audio (6).

### M7. 2D, UI, batch and analysis (27 tools)

TileMap (6), Theme and UI (8, `add_virtual_joystick` needs Godot 4.7+), Batch and refactoring (7), Analysis and search (6).

### M8. Headless, export and the deferred set (14 tools)

- Headless (4): run scene, run script, executable path, GUT tests.
- Export (4): presets, export, patch PCK, export info. Needs export templates.
- Deferred until the software is installed (6): Android (3, needs adb), `build_csharp` (needs Godot .NET), `add_trail_3d` and `set_theme_sound` (need Godot 4.8). Options that exist only on 4.8 inside other tools (makima interpolation, `fit_text`, contact shadows) are added when 4.8 is installed.

### M9. Beyond parity

- Look-dev tools: multi-angle and turntable screenshots, before and after diff images, frame-sequence capture for VFX review, shader compile check with line-mapped errors, environment presets (tonemap, glow, SSAO, SDFGI, volumetric fog), three-point light rig.
- Toolset profiles tuned by measuring real model behaviour.
- Packaging: npm package, Asset Library entry, CI on Linux and macOS, README and quick start.

## Working method

- Analysis, specs, review and verification: Fable 5.2.
- Implementation: one Opus 5.5 agent at a time, one tool or one small group of closely related tools per task. No parallel fan-out.
- A tool is reported to the owner only after its tests have been re-run and its output checked by the reviewer, not on the implementer's word.

## Tracking

[TOOLS.md](TOOLS.md) lists every tool with its category, milestone and status (`planned`, `wip`, `stable`, `deferred`). It is updated in the same commit that releases a tool.
