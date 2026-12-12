import fs from "node:fs";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { ToolSession } from "../helpers/project-tools.js";
import { dump } from "../helpers/node-tools.js";
import { changedFiles, snapshotFiles, UNUSED_FILES, writeBatchProject } from "../helpers/batch-project.js";

/**
 * The analysis toolset on the generated batch project: exact known answers
 * for every tool, its refusals and limits, and one test that every read-only
 * tool leaves the editor and the files as they were.
 */

const MAIN = "res://main.tscn";

interface Unused {
  unused: Array<{ path: string; type: string; size_bytes: number }>;
  total: number;
  total_bytes: number;
  truncated: boolean;
  roots: Array<{ path: string; from: string }>;
  referenced_only_by_text: Array<{ path: string; file: string; line: number; text: string }>;
  note: string;
}

interface Flow {
  signals: Array<{ signal: string; declared_in: unknown[]; emitted_in: Array<{ file: string; line: number }>; connections: Array<Record<string, unknown>> }>;
  total: number;
  problems: Array<Record<string, unknown> & { kind: string }>;
  graph: { nodes: Array<{ id: string; kind: string }>; edges: Array<{ from: string; to: string; kind: string }> };
  mermaid?: string;
}

interface Finding {
  severity: string;
  what: string;
  where: string;
  suggestion: string;
  threshold: { name: string; value: number };
}

interface Complexity {
  scene: string;
  nodes: number;
  max_depth: number;
  by_type: Record<string, number>;
  scripts: number;
  instances: number;
  resources: { built_in: number; external: number };
  file_size_bytes: number;
  heaviest: Array<{ path: string; nodes: number }>;
  findings: Finding[];
}

interface ScriptRefs {
  script: string;
  class_name?: string;
  references: Array<{ kind: string; file: string; line?: number; node?: string; text?: string }>;
  total: number;
  safe_to_delete: boolean;
}

interface Cycles {
  cycles: Array<{ kind: string; files: string[]; edges: Array<{ from: string; to: string; via: string }>; severity: string; why: string }>;
  total: number;
}

let session: ToolSession;

beforeAll(async () => {
  session = await ToolSession.start((dir) => writeBatchProject(dir));
  await session.ok("open_scene", { path: MAIN });
}, 300_000);

afterAll(async () => {
  await session?.stop();
});

const size = (res: string): number => fs.statSync(path.join(session.projectDir, res.replace("res://", ""))).size;

describe("find_unused_resources", () => {
  it("lists exactly the files nothing reaches, with the roots and the files only named in strings", async () => {
    const found = await session.ok<Unused>("find_unused_resources", {});
    expect(found.unused.map((u) => u.path)).toEqual(UNUSED_FILES);
    expect(found.total).toBe(UNUSED_FILES.length);
    expect(found.total_bytes).toBe(UNUSED_FILES.reduce((sum, f) => sum + size(f), 0));
    expect(found.unused.find((u) => u.path === "res://sound/unused.wav")).toEqual({ path: "res://sound/unused.wav", type: "AudioStreamWAV", size_bytes: size("res://sound/unused.wav") });
    expect(found.roots).toEqual([
      { path: MAIN, from: "application/run/main_scene" },
      { path: "res://icon.svg", from: "application/config/icon" },
      { path: "res://autoload/events.gd", from: "autoload Events" },
      { path: "res://autoload/config.gd", from: "autoload Config" },
    ]);
    expect(found.referenced_only_by_text).toEqual([
      {
        path: "res://levels/level_2.tscn", file: "res://autoload/config.gd", line: 3,
        text: 'const LEVELS: Array[String] = ["res://levels/level_1.tscn", "res://levels/level_2.tscn"]',
      },
    ]);
    expect(found.note).toContain("built at run time");
  });

  it("filters by extension, class and globs, and truncates at limit", async () => {
    const png = await session.ok<Unused>("find_unused_resources", { types: ["png"] });
    expect(png.unused.map((u) => u.path)).toEqual(["res://art/unused.png"]);
    const scenes = await session.ok<Unused>("find_unused_resources", { types: ["PackedScene"] });
    expect(scenes.unused.map((u) => u.path)).toEqual(UNUSED_FILES.filter((f) => f.endsWith(".tscn")));
    const props = await session.ok<Unused>("find_unused_resources", { include: "props/**" });
    expect(props.total).toBe(12);
    const others = await session.ok<Unused>("find_unused_resources", { exclude: ["props/**", "cycle/*"] });
    expect(others.total).toBe(UNUSED_FILES.length - 14);
    const few = await session.ok<Unused>("find_unused_resources", { limit: 5 });
    expect(few).toMatchObject({ total: UNUSED_FILES.length, truncated: true });
    expect(few.unused.map((u) => u.path)).toEqual(UNUSED_FILES.slice(0, 5));
    expect((await session.fail("find_unused_resources", { include: 3 })).code).toBe("invalid_params");
  });
});

