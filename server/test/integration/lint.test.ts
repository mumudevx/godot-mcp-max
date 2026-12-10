import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { ADDON_DIR, TEMP_PREFIX } from "../helpers/paths.js";
import { assertNoEditorsLeft, removeTestProject, runGodot } from "../helpers/godot.js";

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
    const imported = await runGodot(["--headless", "--path", project, "--import"], { projectDir: project });
    expect(imported.code, imported.output).toBe(0);
  });

  afterAll(() => {
    if (project) removeTestProject(project);
    assertNoEditorsLeft();
  });

  it("reports no warnings or errors in any addon script, with every warning treated as an error", async () => {
    const scripts = listScripts(ADDON_DIR);
    expect(scripts.length).toBeGreaterThanOrEqual(15);
    for (const required of ["core/variant_codec.gd", "core/paths.gd", "core/params.gd", "core/fuzzy.gd", "core/editor_files.gd", "commands/filesystem_commands.gd"]) {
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
});
