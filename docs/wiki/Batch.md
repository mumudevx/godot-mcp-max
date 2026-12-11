# Batch

Finding nodes and signal connections, changing or adding many nodes at once, finding what refers to a node or a file, and setting a property across many scene files. All tools are in the `batch` toolset and need Godot 4.5 or newer.

| Tool | Status | Purpose |
|---|---|---|
| [`find_nodes_by_type`](#find_nodes_by_type) | stable | Nodes of a class or script class, in one scene or the whole project, with filters. |
| [`find_signal_connections`](#find_signal_connections) | stable | Saved connections and `connect()` calls in scripts, with broken ones. |
| [`batch_set_property`](#batch_set_property) | stable | Set, scale or offset properties on many nodes in one undo step. |
| [`batch_add_nodes`](#batch_add_nodes) | stable | A tree of nodes, or generated copies on a grid, line or circle, in one undo step. |
| [`find_node_references`](#find_node_references) | stable | What refers to a node, before deleting or renaming it. |
| [`get_scene_dependencies`](#get_scene_dependencies) | stable | Every file a scene, resource or script depends on, or that depends on it. |
| [`cross_scene_set_property`](#cross_scene_set_property) | stable | A property on matching nodes in many scene files. |

Examples are real results from a headless Godot 4.7.2 editor on the generated batch project of the test suite (`server/test/helpers/batch-project.ts`): a `main.tscn` with a level, a HUD and a player; actors that extend a script class `Actor`; coins, a key and props; 37 scenes and 35 scripts in all.

## How scenes are read

- **The open scene is read live**, unsaved changes included. `scene` naming a scene open in another tab reads that tab, without switching to it.
- **Any other scene, and the whole project (`project: true`), is read from its file as text.** Nothing is opened, loaded, compiled or run: loading scenes would compile their scripts, fill the resource cache and run the static initialisers of `@tool` scripts (measured on 300 scenes: 894 ms and a `@tool` script's initialiser ran; reading the same files as text took 11 ms). Unsaved changes of open scenes are not in the files; results say so in `note`.
- **Inheritance is resolved**: an inherited scene has its base scene's nodes, with its own overrides. **An instanced scene counts as one node** (its root, with the instanced scene's class, script and groups); its inner nodes are found in its own file.
- **Parsed files are cached** for the editor session, keyed by modification time and size; a file changed within the last 3 seconds is always read again. See [Analysis](Analysis.md#the-project-index) for timings.
- **Lists are limited**: `limit` (default 200; 500 for `batch_set_property` and `cross_scene_set_property`), with `total` and `truncated` telling when more matched. Counts are computed before truncation.

## Selectors and conditions

A selector picks nodes: `{"type"?, "group"?, "name_pattern"?, "root"?, "where"?, "exact"?}`. `type` is an engine class or a script `class_name` (nodes whose script is that class or extends it); subclasses count unless `exact: true`. `name_pattern` is a glob on the node name (`"Coin*"`). `root` limits it to a subtree. A selector with none of `type`, `group`, `name_pattern` and `where` is refused (it would select everything).

`where` holds property conditions, all of which must hold: `{"<property>": value}` (equal) or `{"<property>": {"op": "eq" | "ne" | "gt" | "lt" | "contains" | "is_null" | "not_null", "value"}}`. Property paths such as `"position:x"` and theme overrides such as `"theme_override_font_sizes/font_size"` work. `contains` works on strings, arrays and dictionaries.

Reading from files, a property the file does not store has the engine class's default. A script variable left at its default is not in the file and its default is not read (that would mean loading the script), so such nodes are not matched and are counted in `unknown_values`.

## find_nodes_by_type

Input: `type`, `exact?`, `scene?`, `project?`, `root?`, `where?`, `in_group?`, `has_script?`, `limit?`.

Result: `{nodes: [{scene, path, type, script?, instance_of?, matched?}], total, truncated, scenes_searched, unknown_values?, unreadable?, note?}`. `matched` holds the `where` properties and their values.

```json
{"type": "Label", "project": true, "where": {"theme_override_font_sizes/font_size": {"op": "lt", "value": 12}}}
```
```json
{"nodes": [
  {"scene": "res://actors/boss.tscn", "path": "Title", "type": "Label", "matched": {"theme_override_font_sizes/font_size": 9}},
  {"scene": "res://actors/player.tscn", "path": "Name", "type": "Label", "matched": {"theme_override_font_sizes/font_size": 10}},
  {"scene": "res://levels/level_1.tscn", "path": "Hint", "type": "Label", "matched": {"theme_override_font_sizes/font_size": 8}},
  "... 14 more"],
 "total": 17, "truncated": false, "scenes_searched": 37}
```

`{"type": "Actor", "project": true, "where": {"speed": {"op": "gt", "value": 120}}}` finds the one enemy instance whose `speed` override is 150, and reports `unknown_values: 6` for the nodes that keep the script's default.

## find_signal_connections

Input: `scene?` / `project?`, `signal?`, `source?`, `target?`, `method?` (exact filters), `include_code?` (default true), `limit?`.

Result: `{connections: [{scene, source, signal, target, method, flags, binds?, source_type?, in_code?, file?, line?, text?, source_path?}], total, truncated, problems, note?}`.

- Saved connections come from the live scene or the file (`flags` as the engine stores them; 2 is `CONNECT_PERSIST`).
- With `include_code`, the scripts of the scene's nodes are read for `signal.connect(...)`, `source.signal.connect(...)` and `connect("signal", ...)`. Each such entry has `in_code: true`, `file`, `line` and `text`; `source` is the expression with the script's node in brackets, and `source_path` the node when it is the script's own node or a plain `$Path`. Project-wide, a script's connections are listed once, in the first scene (by path) that attaches it; scripts attached nowhere have `scene: null`.
- `problems` lists saved connections whose target has no such method or whose source has no such signal, checked against the engine class and the text of the script and the scripts it extends.

```json
{"scene": "res://items/key.tscn", "source": ".", "signal": "body_entered", "target": ".", "method": "_on_picked",
 "problem": ". (res://items/key.gd) has no method _on_picked"}
```

## batch_set_property

Input: `targets` (a list of node paths, or a selector), `property` with `value` / `scale` / `offset`, or `properties: {name: value}`; `dry_run?`, `limit?` (default 500), `scene?`.

- Values use the [value encoding](Values.md), checked per node as `update_property` checks them.
- `scale` multiplies and `offset` adds to the current value, for numbers and vectors (a number or a vector of the same size); integer properties are rounded.
- A node that does not have the property, or whose value cannot be scaled, is skipped and listed in `skipped` with the reason. The call is refused when no node could be changed.
- A selector that matches more than `limit` nodes is refused; raise `limit` to go on.
- The whole call is one undo step. A value that fails on any node refuses the call and changes nothing.
- `dry_run: true` returns the same `changed` list without changing anything (`undo_action: null`).

Result: `{changed: [{path, changes: [{property, old_value, value}]}], unchanged, skipped, matched, dry_run, scene, unsaved, undo_action}`.

```json
{"targets": ["Camera2D", "Player", "Coins"], "property": "zoom", "scale": 2}
```
```json
{"changed": [{"path": "Camera2D", "changes": [{"property": "zoom", "old_value": "Vector2(1, 1)", "value": "Vector2(2, 2)"}]}],
 "unchanged": 0, "skipped": [{"path": "Player", "reason": "zoom: CharacterBody2D has no property zoom."}, {"path": "Coins", "reason": "zoom: Node2D has no property zoom."}],
 "matched": 3, "dry_run": false, "scene": "res://main.tscn", "unsaved": true, "undo_action": "Set zoom on 1 node"}
```

## batch_add_nodes

Input: either `nodes` (a list of entries) or a generator (`template` with `count`, `name_format?` and one of `grid`, `line`, `circle`, `positions`); `parent?` (default `.`), `scene?`.

An entry is `{type | scene, name?, parent?, properties?, groups?, script?, children?}`: `type` is a class or `class_name`, `scene` a scene file to instance (an instance's inner nodes stay in its file). `children` nest. A top-level entry's `parent` may name a node made earlier in the same call (`"Group/Icon"`).

Generators: `name_format` uses `{n}` (from 1) or `{i}` (from 0), default `<Name>{n}`. `grid: {columns, spacing, origin?}` fills rows left to right (`spacing` a number or a vector); `line: {from, to}` spaces nodes evenly with both ends included; `circle: {center?, radius}` starts at angle 0; `positions` gives one position per node. Positions are 2D or 3D after the template's class (3D grids lie on the X-Z plane).

Names already taken get a number, as the editor does (`Coins` becomes `Coins2`). At most 1000 nodes a call. The call is one undo step; if any entry fails nothing is added, and the error names the entry (`nodes[1].children[0]: ...`).

```json
{"template": {"scene": "res://items/coin.tscn"}, "count": 20, "name_format": "Coin{n}", "parent": "Coins",
 "grid": {"columns": 5, "spacing": 32}}
```
```json
{"added": [{"path": "Coins/Coin1", "type": "Area2D"}, "... 19 more"], "count": 20,
 "scene": "res://main.tscn", "unsaved": true, "undo_action": "Add 20 nodes"}
```

## find_node_references

Input: `path` (a node of the open scene, or of `scene` when that is open), `project?`, `include_children?` (default true), `limit?`.

Result: `{node, scene, references: [{kind, scene, from?, property?, target, file?, line?, text?}], total, truncated, safe_to_delete, note}`.

| kind | Where |
|---|---|
| `node_path_property` | A NodePath property (also inside arrays, dictionaries and built-in resources; in an external resource file `file` names it). |
| `remote_transform` | `remote_path` of a RemoteTransform2D/3D. |
| `tree_parameter` | `root_node`, `anim_player` or `advance_expression_base_node` of an AnimationMixer. |
| `animation_track` | A track of an animation the scene's players or trees use. |
| `signal_source`, `signal_target` | A saved connection from or to the node. |
| `script_get_node` | `$Path`, `$"Path"` or `get_node("Path")` in a script of the scene, resolved from that script's node. |
| `unique_name` | `%Name` in a script of the scene. |
| `group_use` | `get_nodes_in_group("g")`, `call_group("g", ...)` and similar with one of the node's groups, in any script. |
| `instance_override` | With `project`: another scene that instances this one has editable children down to the node, or overrides its properties. |

References held inside the node's own subtree are left out: they go away with it. `safe_to_delete` is true only when nothing refers to it. These are the same places `rename_node` and `move_node` fix, plus script text.

```json
{"path": "Camera2D"}
```
```json
{"node": "Camera2D", "scene": "res://main.tscn", "total": 2, "safe_to_delete": false, "references": [
  {"kind": "remote_transform", "scene": "res://main.tscn", "from": "Player/Follow", "property": "remote_path", "target": "Camera2D"},
  {"kind": "script_get_node", "scene": "res://main.tscn", "from": ".", "file": "res://main.gd", "line": 5,
   "text": "@onready var camera: Camera2D = $Camera2D", "target": "Camera2D"}]}
```

## get_scene_dependencies

Input: `scene?` (any res:// or uid:// path of a scene, resource or script; default the open scene), `depth?` (default all levels), `reverse?`, `include_builtin?`, `limit?` (default 1000).

Result: `{path, dependencies: [{path, uid?, type, exists, kind, via, depth}], total, truncated, missing: [{path, from, line}], by_type, dependents?, note}`.

- Dependencies come from the files: `ext_resource` entries of scenes and resources (a UID is resolved to its current path first, as the engine does), and for scripts `preload()`, `load()`, `"res://..."` and `"uid://..."` literals, `extends` and uses of other scripts' `class_name`; shader `#include` lines.
- `kind` is `instance`, `script`, `preload`, `load`, `string`, `extends`, `class`, `include`, or for other resources `texture`, `material`, `shader`, `audio`, `font`, `mesh`, `theme`, `scene` or `resource`. `via` is the chain from the scene.
- `reverse: true` adds `dependents`, the files that depend on it at every level.
- `ResourceLoader.get_dependencies()` was not used: it does not see `preload()` in scripts (it returns nothing for a `.gd` file), and its entries need decoding (`uid://...::<type>::res://path`).

## cross_scene_set_property

Input: `scenes?` (a list of paths or a glob relative to res://, default every scene), the selector keys `type`, `group`, `name_pattern`, `where`, `exact`; `property` and `value` or `properties`; `dry_run?` (default **true**), `confirm?`, `limit?`.

Result: `{dry_run, files: [{scene, nodes: [{path, changes: [{property, old_value, value}]}], saved?, skipped_reason?}], files_changed, nodes_changed, matched, overrides_left, reloaded_open_scenes?, open_scenes_not_reloaded?, undo}`.

The rules:

- **Files are edited as text.** Only the property lines change (a new property line is added after the node's last one); nothing is loaded, compiled or run, and the rest of the file stays byte for byte. Opening and re-saving every scene would be visible, slow, would run `@tool` code and would rewrite whole files.
- **A node is changed in the file that defines it**: a node entry with a type, or the root of a scene that is not inherited. Instance roots and nodes inherited from a base scene are not matched in the instancing or inheriting scene; they are changed in their own scene file when it is among `scenes`.
- **Overrides are reported, not changed.** If another scene overrides the same property on an instance of a changed node (directly, through editable children, or in an inherited scene), that override keeps winning; `overrides_left` lists each with its value and the node it hides (`"res://actors/enemy.tscn ."`).
- **Open scenes.** A scene open with unsaved changes is not written (`skipped_reason`), so nothing the user did is lost. An open scene without unsaved changes is written and reloaded in its tab (its undo history starts again), and so is an open scene that instances a written file; one with unsaved changes is listed in `open_scenes_not_reloaded`.
- **Values** are plain values: numbers, strings, vectors, colours and the like, checked against the engine property, the theme item (`theme_override_*`), or a script variable declared with a type (`var speed: float`). A resource value is refused (use `batch_set_property` in the open scene).
- **Writing more than 10 files needs `confirm: true`.** Look at the dry run first.
- **Undo.** File writes are not in the editor's undo history. Every change lists its `old_value` (null when the file did not store one), so calling the tool again with those values reverses it.

```json
{"type": "Actor", "property": "speed", "value": 80}
```
```json
{"dry_run": true, "files_changed": 2, "nodes_changed": 2, "matched": 2,
 "files": [{"scene": "res://actors/enemy.tscn", "nodes": [{"path": ".", "changes": [{"property": "speed", "old_value": null, "value": 80}]}]},
           {"scene": "res://actors/player.tscn", "nodes": [{"path": ".", "changes": [{"property": "speed", "old_value": null, "value": 80}]}]}],
 "overrides_left": [
   {"scene": "res://actors/boss.tscn", "path": ".", "property": "speed", "value": "50.0", "hides": "res://actors/enemy.tscn ."},
   {"scene": "res://levels/level_1.tscn", "path": "Enemies/Enemy3", "property": "speed", "value": "150.0", "hides": "res://actors/enemy.tscn ."}]}
```

## Worked example: raise every small label

1. `find_nodes_by_type {"type": "Label", "project": true, "where": {"theme_override_font_sizes/font_size": {"op": "lt", "value": 12}}}` lists 17 labels in 17 scenes.
2. `cross_scene_set_property {"type": "Label", "where": {...same...}, "property": "theme_override_font_sizes/font_size", "value": 12}` plans it: 17 files, each with its old size.
3. The same call with `"dry_run": false, "confirm": true` writes the 17 files. An open scene with unsaved changes is skipped and named; open scenes without changes are reloaded.
4. `find_nodes_by_type` again finds none; a fresh editor shows the new sizes.

## What static reading cannot see

The tools read files and script text; they do not run the game. They do not see:

- paths, signals and methods built at run time: `get_node("Enemy" + str(i))`, `call(method_name)`, `connect(signal_name, ...)` with a variable, `Callable(obj, name)` with a variable name, `find_child()`, `get_node_or_null(path_var)`;
- nodes created by scripts at run time, and connections made by code that runs only in some cases (an `if` is not evaluated: every `connect()` line counts);
- script variables left at their defaults when reading files (see `unknown_values`);
- references from outside the project's files (plugins' own state, editor settings).

A reference list is a starting point: check before deleting what it calls safe.
