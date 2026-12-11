# M1c spec: scene tools

Ten tools in a new `scene` toolset, plus the shared pieces every later scene-editing tool needs: access to the edited scene, node-path resolution, and UndoRedo helpers. Conventions as in the existing code and earlier specs.

## 1. Shared pieces

### `core/scene_access.gd`

- Current edited scene root, its file path, whether it has unsaved changes, and the list of open scenes.
- **Node paths.** A node is addressed by its path relative to the scene root. `"."` and `""` mean the root. Because callers often include the root's own name, a path whose first segment equals the root name is also accepted (`"Main/Player"` for `"Player"`), when the plain lookup fails. Absolute `/root/...` paths are rejected with a hint. A path that does not resolve returns `not_found` with up to five closest node paths in `data.suggestions`.
- Every node is reported back with the same canonical form: path relative to the root, `"."` for the root.
- **Scene targeting.** Tools that read or edit a scene take an optional `scene` parameter (a `res://` path). Without it they act on the current edited scene; if none is open they return a new error code `no_scene_open` with a hint to use `open_scene` or `create_scene`. With it: if that scene is the current one nothing happens; if it is open in another tab the editor switches to it; if it is not open it is opened. The result then carries `"scene_switched": true` or `"scene_opened": true`.

### `core/undo.gd`

Helper around `EditorUndoRedoManager` so that each tool call is one named undo step in the history of the scene it edits. Every scene edit in this and later groups goes through it. After an edit the scene is marked unsaved, exactly as if the user had made the change by hand.

Test-only methods `internal.undo {scene?}` and `internal.redo {scene?}` perform one undo or redo on a scene's history and return what the editor reports.

### Edit results

Every tool that edits a scene returns `"scene": "<res path or null>"` and `"unsaved": true` along with its own fields, and the name of the undo action it created in `"undo_action"`.

### Dialogs

Find out which of these operations can raise a modal editor dialog (missing dependencies on open, overwrite confirmation, save prompts on play), in a headless editor and in principle in a windowed one. A tool must never leave a dialog open or hang behind one: either avoid the code path that raises it or detect and report it as `editor_busy` with the dialog text. Say in the report what you found.

## 2. Tools

### `get_scene_tree`

Input: `scene?`, `root` (node path, default `"."`), `max_depth` (1 to 64, default 8), `max_nodes` (1 to 5000, default 500), `include_properties` (array of property names to read on every node that has them, for example `["position", "visible"]`; default none).

Result: `{"scene", "unsaved", "root": <node>, "total_nodes", "returned_nodes", "truncated"}`. Node: `{"name", "type", "path", "script"?, "instance"?, "groups"?, "unique_name"?, "children": [...], "children_omitted"?, "properties"?}`.
- `type` is the engine class; `script` is the attached script path; `instance` is the scene file when the node is the root of an instanced scene.
- Children that belong to an instanced sub-scene (not editable in this scene) are not expanded unless editable children is on; the node gets `"instance_children": <count>`.
- `groups` lists only groups saved in the scene. `unique_name` is true for `%Name` nodes.
- Truncation is breadth-first, as in `get_filesystem_tree`.

### `get_scene_file_content`

Input: `path` (a `.tscn` or `.escn`), `max_bytes` (1 KB to 2 MB, default 256 KB).

Result: `{"path", "content", "size", "lines", "truncated", "format_version", "uid"?}`. Binary scenes (`.scn`) return `invalid_params` with a hint to use `get_scene_tree`. Truncation cuts at a line boundary. This reads the file on disk; the result has `"open_with_unsaved_changes": true` when the scene is open and modified, because the file is then behind the editor.

### `create_scene`

Input: `path` (must end in `.tscn`), `root_type` (an instantiable class that inherits `Node`; required unless `inherits` is given), `inherits` (a scene path, to create an inherited scene), `root_name` (default: the file name in PascalCase), `open` (default true), `overwrite` (default false).

Behaviour: the write-target policy applies; missing folders are created; an existing file is `already_exists` unless `overwrite`. The file is saved, registered with the editor's file system (so it has a UID and a type at once), and opened when `open` is true. Unknown class, abstract class or non-Node class is `invalid_params` with close class-name suggestions.

Result: `{"path", "uid", "root": {"name", "type"}, "opened", "overwritten"}`.

### `open_scene`

Input: `path`. Result: `{"path", "root": {"name", "type"}, "already_open", "open_scenes": [paths], "node_count"}`. Returns only when the scene is the current edited scene. A scene that fails to load (broken file, missing dependency) is an error that names the cause from the editor log.

### `delete_scene`

Input: `path`, `force` (default false), `permanent` (default false).

