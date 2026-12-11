# M1b spec: value parser, project write tools, search follow-ups

Three write tools in the `core` toolset (`set_project_setting`, `add_autoload`, `remove_autoload`), the input side of the value encoding, a write-target policy, and two fixes to the M1a search tools. Conventions as in the existing code and earlier specs.

## 1. Value parser (`core/value_parser.gd`)

The parser turns a JSON value into a typed Godot value. It is driven by the target type: the caller passes the expected `Variant.Type` and, where it has them, the property hint and hint string (from a property-info dictionary). Every later tool that sets a property or parameter uses it, so it must be strict and its errors must tell a model exactly what to send instead.

It must never call `str_to_var`, `Expression` or anything else that can construct objects or run code. Constructor strings are read by its own small tokenizer.

### Accepted input per target type

| Target | Accepted |
|---|---|
| bool | `true`, `false`. Strings `"true"`, `"false"`. Numbers are rejected. |
| int | Integral JSON numbers (`3`, `3.0`), strings of integers. With an enum hint: one of the enum names from the hint string, case-insensitive. With a flags hint: an array of flag names, or the integer. Non-integral numbers are rejected. |
| float | Any finite JSON number, numeric strings, `"inf"`, `"-inf"`, `"nan"`. |
| String, StringName, NodePath | A string. Numbers and booleans are rejected, not stringified. |
| Vector2/3/4 and i variants | Constructor string (`"Vector2(1, 2)"`), array of numbers (`[1, 2]`), object with `x`, `y`, `z`, `w`. Integer vectors require integral components. Wrong component count is an error. |
| Color | Constructor string with 3 or 4 components, hex `"#rgb"`, `"#rgba"`, `"#rrggbb"`, `"#rrggbbaa"` (the `#` is optional for 6 and 8 digits), a Godot named colour (`"red"`, `"cornflower_blue"`, case-insensitive), array of 3 or 4 numbers, object with `r`, `g`, `b` and optional `a`. |
| Rect2(i), Quaternion, Plane, AABB, Basis, Transform2D, Transform3D, Projection | The constructor string exactly as the output encoding prints it, or a flat array of numbers of the right length. Rect2 also accepts `{"position": ..., "size": ...}`; AABB likewise. Transform3D also accepts `{"basis": ..., "origin": ...}`. |
| Array | A JSON array. For a typed array, each element is parsed with the element type; the error names the index. |
| Packed*Array | A JSON array of the right element kind. PackedByteArray also accepts `{"$base64": "..."}`. |
| Dictionary | A JSON object. For a typed dictionary, keys and values are parsed with their types. |
| Object (Resource properties) | `null` (clears), a `res://` or `uid://` string, or `{"$resource": "res://..."}`. The file must exist and load, and the loaded resource must be of the class the property hint asks for. Other object forms are rejected with an explanation. |
| Untyped (`TYPE_NIL`, a Variant slot) | JSON-native values stay as they are, except that a string that is a complete constructor expression of a known type, or a `#` hex colour, becomes that type. `{"$string": "Vector2(1, 2)"}` forces a literal string. `{"$resource": ...}` loads a resource. |

Constructor strings: `TypeName(args)` where args are numbers (integers, decimals, exponents, `inf`, `-inf`, `nan`), with optional whitespace, for the types listed above only. `Transform3D` and `Transform2D` are accepted in the flat form that `var_to_str` prints. Anything else is rejected: no nested arbitrary expressions, no identifiers, no function calls.

Round trip: for every type the output codec writes as a constructor string, plain string or array, `parse(encode(value), type)` must equal `value`. This is a required property test over a table of values including negatives, zero, large and tiny magnitudes, and non-finite components.

Result: `{ok: true, value}` or `{ok: false, message, expected}` where `message` names the parameter path (for example `value[2].x`), the type expected, what was received, and one accepted example. Tools turn a failure into `invalid_params` with that text as the hint.

## 2. Write-target policy (`core/paths.gd`)

Add a `check_writable` rule for all present and future tools that create, modify or delete project files: the target must be under `res://`, and not inside `.godot/`, a folder containing `.gdignore`, or `addons/godot_mcp_max/`. Violations return `invalid_params` with the reason. No tool in this group writes arbitrary files; the rule is added and unit-tested now so the next groups use it.

## 3. Tools

### `set_project_setting`

Input: `name` (required), `value` (any JSON), `reset` (default false; restores the engine default and removes the entry from `project.godot`). Exactly one of `value` and `reset: true` must be given.

