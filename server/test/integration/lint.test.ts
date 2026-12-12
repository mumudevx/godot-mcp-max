import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { ADDON_DIR, TEMP_PREFIX } from "../helpers/paths.js";
import { assertNoEditorsLeft, removeTestProject, runGodot } from "../helpers/godot.js";
import { godotAtLeast } from "../helpers/godot-version.js";

// Every analyzer warning at error level, including the opt-in static typing
// checks (untyped declarations, unsafe access, casts and arguments). Only the
// stylistic return_value_discarded and inferred_declaration stay off.
const WARNINGS = [
  "unassigned_variable", "unassigned_variable_op_assign", "unused_variable", "unused_local_constant",
  "unused_private_class_variable", "unused_parameter", "unused_signal", "shadowed_variable",
  "shadowed_variable_base_class", "shadowed_global_identifier", "unreachable_code", "unreachable_pattern",
  "standalone_expression", "standalone_ternary", "incompatible_ternary", "untyped_declaration",
  "unsafe_property_access", "unsafe_method_access", "unsafe_cast", "unsafe_call_argument", "unsafe_void_return",
  "static_called_on_instance", "missing_tool", "redundant_static_unload", "redundant_await", "missing_await",
  "assert_always_true", "assert_always_false", "integer_division", "narrowing_conversion",
  "int_as_enum_without_cast", "int_as_enum_without_match", "enum_variable_without_default", "empty_file",
  "deprecated_keyword", "confusable_identifier", "confusable_local_declaration", "confusable_local_usage",
  "confusable_capture_reassignment", "confusable_temporary_modification", "inference_on_variant",
  "native_method_override", "get_node_default_without_onready", "onready_with_export",
  "property_used_as_function", "constant_used_as_function", "function_used_as_property",
];

function listScripts(dir: string, base = dir): string[] {
  return fs.readdirSync(dir, { withFileTypes: true }).flatMap((entry) => {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) return listScripts(full, base);
    return entry.name.endsWith(".gd") ? [path.relative(base, full)] : [];
  });
}

