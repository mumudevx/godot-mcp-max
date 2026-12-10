# M0 spec: foundation

Scope: everything needed to call one tool from a real MCP client through to a live Godot editor and back, with tests at every layer. Two tools ship: `wait_for_editor` and `get_project_info`.

Out of scope for M0: value parser for Godot types, UndoRedo helpers, game autoload and debugger channel, screenshots. Do not build them yet.

## 1. Layout

```
addons/godot_mcp_max/
  plugin.cfg
  plugin.gd                  EditorPlugin: starts and stops everything below
  transport/ws_server.gd     TCPServer + WebSocketPeer.accept_stream, auth, framing
  transport/endpoint_file.gd write and remove .godot/mcp_max/endpoint.json
  core/command_router.gd     method name -> Callable, dispatch, error wrapping
  core/errors.gd             error constructors
  core/json_safe.gd          JSON encoding that is always valid JSON
  core/log_buffer.gd         Logger subclass with a ring buffer
  commands/project_commands.gd
  commands/internal_commands.gd   test-support methods, see section 5
server/
  package.json  tsconfig.json  vitest.config.ts
  src/index.ts               CLI entry (bin: godot-mcp-max)
  src/server.ts              builds the McpServer from the manifest
  src/config.ts              args and env
  src/bridge/discovery.ts    find the project and read the endpoint file
  src/bridge/editor-client.ts  WebSocket client, hello, request/response, timeouts, reconnect
  src/tools/manifest.ts      tool definition type, registry, status and toolset filtering
  src/tools/connection.ts    wait_for_editor
  src/tools/project.ts       get_project_info
  test/helpers/godot.ts      start and stop a real editor on a temp copy of the fixture
  test/helpers/fake-editor.ts  in-process WebSocket server speaking the protocol
  test/unit/  test/integration/  test/e2e/
test/fixtures/project/       minimal Godot project, plugin enabled
docs/wiki/                   Home.md, Connection.md, Project.md
README.md  .gitignore
```

## 2. Wire protocol (editor plugin is the server)

Text frames, one JSON object per frame, UTF-8.

Handshake. The client's first frame must be:

```json
{"type": "hello", "token": "<token from endpoint file>", "client": "godot-mcp-max", "client_version": "0.1.0", "protocol": 1}
```

Reply on success:

```json
{"type": "hello_ok", "protocol": 1, "plugin_version": "0.1.0", "godot_version": "4.7.2-stable", "project_path": "/abs/path", "headless": false}
```

On a wrong token, a wrong protocol number, a first frame that is not `hello`, or no `hello` within 3 seconds: send `{"type": "hello_error", "code": "unauthorized" | "protocol_mismatch", "message": "..."}` where possible, then close. No request is ever dispatched on an unauthenticated connection. Compare tokens in constant time.

If Godot exposes the request headers of an accepted WebSocket, also refuse any connection that carries an `Origin` header. If it does not, say so in the final report; the token is the required control.

Requests and responses:

```json
{"id": 7, "method": "get_project_info", "params": {}}
{"id": 7, "ok": true, "result": {}}
{"id": 7, "ok": false, "error": {"code": "invalid_params", "message": "...", "hint": "...", "data": {}}}
```

Error codes (strings): `invalid_params`, `unknown_method`, `not_found`, `internal`, `timeout`, `unsupported_version`, `editor_busy`, `game_not_running`. `hint` and `data` are optional. A handler that throws or returns something that is not a Dictionary must produce `internal`, never a dropped request.

Malformed JSON or a frame without `id`/`method` gets `{"id": null, "ok": false, "error": {"code": "invalid_params", ...}}` and the connection stays open.

Handlers may be coroutines (`await`). Several requests may be in flight on one connection and several clients may be connected at once.

JSON safety: Godot's `JSON.stringify` was observed to emit raw control characters (for example ESC from ANSI log lines), which Node's `JSON.parse` rejects. First confirm this with a test, then make `json_safe.gd` guarantee valid JSON for any string content, including all characters below U+0020, U+007F, and lone surrogates if they can occur. Non-finite floats (`inf`, `nan`) must not produce invalid JSON either.

## 3. Endpoint and port

- Listen on `127.0.0.1` only.
- Port: project setting `godot_mcp_max/port` (int, default 0 = automatic). Automatic means try 6570, then up to 6589. A fixed port that is busy is an error printed to the Godot output, not a silent fallback.
- On start, write `<project>/.godot/mcp_max/endpoint.json`:

```json
{"port": 6570, "pid": 12345, "token": "<64 hex chars>", "project_path": "/abs/path", "godot_version": "4.7.2-stable", "plugin_version": "0.1.0", "protocol": 1}
```

- Token: 32 random bytes from `Crypto`, hex. New token on every plugin start.
- Write the file atomically (write a temp file, then rename). Remove it in `_exit_tree`.
- The plugin must do nothing when the editor is started only to import or export (`--import`, `--export-*`) and must not start in a running game.

## 4. Node server

- Package `godot-mcp-max`, ESM, TypeScript strict, Node >= 22. Dependencies: `@modelcontextprotocol/sdk` (1.32.x), `zod`, `ws`. Dev: `typescript`, `vitest`, `@types/node`, `@types/ws`. No other runtime dependencies.
- stdio transport. Nothing but MCP traffic on stdout; diagnostics go to stderr.
- Project discovery order: `--project <dir>`, env `GODOT_PROJECT`, then walk up from the working directory to the first folder containing `project.godot`. A path to `project.godot` itself is accepted.
- `EditorClient`:
  - Connects lazily on first use. Reads the endpoint file fresh on every connection attempt.
  - Clear, distinct errors for: project not found, endpoint file missing (editor not open or plugin not enabled), connection refused (stale endpoint file), unauthorized, protocol mismatch.
  - Per-request timeout, default 30 s, overridable per call. A timed-out request rejects and its late reply is ignored.
  - When the socket drops, all pending requests reject at once with an error that says the editor disconnected. The next call reconnects.
  - Sends a WebSocket ping every 10 s; no pong for 30 s means the connection is dead.
- Tool manifest. Each tool is defined once:

```ts
defineTool({
  name: "get_project_info",
  toolset: "core",
  status: "stable",            // "wip" | "stable" | "deferred"
  title: "Get project info",
  description: "...",          // written for a model: what it returns and when to use it
  input: z.object({}),
  minGodot: "4.5",             // optional
  handler: async (args, ctx) => ctx.editor.call("get_project_info", args),
})
```

  - Only `stable` tools are registered, unless env `GODOT_MCP_MAX_INCLUDE_WIP=1`.
  - `--toolsets a,b` or env `GODOT_MCP_MAX_TOOLSETS` limits registration; default is all toolsets.
  - Duplicate tool names fail at startup.
  - Results are returned as `structuredContent` plus a text block with the same JSON. Editor errors become `isError: true` with `code`, `message` and `hint` in the text.
  - Input that fails the schema never reaches the editor.

## 5. Tools and methods

### `wait_for_editor` (toolset `core`)

Input: `timeout_seconds` (number, 1 to 600, default 60).
Behaviour: server-side only. Polls every 500 ms until the editor accepts a connection and the handshake succeeds. Returns the `hello_ok` fields plus `waited_seconds`. On timeout returns an error that names the reason last seen (project not found, endpoint file missing, connection refused, unauthorized).

### `get_project_info` (toolset `core`)

Input: none. Result:

```json
{
  "name": "...", "description": "...", "version": "...",
  "project_path": "/abs/path",
  "godot_version": {"string": "4.7.2-stable", "major": 4, "minor": 7, "patch": 2, "status": "stable"},
  "main_scene": "res://main.tscn",
  "features": ["4.7", "Forward Plus"],
  "rendering_method": "forward_plus",
  "viewport": {"width": 1152, "height": 648, "stretch_mode": "disabled", "stretch_aspect": "keep"},
  "autoloads": [{"name": "Game", "path": "res://game.gd", "singleton": true}],
  "enabled_plugins": ["res://addons/godot_mcp_max/plugin.cfg"],
  "headless": false
}
```

`main_scene` is `null` when unset. A `uid://` main scene is also returned resolved, as `main_scene` (res path) with the raw value in `main_scene_uid`.

### Internal methods (plugin only, not MCP tools)

Enabled only when the editor was started with env `GODOT_MCP_MAX_TEST=1`; otherwise they return `unknown_method`.

