# M3 spec: runtime tools

Thirteen tools in a new `runtime` toolset, and the game-side half of the bridge. Conventions as in the existing code and earlier specs.

Tests run the game with `--headless`, where nothing is drawn. Tools that return pixels (`get_game_screenshot`, `capture_frames`, `record_frames`) are built and tested as far as headless allows (the headless error, the file and image pipeline with a generated image), get tests that only run when `GODOT_MCP_MAX_WINDOWED_TESTS=1` is set, and stay `wip` until those have been run. Do not start a windowed editor or a windowed game yourself.

## 1. The game bridge

Architecture decision 4 in `docs/ANALYSIS.md`: one autoload in the game, talking to the editor over the debugger channel (`EngineDebugger.register_message_capture` in the game, `EditorDebuggerPlugin` in the editor; `core/game_session.gd` is the editor side today).

- **Autoload.** One script, `addons/godot_mcp_max/runtime/game_bridge.gd`, registered as an autoload when the plugin is enabled and removed when it is disabled, through the public plugin API. It must do nothing (no nodes, no processing, no captures) when `EngineDebugger.is_active()` is false, so an exported game is not affected; say in the docs how to keep the addon out of an export. It survives `reload_plugin` and an editor restart without a duplicate or a missing entry, and an entry left by a crashed editor is not doubled.
- **Protocol.** Request and reply with ids, the same error shape as the editor protocol, a version number in a hello message from the game. Payloads over 1 MB travel as a temp file under the project's `.godot/mcp_max/` folder with only the path in the message (the spike found 16 MB messages fail); the files are removed after reading.
- **Editor side.** A call into the game from any tool goes through one helper that returns `game_not_running` when no game is attached, `timeout` when the game does not answer, and a clear error with the stack when the game is paused in the debugger at an error or breakpoint (the paused game cannot answer; find out exactly what happens and report it). A game that quits or crashes in the middle of a call ends the call at once with an error, not a timeout.
- **Several sessions.** Decide what happens when more than one game instance runs (Debug > Run Multiple Instances): tools take an optional `instance` and default to the first.
- Values cross the bridge through the existing output codec and value parser; the game side needs its own copy of what it uses, since editor-only classes do not exist in the game.

## 2. Things to find out first

Write the answers in the report.

1. The exact behaviour of the debugger channel when the game is paused at a script error, at a breakpoint, or paused by the editor's pause button, and when the scene tree is paused (`get_tree().paused`).
2. How the autoload entry behaves across plugin disable and enable, `reload_plugin`, editor restart, and a project opened without the plugin folder.
3. Round-trip time of a small call, and of a 200-node scene tree dump.
4. Whether `Performance` monitors of the game and of the editor give sensible values headless, and which are zero there.
5. Running code in the game: how to compile caller code in the game process and report compile errors with caller-relative line numbers without the game breaking into the debugger on a parse error.

## 3. Tools

Node paths in the game are absolute from `/root` (`/root/Main/Player`), or relative to the current scene (`Player`, `.`); results always report the absolute path.

### `get_game_scene_tree`
Input: `root` (default: the current scene; `/root` to include autoloads), `max_depth` (default 6), `limit` (default 500, max 5000), `include_properties` (optional list of property names read on every node that has them), `filter_type`, `filter_group`.
Result: the same shape as `get_scene_tree`, with `script`, `groups`, `visible` where it applies, `total_nodes`, `returned_nodes`, `truncated`, plus `current_scene` and `paused`.

### `get_game_node_properties`
Input: `path`, `names` (optional), `changed_only` (default false), `limit`.
Result: `{"path", "type", "script"?, "properties": {name: {"value", "type"}}, "truncated"}`. Script variables are included.

### `batch_get_properties`
Input: `queries`: `[{"path", "names": [...]}]` (max 100).
Result: `{"results": [{"path", "found": bool, "properties": {...}, "missing": [...]}]}`, all read in the same frame.

