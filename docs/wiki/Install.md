# Install

godot-mcp-max has two parts: an editor addon (`addons/godot_mcp_max`) that runs inside the Godot editor, and an MCP server (Node.js) that an MCP client starts over stdio. The server's `install` command puts the addon into a project; `doctor` checks the whole chain.

Requirements: Godot 4.5 or newer, Node.js 22 or newer. Optional: Godot's export templates (only `export_project` and `export_patch_pck` need them) and GUT in `res://addons/gut` (only `run_gut_tests` needs it).

## Getting the server

From npm (once published):

```sh
npx -y godot-mcp-max --version
```

From a clone of the repository:

```sh
cd server
npm ci
npm run build        # compiles to dist/ and copies the addon into server/addons/
node dist/index.js --version
```

In the commands below, `godot-mcp-max` stands for either `npx -y godot-mcp-max` or `node <clone>/server/dist/index.js`.

## install

```sh
godot-mcp-max install <project> [--force] [--no-enable]
```

`<project>` is the project folder or its `project.godot`. What it does, in order:

1. Checks that the folder is a Godot 4 project (`project.godot` with `config_version=5`).
2. Plans the edit of `project.godot`: the plugin in `[editor_plugins] enabled` and the game bridge autoload `GodotMcpMaxBridge` in `[autoload]`, as the editor does when the plugin is turned on in Project > Project Settings > Plugins.
3. Refuses when an editor has the project open and `project.godot` needs that edit: the editor would write its own copy of the file back over it. Close the editor, or pass `--force`. An editor is found by the plugin's endpoint file (`.godot/mcp_max/endpoint.json`, when its process is alive) and by the process list (a Godot started with `--path <project>` and `-e`, or with the project's `project.godot`).
4. Copies the addon into `addons/godot_mcp_max`. An addon of the same version is left as it is (`--force` replaces it). An addon of another version is refused without `--force`.
5. Writes `project.godot`, changing only the lines it adds: no other line, comment, order, line ending or final newline changes. It never re-saves the file through Godot.
6. Prints the client configuration.

`--no-enable` copies the addon and leaves `project.godot` alone.

A first install, from a real run:

```text
Copied the addon 0.1.0 to /home/me/games/my-game/addons/godot_mcp_max.
Enabled the plugin in project.godot:
  [editor_plugins] enabled: added "res://addons/godot_mcp_max/plugin.cfg"
  [autoload] GodotMcpMaxBridge="*res://addons/godot_mcp_max/runtime/game_bridge.gd"
Open the project in the Godot editor (4.5 or newer); the Output panel shows "[godot-mcp-max] Listening on ...".

MCP client configuration (stdio). As JSON, the form most clients accept:

{
  "mcpServers": {
    "godot": {
      "command": "node",
      "args": [
        "/home/me/godot-mcp-max/server/dist/index.js",
        "--project",
        "/home/me/games/my-game"
      ]
    }
  }
}

As a plain command line:

  node /home/me/godot-mcp-max/server/dist/index.js --project /home/me/games/my-game

Sessions start with the minimal profile (the core, scene, script and editor toolsets); find_tools finds
and loads the other tools when they are needed. To list more from the start, add "--profile" and one of
2d, 3d, ci or full to the arguments (godot-mcp-max --help lists the options).
```

The edit it made to `project.godot` (the project already had an `[autoload]` section and no `[editor_plugins]`; the new section goes in name order, as Godot writes them):

```diff
 Game="*res://game.gd"
 Settings="res://settings.gd"
+GodotMcpMaxBridge="*res://addons/godot_mcp_max/runtime/game_bridge.gd"
 
 [display]
@@
 window/stretch/aspect="expand"
 
 
+[editor_plugins]
+
+enabled=PackedStringArray("res://addons/godot_mcp_max/plugin.cfg")
+
 [fixture]
```

Run again, it changes nothing:

```text
The addon 0.1.0 is already in /home/me/games/my-game/addons/godot_mcp_max; left as it is.
The plugin is already enabled in project.godot.
```

When the server runs from `npx`, the configuration it prints uses `npx -y godot-mcp-max` as the command instead of `node <path>`.

Exit code 0 when installed (or already installed), 1 with `install refused: <reason>` on stderr otherwise.

## doctor

```sh
godot-mcp-max doctor [--project <dir>] [--godot <path>]
```

Checks, one line each, with a fix for each problem. `fail` makes the exit code 1; `warn` does not.

