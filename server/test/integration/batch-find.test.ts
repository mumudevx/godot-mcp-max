import fs from "node:fs";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { ToolSession } from "../helpers/project-tools.js";
import { LABEL_FONT_SIZES, writeBatchProject } from "../helpers/batch-project.js";

/**
 * The reading tools of the batch toolset (find_nodes_by_type,
 * find_signal_connections, find_node_references, get_scene_dependencies) on
 * the generated batch project, with exact answers.
 */

const MAIN = "res://main.tscn";

interface FoundNode {
  scene: string;
  path: string;
  type: string;
  script?: string;
  instance_of?: string;
  matched?: Record<string, unknown>;
}

interface Found {
  nodes: FoundNode[];
  total: number;
  truncated: boolean;
  scenes_searched: number;
  unknown_values?: number;
}

interface Connection {
  scene: string | null;
  source: string;
  signal: string;
  target: string;
  method: string;
  flags: number;
  in_code?: boolean;
  file?: string;
  line?: number;
  source_path?: string;
}

interface Connections {
  connections: Connection[];
  total: number;
  truncated: boolean;
  problems: Array<Record<string, unknown>>;
}

interface Reference {
  kind: string;
  scene: string | null;
  from?: string | null;
  property?: string;
  target: string;
  file?: string;
  line?: number;
  text?: string;
}

interface References {
  node: string;
  references: Reference[];
  total: number;
  safe_to_delete: boolean;
  note: string;
}

interface Dependency {
  path: string;
  type: string;
  exists: boolean;
  kind: string;
  via: string[];
  depth: number;
}

interface Dependencies {
  path: string;
  dependencies: Dependency[];
  total: number;
  truncated: boolean;
  missing: Array<{ path: string; from: string; line: number }>;
  by_type: Record<string, number>;
  dependents?: Array<{ path: string; kind: string }>;
}

const key = (n: FoundNode): string => `${n.scene}::${n.path}`;

let session: ToolSession;

beforeAll(async () => {
  session = await ToolSession.start((dir) => writeBatchProject(dir));
  await session.ok("open_scene", { path: MAIN });
}, 300_000);

afterAll(async () => {
  await session?.stop();
});

