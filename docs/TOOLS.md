# Tool tracker

Parity list: the 197 public tool names of Godot MCP Pro v1.22. Status: `planned`, `wip`, `stable`, `deferred`.

| # | Tool | Category | Milestone | Status | Note |
|---|---|---|---|---|---|
| 1 | `get_project_info` | Project | M0 | stable | [wiki](wiki/Project.md) |
| 2 | `get_filesystem_tree` | Project | M1 | stable | [wiki](wiki/Project.md) |
| 3 | `search_files` | Project | M1 | stable | [wiki](wiki/Project.md) |
| 4 | `search_in_files` | Project | M1 | stable | [wiki](wiki/Project.md) |
| 5 | `get_project_settings` | Project | M1 | stable | [wiki](wiki/Project.md) |
| 6 | `set_project_setting` | Project | M1 | stable | [wiki](wiki/Project.md) |
| 7 | `uid_to_project_path` | Project | M1 | stable | [wiki](wiki/Project.md) |
| 8 | `project_path_to_uid` | Project | M1 | stable | [wiki](wiki/Project.md) |
| 9 | `add_autoload` | Project | M1 | stable | [wiki](wiki/Project.md) |
| 10 | `remove_autoload` | Project | M1 | stable | [wiki](wiki/Project.md) |
| 11 | `get_scene_tree` | Scene | M1 | stable | [wiki](wiki/Scene.md) |
| 12 | `get_scene_file_content` | Scene | M1 | stable | [wiki](wiki/Scene.md) |
| 13 | `create_scene` | Scene | M1 | stable | [wiki](wiki/Scene.md) |
| 14 | `open_scene` | Scene | M1 | stable | [wiki](wiki/Scene.md) |
| 15 | `delete_scene` | Scene | M1 | stable | [wiki](wiki/Scene.md) |
| 16 | `add_scene_instance` | Scene | M1 | stable | [wiki](wiki/Scene.md) |
| 17 | `play_scene` | Scene | M1 | stable | [wiki](wiki/Scene.md) |
| 18 | `stop_scene` | Scene | M1 | stable | [wiki](wiki/Scene.md) |
| 19 | `save_scene` | Scene | M1 | stable | [wiki](wiki/Scene.md) |
| 20 | `get_scene_exports` | Scene | M1 | stable | [wiki](wiki/Scene.md) |
| 21 | `add_node` | Node | M1 | stable | [wiki](wiki/Node.md) |
| 22 | `delete_node` | Node | M1 | stable | [wiki](wiki/Node.md) |
| 23 | `duplicate_node` | Node | M1 | stable | [wiki](wiki/Node.md) |
| 24 | `move_node` | Node | M1 | stable | [wiki](wiki/Node.md) |
| 25 | `update_property` | Node | M1 | stable | [wiki](wiki/Node.md) |
| 26 | `get_node_properties` | Node | M1 | stable | [wiki](wiki/Node.md) |
| 27 | `add_resource` | Node | M1 | stable | [wiki](wiki/Node.md) |
| 28 | `set_anchor_preset` | Node | M1 | stable | [wiki](wiki/Node.md) |
| 29 | `rename_node` | Node | M1 | stable | [wiki](wiki/Node.md) |
| 30 | `connect_signal` | Node | M1 | stable | [wiki](wiki/Node.md) |
| 31 | `disconnect_signal` | Node | M1 | stable | [wiki](wiki/Node.md) |
| 32 | `get_node_groups` | Node | M1 | stable | [wiki](wiki/Node.md) |
| 33 | `set_node_groups` | Node | M1 | stable | [wiki](wiki/Node.md) |
| 34 | `find_nodes_in_group` | Node | M1 | stable | [wiki](wiki/Node.md) |
| 35 | `get_editor_selection` | Node | M1 | stable | [wiki](wiki/Node.md) |
| 36 | `select_nodes` | Node | M1 | stable | [wiki](wiki/Node.md) |
| 37 | `clear_editor_selection` | Node | M1 | stable | [wiki](wiki/Node.md) |
| 38 | `list_scripts` | Script | M2a | stable | [wiki](wiki/Script.md) |
| 39 | `read_script` | Script | M2a | stable | [wiki](wiki/Script.md) |
| 40 | `create_script` | Script | M2a | stable | [wiki](wiki/Script.md) |
| 41 | `edit_script` | Script | M2a | stable | [wiki](wiki/Script.md) |
| 42 | `attach_script` | Script | M2a | stable | [wiki](wiki/Script.md) |
| 43 | `validate_script` | Script | M2a | stable | [wiki](wiki/Script.md) |
| 44 | `lint_gdscript` | Script | M2a | stable | [wiki](wiki/Script.md) |
| 45 | `get_class_reference` | Script | M2a | stable | [wiki](wiki/Script.md) |
| 46 | `build_csharp` | Script | M8 | deferred | needs Godot .NET |
| 47 | `close_script` | Script | M2a | stable | [wiki](wiki/Script.md) |
| 48 | `reload_open_scripts` | Script | M2a | stable | [wiki](wiki/Script.md) |
| 49 | `get_open_scripts` | Script | M2a | stable | [wiki](wiki/Script.md) |
| 50 | `get_editor_errors` | Editor | M2a | stable | [wiki](wiki/Editor.md) |
| 51 | `get_output_log` | Editor | M2a | stable | [wiki](wiki/Editor.md) |
| 52 | `get_editor_screenshot` | Editor | M2b | stable | [wiki](wiki/Editor.md); needs a windowed editor |
| 53 | `get_game_screenshot` | Editor | M3 | stable | [wiki](wiki/Runtime.md); needs a windowed game |
| 54 | `execute_editor_script` | Editor | M2b | stable | [wiki](wiki/Editor.md) |
| 55 | `clear_output` | Editor | M2a | stable | [wiki](wiki/Editor.md) |
| 56 | `get_signals` | Editor | M2b | stable | [wiki](wiki/Editor.md) |
| 57 | `reload_plugin` | Editor | M2b | stable | [wiki](wiki/Editor.md) |
| 58 | `reload_project` | Editor | M2b | stable | [wiki](wiki/Editor.md) |
| 59 | `compare_screenshots` | Editor | M2b | stable | [wiki](wiki/Editor.md) |
| 60 | `set_auto_dismiss` | Editor | M2b | stable | [wiki](wiki/Editor.md) |
| 61 | `get_editor_camera` | Editor | M2b | stable | [wiki](wiki/Editor.md) |
| 62 | `set_editor_camera` | Editor | M2b | stable | [wiki](wiki/Editor.md); pixels need a windowed editor |
| 63 | `get_unsaved_state` | Editor | M2b | stable | [wiki](wiki/Editor.md) |
| 64 | `save_all` | Editor | M2b | stable | [wiki](wiki/Editor.md) |
| 65 | `show_editor_dock` | Editor | M2b | stable | [wiki](wiki/Editor.md) |
| 66 | `simulate_key` | Input | M5a | stable | [wiki](wiki/Input.md) |
| 67 | `simulate_mouse_click` | Input | M5a | stable | [wiki](wiki/Input.md) |
| 68 | `simulate_mouse_move` | Input | M5a | stable | [wiki](wiki/Input.md) |
| 69 | `simulate_action` | Input | M5a | stable | [wiki](wiki/Input.md) |
| 70 | `simulate_sequence` | Input | M5a | stable | [wiki](wiki/Input.md) |
| 71 | `get_input_actions` | Input Map | M5a | stable | [wiki](wiki/Project.md) |
| 72 | `set_input_action` | Input Map | M5a | stable | [wiki](wiki/Project.md) |
| 73 | `get_game_scene_tree` | Runtime | M3 | stable | [wiki](wiki/Runtime.md) |
| 74 | `get_game_node_properties` | Runtime | M3 | stable | [wiki](wiki/Runtime.md) |
| 75 | `set_game_node_property` | Runtime | M3 | stable | [wiki](wiki/Runtime.md) |
| 76 | `execute_game_script` | Runtime | M3 | stable | [wiki](wiki/Runtime.md) |
| 77 | `capture_frames` | Runtime | M3 | stable | [wiki](wiki/Runtime.md); needs a windowed game |
| 78 | `record_frames` | Runtime | M3 | stable | [wiki](wiki/Runtime.md); needs a windowed game |
| 79 | `monitor_properties` | Runtime | M5a | stable | [wiki](wiki/Runtime.md) |
| 80 | `watch_signals` | Runtime | M5a | stable | [wiki](wiki/Runtime.md) |
| 81 | `start_recording` | Runtime | M5b | stable | [wiki](wiki/Input.md) |
| 82 | `stop_recording` | Runtime | M5b | stable | [wiki](wiki/Input.md) |
| 83 | `replay_recording` | Runtime | M5b | stable | [wiki](wiki/Input.md) |
| 84 | `find_nodes_by_script` | Runtime | M3 | stable | [wiki](wiki/Runtime.md) |
| 85 | `get_autoload` | Runtime | M3 | stable | [wiki](wiki/Runtime.md) |
| 86 | `find_ui_elements` | Runtime | M5b | stable | [wiki](wiki/Runtime.md) |
| 87 | `click_button_by_text` | Runtime | M5b | stable | [wiki](wiki/Runtime.md) |
| 88 | `wait_for_node` | Runtime | M3 | stable | [wiki](wiki/Runtime.md) |
| 89 | `find_nearby_nodes` | Runtime | M5b | stable | [wiki](wiki/Runtime.md) |
| 90 | `navigate_to` | Runtime | M5b | stable | [wiki](wiki/Runtime.md) |
| 91 | `move_to` | Runtime | M5b | stable | [wiki](wiki/Runtime.md) |
| 92 | `batch_get_properties` | Runtime | M3 | stable | [wiki](wiki/Runtime.md) |
| 93 | `list_animations` | Animation | M6a | stable | [wiki](wiki/Animation.md) |
| 94 | `create_animation` | Animation | M6a | stable | [wiki](wiki/Animation.md) |
| 95 | `add_animation_track` | Animation | M6a | stable | [wiki](wiki/Animation.md) |
| 96 | `set_animation_keyframe` | Animation | M6a | stable | [wiki](wiki/Animation.md) |
| 97 | `get_animation_info` | Animation | M6a | stable | [wiki](wiki/Animation.md) |
| 98 | `remove_animation` | Animation | M6a | stable | [wiki](wiki/Animation.md) |
| 99 | `tilemap_set_cell` | TileMap | M7a | stable | [wiki](wiki/TileMap.md) |
| 100 | `tilemap_fill_rect` | TileMap | M7a | stable | [wiki](wiki/TileMap.md) |
| 101 | `tilemap_get_cell` | TileMap | M7a | stable | [wiki](wiki/TileMap.md) |
| 102 | `tilemap_clear` | TileMap | M7a | stable | [wiki](wiki/TileMap.md) |
| 103 | `tilemap_get_info` | TileMap | M7a | stable | [wiki](wiki/TileMap.md) |
| 104 | `tilemap_get_used_cells` | TileMap | M7a | stable | [wiki](wiki/TileMap.md) |
| 105 | `create_theme` | Theme & UI | M7a | stable | [wiki](wiki/UI.md) |
| 106 | `set_theme_color` | Theme & UI | M7a | stable | [wiki](wiki/UI.md) |
| 107 | `set_theme_constant` | Theme & UI | M7a | stable | [wiki](wiki/UI.md) |
| 108 | `set_theme_font_size` | Theme & UI | M7a | stable | [wiki](wiki/UI.md) |
| 109 | `set_theme_stylebox` | Theme & UI | M7a | stable | [wiki](wiki/UI.md) |
| 110 | `setup_control` | Theme & UI | M7a | stable | [wiki](wiki/UI.md) |
| 111 | `add_virtual_joystick` | Theme & UI | M7a | stable | [wiki](wiki/UI.md) |
| 112 | `set_theme_sound` | Theme & UI | M8 | deferred | needs Godot 4.8 |
| 113 | `get_theme_info` | Theme & UI | M7a | stable | [wiki](wiki/UI.md) |
| 114 | `get_performance_monitors` | Profiling | M3 | stable | [wiki](wiki/Runtime.md) |
| 115 | `get_editor_performance` | Profiling | M3 | stable | [wiki](wiki/Runtime.md) |
| 116 | `find_nodes_by_type` | Batch & Refactoring | M7 | stable | [wiki](wiki/Batch.md) |
| 117 | `find_signal_connections` | Batch & Refactoring | M7 | stable | [wiki](wiki/Batch.md) |
| 118 | `batch_set_property` | Batch & Refactoring | M7 | stable | [wiki](wiki/Batch.md) |
| 119 | `batch_add_nodes` | Batch & Refactoring | M7 | stable | [wiki](wiki/Batch.md) |
| 120 | `find_node_references` | Batch & Refactoring | M7 | stable | [wiki](wiki/Batch.md) |
| 121 | `get_scene_dependencies` | Batch & Refactoring | M7 | stable | [wiki](wiki/Batch.md) |
| 122 | `cross_scene_set_property` | Batch & Refactoring | M7 | stable | [wiki](wiki/Batch.md) |
| 123 | `create_shader` | Shader | M4a | stable | [wiki](wiki/Shader.md) |
| 124 | `read_shader` | Shader | M4a | stable | [wiki](wiki/Shader.md) |
| 125 | `edit_shader` | Shader | M4a | stable | [wiki](wiki/Shader.md) |
| 126 | `assign_shader_material` | Shader | M4a | stable | [wiki](wiki/Shader.md) |
| 127 | `set_shader_param` | Shader | M4a | stable | [wiki](wiki/Shader.md) |
| 128 | `get_shader_params` | Shader | M4a | stable | [wiki](wiki/Shader.md) |
| 129 | `list_export_presets` | Export | M8 | stable | [wiki](wiki/Export.md) |
| 130 | `export_project` | Export | M8 | stable | [wiki](wiki/Export.md) |
| 131 | `export_patch_pck` | Export | M8 | stable | [wiki](wiki/Export.md) |
| 132 | `get_export_info` | Export | M8 | stable | [wiki](wiki/Export.md) |
| 133 | `read_resource` | Resource | M4a | stable | [wiki](wiki/Resource.md) |
| 134 | `edit_resource` | Resource | M4a | stable | [wiki](wiki/Resource.md) |
| 135 | `create_resource` | Resource | M4a | stable | [wiki](wiki/Resource.md) |
| 136 | `get_resource_preview` | Resource | M4a | stable | [wiki](wiki/Resource.md); needs a windowed editor |
| 137 | `wait_for_import` | Resource | M4a | stable | [wiki](wiki/Resource.md) |
| 138 | `setup_collision` | Physics | M6b | stable | [wiki](wiki/Physics.md) |
| 139 | `set_physics_layers` | Physics | M6b | stable | [wiki](wiki/Physics.md) |
| 140 | `get_physics_layers` | Physics | M6b | stable | [wiki](wiki/Physics.md) |
| 141 | `add_raycast` | Physics | M6b | stable | [wiki](wiki/Physics.md) |
| 142 | `setup_physics_body` | Physics | M6b | stable | [wiki](wiki/Physics.md) |
| 143 | `get_collision_info` | Physics | M6b | stable | [wiki](wiki/Physics.md) |
| 144 | `add_mesh_instance` | 3D Scene | M4b | stable | [wiki](wiki/Visual.md) |
| 145 | `setup_lighting` | 3D Scene | M4b | stable | [wiki](wiki/Visual.md) |
| 146 | `set_material_3d` | 3D Scene | M4b | stable | [wiki](wiki/Visual.md) |
| 147 | `setup_environment` | 3D Scene | M4b | stable | [wiki](wiki/Visual.md) |
| 148 | `setup_camera_3d` | 3D Scene | M4b | stable | [wiki](wiki/Visual.md) |
| 149 | `add_gridmap` | 3D Scene | M4b | stable | [wiki](wiki/Visual.md) |
| 150 | `get_gridmap_info` | 3D Scene | M4b | stable | [wiki](wiki/Visual.md) |
| 151 | `add_trail_3d` | 3D Scene | M8 | deferred | needs Godot 4.8 |
| 152 | `focus_node` | 3D Scene | M4b | stable | [wiki](wiki/Visual.md) |
| 153 | `create_particles` | Particle | M4b | stable | [wiki](wiki/Visual.md) |
| 154 | `set_particle_material` | Particle | M4b | stable | [wiki](wiki/Visual.md) |
| 155 | `set_particle_color_gradient` | Particle | M4b | stable | [wiki](wiki/Visual.md) |
| 156 | `apply_particle_preset` | Particle | M4b | stable | [wiki](wiki/Visual.md) |
| 157 | `get_particle_info` | Particle | M4b | stable | [wiki](wiki/Visual.md) |
| 158 | `setup_navigation_region` | Navigation | M6b | stable | [wiki](wiki/Navigation.md) |
| 159 | `bake_navigation_mesh` | Navigation | M6b | stable | [wiki](wiki/Navigation.md) |
| 160 | `setup_navigation_agent` | Navigation | M6b | stable | [wiki](wiki/Navigation.md) |
| 161 | `set_navigation_layers` | Navigation | M6b | stable | [wiki](wiki/Navigation.md) |
| 162 | `get_navigation_info` | Navigation | M6b | stable | [wiki](wiki/Navigation.md) |
| 163 | `get_audio_bus_layout` | Audio | M6b | stable | [wiki](wiki/Audio.md) |
| 164 | `add_audio_bus` | Audio | M6b | stable | [wiki](wiki/Audio.md) |
| 165 | `set_audio_bus` | Audio | M6b | stable | [wiki](wiki/Audio.md) |
| 166 | `add_audio_bus_effect` | Audio | M6b | stable | [wiki](wiki/Audio.md) |
| 167 | `add_audio_player` | Audio | M6b | stable | [wiki](wiki/Audio.md) |
| 168 | `get_audio_info` | Audio | M6b | stable | [wiki](wiki/Audio.md) |
| 169 | `create_animation_tree` | AnimationTree | M6a | stable | [wiki](wiki/Animation.md) |
| 170 | `get_animation_tree_structure` | AnimationTree | M6a | stable | [wiki](wiki/Animation.md) |
| 171 | `add_state_machine_state` | AnimationTree | M6a | stable | [wiki](wiki/Animation.md) |
| 172 | `remove_state_machine_state` | AnimationTree | M6a | stable | [wiki](wiki/Animation.md) |
| 173 | `add_state_machine_transition` | AnimationTree | M6a | stable | [wiki](wiki/Animation.md) |
| 174 | `remove_state_machine_transition` | AnimationTree | M6a | stable | [wiki](wiki/Animation.md) |
| 175 | `set_blend_tree_node` | AnimationTree | M6a | stable | [wiki](wiki/Animation.md) |
| 176 | `set_tree_parameter` | AnimationTree | M6a | stable | [wiki](wiki/Animation.md) |
| 177 | `setup_ik_modifier` | AnimationTree | M6a | stable | [wiki](wiki/Animation.md) |
| 178 | `find_unused_resources` | Analysis & Search | M7 | stable | [wiki](wiki/Analysis.md) |
| 179 | `analyze_signal_flow` | Analysis & Search | M7 | stable | [wiki](wiki/Analysis.md) |
| 180 | `analyze_scene_complexity` | Analysis & Search | M7 | stable | [wiki](wiki/Analysis.md) |
| 181 | `find_script_references` | Analysis & Search | M7 | stable | [wiki](wiki/Analysis.md) |
| 182 | `detect_circular_dependencies` | Analysis & Search | M7 | stable | [wiki](wiki/Analysis.md) |
| 183 | `get_project_statistics` | Analysis & Search | M7 | stable | [wiki](wiki/Analysis.md) |
| 184 | `run_test_scenario` | Testing & QA | M5b | stable | [wiki](wiki/Testing.md) |
| 185 | `assert_node_state` | Testing & QA | M5b | stable | [wiki](wiki/Testing.md) |
| 186 | `assert_screen_text` | Testing & QA | M5b | stable | [wiki](wiki/Testing.md) |
| 187 | `run_stress_test` | Testing & QA | M5b | stable | [wiki](wiki/Testing.md) |
| 188 | `set_game_speed` | Testing & QA | M5a | stable | [wiki](wiki/Runtime.md) |
| 189 | `get_test_report` | Testing & QA | M5b | stable | [wiki](wiki/Testing.md) |
| 190 | `run_headless_scene` | Headless | M8 | stable | [wiki](wiki/Headless.md) |
| 191 | `run_headless_script` | Headless | M8 | stable | [wiki](wiki/Headless.md) |
| 192 | `get_godot_executable` | Headless | M8 | stable | [wiki](wiki/Headless.md) |
| 193 | `run_gut_tests` | Headless | M8 | stable | [wiki](wiki/Headless.md) |
| 194 | `list_android_devices` | Android | M8 | deferred | needs adb |
| 195 | `get_android_preset_info` | Android | M8 | deferred | needs adb |
| 196 | `deploy_to_android` | Android | M8 | deferred | needs adb |
| 197 | `wait_for_editor` | Connection | M0 | stable | [wiki](wiki/Connection.md) |

