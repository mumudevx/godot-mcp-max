import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { ToolSession } from "../helpers/project-tools.js";
import { playGame, RUNTIME_ALLOWED_ERRORS, startRuntimeSession } from "../helpers/runtime-tools.js";
import { slowLimit } from "../helpers/slow.js";

// The read-only runtime tools against the fixture game: get_game_scene_tree,
// get_game_node_properties, batch_get_properties, find_nodes_by_script,
// get_autoload, wait_for_node, get_performance_monitors and
// get_editor_performance.

interface GameNode {
  name: string;
  type: string;
  path: string;
  script?: string;
  instance?: string;
  groups?: string[];
  visible?: boolean;
  properties?: Record<string, unknown>;
  matched?: boolean;
  children: GameNode[];
  children_omitted?: number;
}

interface GameTree {
  root: GameNode;
  total_nodes: number;
  returned_nodes: number;
  truncated: boolean;
  current_scene: string | null;
  paused: boolean;
  matched_nodes?: number;
}

interface Props {
  path: string;
  type: string;
  script?: string;
  properties: Record<string, { value: unknown; type: string }>;
  total: number;
  truncated: boolean;
}

let session: ToolSession;

beforeAll(async () => {
  session = await startRuntimeSession();
  // Refusals without a game first.
  for (const tool of [
    "get_game_scene_tree",
    "get_game_node_properties",
    "batch_get_properties",
    "find_nodes_by_script",
    "get_autoload",
    "wait_for_node",
    "get_performance_monitors",
  ]) {
    const error = await session.fail(tool, { path: ".", queries: [{ path: ".", names: ["x"] }], script: "x" });
    expect(error.code, tool).toBe("game_not_running");
  }
  await playGame(session);
  const late = await session.ok<{ found: boolean }>("wait_for_node", { path: "LateNode", timeout_ms: 10_000 });
  expect(late.found).toBe(true);
});

afterAll(async () => {
  if (session?.editor.running) await session.ok("stop_scene");
  await session?.stop(RUNTIME_ALLOWED_ERRORS);
});

const paths = (node: GameNode): string[] => [node.path, ...node.children.flatMap(paths)];
const find = (node: GameNode, path: string): GameNode | undefined =>
  node.path === path ? node : node.children.map((c) => find(c, path)).find((n) => n !== undefined);

