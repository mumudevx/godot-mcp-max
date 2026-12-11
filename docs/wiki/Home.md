# godot-mcp-max wiki

godot-mcp-max connects MCP clients to a live Godot 4 editor: an editor plugin (`addons/godot_mcp_max`) and an MCP server (`server/`) that talk over a local, token-protected WebSocket.

Status: milestones M0, M1 (M1a, M1b, M1c, M1d), M2a, M2b and M3. Seventy-two tools are stable, in the `core`, `scene`, `script`, `editor` and `runtime` toolsets; five more (`set_editor_camera`, `get_editor_screenshot`, `get_game_screenshot`, `capture_frames`, `record_frames`) are `wip`.

## Pages

- [Connection](Connection.md): how the server finds the editor (project discovery, the endpoint file, the token), liveness and timeouts, and the `wait_for_editor` tool with every error and its fix.
- [Project](Project.md): the project read tools `get_project_info`, `get_filesystem_tree`, `search_files`, `search_in_files`, `get_project_settings`, `uid_to_project_path` and `project_path_to_uid`; the write tools `set_project_setting`, `add_autoload` and `remove_autoload`; the path rules and write-target rules they share.
- [Scene](Scene.md): node paths, scene targeting and undo, then the scene tools `get_scene_tree`, `get_scene_file_content`, `get_scene_exports`, `create_scene`, `open_scene`, `save_scene`, `add_scene_instance`, `delete_scene`, `play_scene` and `stop_scene`.
- [Node](Node.md): what can be edited in instanced and inherited scenes, how references follow moved and renamed nodes, then the node tools `add_node`, `delete_node`, `duplicate_node`, `move_node`, `rename_node`, `update_property`, `get_node_properties`, `add_resource`, `set_anchor_preset`, `connect_signal`, `disconnect_signal`, `get_node_groups`, `set_node_groups`, `find_nodes_in_group`, `get_editor_selection`, `select_nodes` and `clear_editor_selection`.
- [Script](Script.md): how scripts are checked (the editor's GDScript language server) and how open script tabs follow changes, then the script tools `list_scripts`, `read_script`, `create_script`, `edit_script`, `attach_script`, `validate_script`, `lint_gdscript`, `get_class_reference`, `get_open_scripts`, `close_script` and `reload_open_scripts`.
- [Editor](Editor.md): where log entries come from (the editor and the running game), cursors, the log tools `get_output_log`, `get_editor_errors` and `clear_output`, and the editor tools `execute_editor_script`, `get_signals`, `get_unsaved_state`, `save_all`, `reload_project`, `reload_plugin`, `set_auto_dismiss`, `show_editor_dock`, `get_editor_camera`, `compare_screenshots` (stable) and `set_editor_camera`, `get_editor_screenshot` (wip).
- [Runtime](Runtime.md): the game bridge (the `GodotMcpMaxBridge` autoload, how it is registered, how to keep it out of an export), the errors of a game that is not running, stopped in the debugger or gone, then the runtime tools `get_game_scene_tree`, `get_game_node_properties`, `batch_get_properties`, `set_game_node_property`, `execute_game_script`, `wait_for_node`, `find_nodes_by_script`, `get_autoload`, `get_performance_monitors`, `get_editor_performance` (stable) and `get_game_screenshot`, `capture_frames`, `record_frames` (wip).
- [Values](Values.md): how Godot values (vectors, colors, resources, nodes, ...) appear in results, and how tools read the values you send.

## Toolsets

Tools are grouped into toolsets so a client sees only the groups it needs. Pick toolsets with `--toolsets a,b` or the `GODOT_MCP_MAX_TOOLSETS` environment variable; the default is all toolsets.

| Toolset | Tools available now | Planned scope |
|---|---|---|
| `core` | `wait_for_editor`, `get_project_info`, `get_filesystem_tree`, `search_files`, `search_in_files`, `get_project_settings`, `uid_to_project_path`, `project_path_to_uid`, `set_project_setting`, `add_autoload`, `remove_autoload` | Connection and project basics |
| `scene` | `get_scene_tree`, `get_scene_file_content`, `get_scene_exports`, `create_scene`, `open_scene`, `save_scene`, `add_scene_instance`, `delete_scene`, `play_scene`, `stop_scene`, `add_node`, `delete_node`, `duplicate_node`, `move_node`, `rename_node`, `update_property`, `get_node_properties`, `add_resource`, `set_anchor_preset`, `connect_signal`, `disconnect_signal`, `get_node_groups`, `set_node_groups`, `find_nodes_in_group`, `get_editor_selection`, `select_nodes`, `clear_editor_selection` | Scenes and nodes (M1) |
| `script` | `list_scripts`, `read_script`, `create_script`, `edit_script`, `attach_script`, `validate_script`, `lint_gdscript`, `get_class_reference`, `get_open_scripts`, `close_script`, `reload_open_scripts` | GDScript files, checks, class reference and the script editor (M2) |
| `editor` | `get_output_log`, `get_editor_errors`, `clear_output`, `execute_editor_script`, `get_signals`, `get_unsaved_state`, `save_all`, `reload_project`, `reload_plugin`, `set_auto_dismiss`, `show_editor_dock`, `get_editor_camera`, `compare_screenshots` (wip: `set_editor_camera`, `get_editor_screenshot`) | Logs and the editor itself: scripts in the editor, saving, reloading, dialogs, docks, camera, screenshots (M2) |
| `runtime` | `get_game_scene_tree`, `get_game_node_properties`, `batch_get_properties`, `set_game_node_property`, `execute_game_script`, `wait_for_node`, `find_nodes_by_script`, `get_autoload`, `get_performance_monitors`, `get_editor_performance` (wip: `get_game_screenshot`, `capture_frames`, `record_frames`) | The running game: inspection, changes, scripts, performance, pictures (M3); input (M5) |
| `visual` | none yet | 3D, shaders, particles, resources (M4) |
| `2d` | none yet | TileMap, theme and UI (M7) |
| `audio` | none yet | Audio (M6) |
| `qa` | none yet | Tests and assertions (M5) |
| `export` | none yet | Export and headless runs (M8) |

Only tools whose status is `stable` are listed by the server. See [docs/TOOLS.md](../TOOLS.md) for the full tracker.
