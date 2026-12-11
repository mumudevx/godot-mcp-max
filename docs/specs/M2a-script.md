# M2a spec: script tools and editor logs

Fourteen tools. Eleven go in a new `script` toolset, three log tools in a new `editor` toolset. Conventions as in the existing code and earlier specs: path rules from `core/paths.gd` (`check_writable` for every write), value parser for values, one undo step for scene edits, suggestions on `not_found`, standard error codes.

Only GDScript (`.gd`) is supported here. A `.cs` path is `invalid_params` with a hint that C# support is not available yet; a shader or scene path is `invalid_params` with a hint that names the right tool.

## 1. Things to find out first

Write down the answers in the report; they decide the design below.

1. **Diagnostics.** The best way, in a running editor, to get the parse errors and the analyzer warnings of GDScript source with line and column, for a file on disk and for text that is not written yet, without disturbing live instances of the script (`@tool` scripts, autoloads, the plugin itself) and without leaving entries in the user's Output panel if that can be avoided. Candidates: a throwaway `GDScript` object with `source_code` and `reload()` plus the Logger capture; the editor's language server. Warnings must follow the project's `debug/gdscript/warnings/*` settings.
2. **Script editor in a headless editor.** Which `ScriptEditor` calls work headless on 4.7.2: listing open scripts, opening, closing, reloading from disk, detecting unsaved buffer edits. Which of them need 4.7 and which exist in 4.5 and 4.6 (read the class reference history; only 4.7.2 can be run here).
3. **Class reference text.** `ClassDB` gives signatures but no descriptions. Find a way to get the descriptions for the editor's exact version offline (for example the engine's own doc generation into a cache folder under `.godot/mcp_max/`, done once and reused). If no sound way exists, ship signatures only and say so in the result (`"descriptions": false`).
4. **New scripts.** What has to happen after a `.gd` file is written for its `.uid` file, its `class_name` registration and `ResourceLoader` to be current (filesystem update of that one file, not a full rescan if avoidable), and how long it takes.
5. **Game output.** Whether the output and errors of the running game can be read in the editor without code in the game (the debugger's Errors data is already used by `play_scene`). What cannot be read this way is left for the runtime milestone; say exactly what is covered.

## 2. Script tools (`script` toolset)

### `list_scripts`
Input: `path` (folder, default `res://`), `include_addons` (default false), `limit` (default 200, max 2000).
Result: `{"scripts": [{"path", "uid"?, "class_name"?, "extends", "tool": bool, "lines"}], "total", "truncated"}`. Read without instantiating anything. `addons/godot_mcp_max/` is never listed.

### `read_script`
Input: `path`, `start_line` (default 1), `max_lines` (default 500, max 5000).
Result: `{"path", "content", "start_line", "end_line", "total_lines", "truncated", "revision", "open_in_editor", "unsaved_in_editor"}`. `revision` is a hash of the whole file on disk. When the editor buffer has unsaved edits the tool still returns the file on disk and says so.

### `create_script`
Input: `path`, and either `content` or a template made from `extends` (default `Node`) and optional `class_name`; `overwrite` (default false).
Existing file without `overwrite` is `already_exists`. Parent folders are created. The file is written whatever the diagnostics say (a script under construction may not compile yet), and the result reports them.
Result: `{"path", "uid", "created": true, "overwritten", "valid", "errors": [...], "warnings": [...], "class_name"?, "revision"}`. When the call returns, the script is loadable and its `class_name` is usable by `add_node`.

### `edit_script`
Input: `path`, exactly one of:
- `replacements`: `[{"old_text", "new_text", "replace_all"?: false}]`, applied in order; `old_text` must match exactly, and exactly once unless `replace_all`. No match or several matches is `invalid_params` naming the entry, with the line numbers of the matches or the closest line.
- `line_edits`: `[{"start_line", "end_line", "text"}]` (inclusive range replaced by `text`; `end_line = start_line - 1` inserts). Ranges must not overlap; they refer to the file before the call.
- `content`: the whole new text.

Also `expected_revision` (optional; mismatch is `invalid_params` with the current revision, nothing written).

Rules: all or nothing. Never reindent or normalise anything outside the replaced text; keep the file's line endings and final newline. Write to a temp file and rename. Read the file back and compare before reporting success. If the script is open in the editor with unsaved buffer edits, refuse (`editor_busy`, hint names `discard_unsaved`) unless `discard_unsaved: true`; otherwise the open buffer shows the new text when the call returns and no "files changed on disk" dialog appears. Two calls on the same file must not interleave.
Result: `{"path", "changes": <count>, "lines_before", "lines_after", "valid", "errors", "warnings", "revision", "editor_buffer": "not_open" | "reloaded" | "discarded"}`.

### `attach_script`
Input: `scene?`, `path` (node), `script` (res:// path, or null to detach).
Refuses a script whose base class does not fit the node (`invalid_params`, names both classes) and a script that does not compile. One undo step; undo restores the previous script and its exported values. Detaching a node with no script is a no-op (`unchanged: true`, no undo step).
Result: `{"path", "script", "previous_script"}` plus the edit fields.

### `validate_script`
Input: `path`. The quick compile check of a file on disk.
Result: `{"path", "valid", "errors": [{"line", "column"?, "message"}]}`. If the engine cannot decide, `"valid": null` with a reason; never a guess.

### `lint_gdscript`
Input: `path` or `code` (text that is not written anywhere; nothing is written), optional `base_path` for `code` so relative preloads resolve.
Result: `{"valid", "errors", "warnings": [{"line", "column"?, "code", "message"}], "indentation": {"style": "tabs" | "spaces" | "mixed", "size"?, "matches_project": bool, "lines": [..first offending lines..]}}`.

### `get_class_reference`
Input: `class` (engine class or project `class_name`), `member` (optional name filter, substring), `sections` (subset of `methods`, `properties`, `signals`, `constants`, `enums`, `theme_items`; default all), `include_inherited` (default false), `limit` (default 100 per section).
Result: `{"class", "inherits": [...], "brief"?, "description"?, "methods": [{"name", "signature", "description"?, "flags"}], ..., "descriptions": bool, "godot_version"}`. Unknown class gets suggestions.

### `get_open_scripts`
Result: `{"scripts": [{"path", "current": bool, "unsaved": bool}]}`.

### `close_script`
Input: `path`, `discard_unsaved` (default false). Unsaved buffer edits are refused without the flag. Not open is `not_found`.
Result: `{"path", "closed": true, "discarded_unsaved"}`.

### `reload_open_scripts`
Input: `paths` (optional; default all open). Buffers with unsaved edits are kept and listed.
Result: `{"reloaded": [...], "kept_unsaved": [...]}`.

Tools whose editor API is missing in the running version return `unsupported_version` with the version needed.

## 3. Log tools (`editor` toolset)

They read the existing log buffer (`core/log_buffer.gd`) plus whatever section 1.5 found for the game.

### `get_output_log`
Input: `since` (cursor from an earlier call, default: start of buffer), `kinds` (subset of `message`, `warning`, `error`; default all), `source` (`editor`, `game`, `all`; default `all`), `contains` (substring filter), `limit` (default 200, max 2000), `tail` (default true: the newest entries when over the limit).
Result: `{"entries": [{"seq", "time", "kind", "source", "text", "file"?, "line"?, "function"?}], "next": <cursor>, "truncated", "dropped": <entries lost because the ring buffer wrapped since the cursor>}`.

### `get_editor_errors`
Input: `since`, `include_warnings` (default true), `limit` (default 100).
Errors and warnings only, with script file, line and stack where the engine gave them; identical consecutive entries are folded with a `count`.
Result: `{"errors": [...], "next", "truncated"}`.

### `clear_output`
Clears the buffer (later `since: 0` reads start after this point) and the editor's Output panel when a public or isolated way exists; reports which.
Result: `{"cleared_entries", "panel_cleared": bool}`.

## 4. Tests

- Integration tests per tool for the happy path, every refusal, and edge cases: CRLF files, files without a final newline, tabs and spaces, non-ASCII text, a 5000-line file, `class_name` scripts, `@tool` scripts with a live instance in the open scene, a script that is an autoload, inner classes, a script with a preload of a missing file.
- `edit_script`: the file bytes outside the replaced text are identical before and after; a failed call leaves the file byte-identical; two concurrent calls on one file end in one consistent result.
- Open-buffer behaviour: open a script in the script editor, edit on disk through the tool, check the buffer; mark the buffer unsaved (test-only internal method) and check the refusal and `discard_unsaved`.
- Diagnostics: a table of at least 15 broken or warning-producing snippets with the expected line and message fragment; checking them must add no error to the editor's own log buffer if section 1.1 found a way, otherwise the test states what is added.
- `attach_script` uses the edit-cycle helper (undo, redo, save, fresh editor).
- e2e: every new tool once through the MCP client, and the milestone scenario: create a script with a deliberate error, read the error back with file and line (`validate_script`, `lint_gdscript`, `get_editor_errors` after attaching and loading), fix it with `edit_script`, see it valid and no new errors after a `clear_output`.
- All suites stay green in three consecutive runs; no Godot process left; the isolated home is kept.

## 5. Docs

`docs/wiki/Script.md` and `docs/wiki/Editor.md` (log tools), in the style of the existing pages, with examples captured from real calls. Update `docs/wiki/Home.md`, `docs/TOOLS.md` and the README tool list. A tool is set to `stable` only when its tests pass; anything that could not be made solid stays `wip` and is reported.

## 6. Ground rules

Same as the earlier specs: English, statically typed GDScript with no analyzer warnings, own code, no commits or pushes, no mention of AI tools, stop Godot processes by pid only, headless editor only, games in tests run with `--headless`, every Godot process through the isolated-home helpers. Prefer public editor APIs; isolate internals in `core/editor_ui.gd` and list them. No `str_to_var`, `Expression` or evaluation of caller text anywhere except the script files the caller explicitly writes. Report deviations and anything skipped or unverified.