describe("get_game_scene_tree", () => {
  it("lists the current scene with scripts, groups, visibility and runtime nodes", async () => {
    const tree = await session.ok<GameTree>("get_game_scene_tree");
    expect(tree.current_scene).toBe("/root/Main");
    expect(tree.paused).toBe(false);
    expect(tree.root).toMatchObject({
      name: "Main",
      type: "Node2D",
      path: "/root/Main",
      script: "res://runtime_fixture/main.gd",
      instance: "res://runtime_fixture/main.tscn",
      visible: true,
    });
    expect(paths(tree.root)).toEqual([
      "/root/Main",
      "/root/Main/Mover",
      "/root/Main/Data",
      "/root/Main/Enemies",
      "/root/Main/UI",
      "/root/Main/World",
      "/root/Main/LateNode",
      "/root/Main/Enemies/Enemy1",
      "/root/Main/Enemies/Enemy2",
      "/root/Main/Enemies/Boss",
      "/root/Main/UI/Score",
      "/root/Main/World/Mesh",
    ].sort((a, b) => paths(tree.root).indexOf(a) - paths(tree.root).indexOf(b)));
    expect(tree.total_nodes).toBe(12);
    expect(tree.returned_nodes).toBe(12);
    expect(tree.truncated).toBe(false);
    expect(find(tree.root, "/root/Main/Mover")).toMatchObject({ groups: ["movers"], visible: true, script: "res://runtime_fixture/mover.gd" });
    expect(find(tree.root, "/root/Main/Enemies/Enemy2")).toMatchObject({ visible: false, groups: ["enemies"] });
    expect(find(tree.root, "/root/Main/Enemies/Boss")?.groups?.sort()).toEqual(["bosses", "enemies"]);
    // Plain Nodes have no visibility; a CanvasLayer is not a CanvasItem.
    expect(find(tree.root, "/root/Main/Data")?.visible).toBeUndefined();
    expect(find(tree.root, "/root/Main/LateNode")).toMatchObject({ type: "Node2D", groups: ["late"] });
  });

  it("starts at /root to include the autoloads, and at any node by absolute or relative path", async () => {
    const all = await session.ok<GameTree>("get_game_scene_tree", { root: "/root", max_depth: 2 });
    expect(all.root).toMatchObject({ name: "root", type: "Window", path: "/root" });
    expect(all.root.children.map((c) => c.name)).toEqual(["RuntimeState", "GodotMcpMaxBridge", "Game", "Settings", "Main"]);
    expect(all.total_nodes).toBe(17);
    expect(all.returned_nodes).toBe(6);
    expect(all.truncated).toBe(true);
    expect(all.root.children.find((c) => c.name === "Main")?.children_omitted).toBe(6);
    const enemies = await session.ok<GameTree>("get_game_scene_tree", { root: "Enemies" });
    expect(enemies.root.path).toBe("/root/Main/Enemies");
    expect(enemies.total_nodes).toBe(4);
    const absolute = await session.ok<GameTree>("get_game_scene_tree", { root: "/root/Main/Enemies" });
    expect(absolute.root).toEqual(enemies.root);
    const dot = await session.ok<GameTree>("get_game_scene_tree", { root: ".", max_depth: 1 });
    expect(dot.root.path).toBe("/root/Main");
    expect(dot.root.children_omitted).toBe(6);
  });

  it("limits breadth-first and reads properties on the nodes that have them", async () => {
    const limited = await session.ok<GameTree>("get_game_scene_tree", { limit: 3 });
    expect(paths(limited.root)).toEqual(["/root/Main", "/root/Main/Mover", "/root/Main/Data"]);
    expect(limited).toMatchObject({ total_nodes: 12, returned_nodes: 3, truncated: true });
    const props = await session.ok<GameTree>("get_game_scene_tree", { root: "Enemies", include_properties: ["hp", "position", "nope"] });
    expect(find(props.root, "/root/Main/Enemies/Enemy1")?.properties).toEqual({ hp: 10, position: "Vector2(100, 0)" });
    expect(find(props.root, "/root/Main/Enemies/Enemy2")?.properties).toEqual({ hp: 3, position: "Vector2(200, 0)" });
    expect(props.root.properties).toEqual({ position: "Vector2(0, 0)" });
  });

  it("filters by type (class or class_name, subclasses included) and by group, keeping the ancestors", async () => {
    const sprites = await session.ok<GameTree>("get_game_scene_tree", { filter_type: "FixtureRuntimeEnemy" });
    expect(sprites.matched_nodes).toBe(3);
    expect(paths(sprites.root)).toEqual(["/root/Main", "/root/Main/Enemies", "/root/Main/Enemies/Enemy1", "/root/Main/Enemies/Enemy2", "/root/Main/Enemies/Boss"]);
    expect(sprites.root.matched).toBeUndefined();
    expect(find(sprites.root, "/root/Main/Enemies")?.matched).toBeUndefined();
    expect(find(sprites.root, "/root/Main/Enemies/Boss")?.matched).toBe(true);
    const bosses = await session.ok<GameTree>("get_game_scene_tree", { filter_group: "bosses" });
    expect(paths(bosses.root)).toEqual(["/root/Main", "/root/Main/Enemies", "/root/Main/Enemies/Boss"]);
    const both = await session.ok<GameTree>("get_game_scene_tree", { filter_group: "enemies", filter_type: "Sprite2D", limit: 2 });
    expect(both).toMatchObject({ matched_nodes: 3, truncated: true });
    expect(paths(both.root).filter((p) => p.includes("Enemy") || p.includes("Boss"))).toEqual(["/root/Main/Enemies/Enemy1", "/root/Main/Enemies/Enemy2"]);
    const engineClass = await session.ok<GameTree>("get_game_scene_tree", { filter_type: "MeshInstance3D" });
    expect(paths(engineClass.root)).toEqual(["/root/Main", "/root/Main/World", "/root/Main/World/Mesh"]);
    const none = await session.ok<GameTree>("get_game_scene_tree", { filter_group: "nobody" });
    expect(none).toMatchObject({ matched_nodes: 0, returned_nodes: 1, truncated: false });
  });

  it("refuses a missing root with close paths, and bad limits", async () => {
    const missing = await session.fail("get_game_scene_tree", { root: "Enemies/Enemy" });
    expect(missing.code).toBe("not_found");
    expect(missing.data?.suggestions).toEqual(expect.arrayContaining(["Enemies/Enemy1"]));
    const absolute = await session.fail("get_game_scene_tree", { root: "/root/Mian" });
    expect(absolute.data?.suggestions).toContain("/root/Main");
    expect((await session.fail("get_game_scene_tree", { limit: 0 })).code).toBe("invalid_params");
    expect((await session.fail("get_game_scene_tree", { max_depth: 65 })).code).toBe("invalid_params");
    expect((await session.fail("get_game_scene_tree", { include_properties: "x" })).code).toBe("invalid_params");
  });
});

