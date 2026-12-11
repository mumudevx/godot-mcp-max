# godot-mcp-max

An [MCP](https://modelcontextprotocol.io) server for the Godot 4 editor. It lets an MCP client inspect and, in later milestones, build, run and test a Godot project through the live editor.

It has two parts:

- **`addons/godot_mcp_max/`**: a Godot editor plugin (GDScript). It runs a WebSocket server on `127.0.0.1` inside the editor, protected by a per-session token, and executes requests.
- **`server/`**: the MCP server (TypeScript, Node.js). MCP clients start it over stdio; it finds the open editor through a file the plugin writes into the project and forwards tool calls to it.

## Status

Milestones M0 (foundation), M1a (project read tools), M1b (project write tools) and M1c (scene tools). Twenty-one tools are available. In the `core` toolset:

| Tool | What it does |
|---|---|
| `wait_for_editor` | Waits until the editor for the project is open and reachable; returns its versions and project path. |
| `get_project_info` | Returns the project's name, version, Godot version, main scene, features, display settings, autoloads and enabled plugins. |
| `get_filesystem_tree` | Lists folders and files as a tree, with the resource type of each file. |
| `search_files` | Finds files by path: substring, glob or fuzzy, filtered by resource type or extension. |
| `search_in_files` | Finds text or a regular expression in project files, with line, column and context. |
| `get_project_settings` | Reads project settings with their types and engine defaults. |
| `uid_to_project_path` | Resolves a `uid://` to its `res://` path. |
| `project_path_to_uid` | Returns the `uid://` of a file. |
| `set_project_setting` | Changes or resets one project setting; saved to `project.godot` and shown in the editor without a restart. |
| `add_autoload` | Registers a script or scene as an autoload; the editor and scripts see it without a restart. |
| `remove_autoload` | Removes an autoload. |

In the `scene` toolset:

| Tool | What it does |
|---|---|
| `get_scene_tree` | Returns the node tree of an open scene, including unsaved changes. |
| `get_scene_file_content` | Returns the text of a `.tscn` file as it is on disk. |
| `get_scene_exports` | Lists the `@export` variables of every scripted node in a scene file, with values and defaults. |
| `create_scene` | Creates and saves a new scene or inherited scene, and opens it. |
| `open_scene` | Opens a scene in the editor, or switches to its tab. |
| `save_scene` | Saves an open scene, or saves it under a new path. |
| `add_scene_instance` | Adds an instance of a scene file to the edited scene, as one undo step. |
| `delete_scene` | Deletes a scene file, by default to the system trash; refuses the main scene and scenes others depend on unless forced. |
| `play_scene` | Runs the main, the current or a given scene from the editor and reports how the game started. |
| `stop_scene` | Stops the game started from the editor. |

Values that are not plain JSON (vectors, colors, resources, nodes) use a documented [value encoding](docs/wiki/Values.md), in results and in the values tools accept.

The full plan is in [docs/PLAN.md](docs/PLAN.md); the per-tool tracker is [docs/TOOLS.md](docs/TOOLS.md). Tool documentation lives in [docs/wiki](docs/wiki/Home.md).

## Requirements

- Godot 4.5 or newer (developed and tested on 4.7.2 stable, standard build).
- Node.js 22 or newer.

## Install

### 1. The editor plugin

Copy `addons/godot_mcp_max` into your project's `addons/` folder, open the project in Godot, and enable **Godot MCP Max** under Project > Project Settings > Plugins.

On start the Godot output shows a line like:

```
[godot-mcp-max] Listening on 127.0.0.1:6570 (plugin 0.1.0).
```

and the plugin writes `<project>/.godot/mcp_max/endpoint.json` with the port and token. The port is chosen automatically from 6570 to 6589; set the project setting `godot_mcp_max/port` (integer) to pin one.

### 2. The MCP server

```sh
cd server
npm install
npm run build
```

Register it with your MCP client as a stdio server. Most clients take a JSON entry like this:

```json
{
  "mcpServers": {
    "godot": {
      "command": "node",
      "args": ["/absolute/path/to/godot-mcp-max/server/dist/index.js", "--project", "/absolute/path/to/your/game"]
    }
  }
}
```

`--project` may be left out if the client starts the server inside the project folder (the server walks up to the first folder with a `project.godot`), or if `GODOT_PROJECT` is set.

### Server options

| Option / variable | Meaning |
|---|---|
| `--project <dir>` / `GODOT_PROJECT` | Project folder, or the path to its `project.godot`. |
| `--toolsets a,b` / `GODOT_MCP_MAX_TOOLSETS` | Register only these toolsets. Default: all. |
| `GODOT_MCP_MAX_INCLUDE_WIP=1` | Also register tools that are still in progress. |
| `GODOT_MCP_MAX_TIMEOUT_MS` | Default timeout for one editor request (30000). |

The server writes nothing but MCP messages to stdout; diagnostics go to stderr.

## How it connects

See [docs/wiki/Connection.md](docs/wiki/Connection.md) for project discovery, the endpoint file, the token handshake, timeouts and every connection error with its fix.

## Development

Layout:

```
addons/godot_mcp_max/      editor plugin
server/src/                MCP server
server/test/unit/          unit tests against an in-process fake editor
server/test/integration/   tests against a real headless Godot editor
server/test/e2e/           an MCP client over stdio against the built server and a real editor
test/fixtures/project/     the Godot project the tests use
test/fixtures/scenes/      scenes and scripts the scene tests add to it
docs/                      analysis, plan, tool tracker, wiki
```

### Running the tests

All commands run in `server/`.

```sh
npm test                   # unit tests, no Godot needed
npm run test:integration   # starts real headless Godot editors
npm run test:e2e           # builds the server, then runs MCP over stdio against a real editor
npm run typecheck          # TypeScript, sources and tests
```

The integration and e2e suites need Godot. They use `godot` from `PATH`, or the executable named by `GODOT_BIN`:

```sh
GODOT_BIN=/path/to/Godot npm run test:integration
```

Each test file copies `test/fixtures/project` and the addon to a fresh temp folder, imports it once with `godot --headless --import`, and starts `godot --headless --editor` with `GODOT_MCP_MAX_TEST=1` (which enables test-only `internal.*` methods in the plugin). No windowed editor is opened. Editors are stopped by process id; a Godot process or temp project left behind after a run fails the suite.

Games started by the scene tests run with `--headless` (the test project sets `editor/run/main_run_args`), so no game window opens either; they are stopped by process id too. The `delete_scene` test that uses the real system trash runs only on macOS and removes its file from `~/.Trash` afterwards.

The integration suite also runs the GDScript analyzer over the addon with every warning, including the static-typing ones, treated as an error.
