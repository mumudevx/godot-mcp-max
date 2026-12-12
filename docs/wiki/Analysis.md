# Analysis

Read-only project analysis: unused files, signal flow, scene complexity, script references, circular dependencies and project statistics. All tools are in the `analysis` toolset, need Godot 4.5 or newer, and change nothing: no file, open scene, unsaved state or undo history (a test checks content and modification time of every file before and after).

| Tool | Status | Purpose |
|---|---|---|
| [`find_unused_resources`](#find_unused_resources) | stable | Files nothing in the project reaches. |
| [`analyze_signal_flow`](#analyze_signal_flow) | stable | Signals from emitters to handlers, with problems and a chart. |
| [`analyze_scene_complexity`](#analyze_scene_complexity) | stable | Size and cost of a scene, or a ranking of all scenes. |
| [`find_script_references`](#find_script_references) | stable | What uses a script or one of its members. |
| [`detect_circular_dependencies`](#detect_circular_dependencies) | stable | Scene, script and resource cycles. |
| [`get_project_statistics`](#get_project_statistics) | stable | Files, scenes, scripts, assets, settings and addons in numbers. |

Examples are real results from a headless Godot 4.7.2 editor on the generated batch project of the test suite (`server/test/helpers/batch-project.ts`), described in [Batch](Batch.md).

## The project index

- **Files are read as text.** Scenes (`.tscn`), text resources (`.tres`), scripts (`.gd`), shaders and `project.godot` are parsed by the plugin's own reader; nothing is loaded, compiled or run, so `@tool` scripts do not run and the resource cache does not change. For binary files (`.scn`, `.res`, imported models) `ResourceLoader.get_dependencies()` gives the dependencies without loading them.
- **Why not load?** On a project of 300 scenes (11 nodes each) on Godot 4.7.2: reading every scene as text took 11 ms; `ResourceLoader.get_dependencies()` on all of them 22 ms (but it returns nothing for scripts, so `preload()` is not seen); loading them with `ResourceLoader.load()` and reading `get_state()` took 894 ms the first time and 676 ms the second, and ran the static initialiser of a `@tool` script.
- **Cache.** Parsed files are kept for the editor session, keyed by modification time and size. A file changed in the last 3 seconds is always read again (file times have one-second steps). The cache is shared with the [batch tools](Batch.md).
- **Unsaved changes of open scenes are not in the files.** These tools read the saved files; save first to include them.
- **Timings** on the 300-scene project plus a small project (Apple silicon, headless editor; the timing test fails above 5 s cold and 2.5 s cached):

| Tool | Cold (ms) | Cached (ms) |
|---|---|---|
| `find_nodes_by_type` (project, with `where`) | 304 | 223 |
| `find_signal_connections` (project) | 575 | 325 |
| `get_scene_dependencies` (reverse) | 376 | 133 |
| `cross_scene_set_property` (dry run, 300 scenes) | 383 | 302 |
| `find_unused_resources` | 112 | 108 |
| `analyze_signal_flow` (project) | 692 | 443 |
| `analyze_scene_complexity` (project) | 313 | 247 |
| `find_script_references` | 376 | 135 |
| `detect_circular_dependencies` | 380 | 134 |
| `get_project_statistics` | 520 | 270 |

- **Limits.** Lists have `limit` (default 200) with `total` and `truncated`; totals and summaries count everything.

## What "used" means

A file is used when it can be reached from a root through references the files hold:

- **Roots:** every `res://` or `uid://` path in a project setting that names an existing file (the main scene, the icon, autoloads, a custom theme, a default bus layout, ...), files an export preset lists, and files matching an export preset's include filter. The server reads `export_presets.cfg` (the same reader the [export tools](Export.md) use) and passes the presets to the editor; the plugin does not read that file itself.
- **References:** `ext_resource` entries of scenes and resources (a `uid://` is resolved to its current path), and in scripts `preload()`, `load()`, `extends`, uses of another script's `class_name`, and any `"res://..."` or `"uid://..."` string literal; shader `#include` lines. Binary resources and imported models use `ResourceLoader.get_dependencies()`.
- **Strings count.** A path that appears only inside a string (not in `preload()` or `load()`) is followed, so what it reaches is not reported unused, and it is listed in `referenced_only_by_text` with file and line, because nothing guarantees the string is used as a path.
- **Addons** (`res://addons/`) are seeded as used and not listed, unless `include` names them.
- `.import` and `.uid` files go with their source file and are not listed.

## find_unused_resources

Input: `types?` (extensions such as `"png"` or classes such as `"PackedScene"`), `include?` / `exclude?` (globs relative to res://), `limit?`.

Result: `{unused: [{path, type, size_bytes}], total, total_bytes, truncated, roots: [{path, from}], referenced_only_by_text: [{path, file, line, text}], note}`. `note` always says that paths built at run time are not seen.

```json
{"limit": 4}
```
```json
{"unused": [
   {"path": "res://art/unused.png", "type": "CompressedTexture2D", "size_bytes": 71},
   {"path": "res://cycle/a.tscn", "type": "PackedScene", "size_bytes": 177},
   {"path": "res://cycle/b.tscn", "type": "PackedScene", "size_bytes": 177},
   {"path": "res://items/broken.tscn", "type": "PackedScene", "size_bytes": 253}],
 "total": 23, "total_bytes": 9515, "truncated": true,
 "roots": [{"path": "res://main.tscn", "from": "application/run/main_scene"}, {"path": "res://icon.svg", "from": "application/config/icon"},
           {"path": "res://autoload/events.gd", "from": "autoload Events"}, {"path": "res://autoload/config.gd", "from": "autoload Config"}],
 "referenced_only_by_text": [{"path": "res://levels/level_2.tscn", "file": "res://autoload/config.gd", "line": 3,
   "text": "const LEVELS: Array[String] = [\"res://levels/level_1.tscn\", \"res://levels/level_2.tscn\"]"}],
 "note": "Used means reachable from the roots ... Paths built at run time (string formatting, variables, paths read from data files, load() of a computed path) are not seen, so a file listed here may still be used that way. Check before deleting."}
```

## analyze_signal_flow

Input: `scene?` (default the open scene) or `project: true`, `signal?`, `node?`, `format?` (`"json"` default, or `"mermaid"`), `limit?`.

Result: `{signals: [{signal, declared_in, emitted_in, connections}], total, truncated, problems, graph: {nodes, edges}, mermaid?, note}`.

- `declared_in`: a script's `signal` line (file and line), or the engine class that has it (`{"class": "Button"}`).
- `emitted_in`: `name.emit(...)`, `emit_signal("name", ...)` lines in scripts.
- `connections`: as [`find_signal_connections`](Batch.md#find_signal_connections) returns them, saved and in code.
- `problems`: `never_emitted` (a script signal declared but never emitted by script), `never_connected` (emitted but nothing connects to it), `missing_method` and `missing_signal_or_node` (a saved connection that cannot work), `connected_twice` (the same source, signal, target and method connected twice, for example in the scene and again in `_ready`). Engine signals are emitted by the engine and are not reported as never emitted.
- `graph`: nodes are signals, emitting scripts, source nodes and handlers; edges are `emits`, `has` and `connects`. With `"mermaid"`, `mermaid` holds a `flowchart LR` of the same graph.

```json
{"project": true, "signal": "score_changed", "format": "mermaid"}
```
```json
{"signals": [{"signal": "score_changed",
   "declared_in": [{"file": "res://autoload/events.gd", "line": 5}],
   "emitted_in": [{"file": "res://items/coin.gd", "line": 5, "text": "Events.score_changed.emit(MathUtil.double(1))"}],
   "connections": [{"scene": "res://ui/hud.tscn", "source": "Events (.)", "signal": "score_changed", "target": ".", "method": "_on_score_changed",
     "flags": 0, "in_code": true, "file": "res://ui/hud.gd", "line": 5, "text": "Events.score_changed.connect(_on_score_changed)"}]}],
 "total": 1, "problems": [],
 "mermaid": "flowchart LR\n  n0{{\"score_changed\"}}\n  n1[/\"coin.gd\"/]\n  n2[\"hud.tscn Events (.)\"]\n  n3([\"hud.tscn (root)._on_score_changed\"])\n  n1 -. emits .-> n0\n  n2 --- n0\n  n0 --> n3"}
```

Over the whole batch project the problems are: `connected_twice` for `died` (main.tscn connects `Player.died` and `main.gd` connects it again), `missing_method` for `body_entered` (key.tscn connects to `_on_picked`, which key.gd lacks), `never_connected` for `game_over`, and `never_emitted` for `unused_signal`.

## analyze_scene_complexity

Input: `scene?` (default the open scene, read from its saved file) or `project: true` (a ranking), `thresholds?`, `limit?`.

Result for one scene: `{scene, nodes, max_depth, by_type, scripts, instances, resources: {built_in, external}, file_size_bytes, heaviest, findings: [{severity, what, where, suggestion, threshold: {name, value}}], thresholds}`. With `project`: `{scenes: [{scene, nodes, max_depth, findings}], total, truncated}`, largest first.

| Threshold | Default | Finding |
|---|---|---|
| `max_depth` | 12 | The deepest branch is deeper. |
| `nodes` | 1000 | The scene has more nodes. |
| `built_in_bytes` | 65536 | A built-in resource takes more bytes of the file. |
| `built_in_materials` | 8 | More built-in materials than this. |
| `shadow_lights` | 4 | More lights cast shadows. |
| `particles_amount` | 5000 | A particle node emits more. |
| `repeated_subtree_nodes`, `repeated_subtree_count` | 3, 3 | At least this many identical subtrees of at least this many nodes. |

Also always checked: built-in materials with identical content, and physics bodies and areas without a shape child. An unknown threshold name, or a value that is not a positive number, is refused. An instance counts as one node (its inner nodes are measured in its own scene).

```json
{"scene": "res://stress/heavy.tscn"}
```
```json
{"scene": "res://stress/heavy.tscn", "nodes": 34, "max_depth": 13,
 "by_type": {"Node3D": 17, "OmniLight3D": 6, "StaticBody3D": 4, "CollisionShape3D": 3, "MeshInstance3D": 3, "GPUParticles3D": 1},
 "scripts": 0, "instances": 0, "resources": {"built_in": 4, "external": 0}, "file_size_bytes": 2980,
 "findings": [
  {"severity": "warning", "what": "The tree is 13 levels deep.", "where": "Deep1/Deep2/.../Deep13", "suggestion": "Flatten it or move deep branches into their own scenes.", "threshold": {"name": "max_depth", "value": 12}},
  {"severity": "info", "what": "2 built-in materials are identical (Mat_a, Mat_b).", "where": "res://stress/heavy.tscn", "threshold": {"name": "identical materials", "value": 2}},
  {"severity": "warning", "what": "Sparks emits 6000 particles.", "where": "Sparks", "threshold": {"name": "particles_amount", "value": 5000}},
  {"severity": "warning", "what": "6 lights cast shadows.", "where": "Light1, Light2, Light3, Light4, Light5, Light6", "threshold": {"name": "shadow_lights", "value": 4}},
  {"severity": "warning", "what": "Floor (StaticBody3D) has no collision shape child.", "where": "Floor", "threshold": {"name": "a shape child", "value": 1}},
  {"severity": "info", "what": "3 subtrees of 4 nodes are built the same way.", "where": "Crate1, Crate2, Crate3", "threshold": {"name": "repeated_subtree_count", "value": 3}}]}
```

(Suggestions shortened here.)

## find_script_references

Input: `script` (a res:// path, a `uid://` or a `class_name`), `symbol?`, `limit?`.

Result: `{script, class_name?, references: [{kind, file, line?, node?, text?}], total, truncated, safe_to_delete, note, symbol?}`.

| kind | Where |
|---|---|
| `scene_node` | A node of a scene has the script attached (`node` names it). |
| `resource_script` | A resource file uses it as its script. |
| `extends` | Another script extends it, by path or class name. |
| `preload`, `load` | `preload()` / `load()` of the path, or the path in a string. |
| `type_use` | Its `class_name` used as a type, in `is`, `as`, or to call a static function. |
| `autoload` | It is registered as an autoload (`file` is `project.godot`), or a script uses the autoload by its name (with line). |
| `project_setting` | Another project setting points at it. |

With `symbol` (a function, signal, variable or constant the script or a script it extends declares), the result lists `symbol_use` entries: uses by name in scripts that use this script (by path, class name, or a node it is attached to) and in signal connections of scenes whose nodes use it. An unknown symbol is refused (`not_found`).

```json
{"script": "Actor"}
```
```json
{"script": "res://actors/actor.gd", "class_name": "Actor", "total": 4, "safe_to_delete": false, "references": [
  {"kind": "type_use", "file": "res://actors/bullet.gd", "line": 5, "text": "if body is Actor:"},
  {"kind": "type_use", "file": "res://actors/bullet.gd", "line": 6, "text": "var actor: Actor = body"},
  {"kind": "extends", "file": "res://actors/enemy.gd", "line": 1},
  {"kind": "extends", "file": "res://actors/player.gd", "line": 1}]}
```

`{"script": "Actor", "symbol": "take_damage"}` finds `actor.take_damage(1)` in bullet.gd line 7.

## detect_circular_dependencies

Input: `scope?` (`"all"` default, `"scenes"`, `"scripts"`, `"resources"`), `exclude?`, `limit?`.

Result: `{cycles: [{kind, files, edges: [{from, to, via, line}], severity, why}], total, truncated, scope, note}`.

- Edges followed: scene instancing and inheritance, `ext_resource` references of scenes and resources, `preload()` and `extends` between scripts. `load()` at run time and uses of a `class_name` are not followed: the engine does not refuse those cycles.
- `severity`: `error` for a scene or resource cycle (the engine cannot load it; the editor will not open the scene), `warning` for a script cycle (Godot 4 allows most, but a constant or static initialiser that needs the other script can fail).
- Each cycle is one strongly connected group of files, with one closed path through it in `edges`.

```json
{"cycles": [
  {"kind": "scene", "files": ["res://cycle/a.tscn", "res://cycle/b.tscn"], "severity": "error",
   "edges": [{"from": "res://cycle/a.tscn", "to": "res://cycle/b.tscn", "via": "instance", "line": 3},
             {"from": "res://cycle/b.tscn", "to": "res://cycle/a.tscn", "via": "instance", "line": 3}],
   "why": "A scene that instances or inherits itself through this chain cannot be loaded: the engine refuses it (and the editor will not open it)."},
  {"kind": "script", "files": ["res://scripts/util_a.gd", "res://scripts/util_b.gd"], "severity": "warning",
   "edges": [{"from": "res://scripts/util_a.gd", "to": "res://scripts/util_b.gd", "via": "preload", "line": 3},
             {"from": "res://scripts/util_b.gd", "to": "res://scripts/util_a.gd", "via": "preload", "line": 3}],
   "why": "Scripts that preload each other. Godot 4 allows most such cycles; it can still fail when a constant or a static initialiser of one script needs the other to be ready."}],
 "total": 2, "scope": "all"}
```

## get_project_statistics

Input: `include?`, `exclude?` (globs), `top?` (length of the "largest" lists, default 10).

Result: `files` (total, bytes, by extension), `scenes` (count, nodes in all, largest), `scripts` (lines, code, comment and blank lines, functions, `class_name` classes, inner classes, largest, and `typed_ratio`: typed variables (declared or inferred with `:=`) plus functions with a return type, divided by all variables plus all functions), `resources` by class, `assets` (textures, audio, models, bytes), `node_types` (most used first, the first `top`) and `node_types_total` (how many node types there are in all, so a cut list can be told from a short one), `autoloads`, `input_actions` (count and the project's own actions), `addons` (name, version, enabled, files, bytes), `settings` (name, renderer, main scene, viewport and stretch, physics engines), `time_ms`. The `addons` folder is counted only under `addons` unless `include` names it.

On the batch project: 80 files (27 379 bytes), 37 scenes with 169 nodes, 35 scripts with 18 functions and 2 classes, all typed, 1 theme, 5 textures and 1 sound, 2 autoloads, 2 input actions; the most used node types are `Node2D` (52), `Label` (30) and `Sprite2D` (25). It took 39 ms.

## Worked example: clean up before a release

1. `get_project_statistics` for the overall picture.
2. `detect_circular_dependencies`: fix every `error` first; the editor cannot open those scenes.
3. `find_unused_resources`: look at `referenced_only_by_text` and at code that builds paths, then delete what is really unused (and run it again: deleting a scene can make its own dependencies unused).
4. `analyze_signal_flow {"project": true}`: fix `missing_method` and `connected_twice`, and remove signals that are `never_emitted`.
5. `analyze_scene_complexity {"project": true}`: open the scenes at the top of the ranking and act on their findings.
6. Before deleting a script, `find_script_references`; before deleting a node, [`find_node_references`](Batch.md#find_node_references).

## What static analysis cannot see

The tools read files and code as text. They cannot see:

- paths built at run time: `load("res://levels/level_%d.tscn" % n)`, paths read from JSON or config files, `DirAccess` listings, `ResourceLoader.load_threaded_request(path_var)`;
- signals connected or emitted through variables or `Callable`s built at run time, `emit_signal(name_var)`, `call()` / `callv()` with computed method names, and code reached only in some branches (every line counts);
- what native code, GDExtensions or plugins load or connect;
- script variables left at their defaults (their values are in the script, which is not run);
- unsaved changes in open scenes and scripts;
- a member used through an untyped variable in another script, unless the name is distinctive (`find_script_references` matches it by name in scripts related to the target).

A file reported unused or a script reported without references may still be used in one of these ways: check before deleting.
