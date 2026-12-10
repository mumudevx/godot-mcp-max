# M1a spec: project read tools and value encoding

Six read-only tools in the `core` toolset, the output side of the value encoding, and one hardening item left from M0. Follow the conventions already in the repository (M0 spec, existing code and tests).

## 1. Value encoding, output side

`core/json_safe.gd` currently writes non-JSON engine types as `var_to_str` strings. Make that a defined, tested contract, in a new `core/variant_codec.gd` used by `json_safe.gd`:

| Godot value | JSON |
|---|---|
| null, bool, int, float, String | native (non-finite floats become null, as today) |
| StringName, NodePath | plain string |
| Array, typed arrays, Packed*Array | array (elements encoded recursively). PackedByteArray longer than 256 bytes: `{"$bytes": <length>}` |
| Dictionary | object; non-string keys are encoded to their string form |
| Vector2/3/4 (and i variants), Rect2(i), Color, Quaternion, Basis, Transform2D/3D, Plane, AABB, Projection | constructor string exactly as `var_to_str` prints it, for example `"Vector2(1, 2)"`, `"Color(1, 0, 0, 1)"` |
| Resource with a file path | `{"$resource": "res://x.tres", "class": "StandardMaterial3D"}` |
| Resource without a path (built-in or sub-resource) | `{"$resource": null, "class": "BoxShape3D"}` |
| Node | `{"$node": "<path relative to the edited scene root, or absolute>", "class": "Node3D"}` |
| Other Object | `{"$object": "<class>"}` |
| Callable, Signal, RID | `{"$callable": "<method>"}`, `{"$signal": "<name>"}`, `{"$rid": <id>}` |

Rules: never recurse into a Resource's or Object's properties; cap nesting at 32 levels and write `{"$truncated": "depth"}` beyond it; cycles in arrays and dictionaries must not hang.

Add `type_name(value) -> String` returning the Godot type name (`"Vector2i"`, `"Color"`, `"PackedStringArray"`, the class name for objects). Tools that return values of varying type report it next to the value.

The input side (parsing these forms back into typed values) is the next group. Do not build it now.

## 2. Path rules (shared helper `core/paths.gd`)

- Tools in this group accept only `res://` paths. A path without a scheme is treated as relative to `res://`.
- Normalise with `simplify_path`. Anything that resolves outside `res://`, contains `..` after normalisation, or is `user://` or absolute returns `invalid_params` with a hint.
- A path that does not exist returns `not_found`, with up to five closest existing paths in `data.suggestions` where that is cheap.
- Hidden entries (names starting with `.`, which includes `.godot`) are excluded unless the tool has `include_hidden: true`. Folders containing `.gdignore` are listed as folders but not descended into, and flagged `"ignored": true`.

## 3. Tools

All list results carry `truncated: true` when a limit cut them, plus the total where it is known. Limits are validated in the server schema and again in the plugin.

### `get_filesystem_tree`

Input: `path` (default `res://`), `max_depth` (1 to 20, default 3), `include` and `exclude` (arrays of glob patterns matched against the file name, for example `*.tscn`), `include_hidden` (default false), `include_import_files` (default false; hides `*.import` and `*.uid`), `max_entries` (1 to 10000, default 2000).

Result: a nested tree. Folder: `{"name", "path", "dirs": [...], "files": [...], "file_count", "ignored"?}`. `file_count` is the number of matching files directly inside. A folder at the depth limit has `"dirs_omitted": <n>` instead of `dirs` when it has subfolders. File: `{"name", "type"}` where `type` is the resource type from `EditorFileSystem` (for example `PackedScene`, `GDScript`, `CompressedTexture2D`), or `""` for files Godot does not import. Sorted: folders then files, each by name, case-insensitive.

### `search_files`

Input: `query` (required, non-empty), `match` (`substring` default, `glob`, `fuzzy`), `path` (default `res://`), `types` (resource type names; a file matches if its type is or inherits one of them, so `Texture2D` finds compressed textures), `extensions` (without dot), `limit` (1 to 1000, default 100), `include_hidden`.

