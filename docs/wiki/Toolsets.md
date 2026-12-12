# Toolsets and profiles

The 210 tools are grouped into 22 toolsets. A client that sees every tool reads about 100,000 tokens of tool descriptions and schemas before the first message; most work needs a fraction of them. A **profile** picks the toolsets a session starts with; the default is `minimal`. Four always-listed tools find and load the rest during the session: `find_tools` searches every tool by what it does, `list_toolsets` and `enable_toolsets` show and change the toolsets, and `call_tool` runs any tool by name.

## The toolsets

| Toolset | Tools | What it covers | Profiles |
|---|---|---|---|
| `core` | 17 | Connection, project info and settings, files, autoloads, the input map, the toolset switches and the tool search. | minimal, 2d, 3d, full |
| `scene` | 27 | Scenes and nodes: read, create, open, save, play and stop scenes; add, edit, move and wire nodes. | minimal, 2d, 3d, full |
| `script` | 11 | GDScript files: read, write, edit, attach, check and lint; the class reference; script editor tabs. | minimal, 2d, 3d, full |
| `editor` | 15 | The editor itself: logs and errors, editor scripts, saving, reloading, dialogs, docks, camera, screenshots. | minimal, 2d, 3d, full |
| `runtime` | 21 | The running game: its node tree and properties, game scripts, performance, pictures, UI and world helpers. | 2d, 3d, full |
| `resource` | 5 | Resource files: read, create, edit, preview and wait for imports. | full |
| `shader` | 6 | Shader files and shader materials: create, read, edit, assign, set and get parameters. | 3d, full |
| `visual` | 13 | 3D scene helpers (meshes, materials, lights, environment, camera, GridMap) and particles. | 3d, full |
| `input` | 8 | Simulated keys, mouse and actions in the running game; recording and replaying input. | 2d, 3d, full |
| `testing` | 5 | Assertions, scripted playtests, stress tests and test reports against the running game. | ci, full |
| `animation` | 15 | AnimationPlayer animations and tracks, AnimationTree state machines and blend trees, skeleton IK. | 2d, 3d, full |
| `physics` | 6 | Collision shapes, physics layers, ray casts, body types and contacts. | 2d, 3d, full |
| `navigation` | 5 | Navigation regions, baking, agents, layers and paths. | full |
| `audio` | 6 | The audio bus layout, bus effects and audio players. | full |
| `tilemap` | 7 | TileMapLayer cells and TileSets made from a PNG. | 2d, full |
| `ui` | 8 | Themes, control layout and an on-screen joystick. | 2d, full |
| `batch` | 7 | Finding and changing many nodes, references and dependencies, edits across scene files. | full |
| `analysis` | 6 | Read-only project analysis: unused files, signal flow, complexity, references, cycles, statistics. | ci, full |
| `headless` | 4 | Scenes, GDScript and GUT tests in a headless Godot the server starts; no editor needed. | ci, full |
| `export` | 4 | Export presets, release, debug, pack and patch exports; no editor needed. | ci, full |
| `lookdev` | 8 | Look development: view sets, turntables, effects over time, comparisons, image measurements, light rigs. | 3d, full |
| `vfx` | 6 | The shader and effect library: shader templates, post effects and ready effects built as scenes. | 2d, 3d, full |

`list_toolsets`, `enable_toolsets`, `find_tools` and `call_tool` belong to `core` but are listed in every session, whatever the profile or `--toolsets` say.

## Profiles

| Profile | Toolsets | Tools | Listing size |
|---|---|---|---|
| `minimal` (the default) | `core`, `scene`, `script`, `editor` | 70 | 90,619 bytes, about 23,000 tokens |
| `2d` | minimal + `runtime`, `input`, `animation`, `physics`, `tilemap`, `ui`, `vfx` | 141 | 263,236 bytes, about 66,000 tokens |
| `3d` | minimal + `runtime`, `input`, `animation`, `physics`, `visual`, `shader`, `lookdev`, `vfx` | 153 | 292,779 bytes, about 73,000 tokens |
| `ci` | `headless`, `export`, `testing`, `analysis` (plus the four always-listed tools) | 23 | 40,709 bytes, about 10,000 tokens |
| `full` | every toolset | 210 | 409,861 bytes, about 102,000 tokens |

The sizes are the JSON of the server's `tools/list` answer (names, descriptions and input schemas), measured on this version; tokens are estimated at four bytes each. Not in any profile but `full`: `resource`, `navigation`, `audio` and `batch`; `ci` is for runs without an editor (the `headless` and `export` tools start Godot themselves).

Choosing:

```sh
godot-mcp-max --profile 2d                    # or GODOT_MCP_MAX_PROFILE=2d
godot-mcp-max --profile 2d --toolsets audio   # a profile plus more toolsets
godot-mcp-max --toolsets core,scene,headless  # only these toolsets
```

- `--profile` (or `GODOT_MCP_MAX_PROFILE`) picks a profile. The command line wins over the environment.
- `--toolsets` alone (or `GODOT_MCP_MAX_TOOLSETS`) lists the toolsets exactly, as before profiles existed. With a profile, its toolsets are added to the profile's.
- An unknown profile stops the server with the list of known ones; an unknown toolset name is reported on stderr and ignored.
- No profile and no toolsets: `minimal`. `--profile full` (or `GODOT_MCP_MAX_PROFILE=full`) lists every tool from the start.

The server also sends a few lines of `instructions` when a client connects (486 bytes in a default session): how many tools there are, how many the session lists, and how to find and load the rest. Clients that show server instructions to the model pass this on:

```text
godot-mcp-max drives a Godot 4 editor and project. It has 210 tools in 22 toolsets.
This session lists 70 of them (the minimal profile). For anything the listed tools do not cover, call find_tools with words about the task, e.g. {"query": "outline shader"}: it searches every tool, listed or not.
Load what it finds with enable_toolsets {"enable": ["<toolset>"]} or find_tools with "enable": true. If the tool list does not refresh, run any tool through call_tool {"name", "arguments"}.
```

With `--profile full` the instructions are two lines (182 bytes): the count, and that `find_tools` finds a tool by what it does.

## Changing toolsets during a session

`list_toolsets` returns the session's profile, every toolset with its purpose, tool count and whether it is on, the profiles, and the counts of enabled and total tools.

`enable_toolsets` turns toolsets on (`enable`), off (`disable`), or switches to a profile (`profile`, applied first; `enable` and `disable` then change it). The server sends `notifications/tools/list_changed` once, and clients that follow it read the new list. From a default session:

```json
{"enable": ["lookdev", "vfx"]}
```

```json
{
  "enabled": [
    "lookdev",
    "vfx"
  ],
  "disabled": [],
  "tools_before": 70,
  "tools_after": 84,
  "active_toolsets": [
    "core",
    "scene",
    "script",
    "editor",
    "lookdev",
    "vfx"
  ]
}
```

Any toolset can be turned off, `core` too (the `ci` profile has no `core`); the four always-listed tools stay listed whatever is off. An unknown toolset or profile name is refused with `invalid_params` and the known names. A call to a tool whose toolset is off answers:

```json
{
  "error": {
    "code": "toolset_disabled",
    "message": "create_shader_from_template belongs to the \"vfx\" toolset, which is off in this session.",
    "hint": "Call enable_toolsets with {\"enable\": [\"vfx\"]} first, then call create_shader_from_template again; or call it at once through call_tool {\"name\": \"create_shader_from_template\", \"arguments\": {...}}. find_tools finds tools by what they do.",
    "data": {
      "toolset": "vfx"
    }
  }
}
```

The toolsets a session has are kept only for that session: the next start uses the profile again.

## Finding tools: `find_tools`

`find_tools` searches every tool of the server, listed in the session or not. `query` is plain words about the task (`"make the enemy flash white when hit"`, `"paint tiles"`, `"export a pck"`) or a tool name or part of one (`"tilemap_"`, `"capture"`).

| Argument | Default | Meaning |
|---|---|---|
| `query` | (required) | Words about the task, or a tool name or part of one. |
| `toolset` | all | Search only this toolset. |
| `limit` | 8 | Most tools to return, 1 to 30. |
| `enable` | `false` | Turn on the toolsets of the returned tools that are off, in the same call. |
| `include_enabled` | `true` | Also return tools that are already listed. |
| `schema` | `false` | Add each tool's `input_schema` (the same JSON Schema `tools/list` shows). |

Result: `{tools: [{name, toolset, enabled, title, description, score, input_schema?}], total, enabled_now?, tools_before?, tools_after?, hint}`. `description` is the first sentence of the tool's description; `total` counts every match before `limit`; `enabled_now`, `tools_before` and `tools_after` come with `enable: true`; `hint` says how to load the tools that are off.

The ranking needs no model and no network. An exact name comes first, then names that start with the query. Each word of the query then counts by where it is found (name, title, first sentence, parameter names, toolset, the rest of the description) and by how rare it is among the tools; tools that match more of the words rank higher. Plurals and `-ing`/`-ed` forms match their stem, and a small table of domain synonyms matches related words (light, lighting and lamp; shader and material; particle, vfx and effect; anim and animation; test and assert; screenshot, capture and image; export and build; and a few dozen more). Words such as "how", "do", "I", "make" and "the" are dropped, so questions work. The shader and effect library tools are also found by the names of the templates and recipes they carry (`outline`, `hit_flash`, `explosion`, `rain`). A query of stop words only, or none, is refused with examples; words that match nothing return `{"tools": [], "total": 0}` and a hint to try `list_toolsets`.

