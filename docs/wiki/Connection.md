# Connection

How the MCP server finds and talks to the Godot editor, and the `wait_for_editor` tool.

## The chain

```
MCP client <-- stdio --> godot-mcp-max server <-- WebSocket, 127.0.0.1 --> godot_mcp_max editor plugin
```

The editor plugin is the WebSocket server. It listens on `127.0.0.1` only, one port per open project. The MCP server is a client of it, and connects lazily: nothing happens until the first tool call that needs the editor.

## Finding the project

The server needs the project folder to find the editor. It looks, in this order, at:

1. `--project <dir>` on the command line,
2. the `GODOT_PROJECT` environment variable,
3. the working directory and each folder above it, up to the first one that contains `project.godot`.

A path to `project.godot` itself is accepted wherever a folder is. An explicit `--project` or `GODOT_PROJECT` that is not a Godot project is an error; it does not fall through to the next source.

## The endpoint file

When the editor opens the project, the plugin writes `<project>/.godot/mcp_max/endpoint.json` (written to a temp file, then renamed, so a reader never sees half a file). A real one from a test run:

```json
{
  "port": 6570,
  "pid": 37772,
  "token": "1cf49d2fac5d56b6fb20e256aa472500f487f2d2484e5e197feebbff5cec2d2b",
  "project_path": "/private/var/folders/cn/wkvj8rcd2j1_9twkyf4sp5240000gn/T/godot-mcp-max-docs-ED1Q/my_game",
  "godot_version": "4.7.2-stable",
  "plugin_version": "0.1.0",
  "protocol": 1,
  "executable": "/Applications/Godot.app/Contents/MacOS/Godot"
}
```

- `port`: by default the plugin tries 6570, then each port up to 6589. To pin a port, set the project setting `godot_mcp_max/port` (an integer; 0 means automatic). A pinned port that is busy is an error in the Godot output, not a silent fallback.
- `token`: 32 random bytes from Godot's `Crypto`, as 64 hex characters. A new token is made every time the plugin starts.
- `pid`: the editor's process id.
- `executable`: the editor's own executable (`OS.get_executable_path()`). The [headless and export tools](Headless.md#finding-godot) use it to find Godot when nothing more explicit is set. The hello handshake carries the same field.

The plugin removes the file when the editor closes normally or the plugin is disabled. If the editor crashes, the file stays behind; the server then reports `connection_refused` (see below) until an editor writes a new one. The `.godot/` folder is already ignored by version control.

The plugin does nothing when Godot runs only to import or export (`--import`, `--export-*`), so a command-line import while the editor is open does not overwrite the editor's endpoint file.

The server reads the endpoint file fresh on every connection attempt, so a restarted editor (new port, new token) is picked up on the next call.

## The handshake and the token

Any local process, and any web page, can open a WebSocket to `127.0.0.1`. The token keeps them out: the first frame on a connection must be

```json
{"type": "hello", "token": "<token from endpoint.json>", "client": "godot-mcp-max", "client_version": "0.1.0", "protocol": 1}
```

and the plugin answers `hello_ok` with its version, the Godot version, the project path and whether the editor is headless. A wrong token, a first frame that is not `hello`, or no `hello` within 3 seconds gets `hello_error` with code `unauthorized` and the connection is closed; a different protocol number gets `protocol_mismatch`. Nothing sent before a successful `hello` is ever executed. Tokens are compared in constant time. The plugin reads its version from `plugin.cfg`, and the server's version is the one in its `package.json`; when they differ, the server logs a warning on stderr after the handshake (the connection still works) and `godot-mcp-max doctor` reports it as a failure. `godot-mcp-max install <project> --force` puts the server's own addon into the project (see [Install](Install.md)).

Only processes that can read the endpoint file can read the token. On macOS and Linux the plugin makes the `.godot/mcp_max` folder private to the user running the editor (mode 0700) before writing into it, and the endpoint file owner-only (0600) before renaming it into place, so other users on the same machine cannot read the token. Godot 4.7 does not let the plugin read the HTTP headers of the WebSocket upgrade request, so it cannot refuse connections by their `Origin` header; the token is the control that keeps browser pages out.

## Liveness and timeouts

- Every request has a timeout, 30 seconds by default (`GODOT_MCP_MAX_TIMEOUT_MS` changes the default). A reply that arrives after its request timed out is ignored.
- The server pings the editor every 10 seconds. With no pong for 30 seconds it treats the connection as dead.
- When the connection drops (the editor quit, crashed or reloaded the plugin), every request still waiting fails at once with `disconnected`. The next call connects again.

## `wait_for_editor`

Toolset `core`, status `stable`. Runs in the server only; it sends no request to the editor beyond the handshake.

Waits until the editor accepts a connection and the handshake succeeds, trying every 500 ms. Returns at once if the server is already connected. Use it at the start of a session, after asking the user to open the editor, and after any tool reports that the editor disconnected.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `timeout_seconds` | number, 1 to 600 | 60 | How long to wait. |

Input schema as listed by `tools/list`:

```json
{
  "type": "object",
  "properties": {
    "timeout_seconds": {
      "default": 60,
      "description": "How long to wait, in seconds (1 to 600). Default 60.",
      "type": "number",
      "minimum": 1,
      "maximum": 600
    }
  },
  "$schema": "http://json-schema.org/draft-07/schema#"
}
```

