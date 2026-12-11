# Project

Tools that describe and change the open project. All are in the `core` toolset:

| Tool | Purpose |
|---|---|
| [`get_project_info`](#get_project_info) | Project overview: name, versions, main scene, display settings, autoloads, plugins. |
| [`get_filesystem_tree`](#get_filesystem_tree) | Folders and files as a tree, with each file's resource type. |
| [`search_files`](#search_files) | Find files by path: substring, glob or fuzzy. |
| [`search_in_files`](#search_in_files) | Find text in files, line by line. |
| [`get_project_settings`](#get_project_settings) | Read project settings with their types and defaults. |
| [`uid_to_project_path`](#uid_to_project_path) | Resolve a `uid://` to its `res://` path. |
| [`project_path_to_uid`](#project_path_to_uid) | Get the `uid://` of a file. |
| [`set_project_setting`](#set_project_setting) | Change or reset one project setting; saved at once, no restart needed. |
| [`add_autoload`](#add_autoload) | Register a script or scene as an autoload. |
| [`remove_autoload`](#remove_autoload) | Remove an autoload. |
| [`get_input_actions`](#get_input_actions) | The input map: actions with deadzones and events, in the project or the running game. |
| [`set_input_action`](#set_input_action) | Create, change or remove an input action; saved at once and sent to running games. |

The first seven and `get_input_actions` are read-only. The write tools save `project.godot` immediately and update the editor's own UI, so the change is visible without restarting the editor. None of them creates or deletes files.

All examples on this page are real output from the test fixture (`test/fixtures/project`) opened in a headless Godot 4.7.2 editor and called through the built MCP server. Values that are not plain JSON (vectors, colors, resources, ...) use the [value encoding](Values.md).

## `get_project_info`

Toolset `core`, status `stable`, needs Godot 4.5 or newer.

Returns an overview of the project open in the editor. Use it to orient yourself before working on a project.

### Parameters

None. Input schema as listed by `tools/list`:

```json
{
  "type": "object",
  "properties": {},
  "$schema": "http://json-schema.org/draft-07/schema#"
}
```

### Result

| Field | Type | Description |
|---|---|---|
| `name` | string | `application/config/name` |
| `description` | string | `application/config/description` |
| `version` | string | `application/config/version` |
| `project_path` | string | Absolute path of the project folder, without a trailing slash. |
| `godot_version` | object | `string` (for example `4.7.2-stable`), `major`, `minor`, `patch`, `status`. |
| `main_scene` | string or null | The main scene as a `res://` path, or `null` when none is set. A `uid://` value in the project settings is resolved to its `res://` path. |
| `main_scene_uid` | string or null | The raw `uid://` value when the project stores the main scene by UID, otherwise `null`. |
| `features` | string[] | `application/config/features` |
| `rendering_method` | string | `rendering/renderer/rendering_method`, for example `forward_plus`. |
| `viewport` | object | `width`, `height`, `stretch_mode`, `stretch_aspect` from the display settings. |
| `autoloads` | object[] | In project settings order: `name`, `path` (`res://`), `singleton` (true when registered as a global). |
| `enabled_plugins` | string[] | `plugin.cfg` paths of the enabled editor plugins. |
| `headless` | boolean | True when the editor runs without a window (`--headless`). |

Real example, captured from the test fixture project (`test/fixtures/project`) opened in a headless Godot 4.7.2 editor. The `structuredContent` (the text block carries the same JSON):

```json
{
  "name": "MCP Max Fixture",
  "description": "Fixture project for godot-mcp-max tests.",
  "version": "1.2.3",
  "project_path": "/private/var/folders/cn/wkvj8rcd2j1_9twkyf4sp5240000gn/T/godot-mcp-max-docs-ED1Q/my_game",
  "godot_version": {
    "string": "4.7.2-stable",
    "major": 4,
    "minor": 7,
    "patch": 2,
    "status": "stable"
  },
  "main_scene": "res://main.tscn",
  "main_scene_uid": "uid://b8mcpmaxmain1",
  "features": [
    "4.7",
    "Forward Plus"
  ],
  "rendering_method": "forward_plus",
  "viewport": {
    "width": 1280,
    "height": 720,
    "stretch_mode": "canvas_items",
    "stretch_aspect": "expand"
  },
  "autoloads": [
    {
      "name": "Game",
      "path": "res://game.gd",
      "singleton": true
    },
    {
      "name": "Settings",
      "path": "res://settings.gd",
      "singleton": false
    }
  ],
  "enabled_plugins": [
    "res://addons/godot_mcp_max/plugin.cfg"
  ],
  "headless": true
}
```

The fixture stores its main scene as `uid://b8mcpmaxmain1`; the result shows both the resolved path and the raw UID.

### Errors

The tool itself has no failure mode of its own. Connection problems are reported with the codes described in [Connection](Connection.md#errors), for example `endpoint_missing` when the editor is not open. If the editor runs a Godot version older than 4.5, the tool returns `unsupported_version` without contacting the editor further.

### Limits

- Values come from the project settings held in memory by the running editor (`ProjectSettings`); `project.godot` is not re-read from disk.


## Path rules

These apply to every tool on this page that takes a path.

- Paths are `res://` paths. A path without a scheme is relative to `res://`: `scenes/ui` means `res://scenes/ui`. An empty path means `res://`.
- Paths are normalised (`res://scenes/./ui//` becomes `res://scenes/ui`; `scenes/../scenes/ui` too).
- Refused with `invalid_params` and a hint: `user://` and any other scheme, absolute paths (`/etc/passwd`, `C:\x`), and anything that still goes above `res://` after normalising (`res://../x`, `../x`).
- A path that does not exist is `not_found`. `data.path` holds the normalised path and `data.suggestions` up to five existing entries with similar names from the nearest existing parent folder.
- Hidden entries, whose names start with `.` (this includes `.godot`), are left out unless `include_hidden` is true. A hidden folder you ask for directly is listed.
- A folder that contains a `.gdignore` file is listed with `"ignored": true` but its contents are never read or searched, even with `include_hidden`. Godot keeps a `.gdignore` in `.godot`, so `.godot` is never searched.
- Right after the editor starts, and while it rescans, the editor's file index is incomplete and would report empty types and unknown UIDs. The tools that read types or UIDs wait for the scan to finish (up to 20 s, then `editor_busy`).

## `get_filesystem_tree`

Toolset `core`, status `stable`, needs Godot 4.5 or newer.

Returns the project's folders and files as a nested tree, with the resource type the editor recorded for each file. Use it to learn a project's layout.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `path` | string | `"res://"` | Folder to start from. See [path rules](#path-rules). |
| `max_depth` | integer, 1 to 20 | 3 | Folder levels to list. The start folder is level 1, so `1` lists only its own files. |
| `include` | string[] (up to 100) | none | Glob patterns matched against file names (`*.tscn`). Only matching files are listed. Case-insensitive. |
| `exclude` | string[] (up to 100) | none | Glob patterns matched against file names; matching files are left out. Wins over `include`. |
| `include_hidden` | boolean | false | List entries whose names start with `.`. |
| `include_import_files` | boolean | false | List the editor's `*.import` and `*.uid` files. |
| `max_entries` | integer, 1 to 10000 | 2000 | Most files plus folders to return, not counting the start folder. |

Patterns apply to files only; folders are always listed. In a glob, `*` matches any run of characters, `?` one character, and `[abc]` or `[!abc]` a character class.

### Result

| Field | Description |
|---|---|
| `root` | The start folder. |
| `total_entries` | Files and folders below the start folder within `max_depth`, after the filters. |
| `returned_entries` | How many of them are in the result. |
| `truncated` | True when `max_entries` left entries out. |

A folder is `{"name", "path", "dirs", "files", "file_count"}`:

- `dirs`: subfolders, then `files`: `{"name", "type"}`. Both sorted by name, case-insensitive.
- `type` is the resource type from the editor's file index: `PackedScene`, `GDScript`, `CompressedTexture2D`, `Shader`, `StandardMaterial3D`, `JSON`, ... Plain text files the editor lists (txt, md, cfg and the other extensions in the editor setting `docks/filesystem/textfile_extensions`) report `TextFile`. Files the editor does not track (`project.godot`, `*.import`, `*.uid`, anything hidden) report `""`.
- `file_count`: the number of files directly inside that pass the filters, also when `max_entries` cut the `files` list short.
- A folder at the depth limit that has subfolders carries `"dirs_omitted": <count>` instead of `dirs`.
- A folder with `.gdignore` is `{"name", "path", "dirs": [], "files": [], "file_count": 0, "ignored": true}`.

When `max_entries` is reached, entries are kept breadth-first: every entry of a shallower folder level is kept before any of a deeper level.

### Examples

Call:

```json
{
  "name": "get_filesystem_tree",
  "arguments": {
    "path": "res://scenes"
  }
}
```

Result (`structuredContent`):

```json
{
  "root": {
    "name": "scenes",
    "path": "res://scenes",
    "dirs": [
      {
        "name": "ui",
        "path": "res://scenes/ui",
        "dirs": [],
        "files": [
          {
            "name": "hud.tscn",
            "type": "PackedScene"
          }
        ],
        "file_count": 1
      }
    ],
    "files": [
      {
        "name": "level_one.tscn",
        "type": "PackedScene"
      }
    ],
    "file_count": 1
  },
  "total_entries": 3,
  "returned_entries": 3,
  "truncated": false
}
```

At depth 1 the subfolders of the start folder are only counted:

Call:

```json
{
  "name": "get_filesystem_tree",
  "arguments": {
    "max_depth": 1
  }
}
```

Result (`structuredContent`):

```json
{
  "root": {
    "name": "res://",
    "path": "res://",
    "files": [
      {
        "name": "game.gd",
        "type": "GDScript"
      },
      {
        "name": "icon.svg",
        "type": "CompressedTexture2D"
      },
      {
        "name": "main.tscn",
        "type": "PackedScene"
      },
      {
        "name": "project.godot",
        "type": ""
      },
      {
        "name": "settings.gd",
        "type": "GDScript"
      }
    ],
    "dirs_omitted": 9,
    "file_count": 5
  },
  "total_entries": 5,
  "returned_entries": 5,
  "truncated": false
}
```

### Errors

| Code | When |
|---|---|
| `invalid_params` | A parameter has the wrong type or is out of range; the path is outside `res://`; the path is a file. |
| `not_found` | The folder does not exist. `data.suggestions` lists similar paths. |
| `editor_busy` | The editor was still scanning the project files after 20 s. |

```json
{"name": "get_filesystem_tree", "arguments": {"path": "res://scens"}}
```

```json
{
  "error": {
    "code": "not_found",
    "message": "No folder at res://scens.",
    "hint": "Did you mean res://scenes, res://addons, res://scripts, res://main.tscn, res://resources?",
    "data": {
      "path": "res://scens",
      "suggestions": [
        "res://scenes",
        "res://addons",
        "res://scripts",
        "res://main.tscn",
        "res://resources"
      ]
    }
  }
}
```

```json
{"name": "get_filesystem_tree", "arguments": {"path": "../outside"}}
```

```json
{
  "error": {
    "code": "invalid_params",
    "message": "The path ../outside leaves the project folder.",
    "hint": "Paths may not go above res://; remove the \"..\" parts."
  }
}
```

### Limits

- At most 20 levels and 10000 entries per call. Walks never follow more than 64 nested folders.
- Types come from the editor's index. A file created outside the editor shows `""` until the editor rescans.

## `search_files`

Toolset `core`, status `stable`, needs Godot 4.5 or newer.

Finds project files by their path.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `query` | string, required, non-empty | | What to match against each file's path relative to `res://` (`scenes/ui/hud.tscn`). |
| `match` | `"substring"`, `"glob"`, `"fuzzy"` | `"substring"` | How to match, see below. |
| `path` | string | `"res://"` | Folder to search in. See [path rules](#path-rules). Matching still uses the path relative to `res://`. |
| `types` | string[] (up to 100) | none | Resource type names. A file matches when its type is one of them or inherits one, so `Texture2D` finds `CompressedTexture2D` files and `Script` finds `GDScript` files. |
| `extensions` | string[] (up to 100) | none | File extensions without the dot (a leading dot is accepted). Case-insensitive. |
| `limit` | integer, 1 to 1000 | 100 | Most matches to return. |
| `include_hidden` | boolean | false | Also search hidden files and folders. |

Match modes:

- `substring`: the query appears in the relative path, ignoring case.
- `glob`: a pattern without `/` is matched against the file name at any depth, so `*.tscn` finds every scene and `hud*` finds `scenes/ui/hud.tscn`. A pattern with `/` is matched against the whole relative path: `*` matches within one folder name, `**` across folders (`**/` also matches no folder, so `**/*.tscn` finds scenes at the top level too). In both, `?` matches one character other than `/` and `[abc]` / `[!abc]` a character class. Case-insensitive.
- `fuzzy`: the query's characters appear in the path in order, ignoring case. Each match gets a `score`; results are sorted by score, best first, then by path. A character scores more at the start of a word (after `/`, `_`, `-`, `.`, a space, or a lower-to-upper case change), inside the file name rather than a folder name, and right after the previous matched character; every gap costs a little. So `hud` ranks `scenes/ui/hud.tscn` above `fuzzy/hud_kit/readme.txt`, and `map` ranks `map_loader.txt` above `my_awesome_planet.txt`.

`*.import` and `*.uid` files are only searched when `extensions` names `import` or `uid`.

This plugin's own folder, `addons/godot_mcp_max/`, is skipped unless `path` points inside it, so searches of a project do not return the plugin's source. `get_filesystem_tree` still lists it.

### Result

`{"matches": [{"path", "type", "score"?}], "total", "truncated"}`. `type` is the resource type as in `get_filesystem_tree`. `score` (a positive integer) is present in fuzzy mode only. `total` counts every match; `truncated` is true when `limit` cut the list. Substring and glob results are sorted by path, case-insensitive.

### Examples

Call:

```json
{
  "name": "search_files",
  "arguments": {
    "query": "hud",
    "match": "fuzzy"
  }
}
```

Result (`structuredContent`):

```json
{
  "matches": [
    {
      "path": "res://scenes/ui/hud.tscn",
      "type": "PackedScene",
      "score": 39
    },
    {
      "path": "res://fuzzy/hud_kit/readme.txt",
      "type": "TextFile",
      "score": 27
    }
  ],
  "total": 2,
  "truncated": false
}
```

Call (a glob without `/` matches file names at any depth):

```json
{
  "name": "search_files",
  "arguments": {
    "query": "*.tscn",
    "match": "glob"
  }
}
```

Result (`structuredContent`):

```json
{
  "matches": [
    {
      "path": "res://main.tscn",
      "type": "PackedScene"
    },
    {
      "path": "res://scenes/level_one.tscn",
      "type": "PackedScene"
    },
    {
      "path": "res://scenes/ui/hud.tscn",
      "type": "PackedScene"
    }
  ],
  "total": 3,
  "truncated": false
}
```

Call (searching inside this plugin's folder needs a `path` there):

```json
{
  "name": "search_files",
  "arguments": {
    "query": "plugin.*",
    "match": "glob",
    "path": "res://addons/godot_mcp_max"
  }
}
```

Result (`structuredContent`):

```json
{
  "matches": [
    {
      "path": "res://addons/godot_mcp_max/plugin.cfg",
      "type": "TextFile"
    },
    {
      "path": "res://addons/godot_mcp_max/plugin.gd",
      "type": "GDScript"
    }
  ],
  "total": 2,
  "truncated": false
}
```

Call:

```json
{
  "name": "search_files",
  "arguments": {
    "query": "**/*.tscn",
    "match": "glob",
    "limit": 2
  }
}
```

Result (`structuredContent`):

```json
{
  "matches": [
    {
      "path": "res://main.tscn",
      "type": "PackedScene"
    },
    {
      "path": "res://scenes/level_one.tscn",
      "type": "PackedScene"
    }
  ],
  "total": 3,
  "truncated": true
}
```

Call:

```json
{
  "name": "search_files",
  "arguments": {
    "query": "icon",
    "types": [
      "Texture2D"
    ]
  }
}
```

Result (`structuredContent`):

```json
{
  "matches": [
    {
      "path": "res://icon.svg",
      "type": "CompressedTexture2D"
    }
  ],
  "total": 1,
  "truncated": false
}
```

### Errors

| Code | When |
|---|---|
| `invalid_params` | `query` missing or empty, unknown `match`, a parameter of the wrong type or out of range, an extension containing `/`, the path is outside `res://` or is a file. |
| `not_found` | The folder does not exist; `data.suggestions` lists similar paths. |
| `editor_busy` | The editor was still scanning after 20 s. |

### Limits

- At most 1000 matches per call; `total` still counts all of them.
- Every call walks the folder; on very large projects narrow `path`.

## `search_in_files`

Toolset `core`, status `stable`, needs Godot 4.5 or newer.

Searches the contents of text files, line by line. Use it to find where a function, node, signal, resource or setting is used.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `query` | string, required, non-empty | | Text to find, or a regular expression when `regex` is true. |
| `regex` | boolean | false | Treat `query` as a PCRE2 regular expression. |
| `case_sensitive` | boolean | false | Match case. |
| `whole_word` | boolean | false | Only match where the text is not part of a longer word (no letter, digit or `_` directly before or after). |
| `path` | string | `"res://"` | Folder to search in. See [path rules](#path-rules). |
| `extensions` | string[] (up to 100) | `gd, cs, tscn, tres, gdshader, gdshaderinc, cfg, godot, json, md, txt` | Extensions to search, without the dot. An empty array searches every file. |
| `context_lines` | integer, 0 to 5 | 0 | Lines to include before and after each match. |
| `limit` | integer, 1 to 2000 | 200 | Most matches to return. |
| `include_hidden` | boolean | false | Also search hidden files and folders. |

Each line is matched on its own, so a pattern cannot span lines. Without `regex` the query is literal, also with `whole_word`.

This plugin's own folder, `addons/godot_mcp_max/`, is skipped unless `path` points inside it.

### Result

`{"matches": [...], "files_searched", "files_matched", "skipped", "truncated"}`.

A match is `{"path", "line", "column", "text"}`, plus `"before"` and `"after"` (arrays of lines) when `context_lines` is above 0, and `"text_truncated": true` when the line was cut.

- `line` and `column` are 1-based. `column` counts Unicode code points (a character outside the Basic Multilingual Plane counts as 1, unlike a JavaScript string index).
- Several matches on one line give one result, at the first match.
- `text` is the line without its line ending (`\n` or `\r\n`), cut to 400 characters. Context lines are cut the same way.
- A UTF-8 byte order mark at the start of a file is ignored.
- `skipped` counts files that were not searched: larger than 2 MB (2097152 bytes; a file of exactly that size is searched), not valid UTF-8, or containing NUL bytes.
- `truncated` is true when the search stopped at `limit` with more matches left. `files_searched` and `files_matched` then count only the files read up to that point.
- Files are searched in path order, so the first `limit` matches are always the same.

### Examples

Call:

```json
{
  "name": "search_in_files",
  "arguments": {
    "query": "health",
    "path": "res://docs",
    "whole_word": true,
    "context_lines": 1
  }
}
```

Result (`structuredContent`):

```json
{
  "matches": [
    {
      "path": "res://docs/notes.txt",
      "line": 2,
      "column": 5,
      "text": "The health of the player is tracked in scripts/player.gd.",
      "before": [
        "Fixture notes."
      ],
      "after": [
        "healthy, unhealthy and health are different words."
      ]
    },
    {
      "path": "res://docs/notes.txt",
      "line": 3,
      "column": 24,
      "text": "healthy, unhealthy and health are different words.",
      "before": [
        "The health of the player is tracked in scripts/player.gd."
      ],
      "after": []
    }
  ],
  "files_searched": 2,
  "files_matched": 1,
  "skipped": 0,
  "truncated": false
}
```

### Errors

| Code | When |
|---|---|
| `invalid_params` | `query` missing or empty, a parameter of the wrong type or out of range, the path is outside `res://` or is a file, or the regular expression does not compile. For a bad pattern the engine's reason is in the message and in `data.reason`. |
| `not_found` | The folder does not exist; `data.suggestions` lists similar paths. |

```json
{"name": "search_in_files", "arguments": {"query": "a(b", "regex": true}}
```

```json
{
  "error": {
    "code": "invalid_params",
    "message": "The regular expression is not valid: missing closing parenthesis at offset 3.",
    "hint": "Patterns use PCRE2 syntax. Set regex to false to search for the text literally.",
    "data": {
      "reason": "missing closing parenthesis at offset 3"
    }
  }
}
```

The engine reports a bad pattern only by logging it, so this error also appears once in the editor's Output panel.

### Limits

- Files over 2 MB are skipped. At most 2000 matches per call.
- The search runs on the editor's main thread; a broad search over a very large project keeps the editor busy until it finishes.

## `get_project_settings`

Toolset `core`, status `stable`, needs Godot 4.5 or newer.

Reads project settings with their types and engine defaults.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `prefix` | string | none | Only settings at or below this path, on whole segments: `display/window` matches `display/window/size/viewport_width` but not `display/windows_x`. A trailing `/` is ignored. |
| `keys` | string[] (up to 2000) | none | Exact setting names. Each one that exists is returned whatever `changed_only` says; names that do not exist are listed in `missing`. |
| `changed_only` | boolean | true | Only settings that are stored in `project.godot` or whose value differs from the engine default. Applies to the `prefix` match and to the full listing, not to `keys`. |
| `limit` | integer, 1 to 2000 | 300 | Most settings to return. |

With neither `prefix` nor `keys`, the tool lists all settings (only the ones the project has set, by default). With both, the result holds the union.

### Result

`{"settings": {<name>: {"value", "type", "default"?, "changed"}}, "total", "truncated", "missing"?}`.

- Settings are sorted by name.
- `value` and `default` use the [value encoding](Values.md); `type` is the Godot type name (`int`, `String`, `Color`, `PackedStringArray`, ...).
- `default` is present when the engine knows a default for the setting. Settings the project added itself (autoloads, plugin or game settings) have none.
- `changed` is true when the setting is stored in `project.godot` or its value differs from the default. A setting written to `project.godot` with its default value counts as changed.
- `total` is the number of settings that matched; `truncated` is true when `limit` cut the list.

### Examples

Call:

```json
{
  "name": "get_project_settings",
  "arguments": {
    "prefix": "display/window"
  }
}
```

Result (`structuredContent`):

```json
{
  "settings": {
    "display/window/size/viewport_height": {
      "value": 720,
      "type": "int",
      "default": 648,
      "changed": true
    },
    "display/window/size/viewport_width": {
      "value": 1280,
      "type": "int",
      "default": 1152,
      "changed": true
    },
    "display/window/stretch/aspect": {
      "value": "expand",
      "type": "String",
      "default": "keep",
      "changed": true
    },
    "display/window/stretch/mode": {
      "value": "canvas_items",
      "type": "String",
      "default": "disabled",
      "changed": true
    }
  },
  "total": 4,
  "truncated": false
}
```

Call:

```json
{
  "name": "get_project_settings",
  "arguments": {
    "keys": [
      "rendering/environment/defaults/default_clear_color",
      "display/window/size/resizable",
      "no/such/setting"
    ]
  }
}
```

Result (`structuredContent`):

```json
{
  "settings": {
    "display/window/size/resizable": {
      "value": true,
      "type": "bool",
      "default": true,
      "changed": false
    },
    "rendering/environment/defaults/default_clear_color": {
      "value": "Color(0.1, 0.2, 0.3, 1)",
      "type": "Color",
      "default": "Color(0.3, 0.3, 0.3, 1)",
      "changed": true
    }
  },
  "total": 2,
  "truncated": false,
  "missing": [
    "no/such/setting"
  ]
}
```

### Errors

`invalid_params` when a parameter has the wrong type or is out of range. Unknown setting names are not errors.

### Limits

- Values are those held by the running editor. "Stored in `project.godot`" is read from the file on disk, so settings changed in the editor but not saved yet count by their value only.

## `uid_to_project_path`

Toolset `core`, status `stable`, needs Godot 4.5 or newer.

Resolves a resource UID to the path of the file that has it.

### Parameters

| Name | Type | Description |
|---|---|---|
| `uid` | string, required | `uid://` followed by 1 to 13 characters from `a-z` and `0-9`. |

### Result

`{"uid", "path"}`.

Call:

```json
{
  "name": "uid_to_project_path",
  "arguments": {
    "uid": "uid://b8mcpmaxmain1"
  }
}
```

Result (`structuredContent`):

```json
{
  "uid": "uid://b8mcpmaxmain1",
  "path": "res://main.tscn"
}
```

### Errors

| Code | When |
|---|---|
| `invalid_params` | The text is not a well-formed UID (wrong scheme, upper-case letters, other characters, empty or too long). |
| `not_found` | No file has this UID, or the file it pointed to no longer exists. `data.uid` (and `data.path` in the second case). |
| `editor_busy` | The editor was still scanning after 20 s. |

```json
{"name": "uid_to_project_path", "arguments": {"uid": "uid://b9nosuchfile"}}
```

```json
{
  "error": {
    "code": "not_found",
    "message": "No file has the UID uid://b9nosuchfile.",
    "hint": "Find the file with search_files, then read its UID with project_path_to_uid.",
    "data": {
      "uid": "uid://b9nosuchfile"
    }
  }
}
```

## `project_path_to_uid`

Toolset `core`, status `stable`, needs Godot 4.5 or newer.

Returns the UID of a project file.

### Parameters

| Name | Type | Description |
|---|---|---|
| `path` | string, required | A file path. See [path rules](#path-rules). |

### Result

`{"path", "uid"}` with the normalised path. Scenes and resources carry their UID in the file header, imported files in their `.import` file, scripts and shaders in a `.uid` file next to them. Files Godot gives no UID (plain text, `project.godot`, files the editor does not track) return `"uid": null` and a `reason`.

Call:

```json
{
  "name": "project_path_to_uid",
  "arguments": {
    "path": "scripts/player.gd"
  }
}
```

Result (`structuredContent`):

```json
{
  "path": "res://scripts/player.gd",
  "uid": "uid://b3mcpmaxplyr"
}
```

Call:

```json
{
  "name": "project_path_to_uid",
  "arguments": {
    "path": "docs/notes.txt"
  }
}
```

Result (`structuredContent`):

```json
{
  "path": "res://docs/notes.txt",
  "uid": null,
  "reason": "Godot assigns no UID to this file (type TextFile); only resources with a UID in their file, .import or .uid file have one."
}
```

### Errors

| Code | When |
|---|---|
| `invalid_params` | `path` missing, empty, outside `res://`, or a folder. |
| `not_found` | The file does not exist; `data.suggestions` lists similar paths. |
| `editor_busy` | The editor was still scanning after 20 s. |

## Write targets

Tools that create, modify or delete project files check the target first. The target must be under `res://` and must not be:

- the project folder itself,
- inside `.godot/` (the editor's cache and import folder),
- inside a folder that contains a `.gdignore` file,
- inside this plugin's folder, `addons/godot_mcp_max/`.

Folder names are compared case-insensitively. A refused target is `invalid_params` with the reason. The tools in this group write only `project.godot`; the rule is in place for the file and scene tools that follow.

## `set_project_setting`

Toolset `core`, status `stable`, needs Godot 4.5 or newer.

Changes or resets one project setting. The change is saved to `project.godot` at once, and the editor's Project Settings dialog is refreshed, also while it is open, so the new value shows without restarting the editor. `get_project_settings` returns it immediately.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `name` | string, required | | Setting path such as `display/window/size/viewport_width` or `my_game/difficulty`: at least two parts separated by `/`, made of letters, digits, `_`, `-` and `.`. |
| `value` | any JSON | | The new value. Not `null`. |
| `reset` | boolean | false | Restore the engine default and remove the entry from `project.godot`. On a custom setting (one without an engine default) this deletes the setting. |

Give exactly one of `value` and `reset: true`; the server refuses anything else before it reaches the editor.

How `value` is read:

- An existing setting keeps its type: `value` is parsed for that type and its property hint with the [input rules](Values.md#input). A `Vector2i` setting takes `"Vector2i(1920, 1080)"`, `[1920, 1080]` or `{"x": 1920, "y": 1080}`; an enum setting takes one of its names, case-insensitive (spaces and `_` are the same), or its number; a `Color` takes `"#ff8000"`, `"red"`, `[1, 0.5, 0]` or `"Color(1, 0.5, 0, 1)"`.
- A name that does not exist creates a custom setting from the JSON value, with untyped parsing: numbers, strings, booleans, arrays and objects stay as they are (whole numbers become `int`), a complete constructor string such as `"Vector2(1, 2)"` becomes that type, and `{"$string": "..."}` keeps a string literally. After that the setting keeps the type it got.

Refused names: `autoload/*` (use `add_autoload` and `remove_autoload`, which also update the Autoload tab and script globals) and `editor_plugins/*` (enable plugins in Project > Project Settings > Plugins; changing the list directly could disable this plugin while it runs).

### Result

| Field | Description |
|---|---|
| `name` | The setting. |
| `old_value`, `old_type` | The value and type before the call (`null` and `"Nil"` for a new setting). Pass `old_value` back to revert. |
| `value`, `type` | The value and type now. |
| `default` | The engine default, when the setting has one. |
| `changed` | True when the setting now differs from its default or is stored in `project.godot` (the same meaning as in `get_project_settings`). |
| `saved` | Always true on success: `project.godot` holds the value. |
| `restart_required` | True for settings Godot applies only after a restart (the editor's "restart required" settings, such as the renderer or the physics engine). Read from the setting's property usage flags. |
| `unchanged` | Present and true when the value equalled the current one; the file was not rewritten. |
| `removed` | Present and true when `reset` deleted a custom setting. |

Values use the [value encoding](Values.md).

### Examples

Call:

```json
{
  "name": "set_project_setting",
  "arguments": {
    "name": "display/window/size/viewport_width",
    "value": 1600
  }
}
```

Result (`structuredContent`):

```json
{
  "name": "display/window/size/viewport_width",
  "old_value": 1280,
  "old_type": "int",
  "value": 1600,
  "type": "int",
  "default": 1152,
  "changed": true,
  "saved": true,
  "restart_required": false
}
```

Call (a `Vector2i` setting from an array):

```json
{
  "name": "set_project_setting",
  "arguments": {
    "name": "display/window/size/initial_position",
    "value": [300, 200]
  }
}
```

Result (`structuredContent`):

```json
{
  "name": "display/window/size/initial_position",
  "old_value": "Vector2i(0, 0)",
  "old_type": "Vector2i",
  "value": "Vector2i(300, 200)",
  "type": "Vector2i",
  "default": "Vector2i(0, 0)",
  "changed": true,
  "saved": true,
  "restart_required": false
}
```

Call (an enum setting by name):

```json
{
  "name": "set_project_setting",
  "arguments": {
    "name": "display/window/size/mode",
    "value": "maximized"
  }
}
```

Result (`structuredContent`):

```json
{
  "name": "display/window/size/mode",
  "old_value": 0,
  "old_type": "int",
  "value": 2,
  "type": "int",
  "default": 0,
  "changed": true,
  "saved": true,
  "restart_required": false
}
```

Call (a colour from hex):

```json
{
  "name": "set_project_setting",
  "arguments": {
    "name": "rendering/environment/defaults/default_clear_color",
    "value": "#ff8000"
  }
}
```

Result (`structuredContent`):

```json
{
  "name": "rendering/environment/defaults/default_clear_color",
  "old_value": "Color(0.1, 0.2, 0.3, 1)",
  "old_type": "Color",
  "value": "Color(1, 0.5019608, 0, 1)",
  "type": "Color",
  "default": "Color(0.3, 0.3, 0.3, 1)",
  "changed": true,
  "saved": true,
  "restart_required": false
}
```

Call (a new custom setting):

```json
{
  "name": "set_project_setting",
  "arguments": {
    "name": "my_game/difficulty/spawn_area",
    "value": "Vector2(1.5, 2)"
  }
}
```

Result (`structuredContent`):

```json
{
  "name": "my_game/difficulty/spawn_area",
  "old_value": null,
  "old_type": "Nil",
  "value": "Vector2(1.5, 2)",
  "type": "Vector2",
  "changed": true,
  "saved": true,
  "restart_required": false
}
```

Call (a setting that needs a restart):

```json
{
  "name": "set_project_setting",
  "arguments": {
    "name": "rendering/renderer/rendering_method",
    "value": "mobile"
  }
}
```

Result (`structuredContent`):

```json
{
  "name": "rendering/renderer/rendering_method",
  "old_value": "forward_plus",
  "old_type": "String",
  "value": "mobile",
  "type": "String",
  "default": "forward_plus",
  "changed": true,
  "saved": true,
  "restart_required": true
}
```

Calling `{"name": "display/window/size/viewport_width", "value": 1600}` again returns the same fields with `"old_value": 1600` and `"unchanged": true`, and leaves the file alone.

Call (reset):

```json
{
  "name": "set_project_setting",
  "arguments": {
    "name": "display/window/size/viewport_width",
    "reset": true
  }
}
```

Result (`structuredContent`):

```json
{
  "name": "display/window/size/viewport_width",
  "old_value": 1600,
  "old_type": "int",
  "value": 1152,
  "type": "int",
  "default": 1152,
  "changed": false,
  "saved": true,
  "restart_required": false
}
```

Call (reset of a custom setting deletes it):

```json
{
  "name": "set_project_setting",
  "arguments": {
    "name": "fixture/custom/answer",
    "reset": true
  }
}
```

Result (`structuredContent`):

```json
{
  "name": "fixture/custom/answer",
  "old_value": 42,
  "old_type": "int",
  "value": null,
  "type": "Nil",
  "changed": false,
  "removed": true,
  "saved": true,
  "restart_required": false
}
```

A value that does not fit (`{"name": "display/window/size/initial_position", "value": [1.5, 2]}`):

```json
{
  "error": {
    "code": "invalid_params",
    "message": "The value for the setting display/window/size/initial_position is not a valid Vector2i.",
    "hint": "value: expected Vector2i, got an array of 2 items. Vector2i needs whole numbers; component 1 is 1.5. Example: \"Vector2i(1, 2)\" or [1, 2]",
    "data": {
      "path": "value",
      "expected": "Vector2i"
    }
  }
}
```

A refused name (`{"name": "autoload/Game", "value": "*res://game.gd"}`):

```json
{
  "error": {
    "code": "invalid_params",
    "message": "Autoloads cannot be changed with set_project_setting.",
    "hint": "Use add_autoload and remove_autoload; they also update the editor's Autoload tab and script globals."
  }
}
```

### Errors

| Code | When |
|---|---|
| `invalid_params` | Both or neither of `value` and `reset: true`, `value` is `null`, the name is not a `section/key` path, the name is `autoload/*` or `editor_plugins/*`, or the value does not fit the setting's type. For a value, `hint` is the parser's message (the path inside the value, the expected type, what was received and an accepted example) and `data` holds `path` and `expected`. |
| `not_found` | `reset` on a setting that does not exist. |
| `internal` | `project.godot` could not be written. |

### Limits

- Godot rewrites `project.godot` in its own format when it saves: comments are dropped and entries equal to their engine default are left out (for example a stored `rendering/renderer/rendering_method="forward_plus"`). The Project Settings dialog does the same.
- The change is not on the editor's undo history.
- Settings marked `restart_required` are saved and shown at once, but the engine applies them only after the editor (or the game) restarts.

## `add_autoload`

Toolset `core`, status `stable`, needs Godot 4.5 or newer.

Registers a script or scene as an autoload. The autoload is saved to `project.godot` and applied to the editor at once: the Autoload tab lists it, `get_project_info` returns it, and a script that uses the singleton by name compiles, without restarting the editor. The new autoload goes last in the load order.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `name` | string, required | | The autoload's name, a valid identifier (letters, digits and `_`, not starting with a digit). |
| `path` | string, required | | An existing `.gd` or `.cs` script that extends `Node`, or a `.tscn`/`.scn` scene. A `res://` path or a path relative to `res://`; see [path rules](#path-rules). |
| `singleton` | boolean | true | Register the global variable (the Enable checkbox in the Autoload tab). |
| `replace` | boolean | false | Replace an existing autoload of the same name; it keeps its position in the order. |

The name may not be an engine class (`Node`, `Input`, ...), a global script class of the project (`class_name`), a built-in type (`Vector2`, `int`, `Variant`, ...), a global constant (`KEY_A`, `OK`, ...) or a GDScript keyword or built-in constant (`func`, `PI`, ...), the same rules as the editor's Autoload tab. C# scripts are accepted without checking their base class, because the plugin cannot inspect them without the .NET editor.

The path is stored as given, normalised to `res://` (the editor's own Autoload tab stores a `uid://` when the file has one; both forms load the same way).

### Result

`{"name", "path", "singleton", "order", "replaced"}`. `order` is the autoload's position in the load order, counting from 0 (the position in `get_project_info`'s `autoloads`). `replaced` is true when an autoload of that name existed.

### Examples

Call:

```json
{
  "name": "add_autoload",
  "arguments": {
    "name": "Hud",
    "path": "res://scenes/ui/hud.tscn"
  }
}
```

Result (`structuredContent`):

```json
{
  "name": "Hud",
  "path": "res://scenes/ui/hud.tscn",
  "singleton": true,
  "order": 2,
  "replaced": false
}
```

Call:

```json
{
  "name": "add_autoload",
  "arguments": {
    "name": "PlayerData",
    "path": "scripts/player.gd",
    "singleton": false
  }
}
```

Result (`structuredContent`):

```json
{
  "name": "PlayerData",
  "path": "res://scripts/player.gd",
  "singleton": false,
  "order": 3,
  "replaced": false
}
```

`project.godot` afterwards:

```ini
[autoload]

Game="*res://game.gd"
Settings="res://settings.gd"
Hud="*res://scenes/ui/hud.tscn"
PlayerData="res://scripts/player.gd"
```

An existing name (`{"name": "Game", "path": "res://game.gd"}`):

```json
{
  "error": {
    "code": "already_exists",
    "message": "An autoload named Game already exists (res://game.gd).",
    "hint": "Pass replace: true to point it at the new file, or remove it first with remove_autoload.",
    "data": {
      "name": "Game",
      "path": "res://game.gd",
      "singleton": true
    }
  }
}
```

A name that clashes (`{"name": "Node", "path": "res://game.gd"}`):

```json
{
  "error": {
    "code": "invalid_params",
    "message": "Node cannot be an autoload name: it is the name of an engine class.",
    "hint": "Choose another name, for example NodeAutoload."
  }
}
```

### Errors

| Code | When |
|---|---|
| `invalid_params` | The name is not an identifier or clashes as described above; the path is outside `res://` or not a `.gd`, `.cs`, `.tscn` or `.scn` file; the script does not extend `Node`, has errors or does not load; the scene does not load. |
| `not_found` | The file does not exist; `data.suggestions` lists similar paths. |
| `already_exists` | An autoload of that name exists and `replace` is false; `data` is the existing autoload. |
| `internal` | `project.godot` could not be written. |

### Limits

- No file is created or deleted.
- Like the Autoload tab, adding a scene autoload or a `@tool` script autoload instantiates it in the editor.
- The change is not on the editor's undo history.

## `remove_autoload`

Toolset `core`, status `stable`, needs Godot 4.5 or newer.

Removes an autoload. The removal is saved to `project.godot` and applied to the editor at once: the Autoload tab no longer lists it, `get_project_info` no longer returns it, and the singleton is no longer a global for scripts. The file itself is not deleted.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `name` | string, required | | The autoload's name. |

### Result

`{"name", "path", "singleton", "removed": true}`: what the autoload was.

### Examples

Call:

```json
{
  "name": "remove_autoload",
  "arguments": {
    "name": "PlayerData"
  }
}
```

Result (`structuredContent`):

```json
{
  "name": "PlayerData",
  "path": "res://scripts/player.gd",
  "singleton": false,
  "removed": true
}
```

An unknown name (`{"name": "Nope"}`):

```json
{
  "error": {
    "code": "not_found",
    "message": "There is no autoload named Nope.",
    "hint": "Existing autoloads: Game, Settings, Hud.",
    "data": {
      "name": "Nope",
      "autoloads": [
        "Game",
        "Settings",
        "Hud"
      ]
    }
  }
}
```

### Errors

| Code | When |
|---|---|
| `invalid_params` | `name` missing or empty. |
| `not_found` | No autoload has that name; `data.autoloads` lists the existing names. |
| `internal` | `project.godot` could not be written. |

## Input map

The input map (Project Settings > Input Map) is stored in project settings named `input/<action>`, each `{"deadzone", "events": [InputEvent]}`. The engine's built-in actions (`ui_accept`, `ui_left`, ...) exist as settings with an engine default; a project that changes one stores an override in `project.godot`. Feature-tag variants such as `input/ui_close_dialog.macos` are not listed. The editor process's own `InputMap` holds the editor's actions, not the project's, and is never touched. A running game reads its `InputMap` once at startup and does not see later edits of `project.godot`; `set_input_action` therefore also sends each change to every running game (verified on Godot 4.7.2).

### Events

Events are shorthand strings or objects, in parameters and in results.

| Shorthand | Event |
|---|---|
| `"W"`, `"Space"`, `"Ctrl+S"` | Key by keycode (the Input Map dialog's default, "Keycode (Latin Equivalent)"). |
| `"W - Physical"` (or `"W (Physical)"`) | Key by physical position, the same key on every keyboard layout (use it for movement). |
| `"W - Unicode"` (or `"W (Unicode)"`) | Key by key label. |
| `"mouse_left"`, `"mouse_right"`, `"mouse_middle"`, `"mouse_wheel_up"`, `"mouse_wheel_down"`, `"mouse_wheel_left"`, `"mouse_wheel_right"`, `"mouse_xbutton1"`, `"mouse_xbutton2"` | Mouse button. |
| `"joy_a"`, `"joy_b"`, `"joy_x"`, `"joy_y"`, `"joy_back"`, `"joy_guide"`, `"joy_start"`, `"joy_left_stick"`, `"joy_right_stick"`, `"joy_left_shoulder"`, `"joy_right_shoulder"`, `"joy_dpad_up"`, ... | Joypad button. |
| `"joy_left_x+"`, `"joy_left_y-"`, `"joy_right_x+"`, `"joy_trigger_left+"`, ... | Joypad axis with a direction. |

Objects: `{"type": "key", "keycode"? | "physical_keycode"? | "key_label"?, "modifiers"?}`, `{"type": "mouse_button", "button", "modifiers"?, "double_click"?}`, `{"type": "joypad_button", "button"}`, `{"type": "joypad_motion", "axis", "axis_value"}`. Keys and buttons are names (`"Space"`, `"left"`, `"a"`, `"left_x"`) or numbers. `device` defaults to -1, "All Devices" in the dialog. An unknown key name is `invalid_params` with suggestions.

In results each event is an object with `type`, `text` (Godot's own name, for example `"A - Physical"`, `"Left Mouse Button"`), the fields above and `device`.

## `get_input_actions`

Toolset `core`, status `stable`, needs Godot 4.5 or newer.

Lists the project's input actions in the order of the Input Map tab. Built-in `ui_*` actions are left out unless `include_builtin` is true or the project overrides them.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `filter` | string | | Only actions whose name contains this text (case-insensitive). |
| `include_builtin` | boolean | false | Include the engine's `ui_*` actions. |
| `game` | boolean | false | Read the running game's `InputMap` instead (needs a game with the bridge). |
| `instance` | integer 0 to 63 | 0 | With `game`: which running game. |

### Result

`{"actions": [{"name", "deadzone", "builtin", "overridden", "events"}], "total"}`; with `game: true` also `"game": true`.

### Example

`{"filter": "jump"}` on the input fixture:

```json
{
  "actions": [
    {
      "name": "jump", "deadzone": 0.5, "builtin": false, "overridden": false,
      "events": [
        {"type": "key", "text": "Space", "keycode": "Space", "physical_keycode": null, "key_label": null, "unicode": 0, "modifiers": [], "device": -1},
        {"type": "joypad_button", "text": "Joypad Button 0 (Bottom Action, Sony Cross, Xbox A, Nintendo B)", "button": "a", "device": -1}
      ]
    }
  ],
  "total": 1
}
```

### Errors

`invalid_params` for wrong parameter types; with `game: true` the [runtime errors](Runtime.md#errors-every-runtime-tool-can-return).

## `set_input_action`

Toolset `core`, status `stable`, needs Godot 4.5 or newer.

Creates an input action, changes its events or deadzone, or removes it. `project.godot` is saved at once (in the format the Input Map tab writes), the Input Map tab is refreshed, and with `apply_to_game` (default) every running game's `InputMap` gets the same change, so the game reacts without a restart.

- A new action takes `events` (or `add_events`) and `deadzone` (default 0.2, as in the dialog).
- On an existing action: `events` replaces the list, `add_events` adds (an event already there is not added twice), `remove_events` removes (events that were not there are listed in `not_present`), `deadzone` changes it. At least one of them is needed.
- `remove: true` deletes a custom action. A built-in `ui_*` action cannot be deleted: it gets an override without events (`"events": []` in `project.godot`); set its events again to bring it back.
- Action names may not contain `/ : = \ "`, as in the dialog.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `action` | string | | Action name. |
| `events` | array, up to 64 | | The action's events (replaces the list). |
| `add_events` | array, up to 64 | | Events to add. |
| `remove_events` | array, up to 64 | | Events to remove. |
| `deadzone` | number 0 to 1 | | Deadzone for analog inputs. |
| `remove` | boolean | false | Delete the action. |
| `apply_to_game` | boolean | true | Also change running games' `InputMap`. |

### Result

`{"action", "created" | "updated" | "removed": true, "events", "deadzone", "builtin", "override", "saved", "applied_to_game", "games"?, "game_errors"?, "not_present"?}`. `games` is the number of running games that took the change.

### Examples

`{"action": "dash", "events": ["Shift - Physical", "joy_b"]}` while the fixture game runs:

```json
{
  "action": "dash",
  "events": [
    {"type": "key", "text": "Shift", "keycode": null, "physical_keycode": "Shift", "key_label": null, "unicode": 0, "modifiers": [], "device": -1},
    {"type": "joypad_button", "text": "Joypad Button 1 (Right Action, Sony Circle, Xbox B, Nintendo A)", "button": "b", "device": -1}
  ],
  "deadzone": 0.2, "builtin": false, "override": false, "saved": true, "applied_to_game": true, "created": true, "games": 1
}
```

`project.godot` then holds:

```ini
dash={
"deadzone": 0.2,
"events": [Object(InputEventKey,"resource_local_to_scene":false,"resource_name":"","device":-1,"window_id":0,"alt_pressed":false,"shift_pressed":false,"ctrl_pressed":false,"meta_pressed":false,"pressed":false,"keycode":0,"physical_keycode":4194325,"key_label":0,"unicode":0,"location":0,"echo":false,"script":null)
, Object(InputEventJoypadButton,"resource_local_to_scene":false,"resource_name":"","device":-1,"button_index":1,"pressure":0.0,"pressed":false,"script":null)
]
}
```

`{"action": "ui_accept", "remove": true}`:

```json
{"action": "ui_accept", "events": [], "deadzone": 0.5, "builtin": true, "override": true, "saved": true, "applied_to_game": true, "removed": true, "games": 1}
```

### Errors

| Code | When |
|---|---|
| `invalid_params` | A bad name, an unknown event or key (`data.suggestions`), `remove` with other changes, an existing action without changes (`data.current` holds it), a deadzone out of range. |
| `not_found` | `remove` or `remove_events` on an action that does not exist; `data.suggestions` lists close names. |
| `internal` | `project.godot` could not be written. |

A running game that cannot take the change is listed in `game_errors` (`[{"instance", "error"}]`); the project is changed either way.