| Check | ok | warn | fail |
|---|---|---|---|
| `node` | Node.js 22 or newer | | older |
| `server` | the server's version and the toolsets a session starts with (the default profile, or `GODOT_MCP_MAX_PROFILE` / `GODOT_MCP_MAX_TOOLSETS`) | | the environment names a profile the server would refuse |
| `project` | the project found (`--project`, `GODOT_PROJECT`, or the folders above the working directory) | none found and none asked for (the project checks are skipped) | the project asked for is not a Godot project |
| `godot` | Godot 4.5 or newer found (`--godot`, `GODOT_BIN`, `GODOT`, the open editor's executable, `PATH`, the usual install places) | | not found, not runnable, or older than 4.5 |
| `templates` | export templates for that Godot version | missing | |
| `addon` | the addon, the same version as the server | | missing, or another version |
| `plugin` | enabled in `project.godot` | | not enabled |
| `bridge` | the game bridge autoload is registered | not registered (the runtime, input and testing tools cannot reach a game) | |
| `gut` | GUT in `res://addons/gut` | missing | |
| `editor` | an editor answers the handshake with the same plugin version | no editor open (no endpoint file, or its process has ended) | the handshake fails, or the plugin has another version |

Before `install`, on a project without the addon (exit code 1):

```text
ok    node      Node.js 26.13.1.
ok    server    godot-mcp-max 0.1.0; sessions start with the minimal profile (the default; find_tools loads the other tools, --profile full lists them all).
ok    project   Project /home/me/games/my-game.
ok    godot     Godot 4.7.2-stable at /opt/homebrew/bin/godot (path).
warn  templates No export templates in ~/Library/Application Support/Godot/export_templates/4.7.2.stable (only export_project and export_patch_pck need them).
                -> Install the export templates for Godot 4.7.2-stable: in the editor, Editor > Manage Export Templates > Download and Install; or download the .tpz from https://godotengine.org/download/archive/4.7.2-stable/ and unpack its templates folder into 4.7.2.stable under the export_templates folder.
fail  addon     The addon is not in /home/me/games/my-game/addons/godot_mcp_max.
                -> Run godot-mcp-max install /home/me/games/my-game.
fail  plugin    The plugin is not enabled in project.godot.
                -> Run godot-mcp-max install /home/me/games/my-game (with the editor closed), or enable Godot MCP Max in Project > Project Settings > Plugins.
warn  bridge    The game bridge autoload GodotMcpMaxBridge is not registered: the runtime, input and testing tools cannot reach a running game.
                -> Run godot-mcp-max install /home/me/games/my-game, or call the reload_plugin tool once with the editor open.
warn  gut       GUT is not installed (optional; only run_gut_tests needs it).
                -> Install GUT into res://addons/gut from the Asset Library or https://github.com/bitwes/Gut/releases.
warn  editor    No editor is running the plugin for this project (no endpoint file).
                -> Open the project in the Godot editor with the plugin enabled; the tools that need an editor wait for it.
```

After `install`, with an editor open on the project (exit code 0; this editor ran headless, as in the test suite):

```text
ok    node      Node.js 26.13.1.
ok    server    godot-mcp-max 0.1.0; sessions start with the minimal profile (the default; find_tools loads the other tools, --profile full lists them all).
ok    project   Project /home/me/games/my-game.
ok    godot     Godot 4.7.2-stable at /Applications/Godot.app/Contents/MacOS/Godot (endpoint).
warn  templates No export templates in ~/Library/Application Support/Godot/export_templates/4.7.2.stable (only export_project and export_patch_pck need them).
                -> Install the export templates for Godot 4.7.2-stable: in the editor, Editor > Manage Export Templates > Download and Install; or download the .tpz from https://godotengine.org/download/archive/4.7.2-stable/ and unpack its templates folder into 4.7.2.stable under the export_templates folder.
ok    addon     Addon 0.1.0 in /home/me/games/my-game/addons/godot_mcp_max, the same version as the server.
ok    plugin    The plugin is enabled in project.godot.
ok    bridge    The game bridge autoload is registered ("*res://addons/godot_mcp_max/runtime/game_bridge.gd").
warn  gut       GUT is not installed (optional; only run_gut_tests needs it).
                -> Install GUT into res://addons/gut from the Asset Library or https://github.com/bitwes/Gut/releases.
ok    editor    The editor answers (Godot 4.7.2-stable, plugin 0.1.0, headless, pid 33787).
```

## Connecting a client

Every MCP client that runs stdio servers takes a command, its arguments and optionally environment variables; the JSON that `install` prints (`mcpServers` → a server name → `command` and `args`) is the form most clients read. Put it in the client's MCP configuration, or enter the same command and arguments in its settings.

Without `--profile` a session starts on `minimal` (70 tools in `core`, `scene`, `script` and `editor`, `find_tools` and `call_tool` among them); the client finds and loads the other tools with `find_tools` when it needs them. A profile that fits the game lists more from the start. Useful arguments (all optional; see [Toolsets](Toolsets.md) for profiles, `find_tools` and `call_tool`):

```json
{
  "mcpServers": {
    "godot": {
      "command": "npx",
      "args": ["-y", "godot-mcp-max", "--project", "/home/me/games/my-game", "--profile", "2d"]
    }
  }
}
```

The same through environment variables, for clients that set them per server:

```json
{
  "mcpServers": {
    "godot": {
      "command": "npx",
      "args": ["-y", "godot-mcp-max"],
      "env": { "GODOT_PROJECT": "/home/me/games/my-game", "GODOT_MCP_MAX_PROFILE": "2d" }
    }
  }
}
```

Without `--project` the server looks for `project.godot` in the folders above its working directory. Then open the project in the editor; the first tool call waits for it (see [Connection](Connection.md)).

## Updating

Install the new server version, then run `install <project> --force` with the editor closed: it replaces the addon with the server's version. The server logs a warning when the plugin in the editor has another version than itself, and `doctor` reports it as a failure.

## Removing

Turn the plugin off in Project > Project Settings > Plugins (the editor then removes the `GodotMcpMaxBridge` autoload too), close the editor and delete `addons/godot_mcp_max`.