describe("get_game_node_properties", () => {
  it("reads every readable property, script variables included (exported or not)", async () => {
    const data = await session.ok<Props>("get_game_node_properties", { path: "Data", limit: 1000 });
    expect(data).toMatchObject({ path: "/root/Main/Data", type: "Node", script: "res://runtime_fixture/data_holder.gd", truncated: false });
    expect(data.properties).toMatchObject({
      flag: { value: true, type: "bool" },
      count: { value: 7, type: "int" },
      speed: { value: 2.5, type: "float" },
      label: { value: "hello", type: "String" },
      tag: { value: "fixture", type: "StringName" },
      target_path: { value: "../Mover", type: "NodePath" },
      offset: { value: "Vector2(1, 2)", type: "Vector2" },
      cell: { value: "Vector2i(3, 4)", type: "Vector2i" },
      point: { value: "Vector3(1, 2, 3)", type: "Vector3" },
      tint: { value: "Color(1, 0, 0, 1)", type: "Color" },
      area: { value: "Rect2(0, 0, 10, 20)", type: "Rect2" },
      numbers: { value: [1, 2, 3], type: "Array[int]" },
      settings: { value: { level: 1 }, type: "Dictionary" },
      points: { value: ["Vector2(0, 0)", "Vector2(1, 1)"], type: "PackedVector2Array" },
      mode: { value: 0, type: "int" },
      elements: { value: 0, type: "int" },
      res: { value: null, type: "Resource" },
      box: { value: "AABB(0, 0, 0, 1, 1, 1)", type: "AABB" },
      secret_counter: { value: 11, type: "int" },
    });
    expect(data.total).toBe(Object.keys(data.properties).length);
  });

  it("reads live values that change while the game runs", async () => {
    const first = await session.ok<Props>("get_game_node_properties", { path: "Mover", names: ["position:x"] });
    await session.ok("wait_for_node", { path: "NeverThere", timeout_ms: 200 });
    const second = await session.ok<Props>("get_game_node_properties", { path: "/root/Main/Mover", names: ["position:x"] });
    expect(second.properties["position:x"]?.value as number).toBeGreaterThan(first.properties["position:x"]?.value as number);
    expect(second.properties["position:x"]?.type).toBe("float");
  });

  it("changed_only keeps values that differ from the class or script default; limit truncates", async () => {
    const changed = await session.ok<Props>("get_game_node_properties", { path: "Enemies/Enemy2", changed_only: true });
    expect(Object.keys(changed.properties)).toEqual(expect.arrayContaining(["position", "visible", "hp", "script"]));
    expect(changed.properties.hp).toEqual({ value: 3, type: "int" });
    expect(changed.properties.rotation).toBeUndefined();
    const enemy1 = await session.ok<Props>("get_game_node_properties", { path: "Enemies/Enemy1", changed_only: true });
    expect(enemy1.properties.hp).toBeUndefined();
    const limited = await session.ok<Props>("get_game_node_properties", { path: "Data", limit: 2 });
    expect(Object.keys(limited.properties)).toHaveLength(2);
    expect(limited.truncated).toBe(true);
    expect(limited.total).toBeGreaterThan(2);
  });

  it("refuses missing nodes and unknown properties with suggestions", async () => {
    const node = await session.fail("get_game_node_properties", { path: "Datta" });
    expect(node.code).toBe("not_found");
    expect(node.data?.suggestions).toContain("Data");
    const prop = await session.fail("get_game_node_properties", { path: "Data", names: ["cont"] });
    expect(prop.code).toBe("not_found");
    expect(prop.data?.suggestions).toContain("count");
    expect(prop.hint).toMatch(/count/);
    const sub = await session.fail("get_game_node_properties", { path: "Mover", names: ["position:q"] });
    expect(sub.data?.suggestions).toEqual(["x", "y"]);
    expect((await session.fail("get_game_node_properties", {})).code).toBe("invalid_params");
    expect((await session.fail("get_game_node_properties", { path: "Data", limit: 1001 })).code).toBe("invalid_params");
  });
});