describe("analyze_signal_flow", () => {
  it("follows every signal of the project from emitters to handlers and lists the problems", async () => {
    const flow = await session.ok<Flow>("analyze_signal_flow", { project: true });
    expect(flow.signals.map((s) => s.signal)).toEqual(["body_entered", "died", "game_over", "pressed", "score_changed", "unused_signal"]);
    const died = flow.signals.find((s) => s.signal === "died");
    expect(died?.declared_in).toEqual([{ file: "res://actors/actor.gd", line: 4 }]);
    expect(died?.emitted_in).toEqual([{ file: "res://actors/actor.gd", line: 13, text: "died.emit()" }]);
    expect(died?.connections.map((c) => `${c.scene} ${c.source}->${c.target}.${c.method}${c.in_code === true ? " code" : ""}`)).toEqual([
      "res://actors/enemy.tscn .->.._on_died code",
      "res://main.tscn Player->.._on_player_died",
      "res://main.tscn $Player (.)->.._on_player_died code",
    ]);
    expect(flow.signals.find((s) => s.signal === "pressed")?.declared_in).toEqual([{ class: "Button" }]);
    expect(flow.problems.map((p) => `${p.kind} ${String(p.signal)}`).sort()).toEqual([
      "connected_twice died", "missing_method body_entered", "never_connected game_over", "never_emitted unused_signal",
    ]);
    expect(flow.problems.find((p) => p.kind === "connected_twice")).toMatchObject({ scene: MAIN, source: "Player", target: ".", method: "_on_player_died" });
    expect(flow.problems.find((p) => p.kind === "never_emitted")).toMatchObject({ file: "res://autoload/events.gd", line: 6 });
    const emits = flow.graph.edges.filter((e) => e.kind === "emits").map((e) => `${e.from}>${e.to}`).sort();
    expect(emits).toEqual([
      "script:res://actors/actor.gd>signal:died", "script:res://items/coin.gd>signal:score_changed", "script:res://main.gd>signal:game_over",
    ]);
  });

  it("narrows to one signal or node, reads the open scene by default and draws a Mermaid chart", async () => {
    const score = await session.ok<Flow>("analyze_signal_flow", { project: true, signal: "score_changed", format: "mermaid" });
    expect(score.signals).toHaveLength(1);
    expect(score.signals[0]).toMatchObject({
      declared_in: [{ file: "res://autoload/events.gd", line: 5 }],
      emitted_in: [{ file: "res://items/coin.gd", line: 5 }],
    });
    expect(score.signals[0]?.connections.map((c) => [c.scene, c.target, c.method])).toEqual([["res://ui/hud.tscn", ".", "_on_score_changed"]]);
    expect(score.problems).toEqual([]);
    expect(score.mermaid?.split("\n")[0]).toBe("flowchart LR");
    expect(score.mermaid).toContain("-. emits .->");
    expect(score.mermaid).toContain('"hud.tscn (root)._on_score_changed"');
    const open = await session.ok<Flow>("analyze_signal_flow", {});
    expect(open.signals.map((s) => s.signal)).toEqual(["died", "score_changed"]);
    expect(open.problems.map((p) => p.kind)).toEqual(["connected_twice"]);
    const pause = await session.ok<Flow>("analyze_signal_flow", { scene: "res://ui/hud.tscn", node: "Panel/Pause" });
    expect(pause.signals.map((s) => s.signal)).toEqual(["pressed"]);
    expect((await session.fail("analyze_signal_flow", { format: "svg" })).code).toBe("invalid_params");
  });
});