describe("find_nodes_by_type", () => {
  it("finds every Label with a small font size across the project, from the files", async () => {
    const found = await session.ok<Found>("find_nodes_by_type", {
      type: "Label",
      project: true,
      where: { "theme_override_font_sizes/font_size": { op: "lt", value: 12 } },
    });
    const expected = Object.entries(LABEL_FONT_SIZES).filter(([, size]) => size < 12);
    expect(found.nodes.map(key).sort()).toEqual(expected.map(([k]) => k).sort());
    for (const n of found.nodes) {
      expect(n.matched).toEqual({ "theme_override_font_sizes/font_size": LABEL_FONT_SIZES[key(n)] });
      expect(n.type).toBe("Label");
    }
    expect(found).toMatchObject({ total: 17, truncated: false, scenes_searched: 37 });
    expect(found.unknown_values).toBeUndefined();
  });

  it("lists every Label of every scene, inherited ones in the inheriting scene too, and truncates at limit", async () => {
    const all = await session.ok<Found>("find_nodes_by_type", { type: "Label", project: true, limit: 1000 });
    expect(all.total).toBe(30);
    expect(all.nodes.filter((n) => n.scene === "res://actors/boss.tscn").map((n) => n.path)).toEqual(["HP", "Title"]);
    const few = await session.ok<Found>("find_nodes_by_type", { type: "Label", project: true, limit: 5 });
    expect(few).toMatchObject({ total: 30, truncated: true });
    expect(few.nodes).toEqual(all.nodes.slice(0, 5));
  });

  it("reads the open scene live: subclasses unless exact, root, has_script", async () => {
    const node2d = await session.ok<Found>("find_nodes_by_type", { type: "Node2D" });
    expect(node2d.nodes.map((n) => n.path)).toEqual([".", "Level", "Player", "Player/Follow", "Camera2D", "Coins"]);
    expect(node2d.nodes.find((n) => n.path === "Player")).toEqual({
      scene: MAIN, path: "Player", type: "CharacterBody2D", script: "res://actors/player.gd", instance_of: "res://actors/player.tscn",
    });
    const exact = await session.ok<Found>("find_nodes_by_type", { type: "Node2D", exact: true });
    expect(exact.nodes.map((n) => n.path)).toEqual([".", "Level", "Coins"]);
    const underPlayer = await session.ok<Found>("find_nodes_by_type", { type: "Node", root: "Player" });
    expect(underPlayer.nodes.map((n) => n.path)).toEqual(["Player", "Player/Follow"]);
    const scripted = await session.ok<Found>("find_nodes_by_type", { type: "Node", has_script: true });
    expect(scripted.nodes.map((n) => n.path)).toEqual([".", "HUD", "Player"]);
    const plain = await session.ok<Found>("find_nodes_by_type", { type: "Node", has_script: false });
    expect(plain.nodes.map((n) => n.path)).toEqual(["Level", "Player/Follow", "Camera2D", "Coins"]);
    expect(node2d.scenes_searched).toBe(1);
  });

  it("matches a script class_name through extends, and groups through instances and inheritance", async () => {
    const actors = await session.ok<Found>("find_nodes_by_type", { type: "Actor", project: true });
    expect(actors.nodes.map(key).sort()).toEqual(
      [
        "res://actors/boss.tscn::.", "res://actors/enemy.tscn::.", "res://actors/player.tscn::.", "res://main.tscn::Player",
        "res://levels/level_1.tscn::Enemies/Enemy", "res://levels/level_1.tscn::Enemies/Enemy2", "res://levels/level_1.tscn::Enemies/Enemy3",
        "res://levels/level_1.tscn::Enemies/Boss", "res://levels/level_2.tscn::Enemy",
      ].sort(),
    );
    const enemies = await session.ok<Found>("find_nodes_by_type", { type: "Node", project: true, in_group: "enemies" });
    expect(enemies.nodes.map(key).sort()).toEqual(
      [
        "res://actors/boss.tscn::.", "res://actors/enemy.tscn::.", "res://levels/level_1.tscn::Enemies/Enemy",
        "res://levels/level_1.tscn::Enemies/Enemy2", "res://levels/level_1.tscn::Enemies/Enemy3", "res://levels/level_1.tscn::Enemies/Boss",
        "res://levels/level_2.tscn::Enemy",
      ].sort(),
    );
  });

  it("counts nodes whose where property the file does not store instead of guessing their value", async () => {
    const fast = await session.ok<Found>("find_nodes_by_type", { type: "Actor", project: true, where: { speed: { op: "gt", value: 120 } } });
    expect(fast.nodes.map(key)).toEqual(["res://levels/level_1.tscn::Enemies/Enemy3"]);
    expect(fast.nodes[0]?.matched).toEqual({ speed: 150 });
    // Player, enemy and four instances keep the script default (not in the file).
    expect(fast.unknown_values).toBe(6);
    const slow = await session.ok<Found>("find_nodes_by_type", { type: "Actor", project: true, where: { speed: 50 } });
    expect(slow.nodes.map(key).sort()).toEqual(["res://actors/boss.tscn::.", "res://levels/level_1.tscn::Enemies/Boss"]);
  });

  it("reads a scene that is not open from its file without opening it", async () => {
    const found = await session.ok<Found>("find_nodes_by_type", { type: "Label", scene: "res://ui/hud.tscn" });
    expect(found.nodes.map((n) => n.path)).toEqual(["Panel/Score", "Panel/Lives"]);
    const state = await session.ok<{ tabs: Array<{ path: string }> }>("internal.scene_state");
    expect(state.tabs.map((t) => t.path)).toEqual([MAIN]);
  });

  it("refuses unknown types, bad conditions, conflicting scopes and missing nodes or scenes", async () => {
    const unknown = await session.fail("find_nodes_by_type", { type: "Lable" });
    expect(unknown.code).toBe("invalid_params");
    expect(JSON.stringify(unknown)).toContain("Label");
    expect((await session.fail("find_nodes_by_type", { type: "Label", where: { text: { op: "near", value: 1 } } })).code).toBe("invalid_params");
    expect((await session.fail("find_nodes_by_type", { type: "Label", project: true, scene: MAIN })).code).toBe("invalid_params");
    expect((await session.fail("find_nodes_by_type", { type: "Label", root: "Nope" })).code).toBe("not_found");
    expect((await session.fail("find_nodes_by_type", { type: "Label", scene: "res://nope.tscn" })).code).toBe("not_found");
    expect((await session.fail("find_nodes_by_type", { type: "Label", colour: 1 })).code).toBe("invalid_params");
  });
});

