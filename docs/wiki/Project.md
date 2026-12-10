# Project

Tools that describe the open project. All are read-only and in the `core` toolset:

| Tool | Purpose |
|---|---|
| [`get_project_info`](#get_project_info) | Project overview: name, versions, main scene, display settings, autoloads, plugins. |
| [`get_filesystem_tree`](#get_filesystem_tree) | Folders and files as a tree, with each file's resource type. |
| [`search_files`](#search_files) | Find files by path: substring, glob or fuzzy. |
| [`search_in_files`](#search_in_files) | Find text in files, line by line. |
| [`get_project_settings`](#get_project_settings) | Read project settings with their types and defaults. |
| [`uid_to_project_path`](#uid_to_project_path) | Resolve a `uid://` to its `res://` path. |
| [`project_path_to_uid`](#project_path_to_uid) | Get the `uid://` of a file. |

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
- `glob`: the whole relative path matches the pattern. `*` matches within one folder name, `**` across folders (`**/` also matches no folder, so `**/*.tscn` finds scenes at the top level too), `?` one character other than `/`, `[abc]` and `[!abc]` a character class. Case-insensitive.
- `fuzzy`: the query's characters appear in the path in order, ignoring case. Each match gets a `score`; results are sorted by score, best first, then by path. A character scores more at the start of a word (after `/`, `_`, `-`, `.`, a space, or a lower-to-upper case change), inside the file name rather than a folder name, and right after the previous matched character; every gap costs a little. So `hud` ranks `scenes/ui/hud.tscn` above `fuzzy/hud_kit/readme.txt`, and `map` ranks `map_loader.txt` above `my_awesome_planet.txt`.

`*.import` and `*.uid` files are only searched when `extensions` names `import` or `uid`.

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