describe("analyze_scene_complexity", () => {
  it("measures a scene and names each finding with its threshold", async () => {
    const heavy = await session.ok<Complexity>("analyze_scene_complexity", { scene: "res://stress/heavy.tscn" });
    expect(heavy).toMatchObject({
      scene: "res://stress/heavy.tscn", nodes: 34, max_depth: 13, scripts: 0, instances: 0,
      resources: { built_in: 4, external: 0 }, file_size_bytes: size("res://stress/heavy.tscn"),
    });
    expect(heavy.by_type).toEqual({ Node3D: 17, OmniLight3D: 6, StaticBody3D: 4, CollisionShape3D: 3, MeshInstance3D: 3, GPUParticles3D: 1 });
    expect(heavy.heaviest[0]).toEqual({ path: "Deep1", nodes: 13 });
    expect(heavy.findings.map((f) => `${f.severity} ${f.threshold.name}=${f.threshold.value} @ ${f.where}`)).toEqual([
      `warning max_depth=12 @ ${Array.from({ length: 13 }, (_, i) => `Deep${i + 1}`).join("/")}`,
      "info identical materials=2 @ res://stress/heavy.tscn",
      "warning particles_amount=5000 @ Sparks",
      "warning shadow_lights=4 @ Light1, Light2, Light3, Light4, Light5, Light6",
      "warning a shape child=1 @ Floor",
      "info repeated_subtree_count=3 @ Crate1, Crate2, Crate3",
    ]);
    const strict = await session.ok<Complexity>("analyze_scene_complexity", { scene: "res://stress/heavy.tscn", thresholds: { max_depth: 20, shadow_lights: 6, built_in_bytes: 70 } });
    const names = strict.findings.map((f) => f.threshold.name);
    expect(names).not.toContain("max_depth");
    expect(names).not.toContain("shadow_lights");
    expect(strict.findings.filter((f) => f.threshold.name === "built_in_bytes").map((f) => f.where)).toEqual(["res://stress/heavy.tscn::Mat_a", "res://stress/heavy.tscn::Mat_b"]);
    const bullet = await session.ok<Complexity>("analyze_scene_complexity", { scene: "res://actors/bullet.tscn" });
    expect(bullet.findings.map((f) => f.what)).toEqual([". (Area2D) has no collision shape child."]);
    const open = await session.ok<Complexity>("analyze_scene_complexity", {});
    expect(open).toMatchObject({ scene: MAIN, nodes: 7, instances: 3, findings: [] });
    const boss = await session.ok<Complexity>("analyze_scene_complexity", { scene: "res://actors/boss.tscn" });
    expect(boss).toMatchObject({ nodes: 5, scripts: 1 });
  });

  it("ranks every scene and refuses unknown thresholds", async () => {
    const ranking = await session.ok<{ scenes: Array<{ scene: string; nodes: number; findings: number }>; total: number; truncated: boolean }>("analyze_scene_complexity", { project: true, limit: 3 });
    expect(ranking.scenes.map((s) => [s.scene, s.nodes, s.findings])).toEqual([
      ["res://stress/heavy.tscn", 34, 6],
      ["res://levels/level_1.tscn", 21, 0],
      ["res://levels/level_2.tscn", 11, 0],
    ]);
    expect(ranking).toMatchObject({ total: 37, truncated: true });
    expect((await session.fail("analyze_scene_complexity", { thresholds: { depth: 3 } })).code).toBe("invalid_params");
    expect((await session.fail("analyze_scene_complexity", { thresholds: { max_depth: 0 } })).code).toBe("invalid_params");
    expect((await session.fail("analyze_scene_complexity", { scene: "res://nope.tscn" })).code).toBe("not_found");
  });
});

