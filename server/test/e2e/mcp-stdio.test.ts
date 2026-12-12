import { spawn } from "node:child_process";
import fs from "node:fs";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { StdioClientTransport } from "@modelcontextprotocol/sdk/client/stdio.js";
import { ToolListChangedNotificationSchema, type CallToolResult } from "@modelcontextprotocol/sdk/types.js";
import { afterAll, afterEach, beforeAll, describe, expect, it } from "vitest";
import os from "node:os";
import path from "node:path";
import { assertNoEditorsLeft, createTestProject, removeTestProject, startEditor, trackGame, type GodotEditor } from "../helpers/godot.js";
import { writeGeneratedFiles } from "../helpers/project-tools.js";
import { addRuntimeFixture, RUNTIME_MAIN } from "../helpers/runtime-tools.js";
import { addResourceFixture, FLAT, RED, SHADED, USER_A } from "../helpers/resource-tools.js";
import { solidPng } from "../helpers/asset-files.js";
import { addVisualFixture, TILES } from "../helpers/visual-tools.js";
import { addInputFixture, INPUT_MAIN } from "../helpers/input-tools.js";
import { addPlaytestFixture, PLAYTEST_LEVEL, PLAYTEST_UI } from "../helpers/playtest-tools.js";
import { addAnimationFixture, CHARACTER, STAGE } from "../helpers/animation-tools.js";
import { addAudioFixture, addNavigationFixture, addPhysicsFixture, WORLD_2D, WORLD_3D } from "../helpers/systems-tools.js";
import { addTilemapFixture, addUiFixture, HUD, LEVEL, THEME, TILES as TILE_SET, TILES_PNG } from "../helpers/twod-tools.js";
import { BUILT_SERVER, TEMP_PREFIX } from "../helpers/paths.js";
import { RawClient } from "../helpers/raw-client.js";
import { godotAtLeast } from "../helpers/godot-version.js";
import { writeBatchProject, UNUSED_FILES } from "../helpers/batch-project.js";

let project: string;
const editors: GodotEditor[] = [];
const clients: Client[] = [];

beforeAll(async () => {
  if (!fs.existsSync(BUILT_SERVER)) throw new Error(`${BUILT_SERVER} is missing; run npm run build first.`);
  project = await createTestProject({ mutate: writeGeneratedFiles });
});

afterEach(async () => {
  while (clients.length > 0) await clients.pop()?.close();
});

afterAll(async () => {
  for (const editor of editors) await editor.stop();
  if (project) removeTestProject(project);
  assertNoEditorsLeft();
});

function serverEnv(): Record<string, string> {
  const env: Record<string, string> = {};
  for (const [key, value] of Object.entries(process.env)) {
    if (value !== undefined && !key.startsWith("GODOT_MCP_MAX_") && key !== "GODOT_PROJECT") env[key] = value;
  }
  return env;
}

/** The default profile is minimal; most tests here use tools of every toolset. */
const FULL = ["--profile", "full"];

async function connectClient(
  extraArgs: string[] = FULL,
  projectDir: string = project,
  extraEnv: Record<string, string> = {},
): Promise<Client> {
  const transport = new StdioClientTransport({
    command: process.execPath,
    args: [BUILT_SERVER, "--project", projectDir, ...extraArgs],
    env: { ...serverEnv(), ...extraEnv },
    stderr: "pipe",
  });
  const client = new Client({ name: "e2e-test", version: "0.0.0" });
  await client.connect(transport);
  clients.push(client);
  return client;
}

/** Listed whatever toolsets are on (toolset core). */
const ALWAYS_ON = ["call_tool", "enable_toolsets", "find_tools", "list_toolsets"];
const withAlwaysOn = (names: string[]): string[] => [...new Set([...names, ...ALWAYS_ON])].sort();

const CORE_TOOLS = [
  "add_autoload",
  "call_tool",
  "enable_toolsets",
  "find_tools",
  "get_filesystem_tree",
  "get_input_actions",
  "get_project_info",
  "get_project_settings",
  "list_toolsets",
  "project_path_to_uid",
  "remove_autoload",
  "search_files",
  "search_in_files",
  "set_input_action",
  "set_project_setting",
  "uid_to_project_path",
  "wait_for_editor",
];

const SCENE_TOOL_NAMES = [
  "add_scene_instance",
  "create_scene",
  "delete_scene",
  "get_scene_exports",
  "get_scene_file_content",
  "get_scene_tree",
  "open_scene",
  "play_scene",
  "save_scene",
  "stop_scene",
  "add_node",
  "delete_node",
  "duplicate_node",
  "move_node",
  "rename_node",
  "update_property",
  "get_node_properties",
  "add_resource",
  "set_anchor_preset",
  "connect_signal",
  "disconnect_signal",
  "get_node_groups",
  "set_node_groups",
  "find_nodes_in_group",
  "get_editor_selection",
  "select_nodes",
  "clear_editor_selection",
].sort();

const SCRIPT_TOOL_NAMES = [
  "attach_script",
  "close_script",
  "create_script",
  "edit_script",
  "get_class_reference",
  "get_open_scripts",
  "lint_gdscript",
  "list_scripts",
  "read_script",
  "reload_open_scripts",
  "validate_script",
];

const EDITOR_TOOL_NAMES = [
  "clear_output",
  "compare_screenshots",
  "execute_editor_script",
  "get_editor_camera",
  "get_editor_errors",
  "get_editor_screenshot",
  "get_output_log",
  "get_signals",
  "get_unsaved_state",
  "reload_plugin",
  "reload_project",
  "save_all",
  "set_auto_dismiss",
  "set_editor_camera",
  "show_editor_dock",
];

const RUNTIME_TOOL_NAMES = [
  "batch_get_properties",
  "capture_frames",
  "click_button_by_text",
  "execute_game_script",
  "find_nearby_nodes",
  "find_nodes_by_script",
  "find_ui_elements",
  "get_autoload",
  "get_editor_performance",
  "get_game_node_properties",
  "get_game_scene_tree",
  "get_game_screenshot",
  "get_performance_monitors",
  "monitor_properties",
  "move_to",
  "navigate_to",
  "record_frames",
  "set_game_node_property",
  "set_game_speed",
  "wait_for_node",
  "watch_signals",
];

const INPUT_TOOL_NAMES = [
  "replay_recording",
  "simulate_action",
  "simulate_key",
  "simulate_mouse_click",
  "simulate_mouse_move",
  "simulate_sequence",
  "start_recording",
  "stop_recording",
];

const TESTING_TOOL_NAMES = ["assert_node_state", "assert_screen_text", "get_test_report", "run_stress_test", "run_test_scenario"];

const ANIMATION_TOOL_NAMES = [
  "add_animation_track",
  "add_state_machine_state",
  "add_state_machine_transition",
  "create_animation",
  "create_animation_tree",
  "get_animation_info",
  "get_animation_tree_structure",
  "list_animations",
  "remove_animation",
  "remove_state_machine_state",
  "remove_state_machine_transition",
  "set_animation_keyframe",
  "set_blend_tree_node",
  "set_tree_parameter",
  "setup_ik_modifier",
];

const PHYSICS_TOOL_NAMES = ["add_raycast", "get_collision_info", "get_physics_layers", "set_physics_layers", "setup_collision", "setup_physics_body"];

const NAVIGATION_TOOL_NAMES = ["bake_navigation_mesh", "get_navigation_info", "set_navigation_layers", "setup_navigation_agent", "setup_navigation_region"];

const AUDIO_TOOL_NAMES = ["add_audio_bus", "add_audio_bus_effect", "add_audio_player", "get_audio_bus_layout", "get_audio_info", "set_audio_bus"];

const TILEMAP_TOOL_NAMES = ["tilemap_clear", "tilemap_fill_rect", "tilemap_get_cell", "tilemap_get_info", "tilemap_get_used_cells", "tilemap_set_cell", "tilemap_setup_tileset"];

const BATCH_TOOL_NAMES = ["batch_add_nodes", "batch_set_property", "cross_scene_set_property", "find_node_references", "find_nodes_by_type", "find_signal_connections", "get_scene_dependencies"];
const ANALYSIS_TOOL_NAMES = ["analyze_scene_complexity", "analyze_signal_flow", "detect_circular_dependencies", "find_script_references", "find_unused_resources", "get_project_statistics"];
const HEADLESS_TOOL_NAMES = ["get_godot_executable", "run_gut_tests", "run_headless_scene", "run_headless_script"];
const EXPORT_TOOL_NAMES = ["export_patch_pck", "export_project", "get_export_info", "list_export_presets"];
const LOOKDEV_TOOL_NAMES = [
  "analyze_image",
  "apply_look_preset",
  "capture_comparison",
  "capture_time_sequence",
  "capture_turntable",
  "capture_view_set",
  "setup_light_rig",
  "validate_shader",
];
const VFX_TOOL_NAMES = ["add_post_process", "create_shader_from_template", "create_vfx", "list_shader_templates", "list_vfx_recipes", "set_vfx_params"];
const UI_TOOL_NAMES = ["add_virtual_joystick", "create_theme", "get_theme_info", "set_theme_color", "set_theme_constant", "set_theme_font_size", "set_theme_stylebox", "setup_control"];

const RESOURCE_TOOL_NAMES = ["create_resource", "edit_resource", "get_resource_preview", "read_resource", "wait_for_import"];

const SHADER_TOOL_NAMES = ["assign_shader_material", "create_shader", "edit_shader", "get_shader_params", "read_shader", "set_shader_param"];

const VISUAL_TOOL_NAMES = [
  "add_gridmap",
  "add_mesh_instance",
  "apply_particle_preset",
  "create_particles",
  "focus_node",
  "get_gridmap_info",
  "get_particle_info",
  "set_material_3d",
  "set_particle_color_gradient",
  "set_particle_material",
  "setup_camera_3d",
  "setup_environment",
  "setup_lighting",
];

function errorText(result: CallToolResult): string {
  expect(result.isError).toBe(true);
  const first = result.content[0];
  return first?.type === "text" ? first.text : "";
}

/** Calls a tool that must fail with code; returns the error. */
async function expectRefused(client: Client, name: string, args: Record<string, unknown>, code: string): Promise<Record<string, unknown>> {
  const result = (await client.callTool({ name, arguments: args })) as CallToolResult;
  const error = (JSON.parse(errorText(result)) as { error: Record<string, unknown> }).error;
  expect(error.code, `${name}: ${JSON.stringify(error).slice(0, 400)}`).toBe(code);
  return error;
}

