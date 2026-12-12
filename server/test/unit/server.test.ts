import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { InMemoryTransport } from "@modelcontextprotocol/sdk/inMemory.js";
import type { CallToolResult } from "@modelcontextprotocol/sdk/types.js";
import { z } from "zod";
import { afterEach, describe, expect, it } from "vitest";
import { EditorClient } from "../../src/bridge/editor-client.js";
import { parseArgs, type ServerConfig } from "../../src/config.js";
import { createServer } from "../../src/server.js";
import { defineTool, type ToolDefinition } from "../../src/tools/manifest.js";
import { imageMimeType, imageResult, MAX_INLINE_IMAGE_BYTES } from "../../src/tools/results.js";
import { FakeEditor, type FakeEditorOptions } from "../helpers/fake-editor.js";

const cleanups: Array<() => Promise<void> | void> = [];

afterEach(async () => {
  while (cleanups.length > 0) await cleanups.pop()?.();
});

function config(argv: string[] = [], env: NodeJS.ProcessEnv = {}): ServerConfig {
  const parsed = parseArgs(argv, env, process.cwd());
  if (parsed.kind !== "run") throw new Error("expected run");
  return parsed.config;
}

async function connect(
  options: {
    fake?: FakeEditorOptions;
    argv?: string[];
    env?: NodeJS.ProcessEnv;
    tools?: ToolDefinition[];
    noFake?: boolean;
    requestTimeoutMs?: number;
  } = {},
): Promise<{ client: Client; fake: FakeEditor; editor: EditorClient; logs: string[] }> {
  const fake = await FakeEditor.start(options.fake ?? {});
  cleanups.push(() => fake.dispose());
  const editor = new EditorClient({
    locateProject: () => fake.projectDir,
    ...(options.requestTimeoutMs ? { requestTimeoutMs: options.requestTimeoutMs } : {}),
  });
  cleanups.push(() => editor.close());
  const logs: string[] = [];
  // The default profile is minimal; these tests call tools of every toolset.
  const created = createServer(config(options.argv ?? ["--profile", "full"], options.env), {
    editor,
    log: (m) => logs.push(m),
    ...(options.tools ? { tools: options.tools } : {}),
  });
  const [clientTransport, serverTransport] = InMemoryTransport.createLinkedPair();
  await created.server.connect(serverTransport);
  const client = new Client({ name: "unit-test", version: "0.0.0" });
  await client.connect(clientTransport);
  cleanups.push(() => client.close());
  return { client, fake, editor, logs };
}

function errorOf(result: CallToolResult): { code: string; message: string; hint?: string } {
  expect(result.isError).toBe(true);
  const first = result.content[0];
  if (first?.type !== "text") throw new Error("expected a text block");
  return (JSON.parse(first.text) as { error: { code: string; message: string; hint?: string } }).error;
}