describe("find_script_references", () => {
  it("finds what extends, uses and attaches a script, by path or class_name", async () => {
    const actor = await session.ok<ScriptRefs>("find_script_references", { script: "Actor" });
    expect(actor.references).toEqual([
      { kind: "type_use", file: "res://actors/bullet.gd", line: 5, text: "if body is Actor:" },
      { kind: "type_use", file: "res://actors/bullet.gd", line: 6, text: "var actor: Actor = body" },
      { kind: "extends", file: "res://actors/enemy.gd", line: 1 },
      { kind: "extends", file: "res://actors/player.gd", line: 1 },
    ]);
    expect(actor).toMatchObject({ script: "res://actors/actor.gd", class_name: "Actor", total: 4, safe_to_delete: false });
    const byPath = await session.ok<ScriptRefs>("find_script_references", { script: "res://actors/actor.gd" });
    expect(byPath.references).toEqual(actor.references);
    const player = await session.ok<ScriptRefs>("find_script_references", { script: "res://actors/player.gd" });
    expect(player.references).toEqual([{ kind: "scene_node", file: "res://actors/player.tscn", node: ".", line: 10 }]);
    const util = await session.ok<ScriptRefs>("find_script_references", { script: "res://scripts/util_b.gd" });
    expect(util.references).toEqual([{ kind: "preload", file: "res://scripts/util_a.gd", line: 3, text: 'const OTHER := preload("res://scripts/util_b.gd")' }]);
    const events = await session.ok<ScriptRefs>("find_script_references", { script: "res://autoload/events.gd" });
    expect(events.references.map((r) => `${r.kind} ${r.file}${r.line === undefined ? "" : `:${r.line}`}`)).toEqual([
      "autoload res://project.godot",
      "autoload res://items/coin.gd:5",
      "autoload res://main.gd:15",
      "autoload res://ui/hud.gd:5",
    ]);
  });

  it("finds the uses of one member, and refuses unknown scripts and members", async () => {
    const damage = await session.ok<ScriptRefs>("find_script_references", { script: "Actor", symbol: "take_damage" });
    expect(damage.references).toEqual([{ kind: "symbol_use", file: "res://actors/bullet.gd", line: 7, text: "actor.take_damage(1)" }]);
    const handler = await session.ok<ScriptRefs>("find_script_references", { script: "res://main.gd", symbol: "_on_player_died" });
    expect(handler.references.map((r) => `${r.file}:${r.line}`)).toEqual(["res://main.gd:9", "res://main.tscn:25"]);
    expect(handler.references[1]?.text).toBe('[connection signal="died" from="Player" method="_on_player_died"]');
    expect((await session.fail("find_script_references", { script: "Actor", symbol: "fly" })).code).toBe("not_found");
    expect((await session.fail("find_script_references", { script: "Nobody" })).code).toBe("not_found");
    expect((await session.fail("find_script_references", { script: "res://ui/theme.tres" })).code).toBe("invalid_params");
  });
});

describe("detect_circular_dependencies", () => {
  it("finds the scene cycle as an error and the preload cycle as a warning, by scope", async () => {
    const all = await session.ok<Cycles>("detect_circular_dependencies", {});
    expect(all.cycles.map((c) => [c.kind, c.severity, c.files])).toEqual([
      ["scene", "error", ["res://cycle/a.tscn", "res://cycle/b.tscn"]],
      ["script", "warning", ["res://scripts/util_a.gd", "res://scripts/util_b.gd"]],
    ]);
    expect(all.cycles[0]?.edges).toEqual([
      { from: "res://cycle/a.tscn", to: "res://cycle/b.tscn", via: "instance", line: 3 },
      { from: "res://cycle/b.tscn", to: "res://cycle/a.tscn", via: "instance", line: 3 },
    ]);
    expect(all.cycles[1]?.why).toContain("allows most such cycles");
    expect((await session.ok<Cycles>("detect_circular_dependencies", { scope: "scenes" })).total).toBe(1);
    expect((await session.ok<Cycles>("detect_circular_dependencies", { scope: "scripts" })).cycles[0]?.kind).toBe("script");
    expect((await session.ok<Cycles>("detect_circular_dependencies", { scope: "resources" })).total).toBe(0);
    expect((await session.ok<Cycles>("detect_circular_dependencies", { exclude: "cycle/**" })).total).toBe(1);
    expect((await session.fail("detect_circular_dependencies", { scope: "files" })).code).toBe("invalid_params");
  });
});