### Result

The `hello_ok` fields plus `waited_seconds`.

Real example: `wait_for_editor` called with `{"timeout_seconds": 60}` while no editor was running; the editor was started two seconds later. The `structuredContent` (the text block carries the same JSON):

```json
{
  "protocol": 1,
  "plugin_version": "0.1.0",
  "godot_version": "4.7.2-stable",
  "project_path": "/private/var/folders/cn/wkvj8rcd2j1_9twkyf4sp5240000gn/T/godot-mcp-max-docs-ED1Q/my_game",
  "headless": true,
  "waited_seconds": 3
}
```

### Errors

On timeout the tool returns `isError: true` with code `timeout`, and the message names the last reason seen. The text block of a real result, with no editor open:

```json
{
  "error": {
    "code": "timeout",
    "message": "The Godot editor was not reachable within 2 s. Last reason (endpoint_missing): The endpoint file /private/var/folders/cn/wkvj8rcd2j1_9twkyf4sp5240000gn/T/godot-mcp-max-docs-ED1Q/my_game/.godot/mcp_max/endpoint.json does not exist: the Godot editor is not open on this project, or the godot_mcp_max plugin is not enabled.",
    "hint": "Open the project in the Godot editor and enable the plugin under Project > Project Settings > Plugins, then call wait_for_editor.",
    "data": {
      "last_error": {
        "code": "endpoint_missing",
        "message": "The endpoint file /private/var/folders/cn/wkvj8rcd2j1_9twkyf4sp5240000gn/T/godot-mcp-max-docs-ED1Q/my_game/.godot/mcp_max/endpoint.json does not exist: the Godot editor is not open on this project, or the godot_mcp_max plugin is not enabled."
      }
    }
  }
}
```

Each reason and its fix:

| Last reason | What it means | Fix |
|---|---|---|
| `project_not_found` | `--project` / `GODOT_PROJECT` is not a Godot project, or no `project.godot` was found above the working directory. | Pass the project folder with `--project`, set `GODOT_PROJECT`, or start the server inside the project. |
| `endpoint_missing` | `.godot/mcp_max/endpoint.json` does not exist: the editor is not open on this project, or the plugin is not enabled. | Open the project in the editor; enable the plugin in Project > Project Settings > Plugins. |
| `endpoint_invalid` | The endpoint file is not valid JSON or lacks fields. | Restart the editor so the plugin writes a fresh file. |
| `connection_refused` | The endpoint file is stale: the editor that wrote it is gone (usually after a crash). | Open the project in the editor again. |
| `unauthorized` | The editor refused the token. The endpoint file belongs to another editor run. | Reopen the editor, then retry. |
| `protocol_mismatch` | The server and the plugin speak different protocol versions. | Install matching versions of the server and the addon. |
| `handshake_failed` | The editor accepted the TCP connection but did not finish the handshake in time (frozen or very busy). | Wait, then retry. |

Real error texts for the other common reasons:

`project_not_found` (server started with `--project /nonexistent/game`):

```json
{
  "error": {
    "code": "timeout",
    "message": "The Godot editor was not reachable within 2 s. Last reason (project_not_found): --project points to /nonexistent/game, which is not a Godot project (no project.godot there).",
    "hint": "Pass the folder that contains project.godot, or the path to project.godot itself.",
    "data": {
      "last_error": {
        "code": "project_not_found",
        "message": "--project points to /nonexistent/game, which is not a Godot project (no project.godot there)."
      }
    }
  }
}
```

`connection_refused` (an endpoint file left behind by an editor that is gone):

```json
{
  "error": {
    "code": "timeout",
    "message": "The Godot editor was not reachable within 2 s. Last reason (connection_refused): Connection refused at ws://127.0.0.1:6599. The endpoint file /private/var/folders/cn/wkvj8rcd2j1_9twkyf4sp5240000gn/T/godot-mcp-max-docs-ED1Q/my_game/.godot/mcp_max/endpoint.json is stale: the editor that wrote it (pid 99999) is no longer listening.",
    "hint": "Open the project in the Godot editor again (the plugin rewrites the file on start), then call wait_for_editor.",
    "data": {
      "last_error": {
        "code": "connection_refused",
        "message": "Connection refused at ws://127.0.0.1:6599. The endpoint file /private/var/folders/cn/wkvj8rcd2j1_9twkyf4sp5240000gn/T/godot-mcp-max-docs-ED1Q/my_game/.godot/mcp_max/endpoint.json is stale: the editor that wrote it (pid 99999) is no longer listening."
      }
    }
  }
}
```

`unauthorized` (the token in the endpoint file did not match the running editor):

```json
{
  "error": {
    "code": "timeout",
    "message": "The Godot editor was not reachable within 2 s. Last reason (unauthorized): The editor refused the connection: Invalid token.",
    "hint": "The token did not match. The endpoint file may be from an older editor run; reopen the editor and retry.",
    "data": {
      "last_error": {
        "code": "unauthorized",
        "message": "The editor refused the connection: Invalid token."
      }
    }
  }
}
```

Other tools report the same problems directly, with the codes above (without the `timeout` wrapper), plus `disconnected` when the editor goes away during a call and `timeout` when a single request takes longer than its timeout.
