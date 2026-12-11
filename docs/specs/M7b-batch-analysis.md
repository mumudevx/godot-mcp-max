# M7b spec: batch & refactoring, analysis & search

Thirteen new tools in two new toolsets: `batch` (7) and `analysis` (6). Batch tools that edit the open scene make one undo step per call and return the edit fields. Analysis tools are reads: they change nothing, in the editor or on disk. Tools that look across the project read scene and resource files without opening them in the editor. Conventions as in the existing code and earlier specs.

## 0. First: three things left from earlier milestones

1. **`set_anchor_preset` loses a dimension.** Wide presets with `keep_size` give a zero width or height (`left_wide` gave width 0): it sets `anchors_preset` as a property, which resizes the control, and does not re-apply the offsets. `setup_control` has the right code; make `set_anchor_preset` use it and add a test for every preset with every resize mode.
2. **A leaked test editor.** After one full run a headless editor of a test temp project (`godot-mcp-max-test-*`) was still running an hour later. Find how a test editor can outlive its file (a failed or timed-out `beforeAll`, a restart inside a test, a worker killed by a timeout) and close it: every Godot pid the helpers start is recorded, and a global teardown stops what is left, by pid, and fails the run naming the test file that leaked. Prove it with a test that leaks on purpose.
3. **Tile layers in the running game.** `get_collision_info {"game": true}` does not list tile layers and `get_physics_layers` does not count them. Add both.

## 1. Things to find out first

Write the answers in the report.

1. **Reading scenes without opening them.** The ways to inspect a `.tscn` that is not open: `ResourceLoader.load` plus `SceneState` (node count, types, properties, groups, connections, instanced scenes, inherited scenes, editable children), `ResourceLoader.get_dependencies`, parsing the text. What each costs on a project with a few hundred scenes, what it does to the editor (loaded resources kept in the cache, import triggered, scripts compiled, `@tool` code run), and which is safe. Decide one way and a cache keyed by file modification time; measure on a generated project of 300 scenes and 300 scripts.
2. **Dependencies.** What `get_dependencies` returns (uid and path forms, type hints), how to find dependencies it does not see (paths in scripts: `preload`, `load`, string literals with `res://`; paths in project settings: main scene, autoloads, the theme, bus layout, icons; paths in export presets), and what "unused" can honestly mean. A file reached only through a string built at run time cannot be seen: say so in every result that claims something is unused.
3. **Editing scenes that are not open.** How to change a property in a scene file safely: open it in the editor, edit with undo and save (visible, slow), or load, change the packed scene and save (no undo, no tab), or edit the text. What happens to an open scene that instances the changed one, and to the same scene if the user has it open with unsaved changes. Decide, and make `cross_scene_set_property` refuse or handle the unsaved case.
4. **Signals.** Connections saved in scenes (`[connection]`), connections made in code (`connect(`, `.connect(`, `signal_name.connect(`), emitters (`emit_signal(`, `.emit(`) and declared signals (`signal x`); how far static reading of GDScript can go without the language server, and whether the language server (already used for diagnostics) can answer "who references this symbol".
5. **Script references.** For a script: scenes whose nodes use it, scripts that `extends` it by path or by `class_name`, `preload`/`load` of it, autoload entries, uses of its `class_name` as a type or in `is`/`as`, and resources whose script it is.
6. **Limits.** Result sizes on a large project: defaults, `limit`, `truncated`, and summaries that stay useful when the list is cut.

## 2. Batch & refactoring tools

### `find_nodes_by_type`
Input: `type` (a class; subclasses included unless `exact: true`; a script `class_name` also works), `scene?` (default the open scene), `project?` (true: every scene file, without opening them), `root?` (a subtree), `where?` (`{"<property>": value}` or `{"<property>": {"op": "eq"|"ne"|"gt"|"lt"|"contains"|"is_null"|"not_null", "value"}}`), `in_group?`, `has_script?`, `limit` (default 200).
Result: `{"nodes": [{"scene", "path", "type", "script"?, "instance_of"?, "matched"?: {<the where properties and their values>}}], "total", "truncated", "scenes_searched"}`.

### `find_signal_connections`
Input: `scene?` / `project?`, `signal?`, `source?`, `target?`, `method?`, `include_code?` (default true: connections made in scripts, each marked `"in_code": true` with file and line).
Result: `{"connections": [{"scene", "source", "signal", "target", "method", "flags", "binds"?, "in_code"?, "file"?, "line"?}], "total", "truncated", "problems": [<a target method that does not exist, a signal the source does not have>]}`.

