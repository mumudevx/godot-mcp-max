# Editor

Tools that read and clear the editor's output log: everything the editor prints, warns and errors, plus the output of the game the editor runs. All are in the `editor` toolset and need Godot 4.5 or newer.

| Tool | Purpose |
|---|---|
| [`get_output_log`](#get_output_log) | Read the log, with a cursor for what is new, filtered by kind, source and text. |
| [`get_editor_errors`](#get_editor_errors) | Errors and warnings only, with script location and stack, identical ones folded. |
| [`clear_output`](#clear_output) | Clear the log the tools read and the editor's Output panel. |

All examples are real results from a headless Godot 4.7.2 editor, on the script test fixture (see [Script](Script.md)).

## Where entries come from

The plugin keeps the newest 2000 entries in a ring buffer. Each has a sequence number `seq` that only grows, a `time` (Unix time in milliseconds), a `kind` (`message`, `warning`, `error`) and a `source`:

- `"editor"`: everything the editor process logs, caught with an engine `Logger`: `print()` output, `push_warning()` and `push_error()`, engine errors and script errors of `@tool` scripts, plugins and the editor itself. Errors carry `file`, `line` and `function`. For `push_error()`, `push_warning()` and engine errors raised from a script, the engine's own location is C++ code; the entry then names the script frame that caused it and keeps the C++ location in `engine_location`. ANSI colour codes are removed from the text.
- `"game"`: the output of the game started from the editor (`play_scene`, or the editor's own Run buttons). A desktop game writes its output to the log file named by the project setting `debug/file_logging/log_path` (default `user://logs/godot.log`) when `debug/file_logging/enable_file_logging.pc` is on, which is the default; the editor resolves `user://` to the same folder, so the plugin follows that file while the game runs (every quarter second) and turns its lines into entries: prints, warnings and errors with the script location and the GDScript backtrace. A parse or compile error in a script the game loads is not printed; the game stops in the debugger with it as the reason, so the plugin takes those from the debugger (with the location from the stack the debugger receives). An error that arrives both ways is logged once.

What the game log cannot cover, left for the runtime milestone: games started outside the editor, projects that turn file logging off (results then say `"game_log": "unavailable"`), and games on other devices. The debugger's own Errors tab is what `play_scene` reports right after starting a game.

Checking scripts (`validate_script`, `lint_gdscript`, and the diagnostics of `create_script` and `edit_script`) adds nothing to the log; see [diagnostics](Script.md#diagnostics).

## Cursors

Every result has `next`, the sequence number of the newest entry the editor holds (whether or not it was returned). Pass it as `since` to the next call to get only what is new. `dropped` counts entries after `since` that the ring buffer no longer holds because more than 2000 came in between.

## `get_output_log`

Reads the log, oldest first.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `since` | integer ≥ 0 | 0 | Only entries after this cursor. 0 is the start of the buffer (or the last `clear_output`). |
| `kinds` | array | all | Any of `message`, `warning`, `error`. |
| `source` | string | `all` | `editor`, `game` or `all`. |
| `contains` | string | | Only entries whose text contains this (case-insensitive). |
| `limit` | integer 1 to 2000 | 200 | Maximum entries. |
| `tail` | boolean | `true` | Over the limit, return the newest entries. With `false` the oldest are returned and `next` is the last one returned, so the following call continues there. |

### Result

`{"entries": [{"seq", "time", "kind", "source", "text", "file"?, "line"?, "function"?, "engine_location"?}], "next", "truncated", "dropped", "game_log": "file" | "unavailable"}`.

### Examples

After a `clear_output`, a script printed a message, a warning and the same error twice:

```json
{
  "entries": [
    {"seq": 8, "time": 1796960189080, "kind": "message", "source": "editor", "text": "Spawned 3 enemies"},
    {
      "seq": 9, "time": 1796960189090, "kind": "warning", "source": "editor", "text": "Health below zero",
      "engine_location": "core/variant/variant_utility.cpp:1033",
      "file": "res://addons/godot_mcp_max/commands/internal_script_commands.gd", "line": 148, "function": "print_message"
    },
    {
      "seq": 10, "time": 1796960189095, "kind": "error", "source": "editor", "text": "Missing save file",
      "engine_location": "core/variant/variant_utility.cpp:1023",
      "file": "res://addons/godot_mcp_max/commands/internal_script_commands.gd", "line": 150, "function": "print_message"
    },
    {
      "seq": 11, "time": 1796960189095, "kind": "error", "source": "editor", "text": "Missing save file",
      "engine_location": "core/variant/variant_utility.cpp:1023",
      "file": "res://addons/godot_mcp_max/commands/internal_script_commands.gd", "line": 150, "function": "print_message"
    }
  ],
  "next": 11,
  "truncated": false,
  "dropped": 0,
  "game_log": "file"
}
```

The output of a game (`game_print.gd` prints, warns, calls `push_error()` and reads past the end of an array), `{"since": 11, "source": "game"}`:

```json
{
  "entries": [
    {"seq": 12, "time": 1796960189394, "kind": "message", "source": "game", "text": "fixture game says hello"},
    {"seq": 13, "time": 1796960189394, "kind": "warning", "source": "game", "text": "fixture game warning", "file": "res://script_fixture/game_print.gd", "line": 8, "function": "_ready"},
    {"seq": 14, "time": 1796960189394, "kind": "error", "source": "game", "text": "fixture game error", "file": "res://script_fixture/game_print.gd", "line": 9, "function": "_ready"},
    {"seq": 15, "time": 1796960189394, "kind": "error", "source": "game", "text": "Out of bounds get index '3' (on base: 'Array[int]')", "file": "res://script_fixture/game_print.gd", "line": 16, "function": "_fail"}
  ],
  "next": 15,
  "truncated": false,
  "dropped": 0,
  "game_log": "file"
}
```

### Errors

`invalid_params` for a negative `since`, an unknown or empty `kinds` list, an unknown `source` or a `limit` out of range.

## `get_editor_errors`

Errors, and warnings unless `include_warnings` is false, from the editor and the game, with the script location and the GDScript stack when the engine gave one. Consecutive entries with the same kind, source, text and location are folded into one with `count` and `last_seq`. Over the limit the newest are returned.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `since` | integer ≥ 0 | 0 | Only entries after this cursor. |
| `include_warnings` | boolean | `true` | Include warnings. |
| `limit` | integer 1 to 2000 | 100 | Maximum entries, after folding. |

### Result

`{"errors": [{"seq", "time", "kind", "source", "text", "file"?, "line"?, "function"?, "engine_location"?, "stack"?: [{"file", "line", "function"}], "count", "last_seq"?}], "next", "truncated", "dropped"}`. The stack is innermost first and holds up to 32 frames.

### Example

The game above, `{"since": 11, "include_warnings": false}`:

```json
{
  "errors": [
    {
      "seq": 14, "time": 1796960189394, "kind": "error", "source": "game", "text": "fixture game error",
      "file": "res://script_fixture/game_print.gd", "line": 9, "function": "_ready",
      "stack": [{"function": "_ready", "file": "res://script_fixture/game_print.gd", "line": 9}],
      "count": 1
    },
    {
      "seq": 15, "time": 1796960189394, "kind": "error", "source": "game", "text": "Out of bounds get index '3' (on base: 'Array[int]')",
      "file": "res://script_fixture/game_print.gd", "line": 16, "function": "_fail",
      "stack": [
        {"function": "_fail", "file": "res://script_fixture/game_print.gd", "line": 16},
        {"function": "_ready", "file": "res://script_fixture/game_print.gd", "line": 10}
      ],
      "count": 1
    }
  ],
  "next": 15,
  "truncated": false,
  "dropped": 0
}
```

A script that fails to parse when the game loads it is reported from the debugger, for example `{"kind": "error", "source": "game", "text": "Parser Error: Expected expression after \"+\" operator.", "file": "res://m/s.gd", "line": 7, "stack": [...], "count": 1}`.

### Errors

`invalid_params` for a negative `since`, a `limit` out of range or a non-boolean `include_warnings`.

## `clear_output`

Clears the log the tools read, so that later calls with `since: 0` start after this point, and clears the editor's Output panel. The panel has no API; the plugin presses the panel's own Clear button (found by its shortcut `editor/clear_output`), and reports `"panel_cleared": false` when it cannot. Entries are hidden from the tools, not lost for the editor.

### Result

`{"cleared_entries", "panel_cleared", "next"}`.

### Example

```json
{"cleared_entries": 7, "panel_cleared": true, "next": 7}
```