### `set_game_node_property`
Input: `path`, `property` (may be indexed, `position:x`), `value` (through the value parser for the property's type).
Result: `{"path", "property", "old_value", "value", "type"}`. The change lives only in the running game; the description says so.

### `execute_game_script`
Runs GDScript in the game process, the runtime twin of `execute_editor_script`, with the same input (`code`, `timeout_ms`) and result shape. Inside the code, `scene` is the current scene and `tree` the SceneTree. A compile error is `invalid_params` with caller-relative lines; a runtime error must not leave the game paused in the debugger if that can be avoided, and if the game does pause, the result says so.

### `wait_for_node`
Input: `path` or `group` or `type` (one of them), `timeout_ms` (default 5000, max 60000), `gone` (default false: wait until it exists; true: until it no longer does), optional `property` and `equals` to wait for a value.
Result: `{"found", "path"?, "waited_ms"}`; not meeting the condition in time is a normal result with `found: false`, not an error.

### `find_nodes_by_script`
Input: `script` (res:// path or `class_name`), `include_subclasses` (default true), `limit`.
Result: `{"nodes": [{"path", "type", "script"}], "total", "truncated"}`.

### `get_autoload`
Input: `name` (optional).
Without a name: the list of autoload nodes in the running game with type and script. With a name: that autoload's properties like `get_game_node_properties`. An unknown name gets suggestions.

### `get_performance_monitors`
Input: `monitors` (optional list of names such as `fps`, `process_time`, `physics_process_time`, `memory_static`, `object_count`, `node_count`, `render_draw_calls`, `physics_active_objects`; default a useful set), `samples` (default 1; up to 120 frames, then `min`, `max` and `mean` are returned).
Result: `{"monitors": {name: value | {"min", "max", "mean"}}, "frames", "headless": bool}`. Unknown names get suggestions. Custom monitors registered by the game are listed too.

### `get_editor_performance`
The same for the editor process, with the same input, plus `{"open_scenes", "godot_version"}`.

### `get_game_screenshot`
Input: `max_size` (default 1280, max 4096), `save_path` (optional).
Result: the image and the same fields as `get_editor_screenshot`, through the same pipeline. A headless game returns a clear error (`headless_game`).

### `capture_frames`
Input: `count` (default 4, max 30), `interval_frames` (default 10), `max_size` (default 640).
Result: the frames as images, with `{"frames": [{"index", "frame", "time_ms", "path"}]}`. Total inline image size is capped; beyond the cap the files are kept and the result says which are not inlined.

### `record_frames`
Input: `duration_ms` (default 2000, max 30000), `fps` (default 10, max 60), `max_size` (default 640).
Writes numbered PNG files into a new folder under `.godot/mcp_max/recordings/` and returns `{"folder", "frames", "fps", "duration_ms", "dropped_frames"}`; no images inline. Old recordings are pruned (keep the newest 5).

## 4. Tests

- A fixture game scene with moving nodes, scripts with variables of many types, autoloads, groups, and a script error that can be triggered on demand.
- Bridge: hello and version; a call before the game is ready; game quits mid-call; game crashes mid-call (kill its pid); game paused at an error; scene tree paused; a 2 MB reply; two games at once if section 1 supports it; play, stop, play again ten times without a leaked process or a stale session.
- Autoload entry: every case of section 2.2, checking `project.godot` each time.
- Per tool: happy path, every refusal, edge cases; `set_game_node_property` for every type the node tools test; `execute_game_script` like `execute_editor_script`'s tests.
- A game run without the editor debugger (started directly with the fixture project, headless) shows that the autoload stays inert.
- e2e: every new tool once through the MCP client, and the milestone scenario: play the fixture scene, read a property, change it, read it back changed, wait for a node the game creates later, stop.
- All suites stay green in three consecutive runs; no Godot process left (games included); isolated home kept.

## 5. Docs

`docs/wiki/Runtime.md`; update `docs/wiki/Home.md`, `docs/TOOLS.md`, README (including the autoload and how to exclude the addon from exports). A tool is `stable` only when its tests pass in this environment.

## 6. Ground rules

Same as the earlier specs: English, statically typed GDScript with no analyzer warnings, own code, no commits or pushes, no mention of AI tools, stop Godot processes by pid only, headless editor and headless games only, every Godot process through the isolated-home helpers. Prefer public APIs; isolate editor internals in `core/editor_ui.gd` and list them. Report deviations and anything skipped or unverified.
