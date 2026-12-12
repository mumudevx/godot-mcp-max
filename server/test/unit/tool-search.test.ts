import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { InMemoryTransport } from "@modelcontextprotocol/sdk/inMemory.js";
import { ToolListChangedNotificationSchema, type CallToolResult } from "@modelcontextprotocol/sdk/types.js";
import { afterEach, describe, expect, it } from "vitest";
import { EditorClient } from "../../src/bridge/editor-client.js";
import { parseArgs, type ServerConfig } from "../../src/config.js";
import { ALL_TOOLS, createServer } from "../../src/server.js";
import { firstSentence, inputJsonSchema, nearestNames, searchTools, stem, terms } from "../../src/tools/tool-search.js";

const cleanups: Array<() => Promise<void> | void> = [];
afterEach(async () => {
  while (cleanups.length > 0) await cleanups.pop()?.();
});

function config(argv: string[]): ServerConfig {
  const parsed = parseArgs(argv, {}, process.cwd());
  if (parsed.kind !== "run") throw new Error("expected run");
  return parsed.config;
}

async function connect(argv: string[] = []): Promise<{ client: Client; notifications: number[] }> {
  const editor = new EditorClient({ locateProject: () => "/nowhere" });
  cleanups.push(() => editor.close());
  const created = createServer(config(argv), { editor, log: () => {} });
  const [clientTransport, serverTransport] = InMemoryTransport.createLinkedPair();
  await created.server.connect(serverTransport);
  const client = new Client({ name: "unit-test", version: "0.0.0" });
  const notifications: number[] = [];
  client.setNotificationHandler(ToolListChangedNotificationSchema, () => {
    notifications.push(Date.now());
  });
  await client.connect(clientTransport);
  cleanups.push(() => client.close());
  return { client, notifications };
}

const stable = ALL_TOOLS.filter((t) => t.status === "stable");
const top = (query: string, n = 3): string[] => searchTools(stable, query).slice(0, n).map((h) => h.tool.name);

function structured(result: unknown): Record<string, unknown> {
  const r = result as CallToolResult;
  expect(r.isError, JSON.stringify(r)).toBeFalsy();
  return r.structuredContent as Record<string, unknown>;
}

function errorOf(result: unknown): { code: string; message: string; hint?: string; data?: unknown } {
  const r = result as CallToolResult;
  expect(r.isError).toBe(true);
  return (r.structuredContent as { error: { code: string; message: string; hint?: string; data?: unknown } }).error;
}

/**
 * Plain task phrasings and the tool that must be in the top 3. Covers every
 * toolset. Where a query has more than one good answer, the table names the
 * one a client would most likely call first.
 */