describe("get_project_statistics", () => {
  it("summarises files, scenes, scripts, assets, settings and addons", async () => {
    const stats = await session.ok<Record<string, any>>("get_project_statistics", {});
    const expected: Record<string, { count: number; bytes: number }> = {};
    const walk = (folder: string): void => {
      for (const entry of fs.readdirSync(folder, { withFileTypes: true })) {
        const full = path.join(folder, entry.name);
        const rel = path.relative(session.projectDir, full);
        if (rel === ".godot" || rel === "addons") continue;
        if (entry.isDirectory()) walk(full);
        else if (!/\.(import|uid)$/.test(entry.name)) {
          const ext = path.extname(entry.name).slice(1);
          const bucket = (expected[ext] ??= { count: 0, bytes: 0 });
          bucket.count += 1;
          bucket.bytes += fs.statSync(full).size;
        }
      }
    };
    walk(session.projectDir);
    expect(stats.files.by_type).toEqual(expected);
    expect(stats.files.total).toBe(Object.values(expected).reduce((sum, b) => sum + b.count, 0));
    expect(stats.scenes).toMatchObject({ count: 37, nodes_total: 169 });
    expect(stats.scenes.largest.slice(0, 2)).toEqual([
      { path: "res://stress/heavy.tscn", nodes: 34, bytes: size("res://stress/heavy.tscn") },
      { path: "res://levels/level_1.tscn", nodes: 21, bytes: size("res://levels/level_1.tscn") },
    ]);
    expect(stats.scripts).toMatchObject({ count: 35, functions: 18, classes: 2, inner_classes: 0, typed_ratio: 1 });
    expect(stats.resources).toEqual({ count: 1, by_type: { Theme: 1 } });
    expect(stats.assets).toEqual({ textures: 5, audio: 1, models: 0, bytes: expected.png!.bytes + expected.svg!.bytes + expected.wav!.bytes });
    expect(Object.entries(stats.node_types).slice(0, 3)).toEqual([["Node2D", 52], ["Label", 30], ["Sprite2D", 25]]);
    expect(stats.autoloads).toEqual([
      { name: "Events", path: "res://autoload/events.gd", singleton: true },
      { name: "Config", path: "res://autoload/config.gd", singleton: true },
    ]);
    expect(stats.input_actions).toEqual({ count: 2, custom: ["jump", "shoot"] });
    expect(stats.addons).toEqual([expect.objectContaining({ path: "res://addons/godot_mcp_max", name: "Godot MCP Max", enabled: true })]);
    expect(stats.settings).toMatchObject({ name: "MCP Max Batch Fixture", renderer: "forward_plus", main_scene: MAIN, viewport: { width: 640, height: 360 } });
    expect(typeof stats.time_ms).toBe("number");
    // node_types lists the top classes; node_types_total counts them all.
    const all = await session.ok<Record<string, any>>("get_project_statistics", { top: 1000 });
    expect(stats.node_types_total).toBe(Object.keys(all.node_types).length);
    expect(Object.keys(stats.node_types).length).toBeLessThan(stats.node_types_total);
    expect(all.node_types_total).toBe(stats.node_types_total);
    const props = await session.ok<Record<string, any>>("get_project_statistics", { include: "props/**", top: 2 });
    expect(props.files.total).toBe(40);
    expect(props.scenes.count).toBe(20);
    expect(props.scenes.largest).toHaveLength(2);
    expect(props.excluded).toBeUndefined();
  });
});