Behaviour:
- If the setting exists, the value is parsed with its current type and property hint (so `"Vector2i(1920, 1080)"`, `[1920, 1080]` and enum names all work). If it does not exist, it is created as a custom setting with untyped parsing; `reset` on a missing setting is `not_found`.
- Refused with `invalid_params` and a hint naming the right tool or reason: `autoload/*` (use `add_autoload` / `remove_autoload`), `editor_plugins/*`, and any name that is not a valid `section/key` path.
- The change is saved to `project.godot` and the editor must see it: the Project Settings dialog and `get_project_settings` show the new value without an editor restart. Find out which editor API gives that (plain `ProjectSettings.set_setting` plus `save()`, or something more) and verify it.
- Report whether the setting needs an editor restart to take effect, if Godot exposes that information for the setting. If it does not, leave the field out and say so in the report.

Result: `{"name", "old_value", "old_type", "value", "type", "default"?, "changed", "saved": true, "restart_required"?}`. `old_value` lets a caller revert. Setting a value equal to the current one succeeds with `"unchanged": true` and does not rewrite the file.

### `add_autoload`

Input: `name` (required), `path` (required, a `.gd`, `.cs` or `.tscn`/`.scn` file that exists), `singleton` (default true: registers the global variable), `replace` (default false).

Rules: `name` must be a valid identifier, must not be the name of an engine class, a global script class in the project, or a built-in type or constant. An existing autoload of that name is `already_exists` (add this error code) unless `replace` is true. A script that does not extend `Node` is rejected, because Godot cannot autoload it.

Behaviour: the autoload is registered so that the editor is consistent without a restart: the Autoload tab lists it, `get_project_info` returns it, and a script that refers to the singleton by name passes validation. Find the editor API that achieves all three and verify each. The new autoload goes last in the order. Saved to `project.godot`.

Result: `{"name", "path", "singleton", "order", "replaced"}`.

### `remove_autoload`

Input: `name`. Missing: `not_found` with the existing autoload names in `data`. Removing the same things as above in reverse: gone from the Autoload tab, from `get_project_info`, and from script validation. Saved.

Result: `{"name", "path", "singleton", "removed": true}`.

Neither autoload tool deletes or creates files.

## 4. Search follow-ups

1. `search_files` with `match: "glob"`: a pattern without `/` is matched against the file name at any depth, so `*.tscn` finds every scene. A pattern containing `/` keeps the current behaviour against the relative path. Update tests, the tool description and the wiki.
2. `search_files` and `search_in_files` skip `addons/godot_mcp_max/` unless `path` points inside it. A user searching their project should not get this plugin's own source. `get_filesystem_tree` is unchanged.

## 5. Tests

Parser, integration through a test-only method `internal.parse_value {value, type, hint?, hint_string?}` that returns the encoded result and its type name:
- Every row of the table: each accepted form, and each rejected form with an assertion on the error text.
- The round-trip property test.
- Hostile input: strings such as `"Object()"`, `"Resource.new()"`, `"load(\"res://x\")"`, `"Vector2(1, OS.get_name())"`, very long strings, deeply nested arrays, 10 000-element arrays. None may construct an object, run code, hang or crash the editor.

`set_project_setting`: settings of type bool, int, float, String, Vector2i, Color, an enum setting by name and by number, a PackedStringArray, a new custom setting, `reset`, unchanged value, each refusal. After every change: `get_project_settings` shows it, the text of `project.godot` on disk contains it (or no longer contains it after reset), and a fresh editor started on the same project reads the same value.

Autoloads: add script and scene autoloads, singleton and not, replace, each rejection (bad identifier, class-name clash, missing file, non-Node script, duplicate), order of several, remove, remove missing. After each: `get_project_info`, `project.godot` on disk, a fresh editor, and the script-validation check described above.

End to end: `tools/list` shows eleven stable tools; each new tool called once; schema violations stopped in the server.

All earlier tests keep passing. Log check after each file still applies.

## 6. Documentation

`docs/wiki/Project.md`: sections for the three tools with real examples. `docs/wiki/Values.md`: add the input side with the accepted-forms table and error examples. Update the search sections for the two follow-ups. `Home.md`, `README.md`, `docs/TOOLS.md` as before.

## 7. Rules

Same as the earlier specs: English, statically typed GDScript with no analyzer warnings, own code, no commits or pushes, no mention of AI tools, stop Godot processes by pid only, headless editor only. Report deviations and anything skipped or unverified.