const RANKING: ReadonlyArray<readonly [string, string]> = [
  // From the spec.
  ["make the enemy flash white when hit", "list_shader_templates"],
  ["see how the scene looks from four sides", "capture_view_set"],
  ["run my GUT tests", "run_gut_tests"],
  ["paint tiles", "tilemap_set_cell"],
  ["export a pck", "export_patch_pck"],
  ["find unused files", "find_unused_resources"],
  ["add a joystick", "add_virtual_joystick"],
  ["how do I make an outline", "list_shader_templates"],
  // core
  ["change a project setting", "set_project_setting"],
  ["add a global singleton", "add_autoload"],
  ["add an input action for jump", "set_input_action"],
  ["find a file by name", "search_files"],
  ["grep for a word in all scripts", "search_in_files"],
  ["resolve a uid", "uid_to_project_path"],
  // scene
  ["rename a node", "rename_node"],
  ["connect a signal to a method", "connect_signal"],
  ["instance a scene into another", "add_scene_instance"],
  ["open a scene in the editor", "open_scene"],
  ["play the main scene", "play_scene"],
  // script
  ["lint my scripts", "lint_gdscript"],
  ["does this script compile", "validate_script"],
  ["godot class docs for CharacterBody2D", "get_class_reference"],
  // editor
  ["read the output log", "get_output_log"],
  ["what errors did the game print", "get_editor_errors"],
  ["screenshot the editor", "get_editor_screenshot"],
  ["move the editor camera", "set_editor_camera"],
  ["compare two images", "compare_screenshots"],
  // runtime
  ["take a screenshot of the running game", "get_game_screenshot"],
  ["slow motion", "set_game_speed"],
  ["measure fps of the running game", "get_performance_monitors"],
  ["click the start button", "click_button_by_text"],
  ["record frames of the game", "record_frames"],
  // resource
  ["wait for the asset import", "wait_for_import"],
  // shader
  ["set a shader uniform", "set_shader_param"],
  ["create a material with a custom shader", "assign_shader_material"],
  // visual
  ["set up lighting for my 3d scene", "setup_lighting"],
  ["add a lamp", "setup_lighting"],
  ["environment fog and sky", "setup_environment"],
  ["rain particles", "create_particles"],
  ["set particle colors", "set_particle_color_gradient"],
  // input
  ["press the jump key in the game", "simulate_key"],
  ["record input and replay it", "start_recording"],
  // testing
  ["check that a label shows the score text", "assert_screen_text"],
  ["stress test the game", "run_stress_test"],
  // animation
  ["create an animation for the door", "create_animation"],
  ["add a state machine transition", "add_state_machine_transition"],
  ["inverse kinematics for the arm", "setup_ik_modifier"],
  // physics
  ["add a collision shape", "setup_collision"],
  ["set collision layers", "set_physics_layers"],
  ["add a raycast", "add_raycast"],
  // navigation
  ["bake the navmesh", "bake_navigation_mesh"],
  ["pathfinding agent for the enemy", "setup_navigation_agent"],
  // audio
  ["add background music", "add_audio_player"],
  ["add a reverb effect to the audio bus", "add_audio_bus_effect"],
  // tilemap
  ["fill a rectangle of tiles", "tilemap_fill_rect"],
  ["make a tileset from a png", "tilemap_setup_tileset"],
  // ui
  ["create a theme for the menu", "create_theme"],
  ["change the button font size", "set_theme_font_size"],
  // batch
  ["set a property on all enemies", "batch_set_property"],
  ["find all nodes of type Area2D", "find_nodes_by_type"],
  // analysis
  ["find circular dependencies", "detect_circular_dependencies"],
  ["who uses this script", "find_script_references"],
  ["how big is my project", "get_project_statistics"],
  // headless
  ["run gdscript without the editor", "run_headless_script"],
  ["where is the godot executable", "get_godot_executable"],
  // export
  ["build a release for windows", "export_project"],
  ["list export presets", "list_export_presets"],
  // lookdev
  ["make a turntable video of the model", "capture_turntable"],
  ["light rig for the character", "setup_light_rig"],
  // vfx
  ["create an explosion effect", "create_vfx"],
  ["make sparks when the sword hits", "create_vfx"],
  ["add fire particles", "create_particles"],
  ["add a vignette post process", "add_post_process"],
  ["dissolve shader", "list_shader_templates"],
  ["create a shader from the library", "create_shader_from_template"],
];

describe("find_tools ranking", () => {
  it("has at least forty queries, covering every toolset", () => {
    expect(RANKING.length).toBeGreaterThanOrEqual(40);
    const covered = new Set(RANKING.map(([, name]) => stable.find((t) => t.name === name)?.toolset));
    const toolsets = new Set(stable.map((t) => t.toolset));
    expect([...toolsets].filter((t) => !covered.has(t))).toEqual([]);
  });

  it.each(RANKING)("%s -> %s in the top 3", (query, expected) => {
    expect(stable.map((t) => t.name)).toContain(expected);
    expect(top(query)).toContain(expected);
  });

  it("puts an exact name first and ranks prefix matches next", () => {
    for (const tool of stable) expect(top(tool.name, 1), tool.name).toEqual([tool.name]);
    expect(top("tilemap_", 7).every((n) => n.startsWith("tilemap_"))).toBe(true);
    expect(top("capture", 5).every((n) => n.startsWith("capture"))).toBe(true);
    // Part of a word: anim finds the animation tools.
    const anim = searchTools(stable, "anim").slice(0, 8).map((h) => h.tool.toolset);
    expect(anim.every((t) => t === "animation")).toBe(true);
  });

  it("matches synonyms and inflected forms", () => {
    expect(stem("settings")).toBe(stem("setting"));
    expect(stem("lights")).toBe(stem("lighting"));
    expect(stem("painted")).toBe(stem("paint"));
    expect(stem("created")).toBe(stem("create"));
    expect(stem("running")).toBe("run");
    expect(stem("string")).toBe("string");
    expect(top("lamp", 5)).toContain("setup_lighting");
    expect(top("material", 8)).toEqual(expect.arrayContaining(["assign_shader_material"]));
    expect(top("vfx particles", 5)).toContain("create_particles");
    expect(top("capture image of the game", 5)).toContain("get_game_screenshot");
    expect(top("build the game")).toContain("export_project");
    expect(top("animate a door", 5).some((n) => stable.find((t) => t.name === n)?.toolset === "animation")).toBe(true);
    expect(top("assertions")).toEqual(expect.arrayContaining(["assert_node_state"]));
  });

  it("drops stop words, so questions work", () => {
    expect(terms("how do I make an outline")).toEqual(["outlin"]);
    expect(top("How can I take a screenshot of the editor?")).toContain("get_editor_screenshot");
  });

  it("finds nothing for nonsense and keeps manifest order on ties", () => {
    expect(searchTools(stable, "xyzzy plugh qwfp")).toEqual([]);
    const hits = searchTools(stable, "tilemap_");
    for (let i = 1; i < hits.length; i++) expect(hits[i - 1]!.score).toBeGreaterThanOrEqual(hits[i]!.score);
  });

  it("filters by toolset", () => {
    const hits = searchTools(stable, "screenshot", { toolset: "runtime" });
    expect(hits.length).toBeGreaterThan(0);
    expect(hits.every((h) => h.tool.toolset === "runtime")).toBe(true);
  });

  it("names the nearest tools for a misspelt name", () => {
    expect(nearestNames(stable, "create_vfxs")[0]).toBe("create_vfx");
    expect(nearestNames(stable, "tilemap_set_cells")).toContain("tilemap_set_cell");
    expect(nearestNames(stable, "make_explosion")).toContain("create_vfx");
  });

  it("cuts the first sentence without splitting e.g.", () => {
    expect(firstSentence("Reads a file, e.g. a scene. More here.")).toBe("Reads a file, e.g. a scene.");
    expect(firstSentence("No full stop")).toBe("No full stop");
  });

  it("gives each tool the input schema tools/list shows", async () => {
    const { client } = await connect(["--profile", "full"]);
    const listed = (await client.listTools()).tools;
    expect(listed).toHaveLength(stable.length);
    for (const tool of stable) {
      expect(inputJsonSchema(tool), tool.name).toEqual(listed.find((t) => t.name === tool.name)?.inputSchema);
    }
  });
});

