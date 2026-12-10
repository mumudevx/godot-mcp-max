# Requirements analysis

Date: 2026-12-11. Verified against Godot 4.7.2 stable (macOS, Apple Silicon), Node 26, MCP TypeScript SDK 1.32.

## 1. Goal

An MCP server that lets an AI assistant build, run, inspect and test a Godot 4 game through the live editor. The parity target is the public tool list of Godot MCP Pro v1.22 (197 tools, 27 categories). Every tool ships only after it has passed automated tests against a real Godot editor.

The second goal, and the reason the project exists, is the visual loop: change a shader, light or particle system, look at the rendered result, adjust. That loop must be first-class, not an afterthought.

## 2. What the market looks like

Sources: the comparison page at godot-mcp.abyo.net/comparison (vendor-written, checked 2026-12-11), the Godot Asset Library entry 4961, and the public repositories.

| Project | Licence / price | Tools | Connection | Runtime input and screenshots |
|---|---|---|---|---|
| Godot MCP Pro | Plugin MIT, server proprietary, $15 | 197 | WebSocket, editor dials the server | Yes |
| GDAI MCP | $19 | about 30 | stdio (Python) | Yes |
| Godot MCP Studio (Pro) | EUR 59 | 363 | not stated | Yes |
| yanhuifair/Godot-MCP | AGPL-3.0, free | 386 | not stated | Yes |
| tomyud1/godot-mcp | MIT, free | 69 | not stated | Yes |
| hi-godot/godot-ai | MIT, free, needs Python | 46 | not stated | not stated |
| Coding-Solo/godot-mcp | MIT, free | about 14 | Headless CLI | No |

Tool counts are not comparable one to one. What the vendor's own material confirms is more useful:

- Models degrade past roughly 40 tools. Pro ships Full (197), 3D (100), Lite (92) and Minimal (35) modes to cope.
- The features Pro sells on are UndoRedo-safe edits, input simulation with record and replay, live game inspection, screenshots and assertions.

## 3. How Godot MCP Pro is built (from its MIT plugin)

- **Transport.** A Node.js server listens on ports 6505 to 6514. The editor plugin dials out to every port, with a port registry in the home and temp folders, heartbeats and backoff. Each AI session owns a port.
- **Game side.** Three autoloads are written into `project.godot` when the editor opens and removed when it closes. They talk to the editor by polling files in `user://` every frame.
- **Screenshots.** The game saves a PNG to `user://`; the editor reads it back.
- **Logs.** Read from editor UI internals.

Weak points we can design out:

1. File polling for IPC is slow, racy, and leaves stale files after a crash.
2. Rewriting `project.godot` on every editor open and close dirties version control and breaks after a crash (the plugin carries recovery code for exactly this).
3. The editor dialling ten ports is complex. Most of the 25 KB WebSocket file handles port bookkeeping.
4. 197 flat tools overload the model's tool list.

## 4. Feasibility spike results

A throwaway plugin was run against Godot 4.7.2 in both headless and windowed editor modes. Everything below was observed, not assumed.

| Question | Result |
|---|---|
| Can the plugin host the WebSocket server itself? | Yes. `TCPServer` plus `WebSocketPeer.accept_stream()` works in headless and windowed editors. |
| Can the editor and the running game talk without files? | Yes. `EditorDebuggerPlugin` on the editor side and `EngineDebugger.register_message_capture()` in the game give a request and reply channel. Round trip under one frame. |
| How large can a debugger message be? | 1 MB and 4 MB payloads arrive. 16 MB fails with a buffer error. Large data (screenshots, frame sequences) must go through a temp file, with only the path in the message. |
| Game screenshot | Works. `viewport.get_texture().get_image()` after `RenderingServer.frame_post_draw`. |
| Editor screenshot | Works in a windowed editor (3D viewport and full window). Returns null in a headless editor. |
| Does a headless editor run the game with a real renderer? | Yes. The child game opens a normal window with Metal Forward+. Most runtime tools can be tested from a headless editor. |
| Game display in a windowed 4.7 editor | The game runs embedded in the editor (`DisplayServer.get_name() == "embedded"`). Input simulation and window-size tools must handle embedded and floating modes. |
| Capturing errors and logs | The `Logger` class (Godot 4.5+) through `OS.add_logger()` captures errors, warnings, script backtraces and prints, in both editor and game. No UI scraping needed. |
| GDScript validation | `GDScript.reload()` returns the error code; the parse error text and line arrive through the Logger. |
| Shader validation | Setting `Shader.code` reports the error line and message through the Logger, in headless too. `get_shader_uniform_list()` returns the uniforms of a valid shader. |
| UndoRedo | `EditorUndoRedoManager` actions apply and undo correctly from plugin code, in headless too. |
| Protocol hazard | Godot's `JSON.stringify()` emitted raw control characters (ANSI escapes from log lines), which Node's `JSON.parse` rejects. All outgoing strings must be sanitised. |

## 5. Architecture decisions