## Beyond parity

Tools the parity list does not have.

| Tool | Category | Milestone | Status | Note |
|---|---|---|---|---|
| `tilemap_setup_tileset` | TileMap | M7a | stable | [wiki](wiki/TileMap.md); makes a TileSet from a PNG (atlas tiles, collision, terrains, custom data), which the resource tools cannot address |
| `capture_view_set` | Lookdev | M9a | stable | [wiki](wiki/Lookdev.md); needs a windowed editor |
| `capture_turntable` | Lookdev | M9a | stable | [wiki](wiki/Lookdev.md); needs a windowed editor |
| `capture_time_sequence` | Lookdev | M9a | stable | [wiki](wiki/Lookdev.md); needs a windowed editor (or a windowed game with `game: true`) |
| `capture_comparison` | Lookdev | M9a | stable | [wiki](wiki/Lookdev.md); captures need a windowed editor, image files do not |
| `analyze_image` | Lookdev | M9a | stable | [wiki](wiki/Lookdev.md); captures need a windowed editor, image files do not |
| `validate_shader` | Lookdev | M9a | stable | [wiki](wiki/Lookdev.md) |
| `setup_light_rig` | Lookdev | M9a | stable | [wiki](wiki/Lookdev.md) |
| `apply_look_preset` | Lookdev | M9a | stable | [wiki](wiki/Lookdev.md) |
| `list_shader_templates` | VFX | M9b | stable | [wiki](wiki/VFX.md); works without an editor |
| `create_shader_from_template` | VFX | M9b | stable | [wiki](wiki/VFX.md) |
| `add_post_process` | VFX | M9b | stable | [wiki](wiki/VFX.md); the effects show in the running game |
| `list_vfx_recipes` | VFX | M9b | stable | [wiki](wiki/VFX.md); works without an editor |
| `create_vfx` | VFX | M9b | stable | [wiki](wiki/VFX.md) |
| `set_vfx_params` | VFX | M9b | stable | [wiki](wiki/VFX.md) |
| `list_toolsets` | Toolsets | M9c | stable | [wiki](wiki/Toolsets.md); listed in every session; works without an editor |
| `enable_toolsets` | Toolsets | M9c | stable | [wiki](wiki/Toolsets.md); listed in every session; works without an editor |
| `find_tools` | Toolsets | M9d | stable | [wiki](wiki/Toolsets.md#finding-tools-find_tools); listed in every session; works without an editor |
| `call_tool` | Toolsets | M9d | stable | [wiki](wiki/Toolsets.md#calling-any-tool-call_tool); listed in every session; runs any tool by name |

## Count by milestone

| Milestone | Tools |
|---|---|
| M0 | 2 |
| M1 | 36 |
| M2 | 26 |
| M3 | 13 |
| M4 | 24 |
| M5 | 23 |
| M6 | 32 |
| M7 | 27 |
| M8 | 14 |
| Total | 197 |

Beyond parity: 19 tools (M7a: 1, M9a: 8, M9b: 6, M9c: 2, M9d: 2). Stable tools the server lists with the `full` profile: 210 (the parity list's 197 less its 6 deferred tools, plus the 19 beyond parity).