describe("find_tools over MCP", () => {
  it("searches tools that are off, says how to load them and lists them only after enable", async () => {
    const { client, notifications } = await connect();
    const listedBefore = (await client.listTools()).tools.map((t) => t.name);
    expect(listedBefore).toContain("find_tools");
    expect(listedBefore).not.toContain("list_shader_templates");

    const found = structured(await client.callTool({ name: "find_tools", arguments: { query: "outline shader" } }));
    const tools = found.tools as Array<{ name: string; toolset: string; enabled: boolean; title: string; description: string; score: number }>;
    expect(tools.length).toBeGreaterThan(0);
    expect(tools.length).toBeLessThanOrEqual(8);
    expect(found.total).toBeGreaterThanOrEqual(tools.length);
    const library = tools.find((t) => t.name === "list_shader_templates");
    expect(library).toMatchObject({ toolset: "vfx", enabled: false, title: "List shader templates" });
    expect(library?.description).not.toContain(". ");
    expect(found.hint).toContain("enable_toolsets");
    expect(found.hint).toContain('"enable": true');
    expect(found).not.toHaveProperty("enabled_now");
    expect(notifications).toHaveLength(0);

    const enabled = structured(await client.callTool({ name: "find_tools", arguments: { query: "outline shader", limit: 3, enable: true } }));
    expect(enabled.enabled_now).toEqual(expect.arrayContaining(["vfx"]));
    expect(enabled.tools_after as number).toBeGreaterThan(enabled.tools_before as number);
    expect((enabled.tools as Array<{ enabled: boolean }>).every((t) => t.enabled)).toBe(true);
    await expect.poll(() => notifications.length).toBe(1);
    expect((await client.listTools()).tools.map((t) => t.name)).toContain("list_shader_templates");
  });

  it("limit, toolset, include_enabled and schema", async () => {
    const { client } = await connect();
    const one = structured(await client.callTool({ name: "find_tools", arguments: { query: "scene", limit: 1 } }));
    expect(one.tools).toHaveLength(1);
    expect(one.total as number).toBeGreaterThan(1);
    const audio = structured(await client.callTool({ name: "find_tools", arguments: { query: "add", toolset: "audio", limit: 30 } }));
    expect((audio.tools as Array<{ toolset: string }>).every((t) => t.toolset === "audio")).toBe(true);
    const offOnly = structured(await client.callTool({ name: "find_tools", arguments: { query: "screenshot", include_enabled: false, limit: 30 } }));
    expect((offOnly.tools as Array<{ enabled: boolean; name: string }>).every((t) => !t.enabled)).toBe(true);
    expect((offOnly.tools as Array<{ name: string }>).map((t) => t.name)).not.toContain("get_editor_screenshot");
    const withSchema = structured(await client.callTool({ name: "find_tools", arguments: { query: "create_vfx", limit: 1, schema: true } }));
    const vfx = (withSchema.tools as Array<{ name: string; input_schema: { properties: Record<string, unknown>; required?: string[] } }>)[0]!;
    expect(vfx.name).toBe("create_vfx");
    expect(vfx.input_schema.properties).toHaveProperty("recipe");
    expect(vfx.input_schema).not.toHaveProperty("$schema");
    const max = (await client.callTool({ name: "find_tools", arguments: { query: "scene", limit: 31 } })) as CallToolResult;
    expect(max.isError).toBe(true);
  });

  it("refuses no query, a stop-word-only query and an unknown toolset; nonsense finds nothing", async () => {
    const { client } = await connect();
    for (const args of [{}, { query: "" }, { query: "   " }, { query: "how do I" }]) {
      const error = errorOf(await client.callTool({ name: "find_tools", arguments: args }));
      expect(error.code).toBe("invalid_params");
      expect(error.hint).toContain('{"query": "outline shader"}');
    }
    expect(errorOf(await client.callTool({ name: "find_tools", arguments: { query: "light", toolset: "sound" } })).hint).toContain("vfx");
    const none = structured(await client.callTool({ name: "find_tools", arguments: { query: "xyzzy plugh" } }));
    expect(none).toMatchObject({ tools: [], total: 0 });
    expect(none.hint).toContain("list_toolsets");
  });
});