describe("find_signal_connections", () => {
  it("lists the open scene's saved connections and the connections its scripts make", async () => {
    const found = await session.ok<Connections>("find_signal_connections", {});
    expect(found.connections).toEqual([
      { scene: MAIN, source: "Player", signal: "died", target: ".", method: "_on_player_died", flags: 2, source_type: "CharacterBody2D" },
      {
        scene: MAIN, source: "$Player (.)", signal: "died", target: ".", method: "_on_player_died", flags: 0, in_code: true,
        file: "res://main.gd", line: 9, text: "$Player.died.connect(_on_player_died)", source_path: "Player",
      },
      {
        scene: MAIN, source: "Events (HUD)", signal: "score_changed", target: "HUD", method: "_on_score_changed", flags: 0, in_code: true,
        file: "res://ui/hud.gd", line: 5, text: "Events.score_changed.connect(_on_score_changed)",
      },
    ]);
    expect(found).toMatchObject({ total: 3, truncated: false, problems: [] });
    const died = await session.ok<Connections>("find_signal_connections", { signal: "died" });
    expect(died.total).toBe(2);
    const savedOnly = await session.ok<Connections>("find_signal_connections", { include_code: false });
    expect(savedOnly.total).toBe(1);
  });

  it("reads other scenes from their files and the whole project, and reports missing methods", async () => {
    const hud = await session.ok<Connections>("find_signal_connections", { scene: "res://ui/hud.tscn" });
    expect(hud.connections.map((c) => [c.source, c.signal, c.target, c.method, c.in_code === true])).toEqual([
      ["Panel/Pause", "pressed", ".", "_on_pause_pressed", false],
      ["Events (.)", "score_changed", ".", "_on_score_changed", true],
    ]);
    const all = await session.ok<Connections>("find_signal_connections", { project: true });
    expect(all.total).toBe(7);
    expect(all.connections.filter((c) => c.in_code !== true).map((c) => `${c.scene} ${c.source}.${c.signal}->${c.target}.${c.method}`)).toEqual([
      "res://items/coin.tscn ..body_entered->.._on_body_entered",
      "res://items/key.tscn ..body_entered->.._on_picked",
      "res://main.tscn Player.died->.._on_player_died",
      "res://ui/hud.tscn Panel/Pause.pressed->.._on_pause_pressed",
    ]);
    expect(all.connections.filter((c) => c.in_code === true).map((c) => `${c.scene} ${c.file}:${c.line}`).sort()).toEqual([
      "res://actors/enemy.tscn res://actors/enemy.gd:5",
      "res://main.tscn res://main.gd:9",
      "res://ui/hud.tscn res://ui/hud.gd:5",
    ]);
    expect(all.problems).toEqual([
      {
        scene: "res://items/key.tscn", source: ".", signal: "body_entered", target: ".", method: "_on_picked",
        problem: ". (res://items/key.gd) has no method _on_picked",
      },
    ]);
    const filtered = await session.ok<Connections>("find_signal_connections", { project: true, method: "_on_picked" });
    expect(filtered.total).toBe(1);
    const limited = await session.ok<Connections>("find_signal_connections", { project: true, limit: 2 });
    expect(limited).toMatchObject({ total: 7, truncated: true });
    expect(limited.connections).toHaveLength(2);
  });
});