describe("batch_get_properties", () => {
  it("reads many nodes in one frame; missing nodes and names are reported, not errors", async () => {
    const result = await session.ok<{ results: Array<{ path: string; found: boolean; properties: Record<string, { value: unknown }>; missing: string[] }>; frame: number }>(
      "batch_get_properties",
      {
        queries: [
          { path: "Mover", names: ["position", "speed"] },
          { path: "/root/RuntimeState", names: ["score", "nope"] },
          { path: "Ghost", names: ["visible"] },
          { path: "Enemies/Enemy1", names: ["hp", "position:x"] },
        ],
      },
    );
    expect(result.frame).toBeGreaterThan(0);
    expect(result.results).toEqual([
      { path: "/root/Main/Mover", found: true, properties: { position: { value: expect.stringMatching(/^Vector2\(/), type: "Vector2" }, speed: { value: 60, type: "float" } }, missing: [] },
      { path: "/root/RuntimeState", found: true, properties: { score: { value: 42, type: "int" } }, missing: ["nope"] },
      { path: "Ghost", found: false, properties: {}, missing: ["visible"] },
      { path: "/root/Main/Enemies/Enemy1", found: true, properties: { hp: { value: 10, type: "int" }, "position:x": { value: 100, type: "float" } }, missing: [] },
    ]);
  });

  it("refuses empty, oversized and malformed queries", async () => {
    expect((await session.fail("batch_get_properties", { queries: [] })).code).toBe("invalid_params");
    const many = Array.from({ length: 101 }, () => ({ path: ".", names: ["ticks"] }));
    expect((await session.fail("batch_get_properties", { queries: many })).message).toMatch(/at most 100/);
    expect((await session.fail("batch_get_properties", { queries: [{ path: "." }] })).message).toMatch(/names/);
    expect((await session.fail("batch_get_properties", { queries: [{ names: ["x"] }] })).message).toMatch(/path/);
    expect((await session.fail("batch_get_properties", {})).code).toBe("invalid_params");
  });
});

describe("find_nodes_by_script", () => {
  it("finds by class_name with subclasses, by res:// path, and without subclasses", async () => {
    const all = await session.ok<{ script: string; nodes: Array<{ path: string; type: string; script: string }>; total: number; truncated: boolean }>(
      "find_nodes_by_script",
      { script: "FixtureRuntimeEnemy" },
    );
    expect(all).toEqual({
      script: "res://runtime_fixture/enemy.gd",
      nodes: [
        { path: "/root/Main/Enemies/Enemy1", type: "Sprite2D", script: "res://runtime_fixture/enemy.gd" },
        { path: "/root/Main/Enemies/Enemy2", type: "Sprite2D", script: "res://runtime_fixture/enemy.gd" },
        { path: "/root/Main/Enemies/Boss", type: "Sprite2D", script: "res://runtime_fixture/boss.gd" },
      ],
      total: 3,
      truncated: false,
    });
    const exact = await session.ok<{ total: number }>("find_nodes_by_script", { script: "res://runtime_fixture/enemy.gd", include_subclasses: false });
    expect(exact.total).toBe(2);
    const boss = await session.ok<{ nodes: Array<{ path: string }> }>("find_nodes_by_script", { script: "res://runtime_fixture/boss.gd" });
    expect(boss.nodes.map((n) => n.path)).toEqual(["/root/Main/Enemies/Boss"]);
    const autoload = await session.ok<{ nodes: Array<{ path: string }> }>("find_nodes_by_script", { script: "res://runtime_fixture/runtime_state.gd" });
    expect(autoload.nodes.map((n) => n.path)).toEqual(["/root/RuntimeState"]);
    const limited = await session.ok<{ nodes: unknown[]; total: number; truncated: boolean }>("find_nodes_by_script", { script: "FixtureRuntimeEnemy", limit: 1 });
    expect(limited).toMatchObject({ total: 3, truncated: true });
    expect(limited.nodes).toHaveLength(1);
  });

  it("refuses unknown class names with suggestions, missing files and non-scripts", async () => {
    const unknown = await session.fail("find_nodes_by_script", { script: "FixtureRuntimeEnemi" });
    expect(unknown.code).toBe("not_found");
    expect(unknown.data?.suggestions).toContain("FixtureRuntimeEnemy");
    expect((await session.fail("find_nodes_by_script", { script: "res://nope.gd" })).code).toBe("not_found");
    expect((await session.fail("find_nodes_by_script", { script: "res://runtime_fixture/main.tscn" })).code).toBe("invalid_params");
    expect((await session.fail("find_nodes_by_script", {})).code).toBe("invalid_params");
  });
});

describe("get_autoload", () => {
  it("lists the autoload nodes in load order, the bridge among them", async () => {
    const list = await session.ok<{ autoloads: Array<Record<string, unknown>> }>("get_autoload");
    expect(list.autoloads).toEqual([
      { name: "RuntimeState", path: "/root/RuntimeState", type: "Node", script: "res://runtime_fixture/runtime_state.gd", file: "res://runtime_fixture/runtime_state.gd", singleton: true },
      { name: "GodotMcpMaxBridge", path: "/root/GodotMcpMaxBridge", type: "Node", script: "res://addons/godot_mcp_max/runtime/game_bridge.gd", file: "res://addons/godot_mcp_max/runtime/game_bridge.gd", singleton: true },
      { name: "Game", path: "/root/Game", type: "Node", script: "res://game.gd", file: "res://game.gd", singleton: true },
      { name: "Settings", path: "/root/Settings", type: "Node", script: "res://settings.gd", file: "res://settings.gd", singleton: false },
    ]);
  });

  it("reads one autoload's properties like get_game_node_properties", async () => {
    const state = await session.ok<Props & { name: string }>("get_autoload", { name: "RuntimeState", names: ["score", "level_name"] });
    expect(state).toEqual({
      name: "RuntimeState",
      path: "/root/RuntimeState",
      type: "Node",
      script: "res://runtime_fixture/runtime_state.gd",
      properties: { score: { value: 42, type: "int" }, level_name: { value: "intro", type: "String" } },
      total: 2,
      truncated: false,
    });
    // The game knows the defaults of exported script variables only; the
    // others (score, level_name) always count as changed.
    const changed = await session.ok<Props>("get_autoload", { name: "RuntimeState", changed_only: true });
    expect(Object.keys(changed.properties)).toEqual(["script", "score", "level_name"]);
  });

  it("refuses an unknown name with suggestions", async () => {
    const error = await session.fail("get_autoload", { name: "RuntimeStat" });
    expect(error.code).toBe("not_found");
    expect(error.data?.suggestions).toContain("RuntimeState");
    expect((await session.fail("get_autoload", { name: "RuntimeState", names: ["nope"] })).code).toBe("not_found");
  });
});

describe("wait_for_node", () => {
  it("returns at once for a node that exists, by path, group or type", async () => {
    expect(await session.ok("wait_for_node", { path: "Enemies/Boss" })).toMatchObject({ found: true, path: "/root/Main/Enemies/Boss" });
    expect(await session.ok("wait_for_node", { group: "bosses" })).toMatchObject({ found: true, path: "/root/Main/Enemies/Boss" });
    expect(await session.ok("wait_for_node", { type: "MeshInstance3D" })).toMatchObject({ found: true, path: "/root/Main/World/Mesh" });
    expect(await session.ok("wait_for_node", { type: "FixtureRuntimeEnemy" })).toMatchObject({ found: true, path: "/root/Main/Enemies/Enemy1" });
  });

  it("a condition not met in time is a normal result with found false", async () => {
    const result = await session.ok<{ found: boolean; waited_ms: number }>("wait_for_node", { path: "Ghost", timeout_ms: 300 });
    expect(result.found).toBe(false);
    expect(result.waited_ms).toBeGreaterThanOrEqual(300);
    expect(result.waited_ms).toBeLessThan(300 + slowLimit(1_700));
    expect(await session.ok("wait_for_node", { path: "Ghost", timeout_ms: 0 })).toMatchObject({ found: false });
  });

  it("waits for a node to appear, to disappear, and for a property value", async () => {
    await session.ok("execute_game_script", {
      code: 'var n := Node2D.new()\nn.name = "Spawned"\nscene.add_child.call_deferred(n)\nscene.get_tree().create_timer(0.3).timeout.connect(func() -> void: n.queue_free())',
    });
    const appeared = await session.ok<{ found: boolean; path: string }>("wait_for_node", { path: "Spawned", timeout_ms: 2000 });
    expect(appeared).toMatchObject({ found: true, path: "/root/Main/Spawned" });
    const gone = await session.ok<{ found: boolean; path?: string; waited_ms: number }>("wait_for_node", { path: "Spawned", gone: true, timeout_ms: 3000 });
    expect(gone.found).toBe(true);
    expect(gone.path).toBeUndefined();
    const stillThere = await session.ok("wait_for_node", { path: "Mover", gone: true, timeout_ms: 100 });
    expect(stillThere).toMatchObject({ found: false, path: "/root/Main/Mover" });
    await session.ok("execute_game_script", { code: 'scene.get_tree().create_timer(0.2).timeout.connect(func() -> void: scene.get_node("Data").count = 99)' });
    const value = await session.ok("wait_for_node", { path: "Data", property: "count", equals: 99, timeout_ms: 3000 });
    expect(value).toMatchObject({ found: true, path: "/root/Main/Data", value: 99 });
    const vector = await session.ok("wait_for_node", { path: "Data", property: "offset", equals: [1, 2], timeout_ms: 100 });
    expect(vector).toMatchObject({ found: true, value: "Vector2(1, 2)" });
    const notYet = await session.ok("wait_for_node", { path: "Data", property: "count", equals: 5, timeout_ms: 100 });
    expect(notYet).toMatchObject({ found: false, value: 99 });
  });

  it("refuses bad combinations", async () => {
    expect((await session.fail("wait_for_node", {})).message).toMatch(/exactly one of path, group or type/);
    expect((await session.fail("wait_for_node", { path: "A", group: "b" })).code).toBe("invalid_params");
    expect((await session.fail("wait_for_node", { path: "Data", property: "count" })).message).toMatch(/equals/);
    expect((await session.fail("wait_for_node", { path: "Data", equals: 1 })).message).toMatch(/property/);
    expect((await session.fail("wait_for_node", { path: "Data", gone: true, property: "count", equals: 1 })).code).toBe("invalid_params");
    expect((await session.fail("wait_for_node", { type: "NoSuchClass" })).code).toBe("invalid_params");
    expect((await session.fail("wait_for_node", { path: "Data", timeout_ms: 60_001 })).code).toBe("invalid_params");
    expect((await session.fail("wait_for_node", { path: "Data", property: "count", equals: "many" })).code).toBe("invalid_params");
    expect((await session.fail("wait_for_node", { path: "Data", property: "cuont", equals: 1 })).code).toBe("not_found");
  });
});

interface Perf {
  monitors: Record<string, number | null | { min: number; max: number; mean: number }>;
  frames: number;
  headless: boolean;
  custom_monitors: string[];
  open_scenes?: string[];
  godot_version?: string;
}

describe("get_performance_monitors", () => {
  it("returns the default set plus the game's custom monitors, with sensible headless values", async () => {
    const perf = await session.ok<Perf>("get_performance_monitors");
    expect(perf.frames).toBe(1);
    expect(perf.headless).toBe(true);
    expect(perf.custom_monitors).toEqual(["fixture/spawned"]);
    expect(Object.keys(perf.monitors)).toEqual([
      "fps", "process_time", "physics_process_time", "memory_static", "object_count", "node_count",
      "orphan_node_count", "render_draw_calls", "physics_active_objects", "fixture/spawned",
    ]);
    const m = perf.monitors as Record<string, number>;
    expect(m.fps).toBeGreaterThan(0);
    expect(m.memory_static).toBeGreaterThan(1_000_000);
    expect(m.object_count).toBeGreaterThan(m.node_count as number);
    expect(m.node_count).toBeGreaterThanOrEqual(17);
    expect(m.render_draw_calls).toBe(0);
    expect(m["fixture/spawned"]).toBe(1);
  });

  it("samples several frames into min, max and mean; names, aliases and constants", async () => {
    const perf = await session.ok<Perf>("get_performance_monitors", { monitors: ["fps", "time_process", "object_node_count", "fixture/spawned"], samples: 10 });
    expect(perf.frames).toBe(10);
    for (const value of Object.values(perf.monitors)) {
      const summary = value as { min: number; max: number; mean: number };
      expect(summary.min).toBeLessThanOrEqual(summary.mean);
      expect(summary.mean).toBeLessThanOrEqual(summary.max);
    }
    expect(perf.monitors["fixture/spawned"]).toEqual({ min: 1, max: 1, mean: 1 });
  });

  it("refuses unknown names with suggestions, and samples out of range", async () => {
    const error = await session.fail("get_performance_monitors", { monitors: ["fsp"] });
    expect(error.code).toBe("invalid_params");
    expect(error.data?.suggestions).toContain("fps");
    expect(error.data?.known).toEqual(expect.arrayContaining(["fps", "time_fps", "fixture/spawned"]));
    expect((await session.fail("get_performance_monitors", { samples: 121 })).code).toBe("invalid_params");
    expect((await session.fail("get_performance_monitors", { samples: 0 })).code).toBe("invalid_params");
  });
});

describe("get_editor_performance", () => {
  it("samples the editor itself with open scenes and the version", async () => {
    const perf = await session.ok<Perf>("get_editor_performance", { samples: 3, monitors: ["fps", "node_count", "memory_static"] });
    expect(perf.frames).toBe(3);
    expect(perf.headless).toBe(true);
    expect(perf.godot_version).toMatch(/^4\.\d+/);
    expect(perf.open_scenes).toEqual(expect.any(Array));
    const nodes = perf.monitors.node_count as { min: number };
    // The editor has far more nodes than the fixture game.
    expect(nodes.min).toBeGreaterThan(1000);
    const single = await session.ok<Perf>("get_editor_performance");
    expect((single.monitors as Record<string, number>).render_draw_calls).toBe(0);
    expect((await session.fail("get_editor_performance", { monitors: ["nope_monitor"] })).code).toBe("invalid_params");
  });
});

describe("pixels from a headless game", () => {
  it("get_game_screenshot, capture_frames and record_frames refuse with headless_game and touch no texture", async () => {
    for (const tool of ["get_game_screenshot", "capture_frames", "record_frames"]) {
      const error = await session.fail(tool);
      expect(error.code, tool).toBe("headless_game");
      expect(error.message).toMatch(/headless/);
      expect(error.hint).toMatch(/Main Run Args/);
      expect(error.data).toEqual({ display_server: "headless" });
    }
  });
});