describe("MCP server over the fake editor", () => {
  it("lists the two hundred and ten stable tools with input schemas (--profile full)", async () => {
    const { client } = await connect();
    const { tools } = await client.listTools();
    expect(tools.map((t) => t.name)).toEqual([
      "wait_for_editor",
      "get_project_info",
      "get_filesystem_tree",
      "search_files",
      "search_in_files",
      "get_project_settings",
      "uid_to_project_path",
      "project_path_to_uid",
      "set_project_setting",
      "add_autoload",
      "remove_autoload",
      "get_input_actions",
      "set_input_action",
      "list_toolsets",
      "enable_toolsets",
      "find_tools",
      "call_tool",
      "get_scene_tree",
      "get_scene_file_content",
      "create_scene",
      "open_scene",
      "delete_scene",
      "add_scene_instance",
      "save_scene",
      "play_scene",
      "stop_scene",
      "get_scene_exports",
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
      "list_scripts",
      "read_script",
      "create_script",
      "edit_script",
      "attach_script",
      "validate_script",
      "lint_gdscript",
      "get_class_reference",
      "get_open_scripts",
      "close_script",
      "reload_open_scripts",
      "get_output_log",
      "get_editor_errors",
      "clear_output",
      "execute_editor_script",
      "get_signals",
      "get_unsaved_state",
      "save_all",
      "reload_project",
      "reload_plugin",
      "set_auto_dismiss",
      "show_editor_dock",
      "get_editor_camera",
      "set_editor_camera",
      "get_editor_screenshot",
      "compare_screenshots",
      "get_game_scene_tree",
      "get_game_node_properties",
      "batch_get_properties",
      "set_game_node_property",
      "execute_game_script",
      "wait_for_node",
      "find_nodes_by_script",
      "get_autoload",
      "get_performance_monitors",
      "get_editor_performance",
      "get_game_screenshot",
      "capture_frames",
      "record_frames",
      "monitor_properties",
      "watch_signals",
      "set_game_speed",
      "find_ui_elements",
      "click_button_by_text",
      "find_nearby_nodes",
      "navigate_to",
      "move_to",
      "read_resource",
      "create_resource",
      "edit_resource",
      "get_resource_preview",
      "wait_for_import",
      "create_shader",
      "read_shader",
      "edit_shader",
      "assign_shader_material",
      "set_shader_param",
      "get_shader_params",
      "add_mesh_instance",
      "set_material_3d",
      "setup_lighting",
      "setup_environment",
      "setup_camera_3d",
      "add_gridmap",
      "get_gridmap_info",
      "focus_node",
      "create_particles",
      "set_particle_material",
      "set_particle_color_gradient",
      "apply_particle_preset",
      "get_particle_info",
      "simulate_key",
      "simulate_mouse_click",
      "simulate_mouse_move",
      "simulate_action",
      "simulate_sequence",
      "start_recording",
      "stop_recording",
      "replay_recording",
      "assert_node_state",
      "assert_screen_text",
      "run_test_scenario",
      "run_stress_test",
      "get_test_report",
      "list_animations",
      "create_animation",
      "add_animation_track",
      "set_animation_keyframe",
      "get_animation_info",
      "remove_animation",
      "create_animation_tree",
      "get_animation_tree_structure",
      "add_state_machine_state",
      "remove_state_machine_state",
      "add_state_machine_transition",
      "remove_state_machine_transition",
      "set_blend_tree_node",
      "set_tree_parameter",
      "setup_ik_modifier",
      "setup_collision",
      "set_physics_layers",
      "get_physics_layers",
      "add_raycast",
      "setup_physics_body",
      "get_collision_info",
      "setup_navigation_region",
      "bake_navigation_mesh",
      "setup_navigation_agent",
      "set_navigation_layers",
      "get_navigation_info",
      "get_audio_bus_layout",
      "add_audio_bus",
      "set_audio_bus",
      "add_audio_bus_effect",
      "add_audio_player",
      "get_audio_info",
      "tilemap_set_cell",
      "tilemap_fill_rect",
      "tilemap_get_cell",
      "tilemap_clear",
      "tilemap_get_info",
      "tilemap_get_used_cells",
      "tilemap_setup_tileset",
      "create_theme",
      "set_theme_color",
      "set_theme_constant",
      "set_theme_font_size",
      "set_theme_stylebox",
      "get_theme_info",
      "setup_control",
      "add_virtual_joystick",
      "find_nodes_by_type",
      "find_signal_connections",
      "batch_set_property",
      "batch_add_nodes",
      "find_node_references",
      "get_scene_dependencies",
      "cross_scene_set_property",
      "find_unused_resources",
      "analyze_signal_flow",
      "analyze_scene_complexity",
      "find_script_references",
      "detect_circular_dependencies",
      "get_project_statistics",
      "get_godot_executable",
      "run_headless_scene",
      "run_headless_script",
      "run_gut_tests",
      "list_export_presets",
      "get_export_info",
      "export_project",
      "export_patch_pck",
      "capture_view_set",
      "capture_turntable",
      "capture_time_sequence",
      "capture_comparison",
      "analyze_image",
      "validate_shader",
      "setup_light_rig",
      "apply_look_preset",
      "list_shader_templates",
      "create_shader_from_template",
      "add_post_process",
      "list_vfx_recipes",
      "create_vfx",
      "set_vfx_params",
    ]);
    const setting = tools.find((t) => t.name === "set_project_setting");
    expect(setting?.inputSchema.required).toEqual(["name"]);
    expect(Object.keys(setting?.inputSchema.properties ?? {})).toEqual(["name", "value", "reset"]);
    expect(tools.find((t) => t.name === "add_autoload")?.inputSchema.required).toEqual(["name", "path"]);
    expect(tools.find((t) => t.name === "remove_autoload")?.inputSchema.required).toEqual(["name"]);
    const wait = tools.find((t) => t.name === "wait_for_editor");
    expect(wait?.inputSchema.properties).toHaveProperty("timeout_seconds");
    expect(wait?.title).toBe("Wait for the Godot editor");
  });

  it("returns structuredContent and the same JSON as text", async () => {
    const { client } = await connect();
    const result = (await client.callTool({ name: "get_project_info", arguments: {} })) as CallToolResult;
    expect(result.isError).toBeFalsy();
    expect(result.structuredContent).toMatchObject({ name: "Fake" });
    const first = result.content[0];
    expect(first?.type === "text" && JSON.parse(first.text)).toEqual(result.structuredContent);
  });

  it("adds image blocks after the JSON text for a RichResult", async () => {
    const png = Buffer.from("89504e470d0a1a0a", "hex");
    const imageTool = defineTool({
      name: "image_tool",
      toolset: "core",
      status: "stable",
      title: "Image tool",
      description: "Returns a small image together with structured data, for the rich result test.",
      input: z.object({}),
      handler: async () => imageResult({ width: 1, height: 1 }, png, "image/png"),
    });
    const { client } = await connect({ tools: [imageTool] });
    const result = (await client.callTool({ name: "image_tool", arguments: {} })) as CallToolResult;
    expect(result.isError).toBeFalsy();
    expect(result.structuredContent).toEqual({ width: 1, height: 1 });
    expect(result.content).toHaveLength(2);
    const [text, image] = result.content;
    expect(text?.type === "text" && JSON.parse(text.text)).toEqual({ width: 1, height: 1 });
    expect(image).toEqual({ type: "image", data: png.toString("base64"), mimeType: "image/png" });
  });

  it("leaves out images over the inline limit and says so", () => {
    const big = Buffer.alloc(MAX_INLINE_IMAGE_BYTES + 1);
    const result = imageResult({ path: "res://x.png" }, big, "image/png");
    expect(result.images).toHaveLength(0);
    expect(result.structured.image_omitted).toMatch(/over the/);
    expect(imageMimeType("a/b.JPG")).toBe("image/jpeg");
    expect(imageMimeType("shot.webp")).toBe("image/webp");
  });

  it("turns editor errors into isError results with code, message and hint", async () => {
    const { client, fake } = await connect();
    fake.on("get_project_info", () => ({ error: { code: "editor_busy", message: "Importing.", hint: "Wait." } }));
    const result = (await client.callTool({ name: "get_project_info", arguments: {} })) as CallToolResult;
    expect(errorOf(result)).toEqual({ code: "editor_busy", message: "Importing.", hint: "Wait." });
  });

  it("never sends input that fails the schema to the editor", async () => {
    const { client, fake } = await connect();
    const result = (await client.callTool({ name: "wait_for_editor", arguments: { timeout_seconds: 0 } })) as CallToolResult;
    expect(result.isError).toBe(true);
    const tooBig = (await client.callTool({ name: "wait_for_editor", arguments: { timeout_seconds: "x" } })) as CallToolResult;
    expect(tooBig.isError).toBe(true);
    expect(fake.helloCount).toBe(0);
    expect(fake.requests).toHaveLength(0);
  });

  it("rejects schema violations of the project read tools before they reach the editor", async () => {
    const { client, fake } = await connect();
    const bad: Array<[string, Record<string, unknown>]> = [
      ["get_filesystem_tree", { max_depth: 0 }],
      ["get_filesystem_tree", { max_depth: 21 }],
      ["get_filesystem_tree", { max_depth: 2.5 }],
      ["get_filesystem_tree", { max_depth: "3" }],
      ["get_filesystem_tree", { max_entries: 0 }],
      ["get_filesystem_tree", { max_entries: 10001 }],
      ["get_filesystem_tree", { include: "*.gd" }],
      ["get_filesystem_tree", { include_hidden: "yes" }],
      ["get_filesystem_tree", { path: 5 }],
      ["search_files", {}],
      ["search_files", { query: "" }],
      ["search_files", { query: "a", match: "regex" }],
      ["search_files", { query: "a", limit: 0 }],
      ["search_files", { query: "a", limit: 1001 }],
      ["search_files", { query: "a", types: "Texture2D" }],
      ["search_in_files", {}],
      ["search_in_files", { query: "a", context_lines: 6 }],
      ["search_in_files", { query: "a", context_lines: -1 }],
      ["search_in_files", { query: "a", limit: 0 }],
      ["search_in_files", { query: "a", limit: 2001 }],
      ["search_in_files", { query: "a", regex: "true" }],
      ["get_project_settings", { limit: 0 }],
      ["get_project_settings", { limit: 2001 }],
      ["get_project_settings", { keys: "application/config/name" }],
      ["get_project_settings", { changed_only: 1 }],
      ["uid_to_project_path", {}],
      ["uid_to_project_path", { uid: 5 }],
      ["project_path_to_uid", {}],
      ["project_path_to_uid", { path: "" }],
    ];
    for (const [name, args] of bad) {
      const result = (await client.callTool({ name, arguments: args })) as CallToolResult;
      expect(result.isError, `${name} ${JSON.stringify(args)}`).toBe(true);
    }
    expect(fake.helloCount).toBe(0);
    expect(fake.requests).toHaveLength(0);
  });

  it("rejects schema violations of the project write tools before they reach the editor", async () => {
    const { client, fake } = await connect();
    const bad: Array<[string, Record<string, unknown>]> = [
      ["set_project_setting", {}],
      ["set_project_setting", { name: "" }],
      ["set_project_setting", { name: "a/b" }],
      ["set_project_setting", { name: "a/b", value: null }],
      ["set_project_setting", { name: "a/b", value: 1, reset: true }],
      ["set_project_setting", { name: "a/b", reset: false }],
      ["set_project_setting", { name: "a/b", reset: "yes" }],
      ["set_project_setting", { name: 5, value: 1 }],
      ["add_autoload", {}],
      ["add_autoload", { name: "Game" }],
      ["add_autoload", { path: "res://game.gd" }],
      ["add_autoload", { name: "1Game", path: "res://game.gd" }],
      ["add_autoload", { name: "Game State", path: "res://game.gd" }],
      ["add_autoload", { name: "Game", path: "" }],
      ["add_autoload", { name: "Game", path: "res://game.gd", singleton: "true" }],
      ["add_autoload", { name: "Game", path: "res://game.gd", replace: 1 }],
      ["remove_autoload", {}],
      ["remove_autoload", { name: "" }],
      ["remove_autoload", { name: 3 }],
      ["simulate_key", { key: "W", action: "hold" }],
      ["simulate_mouse_click", { position: [1] }],
      ["simulate_mouse_move", { relative: "left" }],
      ["simulate_action", { action: "jump", strength: 2 }],
      ["simulate_sequence", { steps: [] }],
      ["set_input_action", { events: ["W"] }],
      ["monitor_properties", { targets: [] }],
      ["watch_signals", { targets: [{ path: "P" }], duration_ms: 0 }],
      ["set_game_speed", { speed: 101 }],
      ["start_recording", { include: ["gestures"] }],
      ["replay_recording", { timing: "beats" }],
      ["click_button_by_text", {}],
      ["navigate_to", { node: "P" }],
      ["move_to", { node: "P", position: "here" }],
      ["assert_node_state", { checks: [{ exists: true }] }],
      ["run_test_scenario", { name: "x", steps: [] }],
      ["run_stress_test", { duration_ms: 0 }],
      ["get_test_report", { format: "html" }],
      ["create_animation", { player: "P" }],
      ["add_animation_track", { player: "P", animation: "a", node: "N", type: "spline" }],
      ["set_animation_keyframe", { player: "P", animation: "a", track: -1 }],
      ["create_animation_tree", { player: "P", root: "graph" }],
      ["add_state_machine_transition", { path: "T", from: "A", to: "B", switch_mode: "later" }],
      ["set_blend_tree_node", { path: "T", name: "N", type: "mix" }],
      ["setup_ik_modifier", { skeleton: "S", type: "fabrik" }],
    ];
    for (const [name, args] of bad) {
      const result = (await client.callTool({ name, arguments: args })) as CallToolResult;
      expect(result.isError, `${name} ${JSON.stringify(args)}`).toBe(true);
    }
    expect(fake.helloCount).toBe(0);
    expect(fake.requests).toHaveLength(0);
  });

  it("forwards valid project write calls with the schema defaults filled in", async () => {
    const { client, fake } = await connect();
    for (const method of ["set_project_setting", "add_autoload", "remove_autoload"]) {
      fake.on(method, (params) => ({ result: { echoed: params } }));
    }
    const call = async (name: string, args: Record<string, unknown>): Promise<unknown> => {
      const result = (await client.callTool({ name, arguments: args })) as CallToolResult;
      expect(result.isError, JSON.stringify(result)).toBeFalsy();
      return (result.structuredContent as { echoed: unknown }).echoed;
    };
    expect(await call("set_project_setting", { name: "a/b", value: [1, "x", { y: null }] })).toEqual({
      name: "a/b", value: [1, "x", { y: null }], reset: false,
    });
    expect(await call("set_project_setting", { name: "a/b", value: false })).toEqual({ name: "a/b", value: false, reset: false });
    expect(await call("set_project_setting", { name: "a/b", value: 0 })).toEqual({ name: "a/b", value: 0, reset: false });
    expect(await call("set_project_setting", { name: "a/b", reset: true })).toEqual({ name: "a/b", reset: true });
    expect(await call("add_autoload", { name: "Game", path: "game.gd" })).toEqual({ name: "Game", path: "game.gd", singleton: true, replace: false });
    expect(await call("remove_autoload", { name: "Game" })).toEqual({ name: "Game" });
  });

  it("forwards valid project read calls with the schema defaults filled in", async () => {
    const { client, fake } = await connect();
    for (const method of ["get_filesystem_tree", "search_files", "search_in_files", "get_project_settings", "uid_to_project_path", "project_path_to_uid"]) {
      fake.on(method, (params) => ({ result: { echoed: params } }));
    }
    const call = async (name: string, args: Record<string, unknown>): Promise<unknown> => {
      const result = (await client.callTool({ name, arguments: args })) as CallToolResult;
      expect(result.isError, JSON.stringify(result)).toBeFalsy();
      return (result.structuredContent as { echoed: unknown }).echoed;
    };
    expect(await call("get_filesystem_tree", {})).toEqual({
      path: "res://", max_depth: 3, include_hidden: false, include_import_files: false, max_entries: 2000,
    });
    expect(await call("get_filesystem_tree", { max_depth: 20, max_entries: 10000, include: ["*.gd"] })).toMatchObject({
      max_depth: 20, max_entries: 10000, include: ["*.gd"],
    });
    expect(await call("search_files", { query: "x" })).toEqual({
      query: "x", match: "substring", path: "res://", limit: 100, include_hidden: false,
    });
    expect(await call("search_in_files", { query: "x" })).toEqual({
      query: "x", regex: false, case_sensitive: false, whole_word: false, path: "res://", context_lines: 0, limit: 200, include_hidden: false,
    });
    expect(await call("get_project_settings", {})).toEqual({ changed_only: true, limit: 300 });
    expect(await call("uid_to_project_path", { uid: "uid://abc" })).toEqual({ uid: "uid://abc" });
    expect(await call("project_path_to_uid", { path: "main.tscn" })).toEqual({ path: "main.tscn" });
    expect(fake.requests.map((r) => r.method)).toEqual([
      "get_filesystem_tree", "get_filesystem_tree", "search_files", "search_in_files", "get_project_settings", "uid_to_project_path", "project_path_to_uid",
    ]);
  });

  it("rejects schema violations of the scene tools before they reach the editor", async () => {
    const { client, fake } = await connect();
    const bad: Array<[string, Record<string, unknown>]> = [
      ["get_scene_tree", { max_depth: 0 }],
      ["get_scene_tree", { max_depth: 65 }],
      ["get_scene_tree", { max_nodes: 0 }],
      ["get_scene_tree", { max_nodes: 5001 }],
      ["get_scene_tree", { include_properties: "position" }],
      ["get_scene_tree", { scene: "" }],
      ["get_scene_file_content", {}],
      ["get_scene_file_content", { path: "res://a.tscn", max_bytes: 1023 }],
      ["get_scene_file_content", { path: "res://a.tscn", max_bytes: 2 * 1024 * 1024 + 1 }],
      ["create_scene", {}],
      ["create_scene", { path: "res://a.tscn", open: "yes" }],
      ["create_scene", { path: "res://a.tscn", root_type: "" }],
      ["open_scene", {}],
      ["open_scene", { path: 1 }],
      ["delete_scene", {}],
      ["delete_scene", { path: "res://a.tscn", force: "true" }],
      ["add_scene_instance", {}],
      ["add_scene_instance", { instance: "res://a.tscn", index: -1 }],
      ["add_scene_instance", { instance: "res://a.tscn", index: 1.5 }],
      ["add_scene_instance", { instance: "res://a.tscn", properties: [1] }],
      ["save_scene", { overwrite: "no" }],
      ["save_scene", { save_as: "" }],
      ["play_scene", { mode: "editor" }],
      ["play_scene", { timeout_seconds: 0 }],
      ["play_scene", { timeout_seconds: 121 }],
      ["play_scene", { restart: 1 }],
      ["get_scene_exports", {}],
    ];
    for (const [name, args] of bad) {
      const result = (await client.callTool({ name, arguments: args })) as CallToolResult;
      expect(result.isError, `${name} ${JSON.stringify(args)}`).toBe(true);
    }
    expect(fake.helloCount).toBe(0);
    expect(fake.requests).toHaveLength(0);
  });

  it("forwards valid scene calls with the schema defaults filled in", async () => {
    const { client, fake } = await connect();
    const methods = [
      "get_scene_tree", "get_scene_file_content", "create_scene", "open_scene", "delete_scene",
      "add_scene_instance", "save_scene", "play_scene", "stop_scene", "get_scene_exports",
    ];
    for (const method of methods) fake.on(method, (params) => ({ result: { echoed: params } }));
    const call = async (name: string, args: Record<string, unknown>): Promise<unknown> => {
      const result = (await client.callTool({ name, arguments: args })) as CallToolResult;
      expect(result.isError, JSON.stringify(result)).toBeFalsy();
      return (result.structuredContent as { echoed: unknown }).echoed;
    };
    expect(await call("get_scene_tree", {})).toEqual({ root: ".", max_depth: 8, max_nodes: 500 });
    expect(await call("get_scene_file_content", { path: "a.tscn" })).toEqual({ path: "a.tscn", max_bytes: 262144 });
    expect(await call("create_scene", { path: "a.tscn", root_type: "Node2D" })).toEqual({
      path: "a.tscn", root_type: "Node2D", open: true, overwrite: false,
    });
    expect(await call("open_scene", { path: "a.tscn" })).toEqual({ path: "a.tscn" });
    expect(await call("delete_scene", { path: "a.tscn" })).toEqual({ path: "a.tscn", force: false, permanent: false });
    expect(await call("add_scene_instance", { instance: "e.tscn", properties: { position: [1, 2] } })).toEqual({
      instance: "e.tscn", parent: ".", properties: { position: [1, 2] },
    });
    expect(await call("save_scene", {})).toEqual({ overwrite: false });
    expect(await call("play_scene", {})).toEqual({ mode: "main", restart: false, timeout_seconds: 30 });
    expect(await call("stop_scene", {})).toEqual({});
    expect(await call("get_scene_exports", { path: "a.tscn" })).toEqual({ path: "a.tscn" });
    expect(fake.requests.map((r) => r.method)).toEqual(methods);
  });

  it("rejects invalid node tool arguments without contacting the editor", async () => {
    const { client, fake } = await connect();
    const bad: Array<[string, Record<string, unknown>]> = [
      ["add_node", {}],
      ["add_node", { type: "" }],
      ["add_node", { type: "Node", index: -1 }],
      ["add_node", { type: "Node", properties: [1] }],
      ["delete_node", {}],
      ["duplicate_node", { path: "A", index: 1.5 }],
      ["move_node", { path: "A", keep_global_transform: "yes" }],
      ["rename_node", { path: "A" }],
      ["rename_node", { path: "A", name: "" }],
      ["update_property", { path: "A", properties: [] }],
      ["get_node_properties", { path: "A", limit: 0 }],
      ["get_node_properties", { path: "A", limit: 1001 }],
      ["add_resource", { path: "A" }],
      ["set_anchor_preset", { path: "A", preset: "middle" }],
      ["set_anchor_preset", { path: "A", preset: "center", resize_mode: "grow" }],
      ["connect_signal", { source: "A", signal: "s", target: "B", method: "m", flags: ["sometimes"] }],
      ["connect_signal", { source: "A", signal: "s", target: "B", method: "m", unbinds: 33 }],
      ["disconnect_signal", { source: "A", signal: "s", target: "B" }],
      ["get_node_groups", {}],
      ["set_node_groups", { path: "A", add: "g" }],
      ["find_nodes_in_group", { group: "" }],
      ["find_nodes_in_group", { group: "g", limit: 2001 }],
      ["select_nodes", { paths: [] }],
      ["select_nodes", { paths: Array.from({ length: 201 }, (_, i) => `N${i}`) }],
    ];
    for (const [name, args] of bad) {
      const result = (await client.callTool({ name, arguments: args })) as CallToolResult;
      expect(result.isError, `${name} ${JSON.stringify(args)}`).toBe(true);
    }
    expect(fake.requests).toHaveLength(0);
  });

  it("forwards valid node tool calls with the schema defaults filled in", async () => {
    const { client, fake } = await connect();
    const methods = [
      "add_node", "delete_node", "duplicate_node", "move_node", "rename_node", "update_property", "get_node_properties",
      "add_resource", "set_anchor_preset", "connect_signal", "disconnect_signal", "get_node_groups", "set_node_groups",
      "find_nodes_in_group", "get_editor_selection", "select_nodes", "clear_editor_selection",
    ];
    for (const method of methods) fake.on(method, (params) => ({ result: { echoed: params } }));
    const call = async (name: string, args: Record<string, unknown>): Promise<unknown> => {
      const result = (await client.callTool({ name, arguments: args })) as CallToolResult;
      expect(result.isError, JSON.stringify(result)).toBeFalsy();
      return (result.structuredContent as { echoed: unknown }).echoed;
    };
    expect(await call("add_node", { type: "Node2D" })).toEqual({ type: "Node2D", parent: "." });
    expect(await call("delete_node", { path: "A" })).toEqual({ path: "A" });
    expect(await call("duplicate_node", { path: "A" })).toEqual({ path: "A" });
    expect(await call("move_node", { path: "A", index: 0 })).toEqual({ path: "A", index: 0, keep_global_transform: true });
    expect(await call("rename_node", { path: "A", name: "B" })).toEqual({ path: "A", name: "B" });
    expect(await call("update_property", { path: "A", property: "visible", value: false })).toEqual({ path: "A", property: "visible", value: false });
    expect(await call("get_node_properties", { path: "A" })).toEqual({ path: "A", changed_only: true, limit: 200 });
    expect(await call("add_resource", { path: "A", property: "shape", type: "BoxShape3D" })).toEqual({ path: "A", property: "shape", type: "BoxShape3D" });
    expect(await call("set_anchor_preset", { path: "A", preset: "full_rect" })).toEqual({ path: "A", preset: "full_rect", resize_mode: "minsize", margin: 0 });
    expect(await call("connect_signal", { source: "A", signal: "s", target: "B", method: "m" })).toEqual({
      source: "A", signal: "s", target: "B", method: "m", unbinds: 0, allow_missing_method: false,
    });
    expect(await call("disconnect_signal", { source: "A", signal: "s", target: "B", method: "m" })).toEqual({ source: "A", signal: "s", target: "B", method: "m" });
    expect(await call("get_node_groups", { path: "A" })).toEqual({ path: "A" });
    expect(await call("set_node_groups", { path: "A", add: ["g"] })).toEqual({ path: "A", add: ["g"] });
    expect(await call("find_nodes_in_group", { group: "g" })).toEqual({ group: "g", limit: 200 });
    expect(await call("get_editor_selection", {})).toEqual({});
    expect(await call("select_nodes", { paths: ["A"] })).toEqual({ paths: ["A"], inspect: true, add: false });
    expect(await call("clear_editor_selection", {})).toEqual({});
    expect(fake.requests.map((r) => r.method)).toEqual(methods);
  });

  it("gives play_scene a request timeout longer than its own timeout_seconds", async () => {
    const { client, fake } = await connect({ requestTimeoutMs: 300 });
    const slow = async (): Promise<{ result: Record<string, unknown> }> => {
      await new Promise((r) => setTimeout(r, 700));
      return { result: { playing: true } };
    };
    fake.on("play_scene", slow);
    fake.on("stop_scene", slow);
    const played = (await client.callTool({ name: "play_scene", arguments: { timeout_seconds: 1 } })) as CallToolResult;
    expect(played.isError, JSON.stringify(played)).toBeFalsy();
    const stopped = (await client.callTool({ name: "stop_scene", arguments: {} })) as CallToolResult;
    expect(errorOf(stopped).code).toBe("timeout");
  });

  it("wait_for_editor returns hello fields plus waited_seconds", async () => {
    const { client, fake } = await connect();
    const result = (await client.callTool({ name: "wait_for_editor", arguments: {} })) as CallToolResult;
    expect(result.structuredContent).toMatchObject({
      protocol: 1,
      plugin_version: "0.1.0",
      godot_version: "4.7.2-stable",
      project_path: fake.projectDir,
      headless: true,
    });
    expect(typeof (result.structuredContent as { waited_seconds: number }).waited_seconds).toBe("number");
  });

  it("wait_for_editor names the last reason on timeout", async () => {
    const { client, fake } = await connect();
    fake.removeEndpoint();
    const started = Date.now();
    const result = (await client.callTool({ name: "wait_for_editor", arguments: { timeout_seconds: 1 } })) as CallToolResult;
    const elapsed = Date.now() - started;
    const error = errorOf(result);
    expect(error.code).toBe("timeout");
    expect(error.message).toContain("endpoint_missing");
    expect(elapsed).toBeGreaterThanOrEqual(900);
    expect(elapsed).toBeLessThan(2_500);
  });

  it("wait_for_editor reports unauthorized as the last reason when the token is wrong", async () => {
    const { client, fake } = await connect();
    fake.writeEndpoint({ token: "0".repeat(64) });
    const result = (await client.callTool({ name: "wait_for_editor", arguments: { timeout_seconds: 1 } })) as CallToolResult;
    const error = errorOf(result);
    expect(error.code).toBe("timeout");
    expect(error.message).toContain("(unauthorized)");
  });

  it("wait_for_editor succeeds once the editor appears", async () => {
    const { client, fake } = await connect();
    await fake.stopListening();
    fake.removeEndpoint();
    const pending = client.callTool({ name: "wait_for_editor", arguments: { timeout_seconds: 10 } });
    await new Promise((r) => setTimeout(r, 1_200));
    await fake.listen();
    const result = (await pending) as CallToolResult;
    expect(result.isError).toBeFalsy();
    expect((result.structuredContent as { waited_seconds: number }).waited_seconds).toBeGreaterThanOrEqual(1);
  });

  it("refuses a tool when the editor is older than minGodot", async () => {
    const { client, fake } = await connect({ fake: { godotVersion: "4.4.1-stable" } });
    const result = (await client.callTool({ name: "get_project_info", arguments: {} })) as CallToolResult;
    expect(errorOf(result).code).toBe("unsupported_version");
    expect(fake.requests).toHaveLength(0);
  });

  it("applies the toolset filter and the wip flag", async () => {
    const extra = [
      defineTool({ name: "wip_tool", toolset: "core", status: "wip", title: "w", description: "w", input: z.object({}), handler: async () => ({}) }),
      defineTool({ name: "scene_tool", toolset: "scene", status: "stable", title: "s", description: "s", input: z.object({}), handler: async () => ({}) }),
    ];
    const hidden = await connect({ tools: extra, argv: ["--toolsets", "scene"] });
    expect((await hidden.client.listTools()).tools.map((t) => t.name)).toEqual(["scene_tool"]);
    const shown = await connect({ tools: extra, env: { GODOT_MCP_MAX_INCLUDE_WIP: "1" } });
    expect((await shown.client.listTools()).tools.map((t) => t.name)).toEqual(["wip_tool", "scene_tool"]);
  });

  it("refuses to start with duplicate tool names", () => {
    const dup = defineTool({ name: "get_project_info", toolset: "core", status: "stable", title: "d", description: "d", input: z.object({}), handler: async () => ({}) });
    const editor = new EditorClient({ locateProject: () => "/nowhere" });
    expect(() => createServer(config(), { editor, tools: [dup, dup] })).toThrow(/Duplicate tool name/);
  });
});

