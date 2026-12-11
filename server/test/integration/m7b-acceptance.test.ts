import { afterAll, beforeAll, expect, it } from "vitest";
import { ToolSession } from "../helpers/project-tools.js";
import { dump, paths } from "../helpers/node-tools.js";
import { UNUSED_FILES, writeBatchProject } from "../helpers/batch-project.js";

/**
 * M7b acceptance, with tools only, on the generated batch project: find every
 * Label with a small font size across the project and raise it (dry run, then
 * for real), add 20 coins on a grid in one call, find what references a node
 * before deleting it, list unused resources, and show the flow of one signal
 * from emitter to handlers. A fresh editor then loads the result without
 * errors.
 */

const MAIN = "res://main.tscn";
const FONT = "theme_override_font_sizes/font_size";
const SMALL = { [FONT]: { op: "lt", value: 12 } };

let session: ToolSession;

beforeAll(async () => {
  session = await ToolSession.start((dir) => writeBatchProject(dir));
}, 300_000);

afterAll(async () => {
  await session?.stop();
});

it("M7b acceptance: small labels raised project-wide, 20 coins on a grid, references before a delete, unused files, one signal's flow", async () => {
  await session.ok("open_scene", { path: MAIN });

  // 1. Small labels across the project, raised: plan first, then write.
  const small = await session.ok<{ total: number; nodes: Array<{ scene: string; path: string }> }>("find_nodes_by_type", { type: "Label", project: true, where: SMALL });
  expect(small.total).toBe(17);
  const plan = await session.ok<{ dry_run: boolean; files_changed: number; nodes_changed: number }>("cross_scene_set_property", { type: "Label", where: SMALL, property: FONT, value: 12 });
  expect(plan).toMatchObject({ dry_run: true, files_changed: 17, nodes_changed: 17 });
  const written = await session.ok<{ files: Array<{ saved?: boolean }>; files_changed: number }>("cross_scene_set_property", { type: "Label", where: SMALL, property: FONT, value: 12, dry_run: false, confirm: true });
  expect(written.files.every((f) => f.saved === true)).toBe(true);
  expect((await session.ok<{ total: number }>("find_nodes_by_type", { type: "Label", project: true, where: SMALL })).total).toBe(0);
  // The 17 raised, plus enemy.tscn's HP (and its inherited copy in boss.tscn), prop_4 and prop_12, already 12.
  expect((await session.ok<{ total: number }>("find_nodes_by_type", { type: "Label", project: true, where: { [FONT]: 12 } })).total).toBe(21);

  // 2. Twenty coins on a grid, one call, one undo step.
  const before = await dump(session);
  const coins = await session.ok<{ count: number; undo_action: string }>("batch_add_nodes", {
    template: { scene: "res://items/coin.tscn" }, count: 20, name_format: "Coin{n}", parent: "Coins", grid: { columns: 5, spacing: 32 },
  });
  expect(coins).toMatchObject({ count: 20, undo_action: "Add 20 nodes" });
  const afterCoins = await dump(session);
  expect(afterCoins.history.history_count).toBe(before.history.history_count + 1);
  expect(paths(afterCoins).filter((p) => /^Coins\/Coin\d+$/.test(p))).toHaveLength(20);

  // 3. References before deleting: the camera is used, the last coin is not.
  const camera = await session.ok<{ safe_to_delete: boolean; references: Array<{ kind: string }> }>("find_node_references", { path: "Camera2D", project: true });
  expect(camera.safe_to_delete).toBe(false);
  expect(camera.references.map((r) => r.kind)).toEqual(["remote_transform", "script_get_node"]);
  const coin = await session.ok<{ safe_to_delete: boolean }>("find_node_references", { path: "Coins/Coin20", project: true });
  expect(coin.safe_to_delete).toBe(true);
  await session.ok("delete_node", { path: "Coins/Coin20" });
  await session.ok("save_scene");

  // 4. Unused resources.
  const unused = await session.ok<{ unused: Array<{ path: string }> }>("find_unused_resources", {});
  expect(unused.unused.map((u) => u.path)).toEqual(UNUSED_FILES);

  // 5. One signal from emitter to handlers.
  const flow = await session.ok<{ signals: Array<{ emitted_in: Array<{ file: string }>; connections: Array<{ target: string; method: string; scene: string }> }>; mermaid: string }>("analyze_signal_flow", { project: true, signal: "died", format: "mermaid" });
  expect(flow.signals[0]?.emitted_in.map((e) => e.file)).toEqual(["res://actors/actor.gd"]);
  expect(flow.signals[0]?.connections.map((c) => `${c.scene} ${c.method}`)).toEqual([
    "res://actors/enemy.tscn _on_died", "res://main.tscn _on_player_died", "res://main.tscn _on_player_died",
  ]);
  expect(flow.mermaid).toContain('"actor.gd"');

  // A fresh editor loads everything without errors.
  await session.restart();
  await session.ok("open_scene", { path: MAIN });
  const fresh = await dump(session);
  expect(paths(fresh).filter((p) => /^Coins\/Coin\d+$/.test(p))).toHaveLength(19);
  for (const scene of ["res://levels/level_1.tscn", "res://levels/level_2.tscn", "res://ui/hud.tscn", "res://actors/boss.tscn"]) {
    await session.ok("open_scene", { path: scene });
  }
}, 300_000);
