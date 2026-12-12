# Script

Tools for GDScript files: list, read, create and edit scripts, attach them to nodes, check them for errors and warnings, look up the class reference, and work with the tabs of the script editor. All are in the `script` toolset. They need Godot 4.5 or newer, except `close_script` and `reload_open_scripts`, which need 4.7.

| Tool | Purpose |
|---|---|
| [`list_scripts`](#list_scripts) | The `.gd` files of a folder with `class_name`, base class and line count. |
| [`read_script`](#read_script) | Lines of a script as they are on disk, with a revision hash. |
| [`create_script`](#create_script) | Write a new script, from given text or a minimal template. |
| [`edit_script`](#edit_script) | Change a script by exact text replacements, line ranges or whole content. |
| [`attach_script`](#attach_script) | Set or remove the script of a node; one undo step. |
| [`validate_script`](#validate_script) | Does a script on disk compile? |
| [`lint_gdscript`](#lint_gdscript) | Errors, warnings and indentation of a file or of text that is not written anywhere. |
| [`get_class_reference`](#get_class_reference) | Methods, properties, signals, constants, enums and theme items of a class, with descriptions. |
| [`get_open_scripts`](#get_open_scripts) | The script editor's tabs and which have unsaved edits. |
| [`close_script`](#close_script) | Close a script tab. |
| [`reload_open_scripts`](#reload_open_scripts) | Make open tabs show their files as they are on disk. |

Only GDScript is supported. A `.cs` path is refused with `invalid_params` (C# is not supported yet); a scene, resource or shader path is refused with a hint that names the right tool. Paths follow the [path rules](Project.md#paths): `res://` paths or paths relative to `res://`; writes are refused inside `.godot/`, inside the godot-mcp-max plugin folder and below a folder with `.gdignore`.

All examples are real results from a headless Godot 4.7.2 editor, on the script test fixture (`test/fixtures/scripts`, copied to `res://script_fixture/`). Its `helper.gd`:

```gdscript
class_name ScriptFixtureHelper
extends Node
## Fixture script class with every kind of member, for list_scripts and
## get_class_reference.

signal fired(power: int, target: Node)

enum Mode { IDLE, RUNNING = 4 }

const LIMIT: int = 10

@export var power: int = 3
var mode: Mode = Mode.IDLE


class Inner:
	var depth: int = 1


func fire(target: Node, times: int = 2) -> bool:
	fired.emit(power * times, target)
	return true


static func make() -> ScriptFixtureHelper:
	return ScriptFixtureHelper.new()
```

## Diagnostics

`create_script`, `edit_script`, `validate_script`, `lint_gdscript` and `attach_script` check GDScript with the editor's own GDScript language server, the one external editors use. The plugin connects to it inside the editor (port from `--lsp-port`, else the editor setting `network/language_server/remote_port`, default 6005) and sends the text as a document that is opened and closed again. That gives:

- parse and analyzer errors with line and column (1-based; a tab counts as one column);
- warnings with their code (`unused_variable`, `integer_division`, ...), following the project's `debug/gdscript/warnings/*` settings: a warning set to *Error* is reported as an error ending in "(Warning treated as error.)", one set to *Ignore* is not reported;
- nothing is compiled or reloaded, so live instances of the script (`@tool` scripts, autoloads, the plugin itself) are not touched, and nothing is written to the Output panel except the server's own "[LSP] Connection Taken" line, once per editor session.

Results carry `"diagnostics": "language_server"`. When the language server cannot be used, the script is compiled instead (a throwaway `GDScript` object with a stand-in path in the same folder, so relative preloads resolve; the file's own `class_name` is left out of the check, and names of that class resolve to the file on disk): `"diagnostics": "compile"`, errors without columns, no warnings and `"warnings_checked": false`, with `fallback_reason`. That happens when the server's port is held by another Godot editor (the plugin checks that the server answering belongs to its own editor, and does not use another editor's server), or when the server does not answer. The compile errors are kept out of the log the [log tools](Editor.md) read, but the engine still prints them to the Output panel. The plugin tries the language server again after 15 seconds.

`valid` is `true` without errors, `false` with errors, and `null` with a reason when the engine could not decide; it is never a guess.

## Open scripts and unsaved edits

When a script is open in the script editor, the tools that write it (`create_script` with `overwrite`, `edit_script`) make the tab show the new text before they return (`"editor_buffer": "reloaded"`), with the caret and scroll position kept and the current tab unchanged. No "files changed on disk" dialog appears. A tab with unsaved edits is refused with `editor_busy` unless the call passes `discard_unsaved: true` (`"editor_buffer": "discarded"`). `editor_buffer` is `"not_open"` when no tab shows the script, and `"unchanged"` when an edit changed nothing.

A script the editor has loaded (because a `@tool` node, an autoload or another script uses it) is recompiled after the write when the new text compiles, keeping the values of live instances. When the new text does not compile, the file is written and the open tab shows it, but the loaded script is not recompiled: live instances keep running the last version that compiled, and the Output panel gets no errors. The next edit that compiles is applied.

Detecting unsaved edits, closing and reloading tabs use `ScriptEditor.get_unsaved_files()` and `close_file()`, new in Godot 4.7. On 4.5 and 4.6 `get_open_scripts` reports `"unsaved": null`, `close_script` and `reload_open_scripts` return `unsupported_version`, and writing a script that is open in the script editor is refused with `unsupported_version` (writing scripts that are not open works).

## `list_scripts`

Lists the `.gd` files below a folder, sorted by path. Nothing is loaded or instanced: `class_name`, `extends` and `@tool` are read from the top of each file. `res://addons/` is skipped unless `include_addons` is true or `path` is inside it; the godot-mcp-max plugin folder is never listed.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `path` | string | `res://` | Folder to search, recursively. |
| `include_addons` | boolean | `false` | Also list scripts in `res://addons/`. |
| `limit` | integer 1 to 2000 | 200 | Maximum scripts to return. |

### Result

`{"scripts": [{"path", "uid"?, "class_name"?, "extends", "tool", "lines"}], "total", "truncated"}`. `extends` is a class name or, for `extends "res://base.gd"`, the path; a script without `extends` reports `RefCounted`.

### Example

`{"path": "res://script_fixture", "limit": 3}`:

```json
{
  "scripts": [
    {"path": "res://script_fixture/big.gd", "extends": "Node", "tool": false, "lines": 5000, "uid": "uid://b6h04rfbxgiyk"},
    {"path": "res://script_fixture/crlf.gd", "extends": "Node", "tool": false, "lines": 4, "uid": "uid://ddoufwew8yl2r"},
    {"path": "res://script_fixture/dep.gd", "extends": "RefCounted", "tool": false, "lines": 4, "uid": "uid://cld1g8hwqku2l"}
  ],
  "total": 12,
  "truncated": true
}
```

### Errors

| Code | When |
|---|---|
| `invalid_params` | `path` is a file or outside the project; `limit` out of range. |
| `not_found` | No such folder. |

## `read_script`

Returns lines of a script as they are on disk, with their original line endings (`\r\n` stays `\r\n`). `revision` is a hash of the whole file; pass it to `edit_script` as `expected_revision` to be sure the file did not change in between. When the script editor has the file open with unsaved edits, the result is still the file on disk, and `unsaved_in_editor` says so.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `path` | string, required | | Script to read. |
| `start_line` | integer ≥ 1 | 1 | First line to return. |
| `max_lines` | integer 1 to 5000 | 500 | Maximum lines to return. |

### Result

`{"path", "content", "start_line", "end_line", "total_lines", "truncated", "revision", "open_in_editor", "unsaved_in_editor"}`. `truncated` is true when lines after `end_line` were left out. `unsaved_in_editor` is `null` for an open file before Godot 4.7 (the editor does not tell); a file that is not open is `false`. A file that is not valid UTF-8 is refused.

### Example

`{"path": "res://script_fixture/helper.gd", "max_lines": 6}`:

```json
{
  "path": "res://script_fixture/helper.gd",
  "content": "class_name ScriptFixtureHelper\nextends Node\n## Fixture script class with every kind of member, for list_scripts and\n## get_class_reference.\n\nsignal fired(power: int, target: Node)\n",
  "start_line": 1,
  "end_line": 6,
  "total_lines": 26,
  "truncated": true,
  "revision": "7d51a2a0274fafee",
  "open_in_editor": false,
  "unsaved_in_editor": false
}
```

A scene path:

```json
{
  "code": "invalid_params",
  "message": "res://script_fixture/helper.tscn is a scene, not a script.",
  "hint": "Use get_scene_file_content to read a scene and the scene and node tools to change it; path must name a .gd file."
}
```

### Errors

| Code | When |
|---|---|
| `invalid_params` | Not a `.gd` path (C#, scene, shader, no extension); `start_line` past the end; `max_lines` out of range; not UTF-8. |
| `not_found` | No such file (with similar paths in `data.suggestions`). |

## `create_script`

Writes a new script and creates missing parent folders. Give `content`, or leave it out for a minimal script made from `extends` and `class_name`:

```gdscript
class_name Player
extends CharacterBody2D
```

The file is written whatever the diagnostics say, since a script under construction may not compile yet; the result reports them. When the call returns, the editor knows the file: it has a `.uid` file and UID, `ResourceLoader` loads it, and its `class_name` is registered (`class_registered`), so `add_node` can create it right away. This uses `EditorFileSystem.update_file()` on the one file, which takes a few milliseconds; a new folder needs a scan of the file system first (about two seconds on the first call).

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `path` | string, required | | Script to create. |
| `content` | string | | The whole script. Not together with `extends` or `class_name`. |
| `extends` | string | `Node` | Base class of the template: an engine class or a `class_name`. |
| `class_name` | string | | `class_name` of the template. Must be a valid identifier that is not an engine class, a keyword, a global constant or another script's `class_name`. |
| `overwrite` | boolean | `false` | Replace an existing file (keeping its UID). |
| `discard_unsaved` | boolean | `false` | When overwriting a script that is open with unsaved edits, drop them. |

### Result

`{"path", "uid", "created", "overwritten", "class_name"?, "class_registered"?, "valid", "errors", "warnings", "diagnostics", "revision", "editor_buffer"}`.

### Examples

`{"path": "res://player/player.gd", "extends": "CharacterBody2D", "class_name": "Player"}`:

```json
{
  "path": "res://player/player.gd",
  "uid": "uid://b1nokeqaltgc7",
  "created": true,
  "overwritten": false,
  "revision": "da35b55fe03cf955",
  "editor_buffer": "not_open",
  "class_name": "Player",
  "class_registered": true,
  "valid": true,
  "errors": [],
  "warnings": [],
  "diagnostics": "language_server"
}
```

Content with an error and a warning is written and reported:

```json
{
  "path": "res://player/broken.gd",
  "uid": "uid://c5jyd32yuau5g",
  "created": true,
  "overwritten": false,
  "revision": "87cba346dd737ee8",
  "editor_buffer": "not_open",
  "valid": false,
  "errors": [{"line": 6, "column": 2, "message": "A void function cannot return a value."}],
  "warnings": [
    {"line": 5, "column": 2, "code": "unused_variable", "message": "The local variable \"unused\" is declared but never used in the block. If this is intended, prefix it with an underscore: \"_unused\"."}
  ],
  "diagnostics": "language_server"
}
```

### Errors

| Code | When |
|---|---|
| `already_exists` | The file exists and `overwrite` is not set; the `class_name` is used by another script (named in the message). |
| `invalid_params` | Not a `.gd` path; a protected path; `content` together with a template; an unknown `extends` (with suggestions); an invalid or reserved `class_name`. |
| `editor_busy` | Overwriting a script whose tab has unsaved edits, without `discard_unsaved`. |

## `edit_script`

Changes a script with exactly one of three modes:

- `replacements`: `[{"old_text", "new_text", "replace_all"?}]`, applied in order, each on the result of the ones before. `old_text` must match exactly (indentation included) and exactly once, unless `replace_all`. No match, or several, is `invalid_params` naming the entry, with the closest line or the lines of the matches.
- `line_edits`: `[{"start_line", "end_line", "text"}]`. The inclusive range is replaced by `text` (one or more lines; a trailing newline is optional; `""` deletes the range). `end_line = start_line - 1` inserts before `start_line`, and `start_line = total + 1` appends. Line numbers refer to the file before the call, and ranges must not overlap or insert at the same place.
- `content`: the whole new text.

Rules:

- All or nothing: when anything is refused, the file is not touched.
- Nothing outside the replaced text changes. The file keeps its line endings (new lines get the file's `\r\n` or `\n`), its final newline or lack of one, and a UTF-8 byte order mark if it had one. Indentation is never changed.
- The file is written to a hidden temporary file next to it, renamed over the original, and read back and compared before the call reports success.
- Calls on the same file run one after the other. With `expected_revision`, a file that changed since that revision is refused with the current revision in `data`, so of several edits based on the same read exactly one is applied.
- An edit that leaves the bytes as they were writes nothing and reports `unchanged: true`.

See [open scripts and unsaved edits](#open-scripts-and-unsaved-edits) for the editor's tabs and loaded scripts.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `path` | string, required | | Script to edit. |
| `replacements` | array (1 to 500) | | Exact text replacements. |
| `line_edits` | array (1 to 500) | | Line range replacements. |
| `content` | string | | The whole new text. |
| `expected_revision` | string | | `revision` from `read_script` (or an earlier edit). |
| `discard_unsaved` | boolean | `false` | Drop unsaved edits of the script's tab. |

### Result

`{"path", "changes", "lines_before", "lines_after", "valid", "errors", "warnings", "diagnostics", "revision", "editor_buffer", "unchanged"?}`. `changes` counts replaced matches, line edits, or 1 for `content`.

### Examples

`{"path": "res://player/player.gd", "expected_revision": "da35b55fe03cf955", "replacements": [{"old_text": "extends CharacterBody2D\n", "new_text": "extends CharacterBody2D\n\n@export var speed: float = 200.0\n"}]}`:

```json
{
  "path": "res://player/player.gd",
  "changes": 1,
  "lines_before": 2,
  "lines_after": 4,
  "revision": "df7e703132354ab0",
  "editor_buffer": "not_open",
  "valid": true,
  "errors": [],
  "warnings": [],
  "diagnostics": "language_server"
}
```

Appending a function after line 4, `{"line_edits": [{"start_line": 5, "end_line": 4, "text": "\n\nfunc _physics_process(_delta: float) -> void:\n\tvelocity = Vector2.RIGHT * speed\n\tmove_and_slide()"}]}`:

```json
{
  "path": "res://player/player.gd",
  "changes": 1,
  "lines_before": 4,
  "lines_after": 9,
  "revision": "3235227836460431",
  "editor_buffer": "not_open",
  "valid": true,
  "errors": [],
  "warnings": [],
  "diagnostics": "language_server"
}
```

`old_text` with a typo:

```json
{
  "code": "invalid_params",
  "message": "replacements[0]: old_text was not found in the script.",
  "hint": "The closest line is 4: @export var speed: float = 200.0. Copy old_text exactly from read_script, including indentation and whitespace.",
  "data": {"entry": 0, "matches": 0, "closest_line": 4, "closest_text": "@export var speed: float = 200.0"}
}
```

`old_text` that matches twice:

```json
{
  "code": "invalid_params",
  "message": "replacements[0]: old_text matches 2 times (lines 3, 4).",
  "hint": "Add surrounding lines to old_text so it matches once, or set replace_all to replace every match.",
  "data": {"entry": 0, "matches": 2, "lines": [3, 4]}
}
```

A stale `expected_revision`:

```json
{
  "code": "invalid_params",
  "message": "res://player/player.gd changed since revision da35b55fe03cf955; its current revision is df7e703132354ab0.",
  "hint": "Read the script again (read_script) and redo the edit on the current text.",
  "data": {"current_revision": "df7e703132354ab0", "expected_revision": "da35b55fe03cf955"}
}
```

A script whose tab has unsaved edits:

```json
{
  "code": "editor_busy",
  "message": "res://script_fixture/helper.gd is open in the script editor with unsaved edits.",
  "hint": "Save or close it in the editor, or pass discard_unsaved: true to drop the unsaved edits.",
  "data": {"path": "res://script_fixture/helper.gd"}
}
```

### Errors

| Code | When |
|---|---|
| `invalid_params` | Not exactly one mode; a malformed entry; no match or several matches; overlapping or out-of-range line edits; a stale `expected_revision`; not a `.gd` path; a protected path. |
| `not_found` | No such file. |
| `editor_busy` | The script's tab has unsaved edits and `discard_unsaved` is not set. |
| `unsupported_version` | The script is open in the script editor on Godot before 4.7. |

## `attach_script`

Sets the script of a node in the edited scene, or removes it with `"script": null`. The script's base class must fit the node, and the script must compile. One undo step: undo puts the previous script back with the values its variables had. Attaching the script a node already has, or detaching from a node without one, changes nothing (`unchanged: true`, no undo step).

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `scene` | string | the current scene | Scene to change; see [scene targeting](Scene.md#scene-targeting). |
| `path` | string, required | | The node ([node paths](Scene.md#node-paths)). |
| `script` | string or null, required | | Script to attach, or `null` to detach. |

### Result

`{"path", "script", "previous_script", "unchanged"?}` plus the [change fields](Scene.md#results-of-changes).

### Examples

`{"path": "Body", "script": "res://script_fixture/mover.gd"}` (`mover.gd` extends Node2D):

```json
{
  "path": "Body",
  "script": "res://script_fixture/mover.gd",
  "previous_script": null,
  "scene": "res://script_fixture/holder.tscn",
  "unsaved": true,
  "undo_action": "Attach Script mover.gd to Body"
}
```

`{"path": "Moving", "script": null}`:

```json
{
  "path": "Moving",
  "script": null,
  "previous_script": "res://script_fixture/mover.gd",
  "scene": "res://script_fixture/holder.tscn",
  "unsaved": true,
  "undo_action": "Detach Script from Moving"
}
```

A base class that does not fit:

```json
{
  "code": "invalid_params",
  "message": "The script res://script_fixture/mover.gd extends Node2D, so it cannot be attached to Label (a Label).",
  "hint": "Use a node type that inherits Node2D, or a script that extends Label or one of its base classes.",
  "data": {"script": "res://script_fixture/mover.gd", "script_base": "Node2D", "type": "Label"}
}
```

A script that does not compile:

```json
{
  "code": "invalid_params",
  "message": "res://player/broken.gd does not compile, so it cannot be attached.",
  "hint": "Fix the errors (edit_script) and attach it again.",
  "data": {
    "script": "res://player/broken.gd",
    "errors": [{"line": 6, "column": 2, "message": "A void function cannot return a value."}]
  }
}
```

### Errors

| Code | When |
|---|---|
| `invalid_params` | `script` missing or not a `.gd` path; a base class that does not fit; a script that does not compile. |
| `not_found` | No such node or script file. |

## `validate_script`

The quick check of a script on disk: does it compile? Nothing is loaded, reloaded or run. Use `lint_gdscript` for warnings and indentation.

### Parameters

`path` (required).

### Result

`{"path", "valid", "errors": [{"line", "column"?, "message"}], "diagnostics", "fallback_reason"?}`.

### Example

```json
{
  "path": "res://player/broken.gd",
  "valid": false,
  "errors": [{"line": 6, "column": 2, "message": "A void function cannot return a value."}],
  "diagnostics": "language_server"
}
```

### Errors

`invalid_params` for a path that is not a `.gd` file, `not_found` for a missing file.

## `lint_gdscript`

Errors, warnings and indentation of a script file (`path`) or of GDScript text (`code`) that is not written anywhere. For `code`, `base_path` tells where the text would live, so relative preloads and `class_name` checks resolve: a `.gd` path is used as is (a `class_name` the script at that path declares is then its own), a folder gets a file name in it. Without `base_path` the text is checked as `res://__mcp_max_lint__.gd`. Nothing is written.

`indentation` compares the indentation with the editor's indent setting (`text_editor/behavior/indent/type` and `size`): `style` is `tabs`, `spaces`, `mixed` or `none` (no indented line); `size` is the indent width for spaces; `lines` lists the first lines (up to 10) that do not match the setting.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `path` | string | | Script file to lint. |
| `code` | string (≤ 1 MiB) | | Text to lint instead. Exactly one of `path` and `code`. |
| `base_path` | string | `res://` | Only with `code`: where the text would live (a `.gd` path or a folder). |

### Result

`{"path"?, "valid", "errors", "warnings": [{"line", "column"?, "code", "message"}], "diagnostics", "indentation": {"style", "size"?, "expected", "matches_project", "lines"}}`.

### Examples

`{"path": "res://player/broken.gd"}`:

```json
{
  "path": "res://player/broken.gd",
  "valid": false,
  "errors": [{"line": 6, "column": 2, "message": "A void function cannot return a value."}],
  "warnings": [
    {"line": 5, "column": 2, "code": "unused_variable", "message": "The local variable \"unused\" is declared but never used in the block. If this is intended, prefix it with an underscore: \"_unused\"."}
  ],
  "diagnostics": "language_server",
  "indentation": {"style": "tabs", "expected": {"style": "tabs"}, "lines": [], "matches_project": true}
}
```

Text indented with spaces that preloads a neighbour, `{"code": "extends Node\nconst Dep := preload(\"dep.gd\")\n\n\nfunc f() -> int:\n    return Dep.VALUE\n", "base_path": "res://script_fixture"}`:

```json
{
  "valid": true,
  "errors": [],
  "warnings": [],
  "diagnostics": "language_server",
  "indentation": {"style": "spaces", "expected": {"style": "tabs"}, "lines": [6], "size": 4, "matches_project": false}
}
```

### Errors

`invalid_params` for neither or both of `path` and `code`, `base_path` with `path`, or a bad path; `not_found` for a missing file.

## `get_class_reference`

The API of an engine class (`Node2D`), a built-in type (`Vector2`, `Color`, `Array`, ...) or a `class_name` of the project:

- `methods`: `{"name", "signature", "return", "flags", "description"?}`; flags are `const`, `virtual`, `static` and `vararg`.
- `properties`: type, default value, setter and getter, description; for project classes `exported`.
- `signals`, `constants`, `enums` (`{"name", "values", "bitfield"}`), and for Control and Window classes `theme_items` (`{"name", "data_type"}`: `color`, `constant`, `font`, `font_size`, `icon`, `style`).

Descriptions are those of the editor's exact Godot version. The plugin has the editor binary write its class reference (`godot --dump-extension-api-with-docs`, in an empty temporary folder) into `res://.godot/mcp_max/class_docs/<version>/` the first time it is needed, which takes about a second, and reuses it afterwards. On Godot 4.5 on macOS, where that dump often crashes, the plugin dumps without descriptions and reads them from the editor's help cache instead (same text). A failed dump is tried once more. When that is not possible the result has `"descriptions": false` and `descriptions_unavailable` with the reason (for a dump that ended without the file, its exit code and the end of its output); signatures still come from the running engine (`ClassDB`). Project classes have no descriptions (`"descriptions": false`), and theme items have none in any case. Descriptions use Godot's BBCode-like markup (`[code]`, `[member x]`, ...).

`member` keeps only members whose name contains the text (any section). `include_inherited` adds the members of the base classes; each of those names its `class`. `limit` applies to each section; `totals` has the full counts.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `class` | string, required | | Class name. |
| `member` | string | | Name filter (substring, case-insensitive). |
| `sections` | array | all | Any of `methods`, `properties`, `signals`, `constants`, `enums`, `theme_items`. |
| `include_inherited` | boolean | `false` | Include members of base classes. |
| `limit` | integer 1 to 1000 | 100 | Maximum items per section. |

### Result

`{"class", "kind": "engine" | "builtin" | "script", "path"? (script), "inherits", "brief"?, "description"?, <sections>, "totals", "truncated", "descriptions", "godot_version"}`.

### Examples

`{"class": "Node2D", "member": "look_at", "sections": ["methods"]}` (description of the class shortened here):

```json
{
  "class": "Node2D",
  "kind": "engine",
  "inherits": ["CanvasItem", "Node", "Object"],
  "brief": "A 2D game object, inherited by all 2D-related nodes. Has a position, rotation, scale, and skew.",
  "description": "A 2D game object, with a transform (position, rotation, and scale). ...",
  "descriptions": true,
  "methods": [
    {
      "name": "look_at",
      "signature": "look_at(point: Vector2) -> void",
      "return": "void",
      "flags": [],
      "description": "Rotates the node so that its local +X axis points towards the [param point], which is expected to use global coordinates. This method is a combination of both [method rotate] and [method get_angle_to].\n[param point] should not be the same as the node's position, otherwise the node always looks to the right."
    }
  ],
  "totals": {"methods": 1},
  "truncated": false,
  "godot_version": "4.7.2-stable"
}
```

`{"class": "ScriptFixtureHelper"}`:

```json
{
  "class": "ScriptFixtureHelper",
  "kind": "script",
  "path": "res://script_fixture/helper.gd",
  "inherits": ["Node", "Object"],
  "descriptions": false,
  "methods": [
    {"name": "fire", "signature": "fire(target: Node, times: int = 2) -> bool", "return": "bool", "flags": []},
    {"name": "make", "signature": "make() -> ScriptFixtureHelper", "return": "ScriptFixtureHelper", "flags": ["static"]}
  ],
  "properties": [
    {"name": "power", "type": "int", "exported": true, "default": "3"},
    {"name": "mode", "type": "ScriptFixtureHelper.Mode", "exported": false}
  ],
  "signals": [{"name": "fired", "signature": "fired(power: int, target: Node)"}],
  "constants": [{"name": "LIMIT", "value": "10"}, {"name": "Inner", "value": "class Inner"}],
  "enums": [{"name": "Mode", "values": {"IDLE": 0, "RUNNING": 4}, "bitfield": false}],
  "theme_items": [],
  "totals": {"methods": 2, "properties": 2, "signals": 1, "constants": 2, "enums": 1, "theme_items": 0},
  "truncated": false,
  "godot_version": "4.7.2-stable"
}
```

An unknown class:

```json
{
  "code": "not_found",
  "message": "There is no class named CharacterBody2d.",
  "hint": "Did you mean CharacterBody2D, CharacterBody3D, XRBodyTracker, RigidBody2D, StaticBody2D?",
  "data": {"class": "CharacterBody2d", "suggestions": ["CharacterBody2D", "CharacterBody3D", "XRBodyTracker", "RigidBody2D", "StaticBody2D"]}
}
```

### Errors

`not_found` for an unknown class (with suggestions), `invalid_params` for an unknown or empty `sections` list or a `limit` out of range.

## `get_open_scripts`

The scripts open in the script editor, in tab order.

### Result

`{"scripts": [{"path", "current", "unsaved"}]}`. `current` is the tab shown; `unsaved` is `null` before Godot 4.7. A built-in script of a scene appears with its resource path (`<scene>::<id>`); `close_script` accepts that path.

### Example

```json
{
  "scripts": [
    {"path": "res://script_fixture/dep.gd", "current": true, "unsaved": false},
    {"path": "res://script_fixture/helper.gd", "current": false, "unsaved": true}
  ]
}
```

## `close_script`

Closes a script's tab. A tab with unsaved edits is refused unless `discard_unsaved` is true. Needs Godot 4.7.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `path` | string, required | | Script whose tab to close. |
| `discard_unsaved` | boolean | `false` | Close even with unsaved edits, dropping them. |

### Result

`{"path", "closed": true, "discarded_unsaved"}`.

### Examples

`{"path": "res://script_fixture/helper.gd", "discard_unsaved": true}`:

```json
{"path": "res://script_fixture/helper.gd", "closed": true, "discarded_unsaved": true}
```

A script that is not open:

```json
{
  "code": "not_found",
  "message": "res://script_fixture/helper.gd is not open in the script editor.",
  "hint": "get_open_scripts lists the open scripts.",
  "data": {"path": "res://script_fixture/helper.gd", "open": ["res://script_fixture/dep.gd"]}
}
```

### Errors

`not_found` (not open), `editor_busy` (unsaved edits without `discard_unsaved`), `unsupported_version` (before Godot 4.7).

## `reload_open_scripts`

Makes open tabs show their files as they are on disk, for files changed outside the editor. A tab whose text differs from its file is closed and opened again with its caret and scroll position; the current tab stays current. Tabs with unsaved edits are left alone and listed in `kept_unsaved`. No dialog is shown (the editor's own reload asks with a dialog when a changed file has unsaved edits, so the tool does not use it). Loaded copies of the scripts are refreshed as `edit_script` does. Needs Godot 4.7.

### Parameters

`paths` (array of open scripts; default all open scripts). Each must be open.

### Result

`{"reloaded": [...], "kept_unsaved": [...], "changed": [...]}`: `reloaded` lists the tabs that now match their files, `changed` those whose text changed.

### Example

`dep.gd` changed on disk, `helper.gd` has unsaved edits:

```json
{
  "reloaded": ["res://script_fixture/dep.gd"],
  "kept_unsaved": ["res://script_fixture/helper.gd"],
  "changed": ["res://script_fixture/dep.gd"]
}
```

### Errors

`not_found` for a path in `paths` that is not open, `unsupported_version` before Godot 4.7.
