# M1d spec: node tools and test isolation

Seventeen tools in the `scene` toolset, and a fix to the test harness. Conventions as in the existing code and earlier specs. All edits use `core/undo.gd` (one undo step per call), `core/scene_access.gd` (node paths, the optional `scene` parameter) and the value parser, and return the standard edit fields (`scene`, `unsaved`, `undo_action`).

## 1. Test isolation (do this first)

Test editors currently read and write the developer's real Godot editor settings and leave folders under the real `app_userdata`. Verified on this machine: starting Godot with `HOME` pointing at a temp folder moves all of that into the temp folder.

- `test/helpers/godot.ts` starts every Godot process (import, editor, lint, any probe) with `HOME` set to a per-run temp folder, removed in teardown. On Windows use the equivalent (`APPDATA`) without testing it.
- Add a test that fails if a test editor's editor-settings path is outside the temp home.
- With a clean editor configuration, check whether any test was relying on the developer's settings and fix it.
- Trash: with `HOME` redirected, find out where `OS.move_to_trash` puts files, and make sure the trash test still proves the real behaviour without touching the developer's Trash.
- Suite time is about 2.5 minutes and will grow. Try running integration files in parallel (automatic ports and separate temp projects allow it). Keep it only if three consecutive full runs are clean; otherwise leave it serial and say why.

## 2. Rules common to these tools

- The scene root cannot be deleted, moved or duplicated; `rename_node` may rename it.
- Nodes that belong to an instanced sub-scene (not owned by the edited scene) can be edited only when the instance has editable children on; otherwise `invalid_params` with a hint that names the instance root. Find out what Godot allows for such nodes (property overrides yes; delete, move, rename no) and enforce exactly that.
- A call that fails validation applies nothing.
- Results report nodes by canonical path after the edit (paths change on rename and move).
- Class names: a `type` may be an engine class or a global script class (`class_name`) from the project; for a script class the node is created from its native base with the script attached. Unknown names get suggestions.

## 3. Tools