Behaviour: refused unless `force` when the scene is the project's main scene or when other files depend on it; the error lists the dependents in `data`. If the scene is open it is closed first; an open scene with unsaved changes is refused unless `force`. By default the file goes to the system trash; `permanent` deletes it. If the trash is unavailable (verify what happens in a headless editor) and `permanent` is false, return an error that says so rather than deleting silently. The editor's file system is updated. The write-target policy applies.

Result: `{"path", "deleted": true, "trashed", "was_open", "dependents": [paths]}`.

### `add_scene_instance`

Input: `scene?` (the scene being edited), `instance` (path of the scene to instance, required), `parent` (node path, default `"."`), `name` (default: the instanced scene's root name, made unique among siblings the way the editor does), `properties` (object of property name to value, applied to the instance root through the value parser), `index` (position among siblings, default last).

Behaviour: one undo step. The new node is owned by the edited scene root so it is saved. Instancing a scene into itself, or into a scene it already contains directly or indirectly, is refused. A property that does not exist or fails to parse fails the whole call with nothing applied.

Result: `{"path", "name", "type", "instance", "parent", "index"}` plus the edit fields.

### `save_scene`

Input: `scene?` (default current), `save_as` (new `res://` path; write-target policy; `already_exists` unless `overwrite`), `overwrite`.

Result: `{"path", "saved": true, "was_unsaved", "saved_as"?}`. A scene that has never been saved and no `save_as`: `invalid_params` with a hint. Saving must not raise a dialog.

### `play_scene`

Input: `mode` (`main` default, `current`, `custom`), `path` (required for `custom`), `restart` (default false), `timeout_seconds` (1 to 120, default 30).

Behaviour: `main` without a main scene set is `invalid_params` with a hint. If a game is already running: `already_playing` (new error code) unless `restart`, which stops it first. Returns once the game process has started and the editor reports it as playing. If the game exits within the first second (for example a script error at startup), the result says so and includes the errors from the editor log. Record how Godot handles unsaved scenes on play in a headless editor (saves them, prompts, or runs the file on disk) and make the tool's behaviour explicit: report `"saved_before_play": [paths]` if it saves.

Result: `{"playing": true, "mode", "scene", "pid"?, "restarted"}`.

### `stop_scene`

Input: none. Result: `{"was_playing", "stopped": true}`. Returns once the game process is gone. Not playing is not an error.

### `get_scene_exports`

Input: `path` (a scene file; it does not need to be open).

Result: `{"path", "nodes": [{"path", "type", "script", "exports": [{"name", "type", "hint"?, "hint_string"?, "value", "default", "overridden"}]}]}`. Lists every node with a script that has `@export` variables, including export groups and categories as `"group"` on each export. Must not instantiate the scene or run its scripts; read it through `SceneState` and the scripts' property lists.

## 3. Fixture and running games in tests

Add scenes the cases need: nested hierarchy, an instanced sub-scene, an inherited scene, a scene with exported variables (with groups, an enum, a resource export, an overridden and a default value), a scene with a missing dependency, a scene whose script fails at startup, groups and a unique-name node.

A headless editor starts the game in a real window. Tests that play a scene must set `editor/run/main_run_args` to `--headless` in their temp project so no window appears on the developer's screen. Confirm in a test that the game then runs headless.

## 4. Tests

For each tool: every parameter, every limit, every error path, and results compared with the fixture exactly.

Edits (`add_scene_instance`, and scene state after `create_scene` / `save_scene`): after the call check the live tree; undo and check it is gone; redo and check it is back; save; read the `.tscn` text from disk; start a fresh editor on the same project and check the tree again. Check that one tool call is exactly one undo step.

Specific cases: node-path resolution (root forms, root-name prefix, `%Unique` if supported, not found with suggestions, absolute path rejected); scene targeting (current, other tab, not open); `create_scene` for 2D, 3D, Control and an inherited scene; `delete_scene` for main scene, dependents, open with unsaved changes, trash and permanent; `play_scene` main, current, custom, already playing, restart, no main scene, startup script error; `stop_scene` when playing and when not; play then kill the game process from outside and check the editor state the tools report.

End to end: `tools/list` shows twenty-one stable tools; each new tool called once; `--toolsets core` hides the scene tools.

All earlier tests keep passing. Log check after each file still applies. No Godot process may be left after the suite, including game processes.

## 5. Documentation

New `docs/wiki/Scene.md`: node paths and scene targeting explained once at the top, then a section per tool with real examples. Add the undo behaviour and the trash behaviour. `Home.md`, `README.md`, `docs/TOOLS.md` as before.

## 6. Rules

Same as the earlier specs: English, statically typed GDScript with no analyzer warnings, own code, no commits or pushes, no mention of AI tools, stop Godot processes by pid only, headless editor only. Prefer public `EditorInterface` APIs; where an internal editor node is the only way, isolate it in `core/editor_ui.gd` and list it in the report. Report deviations and anything skipped or unverified.
