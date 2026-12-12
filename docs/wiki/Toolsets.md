# Toolsets and profiles

The 208 tools are grouped into 22 toolsets. A client that sees every tool reads about 100,000 tokens of tool descriptions and schemas before the first message; most work needs a fraction of them. A **profile** picks the toolsets a session starts with, and two always-listed tools change them during the session.

## The toolsets

| Toolset | Tools | What it covers | Profiles |
|---|---|---|---|
| `core` | 15 | Connection, project info and settings, files, autoloads, the input map, and these toolset switches. | minimal, 2d, 3d, full |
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

`list_toolsets` and `enable_toolsets` belong to `core` but are listed in every session, whatever the profile or `--toolsets` say.

## Profiles

| Profile | Toolsets | Tools | Listing size |
|---|---|---|---|
| `minimal` | `core`, `scene`, `script`, `editor` | 68 | 87,732 bytes, about 22,000 tokens |
| `2d` | minimal + `runtime`, `input`, `animation`, `physics`, `tilemap`, `ui`, `vfx` | 139 | 260,338 bytes, about 65,000 tokens |
| `3d` | minimal + `runtime`, `input`, `animation`, `physics`, `visual`, `shader`, `lookdev`, `vfx` | 151 | 289,892 bytes, about 72,000 tokens |
| `ci` | `headless`, `export`, `testing`, `analysis` (plus the two always-listed tools) | 21 | 37,822 bytes, about 9,500 tokens |
| `full` | every toolset (the default) | 208 | 406,963 bytes, about 102,000 tokens |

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
- No profile and no toolsets: `full`.

## Changing toolsets during a session

`list_toolsets` returns the session's profile, every toolset with its purpose, tool count and whether it is on, the profiles, and the counts of enabled and total tools.

`enable_toolsets` turns toolsets on (`enable`), off (`disable`), or switches to a profile (`profile`, applied first; `enable` and `disable` then change it). The server sends `notifications/tools/list_changed` once, and clients that follow it read the new list. From a session started with `--profile minimal`:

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
  "tools_before": 68,
  "tools_after": 82,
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

Any toolset can be turned off, `core` too (the `ci` profile has no `core`); the two toolset tools stay listed whatever is off. An unknown toolset or profile name is refused with `invalid_params` and the known names. A client that does not follow `list_changed` can still call a tool it learned about before; a tool whose toolset is off answers:

```json
{
  "error": {
    "code": "toolset_disabled",
    "message": "run_headless_script belongs to the \"headless\" toolset, which is off in this session.",
    "hint": "Call enable_toolsets with {\"enable\": [\"headless\"]} first, then call run_headless_script again.",
    "data": {
      "toolset": "headless"
    }
  }
}
```

The toolsets a session has are kept only for that session: the next start uses the profile again.

## Tools still in progress

Tools whose status is not `stable` are never listed, whatever the toolsets; `GODOT_MCP_MAX_INCLUDE_WIP=1` lists them too. See [docs/TOOLS.md](../TOOLS.md).