describe("find_node_references", () => {
  it("finds a RemoteTransform2D path and a script line for the camera, and each reference is real", async () => {
    const refs = await session.ok<References>("find_node_references", { path: "Camera2D" });
    expect(refs.references).toEqual([
      { kind: "remote_transform", scene: MAIN, from: "Player/Follow", property: "remote_path", target: "Camera2D" },
      { kind: "script_get_node", scene: MAIN, from: ".", file: "res://main.gd", line: 5, text: "@onready var camera: Camera2D = $Camera2D", target: "Camera2D" },
    ]);
    expect(refs).toMatchObject({ node: "Camera2D", total: 2, safe_to_delete: false });
    expect(refs.note).toContain("built at run time");
    const tscn = fs.readFileSync(path.join(session.projectDir, "main.tscn"), "utf8");
    expect(tscn).toContain('[node name="Follow" type="RemoteTransform2D" parent="Player"]\nremote_path = NodePath("../../Camera2D")');
    const script = fs.readFileSync(path.join(session.projectDir, "main.gd"), "utf8").split("\n");
    expect(script[4]).toBe("@onready var camera: Camera2D = $Camera2D");
  });

  it("finds connections and script paths to an instance, leaving out references inside its own subtree", async () => {
    const refs = await session.ok<References>("find_node_references", { path: "Player" });
    expect(refs.references).toEqual([
      { kind: "signal_source", scene: MAIN, from: ".", property: "died -> _on_player_died", target: "Player" },
      { kind: "script_get_node", scene: MAIN, from: ".", file: "res://main.gd", line: 9, text: "$Player.died.connect(_on_player_died)", target: "Player" },
    ]);
    // Without its children, the camera reference held by Player/Follow is still inside and left out.
    const alone = await session.ok<References>("find_node_references", { path: "Player", include_children: false });
    expect(alone.total).toBe(2);
  });

  it("finds unique-name uses in scripts and, with project, overrides through editable children", async () => {
    await session.ok("open_scene", { path: "res://ui/hud.tscn" });
    const score = await session.ok<References>("find_node_references", { path: "Panel/Score" });
    expect(score.references).toEqual([
      { kind: "unique_name", scene: "res://ui/hud.tscn", from: ".", file: "res://ui/hud.gd", line: 9, text: "%Score.text = str(value)", target: "Panel/Score" },
    ]);
    await session.ok("open_scene", { path: "res://actors/enemy.tscn" });
    const local = await session.ok<References>("find_node_references", { path: "HP" });
    expect(local).toMatchObject({ total: 0, safe_to_delete: true });
    const wide = await session.ok<References>("find_node_references", { path: "HP", project: true });
    expect(wide.references).toEqual([
      { kind: "instance_override", scene: "res://levels/level_2.tscn", from: "Enemy", property: "editable children", target: "Enemy/HP" },
      {
        kind: "instance_override", scene: "res://levels/level_2.tscn", from: "Enemy/HP",
        property: "overridden properties: theme_override_font_sizes/font_size", target: "Enemy/HP",
      },
    ]);
    expect(wide.safe_to_delete).toBe(false);
    await session.ok("open_scene", { path: MAIN });
  });

  it("refuses a missing node and a scene that is not open", async () => {
    expect((await session.fail("find_node_references", { path: "Nope" })).code).toBe("not_found");
    expect((await session.fail("find_node_references", { path: ".", scene: "res://ui/menu.tscn" })).code).toBe("invalid_params");
  });
});

