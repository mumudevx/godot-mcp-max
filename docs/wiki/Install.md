# Install

godot-mcp-max has two parts: an editor addon (`addons/godot_mcp_max`) that runs inside the Godot editor, and an MCP server (Node.js) that an MCP client starts over stdio. The server's `install` command puts the addon into a project; `doctor` checks the whole chain.

Requirements: Godot 4.5 or newer, Node.js 22 or newer. Optional: Godot's export templates (only `export_project` and `export_patch_pck` need them) and GUT in `res://addons/gut` (only `run_gut_tests` needs it). A few features need Godot 4.6 or 4.7; see [Godot versions](#godot-versions).

## Godot versions

The addon runs on Godot 4.5, 4.6 and 4.7; the test suites run on 4.5-stable, 4.6-stable and 4.7.2-stable. Where a feature needs a newer engine, the tool says so: it refuses with `unsupported_version` (with the version it needs in `data`), or it gives a documented fallback (a `null` field or a `note`). Nothing is left out silently. Everything not in this table works the same on all three versions.

| Tool | Feature | Needs | Below that |
|---|---|---|---|
| [`setup_ik_modifier`](Animation.md#setup_ik_modifier) | types `two_bone`, `fabrik`, `ccdik`, `jacobian`, `spline` | 4.6 | `unsupported_version` (the classes came with 4.6), with the types this Godot has |
| [`setup_ik_modifier`](Animation.md#setup_ik_modifier) | type `aim` | 4.6 | `unsupported_version`: Godot 4.5's AimModifier3D aims only at bones, not at a node |
| [`create_animation_tree`](Animation.md#create_animation_tree), [`add_state_machine_state`](Animation.md#add_state_machine_state) | a blend space point's `name` | 4.7 | `unsupported_version`; points without `name` work |
| [`connect_signal`](Node.md#connect_signal) | `binds` together with `unbinds` | 4.6 | `unsupported_version`: Godot 4.5 scenes keep only one of them, so the binds would be lost on save; either alone works |
| [`show_editor_dock`](Editor.md#show_editor_dock) | docks and bottom panels | 4.6 | `unsupported_version`; main screens work |
| [`get_unsaved_state`](Editor.md#get_unsaved_state), [`save_all`](Editor.md#save_all) | script editor buffers | 4.7 | `scripts` is `null` with a `note`; `save_all` saves scenes and says scripts were not checked |
| [`get_open_scripts`](Script.md#get_open_scripts), [`read_script`](Script.md#read_script) | unsaved state of an open script | 4.7 | `unsaved` / `unsaved_in_editor` is `null` for open scripts |
| [`close_script`](Script.md#close_script), [`reload_open_scripts`](Script.md#reload_open_scripts) | the whole tool | 4.7 | `unsupported_version` |
| [`edit_script`](Script.md#edit_script), [`create_script`](Script.md#create_script) | writing a script that is open in the script editor | 4.7 | `unsupported_version` (the editor cannot tell whether the tab has unsaved edits); scripts that are not open are written as usual |
| [`reload_project`](Editor.md#reload_project) | reloading open script tabs | 4.7 | scenes reload; the result has a `note` that script tabs were not reloaded |
| [`add_virtual_joystick`](UI.md#add_virtual_joystick) | `implementation: "builtin"` (the engine's VirtualJoystick node) | 4.7 | `auto` picks the script joystick; `builtin` is refused with `unsupported_version` |
| [`play_scene`](Scene.md#play_scene) | headless games from the Godot.app bundle on macOS | 4.6 | `unsupported_version` when the game would run with `--headless` from an executable inside a `.app` bundle: Godot 4.5 starts such a game through Launch Services, which never reports it as started. Use 4.6+, an executable outside the bundle, or run arguments without `--headless`. |

Differences that need no action, because the addon handles them:

- Godot 4.5 and 4.6 have no `EditorInterface.get_unsaved_scenes()`. Unsaved scene state is read from the scene tabs (the editor marks a tab with unsaved changes with `(*)`).
- Godot 4.5 has no `EditorSettings.get_shortcut()`. `set_editor_camera` (projection switch, focus on the origin) and `clear_output` (the Output panel's clear button) find the editor's own menu items by their shortcut names instead.
- Godot 4.5's `JSON.stringify()` writes tiny floats such as 1e-300 as `0.0` and infinities as `inf`; the addon writes its JSON itself (shortest round-trip numbers, `null` for non-finite values).
- Godot 4.5 strings can hold U+0000; the addon escapes it as `\u0000`. Godot 4.6 and later turn it into U+FFFD.
- Error columns from the GDScript language server differ before Godot 4.7 for some errors (the start of the statement instead of the faulty expression).
- Godot 4.5 on macOS often crashes while it writes its class reference with descriptions (`--dump-extension-api-with-docs`): generating the docs creates and deletes the iOS export platform, whose device poll thread then calls into the deleted object. There `get_class_reference` dumps the API without descriptions and takes the descriptions from the editor's help cache (`editor_doc_cache-4.5.res` in the editor's cache folder); the text is the same.

## Getting the server

From a release (the tarball attached to each [GitHub release](https://github.com/mumudevx/godot-mcp-max/releases); change the version in the address, twice, for another release):

```sh
npx -y https://github.com/mumudevx/godot-mcp-max/releases/download/v0.1.0/godot-mcp-max-0.1.0.tgz --version
```

From a clone of the repository:

```sh
cd server
npm ci
npm run build        # compiles to dist/ and copies the addon into server/addons/
node dist/index.js --version
```

In the commands below, `godot-mcp-max` stands for either `npx -y https://github.com/mumudevx/godot-mcp-max/releases/download/v0.1.0/godot-mcp-max-0.1.0.tgz` or `node <clone>/server/dist/index.js`.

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

When the server runs from `npx`, the configuration it prints uses `npx -y <the release tarball's address for the running version>` as the command instead of `node <path>`.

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
      "args": ["-y", "https://github.com/mumudevx/godot-mcp-max/releases/download/v0.1.0/godot-mcp-max-0.1.0.tgz", "--project", "/home/me/games/my-game", "--profile", "2d"]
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
      "args": ["-y", "https://github.com/mumudevx/godot-mcp-max/releases/download/v0.1.0/godot-mcp-max-0.1.0.tgz"],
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
