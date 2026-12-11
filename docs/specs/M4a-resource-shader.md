# M4a spec: resource and shader tools, and promotion of the pixel tools

Eleven new tools: five in a new `resource` toolset, six in a new `shader` toolset. Before them, a housekeeping step. Conventions as in the existing code and earlier specs.

Windowed runs are now allowed for tests gated by `GODOT_MCP_MAX_WINDOWED_TESTS=1` (a windowed editor and a windowed game appear on the developer's screen for a few seconds). Keep them few and short, keep the default suites headless, and never leave a window open.

## 0. Promote the pixel tools (do this first)

The gated windowed tests of `get_editor_screenshot`, `get_game_screenshot`, `capture_frames` and `record_frames` pass on this machine, and `set_editor_camera` was checked by hand in a windowed editor (the view moved to the requested position and the screenshots before and after differ).

- Strengthen the windowed tests so they prove content, not only size: a scene with known coloured objects, and assertions on pixel colours or on `compare_screenshots` regions (editor 3D view, game view, a frame sequence in which an object moves).
- Add a windowed test for `set_editor_camera` (3D and 2D): the reported camera state and a changed screenshot.
- Run them. Set the five tools to `stable` only if they pass three times in a row; update the manifest tests, the e2e tool lists, `docs/TOOLS.md`, the wiki pages and the README accordingly. Document that these tools need a windowed editor or game.
- `test/integration/screenshots.test.ts` had a teardown bug that was fixed after M3 (the windowed session must not use `ToolSession.stop()`, which asserts that no editor of the file is left); keep that in mind for new windowed tests.
- A known flake to look at while you are in the test helpers: `node-structure.test.ts` "duplicates an instance as an instance" once failed at "a fresh editor loads the saved scene as it was" (the dump was of another scene right after an editor start; probably a race between `open_scene` and the dump). Find the cause and fix it in the helper or the tool, whichever is wrong.

## 1. Things to find out first

Write the answers in the report.

1. **Shader diagnostics.** How to get a shader's compile errors with line numbers in the editor, for a file and for text not written yet, headless and windowed (the headless renderer is a dummy: find out whether it compiles shaders at all). If headless cannot check, say so in the result (`"checked": false`) instead of reporting a shader as valid.
2. **Shader uniforms.** How to list a shader's uniforms with type, hint, default and group without rendering.
3. **Editing resource files.** For a `.tres` that is in use by open scenes: how to change a property so that open scenes see it, the file on disk is updated, nothing else in the file is rewritten needlessly, and undo works; which history the undo step belongs to (the resource's own or the global one), and how a test can undo it.
4. **Sub-resources.** How nested resources (a material inside a mesh, a gradient inside a texture) are addressed and changed, both built into a scene and inside a `.tres`.
5. **Previews.** Whether `EditorResourcePreview` produces thumbnails headless; what it returns for a material, a mesh, a texture, a scene.
6. **Import.** How to tell reliably that a set of files has finished importing (new files copied in from outside), including failed imports and their error text.

## 2. Resource tools (`resource` toolset)

Property paths may be nested (`albedo_color`, `gradient:colors`, `surface_0/material:roughness`) as in the node tools. Values go through the value parser.

### `read_resource`
Input: `path` (a resource file: `.tres`, `.res`, `.material`, `.gdshader`, an imported asset), `names` (optional), `changed_only` (default true), `depth` (how deep to expand sub-resources, default 1, max 4), `limit`.
Result: `{"path", "uid", "type", "script"?, "properties": {...as get_node_properties...}, "sub_resources": [...], "used_by": [..files that depend on it, up to 50..], "imported": bool}`. Reads through the editor's loaded copy so unsaved edits are visible, and says so (`"unsaved": bool`).

### `create_resource`
Input: `path`, `type` (a Resource class, or a project `class_name` that extends Resource), `properties` (optional), `overwrite` (default false).
Result: `{"path", "uid", "type", "created": true, "overwritten"}`. Abstract or non-resource classes are refused with suggestions. Text formats (`.tres`) by default; `.res` allowed.

### `edit_resource`
Input: `path`, and `property` plus `value`, or `properties` (several, all or nothing); `save` (default true).
Result: `{"path", "changes": [{"property", "old_value", "value", "type"}], "saved", "used_by_open_scenes": [...], "undo_action"}`. Imported assets (a `.png` texture, a `.glb`) are refused with a hint about import settings. One undo step.

### `get_resource_preview`
Input: `path`, `size` (default 256, max 1024).
Result: the thumbnail as an image plus `{"path", "width", "height", "type"}`; a clear error when the editor cannot make one (headless, or a type without previews).

### `wait_for_import`
Input: `paths` (optional; default: everything pending), `timeout_ms` (default 30000, max 300000), `rescan` (default true).
Result: `{"done": bool, "files": [{"path", "state": "imported" | "failed" | "pending" | "not_found" | "not_importable", "type"?, "error"?}], "waited_ms"}`. A timeout is a normal result with `done: false`.

## 3. Shader tools (`shader` toolset)

### `create_shader`
Input: `path` (`.gdshader`), `content`, or a template from `shader_type` (`spatial`, `canvas_item`, `particles`, `sky`, `fog`; default `spatial`) and optional `template` (`blank`, `unshaded`, `basic_lit`, and a few useful starting points per type that you design and test); `overwrite`.
Result: `{"path", "uid", "created", "shader_type", "valid" | null, "checked": bool, "errors": [{"line", "message"}], "uniforms": [...]}`.

### `read_shader`
Like `read_script`: `path`, `start_line`, `max_lines`; result with `content`, line fields, `revision`, `shader_type`, `uniforms`, and `includes` (the `#include` files it uses).

### `edit_shader`
The same three edit modes, rules and guarantees as `edit_script` (`replacements`, `line_edits`, `content`, `expected_revision`, all or nothing, bytes outside the edit untouched), sharing its implementation. Materials that use the shader in open scenes show the new shader when the call returns. Result as `edit_script`, with `valid`, `checked`, `errors` and `uniforms`.

### `assign_shader_material`
Input: `scene?`, `path` (node), `shader` (res:// path), `target` (`material` for CanvasItem, `material_override` default for GeometryInstance3D, `surface_<n>` for a mesh surface, `process_material` for particles, or a property name), `params` (optional uniform values), `share` (default false: a new ShaderMaterial for this node; true: reuse an existing ShaderMaterial with that shader in the scene).
Result: `{"path", "target", "shader", "replaced": <previous material summary or null>, "params_set": [...]}` plus the edit fields. One undo step. A node that cannot take the material is refused with the targets it does have.

### `set_shader_param`
Input: `scene?`, `path` (node) and `target?` (as above; default: the first ShaderMaterial found on the node), or `resource` (a material file); `param` plus `value`, or `params`.
Values are parsed for the uniform's type (colour hints accept colour names and hex, `sampler2D` accepts a texture path). An unknown uniform gets suggestions. One undo step. Result: `{"material", "changes": [{"param", "old_value", "value", "type"}]}` plus the edit fields.
Input `game: true` sets the value in the running game instead (through the game bridge, no undo, not saved).

### `get_shader_params`
Input: the same addressing, `game?`.
Result: `{"material", "shader", "params": [{"name", "type", "hint"?, "group"?, "value", "default", "changed": bool}]}`.

## 4. Tests

- Per tool: happy path, every refusal, edge cases, with the edit-cycle helper (undo, redo, save, fresh editor) for every scene or resource edit.
- `edit_resource` on a material used by two open scenes; on a resource with nested sub-resources; on a custom Resource class with exported variables of many types; a failed call leaves the file byte-identical.
- Shader diagnostics: a table of at least 12 broken shaders with the expected line and message fragment, in whichever mode can check them; if only a windowed editor can, a small gated windowed test covers the table and the headless tests assert `checked: false`.
- Uniform listing for every uniform type and hint, including groups, arrays and `instance uniform`.
- Windowed, gated: assign a shader that outputs a flat colour and check the pixel colour in the editor 3D view and in the game; change a colour uniform with `set_shader_param` (editor, then `game: true`) and check the pixels again; `get_resource_preview` of a material returns a non-empty image.
- `wait_for_import`: copy a PNG, a GLB and a broken file into the project from outside, then wait; check states and that the resources load.
- e2e: every new tool once through the MCP client.
- All default suites stay green in three consecutive runs; no Godot process left; isolated home kept.

## 5. Docs

`docs/wiki/Resource.md`, `docs/wiki/Shader.md`; update `docs/wiki/Home.md`, `docs/TOOLS.md`, README. A tool is `stable` only when its tests pass in this environment, including its gated windowed tests where it has any.

## 6. Ground rules

Same as the earlier specs: English, statically typed GDScript with no analyzer warnings, own code, no commits or pushes, no mention of AI tools, stop Godot processes by pid only, every Godot process through the isolated-home helpers, headless by default and windowed only in gated tests. Prefer public editor APIs; isolate internals in `core/editor_ui.gd` and list them. Report deviations and anything skipped or unverified.
