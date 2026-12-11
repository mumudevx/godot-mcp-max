# M2b spec: editor tools

Twelve tools in the `editor` toolset. Conventions as in the existing code and earlier specs.

Tests run in a headless editor. Anything that needs real rendering (the editor screenshot itself) is built and unit-tested as far as headless allows, gets a test that only runs when `GODOT_MCP_MAX_WINDOWED_TESTS=1` is set, and stays `wip` until that test has been run. Do not start a windowed editor yourself.

## 1. Things to find out first

Write the answers in the report.

1. **Image results.** How a tool returns an image to the MCP client (image content block plus structured data) with the current server code, and what size limits are sensible. Build this once in the server so later screenshot tools reuse it.
2. **Editor screenshot.** Which viewport or window texture gives the whole editor window and which gives only the 2D or 3D viewport; what each returns in a headless editor (expected: nothing usable). Decide the exact error for headless.
3. **Editor camera.** What can be read and set for the 3D viewport camera (position, rotation, field of view, perspective or orthogonal) and the 2D viewport (offset, zoom) through public API, what needs editor internals, and whether the values hold in a headless editor.
4. **Docks and main screens.** The public API on 4.7 for switching the main screen (2D, 3D, Script, Game, AssetLib) and for showing a dock or bottom panel; what exists on 4.5 and 4.6.
5. **Restart.** What `EditorInterface.restart_editor` does to the process (new pid, same arguments and environment?), how long until the new editor's endpoint file is there, and how the server and the test harness can follow it without losing track of the process.
6. **Plugin reload.** Whether the plugin can disable and enable itself from inside a call, and how the answer reaches the client when the connection drops in the middle.
7. **Dialogs.** Which editor dialogs can block tools (files changed on disk, save before closing, missing dependencies, error alerts), and how reliably they can be detected and closed. The existing safety net is in `core/editor_ui.gd`.

## 2. Tools

### `execute_editor_script`
Runs GDScript in the editor process. This is the escape hatch for what no other tool covers; its description says so, and says that the code runs with the editor's full rights.
Input: `code` (the body of a function; may `return` a value and may `await`), `timeout_ms` (default 10000, max 120000).
The code is compiled as a throwaway `@tool` script; inside it, `EditorInterface` and the usual singletons are available, and a variable `scene` holds the edited scene root (or null).
Result: `{"returned": <encoded with the output codec>, "output": [..lines printed during the call..], "errors": [...], "duration_ms"}`. A compile error is `invalid_params` with line numbers relative to the caller's code. A runtime error does not crash the editor and is reported in `errors`. On timeout the call returns `timeout` and says that the code may still be running.
Changes made by the code are not on the undo history unless the code uses it; the description says so.

### `get_signals`
Input: `scene?`, `path` (node), `include_inherited` (default true), `connected_only` (default false), `filter` (substring).
Result: `{"path", "type", "signals": [{"name", "arguments": [{"name", "type"}], "defined_in", "connections": [{"target", "method", "flags", "binds", "unbinds", "saved": bool}]}]}`. `saved` tells connections stored in the scene from ones made at run time by the editor.

### `get_unsaved_state`
Result: `{"scenes": [{"path" | null, "root", "unsaved": bool, "current": bool}], "scripts": [{"path", "unsaved": bool}], "any_unsaved"}`. Scripts need 4.7; on older versions `scripts` is null with a note.

### `save_all`
Saves every open scene with unsaved changes and every script with unsaved buffer edits. A scene that has never been saved has no path and is skipped and listed.
Result: `{"saved_scenes": [...], "saved_scripts": [...], "skipped": [{"root", "reason"}]}`. No dialog may appear.

### `reload_project`
Input: `restart` (default false).
Without `restart`: rescans the filesystem, waits until the scan and reimport have finished, and reloads scripts and scenes that changed on disk and have no unsaved changes (unsaved ones are kept and listed). Result: `{"rescanned": true, "duration_ms", "reloaded": [...], "kept_unsaved": [...]}`.
With `restart`: refuses when anything is unsaved unless `save: true` or `discard_unsaved: true`; restarts the editor and returns when the new editor has answered a call. Result: `{"restarted": true, "duration_ms", "pid"}`.

### `reload_plugin`
Disables and enables this plugin (after its files were updated). The connection drops; the server reconnects and the tool returns when the new plugin instance has answered. Result: `{"reloaded": true, "plugin_version", "duration_ms"}`.