- `substring`: case-insensitive, against the path relative to `res://`.
- `glob`: against the relative path; `*` does not cross `/`, `**` does, `?` matches one character.
- `fuzzy`: characters of the query appear in order in the relative path; score favours matches in the file name, consecutive characters and starts of words. Results sorted by score, then path.

Result: `{"matches": [{"path", "type", "score"?}], "total", "truncated"}`.

### `search_in_files`

Input: `query` (required), `regex` (default false), `case_sensitive` (default false), `whole_word` (default false), `path`, `extensions` (default `gd, cs, tscn, tres, gdshader, gdshaderinc, cfg, godot, json, md, txt`), `context_lines` (0 to 5, default 0), `limit` (1 to 2000, default 200 matches), `include_hidden`.

Behaviour: skips files over 2 MB and files that are not valid UTF-8, counting them in `skipped`. An invalid regular expression returns `invalid_params` with the engine's reason if available. Multiple matches on a line are one result with the first column.

Result: `{"matches": [{"path", "line", "column", "text", "before"?, "after"?}], "files_searched", "files_matched", "skipped", "truncated"}`. `line` and `column` are 1-based. `text` is the line without its line ending, cut to 400 characters with `"text_truncated": true` when cut.

### `get_project_settings`

Input: `prefix` (for example `display/window`), `keys` (exact names), `changed_only` (default true: only settings whose value differs from the engine default or that are stored in `project.godot`), `limit` (1 to 2000, default 300). With neither `prefix` nor `keys`, and `changed_only` true, it returns everything the project has set.

Result: `{"settings": {"display/window/size/viewport_width": {"value": 1152, "type": "int", "default": 1152, "changed": false}}, "total", "truncated"}`. `default` is present when the engine knows one. A name in `keys` that does not exist is listed in `"missing"`, not an error. Values use the encoding of section 1. Settings are sorted by name.

### `uid_to_project_path`

Input: `uid` (`uid://...`). Result: `{"uid", "path"}`. Malformed uid: `invalid_params`. Unknown uid: `not_found`.

### `project_path_to_uid`

Input: `path`. Result: `{"path", "uid"}`. `uid` is null with `"reason"` when the file exists but has no UID. Missing file: `not_found`.

## 4. Hardening from M0

On Unix, create `endpoint.json` with permissions 0600 (it holds the token), and verify it in a test. Keep the atomic write.

## 5. Tests

Extend the fixture with what the cases need: nested folders, a scene, a script, a resource, a shader, a text file, a hidden folder, a folder with `.gdignore`, a file over 2 MB generated at test time (do not commit it), a non-UTF-8 file, files with spaces and non-ASCII names.

For each tool: every parameter exercised, every limit (below, at, above), every error path, path traversal attempts (`res://../x`, `../x`, `/etc/passwd`, `user://x`), and results compared against the fixture exactly, not just by shape. Fuzzy ranking gets explicit ordering assertions. For the codec: one integration test per row of the table in section 1 through `internal.echo` or a new internal method that returns engine values, plus depth cap and a cyclic array.

End to end: `tools/list` shows the eight stable tools; each new tool is called once through the MCP client; schema violations (wrong type, out-of-range limit) are rejected by the server without reaching the editor.

All M0 tests keep passing. The log check after each file still applies.

## 6. Documentation

- `docs/wiki/Project.md`: a section per tool with purpose, parameters table, one real example call and result from the fixture, errors, limits.
- New `docs/wiki/Values.md`: the encoding table with examples.
- `docs/wiki/Home.md` and `README.md` status table updated. `docs/TOOLS.md`: set tools to `stable` only when all their tests pass.

## 7. Rules

Same as M0 section 8: English, statically typed GDScript with no analyzer warnings, own code, no commits or pushes, no mention of AI tools, stop Godot processes by pid only, headless editor only. Report deviations and anything skipped or unverified.
