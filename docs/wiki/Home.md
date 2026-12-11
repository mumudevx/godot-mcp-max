# godot-mcp-max wiki

godot-mcp-max connects MCP clients to a live Godot 4 editor: an editor plugin (`addons/godot_mcp_max`) and an MCP server (`server/`) that talk over a local, token-protected WebSocket.

Status: milestones M0, M1 (M1a, M1b, M1c, M1d), M2a, M2b, M3, M4a, M4b and M5a. One hundred and eleven tools are stable, in the `core`, `scene`, `script`, `editor`, `runtime`, `resource`, `shader`, `visual` and `input` toolsets. The picture tools (`get_editor_screenshot`, `get_resource_preview`, `get_game_screenshot`, `capture_frames`, `record_frames`) need a windowed editor or game: a headless one draws nothing.

## Pages

- [Connection](Connection.md): how the server finds the editor (project discovery, the endpoint file, the token), liveness and timeouts, and the `wait_for_editor` tool with every error and its fix.
- [Project](Project.md): the project read tools `get_project_info`, `get_filesystem_tree`, `search_files`, `search_in_files`, `get_project_settings`, `uid_to_project_path` and `project_path_to_uid`; the write tools `set_project_setting`, `add_autoload` and `remove_autoload`; the input map tools `get_input_actions` and `set_input_action`; the path rules and write-target rules they share.
- [Scene](Scene.md): node paths, scene targeting and undo, then the scene tools `get_scene_tree`, `get_scene_file_content`, `get_scene_exports`, `create_scene`, `open_scene`, `save_scene`, `add_scene_instance`, `delete_scene`, `play_scene` and `stop_scene`.
- [Node](Node.md): what can be edited in instanced and inherited scenes, how references follow moved and renamed nodes, then the node tools `add_node`, `delete_node`, `duplicate_node`, `move_node`, `rename_node`, `update_property`, `get_node_properties`, `add_resource`, `set_anchor_preset`, `connect_signal`, `disconnect_signal`, `get_node_groups`, `set_node_groups`, `find_nodes_in_group`, `get_editor_selection`, `select_nodes` and `clear_editor_selection`.
- [Script](Script.md): how scripts are checked (the editor's GDScript language server) and how open script tabs follow changes, then the script tools `list_scripts`, `read_script`, `create_script`, `edit_script`, `attach_script`, `validate_script`, `lint_gdscript`, `get_class_reference`, `get_open_scripts`, `close_script` and `reload_open_scripts`.
- [Editor](Editor.md): where log entries come from (the editor and the running game), cursors, the log tools `get_output_log`, `get_editor_errors` and `clear_output`, and the editor tools `execute_editor_script`, `get_signals`, `get_unsaved_state`, `save_all`, `reload_project`, `reload_plugin`, `set_auto_dismiss`, `show_editor_dock`, `get_editor_camera`, `set_editor_camera`, `get_editor_screenshot` and `compare_screenshots`.
- [Runtime](Runtime.md): the game bridge (the `GodotMcpMaxBridge` autoload, how it is registered, how to keep it out of an export), the errors of a game that is not running, stopped in the debugger or gone, then the runtime tools `get_game_scene_tree`, `get_game_node_properties`, `batch_get_properties`, `set_game_node_property`, `execute_game_script`, `wait_for_node`, `find_nodes_by_script`, `get_autoload`, `get_performance_monitors`, `get_editor_performance`, `get_game_screenshot`, `capture_frames`, `record_frames`, `monitor_properties`, `watch_signals` and `set_game_speed`.
- [Input](Input.md): how simulated input reaches the game (polling and callbacks, one frame later), tap timing, viewport coordinates under every stretch mode, node targets in 2D, UI and 3D, the real pointer, how held inputs are released, then the input tools `simulate_key`, `simulate_mouse_click`, `simulate_mouse_move`, `simulate_action` and `simulate_sequence`.
- [Resource](Resource.md): the loaded copy that open scenes share, undo in the global history, property paths into sub-resources, then the resource tools `read_resource`, `create_resource`, `edit_resource`, `get_resource_preview` and `wait_for_import`.
- [Shader](Shader.md): the compile check (errors with lines, uniforms with types, hints, groups and defaults), which shader type each material slot takes, the templates, then the shader tools `create_shader`, `read_shader`, `edit_shader`, `assign_shader_material`, `set_shader_param` and `get_shader_params`.
- [Visual](Visual.md): the shared rules (one undo step per setup, renderer warnings, the editor's preview light), the lighting, environment and particle presets, then the 3D tools `add_mesh_instance`, `set_material_3d`, `setup_lighting`, `setup_environment`, `setup_camera_3d`, `add_gridmap`, `get_gridmap_info` and `focus_node`, the particle tools `create_particles`, `set_particle_material`, `set_particle_color_gradient`, `apply_particle_preset` and `get_particle_info`, and a worked example.
- [Values](Values.md): how Godot values (vectors, colors, resources, nodes, ...) appear in results, and how tools read the values you send, including new resources with `$new`.

## Toolsets

Tools are grouped into toolsets so a client sees only the groups it needs. Pick toolsets with `--toolsets a,b` or the `GODOT_MCP_MAX_TOOLSETS` environment variable; the default is all toolsets.

| Toolset | Tools available now | Planned scope |
|---|---|---|
| `core` | `wait_for_editor`, `get_project_info`, `get_filesystem_tree`, `search_files`, `search_in_files`, `get_project_settings`, `uid_to_project_path`, `project_path_to_uid`, `set_project_setting`, `add_autoload`, `remove_autoload`, `get_input_actions`, `set_input_action` | Connection and project basics |
| `scene` | `get_scene_tree`, `get_scene_file_content`, `get_scene_exports`, `create_scene`, `open_scene`, `save_scene`, `add_scene_instance`, `delete_scene`, `play_scene`, `stop_scene`, `add_node`, `delete_node`, `duplicate_node`, `move_node`, `rename_node`, `update_property`, `get_node_properties`, `add_resource`, `set_anchor_preset`, `connect_signal`, `disconnect_signal`, `get_node_groups`, `set_node_groups`, `find_nodes_in_group`, `get_editor_selection`, `select_nodes`, `clear_editor_selection` | Scenes and nodes (M1) |
| `script` | `list_scripts`, `read_script`, `create_script`, `edit_script`, `attach_script`, `validate_script`, `lint_gdscript`, `get_class_reference`, `get_open_scripts`, `close_script`, `reload_open_scripts` | GDScript files, checks, class reference and the script editor (M2) |
| `editor` | `get_output_log`, `get_editor_errors`, `clear_output`, `execute_editor_script`, `get_signals`, `get_unsaved_state`, `save_all`, `reload_project`, `reload_plugin`, `set_auto_dismiss`, `show_editor_dock`, `get_editor_camera`, `set_editor_camera`, `get_editor_screenshot`, `compare_screenshots` | Logs and the editor itself: scripts in the editor, saving, reloading, dialogs, docks, camera, screenshots (M2) |
| `runtime` | `get_game_scene_tree`, `get_game_node_properties`, `batch_get_properties`, `set_game_node_property`, `execute_game_script`, `wait_for_node`, `find_nodes_by_script`, `get_autoload`, `get_performance_monitors`, `get_editor_performance`, `get_game_screenshot`, `capture_frames`, `record_frames`, `monitor_properties`, `watch_signals`, `set_game_speed` | The running game: inspection, changes, scripts, performance, pictures (M3); values and signals over time, speed (M5a) |
| `resource` | `read_resource`, `create_resource`, `edit_resource`, `get_resource_preview`, `wait_for_import` | Resource files and imports (M4a) |
| `shader` | `create_shader`, `read_shader`, `edit_shader`, `assign_shader_material`, `set_shader_param`, `get_shader_params` | Shader files and shader materials (M4a) |
| `visual` | `add_mesh_instance`, `set_material_3d`, `setup_lighting`, `setup_environment`, `setup_camera_3d`, `add_gridmap`, `get_gridmap_info`, `focus_node`, `create_particles`, `set_particle_material`, `set_particle_color_gradient`, `apply_particle_preset`, `get_particle_info` | 3D scene helpers and particles (M4b) |
| `input` | `simulate_key`, `simulate_mouse_click`, `simulate_mouse_move`, `simulate_action`, `simulate_sequence` | Simulated keys, mouse and actions in the running game (M5a) |
| `2d` | none yet | TileMap, theme and UI (M7) |
| `audio` | none yet | Audio (M6) |
| `qa` | none yet | Tests and assertions (M5b) |
| `export` | none yet | Export and headless runs (M8) |

Only tools whose status is `stable` are listed by the server. See [docs/TOOLS.md](../TOOLS.md) for the full tracker.