```
AI client <-- MCP stdio --> Node server <-- WebSocket (localhost) --> Editor plugin <-- debugger channel --> Game autoload
```

1. **The editor plugin is the WebSocket server.** One port per open project. The Node server is a client. Several AI sessions can share one editor, and there is no port pool to manage.
2. **Discovery by project.** The plugin writes `<project>/.godot/mcp_max/endpoint.json` with port, pid, token and Godot version. `.godot/` is already ignored by version control. The Node server finds the project from `GODOT_PROJECT` or by walking up from its working directory.
3. **Token handshake and Origin check.** Any web page can open a WebSocket to localhost, and this server can execute arbitrary editor scripts. The first message must carry the token from the endpoint file, and connections with a browser `Origin` header are refused.
4. **One game autoload over the debugger channel.** Added once when the plugin is enabled and removed when it is disabled, the standard Godot plugin pattern. It does nothing unless the engine debugger is active, so it is inert in exported builds. No file polling.
5. **Logger-based log capture** on both sides, kept in ring buffers with sequence numbers so a tool can ask for "errors since my last call".
6. **Binary payloads through temp files.** Screenshots and frame sequences are written under `.godot/mcp_max/tmp/`, and the Node server reads, downsizes and returns them as MCP image content.
7. **Every scene edit goes through UndoRedo**, and every tool reports what changed.
8. **Structured errors.** Code, message, and a hint the model can act on (for example the nearest matching node paths when a path is wrong).
9. **Toolsets instead of one flat list.** Tools are grouped (`core`, `scene`, `runtime`, `visual`, `2d`, `audio`, `qa`, `export`). A server flag picks the groups, so a client sees 30 to 60 tools, not 197.
10. **Minimum Godot 4.5**, because of the Logger API. Developed and tested on 4.7. Tools that need a newer version are gated and return a clear error on older editors.
11. **Clean-room implementation.** The Pro tool list defines what to cover. The code is our own; Pro's plugin source is not copied.

## 6. Requirements

### Functional

- F1. Cover the 197 tools of the parity list, by category, in the order of the plan.
- F2. A tool is exposed only when its status in the tool manifest is `stable`. Unfinished tools do not appear in `tools/list`.
- F3. Every tool has a typed input schema, a description written for a model, and typed results.
- F4. Smart value parsing for Godot types (`Vector2(1, 2)`, `#ff0000`, `Color(1,0,0)`, NodePath, resource paths).
- F5. Look-dev extensions beyond parity: multi-angle screenshots, before and after comparison, frame sequences for VFX, shader compile check, environment and lighting presets.

### Quality

- Q1. Each tool has integration tests against a real editor: happy path, invalid input, and for edits, undo and persistence to disk.
- Q2. The MCP layer is tested end to end with a real MCP client over stdio.
- Q3. No tool may leave the editor in a broken state on failure (no half-applied actions, no orphan nodes, no modal dialog left open).
- Q4. The server survives editor restart, plugin reload and game crash, and reports the state instead of hanging. Every call has a timeout.
- Q5. Each tool has a wiki page with purpose, parameters, an example call and result, and known limits.

### Security

- S1. Listen on 127.0.0.1 only. Token handshake. Refuse browser origins.
- S2. File tools stay inside `res://` and `user://`. Path traversal is rejected.
- S3. `execute_editor_script` and `execute_game_script` are in a separate toolset that can be switched off.

## 7. Environment and what cannot be tested yet

| Area | State on this machine | Consequence |
|---|---|---|
| Godot 4.7.2 standard build | Installed | Primary test target |
| Godot 4.8 | Not installed | Tools that need 4.8 (Trail3D, theme sounds, makima interpolation, `fit_text`) are deferred |
| Godot .NET build | Not installed (dotnet CLI is present) | `build_csharp` and C# script tools are deferred |
| Export templates | Not installed | `export_project` and `export_patch_pck` need templates before they can be tested |
| adb / Android SDK | Not installed | The three Android tools are deferred |
| GUT addon | Not in the fixture yet | Added to the test fixture when `run_gut_tests` is built |
| GitHub wiki | Not available for private repos on the free plan | Wiki pages live in `docs/wiki/` in the repo and can be mirrored to a wiki later |

## 8. Risks

| Risk | Mitigation |
|---|---|
| Debugger channel stops answering while the game is paused at a breakpoint or error | Test early in milestone 3. Fall back to reporting "game is paused in the debugger" with the stack, and offer continue. |
| Embedded game window changes input coordinates | Test input tools in embedded and floating modes. |
| Modal editor dialogs block tool calls | Detect open dialogs on every call and report them. Add an auto-dismiss tool, as Pro does. |
| Editor API differences between 4.5 and 4.8 | Version-gate per tool. Run the suite on each installed version before a release. |
| 197 tools is months of work if each is hand-tested | Shared test helpers (undo check, persistence check, error check) make each tool's tests short. Tools are delivered by category in priority order, so the useful core lands first. |
| Windowed-editor tests take over the screen | Only screenshot and render tests need a windowed editor. Everything else runs headless. |