describe("call_tool over MCP", () => {
  it("runs a tool that is off, turning its toolset on, with the same result as a direct call", async () => {
    const { client, notifications } = await connect();
    const args = { query: "outline" };
    const viaCall = (await client.callTool({ name: "call_tool", arguments: { name: "list_shader_templates", arguments: args } })) as CallToolResult;
    expect(viaCall.isError).toBeFalsy();
    await expect.poll(() => notifications.length).toBe(1);
    expect((await client.listTools()).tools.map((t) => t.name)).toContain("list_shader_templates");
    const direct = (await client.callTool({ name: "list_shader_templates", arguments: args })) as CallToolResult;
    expect(viaCall).toEqual(direct);
    // A tool that is already on: no change, no notification.
    const again = (await client.callTool({ name: "call_tool", arguments: { name: "list_shader_templates", arguments: args } })) as CallToolResult;
    expect(again).toEqual(direct);
    const info = (await client.callTool({ name: "call_tool", arguments: { name: "list_toolsets" } })) as CallToolResult;
    expect(info.structuredContent).toMatchObject({ profile: "minimal" });
    expect(notifications).toHaveLength(1);
  });

  it("bad arguments give the same validation error as a direct call", async () => {
    const first = await connect();
    const viaCall = (await first.client.callTool({ name: "call_tool", arguments: { name: "list_vfx_recipes", arguments: { category: "ui_2d" } } })) as CallToolResult;
    const second = await connect(["--profile", "full"]);
    const direct = (await second.client.callTool({ name: "list_vfx_recipes", arguments: { category: "ui_2d" } })) as CallToolResult;
    expect(direct.isError).toBe(true);
    expect(viaCall).toEqual(direct);
    expect(JSON.stringify(viaCall.content)).toContain("Input validation error");
  });

  it("an unknown name is not_found with the nearest names; call_tool cannot call itself", async () => {
    const { client } = await connect();
    const error = errorOf(await client.callTool({ name: "call_tool", arguments: { name: "create_vfxs", arguments: {} } }));
    expect(error.code).toBe("not_found");
    expect((error.data as { nearest: string[] }).nearest[0]).toBe("create_vfx");
    expect(error.hint).toContain("create_vfx");
    expect(error.hint).toContain("find_tools");
    expect(errorOf(await client.callTool({ name: "call_tool", arguments: { name: "call_tool", arguments: {} } })).code).toBe("invalid_params");
  });

  it("a direct call to a tool that is off names find_tools and call_tool in its hint", async () => {
    const { client } = await connect();
    const error = errorOf(await client.callTool({ name: "create_vfx", arguments: { recipe: "torch" } }));
    expect(error.code).toBe("toolset_disabled");
    expect(error.hint).toContain("call_tool");
    expect(error.hint).toContain("find_tools");
  });
});

describe("instructions", () => {
  it("say how many tools there are, how many are listed and how to find the rest; they stay short", async () => {
    const { client } = await connect();
    const text = client.getInstructions() ?? "";
    expect(text).toContain(`${stable.length} tools`);
    expect(text).toContain("lists 70 of them (the minimal profile)");
    for (const word of ["find_tools", "enable_toolsets", "call_tool"]) expect(text).toContain(word);
    expect(Buffer.byteLength(text)).toBeLessThan(800);
    const full = await connect(["--profile", "full"]);
    const fullText = full.client.getInstructions() ?? "";
    expect(fullText).toContain("All of them are listed");
    expect(Buffer.byteLength(fullText)).toBeLessThan(400);
  });
});