### `batch_set_property`
Input: `targets`: a list of paths, or a selector `{"type"?, "group"?, "name_pattern"?, "root"?, "where"?}`; `property` and `value`, or `properties: {...}`; `scale?`/`offset?` for numeric and vector properties (multiply or add instead of replace); `dry_run?`.
Result: `{"changed": [{"path", "changes": [{"property", "old_value", "value"}]}], "unchanged": n, "skipped": [{"path", "reason"}], "dry_run"}`. One undo step for all nodes. A node that does not have the property is skipped and listed, not an error, unless nothing at all matched. A selector that matches more than `limit` (default 500) nodes is refused unless `limit` is raised.

### `batch_add_nodes`
Input: `nodes: [{"type" | "scene", "name"?, "parent"?, "properties"?, "groups"?, "script"?, "children"?: [...same form...]}]` (a tree in one call; a later entry's `parent` may name a node made earlier in the same call), `parent?` (the default parent), or a generator: `{"template": {<one node as above>}, "count", "name_format"?: "Coin{n}", "grid"?: {"columns", "spacing"}, "line"?: {"from", "to"}, "circle"?: {"center", "radius"}, "positions"?: [...]}`.
Result: `{"added": [{"path", "type"}], "count"}`. One undo step; if any node cannot be made nothing is added, and the error names the entry. At most 1000 nodes a call.

### `find_node_references`
Input: `path` (a node in the open scene), `project?` (also scenes that instance this scene and reach the node through editable children or exposed paths).
Result: `{"node", "references": [{"kind": "node_path_property" | "signal_source" | "signal_target" | "animation_track" | "tree_parameter" | "remote_transform" | "script_get_node" | "unique_name" | "group_use", "scene", "from"?, "property"?, "file"?, "line"?, "text"?}], "total", "safe_to_delete": <true only when nothing refers to it>, "note"}`. Script lines are found by text (`$Path`, `%Name`, `get_node("...")`, `@onready`) relative to the script's node; the note says paths built at run time are not seen.

### `get_scene_dependencies`
Input: `scene?` (default the open one; or any resource path), `depth` (default: all levels), `reverse?` (what depends on it), `include_builtin?`.
Result: `{"path", "dependencies": [{"path", "uid"?, "type", "exists", "via": [<the chain from the scene>], "kind": "instance" | "script" | "texture" | ...}], "total", "missing": [...], "by_type": {...}, "dependents"?: [...]}`.

### `cross_scene_set_property`
Input: `scenes?` (paths or a glob; default every scene) with a selector as in `batch_set_property` (`type`, `group`, `name_pattern`, `where`), `property` and `value` or `properties`, `dry_run` (default **true**), `confirm?` (needed to write when more than 10 files would change).
Result: `{"dry_run", "files": [{"scene", "nodes": [{"path", "changes"}], "saved"?, "skipped_reason"?}], "files_changed", "nodes_changed"}`. Per question 3: what it does with open scenes, unsaved scenes, instanced and inherited nodes (a property is set where it is defined, or as an override in the instancing scene: decide and document), and how to undo (it reports that file writes outside open scenes are not in the undo history, and returns the old values so the call can be reversed).

## 3. Analysis & search tools

### `find_unused_resources`
Input: `types?` (extensions or resource classes), `include?`/`exclude?` (globs; the addons folder is excluded by default), `limit`.
Result: `{"unused": [{"path", "type", "size_bytes"}], "total", "total_bytes", "roots": [<what counted as used to begin with: main scene, autoloads, project settings paths, export presets>], "referenced_only_by_text": [<files found only as string literals in scripts: used, but worth a look>], "note"}`.

### `analyze_signal_flow`
Input: `scene?` / `project?`, `signal?`, `node?`.
Result: `{"signals": [{"signal", "declared_in", "emitted_in": [{"file", "line"}], "connections": [...]}], "problems": [<declared but never emitted, emitted but never connected, connected to a missing method, connected twice>], "graph": {"nodes", "edges"}, "mermaid"?: <text when `format: "mermaid"`>}`.

### `analyze_scene_complexity`
Input: `scene?` (default the open one), `project?` (a ranking of every scene), `thresholds?`.
Result: `{"scene", "nodes", "max_depth", "by_type": {...}, "scripts", "instances", "resources": {"built_in", "external"}, "file_size_bytes", "heaviest": [<subtrees by node count>], "findings": [{"severity", "what", "where", "suggestion"}]}` with findings such as very deep trees, large built-in resources (a mesh or image stored in the `.tscn`), many unique materials that could be shared, many lights with shadows, particle counts, nodes with identical subtrees that could be a scene, physics bodies without shapes. Each finding names its threshold.

### `find_script_references`
Input: `script` (a path or a `class_name`), `symbol?` (a function, signal or variable of it: where it is used).
Result: `{"script", "class_name"?, "references": [{"kind": "scene_node" | "extends" | "preload" | "load" | "autoload" | "type_use" | "resource_script" | "symbol_use", "file", "line"?, "node"?, "text"?}], "total", "safe_to_delete", "note"}`.

### `detect_circular_dependencies`
Input: `scope?` (`scenes`, `scripts`, `resources`, `all` default), `include?`/`exclude?`.
Result: `{"cycles": [{"kind", "files": [...in order...], "edges": [{"from", "to", "via"}], "severity": "error" | "warning", "why"}], "total"}`: scene instancing cycles (an error in the engine), `preload` cycles between scripts (allowed since 4.x in most forms: a warning that says so), resource cycles.

### `get_project_statistics`
Input: `include?`/`exclude?`, `top` (default 10).
Result: `{"files": {"total", "by_type": {<extension>: {"count", "bytes"}}}, "scenes": {"count", "nodes_total", "largest": [...]}, "scripts": {"count", "lines", "code_lines", "comment_lines", "functions", "classes", "largest": [...], "typed_ratio"?}, "resources": {...}, "assets": {"textures", "audio", "models", "bytes"}, "node_types": {<top classes>}, "autoloads", "input_actions", "addons": [...], "settings": {"renderer", "main_scene", "viewport"}, "time_ms"}`.

## 4. Tests

- A generated fixture project for the cross-project tools, written by a test helper (about 40 scenes and 40 scripts with known instancing, inheritance, signals in scenes and in code, unused files, a scene cycle that the engine refuses to load, a preload cycle, missing dependencies), plus the 300-scene project for timing (question 1).
- Per tool: happy path, every refusal, limits and truncation. Batch edits: the edit-cycle helper (undo, redo, save, fresh editor), exactly one undo step, a failed call changes nothing.
- Reads change nothing: the editor's open scenes, unsaved state, and every file's content and modification time are the same before and after each analysis tool (assert it for all of them in one test).
- Known answers: every count and list for the fixture project is asserted exactly (unused files, cycles, references, statistics).
- `cross_scene_set_property`: dry run writes nothing; a real run changes exactly the reported files and a fresh editor sees the values; an open scene with unsaved changes is handled per question 3; inherited and instanced nodes per the documented rule.
- `find_node_references` and `find_script_references` agree with what breaks: delete the node or script after `safe_to_delete: true` and the project still loads without errors; for a referenced one, each reported reference is real.
- Timing: each project-wide tool on the 300-scene project finishes within the time you document (state it), cold and with the cache.
- **M7b acceptance scenario**: on the fixture project, with tools only: find every `Label` with a small font size across the project and raise it (dry run, then real), add 20 coins on a grid in one call, find what references a node before deleting it, list unused resources, and show the signal flow of one signal from emitter to handlers.
- e2e: every new tool once through the MCP client, and `--toolsets batch,analysis`.
- All default suites green in three consecutive runs and `npm run test:windowed` once; no Godot process left (section 0 item 2 now checks it); isolated home kept.

## 5. Docs

`docs/wiki/Batch.md` and `docs/wiki/Analysis.md` (each with a worked example, and a plain section on what static analysis cannot see); update `docs/wiki/Home.md`, `docs/TOOLS.md`, README. A tool is `stable` only when its tests pass in this environment.

## 6. Ground rules

Same as the earlier specs: English, statically typed GDScript with no analyzer warnings, own code, no commits or pushes, no mention of AI tools, stop Godot processes by pid only, every Godot process through the isolated-home helpers, headless by default and windowed only in gated tests, never move the real pointer or send OS-level input, no sound from the speakers. Prefer public editor APIs; isolate internals in `core/editor_ui.gd` and list them. Report deviations and anything you could not verify.