## Calling any tool: `call_tool`

Some clients read the tool list once and do not follow `notifications/tools/list_changed`: a toolset turned on during the session is on, but its tools never show up in such a client. `call_tool {"name", "arguments"}` runs any tool of the server by name. When the tool's toolset is off, it is turned on first (with the same `list_changed` notification as `enable_toolsets`); then `arguments` are checked against the tool's input schema and the tool runs. The answer is exactly the tool's own: the same content, `structuredContent`, images and errors as a direct call, the same validation error for bad arguments. `find_tools` with `schema: true` gives the schema to fill in, so such a client can find and run a tool it never saw in `tools/list`.

`call_tool` goes through the server's own `tools/call` handler (the one the MCP SDK installs), so lookup, schema validation and error formatting are shared with direct calls, and no tool's handler is duplicated. A name that is not a tool answers `not_found` with the nearest names:

```json
{
  "error": {
    "code": "not_found",
    "message": "No tool named \"create_shaders_from_template\".",
    "hint": "Nearest names: create_shader_from_template, create_shader, list_shader_templates, create_vfx, assign_shader_material. find_tools {\"query\": \"<what you want to do>\"} searches every tool.",
    "data": {
      "nearest": [
        "create_shader_from_template",
        "create_shader",
        "list_shader_templates",
        "create_vfx",
        "assign_shader_material"
      ]
    }
  }
}
```

Bad arguments answer as a direct call would; the toolset is on by then:

```text
MCP error -32602: Input validation error: Invalid arguments for tool list_shader_templates: Invalid option: expected one of "3d"|"2d"|"post" at for
```

## Example: a default session that needs an outline shader

The session starts on `minimal`; nothing in it writes shaders. The client asks:

```json
{"query": "outline shader", "limit": 3}
```

```json
{
  "tools": [
    {
      "name": "list_shader_templates",
      "toolset": "vfx",
      "enabled": false,
      "title": "List shader templates",
      "description": "Lists the shader library: ready shaders for surfaces (triplanar, detail_blend, emissive_pulse, vertex_wind), stylized looks (toon, outline, fresnel_rim, matcap), effects (dissolve, hologram, force_field, energy_scroll, hit_flash, distortion, soft_particle_additive, ...), water, 2D sprites (outline_2d, flash_2d, dissolve_2d, wave_2d, shine_2d, palette_swap_2d, shadow_2d) and full-screen post effects.",
      "score": 19.81
    },
    {
      "name": "create_shader_from_template",
      "toolset": "vfx",
      "enabled": false,
      "title": "Create a shader from the library",
      "description": "Writes a library shader template into the project as a plain, commented .gdshader (default res://shaders/<template>.gdshader) that needs nothing from the addon at run time.",
      "score": 17.88
    },
    {
      "name": "create_shader",
      "toolset": "shader",
      "enabled": false,
      "title": "Create a shader file",
      "description": "Writes a new .gdshader file from content, or from a template: shader_type (spatial, canvas_item, particles, sky, fog; default spatial) and template (default blank).",
      "score": 17.28
    }
  ],
  "total": 50,
  "hint": "Tools marked enabled: false are not listed yet. Load them with enable_toolsets {\"enable\": [\"vfx\", \"shader\"]}, or repeat this call with \"enable\": true. If your tool list does not refresh, call a tool with call_tool {\"name\", \"arguments\"} (schema: true here gives its input schema)."
}
```

The library is what it wants. The same query with `"limit": 2, "enable": true` turns `vfx` on and answers `"enabled_now": ["vfx"], "tools_before": 70, "tools_after": 76`; the client gets `notifications/tools/list_changed` and its list now has the six `vfx` tools. It then calls `list_shader_templates {"query": "outline"}` (templates `edge_outline`, `outline` and `outline_2d`) and `create_shader_from_template {"template": "outline", "assign_to": {"node": "Player/Mesh"}}`.

A client that does not re-read its tool list does the same through `call_tool`, with no separate enable step:

```json
{"name": "list_shader_templates", "arguments": {"query": "outline"}}
```

```json
{"name": "create_shader_from_template", "arguments": {"template": "outline", "assign_to": {"node": "Player/Mesh"}}}
```

## Tools still in progress

Tools whose status is not `stable` are never listed, whatever the toolsets; `GODOT_MCP_MAX_INCLUDE_WIP=1` lists them too. See [docs/TOOLS.md](../TOOLS.md).