describe("export presets as roots", () => {
  // The server reads export_presets.cfg and sends what it read as the
  // internal input export_presets; the plugin itself never opens the file.
  const presets = [{ name: "Web", export_files: ["res://art/unused.png", "res://scripts/orphan.gd"], include_filter: "*.wav" }];

  it("find_unused_resources counts listed files and include-filter matches as used", async () => {
    const result = await session.ok<Unused>("find_unused_resources", { export_presets: presets });
    expect(result.unused.map((u) => u.path)).toEqual(UNUSED_FILES.filter((f) => !["res://art/unused.png", "res://scripts/orphan.gd", "res://sound/unused.wav"].includes(f)));
    expect(result.roots).toEqual(expect.arrayContaining([
      { path: "res://art/unused.png", from: "export preset Web" },
      { path: "res://scripts/orphan.gd", from: "export preset Web" },
      { path: "res://sound/unused.wav", from: "export include filter" },
    ]));
    // Without the input there are no preset roots, even with a preset file on disk.
    fs.writeFileSync(path.join(session.projectDir, "export_presets.cfg"), '[preset.0]\n\nname="Disk"\nplatform="Web"\nexport_files=PackedStringArray("res://art/unused.png")\n');
    try {
      expect((await session.ok<Unused>("find_unused_resources", {})).unused.map((u) => u.path)).toEqual(UNUSED_FILES);
    } finally {
      fs.rmSync(path.join(session.projectDir, "export_presets.cfg"));
    }
  });

  it("find_script_references names the preset that lists the script, in export_presets.cfg", async () => {
    const result = await session.ok<ScriptRefs>("find_script_references", { script: "res://scripts/orphan.gd", export_presets: presets });
    expect(result.references).toEqual([{ kind: "project_setting", file: "res://export_presets.cfg", text: "export preset Web" }]);
    expect((await session.fail("find_unused_resources", { export_presets: "nope" })).code).toBe("invalid_params");
  });
});

describe("reading changes nothing", () => {
  it("every read-only tool leaves open scenes, unsaved state, history and every file as they were", async () => {
    await session.ok("open_scene", { path: "res://ui/hud.tscn" });
    await session.ok("open_scene", { path: MAIN });
    await session.ok("update_property", { path: "Coins", property: "visible", value: false });
    const before = snapshotFiles(session.projectDir);
    const state = await session.ok("internal.scene_state");
    const scene = await dump(session);
    expect(scene.unsaved).toBe(true);
    const calls: Array<[string, Record<string, unknown>]> = [
      ["find_unused_resources", {}],
      ["analyze_signal_flow", { project: true, format: "mermaid" }],
      ["analyze_signal_flow", {}],
      ["analyze_scene_complexity", { project: true }],
      ["analyze_scene_complexity", {}],
      ["find_script_references", { script: "Actor" }],
      ["find_script_references", { script: "Actor", symbol: "died" }],
      ["detect_circular_dependencies", {}],
      ["get_project_statistics", {}],
      ["find_nodes_by_type", { type: "Label", project: true }],
      ["find_nodes_by_type", { type: "Node", scene: "res://ui/hud.tscn" }],
      ["find_signal_connections", { project: true }],
      ["find_node_references", { path: "Player", project: true }],
      ["get_scene_dependencies", { reverse: true, include_builtin: true }],
      ["cross_scene_set_property", { type: "Label", property: "visible", value: false }],
    ];
    for (const [method, params] of calls) await session.ok(method, params);
    await new Promise((resolve) => setTimeout(resolve, 1100));
    expect(changedFiles(before, snapshotFiles(session.projectDir))).toEqual([]);
    expect(await session.ok("internal.scene_state")).toEqual(state);
    const after = await dump(session);
    expect(after.nodes).toEqual(scene.nodes);
    expect(after.history).toEqual(scene.history);
    expect(after.unsaved).toBe(true);
  });
});
