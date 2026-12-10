# Project

Tools that describe the open project. In M0 this is one tool, `get_project_info`.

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