describe("GDScript analyzer", () => {
  let project: string;

  beforeAll(async () => {
    project = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), TEMP_PREFIX)));
    fs.cpSync(ADDON_DIR, path.join(project, "addons", "godot_mcp_max"), { recursive: true });
    const settings = WARNINGS.map((w) => `gdscript/warnings/${w}=2`).join("\n");
    fs.writeFileSync(
      path.join(project, "project.godot"),
      `config_version=5\n\n[debug]\n\ngdscript/warnings/directory_rules={}\n${settings}\n`,
    );
    let imported = await runGodot(["--headless", "--path", project, "--import"], { projectDir: project });
    // The engine crashed while importing, which Godot 4.5 on macOS does now
    // and then at exit ("Pure virtual function called!", see
    // createTestProject). Again, a few times, as createTestProject does.
    for (let attempt = 1; imported.code === null && attempt < 5; attempt++) {
      console.warn(`godot --import of ${project} ended on signal ${imported.signal ?? "unknown"}; running it again.`);
      imported = await runGodot(["--headless", "--path", project, "--import"], { projectDir: project });
    }
    expect(imported.code, imported.output).toBe(0);
  });

  afterAll(() => {
    if (project) removeTestProject(project);
    assertNoEditorsLeft();
  });

  it("reports no warnings or errors in any addon script, with every warning treated as an error", async () => {
    const scripts = listScripts(ADDON_DIR);
    expect(scripts.length).toBeGreaterThanOrEqual(47);
    for (const required of [
      "core/variant_codec.gd", "core/paths.gd", "core/params.gd", "core/fuzzy.gd", "core/editor_files.gd",
      "core/value_parser.gd", "core/editor_ui.gd", "core/reserved_names.gd",
      "commands/filesystem_commands.gd", "commands/project_write_commands.gd", "commands/internal_project_commands.gd",
      "core/scene_access.gd", "core/undo.gd", "core/game_session.gd", "core/game_process.gd",
      "commands/scene_read_commands.gd", "commands/scene_commands.gd", "commands/scene_run_commands.gd",
      "commands/internal_scene_commands.gd",
      "core/node_rules.gd", "core/node_references.gd", "core/property_access.gd",
      "commands/node_commands.gd", "commands/node_property_commands.gd", "commands/node_link_commands.gd",
      "commands/selection_commands.gd",
      "core/launch_args.gd", "core/script_text.gd", "core/script_files.gd", "core/script_tabs.gd",
      "core/gd_diagnostics.gd", "core/class_docs.gd", "core/game_log.gd",
      "commands/script_commands.gd", "commands/script_check_commands.gd", "commands/script_editor_commands.gd",
      "commands/log_commands.gd", "commands/internal_script_commands.gd",
      "runtime/game_bridge.gd", "runtime/game_commands.gd", "runtime/game_exec.gd", "runtime/game_capture.gd",
      "runtime/game_logger.gd", "runtime/performance_monitors.gd",
      "commands/runtime_commands.gd", "commands/internal_runtime_commands.gd",
      "runtime/game_recorder.gd", "runtime/game_ui.gd", "runtime/game_world.gd", "runtime/game_testing.gd",
      "core/data_files.gd", "commands/testing_commands.gd",
      "core/animation_data.gd", "core/animation_edit.gd", "core/animation_tree_data.gd",
      "commands/animation_commands.gd", "commands/animation_tree_commands.gd", "commands/ik_commands.gd",
      "runtime/game_animation.gd",
      "core/layer_names.gd", "core/physics_data.gd", "runtime/game_systems.gd",
      "commands/physics_commands.gd", "commands/navigation_commands.gd", "commands/audio_commands.gd",
      "core/tilemap_data.gd", "core/theme_data.gd", "commands/tilemap_commands.gd", "commands/theme_commands.gd",
      "commands/control_commands.gd", "templates/virtual_joystick.gd",
      "core/control_layout.gd", "core/scene_text.gd", "core/script_scan.gd", "core/project_index.gd", "core/node_query.gd",
      "commands/batch_commands.gd", "commands/analysis_commands.gd",
      "headless/runner.gd",
      "core/pixel_font.gd", "core/image_sheet.gd", "core/lookdev_view.gd", "core/lookdev_render.gd",
      "core/effect_time.gd", "core/lookdev_presets.gd", "runtime/game_lookdev.gd",
      "commands/lookdev_capture_commands.gd", "commands/lookdev_commands.gd",
      "core/vfx_catalogue.gd", "core/vfx_textures.gd", "core/vfx_builder.gd", "commands/vfx_commands.gd",
      "commands/vfx_recipe_commands.gd", "templates/vfx_effect.gd", "templates/vfx_post_process.gd",
    ]) {
      expect(scripts.map((s) => s.split(path.sep).join("/"))).toContain(required);
    }
    const problems: string[] = [];
    for (const script of scripts) {
      const res = `res://addons/godot_mcp_max/${script.split(path.sep).join("/")}`;
      const result = await runGodot(["--headless", "--path", project, "--check-only", "--script", res], { projectDir: project });
      if (result.code !== 0 || /SCRIPT ERROR|Parse Error|WARNING|ERROR/.test(result.output)) {
        problems.push(`${res} (exit ${result.code}):\n${result.output}`);
      }
    }
    expect(problems).toEqual([]);
  });

  it("the reserved global constant names match the engine's own list", async () => {
    // Godot cannot enumerate its global constants from a script, so the
    // plugin ships the list, taken from the newest supported Godot (4.7). It
    // must equal what a 4.7 binary reports. Older versions have fewer
    // constants (4.5 and 4.6 lack the INT*/UINT* limits and JOY_BUTTON_MISC2 to MISC6); reserving a name an older
    // engine does not have is harmless, so there the engine's list only has
    // to be contained in the shipped one.
    const out = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), TEMP_PREFIX)));
    try {
      const dumped = await runGodot(["--headless", "--dump-extension-api"], { projectDir: out, cwd: out });
      expect(dumped.code, dumped.output).toBe(0);
      const api = JSON.parse(fs.readFileSync(path.join(out, "extension_api.json"), "utf8")) as {
        global_constants: Array<{ name: string }>;
        global_enums: Array<{ values: Array<{ name: string }> }>;
      };
      const engine = new Set([...api.global_constants.map((c) => c.name), ...api.global_enums.flatMap((e) => e.values.map((v) => v.name))]);
      const source = fs.readFileSync(path.join(ADDON_DIR, "core", "reserved_names.gd"), "utf8");
      const block = source.slice(source.indexOf("const GLOBAL_CONSTANTS"));
      const shipped = new Set([...block.matchAll(/"([A-Z0-9_]+)"/g)].map((m) => m[1] as string));
      if (godotAtLeast("4.7")) {
        expect([...shipped].sort()).toEqual([...engine].sort());
      } else {
        expect([...engine].filter((name) => !shipped.has(name)).sort()).toEqual([]);
      }
    } finally {
      removeTestProject(out);
    }
  });
});
