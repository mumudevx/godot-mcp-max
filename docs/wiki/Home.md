# godot-mcp-max wiki

godot-mcp-max connects MCP clients to a live Godot 4 editor: an editor plugin (`addons/godot_mcp_max`) and an MCP server (`server/`) that talk over a local, token-protected WebSocket.

Status: milestone M0. Two tools are available.

## Pages

- [Connection](Connection.md): how the server finds the editor (project discovery, the endpoint file, the token), liveness and timeouts, and the `wait_for_editor` tool with every error and its fix.
- [Project](Project.md): the `get_project_info` tool.

## Toolsets

Tools are grouped into toolsets so a client sees only the groups it needs. Pick toolsets with `--toolsets a,b` or the `GODOT_MCP_MAX_TOOLSETS` environment variable; the default is all toolsets.

| Toolset | Tools available now | Planned scope |
|---|---|---|
| `core` | `wait_for_editor`, `get_project_info` | Connection and project basics |
| `scene` | none yet | Scenes, nodes, scripts and the editor (M1, M2) |
| `runtime` | none yet | The running game: inspection, input, screenshots (M3, M5) |
| `visual` | none yet | 3D, shaders, particles, resources (M4) |
| `2d` | none yet | TileMap, theme and UI (M7) |
| `audio` | none yet | Audio (M6) |
| `qa` | none yet | Tests and assertions (M5) |
| `export` | none yet | Export and headless runs (M8) |

Only tools whose status is `stable` are listed by the server. See [docs/TOOLS.md](../TOOLS.md) for the full tracker.
