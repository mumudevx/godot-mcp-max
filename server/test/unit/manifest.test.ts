import { z } from "zod";
import { describe, expect, it } from "vitest";
import {
  assertUniqueNames,
  compareVersions,
  defineTool,
  ManifestError,
  selectTools,
  type ToolDefinition,
} from "../../src/tools/manifest.js";
import { ALL_TOOLS } from "../../src/server.js";

function tool(name: string, toolset: string, status: ToolDefinition["status"]): ToolDefinition {
  return defineTool({
    name,
    toolset,
    status,
    title: name,
    description: name,
    input: z.object({}),
    handler: async () => ({}),
  });
}

const tools = [
  tool("a_stable_core", "core", "stable"),
  tool("b_wip_core", "core", "wip"),
  tool("c_stable_scene", "scene", "stable"),
  tool("d_deferred_scene", "scene", "deferred"),
  tool("e_wip_scene", "scene", "wip"),
];

const names = (list: ToolDefinition[]): string[] => list.map((t) => t.name);

describe("selectTools", () => {
  it("hides wip and deferred tools by default", () => {
    expect(names(selectTools(tools, { includeWip: false }))).toEqual(["a_stable_core", "c_stable_scene"]);
  });

  it("shows wip tools with the flag, never deferred ones", () => {
    expect(names(selectTools(tools, { includeWip: true }))).toEqual([
      "a_stable_core",
      "b_wip_core",
      "c_stable_scene",
      "e_wip_scene",
    ]);
  });

  it("limits to the requested toolsets", () => {
    expect(names(selectTools(tools, { includeWip: false, toolsets: ["scene"] }))).toEqual(["c_stable_scene"]);
    expect(names(selectTools(tools, { includeWip: true, toolsets: ["core"] }))).toEqual(["a_stable_core", "b_wip_core"]);
    expect(names(selectTools(tools, { includeWip: false, toolsets: ["nothing"] }))).toEqual([]);
  });

  it("rejects duplicate names", () => {
    const dup = [...tools, tool("a_stable_core", "scene", "wip")];
    expect(() => selectTools(dup, { includeWip: false })).toThrow(ManifestError);
    expect(() => assertUniqueNames(dup)).toThrow(/a_stable_core/);
  });
});