- `internal.echo {value}` returns `{value}` unchanged. Used to test JSON safety.
- `internal.sleep {seconds}` awaits, then returns. Used to test timeouts and concurrency.
- `internal.fail {mode}` with `mode` in `error`, `bad_return`, `script_error`. Used to test error wrapping.
- `internal.get_logs {since}` returns entries from the log buffer with a sequence number, `kind` (`error`, `warning`, `message`), `text`, and for errors `file`, `line`, `function`. Used by tests to assert that no unexpected editor errors were logged.

The log buffer is a `Logger` subclass registered with `OS.add_logger`, ring-buffered at 2000 entries. `Logger` callbacks can run on other threads; guard the buffer with a `Mutex`. The plugin's own prints are prefixed `[godot-mcp-max]`.

## 6. Tests

`npm test` in `server/` runs unit tests. `npm run test:integration` and `npm run test:e2e` need Godot; the binary comes from env `GODOT_BIN`, default `godot` on PATH. Integration and e2e test files run one after another, not in parallel.

`test/helpers/godot.ts`:
- Copies `test/fixtures/project` to a fresh temp folder and copies `addons/godot_mcp_max` into it.
- Runs `godot --headless --path <tmp> --import` once, then starts `godot --headless --editor --path <tmp>` with `GODOT_MCP_MAX_TEST=1`.
- Waits for the endpoint file, with a timeout that prints the editor's output on failure.
- `stop()` ends the process by its pid, waits for exit, escalates to SIGKILL after 5 s, and removes the temp folder. Never use `pkill` or name patterns. A leftover Godot process after the suite is a test failure; add a final check.
- Supports `{ headless: false }` for later milestones, unused in M0.

Required cases.

Unit (fake editor):
- Discovery: `--project`, env, walk-up, path to `project.godot`, not found.
- Handshake: success, wrong token, protocol mismatch, server silent.
- Requests: success, editor error mapped with code and hint, timeout, late reply ignored, concurrent requests matched by id.
- Drop: pending requests reject, next call reconnects and re-reads the endpoint file (new port and token).
- Manifest: wip hidden, wip shown with the env flag, toolset filter, duplicate names rejected.

Integration (real editor):
- Endpoint file exists with all fields, token is 64 hex chars, file is removed after a clean editor quit.
- Wrong token is refused and no request is dispatched. A connection that sends a request before `hello` is closed. A silent connection is closed after about 3 s.
- Unknown method, malformed JSON, missing `id`.
- `internal.fail` in each mode returns `internal` and the connection keeps working.
- `internal.echo` round-trips: every code point from U+0000 to U+001F, U+007F, quotes and backslashes, emoji, a 1 MB string, nested arrays and dictionaries.
- Ten concurrent `internal.sleep` calls of different lengths all return with the right ids. Two clients at once.
- `get_project_info` matches the fixture exactly, including an autoload and a `uid://` main scene variant if the fixture can express it.
- Kill the editor mid-request: the client rejects promptly. Start a new editor on the same temp project: the same client object works again.
- After each test file, `internal.get_logs` contains no errors other than the ones the tests provoked.

End to end (MCP SDK `Client` with `StdioClientTransport`, spawning the built server):
- `tools/list` returns exactly `wait_for_editor` and `get_project_info`, with input schemas.
- Both tools return correct `structuredContent`.
- `wait_for_editor` with a 2 s timeout and no editor returns `isError` naming the missing endpoint file. Starting the editor during a longer wait makes it succeed.
- stdout carries nothing but MCP frames.

## 7. Documentation (English)

- `README.md`: what the project is, current status (M0, two tools), requirements, how to install the addon and register the server in an MCP client, how to run the tests.
- `docs/wiki/Home.md`: index of wiki pages and the toolset list.
- `docs/wiki/Connection.md`: how discovery, the endpoint file and the token work; `wait_for_editor` with parameters, a real example call and result, and each error with its fix.
- `docs/wiki/Project.md`: `get_project_info` with a real result captured from the fixture.
- Update `docs/TOOLS.md`: set the two tools to `stable` only if every test passes.

Examples in the wiki must be real output from a test run, not invented.

## 8. Rules

- Code, comments and docs in English. GDScript with static typing throughout. No warnings from the GDScript analyzer in the addon.
- Do not copy code from other Godot MCP projects.
- Do not commit, push or create branches. Leave the work in the working tree.
- No mention of AI tools or assistants anywhere in the repository.
- If something in this spec turns out to be wrong or impossible on Godot 4.7.2, do the closest correct thing and list the deviation in the final report. Do not silently skip a required test; a skipped or failing test must be reported as such.
