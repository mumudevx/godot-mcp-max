# godot-mcp-max wiki

godot-mcp-max connects MCP clients to a live Godot 4 editor: an editor plugin (`addons/godot_mcp_max`) and an MCP server (`server/`) that talk over a local, token-protected WebSocket.

Status: milestone M1 (M0, M1a, M1b, M1c and M1d). Thirty-eight tools are available, in the `core` and `scene` toolsets.

## Pages

- [Connection](Connection.md): how the server finds the editor (project discovery, the endpoint file, the token), liveness and timeouts, and the `wait_for_editor` tool with every error and its fix.
- [Project](Project.md): the project read tools `get_project_info`, `get_filesystem_tree`, `search_files`, `search_in_files`, `get_project_settings`, `uid_to_project_path` and `project_path_to_uid`; the write tools `set_project_setting`, `add_autoload` and `remove_autoload`; the path rules and write-target rules they share.
- [Scene](Scene.md): node paths, scene targeting and undo, then the scene tools `get_scene_tree`, `get_scene_file_content`, `get_scene_exports`, `create_scene`, `open_scene`, `save_scene`, `add_scene_instance`, `delete_scene`, `play_scene` and `stop_scene`.
- [Node](Node.md): what can be edited in instanced and inherited scenes, how references follow moved and renamed nodes, then the node tools `add_node`, `delete_node`, `duplicate_node`, `move_node`, `rename_node`, `update_property`, `get_node_properties`, `add_resource`, `set_anchor_preset`, `connect_signal`, `disconnect_signal`, `get_node_groups`, `set_node_groups`, `find_nodes_in_group`, `get_editor_selection`, `select_nodes` and `clear_editor_selection`.
- [Values](Values.md): how Godot values (vectors, colors, resources, nodes, ...) appear in results, and how tools read the values you send.

## Toolsets

Tools are grouped into toolsets so a client sees only the groups it needs. Pick toolsets with `--toolsets a,b` or the `GODOT_MCP_MAX_TOOLSETS` environment variable; the default is all toolsets.

| Toolset | Tools available now | Planned scope |
|---|---|---|
| `core` | `wait_for_editor`, `get_project_info`, `get_filesystem_tree`, `search_files`, `search_in_files`, `get_project_settings`, `uid_to_project_path`, `project_path_to_uid`, `set_project_setting`, `add_autoload`, `remove_autoload` | Connection and project basics |
| `scene` | `get_scene_tree`, `get_scene_file_content`, `get_scene_exports`, `create_scene`, `open_scene`, `save_scene`, `add_scene_instance`, `delete_scene`, `play_scene`, `stop_scene`, `add_node`, `delete_node`, `duplicate_node`, `move_node`, `rename_node`, `update_property`, `get_node_properties`, `add_resource`, `set_anchor_preset`, `connect_signal`, `disconnect_signal`, `get_node_groups`, `set_node_groups`, `find_nodes_in_group`, `get_editor_selection`, `select_nodes`, `clear_editor_selection` | Scenes, nodes, scripts and the editor (M1, M2) |
| `runtime` | none yet | The running game: inspection, input, screenshots (M3, M5) |
| `visual` | none yet | 3D, shaders, particles, resources (M4) |
| `2d` | none yet | TileMap, theme and UI (M7) |
| `audio` | none yet | Audio (M6) |
| `qa` | none yet | Tests and assertions (M5) |
| `export` | none yet | Export and headless runs (M8) |

Only tools whose status is `stable` are listed by the server. See [docs/TOOLS.md](../TOOLS.md) for the full tracker.