### `set_auto_dismiss`
Input: `enabled` (bool), `action` (`"cancel"` default, or `"accept"`).
While enabled, blocking editor dialogs are closed with the chosen action and recorded. Off by default; the state does not outlive the editor session.
Result: `{"enabled", "action", "dismissed": [{"time", "title", "text", "action"}]}` (the last 50). Calling it with no arguments returns the state.

### `show_editor_dock`
Input: `name`: a main screen (`2D`, `3D`, `Script`, `Game`, `AssetLib`) or a dock or bottom panel (`Scene`, `Import`, `FileSystem`, `Inspector`, `Node`, `History`, `Output`, `Debugger`, `Animation`, `Audio`, `Shader Editor`, and whatever else the running editor has). Names are matched without case; an unknown name lists the available ones.
Result: `{"shown", "kind": "main_screen" | "dock" | "bottom_panel"}`.

### `get_editor_camera`
Input: `viewport` (`"3d"` default, or `"2d"`).
Result for 3D: `{"position", "rotation_degrees", "fov", "projection", "size"?, "near", "far"}`; for 2D: `{"offset", "zoom"}`.

### `set_editor_camera`
Input: `viewport`, and for 3D any of `position`, `rotation_degrees`, `look_at` (a point), `focus` (a node path: frame that node), `fov`, `projection`; for 2D `offset`, `zoom`, `focus`.
Result: the new state as `get_editor_camera` returns it. The view must stay where it was put when the user later orbits with the mouse; if that cannot be guaranteed with what the editor exposes, keep the tool `wip` and say what happens.

### `get_editor_screenshot`
Input: `target` (`"editor"` whole window, `"3d"`, `"2d"`; default `"editor"`), `max_size` (longest side in pixels, default 1280, max 4096), `save_path` (optional res:// path for a PNG).
Result: the image, and `{"width", "height", "original_width", "original_height", "path"}`; without `save_path` the PNG goes to `.godot/mcp_max/screenshots/` and old files there are pruned (keep the newest 20).
In a headless editor: a clear error that says a windowed editor is needed.

### `compare_screenshots`
Input: `a`, `b` (PNG, JPG or WebP paths: res:// or files under `.godot/mcp_max/screenshots/`), `tolerance` (per-channel difference that still counts as equal, 0 to 255, default 8), `grid` (default 4: the image is divided into grid x grid regions), `diff_path` (optional: write an image that marks the changed pixels).
Result: `{"same_size", "width", "height", "changed_ratio", "mean_difference", "max_difference", "bounding_box": {"x", "y", "width", "height"} | null, "regions": [{"row", "column", "changed_ratio"}], "identical": bool, "diff_path"?}`. Images of different sizes are compared after scaling `b` to `a` and the result says so. A 1920x1080 pair must finish within 2 seconds; measure it.

## 3. Tests

- Per tool: happy path, every refusal, edge cases.
- `execute_editor_script`: return values of every codec type; `print` capture; compile error line mapping; runtime error; `await`; timeout; a script that edits the scene; the editor's log buffer stays clean after a failed compile if possible.
- `reload_project` with `restart` and `reload_plugin`: the test harness follows the new process or plugin instance, the pid registry stays correct, and no process is left behind.
- `set_auto_dismiss`: trigger a real blocking dialog in the headless editor (a test-only internal method may open one) and see it closed and recorded; with the feature off, the dialog stays.
- `compare_screenshots`: generated images with known differences (one pixel, a rectangle, a global brightness shift within and beyond tolerance, different sizes); the timing bound.
- `get_editor_screenshot`: headless error; the image pipeline tested with a generated image through a test-only method; the windowed test behind `GODOT_MCP_MAX_WINDOWED_TESTS=1`.
- e2e: every new tool once through the MCP client, including an image result.
- All suites stay green in three consecutive runs; no Godot process left; isolated home kept; each editor on its own language-server port as now.

## 4. Docs

Extend `docs/wiki/Editor.md`; update `docs/wiki/Home.md`, `docs/TOOLS.md`, README. A tool is `stable` only when its tests pass in this environment; `get_editor_screenshot` stays `wip` unless the windowed test has been run.

## 5. Ground rules

Same as the earlier specs: English, statically typed GDScript with no analyzer warnings, own code, no commits or pushes, no mention of AI tools, stop Godot processes by pid only, headless editor only, games in tests run with `--headless`, every Godot process through the isolated-home helpers. Prefer public editor APIs; isolate internals in `core/editor_ui.gd` and list them. Report deviations and anything skipped or unverified.