describe("get_scene_dependencies", () => {
  it("lists every level of the open scene's dependencies with the chain to each", async () => {
    const deps = await session.ok<Dependencies>("get_scene_dependencies", {});
    const props = Array.from({ length: 8 }, (_, i) => i);
    expect(deps.dependencies.map((d) => d.path).sort()).toEqual(
      [
        "res://main.gd", "res://levels/level_1.tscn", "res://ui/hud.tscn", "res://actors/player.tscn",
        "res://scripts/util_a.gd", "res://actors/enemy.tscn", "res://actors/boss.tscn", "res://items/coin.tscn", "res://items/key.tscn",
        ...props.map((i) => `res://props/prop_${i}.tscn`), "res://ui/hud.gd", "res://ui/theme.tres", "res://actors/player.gd", "res://art/player.png",
        "res://scripts/util_b.gd", "res://actors/enemy.gd", "res://art/enemy.png", "res://items/coin.gd", "res://art/coin.png", "res://items/key.gd",
        ...props.map((i) => `res://props/prop_${i}.gd`), "res://actors/actor.gd", "res://actors/bullet.tscn",
        "res://scripts/helpers.gd", "res://actors/bullet.gd",
      ].sort(),
    );
    expect(deps).toMatchObject({ path: MAIN, total: 39, truncated: false, missing: [] });
    const byPath = new Map(deps.dependencies.map((d) => [d.path, d]));
    expect(byPath.get("res://scripts/helpers.gd")).toMatchObject({ kind: "class", depth: 4, via: [MAIN, "res://levels/level_1.tscn", "res://items/coin.tscn", "res://items/coin.gd"] });
    expect(byPath.get("res://actors/bullet.tscn")).toMatchObject({ kind: "preload", type: "PackedScene" });
    expect(byPath.get("res://art/player.png")).toMatchObject({ kind: "texture", type: "CompressedTexture2D", exists: true });
    expect(deps.by_type).toEqual({ PackedScene: 16, GDScript: 19, CompressedTexture2D: 3, Theme: 1 });
    const direct = await session.ok<Dependencies>("get_scene_dependencies", { depth: 1 });
    expect(direct.dependencies.map((d) => d.path)).toEqual(["res://main.gd", "res://levels/level_1.tscn", "res://ui/hud.tscn", "res://actors/player.tscn"]);
  });

  it("lists what depends on a scene, missing files with their line, and built-in resources", async () => {
    const enemy = await session.ok<Dependencies>("get_scene_dependencies", { scene: "res://actors/enemy.tscn", reverse: true });
    expect(enemy.dependents?.map((d) => `${d.path} ${d.kind}`).sort()).toEqual([
      "res://actors/boss.tscn instance", "res://autoload/config.gd string", "res://levels/level_1.tscn instance",
      "res://levels/level_2.tscn instance", "res://main.tscn instance",
    ]);
    const broken = await session.ok<Dependencies>("get_scene_dependencies", { scene: "res://items/broken.tscn" });
    expect(broken.missing).toEqual([
      { path: "res://art/missing.png", from: "res://items/broken.tscn", line: 3 },
      { path: "res://scripts/gone.gd", from: "res://items/broken.tscn", line: 4 },
    ]);
    expect(broken.dependencies.every((d) => !d.exists)).toBe(true);
    const player = await session.ok<Dependencies>("get_scene_dependencies", { scene: "res://actors/player.tscn", include_builtin: true, depth: 1 });
    expect(player.dependencies.map((d) => `${d.path} ${d.kind}`)).toContain("res://actors/player.tscn::RectangleShape2D_p built_in");
    expect((await session.fail("get_scene_dependencies", { scene: "res://nope.tscn" })).code).toBe("not_found");
  });
});

describe("what the references say agrees with what breaks", () => {
  it("deleting a node and a script reported safe leaves a project that loads without errors", async () => {
    const coins = await session.ok<References>("find_node_references", { path: "Coins" });
    expect(coins).toMatchObject({ total: 0, safe_to_delete: true });
    const orphan = await session.ok<{ total: number; safe_to_delete: boolean }>("find_script_references", { script: "res://scripts/orphan.gd" });
    expect(orphan).toMatchObject({ total: 0, safe_to_delete: true });
    await session.ok("delete_node", { path: "Coins" });
    await session.ok("save_scene");
    fs.rmSync(path.join(session.projectDir, "scripts", "orphan.gd"));
    fs.rmSync(path.join(session.projectDir, "scripts", "orphan.gd.uid"), { force: true });
    await session.restart();
    for (const scene of [MAIN, "res://levels/level_1.tscn", "res://levels/level_2.tscn", "res://ui/hud.tscn"]) {
      await session.ok("open_scene", { path: scene });
    }
    const tree = await session.ok<{ root: { children?: Array<{ name: string }> } }>("get_scene_tree", { scene: MAIN });
    expect(JSON.stringify(tree)).not.toContain('"Coins"');
  });
});