describe("the shipped manifest", () => {
  it("has unique names and exactly the one hundred and ninety-two M0 to M8 tools with their statuses", () => {
    expect(() => assertUniqueNames(ALL_TOOLS)).not.toThrow();
    expect(ALL_TOOLS.map((t) => [t.name, t.toolset, t.status])).toEqual([
      ["wait_for_editor", "core", "stable"],
      ["get_project_info", "core", "stable"],
      ["get_filesystem_tree", "core", "stable"],
      ["search_files", "core", "stable"],
      ["search_in_files", "core", "stable"],
      ["get_project_settings", "core", "stable"],
      ["uid_to_project_path", "core", "stable"],
      ["project_path_to_uid", "core", "stable"],
      ["set_project_setting", "core", "stable"],
      ["add_autoload", "core", "stable"],
      ["remove_autoload", "core", "stable"],
      ["get_input_actions", "core", "stable"],
      ["set_input_action", "core", "stable"],
      ["get_scene_tree", "scene", "stable"],
      ["get_scene_file_content", "scene", "stable"],
      ["create_scene", "scene", "stable"],
      ["open_scene", "scene", "stable"],
      ["delete_scene", "scene", "stable"],
      ["add_scene_instance", "scene", "stable"],
      ["save_scene", "scene", "stable"],
      ["play_scene", "scene", "stable"],
      ["stop_scene", "scene", "stable"],
      ["get_scene_exports", "scene", "stable"],
      ["add_node", "scene", "stable"],
      ["delete_node", "scene", "stable"],
      ["duplicate_node", "scene", "stable"],
      ["move_node", "scene", "stable"],
      ["rename_node", "scene", "stable"],
      ["update_property", "scene", "stable"],
      ["get_node_properties", "scene", "stable"],
      ["add_resource", "scene", "stable"],
      ["set_anchor_preset", "scene", "stable"],
      ["connect_signal", "scene", "stable"],
      ["disconnect_signal", "scene", "stable"],
      ["get_node_groups", "scene", "stable"],
      ["set_node_groups", "scene", "stable"],
      ["find_nodes_in_group", "scene", "stable"],
      ["get_editor_selection", "scene", "stable"],
      ["select_nodes", "scene", "stable"],
      ["clear_editor_selection", "scene", "stable"],
      ["list_scripts", "script", "stable"],
      ["read_script", "script", "stable"],
      ["create_script", "script", "stable"],
      ["edit_script", "script", "stable"],
      ["attach_script", "script", "stable"],
      ["validate_script", "script", "stable"],
      ["lint_gdscript", "script", "stable"],
      ["get_class_reference", "script", "stable"],
      ["get_open_scripts", "script", "stable"],
      ["close_script", "script", "stable"],
      ["reload_open_scripts", "script", "stable"],
      ["get_output_log", "editor", "stable"],
      ["get_editor_errors", "editor", "stable"],
      ["clear_output", "editor", "stable"],
      ["execute_editor_script", "editor", "stable"],
      ["get_signals", "editor", "stable"],
      ["get_unsaved_state", "editor", "stable"],
      ["save_all", "editor", "stable"],
      ["reload_project", "editor", "stable"],
      ["reload_plugin", "editor", "stable"],
      ["set_auto_dismiss", "editor", "stable"],
      ["show_editor_dock", "editor", "stable"],
      ["get_editor_camera", "editor", "stable"],
      ["set_editor_camera", "editor", "stable"],
      ["get_editor_screenshot", "editor", "stable"],
      ["compare_screenshots", "editor", "stable"],
      ["get_game_scene_tree", "runtime", "stable"],
      ["get_game_node_properties", "runtime", "stable"],
      ["batch_get_properties", "runtime", "stable"],
      ["set_game_node_property", "runtime", "stable"],
      ["execute_game_script", "runtime", "stable"],
      ["wait_for_node", "runtime", "stable"],
      ["find_nodes_by_script", "runtime", "stable"],
      ["get_autoload", "runtime", "stable"],
      ["get_performance_monitors", "runtime", "stable"],
      ["get_editor_performance", "runtime", "stable"],
      ["get_game_screenshot", "runtime", "stable"],
      ["capture_frames", "runtime", "stable"],
      ["record_frames", "runtime", "stable"],
      ["monitor_properties", "runtime", "stable"],
      ["watch_signals", "runtime", "stable"],
      ["set_game_speed", "runtime", "stable"],
      ["find_ui_elements", "runtime", "stable"],
      ["click_button_by_text", "runtime", "stable"],
      ["find_nearby_nodes", "runtime", "stable"],
      ["navigate_to", "runtime", "stable"],
      ["move_to", "runtime", "stable"],
      ["read_resource", "resource", "stable"],
      ["create_resource", "resource", "stable"],
      ["edit_resource", "resource", "stable"],
      ["get_resource_preview", "resource", "stable"],
      ["wait_for_import", "resource", "stable"],
      ["create_shader", "shader", "stable"],
      ["read_shader", "shader", "stable"],
      ["edit_shader", "shader", "stable"],
      ["assign_shader_material", "shader", "stable"],
      ["set_shader_param", "shader", "stable"],
      ["get_shader_params", "shader", "stable"],
      ["add_mesh_instance", "visual", "stable"],
      ["set_material_3d", "visual", "stable"],
      ["setup_lighting", "visual", "stable"],
      ["setup_environment", "visual", "stable"],
      ["setup_camera_3d", "visual", "stable"],
      ["add_gridmap", "visual", "stable"],
      ["get_gridmap_info", "visual", "stable"],
      ["focus_node", "visual", "stable"],
      ["create_particles", "visual", "stable"],
      ["set_particle_material", "visual", "stable"],
      ["set_particle_color_gradient", "visual", "stable"],
      ["apply_particle_preset", "visual", "stable"],
      ["get_particle_info", "visual", "stable"],
      ["simulate_key", "input", "stable"],
      ["simulate_mouse_click", "input", "stable"],
      ["simulate_mouse_move", "input", "stable"],
      ["simulate_action", "input", "stable"],
      ["simulate_sequence", "input", "stable"],
      ["start_recording", "input", "stable"],
      ["stop_recording", "input", "stable"],
      ["replay_recording", "input", "stable"],
      ["assert_node_state", "testing", "stable"],
      ["assert_screen_text", "testing", "stable"],
      ["run_test_scenario", "testing", "stable"],
      ["run_stress_test", "testing", "stable"],
      ["get_test_report", "testing", "stable"],
      ["list_animations", "animation", "stable"],
      ["create_animation", "animation", "stable"],
      ["add_animation_track", "animation", "stable"],
      ["set_animation_keyframe", "animation", "stable"],
      ["get_animation_info", "animation", "stable"],
      ["remove_animation", "animation", "stable"],
      ["create_animation_tree", "animation", "stable"],
      ["get_animation_tree_structure", "animation", "stable"],
      ["add_state_machine_state", "animation", "stable"],
      ["remove_state_machine_state", "animation", "stable"],
      ["add_state_machine_transition", "animation", "stable"],
      ["remove_state_machine_transition", "animation", "stable"],
      ["set_blend_tree_node", "animation", "stable"],
      ["set_tree_parameter", "animation", "stable"],
      ["setup_ik_modifier", "animation", "stable"],
      ["setup_collision", "physics", "stable"],
      ["set_physics_layers", "physics", "stable"],
      ["get_physics_layers", "physics", "stable"],
      ["add_raycast", "physics", "stable"],
      ["setup_physics_body", "physics", "stable"],
      ["get_collision_info", "physics", "stable"],
      ["setup_navigation_region", "navigation", "stable"],
      ["bake_navigation_mesh", "navigation", "stable"],
      ["setup_navigation_agent", "navigation", "stable"],
      ["set_navigation_layers", "navigation", "stable"],
      ["get_navigation_info", "navigation", "stable"],
      ["get_audio_bus_layout", "audio", "stable"],
      ["add_audio_bus", "audio", "stable"],
      ["set_audio_bus", "audio", "stable"],
      ["add_audio_bus_effect", "audio", "stable"],
      ["add_audio_player", "audio", "stable"],
      ["get_audio_info", "audio", "stable"],
      ["tilemap_set_cell", "tilemap", "stable"],
      ["tilemap_fill_rect", "tilemap", "stable"],
      ["tilemap_get_cell", "tilemap", "stable"],
      ["tilemap_clear", "tilemap", "stable"],
      ["tilemap_get_info", "tilemap", "stable"],
      ["tilemap_get_used_cells", "tilemap", "stable"],
      ["tilemap_setup_tileset", "tilemap", "stable"],
      ["create_theme", "ui", "stable"],
      ["set_theme_color", "ui", "stable"],
      ["set_theme_constant", "ui", "stable"],
      ["set_theme_font_size", "ui", "stable"],
      ["set_theme_stylebox", "ui", "stable"],
      ["get_theme_info", "ui", "stable"],
      ["setup_control", "ui", "stable"],
      ["add_virtual_joystick", "ui", "stable"],
      ["find_nodes_by_type", "batch", "stable"],
      ["find_signal_connections", "batch", "stable"],
      ["batch_set_property", "batch", "stable"],
      ["batch_add_nodes", "batch", "stable"],
      ["find_node_references", "batch", "stable"],
      ["get_scene_dependencies", "batch", "stable"],
      ["cross_scene_set_property", "batch", "stable"],
      ["find_unused_resources", "analysis", "stable"],
      ["analyze_signal_flow", "analysis", "stable"],
      ["analyze_scene_complexity", "analysis", "stable"],
      ["find_script_references", "analysis", "stable"],
      ["detect_circular_dependencies", "analysis", "stable"],
      ["get_project_statistics", "analysis", "stable"],
      ["get_godot_executable", "headless", "stable"],
      ["run_headless_scene", "headless", "stable"],
      ["run_headless_script", "headless", "stable"],
      ["run_gut_tests", "headless", "stable"],
      ["list_export_presets", "export", "stable"],
      ["get_export_info", "export", "stable"],
      ["export_project", "export", "stable"],
      ["export_patch_pck", "export", "stable"],
      ["capture_view_set", "lookdev", "stable"],
      ["capture_turntable", "lookdev", "stable"],
      ["capture_time_sequence", "lookdev", "stable"],
      ["capture_comparison", "lookdev", "stable"],
      ["analyze_image", "lookdev", "stable"],
      ["validate_shader", "lookdev", "stable"],
      ["setup_light_rig", "lookdev", "stable"],
      ["apply_look_preset", "lookdev", "stable"],
    ]);
    for (const t of ALL_TOOLS) expect(t.description.length).toBeGreaterThan(80);
  });
});

describe("compareVersions", () => {
  it("compares dotted versions with an optional status suffix", () => {
    expect(compareVersions("4.7.2-stable", "4.5")).toBe(1);
    expect(compareVersions("4.5", "4.5.0")).toBe(0);
    expect(compareVersions("4.4.1-stable", "4.5")).toBe(-1);
  });
});