describe("MCP over stdio against a real editor", () => {
  it("tools/list with --profile full returns exactly the two hundred and ten stable tools, with input schemas", async () => {
    const client = await connectClient();
    const { tools } = await client.listTools();
    expect(tools.map((t) => t.name).sort()).toEqual(
      [...CORE_TOOLS, ...SCENE_TOOL_NAMES, ...SCRIPT_TOOL_NAMES, ...EDITOR_TOOL_NAMES, ...RUNTIME_TOOL_NAMES, ...RESOURCE_TOOL_NAMES, ...SHADER_TOOL_NAMES, ...VISUAL_TOOL_NAMES, ...INPUT_TOOL_NAMES, ...TESTING_TOOL_NAMES, ...ANIMATION_TOOL_NAMES, ...PHYSICS_TOOL_NAMES, ...NAVIGATION_TOOL_NAMES, ...AUDIO_TOOL_NAMES, ...TILEMAP_TOOL_NAMES, ...UI_TOOL_NAMES, ...BATCH_TOOL_NAMES, ...ANALYSIS_TOOL_NAMES, ...HEADLESS_TOOL_NAMES, ...EXPORT_TOOL_NAMES, ...LOOKDEV_TOOL_NAMES, ...VFX_TOOL_NAMES].sort(),
    );
    expect(tools).toHaveLength(210);
    const schema = (name: string): Record<string, unknown> => tools.find((t) => t.name === name)?.inputSchema.properties ?? {};
    expect(schema("get_filesystem_tree")).toMatchObject({
      path: { type: "string", default: "res://" },
      max_depth: { type: "integer", minimum: 1, maximum: 20, default: 3 },
      max_entries: { type: "integer", minimum: 1, maximum: 10000, default: 2000 },
      include: { type: "array" },
      exclude: { type: "array" },
      include_hidden: { type: "boolean", default: false },
      include_import_files: { type: "boolean", default: false },
    });
    expect(schema("search_files")).toMatchObject({
      query: { type: "string", minLength: 1 },
      match: { enum: ["substring", "glob", "fuzzy"], default: "substring" },
      limit: { type: "integer", minimum: 1, maximum: 1000, default: 100 },
    });
    expect(schema("search_in_files")).toMatchObject({
      context_lines: { type: "integer", minimum: 0, maximum: 5, default: 0 },
      limit: { type: "integer", minimum: 1, maximum: 2000, default: 200 },
    });
    expect(schema("get_project_settings")).toMatchObject({
      changed_only: { type: "boolean", default: true },
      limit: { type: "integer", minimum: 1, maximum: 2000, default: 300 },
    });
    expect(tools.find((t) => t.name === "uid_to_project_path")?.inputSchema.required).toEqual(["uid"]);
    expect(schema("set_project_setting")).toMatchObject({ name: { type: "string", minLength: 1 }, reset: { type: "boolean", default: false } });
    expect(schema("set_project_setting")).toHaveProperty("value");
    expect(tools.find((t) => t.name === "set_project_setting")?.inputSchema.required).toEqual(["name"]);
    expect(schema("add_autoload")).toMatchObject({
      name: { type: "string", pattern: "^[A-Za-z_][A-Za-z0-9_]*$" },
      path: { type: "string", minLength: 1 },
      singleton: { type: "boolean", default: true },
      replace: { type: "boolean", default: false },
    });
    expect(tools.find((t) => t.name === "add_autoload")?.inputSchema.required).toEqual(["name", "path"]);
    expect(tools.find((t) => t.name === "remove_autoload")?.inputSchema.required).toEqual(["name"]);
    expect(tools.find((t) => t.name === "project_path_to_uid")?.inputSchema.required).toEqual(["path"]);
    const wait = tools.find((t) => t.name === "wait_for_editor");
    expect(wait?.inputSchema).toMatchObject({
      type: "object",
      properties: { timeout_seconds: { type: "number", minimum: 1, maximum: 600, default: 60 } },
    });
    const info = tools.find((t) => t.name === "get_project_info");
    expect(info?.inputSchema).toMatchObject({ type: "object" });
    expect(Object.keys(info?.inputSchema.properties ?? {})).toEqual([]);
  });

  it("--toolsets with an unknown toolset lists only the four always-on tools", async () => {
    const client = await connectClient(["--toolsets", "no_such_toolset"]);
    expect((await client.listTools()).tools.map((t) => t.name).sort()).toEqual(ALWAYS_ON);
  });

  it("enable_toolsets over stdio: the client gets tools/list_changed and the list changes; a tool that is off is refused", async () => {
    const client = await connectClient(["--profile", "minimal"]);
    let changed = 0;
    client.setNotificationHandler(ToolListChangedNotificationSchema, () => {
      changed++;
    });
    const before = (await client.listTools()).tools.map((t) => t.name);
    expect(before).toHaveLength(70);
    expect(before).not.toContain("create_vfx");
    const refused = (await client.callTool({ name: "create_vfx", arguments: { recipe: "torch" } })) as CallToolResult;
    expect(refused.isError).toBe(true);
    expect(JSON.parse(errorText(refused)).error).toMatchObject({ code: "toolset_disabled", hint: expect.stringContaining("enable_toolsets") });
    const enabled = (await client.callTool({ name: "enable_toolsets", arguments: { enable: ["vfx"] } })) as CallToolResult;
    expect(enabled.structuredContent).toMatchObject({ enabled: ["vfx"], tools_before: 70, tools_after: 76 });
    await expect.poll(() => changed).toBe(1);
    const after = (await client.listTools()).tools.map((t) => t.name);
    expect(after.sort()).toEqual(withAlwaysOn([...before, ...VFX_TOOL_NAMES]));
    const listed = (await client.callTool({ name: "list_toolsets", arguments: {} })) as CallToolResult;
    expect(listed.structuredContent).toMatchObject({ profile: "minimal", enabled_tools: 76, total_tools: 210 });
  });

  it("the default start is the minimal profile plus find_tools and call_tool; the instructions say how to find the rest", async () => {
    const client = await connectClient([]);
    const names = (await client.listTools()).tools.map((t) => t.name).sort();
    expect(names).toEqual(withAlwaysOn([...CORE_TOOLS, ...SCENE_TOOL_NAMES, ...SCRIPT_TOOL_NAMES, ...EDITOR_TOOL_NAMES]));
    expect(names).toHaveLength(70);
    const listed = (await client.callTool({ name: "list_toolsets", arguments: {} })) as CallToolResult;
    expect(listed.structuredContent).toMatchObject({ profile: "minimal", enabled_tools: 70, total_tools: 210 });
    const instructions = client.getInstructions() ?? "";
    expect(instructions).toContain("210 tools");
    expect(instructions).toContain("lists 70 of them (the minimal profile)");
    expect(instructions).toContain("find_tools");
    expect(instructions).toContain("call_tool");
  });

  it("find_tools over stdio finds a tool that is off; with enable: true the list grows and tools/list_changed arrives", async () => {
    const client = await connectClient([]);
    let changed = 0;
    client.setNotificationHandler(ToolListChangedNotificationSchema, () => {
      changed++;
    });
    const found = (await client.callTool({ name: "find_tools", arguments: { query: "make sparks when the sword hits" } })) as CallToolResult;
    expect(found.isError).toBeFalsy();
    const result = found.structuredContent as { tools: Array<{ name: string; toolset: string; enabled: boolean }>; hint: string };
    expect(result.tools.slice(0, 3).map((t) => t.name)).toContain("create_vfx");
    expect(result.tools.find((t) => t.name === "create_vfx")).toMatchObject({ toolset: "vfx", enabled: false });
    expect(result.hint).toContain("enable_toolsets");
    expect(changed).toBe(0);
    const enabled = (await client.callTool({ name: "find_tools", arguments: { query: "make sparks when the sword hits", limit: 2, enable: true } })) as CallToolResult;
    expect(enabled.structuredContent).toMatchObject({ enabled_now: ["vfx"], tools_before: 70, tools_after: 76 });
    await expect.poll(() => changed).toBe(1);
    expect((await client.listTools()).tools.map((t) => t.name).sort()).toEqual(withAlwaysOn([...CORE_TOOLS, ...SCENE_TOOL_NAMES, ...SCRIPT_TOOL_NAMES, ...EDITOR_TOOL_NAMES, ...VFX_TOOL_NAMES]));
  });

  it("call_tool over stdio: a tool that is off runs and returns what a direct call returns; bad arguments and unknown names", async () => {
    const client = await connectClient([]);
    let changed = 0;
    client.setNotificationHandler(ToolListChangedNotificationSchema, () => {
      changed++;
    });
    const viaCall = (await client.callTool({ name: "call_tool", arguments: { name: "list_vfx_recipes", arguments: { category: "fire" } } })) as CallToolResult;
    expect(viaCall.isError).toBeFalsy();
    expect((viaCall.structuredContent as { recipes: Array<{ name: string }> }).recipes.map((r) => r.name).sort()).toEqual(["campfire", "fire_trail", "torch"]);
    await expect.poll(() => changed).toBe(1);
    const direct = (await client.callTool({ name: "list_vfx_recipes", arguments: { category: "fire" } })) as CallToolResult;
    expect(viaCall).toEqual(direct);

    // Bad arguments: the same validation error as a direct call, from a session where the tool is off.
    const other = await connectClient([]);
    const badViaCall = (await other.callTool({ name: "call_tool", arguments: { name: "list_vfx_recipes", arguments: { category: "ui_2d" } } })) as CallToolResult;
    const badDirect = (await client.callTool({ name: "list_vfx_recipes", arguments: { category: "ui_2d" } })) as CallToolResult;
    expect(badDirect.isError).toBe(true);
    expect(badViaCall).toEqual(badDirect);

    const unknown = (await client.callTool({ name: "call_tool", arguments: { name: "tilemap_set_cells", arguments: {} } })) as CallToolResult;
    expect(JSON.parse(errorText(unknown)).error).toMatchObject({ code: "not_found", data: { nearest: expect.arrayContaining(["tilemap_set_cell"]) } });
  });

  it("--profile ci lists the headless, export, testing and analysis tools; an unknown profile stops the server", async () => {
    const ci = await connectClient(["--profile", "ci"]);
    expect((await ci.listTools()).tools.map((t) => t.name).sort()).toEqual(
      withAlwaysOn([...HEADLESS_TOOL_NAMES, ...EXPORT_TOOL_NAMES, ...TESTING_TOOL_NAMES, ...ANALYSIS_TOOL_NAMES]),
    );
    await expect(connectClient(["--profile", "tiny"])).rejects.toThrow();
  });

  it("--toolsets core hides the scene tools, and --toolsets scene lists only them", async () => {
    const core = await connectClient(["--toolsets", "core"]);
    expect((await core.listTools()).tools.map((t) => t.name).sort()).toEqual(withAlwaysOn(CORE_TOOLS));
    const scene = await connectClient(["--toolsets", "scene"]);
    expect((await scene.listTools()).tools.map((t) => t.name).sort()).toEqual(withAlwaysOn(SCENE_TOOL_NAMES));
    const script = await connectClient(["--toolsets", "script"]);
    expect((await script.listTools()).tools.map((t) => t.name).sort()).toEqual(withAlwaysOn(SCRIPT_TOOL_NAMES));
    const editor = await connectClient(["--toolsets", "editor"]);
    expect((await editor.listTools()).tools.map((t) => t.name).sort()).toEqual(withAlwaysOn(EDITOR_TOOL_NAMES));
    const runtime = await connectClient(["--toolsets", "runtime"]);
    expect((await runtime.listTools()).tools.map((t) => t.name).sort()).toEqual(withAlwaysOn(RUNTIME_TOOL_NAMES));
    const resource = await connectClient(["--toolsets", "resource"]);
    expect((await resource.listTools()).tools.map((t) => t.name).sort()).toEqual(withAlwaysOn(RESOURCE_TOOL_NAMES));
    const shader = await connectClient(["--toolsets", "shader"]);
    expect((await shader.listTools()).tools.map((t) => t.name).sort()).toEqual(withAlwaysOn(SHADER_TOOL_NAMES));
    const visual = await connectClient(["--toolsets", "visual"]);
    expect((await visual.listTools()).tools.map((t) => t.name).sort()).toEqual(withAlwaysOn(VISUAL_TOOL_NAMES));
    const input = await connectClient(["--toolsets", "input"]);
    expect((await input.listTools()).tools.map((t) => t.name).sort()).toEqual(withAlwaysOn(INPUT_TOOL_NAMES));
    const both = await connectClient(["--toolsets", "input,runtime"]);
    expect((await both.listTools()).tools.map((t) => t.name).sort()).toEqual(withAlwaysOn([...INPUT_TOOL_NAMES, ...RUNTIME_TOOL_NAMES].sort()));
    const testing = await connectClient(["--toolsets", "testing"]);
    expect((await testing.listTools()).tools.map((t) => t.name).sort()).toEqual(withAlwaysOn(TESTING_TOOL_NAMES));
    const animation = await connectClient(["--toolsets", "animation"]);
    expect((await animation.listTools()).tools.map((t) => t.name).sort()).toEqual(withAlwaysOn(ANIMATION_TOOL_NAMES));
    const systems = await connectClient(["--toolsets", "physics,navigation,audio"]);
    expect((await systems.listTools()).tools.map((t) => t.name).sort()).toEqual(withAlwaysOn([...PHYSICS_TOOL_NAMES, ...NAVIGATION_TOOL_NAMES, ...AUDIO_TOOL_NAMES].sort()));
    const twoD = await connectClient(["--toolsets", "tilemap,ui"]);
    expect((await twoD.listTools()).tools.map((t) => t.name).sort()).toEqual(withAlwaysOn([...TILEMAP_TOOL_NAMES, ...UI_TOOL_NAMES].sort()));
    const refactoring = await connectClient(["--toolsets", "batch,analysis"]);
    expect((await refactoring.listTools()).tools.map((t) => t.name).sort()).toEqual(withAlwaysOn([...BATCH_TOOL_NAMES, ...ANALYSIS_TOOL_NAMES].sort()));
    const headless = await connectClient(["--toolsets", "headless,export"]);
    expect((await headless.listTools()).tools.map((t) => t.name).sort()).toEqual(withAlwaysOn([...HEADLESS_TOOL_NAMES, ...EXPORT_TOOL_NAMES].sort()));
    const lookdev = await connectClient(["--toolsets", "lookdev"]);
    expect((await lookdev.listTools()).tools.map((t) => t.name).sort()).toEqual(withAlwaysOn(LOOKDEV_TOOL_NAMES));
    const vfx = await connectClient(["--toolsets", "vfx"]);
    expect((await vfx.listTools()).tools.map((t) => t.name).sort()).toEqual(withAlwaysOn(VFX_TOOL_NAMES));
  });

  it("wait_for_editor with a 2 s timeout and no editor names the missing endpoint file", async () => {
    const client = await connectClient();
    const started = Date.now();
    const result = (await client.callTool({ name: "wait_for_editor", arguments: { timeout_seconds: 2 } })) as CallToolResult;
    const elapsed = Date.now() - started;
    const text = errorText(result);
    const parsed = JSON.parse(text) as { error: { code: string; message: string; hint: string } };
    expect(parsed.error.code).toBe("timeout");
    expect(parsed.error.message).toContain("endpoint_missing");
    expect(parsed.error.message).toContain("endpoint.json");
    expect(parsed.error.hint).toBeTruthy();
    expect(elapsed).toBeGreaterThanOrEqual(1_900);
    expect(elapsed).toBeLessThan(5_000);
  });

  it("wait_for_editor succeeds when the editor starts during a longer wait; both tools return structuredContent", async () => {
    const client = await connectClient();
    const waiting = client.callTool({ name: "wait_for_editor", arguments: { timeout_seconds: 60 } });
    await new Promise((r) => setTimeout(r, 1_000));
    const editor = await startEditor({ projectDir: project });
    editors.push(editor);
    const result = (await waiting) as CallToolResult;
    expect(result.isError).toBeFalsy();
    const waited = result.structuredContent as Record<string, unknown>;
    expect(waited).toMatchObject({
      protocol: 1,
      plugin_version: "0.1.0",
      godot_version: editor.endpoint?.godot_version,
      project_path: project,
      headless: true,
    });
    expect(waited.waited_seconds as number).toBeGreaterThanOrEqual(1);
    const firstBlock = result.content[0];
    expect(firstBlock?.type === "text" && JSON.parse(firstBlock.text)).toEqual(waited);

    const info = (await client.callTool({ name: "get_project_info", arguments: {} })) as CallToolResult;
    expect(info.isError).toBeFalsy();
    expect(info.structuredContent).toMatchObject({
      name: "MCP Max Fixture",
      project_path: project,
      main_scene: "res://main.tscn",
      main_scene_uid: "uid://b8mcpmaxmain1",
      autoloads: [
        { name: "Game", path: "res://game.gd", singleton: true },
        { name: "Settings", path: "res://settings.gd", singleton: false },
      ],
      headless: true,
    });
  });

  it("call_tool runs an editor tool whose toolset is off with the result of a direct call", async () => {
    const client = await connectClient([]);
    const waited = (await client.callTool({ name: "wait_for_editor", arguments: { timeout_seconds: 60 } })) as CallToolResult;
    expect(waited.isError, JSON.stringify(waited)).toBeFalsy();
    const args = { dimension: "2d", include_usage: false };
    const viaCall = (await client.callTool({ name: "call_tool", arguments: { name: "get_physics_layers", arguments: args } })) as CallToolResult;
    expect(viaCall.isError, JSON.stringify(viaCall)).toBeFalsy();
    const direct = (await client.callTool({ name: "get_physics_layers", arguments: args })) as CallToolResult;
    expect(viaCall).toEqual(direct);
  });

  it("each project read tool works through the MCP client", async () => {
    const client = await connectClient();
    const call = async (name: string, args: Record<string, unknown>): Promise<Record<string, unknown>> => {
      const result = (await client.callTool({ name, arguments: args })) as CallToolResult;
      expect(result.isError, `${name}: ${JSON.stringify(result.content)}`).toBeFalsy();
      const first = result.content[0];
      expect(first?.type === "text" && JSON.parse(first.text)).toEqual(result.structuredContent);
      return result.structuredContent as Record<string, unknown>;
    };
    expect(await call("get_filesystem_tree", { path: "res://scenes" })).toEqual({
      root: {
        name: "scenes",
        path: "res://scenes",
        dirs: [{ name: "ui", path: "res://scenes/ui", dirs: [], files: [{ name: "hud.tscn", type: "PackedScene" }], file_count: 1 }],
        files: [{ name: "level_one.tscn", type: "PackedScene" }],
        file_count: 1,
      },
      total_entries: 3,
      returned_entries: 3,
      truncated: false,
    });
    expect(await call("search_files", { query: "**/*.tscn", match: "glob" })).toEqual({
      matches: [
        { path: "res://main.tscn", type: "PackedScene" },
        { path: "res://scenes/level_one.tscn", type: "PackedScene" },
        { path: "res://scenes/ui/hud.tscn", type: "PackedScene" },
      ],
      total: 3,
      truncated: false,
    });
    expect(await call("search_in_files", { query: "health", path: "res://docs", whole_word: true })).toEqual({
      matches: [
        { path: "res://docs/notes.txt", line: 2, column: 5, text: "The health of the player is tracked in scripts/player.gd." },
        { path: "res://docs/notes.txt", line: 3, column: 24, text: "healthy, unhealthy and health are different words." },
      ],
      files_searched: 2,
      files_matched: 1,
      skipped: 0,
      truncated: false,
    });
    expect(await call("get_project_settings", { keys: ["display/window/size/viewport_width", "missing/key"] })).toEqual({
      settings: { "display/window/size/viewport_width": { value: 1280, type: "int", default: 1152, changed: true } },
      total: 1,
      truncated: false,
      missing: ["missing/key"],
    });
    expect(await call("uid_to_project_path", { uid: "uid://c1mcpmaxlvl1" })).toEqual({ uid: "uid://c1mcpmaxlvl1", path: "res://scenes/level_one.tscn" });
    expect(await call("project_path_to_uid", { path: "scripts/player.gd" })).toEqual({ path: "res://scripts/player.gd", uid: "uid://b3mcpmaxplyr" });
    const missing = (await client.callTool({ name: "project_path_to_uid", arguments: { path: "res://nope.gd" } })) as CallToolResult;
    expect(JSON.parse(errorText(missing)).error).toMatchObject({ code: "not_found", data: { path: "res://nope.gd" } });
  });

  it("each project write tool works through the MCP client", async () => {
    const client = await connectClient();
    const call = async (name: string, args: Record<string, unknown>): Promise<Record<string, unknown>> => {
      const result = (await client.callTool({ name, arguments: args })) as CallToolResult;
      expect(result.isError, `${name}: ${JSON.stringify(result.content)}`).toBeFalsy();
      const first = result.content[0];
      expect(first?.type === "text" && JSON.parse(first.text)).toEqual(result.structuredContent);
      return result.structuredContent as Record<string, unknown>;
    };
    expect(await call("set_project_setting", { name: "display/window/size/viewport_width", value: "1600" })).toEqual({
      name: "display/window/size/viewport_width",
      old_value: 1280,
      old_type: "int",
      value: 1600,
      type: "int",
      default: 1152,
      changed: true,
      saved: true,
      restart_required: false,
    });
    expect(fs.readFileSync(`${project}/project.godot`, "utf8")).toContain("window/size/viewport_width=1600");
    expect(await call("add_autoload", { name: "E2eAutoload", path: "settings.gd" })).toEqual({
      name: "E2eAutoload",
      path: "res://settings.gd",
      singleton: true,
      order: 2,
      replaced: false,
    });
    expect(fs.readFileSync(`${project}/project.godot`, "utf8")).toContain('E2eAutoload="*res://settings.gd"');
    expect(await call("remove_autoload", { name: "E2eAutoload" })).toEqual({ name: "E2eAutoload", path: "res://settings.gd", singleton: true, removed: true });
    expect(fs.readFileSync(`${project}/project.godot`, "utf8")).not.toContain("E2eAutoload");
    const missing = (await client.callTool({ name: "remove_autoload", arguments: { name: "E2eAutoload" } })) as CallToolResult;
    expect(JSON.parse(errorText(missing)).error).toMatchObject({ code: "not_found", data: { autoloads: ["Game", "Settings"] } });
    const dup = (await client.callTool({ name: "add_autoload", arguments: { name: "Game", path: "res://game.gd" } })) as CallToolResult;
    expect(JSON.parse(errorText(dup)).error).toMatchObject({ code: "already_exists" });
    const bad = (await client.callTool({ name: "set_project_setting", arguments: { name: "display/window/size/viewport_width", value: "wide" } })) as CallToolResult;
    expect(JSON.parse(errorText(bad)).error).toMatchObject({ code: "invalid_params", hint: expect.stringContaining("value: expected int") as string });
  });

  it("each scene tool works through the MCP client", async () => {
    const client = await connectClient();
    const call = async (name: string, args: Record<string, unknown>): Promise<Record<string, unknown>> => {
      const result = (await client.callTool({ name, arguments: args })) as CallToolResult;
      expect(result.isError, `${name}: ${JSON.stringify(result.content)}`).toBeFalsy();
      const first = result.content[0];
      expect(first?.type === "text" && JSON.parse(first.text)).toEqual(result.structuredContent);
      return result.structuredContent as Record<string, unknown>;
    };
    // Games started from this editor run headless.
    await call("set_project_setting", { name: "editor/run/main_run_args", value: "--headless" });
    try {
      expect(await call("create_scene", { path: "res://e2e/arena.tscn", root_type: "Node2D" })).toMatchObject({
        path: "res://e2e/arena.tscn",
        root: { name: "Arena", type: "Node2D" },
        opened: true,
        overwritten: false,
      });
      expect(await call("add_scene_instance", { instance: "res://scenes/level_one.tscn" })).toEqual({
        path: "LevelOne",
        name: "LevelOne",
        type: "Node2D",
        instance: "res://scenes/level_one.tscn",
        parent: ".",
        index: 0,
        scene: "res://e2e/arena.tscn",
        unsaved: true,
        undo_action: "Add instance of level_one.tscn",
      });
      expect(await call("get_scene_tree", {})).toEqual({
        scene: "res://e2e/arena.tscn",
        unsaved: true,
        root: {
          name: "Arena",
          type: "Node2D",
          path: ".",
          children: [{ name: "LevelOne", type: "Node2D", path: "LevelOne", instance: "res://scenes/level_one.tscn", instance_children: 1, children: [] }],
        },
        total_nodes: 2,
        returned_nodes: 2,
        truncated: false,
      });
      expect(await call("save_scene", {})).toEqual({ path: "res://e2e/arena.tscn", saved: true, was_unsaved: true });
      const content = await call("get_scene_file_content", { path: "res://e2e/arena.tscn" });
      expect(content.content).toBe(fs.readFileSync(`${project}/e2e/arena.tscn`, "utf8"));
      expect(content.content).toMatch(/\[node name="LevelOne" parent="\."[^\]]*instance=ExtResource\(/);
      expect(await call("get_scene_exports", { path: "res://scenes/level_one.tscn" })).toEqual({ path: "res://scenes/level_one.tscn", nodes: [] });
      expect(await call("open_scene", { path: "res://main.tscn" })).toMatchObject({ path: "res://main.tscn", already_open: true, node_count: 1 });
      const played = await call("play_scene", { mode: "custom", path: "res://e2e/arena.tscn" });
      expect(played).toMatchObject({ playing: true, mode: "custom", scene: "res://e2e/arena.tscn", restarted: false, saved_before_play: [] });
      if (typeof played.pid === "number") trackGame(played.pid, project);
      expect(await call("stop_scene", {})).toEqual({ was_playing: true, stopped: true });
      expect(await call("delete_scene", { path: "res://e2e/arena.tscn", permanent: true })).toEqual({
        path: "res://e2e/arena.tscn",
        deleted: true,
        trashed: false,
        was_open: true,
        dependents: [],
      });
      expect(fs.existsSync(`${project}/e2e/arena.tscn`)).toBe(false);
      const noScene = (await client.callTool({ name: "get_scene_tree", arguments: { scene: "res://e2e/arena.tscn" } })) as CallToolResult;
      expect(JSON.parse(errorText(noScene)).error).toMatchObject({ code: "not_found" });
    } finally {
      await call("set_project_setting", { name: "editor/run/main_run_args", reset: true });
    }
  });

  it("each node tool works through the MCP client", async () => {
    const client = await connectClient();
    const call = async (name: string, args: Record<string, unknown>): Promise<Record<string, unknown>> => {
      const result = (await client.callTool({ name, arguments: args })) as CallToolResult;
      expect(result.isError, `${name}: ${JSON.stringify(result.content)}`).toBeFalsy();
      const first = result.content[0];
      expect(first?.type === "text" && JSON.parse(first.text)).toEqual(result.structuredContent);
      return result.structuredContent as Record<string, unknown>;
    };
    const scene = "res://e2e/nodes.tscn";
    await call("create_scene", { path: scene, root_type: "Node2D" });
    expect(await call("add_node", { type: "Sprite2D", name: "Hero", properties: { position: [4, 5] } })).toMatchObject({ path: "Hero", type: "Sprite2D", undo_action: "Add node Hero" });
    expect(await call("update_property", { path: "Hero", property: "modulate", value: "red" })).toMatchObject({
      changes: [{ property: "modulate", old_value: "Color(1, 1, 1, 1)", value: "Color(1, 0, 0, 1)", type: "Color" }],
    });
    expect(await call("get_node_properties", { path: "Hero" })).toMatchObject({
      type: "Sprite2D",
      properties: { position: { value: "Vector2(4, 5)" }, modulate: { value: "Color(1, 0, 0, 1)" } },
    });
    await call("add_node", { type: "Area2D", name: "Zone" });
    await call("add_node", { type: "CollisionShape2D", parent: "Zone" });
    expect(await call("add_resource", { path: "Zone/CollisionShape2D", property: "shape", type: "CircleShape2D", properties: { radius: 8 } })).toMatchObject({
      resource: { class: "CircleShape2D" },
      replaced: false,
    });
    await call("add_node", { type: "Control", name: "Hud" });
    expect(await call("set_anchor_preset", { path: "Hud", preset: "full_rect" })).toMatchObject({ anchors: { left: 0, top: 0, right: 1, bottom: 1 } });
    expect(await call("connect_signal", { source: "Zone", signal: "body_entered", target: "Hud", method: "hide", unbinds: 1 })).toMatchObject({ method_exists: true, unbinds: 1 });
    expect(await call("disconnect_signal", { source: "Zone", signal: "body_entered", target: "Hud", method: "hide" })).toMatchObject({ unbinds: 1 });
    expect(await call("set_node_groups", { path: "Hero", add: ["heroes"] })).toMatchObject({ added: ["heroes"] });
    expect(await call("get_node_groups", { path: "Hero" })).toEqual({ path: "Hero", groups: [{ name: "heroes", source: "scene", global: false }] });
    expect(await call("find_nodes_in_group", { group: "heroes" })).toMatchObject({ nodes: [{ path: "Hero", name: "Hero", type: "Sprite2D" }], total: 1 });
    expect(await call("duplicate_node", { path: "Hero" })).toMatchObject({ path: "Hero2", source: "Hero" });
    expect(await call("move_node", { path: "Hero2", parent: "Zone" })).toMatchObject({ path: "Zone/Hero2", old_path: "Hero2" });
    expect(await call("rename_node", { path: "Zone/Hero2", name: "Sidekick" })).toMatchObject({ path: "Zone/Sidekick", old_name: "Hero2" });
    expect(await call("select_nodes", { paths: ["Hero", "Zone/Sidekick"] })).toMatchObject({ selected: ["Hero", "Zone/Sidekick"], inspected: "Hero" });
    expect(await call("get_editor_selection", {})).toMatchObject({ scene, nodes: [{ path: "Hero" }, { path: "Zone/Sidekick" }] });
    expect(await call("clear_editor_selection", {})).toEqual({ cleared: 2 });
    expect(await call("delete_node", { path: "Zone/Sidekick" })).toMatchObject({ path: "Zone/Sidekick", descendants: 0 });
    await call("save_scene", {});
    const text = fs.readFileSync(`${project}/e2e/nodes.tscn`, "utf8");
    expect(text).toContain('[node name="Hero" type="Sprite2D" parent="."');
    expect(text).toContain("CircleShape2D");
    await call("delete_scene", { path: scene, permanent: true });
  });

  it("each script and log tool works through the MCP client", async () => {
    const client = await connectClient();
    const call = async (name: string, args: Record<string, unknown>): Promise<Record<string, unknown>> => {
      const result = (await client.callTool({ name, arguments: args })) as CallToolResult;
      expect(result.isError, `${name}: ${JSON.stringify(result.content)}`).toBeFalsy();
      const first = result.content[0];
      expect(first?.type === "text" && JSON.parse(first.text)).toEqual(result.structuredContent);
      return result.structuredContent as Record<string, unknown>;
    };
    const editor = editors[editors.length - 1] as GodotEditor;
    const endpoint = editor.endpoint as { port: number; token: string };
    const raw = await RawClient.authenticated(endpoint.port, endpoint.token);
    try {
      const path = "res://e2e/tools/mover.gd";
      expect(await call("create_script", { path, extends: "Node2D", class_name: "E2eMover" })).toMatchObject({ path, created: true, class_registered: true, valid: true });
      expect(await call("list_scripts", { path: "res://e2e/tools" })).toMatchObject({ scripts: [{ path, class_name: "E2eMover", extends: "Node2D" }], total: 1 });
      const read = await call("read_script", { path });
      expect(read).toMatchObject({ content: "class_name E2eMover\nextends Node2D\n", total_lines: 2 });
      expect(
        await call("edit_script", { path, expected_revision: read.revision, replacements: [{ old_text: "extends Node2D\n", new_text: "extends Node2D\n\n@export var speed: int = 4\n" }] }),
      ).toMatchObject({ changes: 1, valid: true, editor_buffer: "not_open" });
      expect(await call("validate_script", { path })).toEqual({ path, valid: true, errors: [], diagnostics: "language_server" });
      expect(await call("lint_gdscript", { code: "extends Node\nfunc f() -> void:\n\tvar x: int = 1\n" })).toMatchObject({
        valid: true,
        warnings: [{ line: 3, code: "unused_variable" }],
        indentation: { style: "tabs", matches_project: true },
      });
      expect(await call("get_class_reference", { class: "E2eMover" })).toMatchObject({ kind: "script", properties: [{ name: "speed", type: "int" }] });
      expect(await call("get_class_reference", { class: "Sprite2D", member: "flip_h", sections: ["properties"] })).toMatchObject({
        properties: [{ name: "flip_h", type: "bool", description: expect.any(String) }],
        descriptions: true,
      });
      await call("create_scene", { path: "res://e2e/tools/holder.tscn", root_type: "Node2D" });
      expect(await call("attach_script", { path: ".", script: path })).toMatchObject({ path: ".", script: path, previous_script: null, unsaved: true });
      await call("save_scene", {});
      const opened = await raw.request(1, "internal.open_script", { path }, 30_000);
      expect(opened.ok).toBe(true);
      // The script editor's tab API (unsaved state, closing, reloading) came with Godot 4.7.
      const tabs = godotAtLeast("4.7");
      expect(await call("get_open_scripts", {})).toEqual({ scripts: [{ path, current: true, unsaved: tabs ? false : null }] });
      fs.writeFileSync(`${project}/e2e/tools/mover.gd`, "class_name E2eMover\nextends Node2D\n\n@export var speed: int = 5\n");
      if (tabs) {
        expect(await call("reload_open_scripts", {})).toEqual({ reloaded: [path], kept_unsaved: [], changed: [path] });
        expect(await call("close_script", { path })).toEqual({ path, closed: true, discarded_unsaved: false });
      } else {
        await expectRefused(client, "reload_open_scripts", {}, "unsupported_version");
        await expectRefused(client, "close_script", { path }, "unsupported_version");
      }
      const printed = await raw.request(2, "internal.print", { kind: "error", text: "e2e log tool error" }, 30_000);
      expect(printed.ok).toBe(true);
      const log = await call("get_output_log", { contains: "e2e log tool" });
      expect(log).toMatchObject({ entries: [{ kind: "error", source: "editor", text: "e2e log tool error" }] });
      expect(await call("get_editor_errors", { since: Number(log.next) - 1 })).toMatchObject({ errors: [{ text: "e2e log tool error", count: 1 }] });
      expect(await call("clear_output", {})).toMatchObject({ panel_cleared: true });
      expect(await call("get_output_log", {})).toMatchObject({ entries: [] });
      await call("delete_scene", { path: "res://e2e/tools/holder.tscn", permanent: true });
    } finally {
      raw.close();
    }
  });

  it("each M2b editor tool works through the MCP client, including an image result", async () => {
    const own = await createTestProject({
      mutate: (dir) => fs.writeFileSync(path.join(dir, "e2e_marker.txt"), "m2b\n"),
    });
    const editor = await startEditor({ projectDir: own, removeProjectOnStop: true, env: { GODOT_MCP_MAX_TEST_SCREENSHOT: "generated" } });
    try {
      const client = await connectClient(FULL, own);
      const listed = (await client.listTools()).tools.map((t) => t.name);
      expect(listed).toEqual(expect.arrayContaining(EDITOR_TOOL_NAMES));
      const callRaw = async (name: string, args: Record<string, unknown>): Promise<CallToolResult> => {
        const result = (await client.callTool({ name, arguments: args })) as CallToolResult;
        expect(result.isError, `${name}: ${JSON.stringify(result.content).slice(0, 600)}`).toBeFalsy();
        return result;
      };
      const call = async (name: string, args: Record<string, unknown>): Promise<Record<string, unknown>> => {
        const result = await callRaw(name, args);
        const first = result.content[0];
        expect(first?.type === "text" && JSON.parse(first.text)).toEqual(result.structuredContent);
        return result.structuredContent as Record<string, unknown>;
      };
      await call("open_scene", { path: "res://main.tscn" });
      expect(await call("execute_editor_script", { code: 'print("hi")\nreturn scene.name' })).toMatchObject({ returned: "Main", output: ["hi"] });
      expect(await call("get_signals", { path: ".", filter: "ready" })).toMatchObject({ path: ".", signals: [{ name: "ready" }] });
      expect(await call("get_unsaved_state", {})).toMatchObject({ any_unsaved: false });
      expect(await call("save_all", {})).toEqual({
        saved_scenes: [],
        saved_scripts: [],
        skipped: [],
        // Script buffers are known from Godot 4.7.
        ...(godotAtLeast("4.7") ? {} : { note: expect.stringMatching(/4\.7/) }),
      });
      // Docks are shown through EditorDock, from Godot 4.6.
      if (godotAtLeast("4.6")) expect(await call("show_editor_dock", { name: "inspector" })).toEqual({ shown: "Inspector", kind: "dock" });
      else await expectRefused(client, "show_editor_dock", { name: "inspector" }, "unsupported_version");
      expect(await call("set_auto_dismiss", {})).toEqual({ enabled: false, action: "cancel", dismissed: [] });
      expect(await call("get_editor_camera", { viewport: "3d" })).toHaveProperty("fov");
      expect(await call("set_editor_camera", { position: [2, 2, 2], look_at: [0, 0, 0] })).toMatchObject({ projection: expect.any(String) });
      expect(await call("reload_project", {})).toMatchObject({ rescanned: true, reloaded: [], kept_unsaved: [] });

      const shot = await callRaw("get_editor_screenshot", { max_size: 320 });
      expect(shot.content).toHaveLength(2);
      const image = shot.content[1];
      expect(image?.type).toBe("image");
      const bytes = Buffer.from(image?.type === "image" ? image.data : "", "base64");
      expect(bytes.subarray(1, 4).toString()).toBe("PNG");
      expect(image?.type === "image" && image.mimeType).toBe("image/png");
      const info = shot.structuredContent as Record<string, unknown>;
      expect(info).toMatchObject({ width: 320, height: 180, original_width: 640, original_height: 360, target: "editor" });
      const second = (await callRaw("get_editor_screenshot", { max_size: 320 })).structuredContent as { path: string };
      expect(await call("compare_screenshots", { a: info.path, b: second.path })).toMatchObject({ identical: true, changed_ratio: 0 });

      const plugin = await call("reload_plugin", {});
      expect(plugin).toMatchObject({ reloaded: true, plugin_version: "0.1.0" });
      expect(await call("get_unsaved_state", {})).toMatchObject({ any_unsaved: false });

      const restarted = await call("reload_project", { restart: true });
      expect(restarted).toMatchObject({ restarted: true, previous_pid: editor.pid });
      await editor.followRestart(restarted.pid as number);
      expect(await call("get_unsaved_state", {})).toMatchObject({ any_unsaved: false });
    } finally {
      await editor.stop();
    }
  });

  it("each runtime tool works through the MCP client, including image results", async () => {
    const own = await createTestProject({ mutate: (dir) => addRuntimeFixture(dir) });
    const editor = await startEditor({ projectDir: own, removeProjectOnStop: true, env: { GODOT_MCP_MAX_TEST_SCREENSHOT: "generated" } });
    try {
      const client = await connectClient(FULL, own);
      const listed = (await client.listTools()).tools;
      expect(listed.map((t) => t.name)).toEqual(expect.arrayContaining(RUNTIME_TOOL_NAMES));
      for (const name of RUNTIME_TOOL_NAMES.filter((n) => n !== "get_editor_performance")) {
        expect(listed.find((t) => t.name === name)?.inputSchema.properties, name).toHaveProperty("instance", { type: "integer", minimum: 0, maximum: 63, description: expect.any(String) });
      }
      const callRaw = async (name: string, args: Record<string, unknown>): Promise<CallToolResult> => {
        const result = (await client.callTool({ name, arguments: args })) as CallToolResult;
        expect(result.isError, `${name}: ${JSON.stringify(result.content).slice(0, 600)}`).toBeFalsy();
        return result;
      };
      const call = async (name: string, args: Record<string, unknown>): Promise<Record<string, unknown>> => {
        const result = await callRaw(name, args);
        const first = result.content[0];
        expect(first?.type === "text" && JSON.parse(first.text)).toEqual(result.structuredContent);
        return result.structuredContent as Record<string, unknown>;
      };
      const notRunning = (await client.callTool({ name: "get_game_scene_tree", arguments: {} })) as CallToolResult;
      expect(JSON.parse(errorText(notRunning)).error).toMatchObject({ code: "game_not_running" });
      expect(await call("get_editor_performance", { monitors: ["fps"] })).toMatchObject({ frames: 1, headless: true });
      const played = await call("play_scene", { mode: "custom", path: RUNTIME_MAIN });
      if (typeof played.pid === "number") trackGame(played.pid, own);
      expect(await call("get_game_scene_tree", { max_depth: 1 })).toMatchObject({ current_scene: "/root/Main", root: { name: "Main" } });
      expect(await call("get_game_node_properties", { path: "Data", names: ["count"] })).toMatchObject({ properties: { count: { value: 7, type: "int" } } });
      expect(await call("batch_get_properties", { queries: [{ path: "Mover", names: ["speed"] }] })).toMatchObject({ results: [{ found: true, properties: { speed: { value: 60 } } }] });
      expect(await call("set_game_node_property", { path: "Data", property: "count", value: 8 })).toMatchObject({ old_value: 7, value: 8 });
      expect(await call("execute_game_script", { code: 'print("in game")\nreturn scene.get_node("Data").count' })).toMatchObject({ returned: 8, output: ["in game"] });
      expect(await call("wait_for_node", { group: "late", timeout_ms: 10_000 })).toMatchObject({ found: true, path: "/root/Main/LateNode" });
      expect(await call("find_nodes_by_script", { script: "FixtureRuntimeEnemy" })).toMatchObject({ total: 3 });
      expect(await call("get_autoload", { name: "RuntimeState", names: ["score"] })).toMatchObject({ properties: { score: { value: 42 } } });
      expect(await call("get_performance_monitors", { samples: 3 })).toMatchObject({ frames: 3, custom_monitors: ["fixture/spawned"] });

      const shot = await callRaw("get_game_screenshot", { max_size: 320 });
      expect(shot.content).toHaveLength(2);
      const image = shot.content[1];
      expect(image?.type === "image" && image.mimeType).toBe("image/png");
      expect(Buffer.from(image?.type === "image" ? image.data : "", "base64").subarray(1, 4).toString()).toBe("PNG");
      expect(shot.structuredContent).toMatchObject({ width: 320, height: 180 });
      expect(shot.structuredContent).not.toHaveProperty("absolute_path");
      const frames = await callRaw("capture_frames", { count: 2, interval_frames: 3, max_size: 64 });
      expect(frames.content.filter((c) => c.type === "image")).toHaveLength(2);
      expect((frames.structuredContent as { frames: unknown[] }).frames).toHaveLength(2);
      expect(await call("record_frames", { duration_ms: 300, fps: 10, max_size: 32 })).toMatchObject({ fps: 10, duration_ms: 300 });
      await call("stop_scene", {});
      const stopped = (await client.callTool({ name: "get_autoload", arguments: {} })) as CallToolResult;
      expect(JSON.parse(errorText(stopped)).error).toMatchObject({ code: "game_not_running" });
    } finally {
      await editor.stop();
    }
  });

  it("each input tool, the input map tools and the M5a runtime tools work through the MCP client", async () => {
    const own = await createTestProject({ mutate: (dir) => addInputFixture(dir) });
    const editor = await startEditor({ projectDir: own, removeProjectOnStop: true, env: { GODOT_MCP_MAX_TEST_SCREENSHOT: "generated" } });
    try {
      const client = await connectClient(["--toolsets", "input,runtime,core,scene"], own);
      const callRaw = async (name: string, args: Record<string, unknown>): Promise<CallToolResult> => {
        const result = (await client.callTool({ name, arguments: args })) as CallToolResult;
        expect(result.isError, `${name}: ${JSON.stringify(result.content).slice(0, 600)}`).toBeFalsy();
        return result;
      };
      const call = async (name: string, args: Record<string, unknown>): Promise<Record<string, unknown>> => {
        const result = await callRaw(name, args);
        const first = result.content[0];
        expect(first?.type === "text" && JSON.parse(first.text)).toEqual(result.structuredContent);
        return result.structuredContent as Record<string, unknown>;
      };
      const actions = (await call("get_input_actions", {})) as { actions: Array<{ name: string }> };
      expect(actions.actions.map((a) => a.name)).toContain("jump");
      expect(await call("set_input_action", { action: "dash", events: ["Shift - Physical"] })).toMatchObject({ created: true, saved: true });
      const notRunning = (await client.callTool({ name: "simulate_key", arguments: { key: "W" } })) as CallToolResult;
      expect(JSON.parse(errorText(notRunning)).error).toMatchObject({ code: "game_not_running" });
      const played = await call("play_scene", { mode: "custom", path: INPUT_MAIN });
      if (typeof played.pid === "number") trackGame(played.pid, own);
      expect(await call("simulate_key", { key: "Space" })).toMatchObject({ key: "Space", held: [] });
      expect(await call("simulate_mouse_click", { node: "UI/StartButton" })).toMatchObject({ position: [200, 130], target: { type: "Button" } });
      expect(await call("simulate_mouse_move", { position: [300, 300], duration_ms: 50 })).toMatchObject({ to: [300, 300] });
      expect(await call("simulate_action", { action: "dash" })).toMatchObject({ action: "dash", held: [] });
      const sequence = await callRaw("simulate_sequence", { steps: [{ key: "W", frames: 3 }, { wait_frames: 2 }, { screenshot: true }] });
      expect(sequence.structuredContent).toMatchObject({ completed: true, held: [] });
      const images = sequence.content.filter((c) => c.type === "image");
      expect(images).toHaveLength(1);
      expect(JSON.stringify(sequence.structuredContent)).not.toContain("absolute_path");
      const monitored = await call("monitor_properties", { targets: [{ path: "Emitter", property: "counter" }], frames: 5, physics: true });
      expect(monitored).toMatchObject({ ended_by: "frames" });
      expect(await call("watch_signals", { targets: [{ path: "Player", signal: "jumped" }], duration_ms: 100 })).toMatchObject({ ended_by: "duration", watched: 1 });
      expect(await call("set_game_speed", { speed: 2 })).toMatchObject({ speed: 2, previous: { speed: 1 } });
      expect(await call("set_game_speed", { reset: true })).toMatchObject({ speed: 1, reset: true });
      const invalid = (await client.callTool({ name: "simulate_mouse_click", arguments: { position: [1] } })) as CallToolResult;
      expect(invalid.isError).toBe(true);
      await call("stop_scene", {});
    } finally {
      await editor.stop();
    }
  });

  it("each M5b tool (recording, UI, world, testing) works through the MCP client", async () => {
    const own = await createTestProject({ mutate: (dir) => addPlaytestFixture(dir) });
    const editor = await startEditor({ projectDir: own, removeProjectOnStop: true });
    try {
      const client = await connectClient(["--toolsets", "input,runtime,testing,core,scene"], own);
      const call = async (name: string, args: Record<string, unknown>): Promise<Record<string, unknown>> => {
        const result = (await client.callTool({ name, arguments: args })) as CallToolResult;
        expect(result.isError, `${name}: ${JSON.stringify(result.content).slice(0, 600)}`).toBeFalsy();
        const first = result.content[0];
        expect(first?.type === "text" && JSON.parse(first.text)).toEqual(result.structuredContent);
        return result.structuredContent as Record<string, unknown>;
      };
      const notRunning = (await client.callTool({ name: "find_ui_elements", arguments: {} })) as CallToolResult;
      expect(JSON.parse(errorText(notRunning)).error).toMatchObject({ code: "game_not_running" });
      const scenario = await call("run_test_scenario", { name: "menu", steps: [{ click_text: "Start Game" }, { wait_for: { node: "/root/Level/Player", timeout_ms: 5000 } }] });
      expect(scenario).toMatchObject({ passed: true, started_game: true, stopped_game: true });
      const played = await call("play_scene", { mode: "custom", path: PLAYTEST_LEVEL });
      if (typeof played.pid === "number") trackGame(played.pid, own);
      expect(await call("start_recording", {})).toMatchObject({ recording: true });
      await call("simulate_key", { key: "Space" });
      const recording = await call("stop_recording", {});
      expect((recording.recording as { events: unknown[] }).events.length).toBeGreaterThan(0);
      expect(await call("replay_recording", { recording: recording.recording })).toMatchObject({ completed: true, held: [] });
      expect(await call("assert_node_state", { node: "Player", checks: [{ property: "jumps", greater: 0 }] })).toMatchObject({ passed: true });
      expect(await call("assert_screen_text", { text: "Score: 0" })).toMatchObject({ passed: true });
      expect(await call("find_nearby_nodes", { origin: "Player", radius: 1000, group: "pickups" })).toMatchObject({ dimension: "2d", total: 2 });
      expect(await call("navigate_to", { node: "Player", target: "Coin", actions: { left: "move_left", right: "move_right" } })).toMatchObject({ arrived: true, held: [] });
      expect(await call("move_to", { node: "Player", position: [300, 550] })).toMatchObject({ mode: "teleport" });
      expect(await call("run_stress_test", { duration_ms: 300, actions: { names: ["move_left", "move_right"] } })).toMatchObject({ completed: true });
      await call("play_scene", { mode: "custom", path: PLAYTEST_UI, restart: true });
      expect((await call("find_ui_elements", { text: "Play" })).elements).toEqual(expect.arrayContaining([expect.objectContaining({ path: "/root/UI/PlayButton" })]));
      expect(await call("click_button_by_text", { text: "Play" })).toMatchObject({ pressed_emitted: true });
      const report = await call("get_test_report", { format: "junit" });
      expect(report.report).toContain("<testsuites");
      await call("stop_scene", {});
    } finally {
      await editor.stop();
    }
  });

  it("each resource and shader tool works through the MCP client", async () => {
    const own = await createTestProject({ mutate: (dir) => addResourceFixture(dir) });
    const editor = await startEditor({ projectDir: own, removeProjectOnStop: true });
    try {
      const client = await connectClient(FULL, own);
      const call = async (name: string, args: Record<string, unknown>): Promise<Record<string, unknown>> => {
        const result = (await client.callTool({ name, arguments: args })) as CallToolResult;
        expect(result.isError, `${name}: ${JSON.stringify(result.content).slice(0, 600)}`).toBeFalsy();
        const first = result.content[0];
        expect(first?.type === "text" && JSON.parse(first.text)).toEqual(result.structuredContent);
        return result.structuredContent as Record<string, unknown>;
      };
      expect(await call("read_resource", { path: RED })).toMatchObject({ type: "StandardMaterial3D", used_by: expect.arrayContaining([USER_A]) });
      expect(await call("create_resource", { path: "res://e2e/grad", type: "Gradient" })).toMatchObject({ path: "res://e2e/grad.tres", created: true });
      expect(await call("edit_resource", { path: RED, property: "albedo_color", value: "blue" })).toMatchObject({ saved: true, changes: [{ value: "Color(0, 0, 1, 1)" }] });
      const preview = (await client.callTool({ name: "get_resource_preview", arguments: { path: RED } })) as CallToolResult;
      expect(JSON.parse(errorText(preview)).error).toMatchObject({ code: "headless_editor" });
      fs.writeFileSync(path.join(own, "e2e_pixel.png"), solidPng(4, 4, [0, 255, 0]));
      expect(await call("wait_for_import", { paths: ["res://e2e_pixel.png"] })).toMatchObject({ done: true, files: [{ state: "imported" }] });
      expect(await call("create_shader", { path: "res://e2e/glow.gdshader", template: "unshaded" })).toMatchObject({ valid: true, shader_type: "spatial" });
      expect(await call("read_shader", { path: FLAT })).toMatchObject({ valid: true, includes: [] });
      expect(await call("edit_shader", { path: "res://e2e/glow.gdshader", replacements: [{ old_text: "ALBEDO = color.rgb;", new_text: "ALBEDO = color.rgb * 0.5;" }] })).toMatchObject({ changes: 1, valid: true });
      await call("open_scene", { path: SHADED });
      expect(await call("assign_shader_material", { path: "Box", shader: "res://e2e/glow.gdshader", params: { color: "red" } })).toMatchObject({ target: "material_override", params_set: [{ param: "color" }] });
      expect(await call("set_shader_param", { path: "Box", param: "color", value: "#00ff00" })).toMatchObject({ changes: [{ value: "Color(0, 1, 0, 1)" }] });
      expect(await call("get_shader_params", { path: "Box" })).toMatchObject({ params: [{ name: "color", value: "Color(0, 1, 0, 1)", changed: true }] });
    } finally {
      await editor.stop();
    }
  });

  it("each visual tool works through the MCP client", async () => {
    const own = await createTestProject({ mutate: (dir) => addVisualFixture(dir, { "e2e_world.tscn": "world" }) });
    const editor = await startEditor({ projectDir: own, removeProjectOnStop: true });
    try {
      const client = await connectClient(FULL, own);
      const call = async (name: string, args: Record<string, unknown>): Promise<Record<string, unknown>> => {
        const result = (await client.callTool({ name, arguments: args })) as CallToolResult;
        expect(result.isError, `${name}: ${JSON.stringify(result.content).slice(0, 600)}`).toBeFalsy();
        const first = result.content[0];
        expect(first?.type === "text" && JSON.parse(first.text)).toEqual(result.structuredContent);
        return result.structuredContent as Record<string, unknown>;
      };
      await call("open_scene", { path: "res://visual/e2e_world.tscn" });
      expect(await call("add_mesh_instance", { primitive: "box", name: "Crate", material: { color: "orange" }, collision: "box" })).toMatchObject({ path: "Crate", collision: { shape: "BoxShape3D" } });
      expect(await call("set_material_3d", { path: "Crate", properties: { roughness: 0.3 } })).toMatchObject({ created: false });
      expect(await call("setup_lighting", { preset: "sunset" })).toMatchObject({ parent: "Lighting", lights: [{ path: "Lighting/Sun", status: "created" }] });
      expect(await call("setup_environment", { preset: "sunset" })).toMatchObject({ path: "WorldEnvironment", created: true });
      expect(await call("setup_camera_3d", { position: [0, 2, 5], look_at: [0, 0, 0], current: true })).toMatchObject({ path: "Camera3D", created: true });
      expect(await call("add_gridmap", { mesh_library: TILES, cells: [{ position: [0, 0, 0], item: "Block" }] })).toMatchObject({ created: true, used_cells: 1 });
      expect(await call("get_gridmap_info", { path: "GridMap" })).toMatchObject({ used_cells: 1, cells: [{ name: "Block" }] });
      expect(await call("focus_node", { path: "Crate" })).toMatchObject({ view: "3d", selected: true });
      expect(await call("create_particles", { preset: "fire" })).toMatchObject({ path: "Fire", class: "GPUParticles3D" });
      expect(await call("set_particle_material", { path: "Fire", velocity: [1, 2] })).toMatchObject({ written_to: "process_material" });
      expect(await call("set_particle_color_gradient", { path: "Fire", colors: ["white", "red"], alpha_fade: "out" })).toMatchObject({ replaced: true });
      expect(await call("apply_particle_preset", { path: "Fire", preset: "embers" })).toMatchObject({ preset: "embers" });
      expect(await call("get_particle_info", { path: "Fire" })).toMatchObject({ class: "GPUParticles3D", configuration_warnings: [] });
    } finally {
      await editor.stop();
    }
  });

  it("each animation tool works through the MCP client", async () => {
    const own = await createTestProject({ mutate: (dir) => addAnimationFixture(dir) });
    const editor = await startEditor({ projectDir: own, removeProjectOnStop: true });
    try {
      const client = await connectClient(["--toolsets", "animation,scene"], own);
      const call = async (name: string, args: Record<string, unknown>): Promise<Record<string, unknown>> => {
        const result = (await client.callTool({ name, arguments: args })) as CallToolResult;
        expect(result.isError, `${name}: ${JSON.stringify(result.content).slice(0, 600)}`).toBeFalsy();
        const first = result.content[0];
        expect(first?.type === "text" && JSON.parse(first.text)).toEqual(result.structuredContent);
        return result.structuredContent as Record<string, unknown>;
      };
      await call("open_scene", { path: STAGE });
      expect(await call("list_animations", {})).toMatchObject({ players: [{ path: "Other" }, { path: "Player" }] });
      expect(await call("create_animation", { player: "Player", name: "hop", tracks: [{ node: "Dot", property: "position", keys: [{ time: 0, value: [0, 0] }] }] })).toMatchObject({ name: "hop", created: true });
      expect(await call("add_animation_track", { player: "Player", animation: "hop", node: "Tint", property: "color" })).toMatchObject({ track: { index: 1, path: "Tint:color" } });
      expect(await call("set_animation_keyframe", { player: "Player", animation: "hop", track: 1, keys: [{ time: 0.5, value: "red" }] })).toMatchObject({ inserted: 1 });
      expect(await call("get_animation_info", { player: "Player", animation: "hop", at: 0.5 })).toMatchObject({ tracks: [{ path: "Dot:position" }, { path: "Tint:color", value_at: "Color(1, 0, 0, 1)" }] });
      expect(await call("remove_animation", { player: "Player", animation: "hop", track: 0 })).toMatchObject({ removed: { animation: "hop" } });
      // The IK solver classes came with Godot 4.6.
      if (godotAtLeast("4.6")) {
        expect(await call("setup_ik_modifier", { skeleton: "Skeleton", type: "fabrik", root_bone: "Root", tip_bone: "Tip", target: "Goal" })).toMatchObject({ class: "FABRIK3D" });
      } else {
        await expectRefused(client, "setup_ik_modifier", { skeleton: "Skeleton", type: "fabrik", root_bone: "Root", tip_bone: "Tip", target: "Goal" }, "unsupported_version");
        expect(await call("setup_ik_modifier", { skeleton: "Skeleton", type: "look_at", tip_bone: "Tip", target: "Goal" })).toMatchObject({ class: "LookAtModifier3D" });
      }
      await call("open_scene", { path: CHARACTER });
      expect(await call("get_animation_tree_structure", { path: "Tree" })).toMatchObject({ root: { type: "state_machine" }, problems: [] });
      expect(await call("create_animation_tree", { player: "Player", name: "Second", active: false, states: [{ name: "Idle", animation: "idle" }] })).toMatchObject({ other_trees: ["Tree"] });
      expect(await call("add_state_machine_state", { path: "Tree", name: "Run", animation: "walk" })).toMatchObject({ state: { name: "Run" } });
      expect(await call("add_state_machine_transition", { path: "Tree", from: "Idle", to: "Run", advance_condition: "running" })).toMatchObject({ condition_parameter: "conditions/running" });
      expect(await call("remove_state_machine_transition", { path: "Tree", from: "Idle", to: "Run" })).toMatchObject({ removed: [{ from: "Idle", to: "Run" }] });
      expect(await call("remove_state_machine_state", { path: "Tree", name: "Run" })).toMatchObject({ removed: { name: "Run" } });
      expect(await call("set_blend_tree_node", { path: "Tree", tree: "Blend", name: "Mix", properties: { sync: true } })).toMatchObject({ updated: true });
      expect(await call("set_tree_parameter", { path: "Tree", parameter: "conditions/moving", value: true })).toMatchObject({ changes: [{ value: true }] });
      const remove = (await client.callTool({ name: "remove_animation", arguments: { player: "Player", library: "", confirm: false } })) as CallToolResult;
      expect(JSON.parse(errorText(remove)).error).toMatchObject({ code: "invalid_params" });
    } finally {
      await editor.stop();
    }
  });

  it("each physics, navigation and audio tool works through the MCP client", async () => {
    const own = await createTestProject({
      mutate: (dir) => {
        addPhysicsFixture(dir);
        addNavigationFixture(dir);
        addAudioFixture(dir);
      },
    });
    const editor = await startEditor({ projectDir: own, removeProjectOnStop: true });
    try {
      const client = await connectClient(["--toolsets", "physics,navigation,audio,scene"], own);
      const call = async (name: string, args: Record<string, unknown>): Promise<Record<string, unknown>> => {
        const result = (await client.callTool({ name, arguments: args })) as CallToolResult;
        expect(result.isError, `${name}: ${JSON.stringify(result.content).slice(0, 600)}`).toBeFalsy();
        const first = result.content[0];
        expect(first?.type === "text" && JSON.parse(first.text)).toEqual(result.structuredContent);
        return result.structuredContent as Record<string, unknown>;
      };
      await call("open_scene", { path: WORLD_3D });
      expect(await call("setup_collision", { path: "Floor" })).toMatchObject({ shape: { class: "BoxShape3D" } });
      expect(await call("set_physics_layers", { names: { "3d_physics": { "2": "player" } } })).toMatchObject({ names_changed: { "3d_physics": [{ layer: 2, name: "player" }] } });
      expect(await call("get_physics_layers", { dimension: "3d" })).toMatchObject({ "3d": expect.arrayContaining([expect.objectContaining({ layer: 2, name: "player" })]) });
      expect(await call("add_raycast", { parent: "Box", target: [0, -2, 0] })).toMatchObject({ class: "RayCast3D" });
      expect(await call("setup_physics_body", { path: "Orb", type: "rigid", mass: 2 })).toMatchObject({ class: "RigidBody3D" });
      expect(await call("get_collision_info", { path: "Box" })).toMatchObject({ nodes: expect.arrayContaining([expect.objectContaining({ path: "Box", class: "StaticBody3D" })]) });
      await call("open_scene", { path: WORLD_2D });
      expect(await call("setup_collision", { path: "Ground" })).toMatchObject({ shape: { class: "RectangleShape2D" } });
      await call("open_scene", { path: "res://navigation/nav3d.tscn" });
      expect(await call("setup_navigation_region", { source: { mode: "group_with_children", group: "navmesh" }, bake: false })).toMatchObject({ class: "NavigationRegion3D" });
      const baked = (await call("bake_navigation_mesh", {})) as { regions: Array<{ polygons: number }> };
      expect(baked.regions[0]?.polygons).toBeGreaterThan(0);
      expect(await call("setup_navigation_agent", { parent: "Enemy" })).toMatchObject({ class: "NavigationAgent3D" });
      expect(await call("set_navigation_layers", { path: "Enemy/NavigationAgent3D", layers: [1, 2] })).toMatchObject({ nodes: [{ layers: [1, 2], changed: true }] });
      expect(await call("get_navigation_info", {})).toMatchObject({ regions: [expect.objectContaining({ class: "NavigationRegion3D", baked: true })], problems: [] });
      await call("open_scene", { path: "res://audio/stage.tscn" });
      expect(await call("get_audio_bus_layout", {})).toMatchObject({ buses: [{ name: "Master" }] });
      expect(await call("add_audio_bus", { name: "SFX" })).toMatchObject({ created: true });
      expect(await call("set_audio_bus", { bus: "SFX", volume_db: -6 })).toMatchObject({ bus: { volume_db: -6 } });
      expect(await call("add_audio_bus_effect", { bus: "SFX", effect: "reverb" })).toMatchObject({ effect: { class: "AudioEffectReverb" } });
      expect(await call("add_audio_player", { parent: ".", stream: "res://audio/step.wav", bus: "SFX" })).toMatchObject({ class: "AudioStreamPlayer", bus: "SFX" });
      expect(await call("get_audio_info", {})).toMatchObject({ players: expect.arrayContaining([expect.objectContaining({ bus: "SFX" })]) });
      const refused = (await client.callTool({ name: "set_audio_bus", arguments: { bus: "Master", name: "Main" } })) as CallToolResult;
      expect(JSON.parse(errorText(refused)).error).toMatchObject({ code: "invalid_params" });
    } finally {
      await editor.stop();
    }
  });

  it("each tilemap and UI tool works through the MCP client", async () => {
    const own = await createTestProject({
      mutate: (dir) => {
        addTilemapFixture(dir);
        addUiFixture(dir);
      },
    });
    const editor = await startEditor({ projectDir: own, removeProjectOnStop: true });
    try {
      const client = await connectClient(["--toolsets", "tilemap,ui,scene"], own);
      const call = async (name: string, args: Record<string, unknown>): Promise<Record<string, unknown>> => {
        const result = (await client.callTool({ name, arguments: args })) as CallToolResult;
        expect(result.isError, `${name}: ${JSON.stringify(result.content).slice(0, 600)}`).toBeFalsy();
        const first = result.content[0];
        expect(first?.type === "text" && JSON.parse(first.text)).toEqual(result.structuredContent);
        return result.structuredContent as Record<string, unknown>;
      };
      await call("open_scene", { path: LEVEL });
      expect(await call("tilemap_get_info", { path: "Ground", include_tiles: false })).toMatchObject({ path: "Ground", class: "TileMapLayer", tile_set: { path: TILE_SET } });
      expect(await call("tilemap_set_cell", { path: "Ground", cell: [0, 0], tile: { source: 0, atlas: [0, 0] } })).toMatchObject({ set: 1, changed_cells: 1 });
      expect(await call("tilemap_fill_rect", { path: "Ground", rect: { from: [1, 0], to: [3, 1] }, tile: { source: 0, atlas: [1, 0] } })).toMatchObject({ changed_cells: 6 });
      expect(await call("tilemap_get_cell", { path: "Ground", cell: [0, 0] })).toMatchObject({ cells: [{ cell: [0, 0], source: 0, atlas: [0, 0] }] });
      const rows = (await call("tilemap_get_used_cells", { path: "Ground", format: "rows" })) as { rows: string[] };
      expect(rows.rows.map((row) => row.length)).toEqual([4, 4]);
      expect(await call("tilemap_clear", { path: "Ground", rect: { from: [1, 1], to: [3, 1] } })).toMatchObject({ erased: 3 });
      expect(await call("tilemap_setup_tileset", { path: "Empty", add_atlas: { texture: TILES_PNG } })).toMatchObject({ created: true, layers: ["Empty"] });
      await call("open_scene", { path: HUD });
      expect(await call("create_theme", { path: "res://ui/e2e_theme.tres", preset: "light", assign_to: "Box" })).toMatchObject({ created: true, assigned_to: "Box" });
      expect(await call("set_theme_color", { theme: THEME, type: "Label", name: "font_color", value: "#00ff00" })).toMatchObject({ saved: true });
      expect(await call("set_theme_constant", { path: "Grid", name: "h_separation", value: 7 })).toMatchObject({ path: "Grid" });
      expect(await call("set_theme_font_size", { theme: THEME, type: "Label", name: "font_size", value: 20 })).toMatchObject({ saved: true });
      expect(await call("set_theme_stylebox", { theme: THEME, type: "Button", name: "normal", value: { type: "flat", bg_color: "#202020" } })).toMatchObject({ saved: true });
      expect(await call("get_theme_info", { path: "Panel/Menu/Start", kind: "colors" })).toMatchObject({ class: "Button", theme_owners: [{ path: "Panel", theme: THEME }] });
      expect(await call("setup_control", { path: "Box/Child", preset: "center", resize_mode: "keep_size" })).toMatchObject({ rect: { position: "Vector2(180, 140)" } });
      expect(await call("add_virtual_joystick", { implementation: "script" })).toMatchObject({ implementation: "script", created_files: ["res://ui/virtual_joystick.gd"] });
      const refused = (await client.callTool({ name: "tilemap_set_cell", arguments: { path: "Box", cell: [0, 0], tile: { atlas: [0, 0] } } })) as CallToolResult;
      expect(JSON.parse(errorText(refused)).error).toMatchObject({ code: "invalid_params" });
    } finally {
      await editor.stop();
    }
  });

  it("each batch and analysis tool works through the MCP client", async () => {
    const own = await createTestProject({ mutate: (dir) => writeBatchProject(dir) });
    const editor = await startEditor({ projectDir: own, removeProjectOnStop: true });
    try {
      const client = await connectClient(["--toolsets", "batch,analysis,scene"], own);
      const call = async (name: string, args: Record<string, unknown>): Promise<Record<string, unknown>> => {
        const result = (await client.callTool({ name, arguments: args })) as CallToolResult;
        expect(result.isError, `${name}: ${JSON.stringify(result.content).slice(0, 600)}`).toBeFalsy();
        const first = result.content[0];
        expect(first?.type === "text" && JSON.parse(first.text)).toEqual(result.structuredContent);
        return result.structuredContent as Record<string, unknown>;
      };
      await call("open_scene", { path: "res://main.tscn" });
      expect(await call("find_nodes_by_type", { type: "Label", project: true, where: { "theme_override_font_sizes/font_size": { op: "lt", value: 12 } } })).toMatchObject({ total: 17 });
      expect(await call("find_signal_connections", { signal: "died" })).toMatchObject({ total: 2 });
      expect(await call("find_node_references", { path: "Camera2D" })).toMatchObject({ total: 2, safe_to_delete: false });
      expect(await call("get_scene_dependencies", { scene: "res://items/broken.tscn" })).toMatchObject({ total: 2, missing: [{ path: "res://art/missing.png" }, { path: "res://scripts/gone.gd" }] });
      expect(await call("batch_add_nodes", { template: { type: "Marker2D" }, count: 3, parent: "Coins", line: { from: [0, 0], to: [20, 0] } })).toMatchObject({ count: 3, undo_action: "Add 3 nodes" });
      expect(await call("batch_set_property", { targets: { type: "Marker2D" }, property: "position", offset: [0, 5] })).toMatchObject({ matched: 3, skipped: [] });
      expect(await call("cross_scene_set_property", { type: "Label", name_pattern: "Hint", property: "text", value: "Go" })).toMatchObject({ dry_run: true, files_changed: 1, nodes_changed: 1 });
      expect(await call("find_unused_resources", {})).toMatchObject({ total: UNUSED_FILES.length });
      expect(await call("analyze_signal_flow", { project: true, signal: "score_changed", format: "mermaid" })).toMatchObject({ total: 1, signals: [{ signal: "score_changed" }] });
      expect(await call("analyze_scene_complexity", { scene: "res://stress/heavy.tscn" })).toMatchObject({ nodes: 34, max_depth: 13 });
      expect(await call("find_script_references", { script: "MathUtil" })).toMatchObject({ total: 1, references: [{ kind: "type_use", file: "res://items/coin.gd" }] });
      expect(await call("detect_circular_dependencies", {})).toMatchObject({ total: 2 });
      expect(await call("get_project_statistics", {})).toMatchObject({ scenes: { count: 37 }, scripts: { count: 35 } });
      const refused = (await client.callTool({ name: "find_nodes_by_type", arguments: { type: "NoSuchClass" } })) as CallToolResult;
      expect(JSON.parse(errorText(refused)).error).toMatchObject({ code: "invalid_params" });
    } finally {
      await editor.stop();
    }
  });

  it("M3 milestone: play, read a property, change it, read it back, wait for a node created later, stop", async () => {
    const own = await createTestProject({ mutate: (dir) => addRuntimeFixture(dir) });
    const editor = await startEditor({ projectDir: own, removeProjectOnStop: true });
    try {
      const client = await connectClient(FULL, own);
      const call = async (name: string, args: Record<string, unknown>): Promise<Record<string, unknown>> => {
        const result = (await client.callTool({ name, arguments: args })) as CallToolResult;
        expect(result.isError, `${name}: ${JSON.stringify(result.content).slice(0, 600)}`).toBeFalsy();
        return result.structuredContent as Record<string, unknown>;
      };
      const played = await call("play_scene", { mode: "custom", path: RUNTIME_MAIN });
      expect(played.playing).toBe(true);
      if (typeof played.pid === "number") trackGame(played.pid, own);
      const before = await call("get_game_node_properties", { path: "Mover", names: ["speed"] });
      expect(before.properties).toEqual({ speed: { value: 60, type: "float" } });
      expect(await call("set_game_node_property", { path: "Mover", property: "speed", value: 240 })).toMatchObject({ old_value: 60, value: 240 });
      const after = await call("get_game_node_properties", { path: "Mover", names: ["speed"] });
      expect(after.properties).toEqual({ speed: { value: 240, type: "float" } });
      // LateNode is created by the game 1.5 s after it starts.
      const waited = await call("wait_for_node", { path: "LateNode", timeout_ms: 10_000 });
      expect(waited).toMatchObject({ found: true, path: "/root/Main/LateNode" });
      expect(await call("stop_scene", {})).toMatchObject({ stopped: true });
      expect(await call("get_unsaved_state", {})).toMatchObject({ any_unsaved: false });
    } finally {
      await editor.stop();
    }
  });

  it("M2a milestone: a broken script is found by file and line, fixed with edit_script, and leaves no new errors", async () => {
    const client = await connectClient();
    const call = async (name: string, args: Record<string, unknown>): Promise<Record<string, unknown>> => {
      const result = (await client.callTool({ name, arguments: args })) as CallToolResult;
      expect(result.isError, `${name}: ${JSON.stringify(result.content)}`).toBeFalsy();
      return result.structuredContent as Record<string, unknown>;
    };
    const path = "res://e2e/m2a/spinner.gd";
    const scene = "res://e2e/m2a/spinner.tscn";
    const good = "extends Node2D\n\n@export var speed: float = 1.0\n\n\nfunc _ready() -> void:\n\trotation = speed\n\tget_tree().quit()\n";
    // Written with a deliberate error on line 7.
    const broken = good.replace("\trotation = speed\n", "\trotation = speed +\n");
    const created = await call("create_script", { path, content: broken });
    expect(created).toMatchObject({ valid: false, errors: [{ line: 7, message: expect.stringMatching(/Expected expression/) }] });
    expect(await call("validate_script", { path })).toMatchObject({ valid: false, errors: [{ line: 7, column: expect.any(Number), message: expect.stringMatching(/Expected expression/) }] });
    expect(await call("lint_gdscript", { path })).toMatchObject({ valid: false, errors: [{ line: 7 }] });
    // A broken script cannot be attached.
    await call("create_scene", { path: scene, root_type: "Node2D" });
    const refused = (await client.callTool({ name: "attach_script", arguments: { path: ".", script: path } })) as CallToolResult;
    expect(JSON.parse(errorText(refused))).toMatchObject({ error: { code: "invalid_params", data: { errors: [{ line: 7 }] } } });
    // Attach a working version, then break it again on disk and run the scene: the game loads it.
    await call("edit_script", { path, content: good });
    await call("attach_script", { path: ".", script: path });
    await call("save_scene", {});
    expect(await call("edit_script", { path, content: broken })).toMatchObject({ valid: false, errors: [{ line: 7 }] });
    const before = await call("get_editor_errors", {});
    await call("set_project_setting", { name: "editor/run/main_run_args", value: "--headless" });
    try {
      const played = await call("play_scene", { mode: "custom", path: scene });
      if (typeof played.pid === "number") trackGame(played.pid, project);
      let found: Record<string, unknown> | undefined;
      const deadline = Date.now() + 15_000;
      while (!found && Date.now() < deadline) {
        const errors = (await call("get_editor_errors", { since: before.next })).errors as Array<Record<string, unknown>>;
        found = errors.find((e) => e.source === "game" && e.file === path);
        if (!found) await new Promise((r) => setTimeout(r, 200));
      }
      expect(found).toMatchObject({ kind: "error", file: path, line: 7, text: expect.stringMatching(/Expected expression/) });
      await call("stop_scene", {});
    } finally {
      await call("set_project_setting", { name: "editor/run/main_run_args", reset: true });
    }
    // Fix it, check it, and see that nothing new is reported after a clear.
    const fix = { path, replacements: [{ old_text: "\trotation = speed +\n", new_text: "\trotation = speed\n" }] };
    if (godotAtLeast("4.7") || !(await call("get_open_scripts", {}) as { scripts: Array<{ path: string }> }).scripts.some((s) => s.path === path)) {
      const fixed = await call("edit_script", fix);
      expect(fixed).toMatchObject({ valid: true, errors: [], warnings: [], changes: 1 });
    } else {
      // The game's error opened the script in the script editor. Before
      // Godot 4.7 the editor cannot tell whether that tab has unsaved edits,
      // so edit_script refuses; the file is fixed on disk instead.
      await expectRefused(client, "edit_script", fix, "unsupported_version");
      fs.writeFileSync(`${project}/e2e/m2a/spinner.gd`, good);
    }
    expect(await call("validate_script", { path })).toMatchObject({ valid: true, errors: [] });
    const cleared = await call("clear_output", {});
    expect(await call("lint_gdscript", { path })).toMatchObject({ valid: true, errors: [], warnings: [] });
    expect(await call("get_editor_errors", {})).toMatchObject({ errors: [], next: cleared.next });
    await call("delete_scene", { path: scene, permanent: true });
  });

  it("M1 acceptance: builds a 3D scene with stable tools, reloads it in a fresh editor, and undoes back to empty", async () => {
    const client = await connectClient();
    let steps = 0;
    const call = async (name: string, args: Record<string, unknown>): Promise<Record<string, unknown>> => {
      const result = (await client.callTool({ name, arguments: args })) as CallToolResult;
      expect(result.isError, `${name}: ${JSON.stringify(result.content)}`).toBeFalsy();
      const out = result.structuredContent as Record<string, unknown>;
      if (typeof out.undo_action === "string") steps++;
      return out;
    };
    const scene = "res://e2e/m1_world.tscn";
    await call("create_scene", { path: scene, root_type: "Node3D" });
    await call("add_node", { type: "Node3D", name: "World" });
    await call("add_node", { parent: "World", type: "MeshInstance3D", name: "Ground" });
    await call("add_resource", { path: "World/Ground", property: "mesh", type: "PlaneMesh", properties: { size: [20, 20] } });
    await call("add_node", { parent: "World", type: "MeshInstance3D", name: "Crate", properties: { position: [0, 0.5, 0] } });
    await call("add_resource", { path: "World/Crate", property: "mesh", type: "BoxMesh" });
    await call("add_resource", { path: "World/Crate", property: "material_override", type: "StandardMaterial3D", properties: { albedo_color: "orange" } });
    await call("add_node", { parent: "World", type: "MeshInstance3D", name: "Ball", properties: { position: [2, 1, 0] } });
    await call("add_resource", { path: "World/Ball", property: "mesh", type: "SphereMesh", properties: { radius: 0.5, height: 1 } });
    await call("add_node", { type: "DirectionalLight3D", name: "Sun", properties: { rotation_degrees: [-45, 30, 0], shadow_enabled: true } });
    await call("add_node", { type: "Camera3D", name: "Camera", properties: { position: [0, 4, 8], current: true } });
    await call("add_node", { parent: "World", type: "StaticBody3D", name: "Floor" });
    await call("add_node", { parent: "World/Floor", type: "CollisionShape3D", name: "Shape" });
    await call("add_resource", { path: "World/Floor/Shape", property: "shape", type: "BoxShape3D", properties: { size: [20, 0.2, 20] } });
    await call("add_node", { parent: "World", type: "Area3D", name: "Trigger" });
    await call("add_node", { parent: "World/Trigger", type: "CollisionShape3D", name: "Shape" });
    await call("add_resource", { path: "World/Trigger/Shape", property: "shape", type: "SphereShape3D" });
    await call("set_node_groups", { path: "World/Crate", add: ["props"] });
    await call("set_node_groups", { path: "World/Ball", add: ["props"] });
    await call("connect_signal", { source: "World/Trigger", signal: "body_entered", target: "Camera", method: "make_current", unbinds: 1 });
    await call("move_node", { path: "World/Ball", index: 1 });
    await call("rename_node", { path: "World/Ball", name: "Sphere" });
    const built = await call("get_scene_tree", {});
    expect(built.total_nodes).toBe(11);
    expect(await call("find_nodes_in_group", { group: "props" })).toMatchObject({ total: 2 });
    await call("save_scene", {});
    const text = fs.readFileSync(`${project}/e2e/m1_world.tscn`, "utf8");
    expect(text).toContain('[connection signal="body_entered" from="World/Trigger" to="Camera" method="make_current" unbinds=1]');

    // A second editor on a copy of the project loads the saved scene with the same tree.
    const copy = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), TEMP_PREFIX)));
    fs.cpSync(project, copy, { recursive: true });
    fs.rmSync(path.join(copy, ".godot", "mcp_max"), { recursive: true, force: true });
    const fresh = await startEditor({ projectDir: copy, removeProjectOnStop: true });
    try {
      const other = await connectClient(FULL, copy);
      const opened = (await other.callTool({ name: "open_scene", arguments: { path: scene } })) as CallToolResult;
      expect(opened.isError, JSON.stringify(opened.content)).toBeFalsy();
      const reloaded = (await other.callTool({ name: "get_scene_tree", arguments: {} })) as CallToolResult;
      expect((reloaded.structuredContent as Record<string, unknown>).root).toEqual(built.root);
      const groups = (await other.callTool({ name: "find_nodes_in_group", arguments: { group: "props" } })) as CallToolResult;
      expect(groups.structuredContent).toMatchObject({ total: 2 });
    } finally {
      await fresh.stop();
    }

    // Back in the first editor, undo every step of the session: the scene is empty again.
    const editor = editors[editors.length - 1] as GodotEditor;
    const endpoint = editor.endpoint as { port: number; token: string };
    const raw = await RawClient.authenticated(endpoint.port, endpoint.token);
    try {
      for (let i = 0; i < steps; i++) {
        const response = await raw.request(1000 + i, "internal.undo", {}, 30_000);
        expect(response.ok, JSON.stringify(response)).toBe(true);
        expect((response.result as { done: boolean }).done).toBe(true);
      }
    } finally {
      raw.close();
    }
    const empty = await call("get_scene_tree", {});
    expect(empty).toMatchObject({ total_nodes: 1, root: { name: "M1World", type: "Node3D", children: [] } });
    await call("delete_scene", { path: scene, permanent: true });
  });

  it("rejects schema violations in the server, before the editor sees them", async () => {
    const client = await connectClient();
    const bad: Array<[string, Record<string, unknown>]> = [
      ["get_filesystem_tree", { max_depth: 0 }],
      ["get_filesystem_tree", { max_depth: "3" }],
      ["get_filesystem_tree", { max_entries: 10001 }],
      ["search_files", { query: "" }],
      ["search_files", { query: "a", limit: 1001 }],
      ["search_files", { query: "a", match: "regex" }],
      ["search_in_files", { query: "a", context_lines: 6 }],
      ["search_in_files", { query: 5 }],
      ["get_project_settings", { limit: 0 }],
      ["uid_to_project_path", { uid: 12 }],
      ["project_path_to_uid", {}],
      ["set_project_setting", { name: "a/b" }],
      ["set_project_setting", { name: "a/b", value: null }],
      ["set_project_setting", { name: "a/b", value: 1, reset: true }],
      ["set_project_setting", { value: 1 }],
      ["add_autoload", { name: "1x", path: "res://game.gd" }],
      ["add_autoload", { name: "X" }],
      ["add_autoload", { name: "X", path: "res://game.gd", singleton: "yes" }],
      ["remove_autoload", {}],
      ["get_scene_tree", { max_depth: 0 }],
      ["get_scene_file_content", { path: "res://main.tscn", max_bytes: 10 }],
      ["create_scene", { path: "res://x.tscn", root_type: "" }],
      ["add_scene_instance", { instance: "res://x.tscn", index: -1 }],
      ["play_scene", { mode: "editor" }],
      ["play_scene", { timeout_seconds: 121 }],
      ["delete_scene", { path: "res://x.tscn", permanent: "yes" }],
      ["add_node", { type: "" }],
      ["move_node", { path: "A", index: -1 }],
      ["set_anchor_preset", { path: "A", preset: "middle" }],
      ["select_nodes", { paths: [] }],
      ["get_node_properties", { path: "A", limit: 1001 }],
      ["list_scripts", { limit: 2001 }],
      ["read_script", { path: "res://a.gd", max_lines: 5001 }],
      ["create_script", { path: "" }],
      ["edit_script", { path: "res://a.gd", replacements: [] }],
      ["edit_script", { path: "res://a.gd", line_edits: [{ start_line: 1, text: "x" }] }],
      ["attach_script", { path: "A" }],
      ["lint_gdscript", { code: 5 }],
      ["get_class_reference", { class: "Node", sections: ["methodz"] }],
      ["close_script", {}],
      ["reload_open_scripts", { paths: "res://a.gd" }],
      ["get_output_log", { kinds: ["fatal"] }],
      ["get_output_log", { source: "both" }],
      ["get_editor_errors", { limit: 0 }],
    ];
    for (const [name, args] of bad) {
      const result = (await client.callTool({ name, arguments: args })) as CallToolResult;
      const text = errorText(result);
      // The SDK's input validation answers; an editor error would be JSON with an error code.
      expect(text, `${name} ${JSON.stringify(args)}`).toMatch(/Input validation error|Invalid arguments/i);
      expect(text).not.toContain('"code"');
    }
  });

  it("recovers after the editor is killed and restarted mid-session", async () => {
    const client = await connectClient();
    const ok = (await client.callTool({ name: "get_project_info", arguments: {} })) as CallToolResult;
    expect(ok.isError).toBeFalsy();
    await editors.pop()?.crash();
    const down = (await client.callTool({ name: "get_project_info", arguments: {} })) as CallToolResult;
    expect(JSON.parse(errorText(down)).error.code).toMatch(/^(disconnected|connection_refused)$/);
    const editor = await startEditor({ projectDir: project });
    editors.push(editor);
    const back = (await client.callTool({ name: "wait_for_editor", arguments: { timeout_seconds: 30 } })) as CallToolResult;
    expect(back.isError).toBeFalsy();
    const again = (await client.callTool({ name: "get_project_info", arguments: {} })) as CallToolResult;
    expect(again.isError).toBeFalsy();
    expect((again.structuredContent as { project_path: string }).project_path).toBe(project);
  });

  it("stdout carries nothing but MCP frames", async () => {
    const child = spawn(process.execPath, [BUILT_SERVER, "--project", project], {
      env: serverEnv(),
      stdio: ["pipe", "pipe", "pipe"],
    });
    let stdout = "";
    let stderr = "";
    child.stdout.on("data", (d: Buffer) => (stdout += d.toString()));
    child.stderr.on("data", (d: Buffer) => (stderr += d.toString()));
    const send = (msg: unknown): void => {
      child.stdin.write(`${JSON.stringify(msg)}\n`);
    };
    send({
      jsonrpc: "2.0",
      id: 1,
      method: "initialize",
      params: { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "raw", version: "0" } },
    });
    send({ jsonrpc: "2.0", method: "notifications/initialized" });
    send({ jsonrpc: "2.0", id: 2, method: "tools/list" });
    send({ jsonrpc: "2.0", id: 3, method: "tools/call", params: { name: "get_project_info", arguments: {} } });
    send({ jsonrpc: "2.0", id: 4, method: "tools/call", params: { name: "wait_for_editor", arguments: { timeout_seconds: 5 } } });
    send({ jsonrpc: "2.0", id: 5, method: "tools/call", params: { name: "get_project_info", arguments: { unexpected: 1 } } });
    const deadline = Date.now() + 15_000;
    const answered = (): number => [1, 2, 3, 4, 5].filter((id) => new RegExp(`"id":${id}[,}]`).test(stdout)).length;
    while (Date.now() < deadline && answered() < 5) await new Promise((r) => setTimeout(r, 50));
    child.stdin.end();
    await new Promise((resolve) => child.once("exit", resolve));

    const lines = stdout.split("\n").filter((line) => line.length > 0);
    expect(lines.length).toBeGreaterThanOrEqual(5);
    const ids: unknown[] = [];
    for (const line of lines) {
      const msg = JSON.parse(line) as { jsonrpc?: string; id?: unknown };
      expect(msg.jsonrpc).toBe("2.0");
      ids.push(msg.id);
    }
    // Tool calls run concurrently, so responses may arrive in any order.
    expect([...ids].sort()).toEqual([1, 2, 3, 4, 5]);
    expect(stderr).toContain("ready on stdio");
  });
});