describe("the VFX library tools without an editor call", () => {
  it("list_shader_templates and list_vfx_recipes filter the library; the create tools forward their defaults", async () => {
    const { client, fake } = await connect();
    const structured = async (name: string, args: Record<string, unknown>): Promise<Record<string, unknown>> => {
      const result = (await client.callTool({ name, arguments: args })) as CallToolResult;
      expect(result.isError, JSON.stringify(result)).toBeFalsy();
      return result.structuredContent as Record<string, unknown>;
    };
    const post = (await structured("list_shader_templates", { for: "post" })) as { templates: Array<{ name: string; category: string }>; total: number };
    expect(post.total).toBe(9);
    expect(post.templates.every((t) => t.category === "post")).toBe(true);
    const water = (await structured("list_shader_templates", { query: "water" })) as { templates: Array<{ name: string }> };
    expect(water.templates.map((t) => t.name)).toEqual(expect.arrayContaining(["water_simple", "water_stylized"]));
    const twoD = (await structured("list_vfx_recipes", { for: "2d" })) as { recipes: Array<{ name: string; dimension: string }>; total: number };
    expect(twoD.total).toBe(7);
    expect(twoD.recipes.every((r) => r.dimension === "2d")).toBe(true);
    const fire = (await structured("list_vfx_recipes", { category: "fire" })) as { recipes: Array<{ name: string }> };
    expect(fire.recipes.map((r) => r.name).sort()).toEqual(["campfire", "fire_trail", "torch"]);
    expect(fake.requests.filter((r) => r.method.startsWith("list_"))).toEqual([]);
    for (const method of ["create_shader_from_template", "create_vfx"]) fake.on(method, (params) => ({ result: { echoed: params } }));
    expect((await structured("create_shader_from_template", { template: "toon" })).echoed).toEqual({ template: "toon", overwrite: false });
    expect((await structured("create_vfx", { recipe: "torch" })).echoed).toEqual({ recipe: "torch", overwrite: false });
    const bad = (await client.callTool({ name: "list_vfx_recipes", arguments: { category: "ui_2d" } })) as CallToolResult;
    expect(bad.isError).toBe(true);
    expect(JSON.stringify(bad.content)).toContain("category");
  });
});