### `add_node`
Input: `scene?`, `parent` (default `"."`), `type` (required), `name` (default: the editor's default name for the type, made unique among siblings), `properties` (object, through the value parser), `index` (default last), `script` (optional script path to attach).
Result: `{"path", "name", "type", "parent", "index", "script"?}`.

### `delete_node`
Input: `scene?`, `path`. Deletes the node and its descendants. Undo restores the subtree with owners, groups, signal connections to and from it, and its position among siblings.
Result: `{"path", "type", "descendants": <count>, "connections_removed": <count>}`.

### `duplicate_node`
Input: `scene?`, `path`, `name?`, `parent?` (default: same parent), `index?` (default: right after the original). Copies descendants, groups, scripts and, as the editor's duplicate does, internal signal connections.
Result: `{"path", "name", "source", "descendants"}`.

### `move_node`
Input: `scene?`, `path`, `parent?` (new parent), `index?`, `keep_global_transform` (default true). At least one of `parent` and `index`. Moving a node into itself or its own descendant is refused. A name clash under the new parent is `already_exists`. Ownership stays correct so the node is still saved.
Result: `{"path", "old_path", "parent", "index", "kept_global_transform"}`. Find out whether Godot's own reparent fixes NodePath properties and animation tracks that pointed at the moved node; do the same if a public API allows, otherwise list the properties that still hold the old path in `"stale_references"`.

### `rename_node`
Input: `scene?`, `path`, `name`. The name is validated the way the editor does (no `.`, `:`, `@`, `/`, `"`, `%`; not empty). A sibling with that name is `already_exists`; do not rename silently to `Name2`. References as for `move_node`.
Result: `{"path", "old_path", "name", "old_name"}`.

### `update_property`
Input: `scene?`, `path`, and either `property` + `value`, or `properties` (object of name to value). All properties in one call are one undo step.
- Property names may be indexed (`position:x`, `mesh:size`, `material_override:albedo_color`); an indexed path that goes through a resource edits that resource in place, with undo.
- Unknown property: `not_found` with suggestions from the node's property list. Read-only or non-editable properties are refused with the reason.
- Values go through the value parser with the property's type and hint, so enum names, colours, vectors and resource paths work.
Result: `{"path", "changes": [{"property", "old_value", "old_type", "value", "type"}]}`. A value equal to the current one is reported with `"unchanged": true` and creates no undo step if nothing else changed.

### `get_node_properties`
Input: `scene?`, `path`, `names` (exact property names, may be indexed), `changed_only` (default true: only properties whose value differs from the class or script default), `category` (a class name such as `Node3D`, or `script`), `limit` (1 to 1000, default 200).
Result: `{"path", "type", "script"?, "properties": {name: {"value", "type", "default"?, "changed", "category", "hint"?, "options"?, "read_only"?}}, "total", "truncated"}`. `options` lists enum or flag names when the property has that hint. Only editor-visible properties (those the Inspector shows) unless named explicitly in `names`. Script-exported variables are included under category `script`.

### `add_resource`
Input: `scene?`, `path`, `property` (may be indexed), and either `type` (a Resource class to create, for example `BoxShape3D`, `StandardMaterial3D`) with optional `properties`, or `resource` (a file to load). The class must be instantiable, inherit `Resource`, and fit the property's expected type; otherwise `invalid_params` listing compatible classes where the hint gives them.
Result: `{"path", "property", "resource": {"class", "path"?}, "replaced": <bool>}`. One undo step.

### `set_anchor_preset`
Input: `scene?`, `path` (a `Control`), `preset` (the names of `Control.LayoutPreset` in snake case: `top_left`, `center`, `full_rect`, ...), `resize_mode` (`minsize` default, `keep_width`, `keep_height`, `keep_size`), `margin` (default 0). A node that is not a `Control`, or a `Control` whose parent is a `Container` that controls its layout, is refused with the reason.
Result: `{"path", "preset", "anchors": {...}, "offsets": {...}}`.

### `connect_signal`
Input: `scene?`, `source`, `signal`, `target`, `method`, `flags` (array of `deferred`, `one_shot`, `reference_counted`), `binds` (array of values), `unbinds` (int).
- The connection is saved with the scene (persist flag) and appears in the editor's Node dock.
- The signal must exist on the source (suggestions otherwise). The method must exist on the target's script or class unless `allow_missing_method` is true; the result then has `"method_exists": false`.
- An identical existing connection is `already_exists`.
Result: `{"source", "signal", "target", "method", "flags", "binds", "unbinds", "method_exists"}`.

### `disconnect_signal`
Input: `scene?`, `source`, `signal`, `target`, `method`. No such connection: `not_found` listing the signal's existing connections in `data`. Connections that come from an instanced scene's own file cannot be removed here; say so.
Result: the removed connection.

### `get_node_groups`
Input: `scene?`, `path`. Result: `{"path", "groups": [{"name", "source": "scene" | "instance" | "inherited", "global": <bool>}]}`. `global` is true for groups registered in the project's global groups.

### `set_node_groups`
Input: `scene?`, `path`, and either `groups` (the full new list) or `add` and/or `remove`. Group names are validated. Groups that come from an instanced or inherited scene cannot be removed; the call is refused naming them.
Result: `{"path", "groups": [...], "added": [...], "removed": [...]}`.

### `find_nodes_in_group`
Input: `scene?`, `group`, `limit` (1 to 2000, default 200). Result: `{"group", "nodes": [{"path", "name", "type"}], "total", "truncated"}`. A group no node is in returns an empty list, with `"known_groups"` listing the groups used in the scene.

### `get_editor_selection`
Input: none. Result: `{"scene", "nodes": [{"path", "name", "type"}]}`.

### `select_nodes`
Input: `scene?`, `paths` (1 to 200), `inspect` (default true: show the first node in the Inspector), `add` (default false: replace the selection).
Result: `{"selected": [paths], "inspected": <path or null>}`. Focusing the 3D or 2D viewport on the selection is out of scope here; it needs a windowed editor and comes with the editor tools.

### `clear_editor_selection`
Input: none. Result: `{"cleared": <count>}`.

Selection changes are not undo steps and do not mark the scene unsaved. Verify that the selection API works in a headless editor; if part of it does not, report exactly what and keep the tool `wip`.

## 4. Tests

A shared helper runs the edit cycle for every editing tool: apply and check the live tree; undo and check the scene is identical to before (compare a full dump of tree, properties, groups and connections, not just the edited node); redo and check; save; check the `.tscn` text on disk; start a fresh editor and check again. Assert that one call is exactly one undo step, and that a failed call leaves both the scene and the undo history untouched.

Per tool: every parameter, every error path, and the rules of section 2 (root, instanced children with and without editable children, inherited scene nodes). Specific cases:
- `add_node`: 2D, 3D, Control, a script class, with properties of several types, index positions, name uniqueness.
- `delete_node`: subtree with groups and connections in both directions; undo restores all of it.
- `move_node`: reorder, reparent, keep and do not keep global transform (assert the numbers), into own descendant, name clash.
- `rename_node`: invalid characters, clash, root, references.
- `update_property`: every value kind the parser supports on real node properties, indexed paths into vectors and resources, enum by name, resource by path, read-only, unknown with suggestions, several properties in one step.
- `get_node_properties`: defaults versus changed, script exports, enum options, category filter, limit.
- `add_resource`: new shape on a CollisionShape3D, new material, mesh on a MeshInstance3D, load from file, wrong class.
- `set_anchor_preset`: every preset on a Control under a plain Control, refusal under a Container.
- Signals: connect with binds and flags, the saved `[connection]` line on disk, duplicate, missing method, disconnect, connection from an instance.
- Groups: scene, instance and inherited sources; full replace; add and remove; refusal.
- Selection: select, add, clear, inspect.

End to end: `tools/list` shows thirty-eight stable tools; each new tool called once.

Acceptance (milestone M1 exit): one scripted scenario through the MCP client that, using only stable tools, creates a 3D scene, builds a hierarchy of at least eight nodes with meshes, a light, a camera, a collision shape, a group and a signal connection, saves it, reopens it in a fresh editor and compares the tree, then undoes every step back to the empty scene.

All earlier tests keep passing. Log check after each file still applies.

## 5. Documentation

New `docs/wiki/Node.md` with a section per tool and real examples; the editable-children and instance rules explained once at the top. `Home.md`, `README.md`, `docs/TOOLS.md` as before. In the README's test section, state that tests run with an isolated home folder.

## 6. Rules

Same as the earlier specs: English, statically typed GDScript with no analyzer warnings, own code, no commits or pushes, no mention of AI tools, stop Godot processes by pid only, headless editor only, games in tests run with `--headless`. Prefer public editor APIs; isolate internals in `core/editor_ui.gd` and list them. Report deviations and anything skipped or unverified.
