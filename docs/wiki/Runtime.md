# Runtime

Tools for the game the editor is running: its live scene tree, property values, running GDScript in it, waiting for nodes, autoloads, performance monitors, pictures of what it draws, values and signals over time, its speed, its UI (finding and clicking what a player sees) and its world (nearby nodes, walking a character with simulated input). All are in the `runtime` toolset and need Godot 4.5 or newer. Every tool except `get_editor_performance` needs a game started from the editor (`play_scene`, or the editor's own Run buttons).

| Tool | Status | Purpose |
|---|---|---|
| [`get_game_scene_tree`](#get_game_scene_tree) | stable | The running game's node tree, with filters by type and group. |
| [`get_game_node_properties`](#get_game_node_properties) | stable | A node's current property values in the game. |
| [`batch_get_properties`](#batch_get_properties) | stable | Properties of up to 100 nodes, read in the same frame. |
| [`set_game_node_property`](#set_game_node_property) | stable | Change a property in the running game (not saved). |
| [`execute_game_script`](#execute_game_script) | stable | Run GDScript inside the running game. |
| [`wait_for_node`](#wait_for_node) | stable | Wait until a node exists, is gone, or has a property value. |
| [`find_nodes_by_script`](#find_nodes_by_script) | stable | Nodes that use a script or a script class, subclasses included. |
| [`get_autoload`](#get_autoload) | stable | The autoloads as the game has them, or one autoload's properties. |
| [`get_performance_monitors`](#get_performance_monitors) | stable | The game's Performance monitors, once or over several frames. |
| [`get_editor_performance`](#get_editor_performance) | stable | The editor's own Performance monitors. |
| [`get_game_screenshot`](#get_game_screenshot) | stable | Screenshot of the running game, as an image (windowed game only). |
| [`capture_frames`](#capture_frames) | stable | A few frames of the running game, as images (windowed game only). |
| [`record_frames`](#record_frames) | stable | The running game recorded to numbered PNG files (windowed game only). |
| [`monitor_properties`](#monitor_properties) | stable | Sample node properties every frame for a time, with a summary. |
| [`watch_signals`](#watch_signals) | stable | Record signal emissions with their arguments. |
| [`set_game_speed`](#set_game_speed) | stable | Change the time scale, pause the tree or change the physics rate. |
| [`find_ui_elements`](#find_ui_elements) | stable | The controls a player can see and use, with text, rect, state and items. |
| [`click_button_by_text`](#click_button_by_text) | stable | Click a visible button, tab or list item by its text, through the real input path. |
| [`find_nearby_nodes`](#find_nearby_nodes) | stable | Nodes within a radius of a node or position, nearest first. |
| [`navigate_to`](#navigate_to) | stable | Walk a character to a target with simulated movement input. |
| [`move_to`](#move_to) | stable | Teleport a node (test set-up), or walk it there with input. |

Simulated keys, mouse and actions, and input recording, are on the [Input](Input.md) page (`input` toolset); assertions and scripted playtests on the [Testing](Testing.md) page (`testing` toolset).

The three picture tools need a game with a window; see [Pictures of the game](#pictures-of-the-game). `get_shader_params` and `set_shader_param` with `game: true` also talk to the running game; they are described on the [Shader](Shader.md) page.

All examples are real results from a headless Godot 4.7.2 editor running the runtime test fixture (`test/fixtures/runtime/`) as a headless game; long floats are shortened in places.

## The game bridge

The editor plugin talks to the game through one autoload, `GodotMcpMaxBridge` (`res://addons/godot_mcp_max/runtime/game_bridge.gd`), over the channel the Godot debugger already uses between the editor and a game it runs. Nothing else is opened: no port, no file the game reads at startup.

- **Registered when the plugin is enabled.** Enabling Godot MCP Max under Project Settings > Plugins adds the autoload (Godot stores it as a `uid://` path) and saves `project.godot`; disabling the plugin removes it. An ordinary editor start changes nothing, so a project is not rewritten just by opening it. `reload_plugin` keeps the entry as it is; for a project whose plugin was enabled before the bridge existed it adds the missing entry (without an undo step, so a restart afterwards asks nothing). An editor restart or crash never doubles it. A tool called while a game runs without the bridge answers `game_not_running` with `data: {"session_active": true, "bridge": false}` and the hint to call `reload_plugin` (or to disable and enable the plugin) and play again.
- **Inert outside the editor's debugger.** In a game started without the editor's debugger (an exported release build, or `godot --path ...` from a terminal) the node does nothing: no child nodes, no processing, no message capture, and none of the addon's other scripts are loaded. The script has no preloads, so it compiles on its own.
- **Protocol.** Each call has an id; the game answers with the result or an error of the same shape the editor uses (`code`, `message`, `hint`, `data`). The game sends a hello first, with the protocol version (1), its process id, Godot version and display server; a call made while the game is still starting waits up to 5 s for that hello. Parameters or results whose JSON text is over 1 MB travel as a temporary JSON file in `.godot/mcp_max/tmp/`, which the reader removes at once (a 2 MB string goes either way).
- **Timing.** A small call takes about 30 to 55 ms from the server; a tree of 200 nodes about 35 ms.

### Errors every runtime tool can return

| Code | When | What to do |
|---|---|---|
| `game_not_running` | No game is running, or the running game has no bridge (`data.bridge: false`). | Start one with `play_scene`; for the bridge, see above. |
| `game_paused` | The game is stopped in the Godot debugger: at a script error (`data.reason: "error"`), a `breakpoint` statement or the editor's Pause button (`"breakpoint"`). `data.stack` is the GDScript stack where it stopped (`[{"file", "line", "function"}]`) and `data.error` the error. A stopped game still answers this right away; it cannot run anything that needs a frame. | Continue it in the editor's debugger, or stop it with `stop_scene` and fix the error. |
| `game_exited` | The game ended (quit or crashed) during the call. The call ends at once, within about half a second. | Check the log (`get_editor_errors`) and play again. |
| `timeout` | The game did not answer in time. | |
| `invalid_params` with `data: {"instances": n}` | `instance` is not below the number of running games. | |

Example: a call while the fixture is stopped at a script error.

```json
{
  "code": "game_paused",
  "message": "The game is stopped in the debugger at a script error at res://runtime_fixture/main.gd:68: Out of bounds get index '3' (on base: 'Array')",
  "hint": "Continue the game from the editor's debugger (Continue, F12), or end it with stop_scene and fix the error first.",
  "data": {
    "reason": "error",
    "stack": [{"file": "res://runtime_fixture/main.gd", "line": 68, "function": "_explode"}],
    "error": {"message": "Out of bounds get index '3' (on base: 'Array')", "file": "res://runtime_fixture/main.gd", "line": 68, "function": "_explode"}
  }
}
```

A paused scene tree (`get_tree().paused = true`) is not a stopped game: the bridge keeps answering, and `get_game_scene_tree` reports `"paused": true`.

### Several games at once

With Debug > Customize Run Instances (Run Multiple Instances) the editor starts several games. Every game tool takes an optional `instance` (0 to 63, default 0): the order of the editor's debugger sessions, which is the order the games connected. The editor reads the instance setting when it starts.

### Keeping the addon out of an export

The bridge does nothing in a game without the editor's debugger, so leaving the addon in an export is harmless; it only adds the addon's script files to the package. To leave it out:

- **Leave out everything except the bridge script.** In the export preset's Resources tab, add to "Filters to exclude files/folders": `addons/godot_mcp_max/commands/*, addons/godot_mcp_max/core/*, addons/godot_mcp_max/headless/*, addons/godot_mcp_max/plugin.gd, addons/godot_mcp_max/runtime/game_commands.gd, addons/godot_mcp_max/runtime/game_exec.gd, addons/godot_mcp_max/runtime/game_capture.gd, addons/godot_mcp_max/runtime/game_logger.gd, addons/godot_mcp_max/runtime/game_input.gd, addons/godot_mcp_max/runtime/game_observe.gd, addons/godot_mcp_max/runtime/game_recorder.gd, addons/godot_mcp_max/runtime/game_ui.gd, addons/godot_mcp_max/runtime/game_world.gd, addons/godot_mcp_max/runtime/game_testing.gd, addons/godot_mcp_max/runtime/performance_monitors.gd` (every file of `runtime/` except `game_bridge.gd`). The autoload still finds `runtime/game_bridge.gd`, which needs nothing else. (A test checks that a game with only that file left starts without errors.)
- **Or remove the autoload for the export.** Disable the plugin before exporting (that removes the entry) and enable it again afterwards. Excluding `addons/godot_mcp_max/*` entirely while the entry is registered makes the exported game log an error at startup that the autoload script is missing; the game still runs.

## `get_game_scene_tree`

The live node tree of the running game, as it is now: nodes created at runtime are included, and paths are absolute.

### Node paths in the game

Paths are absolute from the root (`"/root/Main/Enemies/Boss"`, `"/root/RuntimeState"` for an autoload) or relative to the current scene (`"Enemies/Boss"`, `"."` for the scene root; a leading scene-root name such as `"Main/Enemies"` also works). Results always use absolute paths. A path that does not resolve is `not_found` with close paths in `data.suggestions`.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `root` | string | current scene | Node to start from. `"/root"` includes the autoloads. |
| `max_depth` | integer 1 to 64 | 6 | Levels to list, the start node being 1. |
| `limit` | integer 1 to 5000 | 500 | Most nodes to return, breadth-first. |
| `include_properties` | array of strings, at most 50 | | Properties to read on every node that has them. |
| `filter_type` | string | | Only nodes of this engine class or script `class_name`, subclasses included. |
| `filter_group` | string | | Only nodes in this group. |
| `instance` | integer 0 to 63 | 0 | Which running game. |

### Result

`{"root", "total_nodes", "returned_nodes", "truncated", "current_scene", "paused", "matched_nodes"?}`. A node is `{"name", "type", "path", "script"?, "instance"? (the scene file it was instanced from), "groups"? (engine-internal groups left out), "visible"? (CanvasItem, Node3D and Window), "properties"?, "children", "children_omitted"?, "matched"?}`. With a filter only matching nodes (`matched: true`) and the ancestors that lead to them are listed.

### Examples

`{"root": "Enemies", "include_properties": ["hp"]}`:

```json
{
  "root": {
    "name": "Enemies", "type": "Node2D", "path": "/root/Main/Enemies", "visible": true,
    "children": [
      {"name": "Enemy1", "type": "Sprite2D", "path": "/root/Main/Enemies/Enemy1", "script": "res://runtime_fixture/enemy.gd", "groups": ["enemies"], "visible": true, "properties": {"hp": 10}, "children": []},
      {"name": "Enemy2", "type": "Sprite2D", "path": "/root/Main/Enemies/Enemy2", "script": "res://runtime_fixture/enemy.gd", "groups": ["enemies"], "visible": false, "properties": {"hp": 3}, "children": []},
      {"name": "Boss", "type": "Sprite2D", "path": "/root/Main/Enemies/Boss", "script": "res://runtime_fixture/boss.gd", "groups": ["enemies", "bosses"], "visible": true, "properties": {"hp": 10}, "children": []}
    ]
  },
  "total_nodes": 4, "returned_nodes": 4, "truncated": false, "current_scene": "/root/Main", "paused": false
}
```

`{"filter_group": "bosses"}`:

```json
{
  "root": {
    "name": "Main", "type": "Node2D", "path": "/root/Main", "script": "res://runtime_fixture/main.gd", "instance": "res://runtime_fixture/main.tscn", "visible": true,
    "children": [{"name": "Enemies", "type": "Node2D", "path": "/root/Main/Enemies", "visible": true,
      "children": [{"name": "Boss", "type": "Sprite2D", "path": "/root/Main/Enemies/Boss", "script": "res://runtime_fixture/boss.gd", "groups": ["enemies", "bosses"], "visible": true, "children": [], "matched": true}]}]
  },
  "total_nodes": 12, "returned_nodes": 3, "truncated": false, "current_scene": "/root/Main", "paused": false, "matched_nodes": 1
}
```

## `get_game_node_properties`

Reads the current values of a node's properties in the running game, script variables included (exported or not). Values use the [value encoding](Values.md); `type` is the type of the value (`"Array[int]"` for typed arrays, the class for objects).

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `path` | string | | The node. |
| `names` | array of strings, at most 200 | all readable | Properties to read, also indexed ones (`"position:x"`, `"mesh:size"`). An unknown name is `not_found` with suggestions. |
| `changed_only` | boolean | `false` | Only values that differ from the class default, or for exported script variables from the script's default. Script variables that are not exported always count as changed. |
| `limit` | integer 1 to 1000 | 200 | Most properties to return. |
| `instance` | integer 0 to 63 | 0 | Which running game. |

### Result

`{"path", "type", "script"?, "properties": {"name": {"value", "type"}}, "total", "truncated"}`.

### Examples

`{"path": "Mover", "names": ["position", "speed", "visible"]}` (the mover moves every frame):

```json
{
  "path": "/root/Main/Mover", "type": "Node2D", "script": "res://runtime_fixture/mover.gd",
  "properties": {
    "position": {"value": "Vector2(108.12139, 20)", "type": "Vector2"},
    "speed": {"value": 60, "type": "float"},
    "visible": {"value": true, "type": "bool"}
  },
  "total": 3, "truncated": false
}
```

`{"path": "Mover", "names": ["sped"]}` is `not_found`: `"Node2D has no property sped."`, hint `"Did you mean speed?"`, `data: {"property": "sped", "suggestions": ["speed"]}`.

## `batch_get_properties`

Reads properties of up to 100 nodes in the same frame, so the values fit together (positions of several moving nodes, for example). A node that does not exist gives `found: false`; names a node does not have are listed in `missing`. Neither fails the call.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `queries` | array of `{"path", "names"}`, 1 to 100 | | Nodes and the properties to read on each (`names`: 1 to 200 strings). |
| `instance` | integer 0 to 63 | 0 | Which running game. |

### Result

`{"results": [{"path", "found", "properties": {"name": {"value", "type"}}, "missing"}], "frame"}`. `frame` is the engine frame the values were read in. `path` is absolute when the node was found, else as given.

### Example

```json
{
  "results": [
    {"path": "/root/Main/Mover", "found": true, "properties": {"position:x": {"value": 111.87, "type": "float"}}, "missing": []},
    {"path": "Ghost", "found": false, "properties": {}, "missing": ["visible"]},
    {"path": "/root/RuntimeState", "found": true, "properties": {"score": {"value": 42, "type": "int"}}, "missing": ["nope"]}
  ],
  "frame": 224
}
```

## `set_game_node_property`

Sets a property of a node in the running game. The change exists only in the running game: it is not saved to the scene, not on the editor's undo history, and gone when the game restarts. Use `update_property` ([Node](Node.md)) to change the scene itself.

`value` is read for the property's type exactly like `update_property` reads it (see [Values](Values.md)): `[x, y]` or `"Vector2(1, 2)"`, `"#ff0000"` or colour names, enum names, flag name lists, `res://` paths for resources, `null` to clear an object property. Indexed paths set one component (`"position:x"`, `"modulate:a"`) or a property of a resource the node holds (`"mesh:size"`; the resource is changed in place, so other nodes sharing it see the change). Script setters run. Read-only properties and values of the wrong type are refused with `invalid_params` before anything changes.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `path` | string | | The node. |
| `property` | string | | Property name or indexed path. |
| `value` | any | | The new value (required; `null` clears an object property). |
| `instance` | integer 0 to 63 | 0 | Which running game. |

### Result

`{"path", "property", "old_value", "value", "type"}`; `value` is read back after setting it.

### Examples

`{"path": "Mover", "property": "speed", "value": 120}`:

```json
{"path": "/root/Main/Mover", "property": "speed", "old_value": 60, "value": 120, "type": "float"}
```

`{"path": "Enemies/Enemy1", "property": "modulate", "value": "#ff0000"}`:

```json
{"path": "/root/Main/Enemies/Enemy1", "property": "modulate", "old_value": "Color(1, 1, 1, 1)", "value": "Color(1, 0, 0, 1)", "type": "Color"}
```

## `execute_game_script`

Runs GDScript inside the running game: the runtime twin of [`execute_editor_script`](Editor.md#execute_editor_script). `code` is the body of a function; it may use `return` and `await`, and may be indented with tabs or spaces (consistently). It can change anything in the game; nothing is saved to the project.

Available in the code: `scene` (the current scene), `tree` (the `SceneTree`), every autoload by name, every engine singleton and script class.

How it works: the editor wraps the code and checks it with its GDScript language server first, so a compile error is reported with lines and columns counted in your code and the game is not touched. The game then compiles the wrapper as a script with no file and runs it. `print()` output during the call is captured. A runtime error stops a game started from the editor in the Godot debugger; the tool then lets the game continue, the code stops at the error, and the result lists the error with its line and has `resumed_after_error: true`. The game keeps running.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `code` | string | | Function body. At most 1 MiB. |
| `timeout_ms` | integer 1 to 120000 | 10000 | How long to wait for the code to finish. On timeout the code may still be running in the game; the error's data has the output so far. |
| `instance` | integer 0 to 63 | 0 | Which running game. |

### Result

`{"returned", "output": [lines], "errors": [{"line", "message"}], "warnings", "duration_ms", "resumed_after_error"?}`. `returned` uses the [value encoding](Values.md); nodes are `{"$node": absolute path, "class"}`.

### Examples

`print("hp: ", scene.get_node("Enemies/Boss").hp)` then `return {"scene": scene, "paused": tree.paused}`:

```json
{"returned": {"scene": {"$node": "/root/Main", "class": "Node2D"}, "paused": false}, "output": ["hp: 10"], "errors": [], "warnings": [], "duration_ms": 1}
```

A runtime error on line 3 (`n.call("no_such_method")`):

```json
{
  "returned": null,
  "output": ["before"],
  "errors": [{"line": 3, "message": "Invalid call. Nonexistent function 'no_such_method (via call)' in base 'Node2D (main.gd)'."}],
  "warnings": [], "duration_ms": 64, "resumed_after_error": true
}
```

A compile error is `invalid_params`: `"The code does not compile. Line 2: Expected expression after \"+\" operator."`, with `data.errors: [{"line": 2, "column": 10, "message": ...}]`.

## `wait_for_node`

Waits until the running game has a node, checking every frame. Give exactly one of `path`, `group` (any node in it) or `type` (engine class or script `class_name`). With `gone: true` it waits until no such node exists; with `property` and `equals` it waits until the node's property has that value (`equals` is read for the property's type; floats, vectors and colours compare approximately). A condition not met in time is a normal result with `found: false`.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `path` | string | | Node path to wait for. |
| `group` | string | | Group to wait for a member of. |
| `type` | string | | Class or `class_name` to wait for. An unknown class is `invalid_params`. |
| `timeout_ms` | integer 0 to 60000 | 5000 | How long to wait. 0 checks once. |
| `gone` | boolean | `false` | Wait until the node no longer exists. Not with `property`. |
| `property` | string | | Property to compare; needs `equals`. |
| `equals` | any | | Value the property must have. |
| `instance` | integer 0 to 63 | 0 | Which running game. |

### Result

`{"found", "waited_ms", "path"? (the node, when one exists), "value"? (the property's current value)}`.

### Examples

`{"path": "LateNode", "timeout_ms": 5000}` (the fixture adds `LateNode` 1.5 s after it starts): `{"found": true, "waited_ms": 428, "path": "/root/Main/LateNode"}`.

`{"path": "Data", "property": "count", "equals": 7}`: `{"found": true, "waited_ms": 0, "path": "/root/Main/Data", "value": 7}`.

`{"group": "nobody", "timeout_ms": 200}`: `{"found": false, "waited_ms": 200}`.

## `find_nodes_by_script`

Lists the nodes of the running game (autoloads included) that use a script, given as a `res://` path or a `class_name`. With `include_subclasses` nodes whose script extends it are included too. An unknown `class_name` is `not_found` with suggestions; a file that is not a script is `invalid_params`.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `script` | string | | `res://` path of the script, or its `class_name`. |
| `include_subclasses` | boolean | `true` | Include scripts that extend it. |
| `limit` | integer 1 to 5000 | 100 | Most nodes to return. |
| `instance` | integer 0 to 63 | 0 | Which running game. |

### Result

`{"script", "nodes": [{"path", "type", "script"}], "total", "truncated"}`, in tree order.

### Example

`{"script": "FixtureRuntimeEnemy"}` (`boss.gd` extends `enemy.gd`):

```json
{
  "script": "res://runtime_fixture/enemy.gd",
  "nodes": [
    {"path": "/root/Main/Enemies/Enemy1", "type": "Sprite2D", "script": "res://runtime_fixture/enemy.gd"},
    {"path": "/root/Main/Enemies/Enemy2", "type": "Sprite2D", "script": "res://runtime_fixture/enemy.gd"},
    {"path": "/root/Main/Enemies/Boss", "type": "Sprite2D", "script": "res://runtime_fixture/boss.gd"}
  ],
  "total": 3, "truncated": false
}
```

## `get_autoload`

Without `name`: the project's autoloads as the running game has them, in load order, the bridge among them. An autoload that failed to load has `"path": null` and `"loaded": false`, and no `type`. With `name`: that autoload's properties, read like `get_game_node_properties`.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `name` | string | | Autoload name. An unknown name is `not_found` with suggestions. |
| `names` | array of strings | all readable | With `name`: properties to read. |
| `changed_only` | boolean | `false` | With `name`: only values that differ from their default. |
| `limit` | integer 1 to 1000 | 200 | With `name`: most properties to return. |
| `instance` | integer 0 to 63 | 0 | Which running game. |

### Result

Without `name`: `{"autoloads": [{"name", "path", "type", "script"?, "file", "singleton", "loaded"?}]}`. With `name`: `{"name", "path", "type", "script"?, "properties", "total", "truncated"}`.

### Example

```json
{
  "autoloads": [
    {"name": "RuntimeState", "path": "/root/RuntimeState", "type": "Node", "file": "res://runtime_fixture/runtime_state.gd", "singleton": true, "script": "res://runtime_fixture/runtime_state.gd"},
    {"name": "GodotMcpMaxBridge", "path": "/root/GodotMcpMaxBridge", "type": "Node", "file": "res://addons/godot_mcp_max/runtime/game_bridge.gd", "singleton": true, "script": "res://addons/godot_mcp_max/runtime/game_bridge.gd"},
    {"name": "Game", "path": "/root/Game", "type": "Node", "file": "res://game.gd", "singleton": true, "script": "res://game.gd"},
    {"name": "Settings", "path": "/root/Settings", "type": "Node", "file": "res://settings.gd", "singleton": false, "script": "res://settings.gd"}
  ]
}
```

## `get_performance_monitors`

Reads the game's [Performance](https://docs.godotengine.org/en/stable/classes/class_performance.html) monitors, once or over several frames.

Monitor names: the default set `fps`, `process_time`, `physics_process_time`, `memory_static`, `object_count`, `node_count`, `orphan_node_count`, `render_draw_calls`, `physics_active_objects` (2D and 3D together); any `Performance` constant in lower case (`time_navigation_process`, `render_video_mem_used`, `object_resource_count`, ...); and custom monitors the game registered (`"game/enemies"`). Without `monitors` the default set and every custom monitor are returned. Unknown names are `invalid_params` with suggestions and the full list in `data.known`.

What the values mean: times are in seconds, memory in bytes. The engine updates `fps`, `process_time` and `physics_process_time` once per second (the times are the longest frame of that second), so samples within one second repeat the same value; the counts change every frame. In a headless game the renderer is a dummy: `render_*` and video memory monitors are 0 (`headless: true` says so).

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `monitors` | array of strings, 1 to 100 | default set and custom monitors | Monitors to read. |
| `samples` | integer 1 to 120 | 1 | Frames to sample. Above 1 every monitor is `{"min", "max", "mean"}`. |
| `instance` | integer 0 to 63 | 0 | Which running game. |

### Result

`{"monitors": {"name": value | {"min", "max", "mean"}}, "frames", "headless", "custom_monitors"}`.

### Example

```json
{
  "monitors": {"fps": 137, "process_time": 0.0022, "physics_process_time": 0.00007, "memory_static": 45345341, "object_count": 1594, "node_count": 17,
    "orphan_node_count": 0, "render_draw_calls": 0, "physics_active_objects": 0, "fixture/spawned": 1},
  "frames": 1, "custom_monitors": ["fixture/spawned"], "headless": true
}
```

## `get_editor_performance`

The same monitors for the editor process itself; no game needed. The editor's node count includes the editor's own interface (about 21 000 nodes).

### Parameters

`monitors` and `samples` as for `get_performance_monitors`.

### Result

`{"monitors", "frames", "headless", "custom_monitors", "open_scenes", "godot_version"}`.

### Example

`{"monitors": ["fps", "node_count", "memory_static"]}`:

```json
{"monitors": {"fps": 144, "node_count": 21481, "memory_static": 666295789}, "frames": 1, "custom_monitors": [], "headless": true, "open_scenes": ["res://main.tscn"], "godot_version": "4.7.2-stable"}
```

## Pictures of the game

`get_game_screenshot`, `capture_frames` and `record_frames` take the game's root viewport after a frame is drawn. A game run with `--headless` draws nothing; they then fail with `headless_game`:

```json
{
  "code": "headless_game",
  "message": "The game runs headless (--headless), so it draws nothing to capture.",
  "hint": "Run the game with a window: remove --headless from the run arguments (Project Settings > Editor > Run > Main Run Args) and play it again.",
  "data": {"display_server": "headless"}
}
```

So they need a windowed game. The default test suite runs games headless and tests the image path (folders, file names, scaling, cleanup, images in the MCP result) with a generated image; the windowed tests (`npm run test:windowed`, `windowed/runtime-pixels.test.ts`) play a scene with a green background and a red square that moves 4 pixels per frame, and check the colours, the square's position in each captured frame (frames exactly `interval_frames` apart), a property change made with `set_game_node_property` showing in the next screenshot, and a recording with the square in several places.

### A window that stopped drawing: `game_not_drawing`

A game window that cannot draw still runs its frames but draws none, so there is no frame to capture. Verified on Godot 4.7.2 (macOS): a minimised game window, and one fully covered by another window, report `DisplayServer.window_can_draw()` false and never emit `RenderingServer.frame_post_draw` while `_process` goes on. The engine cannot be told to keep drawing such a window, and a debugged game's main window cannot be hidden either; so the picture tools wait at most 2 s for the window to become drawable and for a drawn frame, then fail with `game_not_drawing` instead of waiting for the call timeout:

```json
{
  "code": "game_not_drawing",
  "message": "The game window is not drawing frames: it cannot draw now (minimised, hidden or covered by other windows).",
  "hint": "Show the game window (un-minimise it, or move the windows that cover it away) and try again. On macOS a window that is minimised or fully covered stops drawing.",
  "data": {"can_draw": false, "waited_ms": 2000}
}
```

A window that can draw but produced no frame within 2 s (a stalled game) gives the same code with `can_draw: true` and the message "... drew no frame within 2000 ms". A window covered only in part keeps drawing. `capture_frames` and `record_frames` fail the same way when a frame they wait for does not come.

Files: screenshots go to `.godot/mcp_max/screenshots/` (newest 20 kept, shared with `get_editor_screenshot`), frame captures to a new folder in `.godot/mcp_max/captures/` and recordings to a new folder in `.godot/mcp_max/recordings/` (newest 5 folders of each kept). `compare_screenshots` reads files in all three.

## `get_game_screenshot`

Captures the next frame the game draws and returns it as an image, scaled so the longer side is at most `max_size`.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `max_size` | integer 1 to 4096 | 1280 | Longest side in pixels. |
| `save_path` | string | | `res://` path of a `.png` to keep the screenshot at, instead of the screenshot folder. |
| `instance` | integer 0 to 63 | 0 | Which running game. |

### Result

An image block plus `{"path", "width", "height", "original_width", "original_height", "frame"}`.

## `capture_frames`

Captures `count` frames, `interval_frames` apart, and returns them as images in order. Images are inlined up to 8 MB in total; frames past that are only on disk and listed in `not_inlined`.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `count` | integer 1 to 30 | 4 | Frames to capture. |
| `interval_frames` | integer 1 to 120 | 10 | Frames between captures. |
| `max_size` | integer 1 to 4096 | 640 | Longest side in pixels. |
| `instance` | integer 0 to 63 | 0 | Which running game. |

### Result

Image blocks plus `{"folder", "frames": [{"index", "frame", "time_ms", "path", "width", "height"}], "not_inlined"?}`. `frame` is the engine frame number, `time_ms` the time since the first capture.

## `record_frames`

Records the game for `duration_ms` at `fps` frames per second into numbered PNG files (`frame_00001.png`, ...). No images are returned; read the files from `folder`. A slot the game was too slow to fill is counted in `dropped_frames` (a frame is written at most once per slot), so `frames + dropped_frames` is always `duration_ms * fps / 1000`. Frames are scaled and encoded on worker threads (at most 16 waiting), so the PNG encoding (about 10 ms for an 800-pixel frame) does not hold up the game; slots are dropped only when the game itself stalls, for example on a machine busy with other windowed games.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `duration_ms` | integer 1 to 30000 | 2000 | How long to record. |
| `fps` | integer 1 to 60 | 10 | Frames per second. |
| `max_size` | integer 1 to 4096 | 640 | Longest side in pixels. |
| `instance` | integer 0 to 63 | 0 | Which running game. |

### Result

`{"folder", "absolute_folder", "frames", "fps", "duration_ms", "dropped_frames"}`; `frames` is the number of files written.

## Values and signals over time

`monitor_properties` and `watch_signals` run inside the game for up to 60 seconds and send what they collect to the editor as they go. A game that exits, stops in the Godot debugger or does not answer in time ends the call with what was collected so far, `ended_by` (`game_exited`, `game_paused` or `timeout`) and `error`, instead of losing it.

## `monitor_properties`

Samples properties of nodes every frame (or every `interval_frames` frames) for `duration_ms` or a number of samples, in `_process` time or with `physics: true` in `_physics_process` time. Samples are taken at the start of a frame (the `SceneTree`'s `process_frame` or `physics_frame` signal), before the nodes run their own `_process` or `_physics_process`, so a value changed in frame N shows in the sample of frame N + 1. Every target is checked before sampling starts.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `targets` | array of `{"path", "property"}`, 1 to 50 | | Node paths and properties (`"position"`, `"position:x"`, `"hp"`). |
| `duration_ms` | integer 1 to 60000 | 1000 | How long to sample (when `frames` is not given). |
| `frames` | integer 1 to 3600 | | Take this many samples instead. |
| `interval_frames` | integer 1 to 600 | 1 | Sample every n frames. |
| `physics` | boolean | false | Sample in physics frames. |
| `only_changes` | boolean | true | Record a value only when it differs from the last one recorded. |
| `instance` | integer 0 to 63 | 0 | Which running game. |

### Result

`{"samples": [{"frame", "time_ms", "values": {"<path>:<property>": value}}], "summary": [{"path", "property", "first", "last", "changes", "min", "max", "gone"?}], "truncated", "frames", "sampled", "duration_ms", "ended_by": "duration" | "frames"}`. Values use the [value encoding](Values.md); `min` and `max` are set for numbers (null otherwise). A node freed during the run records `{"$gone": true}` once and its summary gets `gone: {"frame", "time_ms"}`. At most 20000 samples are kept (`truncated: true`).

### Examples

`{"targets": [{"path": "Emitter", "property": "counter"}], "frames": 30, "physics": true}` on a counter that grows by one per physics frame: 30 samples, each one more than the last, and the summary `[{"path": "/root/Main/Emitter", "property": "counter", "min": 58, "max": 87, "first": 58, "last": 87, "changes": 29}]`.

`{"targets": [{"path": "Player", "property": "positon"}]}`:

```json
{"code": "not_found", "message": "Node2D has no property positon.", "hint": "Did you mean position, global_position?", "data": {"property": "positon", "suggestions": ["position", "global_position"]}}
```

## `watch_signals`

Connects to signals and records every emission with its frame, time and arguments, until `duration_ms`, until a given signal or number of emissions, or until `max_events`. A target is `{"path", "signal"}` (one signal), `{"path"}` (every signal of the node) or `{"group", "signal"?}` (every node of the group that has the signal). One handler that takes any number of arguments (a variadic GDScript function, Godot 4.5+) is connected per signal, so signals of any arity are recorded; arguments are encoded when the signal is emitted. Everything is disconnected at the end.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `targets` | array, 1 to 50 | | Path or group targets. At most 2000 connections in all. |
| `duration_ms` | integer 1 to 60000 | 5000 | Longest watch. |
| `until` | `{"signal_count": n}` or `{"path", "signal"}` | | End after n emissions in all, or when this signal is emitted (it is recorded too). |
| `max_events` | integer 1 to 10000 | 500 | Stop after this many events (`truncated: true`). |
| `instance` | integer 0 to 63 | 0 | Which running game. |

### Result

`{"events": [{"frame", "time_ms", "path", "signal", "args"}], "counts": {"<path>:<signal>": n}, "watched", "truncated", "duration_ms", "ended_by": "duration" | "until" | "max_events", "warnings"?}`. `watched` is the number of connections; `warnings` names groups without nodes.

### Example

`{"targets": [{"path": "Emitter"}], "duration_ms": 1000}` while the fixture emits signals with zero, one, two and five arguments three times:

```json
{
  "events": [
    {"frame": 229, "time_ms": 207, "path": "/root/Main/Emitter", "signal": "zero", "args": []},
    {"frame": 229, "time_ms": 207, "path": "/root/Main/Emitter", "signal": "one", "args": [0]},
    {"frame": 229, "time_ms": 207, "path": "/root/Main/Emitter", "signal": "two", "args": ["round", "Vector2(0, 0)"]},
    {"frame": 229, "time_ms": 207, "path": "/root/Main/Emitter", "signal": "five", "args": [0, 0.5, "five", "Vector3(1, 2, 3)", {"i": 0}]},
    ...
  ],
  "counts": {"/root/Main/Emitter:zero": 3, "/root/Main/Emitter:one": 3, "/root/Main/Emitter:two": 3, "/root/Main/Emitter:five": 3},
  "ended_by": "duration", "truncated": false, "watched": 17, "duration_ms": 1000
}
```

(The first round is shown; `watched` counts the node's built-in signals too.) A signal the node does not have is `not_found` with suggestions.

## `set_game_speed`

Changes how fast the running game runs. The values the game had before the first change are kept, and `reset: true` restores them. Nothing is saved; the change ends with the game.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `speed` | number 0 to 100 | | `Engine.time_scale` (1 is normal; 0 stops delta-based motion). |
| `paused` | boolean | | `SceneTree.paused` (the bridge keeps answering). |
| `physics_ticks` | integer 1 to 1000 | | `Engine.physics_ticks_per_second`. |
| `reset` | boolean | false | Restore the values from before the first change. Not with the others. |
| `instance` | integer 0 to 63 | 0 | Which running game. |

### Result

`{"speed", "paused", "physics_ticks_per_second", "previous": {"speed", "paused", "physics_ticks_per_second"}, "reset"?}`.

### Example

`{"speed": 2.5, "physics_ticks": 30}`:

```json
{"speed": 2.5, "paused": false, "physics_ticks_per_second": 30, "previous": {"speed": 1, "paused": false, "physics_ticks_per_second": 60}}
```

A call without changes is `invalid_params` with the current values in `data.current`.

## The game's UI

`find_ui_elements`, `click_button_by_text` and `assert_screen_text` ([Testing](Testing.md#assert_screen_text)) look at the game's interface the way a player does, from the scene tree, without OCR.

**What the walk covers.** Every `Control` of the game, also inside embedded popups and `Window`s (`gui_embed_subwindows`, the default) and inside a `SubViewport` shown by a `SubViewportContainer` (rects are mapped to the root viewport with `get_screen_transform()`), the items of a shown `PopupMenu`, and `Label3D` nodes (projected through the current camera). The internal parts of a control (a `SpinBox`'s `LineEdit`, scroll bars, a `TabContainer`'s own `TabBar`) are not listed separately.

**Where the text comes from.**

| Control | Text |
|---|---|
| `Label` | The text as drawn: `uppercase`, `visible_characters` and `visible_ratio` applied. |
| `RichTextLabel` | `get_parsed_text()`, without BBCode. |
| `Button` and every `BaseButton` with text (`CheckBox`, `CheckButton`, `LinkButton`, ...) | `text`; `value` is the toggle state of a toggle button. |
| `OptionButton` | The selected item's text; `options` lists every item. |
| `LineEdit`, `TextEdit` | The text, or the placeholder when empty (`placeholder: true`). |
| `SpinBox`, `ProgressBar` | The value as shown (`"7"`, `"40%"`); `value` is the number. |
| `ItemList`, `Tree`, `TabBar`, `TabContainer` | `items`, each with its own text, rect, `on_screen` and `selected` / `disabled`. |
| `PopupMenu` | `items` (texts, no rects: the engine does not expose item rectangles). |
| `Label3D` | Its text, with the projected rect (`kind: "label3d"`). |
| `tooltip_text` | Reported apart as `tooltip`: it is not drawn until hovered. |

Text drawn by scripts (`draw_string` in `_draw`) or inside textures and images cannot be found.

**On screen and covered.** `visible` is visibility in the tree. `on_screen` means some part of the rect is inside the viewport and not cut away by a parent with `clip_contents` (`visible_rect` is the part that is; `offscreen_reason` says why not). `covered_by` names the control a click at the centre would reach instead, found with the engine's own GUI picking rules (reverse draw order, `mouse_filter`, clipping, popups and embedded windows on top); the engine has no public "which control is at this point" call for a game, so the pick is reimplemented and tested against real clicks. A transparent `ColorRect` with `mouse_filter` Stop covers too, as it would for a player.

## `find_ui_elements`

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `root` | string | | Search below this node. Default: the whole game. |
| `text` | string | | Only elements whose text or an item contains this (case-insensitive). |
| `exact` | boolean | false | `text` must equal the whole text (case-sensitive, ignoring surrounding spaces). |
| `type` | string | | Only this class or a subclass (also a script `class_name`). An unknown class is `invalid_params`. |
| `visible_only` | boolean | true | Only elements visible in the tree (off-screen and covered ones stay). |
| `interactive_only` | boolean | false | Only buttons, edits, ranges, lists, trees and tabs. |
| `limit` | integer 1 to 2000 | 200 | Maximum elements. |
| `instance` | integer 0 to 63 | 0 | Which running game. |

### Result

`{"elements": [{"path", "type", "text", "rect", "visible", "on_screen", "visible_rect"?, "covered_by"?, "disabled"?, "focused"?, "value"?, "tooltip"?, "placeholder"?, "clipped"?, "offscreen_reason"?, "items"?, "options"?, "kind"?}], "total", "truncated", "viewport_size"}`. Rects are `[x, y, width, height]` in viewport coordinates, the coordinates the input tools take.

### Example

`{"text": "save"}` in the UI fixture (`test/fixtures/playtest/ui.tscn`):

```json
{"elements": [
  {"path": "/root/UI/SaveA", "type": "Button", "text": "Save", "rect": [20, 540, 160, 40], "visible": true, "on_screen": true},
  {"path": "/root/UI/SaveB", "type": "Button", "text": "Save", "rect": [200, 540, 160, 40], "visible": true, "on_screen": true}
], "total": 2, "truncated": false, "viewport_size": [1280, 1280]}
```

## `click_button_by_text`

Finds a visible button by its text and clicks its centre with a simulated left click (press and release, as `simulate_mouse_click`), so the game reacts as to a player's click. `pressed` is never emitted directly: a button the click does not reach does not fire.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `text` | string | | The text the button shows (case-insensitive substring). |
| `exact` | boolean | false | The whole text, case-sensitive. |
| `type` | string | `BaseButton` | A class name, `"tab"` (tabs of a `TabBar` or `TabContainer`) or `"item"` (rows of an `ItemList`). |
| `index` | integer | | Which of several matches, in tree order. |
| `wait_ms` | integer 0 to 60000 | 0 | Wait up to this long for a match to appear (a menu that opens). |
| `instance` | integer 0 to 63 | 0 | Which running game. |

### Result

`{"clicked": {"path", "type", "text", "position", "item"?}, "pressed_emitted", "frame", "events_sent", "target"?, "waited_ms"}`. `pressed_emitted` says whether the button's `pressed` (a tab's `tab_clicked`, an item's `item_clicked`) fired during the click; `target` is the control the click reached.

`{"text": "Play", "exact": true}`:

```json
{"clicked": {"path": "/root/UI/PlayButton", "type": "Button", "text": "Play", "position": [100, 70]}, "pressed_emitted": true, "frame": 122, "events_sent": 3, "waited_ms": 5, "target": {"path": "/root/UI/PlayButton", "type": "Button"}}
```

### Refusals

No match is `not_found` with the texts on screen (`data.visible_texts`, also in the hint):

```json
{"code": "not_found", "message": "No visible button shows the text \"Quit\".", "hint": "Texts on screen: \"UI Fixture\", \"Play\", \"Locked\", ...", "data": {"text": "Quit", "visible_texts": [{"path": "/root/UI/Title", "text": "UI Fixture"}, {"path": "/root/UI/PlayButton", "text": "Play"}, "..."]}}
```

Several matches without `index` are `invalid_params` listing them:

```json
{"code": "invalid_params", "message": "2 buttons show the text \"Save\".", "hint": "Pass index (0 to 1) to pick one, or exact: true.", "data": {"matches": [{"index": 0, "path": "/root/UI/SaveA", "type": "Button", "text": "Save", "rect": [20, 540, 160, 40], "on_screen": true}, {"index": 1, "path": "/root/UI/SaveB", "type": "Button", "text": "Save", "rect": [200, 540, 160, 40], "on_screen": true}]}}
```

A disabled, off-screen or covered match is `invalid_params` with the reason:

```json
{"code": "invalid_params", "message": "/root/UI/CoveredButton (\"Covered Button\") is covered by /root/UI/Cover at its centre, so a click would land there.", "hint": "Close or hide what covers it first.", "data": {"covered_by": {"path": "/root/UI/Cover", "type": "ColorRect"}, "match": {"path": "/root/UI/CoveredButton", "...": "..."}}}
```

## Moving around the world

`find_nearby_nodes` looks around a node; `navigate_to` and `move_to` move a character.

**Movement is simulated input.** `navigate_to` (and `move_to` with `mode: "input"`) hold and release the game's movement actions like a player's keys, so the game's own movement code, physics and collisions decide where the character goes: a wall stops it, a slope slows it. The actions come from `actions` or are guessed from the input map (`move_left`, `left`, `walk_left`, `ui_*` excluded; `actions_used` and `actions_guessed` report them). Steering uses eight directions; an axis is let go when the character is within half the arrive distance on it, so it does not overshoot back and forth. In 3D, directions are relative to the current camera (forward is the camera's view direction flattened onto the ground) or, with `relative_to: "world"` or no camera, to the world axes (-Z forward). In 2D without up and down actions (a platformer) only the horizontal distance counts (`horizontal_only: true`). If the game window loses the focus during a walk, the engine releases every input; held movement actions are pressed again (`pressed_again` counts it).

**Paths.** `method: "auto"` uses `path_input` when the character's navigation map has regions and `direct_input` otherwise. `path_input` asks the `NavigationServer` for a path (on the map of the character's world, after the map has synced: a navigation mesh baked at run time is usable a few physics frames later) and steers from point to point. A target off the navigation mesh gives the path to the closest reachable point: the walk ends there with `ended_by: "closest_point"` and `unreachable: true`. `agent` sets the character's `NavigationAgent2D`/`3D` `target_position` and steers to its next path position each frame; if no movement actions exist, the game's own code is expected to move it. `direct_input` steers straight at the target.

**Endings.** `arrived`; `closest_point`; `navigation_finished` (agent); `stuck` (the remaining distance has not shrunk for `stuck_ms`; `stuck` says where); `timeout`; `node_gone` (the character was freed; a freed target node leaves its last position as the target); `no_path` (`path_input` on a map without regions). These are normal results with `arrived: false`; everything held is released at the end. A game that stops or pauses ends the call with the last position and `ended_by: "game_exited"` / `"game_paused"`.

**Teleporting** with `move_to` (the default mode) is a test set-up shortcut, not something a player can do: it sets the global position directly, skipping movement rules and collisions. Use it to put a character at the start of a test, not to test movement.

## `find_nearby_nodes`

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `origin` | string or `[x, y]` / `[x, y, z]` | | A node, or a global position. |
| `radius` | number > 0 | | Pixels (2D) or units (3D). |
| `type` | string | | Only this class or a subclass (also a script `class_name`). |
| `group` | string | | Only nodes in this group. |
| `limit` | integer 1 to 1000 | 50 | Maximum nodes. |
| `include_hidden` | boolean | false | Include hidden nodes. |
| `instance` | integer 0 to 63 | 0 | Which running game. |

A 2D origin compares with `Node2D` and `Control` nodes (a control's centre), a 3D origin with `Node3D` nodes; a `type` of the other dimension, an origin node without a position (a plain `Node`, the root) or a malformed position is `invalid_params`.

### Result

`{"origin": {"path"?, "position"}, "dimension", "radius", "nodes": [{"path", "type", "distance", "position", "groups"}], "total", "truncated"}`, nearest first; the origin node itself is left out.

`{"origin": "Player", "radius": 700}` in the playtest level (shortened):

```json
{"origin": {"position": [200, 555.993], "path": "/root/Level/Player"}, "dimension": "2d", "radius": 700, "nodes": [
  {"path": "/root/Level/Player/Look", "type": "ColorRect", "distance": 0, "position": [200, 555.993], "groups": []},
  {"path": "/root/Level/Coin", "type": "Area2D", "distance": 400, "position": [600, 556], "groups": ["pickups"]},
  {"path": "/root/Level/Floor", "type": "StaticBody2D", "distance": 442.195, "position": [640, 600], "groups": []},
  {"path": "/root/Level/Coin2", "type": "Area2D", "distance": 650, "position": [850, 556], "groups": ["pickups"]}
], "total": 13, "truncated": false}
```

## `navigate_to`

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `node` | string | | The character: a `Node2D` or `Node3D` (usually a `CharacterBody`). A `Control` is `invalid_params`. |
| `target` | string or `[x, y]` / `[x, y, z]` | | A global position, or a node (followed while it moves). |
| `method` | `auto`, `path_input`, `agent`, `direct_input` | `auto` | See above. `agent` without a `NavigationAgent` child is `invalid_params`. |
| `actions` | object | guessed | `{"left", "right", "up", "down"}` (2D) or `{"left", "right", "forward", "back"}` (3D): input map actions. An unknown action is `not_found`. |
| `arrive_distance` | number | 16 px / 0.5 | Close enough. |
| `relative_to` | `auto`, `camera`, `world` | `auto` | 3D: what forward means. |
| `timeout_ms` | integer 100 to 120000 | 15000 | Give up after this long. |
| `stuck_ms` | integer 100 to 60000 | 1500 | Stuck when the remaining distance has not shrunk for this long. |
| `instance` | integer 0 to 63 | 0 | Which running game. |

No movement actions in the input map (and none given) is `invalid_params` with the game's actions in `data.actions`.

### Result

`{"node", "arrived", "ended_by", "method", "target", "arrive_distance", "distance_left", "position", "duration_ms", "path", "trail", "actions_used", "actions_guessed", "released", "held", "stuck"?, "unreachable"?, "horizontal_only"?, "pressed_again"?, "notes"?}`. `path` is the planned path; `trail` the character's position every 100 ms.

### Examples

Around a wall in the 3D world of the playtest fixture (a navigation mesh baked at start, a wall between the character at x -6 and the goal at x 6), `{"node": "Hero", "target": "Goal"}`:

```json
{"node": "/root/World/Hero", "arrived": true, "ended_by": "arrived", "method": "path_input", "target": [6, 0.7, 0], "arrive_distance": 0.5, "duration_ms": 3012,
 "path": [[-6, 0.5, 0], [-5.015, 0.5, -0.837], [-3.353, 0.5, -2.25], [-1, 0.5, -4.25], [0.25, 0.5, -4.5], [1.25, 0.5, -4.25], [2.892, 0.5, -2.781], [6, 0.5, 0]],
 "actions_used": {"left": "move_left", "right": "move_right", "forward": "move_up", "back": "move_down"}, "actions_guessed": true,
 "released": ["action move_right"], "held": [], "position": [5.617, 0.6, -0.236], "distance_left": 0.449, "trail": [[-6, 0.6, 0], [-5.646, 0.6, -0.354], "..."]}
```

With `method: "direct_input"` the same walk runs into the wall and ends with `ended_by: "stuck"`. A target outside the mesh, `{"node": "Hero", "target": [50, 0.7, 0]}`:

```json
{"node": "/root/World/Hero", "arrived": false, "ended_by": "closest_point", "method": "path_input", "target": [50, 0.7, 0], "distance_left": 35.912, "position": [14.089, 0.6, 0.236], "unreachable": true, "notes": ["The target is not on the navigation map; the path ends at the closest point."], "...": "..."}
```

In the 2D platformer (no navigation data), `{"node": "Player", "target": "Coin", "actions": {"left": "move_left", "right": "move_right"}}` steers straight and picks up the coin:

```json
{"node": "/root/Level/Player", "arrived": true, "ended_by": "arrived", "method": "direct_input", "target": [600, 556], "arrive_distance": 16, "duration_ms": 1270, "path": [[200, 555.993], [600, 556]], "actions_used": {"left": "move_left", "right": "move_right"}, "actions_guessed": false, "released": ["action move_right"], "held": [], "position": [585, 555.993], "distance_left": 15, "horizontal_only": true, "notes": ["No navigation data for this character's map, so it steers straight at the target."]}
```

(The fixture also binds `move_up` and `move_down`, so without `actions` the guess would include them and the vertical distance would count; pass the horizontal actions for a platformer.)

## `move_to`

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `node` | string | | The node to move (`Node2D` or `Node3D`). |
| `position` | `[x, y]` / `[x, y, z]` | | Global position, of the node's dimension. |
| `mode` | `teleport`, `input` | `teleport` | `input` walks there with `direct_input` steering. |
| `reset_physics` | boolean | true | Teleport: zero a `CharacterBody`'s velocity or a `RigidBody`'s velocities and state, and reset physics interpolation. |
| `actions`, `arrive_distance`, `relative_to`, `timeout_ms`, `stuck_ms` | | | `mode: "input"`, as for `navigate_to`. |
| `instance` | integer 0 to 63 | 0 | Which running game. |

### Result

Teleport: `{"node", "type", "from", "to", "mode", "reset_physics"}`; input: the `navigate_to` result plus `from`, `to` and `mode`.

```json
{"node": "/root/World/Hero", "type": "CharacterBody3D", "from": [5.617, 0.6, -0.236], "to": [-6, 0.7, 0], "mode": "teleport", "reset_physics": true}
```

## Tests of the UI and world tools

`playtest-ui` (UI fixture, headless) checks the text, rect and state of every kind of control, hidden, off-screen, clipped and covered elements, a SubViewport and an embedded window, filters, clicks on buttons, tabs and list items that fire their signals, every refusal, `wait_ms`, and `assert_screen_text` with a popup over the HUD. `playtest-world` (headless) checks nearby nodes in 2D and 3D, a walk around a wall along the navigation path, an agent, `direct_input` stuck at the wall, an unreachable target, timeouts and refusals, a 2D platformer without navigation data, guessed actions and teleporting. `runtime-pixels` checks `game_not_drawing` headless (a test hook that makes the game behave like a window that stopped drawing) and, windowed, with a minimised game window.
