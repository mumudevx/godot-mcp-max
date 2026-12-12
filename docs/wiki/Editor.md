# Editor

Tools for the editor itself: its output log, running GDScript in it, signals, unsaved state, saving, rescanning and restarting, reloading the plugin, blocking dialogs, docks and main screens, the view camera, and screenshots. All are in the `editor` toolset and need Godot 4.5 or newer unless a section says otherwise.

| Tool | Status | Purpose |
|---|---|---|
| [`get_output_log`](#get_output_log) | stable | Read the log, with a cursor for what is new, filtered by kind, source and text. |
| [`get_editor_errors`](#get_editor_errors) | stable | Errors and warnings only, with script location and stack, identical ones folded. |
| [`clear_output`](#clear_output) | stable | Clear the log the tools read and the editor's Output panel. |
| [`execute_editor_script`](#execute_editor_script) | stable | Run GDScript inside the editor (the escape hatch). |
| [`get_signals`](#get_signals) | stable | A node's signals, arguments, declaring class and connections. |
| [`get_unsaved_state`](#get_unsaved_state) | stable | Which open scenes and script buffers have unsaved changes. |
| [`save_all`](#save_all) | stable | Save every unsaved scene and script buffer, without dialogs. |
| [`reload_project`](#reload_project) | stable | Rescan and reload changed files, or restart the editor. |
| [`reload_plugin`](#reload_plugin) | stable | Disable and enable this plugin so changed plugin code runs. |
| [`set_auto_dismiss`](#set_auto_dismiss) | stable | Close blocking editor dialogs as they appear, and record them. |
| [`show_editor_dock`](#show_editor_dock) | stable | Bring a main screen, dock or bottom panel to the front. |
| [`get_editor_camera`](#get_editor_camera) | stable | Read the 3D or 2D editor view. |
| [`set_editor_camera`](#set_editor_camera) | stable | Move the 3D or 2D editor view. |
| [`get_editor_screenshot`](#get_editor_screenshot) | stable | Screenshot of the editor, the 3D or the 2D view, as an image (windowed editor only). |
| [`compare_screenshots`](#compare_screenshots) | stable | Pixel comparison of two images with regions and a diff image. |

`get_editor_screenshot` needs a windowed editor: a headless editor draws nothing. `set_editor_camera` works in both, but only a windowed editor shows the result.

All examples are real results from a headless Godot 4.7.2 editor on the test fixtures (the log examples on the script fixture, see [Script](Script.md)); long floats are shortened in places.

## Where entries come from

The plugin keeps the newest 2000 entries in a ring buffer. Each has a sequence number `seq` that only grows, a `time` (Unix time in milliseconds), a `kind` (`message`, `warning`, `error`) and a `source`:

- `"editor"`: everything the editor process logs, caught with an engine `Logger`: `print()` output, `push_warning()` and `push_error()`, engine errors and script errors of `@tool` scripts, plugins and the editor itself. Errors carry `file`, `line` and `function`. For `push_error()`, `push_warning()` and engine errors raised from a script, the engine's own location is C++ code; the entry then names the script frame that caused it and keeps the C++ location in `engine_location`. ANSI colour codes are removed from the text.
- `"game"`: the output of the game started from the editor (`play_scene`, or the editor's own Run buttons). A desktop game writes its output to the log file named by the project setting `debug/file_logging/log_path` (default `user://logs/godot.log`) when `debug/file_logging/enable_file_logging.pc` is on, which is the default; the editor resolves `user://` to the same folder, so the plugin follows that file while the game runs (every quarter second) and turns its lines into entries: prints, warnings and errors with the script location and the GDScript backtrace. A parse or compile error in a script the game loads is not printed; the game stops in the debugger with it as the reason, so the plugin takes those from the debugger (with the location from the stack the debugger receives). An error that arrives both ways is logged once.

What the game log cannot cover, left for the runtime milestone: games started outside the editor, projects that turn file logging off (results then say `"game_log": "unavailable"`), and games on other devices. The debugger's own Errors tab is what `play_scene` reports right after starting a game.

Checking scripts (`validate_script`, `lint_gdscript`, and the diagnostics of `create_script` and `edit_script`) adds nothing to the log; see [diagnostics](Script.md#diagnostics).

## Cursors

Every result has `next`, the sequence number of the newest entry the editor holds (whether or not it was returned). Pass it as `since` to the next call to get only what is new. `dropped` counts entries after `since` that the ring buffer no longer holds because more than 2000 came in between.

## `get_output_log`

Reads the log, oldest first.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `since` | integer ≥ 0 | 0 | Only entries after this cursor. 0 is the start of the buffer (or the last `clear_output`). |
| `kinds` | array | all | Any of `message`, `warning`, `error`. |
| `source` | string | `all` | `editor`, `game` or `all`. |
| `contains` | string | | Only entries whose text contains this (case-insensitive). |
| `limit` | integer 1 to 2000 | 200 | Maximum entries. |
| `tail` | boolean | `true` | Over the limit, return the newest entries. With `false` the oldest are returned and `next` is the last one returned, so the following call continues there. |

### Result

`{"entries": [{"seq", "time", "kind", "source", "text", "file"?, "line"?, "function"?, "engine_location"?}], "next", "truncated", "dropped", "game_log": "file" | "unavailable"}`.

### Examples

After a `clear_output`, a script printed a message, a warning and the same error twice:

```json
{
  "entries": [
    {"seq": 8, "time": 1796960189080, "kind": "message", "source": "editor", "text": "Spawned 3 enemies"},
    {
      "seq": 9, "time": 1796960189090, "kind": "warning", "source": "editor", "text": "Health below zero",
      "engine_location": "core/variant/variant_utility.cpp:1033",
      "file": "res://addons/godot_mcp_max/commands/internal_script_commands.gd", "line": 148, "function": "print_message"
    },
    {
      "seq": 10, "time": 1796960189095, "kind": "error", "source": "editor", "text": "Missing save file",
      "engine_location": "core/variant/variant_utility.cpp:1023",
      "file": "res://addons/godot_mcp_max/commands/internal_script_commands.gd", "line": 150, "function": "print_message"
    },
    {
      "seq": 11, "time": 1796960189095, "kind": "error", "source": "editor", "text": "Missing save file",
      "engine_location": "core/variant/variant_utility.cpp:1023",
      "file": "res://addons/godot_mcp_max/commands/internal_script_commands.gd", "line": 150, "function": "print_message"
    }
  ],
  "next": 11,
  "truncated": false,
  "dropped": 0,
  "game_log": "file"
}
```

The output of a game (`game_print.gd` prints, warns, calls `push_error()` and reads past the end of an array), `{"since": 11, "source": "game"}`:

```json
{
  "entries": [
    {"seq": 12, "time": 1796960189394, "kind": "message", "source": "game", "text": "fixture game says hello"},
    {"seq": 13, "time": 1796960189394, "kind": "warning", "source": "game", "text": "fixture game warning", "file": "res://script_fixture/game_print.gd", "line": 8, "function": "_ready"},
    {"seq": 14, "time": 1796960189394, "kind": "error", "source": "game", "text": "fixture game error", "file": "res://script_fixture/game_print.gd", "line": 9, "function": "_ready"},
    {"seq": 15, "time": 1796960189394, "kind": "error", "source": "game", "text": "Out of bounds get index '3' (on base: 'Array[int]')", "file": "res://script_fixture/game_print.gd", "line": 16, "function": "_fail"}
  ],
  "next": 15,
  "truncated": false,
  "dropped": 0,
  "game_log": "file"
}
```

### Errors

`invalid_params` for a negative `since`, an unknown or empty `kinds` list, an unknown `source` or a `limit` out of range.

## `get_editor_errors`

Errors, and warnings unless `include_warnings` is false, from the editor and the game, with the script location and the GDScript stack when the engine gave one. Consecutive entries with the same kind, source, text and location are folded into one with `count` and `last_seq`. Over the limit the newest are returned.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `since` | integer ≥ 0 | 0 | Only entries after this cursor. |
| `include_warnings` | boolean | `true` | Include warnings. |
| `limit` | integer 1 to 2000 | 100 | Maximum entries, after folding. |

### Result

`{"errors": [{"seq", "time", "kind", "source", "text", "file"?, "line"?, "function"?, "engine_location"?, "stack"?: [{"file", "line", "function"}], "count", "last_seq"?}], "next", "truncated", "dropped"}`. The stack is innermost first and holds up to 32 frames.

### Example

The game above, `{"since": 11, "include_warnings": false}`:

```json
{
  "errors": [
    {
      "seq": 14, "time": 1796960189394, "kind": "error", "source": "game", "text": "fixture game error",
      "file": "res://script_fixture/game_print.gd", "line": 9, "function": "_ready",
      "stack": [{"function": "_ready", "file": "res://script_fixture/game_print.gd", "line": 9}],
      "count": 1
    },
    {
      "seq": 15, "time": 1796960189394, "kind": "error", "source": "game", "text": "Out of bounds get index '3' (on base: 'Array[int]')",
      "file": "res://script_fixture/game_print.gd", "line": 16, "function": "_fail",
      "stack": [
        {"function": "_fail", "file": "res://script_fixture/game_print.gd", "line": 16},
        {"function": "_ready", "file": "res://script_fixture/game_print.gd", "line": 10}
      ],
      "count": 1
    }
  ],
  "next": 15,
  "truncated": false,
  "dropped": 0
}
```

A script that fails to parse when the game loads it is reported from the debugger, for example `{"kind": "error", "source": "game", "text": "Parser Error: Expected expression after \"+\" operator.", "file": "res://m/s.gd", "line": 7, "stack": [...], "count": 1}`.

### Errors

`invalid_params` for a negative `since`, a `limit` out of range or a non-boolean `include_warnings`.

## `clear_output`

Clears the log the tools read, so that later calls with `since: 0` start after this point, and clears the editor's Output panel. The panel has no API; the plugin presses the panel's own Clear button (found by its shortcut `editor/clear_output`), and reports `"panel_cleared": false` when it cannot. Entries are hidden from the tools, not lost for the editor.

### Result

`{"cleared_entries", "panel_cleared", "next"}`.

### Example

```json
{"cleared_entries": 7, "panel_cleared": true, "next": 7}
```

## `execute_editor_script`

The escape hatch: runs GDScript inside the editor process when no other tool does the job. `code` is the body of a function; it may use `return` and `await`, and may be indented with tabs or spaces (consistently).

It runs with the editor's full rights: it can read, change and delete anything the editor can, including files outside the project. Changes are **not** on the undo history unless the code itself uses `EditorInterface.get_editor_undo_redo()`, and a scene changed without undo/redo is not marked unsaved. Keep this toolset switched off (`--toolsets`) where that is not wanted.

Available in the code: `EditorInterface` and every engine singleton, `scene` (the edited scene root, or `null`) and `tree` (the `SceneTree`).

How it works: the code is wrapped in a throwaway `@tool` script that is never written to disk. It is checked first with the editor's GDScript language server, so a compile error logs nothing to the editor's log; analyzer warnings in the snippet are switched off. The function is then started and the call waits, frame by frame, until it returns or `timeout_ms` passes. `print()` output and errors the snippet causes are taken from the log buffer; error lines are counted in your code.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `code` | string | | Function body. At most 1 MiB. |
| `timeout_ms` | integer 1 to 120000 | 10000 | How long to wait for the code to finish. |

### Result

`{"returned", "output": [lines], "errors": [{"line", "message"}], "warnings", "duration_ms"}`. `returned` uses the [value encoding](Values.md).

### Examples

`print("hi")` then `return {"node": scene, "position": Vector3(1, 2, 3)}` on `main.tscn`:

```json
{
  "returned": {"node": {"$node": ".", "class": "Node3D"}, "position": "Vector3(1, 2, 3)"},
  "output": ["hi"],
  "errors": [],
  "warnings": [],
  "duration_ms": 20
}
```

A runtime error stops the code; the editor keeps running and earlier output is kept. `print("before")`, then `var n: Node = null`, then `var name := n.get_name()` and `return name`:

```json
{
  "returned": null,
  "output": ["before"],
  "errors": [{"line": 3, "message": "Cannot call method 'get_name' on a null value."}],
  "warnings": [],
  "duration_ms": 14
}
```

### Errors

- `invalid_params`: empty or missing `code`, `timeout_ms` out of range, or a compile error, with `data.errors: [{"line", "column", "message"}]` counted in your code.
- `timeout`: the code did not finish in time. It may still be running in the editor (for example an `await` that never resumes); `data` holds the output and errors so far.

## `get_signals`

Lists the signals of a node in the edited scene (or in `scene`), with their arguments, the class or script that declares each, and their connections.

Connections the editor makes to watch the node (the Scene dock, the inspector) are not part of the scene and are left out; their number is in `editor_connections_hidden`. A connection's `target` is a node path relative to the scene root, an absolute path for a node outside the scene, or `{"$object": class}`; `saved` is true when the connection is stored in the scene file (`CONNECT_PERSIST` and both ends in the scene).

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `scene` | string | current scene | Scene to read; opened if needed. |
| `path` | string | | Node path relative to the scene root. |
| `include_inherited` | boolean | `true` | With `false`, only signals the node's script declares (or, without a script, its class). |
| `connected_only` | boolean | `false` | Only signals with connections. |
| `filter` | string | | Only signals whose name contains this (case-insensitive). |

### Result

`{"path", "type", "script"?, "scene", "signals": [{"name", "arguments": [{"name", "type"}], "defined_in", "connections": [{"target", "method", "flags", "binds", "unbinds", "saved"}]}], "editor_connections_hidden"?}`.

### Example

`{"scene": "res://node_fixture/nodes.tscn", "path": "Timer", "connected_only": true}`:

```json
{
  "path": "Timer",
  "type": "Timer",
  "scene": "res://node_fixture/nodes.tscn",
  "signals": [
    {
      "name": "timeout",
      "arguments": [],
      "defined_in": "Timer",
      "connections": [
        {"target": "Receiver", "method": "_on_timeout", "flags": 2, "binds": [], "unbinds": 0, "saved": true},
        {"target": "World/Mover", "method": "_on_timeout", "flags": 2, "binds": [], "unbinds": 0, "saved": true}
      ]
    }
  ],
  "editor_connections_hidden": 7
}
```

### Errors

`invalid_params` without `path`; `not_found` for a node that does not exist (with close paths); `no_scene_open` without a scene.

## `get_unsaved_state`

Which open scenes and script editor buffers have unsaved changes. A scene that was never saved has `path: null`. The script editor exposes its buffers from Godot 4.7; before that `scripts` is `null` with a `note`.

### Result

`{"scenes": [{"path", "root", "unsaved", "current"}], "scripts": [{"path", "unsaved"}] | null, "any_unsaved", "note"?}`.

### Example

```json
{
  "scenes": [
    {"path": "res://main.tscn", "root": "Main", "unsaved": true, "current": false},
    {"path": "res://scene_fixture/level.tscn", "root": "Level", "unsaved": true, "current": false},
    {"path": "res://scene_fixture/enemy.tscn", "root": "Enemy", "unsaved": false, "current": true}
  ],
  "scripts": [{"path": "res://game.gd", "unsaved": false}],
  "any_unsaved": true
}
```

## `save_all`

Saves every open scene with unsaved changes and every unsaved script buffer (Godot 4.7 for scripts). Scenes that were never saved have no path; they are skipped and listed (save them with `save_scene`). No dialog is shown; the scene that was current stays current.

Saving a scene also makes the editor save the script editor's buffers, so a script saved that way is listed in `saved_scripts` too.

### Result

`{"saved_scenes", "saved_scripts", "skipped": [{"root", "reason"}], "note"?, "dialogs"?}`.

### Example

```json
{"saved_scenes": ["res://main.tscn", "res://scene_fixture/level.tscn"], "saved_scripts": [], "skipped": []}
```

A scene that was never saved: `{"saved_scenes": [], "saved_scripts": [], "skipped": [{"root": "Unsaved", "reason": "The scene has never been saved, so it has no path. Save it with save_scene and save_as."}]}`.

## `reload_project`

Without `restart`: rescans the project files, waits for the scan and any import, and reloads the open scenes and script tabs whose files changed on disk. Scenes and scripts with unsaved changes are kept as they are and listed in `kept_unsaved`. Which scenes changed is decided by a SHA-256 of each open scene file, recorded when it is opened or saved. Script tabs are reloaded from Godot 4.7 (the script editor API it needs); before that they are left as they are and the result has a `note` saying so.

With `restart: true`: restarts the editor. The new editor is a new process (new pid) with the same command line: the editor's own restart drops `--headless` and `--lsp-port`, so the plugin puts them back (otherwise a headless editor would come back with a window). The call returns when the new editor's plugin answers, usually after 2 to 4 seconds. It refuses when anything is unsaved, unless `save: true` (save first; a scene that was never saved blocks it) or `discard_unsaved: true` (close without saving), and while a game started from the editor runs. If the editor asks a question instead of restarting, the dialog is closed and the call fails with `editor_busy` and the dialog text.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `restart` | boolean | `false` | Restart the editor instead of rescanning. |
| `save` | boolean | `false` | With `restart`: save unsaved scenes and scripts first. |
| `discard_unsaved` | boolean | `false` | With `restart`: drop unsaved changes. |

### Result

Rescan: `{"rescanned": true, "duration_ms", "reloaded", "kept_unsaved", "dialogs"?}`. Restart: `{"restarted": true, "duration_ms", "pid", "previous_pid"}`.

### Examples

A scene and an open script changed on disk while `main.tscn` has an unsaved edit and changed on disk too:

```json
{"rescanned": true, "duration_ms": 90, "reloaded": ["res://scene_fixture/level.tscn", "res://scene_fixture/plain.gd"], "kept_unsaved": ["res://main.tscn"]}
```

Restart: `{"restarted": true, "duration_ms": 2278, "pid": 74529, "previous_pid": 74411}`.

### Errors

- `editor_busy`: unsaved changes (listed in `data.scenes`, `data.new_scenes`, `data.scripts`), a running game, or the editor asked a question (`data.dialogs`).
- `invalid_params`: `save` and `discard_unsaved` together, or either without `restart`.
- `timeout`: the scan did not finish within 120 s, or no new editor answered within 180 s.

## `reload_plugin`

Disables and enables this plugin so changed plugin scripts take effect, then reconnects. Before anything is disabled, every changed plugin script is checked with the language server; if one does not compile the call fails with `invalid_params` and the running plugin stays as it was. The reload is done by a small helper node outside the plugin (the plugin cannot disable itself in the middle of its own call); scripts the plugin preloads are given their new code before the plugin is enabled again. The connection drops; the server waits for the endpoint file to show the new plugin instance's token and connects again.

### Result

`{"reloaded": true, "plugin_version", "duration_ms", "recompiled": [changed scripts]}`.

### Example

```json
{"reloaded": true, "plugin_version": "0.1.0", "duration_ms": 247, "recompiled": []}
```

## `set_auto_dismiss`

Closes blocking editor dialogs (alerts, confirmations, dependency errors: any visible exclusive `AcceptDialog`) as soon as they appear, with the action `cancel` (default) or `accept`, and records each one. Off by default; it ends when the editor or the plugin restarts. Without arguments it only returns the state. The plugin looks for new dialogs every 0.1 s.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `enabled` | boolean | unchanged | Turn closing on or off. |
| `action` | string | `cancel` | `cancel` or `accept`. |

### Result

`{"enabled", "action", "dismissed": [{"time", "title", "text", "class", "action"}]}` (the last 50).

### Example

The editor's own error dialog for an unparsable scene, closed with `accept`:

```json
{
  "enabled": true,
  "action": "accept",
  "dismissed": [
    {"time": 1796962970273, "title": "Alert!", "text": "Error while parsing file 'broken.tscn'.", "class": "AcceptDialog", "action": "accept"}
  ]
}
```

## `show_editor_dock`

Brings a part of the editor to the front: a main screen (`2D`, `3D`, `Script`, `Game`, `Asset Store`), a dock (`Scene`, `FileSystem`, `Inspector`, `Signals`, `Groups`, `History`, `Import`, ...) or a bottom panel (`Output`, `Debugger`, `Audio`, `Animation`, `Shader Editor`, ...). Names match without case; `node` is accepted for the Signals dock (Godot 4.7 split the Node dock). Docks and bottom panels use the `EditorDock` API of Godot 4.6; on 4.5 only main screens work.

### Result

`{"shown", "kind": "main_screen" | "dock" | "bottom_panel"}`, for example `{"shown": "Output", "kind": "bottom_panel"}`.

### Errors

`not_found` for an unknown name, with the available names in `data.available`; `unsupported_version` for a dock on Godot 4.5.

## `get_editor_camera`

Reads the editor's view (not a `Camera3D` in the scene).

3D: `{"position", "rotation_degrees", "fov", "projection", "size"?, "camera_position"?, "near", "far", "distance", "pivot"}`. `position` is the eye point. In an orthogonal view the camera node sits far behind the orbit pivot (half the far distance), so `position` is the eye point `distance` in front of the pivot and `camera_position` is the node. `distance` and `pivot` are known in an orthogonal view and right after `set_editor_camera`; in a perspective view the user has moved since, they are `null` (a perspective camera does not show how far its pivot is).

2D (`viewport: "2d"`): `{"offset", "zoom"}`, where `offset` is the canvas point at the top-left corner. The 2D values update only while the 2D screen is shown.

### Example

```json
{
  "position": "Vector3(3, 4, 5)",
  "rotation_degrees": "Vector3(-34.4499, 30.963575, 0)",
  "fov": 70.01,
  "projection": "perspective",
  "near": 0.05,
  "far": 4000.01,
  "distance": 7.0710682,
  "pivot": "Vector3(0, 0, 0)"
}
```

## `set_editor_camera`

The 3D view has no public API to set; the plugin moves it with the editor's own navigation, sending mouse drags and View menu items to the 3D viewport, so the view stays where it was put when the user orbits, pans or zooms afterwards (tested: an orbit after a set turns around the pivot that was set). Tested in a headless editor (the reported state) and in a windowed editor, where screenshots of a scene with two coloured boxes show them where the camera puts them: on the left and right from the front, swapped from behind, larger from closer; in 2D, `focus` centres the named node and `offset`/`zoom` move and scale the view. In a windowed editor real mouse input during the call can disturb the drags; leave the mouse alone for the 2 to 3 seconds a 3D call takes.

3D parameters: `position` (eye point), `rotation_degrees` (pitch `x` within ±89.95, yaw `y`, roll `z` must be 0) or `look_at` (a point to face), `focus` (a node path to frame), `distance` (from the eye to the orbit pivot), `fov` (1 to 179), `projection` (`perspective` or `orthogonal`). Without `position`, `look_at` or `focus` the pivot stays where it is, so a projection, field of view or angle change keeps the view centred. Vectors are `[x, y, z]`, `{x, y, z}` or `"Vector3(x, y, z)"`.

2D parameters: `offset`, `zoom` (0.01 to 256), `focus` (a `CanvasItem` to centre on). The 2D view uses the editor's own `center_at` and zoom widget.

Both switch to the matching main screen (`"main_screen"` in the result when they did) and return the new state like `get_editor_camera`. A call takes about 2 to 3 seconds in 3D.

### Example

`{"position": [3, 4, 5], "look_at": [0, 0, 0]}` returns the state shown under `get_editor_camera` above.

### Errors

`invalid_params` for `rotation_degrees` with `look_at`, `focus` with `position` or `look_at`, a roll, a pitch beyond ±89.95, values out of range, 2D values for the 3D view and the reverse, or nothing to change; `not_found` for a `focus` node that does not exist; `internal` when the view did not reach the requested state (the state reached is in `data.state`).

## `get_editor_screenshot`

Needs a windowed editor. Tested in one (`npm run test:windowed`, `windowed/editor-screenshots.test.ts`): the 3D and 2D views of scenes with known colours show those colours where they should be. An idle editor redraws only when something changes, so the tool asks the editor to redraw and waits up to 5 seconds for a drawn frame (`timeout` otherwise).

Captures the whole editor window (`target: "editor"`, the root viewport), the 3D viewport (`"3d"`, its `SubViewport`) or the 2D viewport (`"2d"`, the window cropped to the 2D view, so the editor's overlays are included) and returns it as an image block plus JSON, scaled so the longer side is at most `max_size`. The PNG is kept at `save_path` (a `res://` `.png`) or in `.godot/mcp_max/screenshots/`, where the newest 20 are kept; `compare_screenshots` reads both. Images over 5 MB are not inlined (`image_omitted` says so); the file is still written.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `target` | string | `editor` | `editor`, `3d` or `2d`. |
| `max_size` | integer 1 to 4096 | 1280 | Longest side in pixels. |
| `save_path` | string | | `res://` path of a `.png` to keep the screenshot at. |

### Result

An image content block (PNG), and `{"path", "width", "height", "original_width", "original_height", "target"}`.

### Errors

`headless_editor` in a headless editor: `{"code": "headless_editor", "message": "Editor screenshots need a windowed editor; this editor runs headless (--headless), so it draws nothing to capture.", "data": {"display_server": "headless"}}`. `invalid_params` for a bad `target`, `max_size` or `save_path`.

## `compare_screenshots`

Compares two images pixel by pixel. A pixel's difference is the largest absolute difference of its four channels; it counts as changed when that is above `tolerance`. Images of different sizes are compared after scaling `b` to the size of `a` (`same_size: false`). The editor decodes the images; the server does the comparison (a 1920x1080 pair takes about 60 ms).

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `a`, `b` | string | | PNG, JPG or WebP: a `res://` path, or a file in `.godot/mcp_max/screenshots/`, `.godot/mcp_max/captures/` or `.godot/mcp_max/recordings/` (see [Runtime](Runtime.md#pictures-of-the-game)). |
| `tolerance` | integer 0 to 255 | 8 | Per-channel difference that still counts as the same. |
| `grid` | integer 1 to 64 | 4 | Regions per side. |
| `diff_path` | string | | `res://` path of a `.png` to write: changed pixels red, the rest of `b` dimmed. |

### Result

`{"same_size", "width", "height", "changed_ratio", "mean_difference", "max_difference", "bounding_box": {"x", "y", "width", "height"} | null, "regions": [{"row", "column", "changed_ratio"}], "identical", "diff_path"?}`.

### Example

A 30x15 rectangle changed in a 100x80 image, `{"grid": 2, "diff_path": "res://shots/diff.png"}`:

```json
{
  "same_size": true,
  "width": 100,
  "height": 80,
  "changed_ratio": 0.05625,
  "mean_difference": 9.5625,
  "max_difference": 170,
  "bounding_box": {"x": 10, "y": 20, "width": 30, "height": 15},
  "regions": [
    {"row": 0, "column": 0, "changed_ratio": 0.225},
    {"row": 0, "column": 1, "changed_ratio": 0},
    {"row": 1, "column": 0, "changed_ratio": 0},
    {"row": 1, "column": 1, "changed_ratio": 0}
  ],
  "identical": false,
  "diff_path": "res://shots/diff.png"
}
```

### Errors

`not_found` for a missing image; `invalid_params` for a file that is not a PNG, JPG or WebP, a path inside `.godot/` other than those three folders, a path outside the project, or a `diff_path` that is not a writable `.png`.
