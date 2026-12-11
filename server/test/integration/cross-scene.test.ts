import fs from "node:fs";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { ToolSession } from "../helpers/project-tools.js";
import { changedFiles, LABEL_FONT_SIZES, snapshotFiles, writeBatchProject } from "../helpers/batch-project.js";

/**
 * cross_scene_set_property: dry runs write nothing; real runs write exactly
 * the reported files (only the property lines), skip open scenes with unsaved
 * changes, reload open scenes without them, and a fresh editor sees the new
 * values. Nodes are changed where they are defined; overrides elsewhere are
 * reported, not changed.
 */

const FONT = "theme_override_font_sizes/font_size";
const SMALL = { type: "Label", where: { [FONT]: { op: "lt", value: 12 } } };

interface Properties {
  properties: Record<string, { value: unknown }>;
}

interface NodeChanges {
  path: string;
  changes: Array<{ property: string; old_value: unknown; value: unknown; unchanged?: boolean }>;
}

interface CrossResult {
  dry_run: boolean;
  files: Array<{ scene: string; nodes: NodeChanges[]; saved?: boolean; skipped_reason?: string }>;
  files_changed: number;
  nodes_changed: number;
  matched: number;
  overrides_left: Array<{ scene: string; path: string; property: string; value: string; hides: string }>;
  reloaded_open_scenes?: string[];
  open_scenes_not_reloaded?: string[];
  undo: string;
}

const smallLabels = Object.entries(LABEL_FONT_SIZES).filter(([, size]) => size < 12);
const smallScenes = [...new Set(smallLabels.map(([key]) => key.split("::")[0] as string))].sort();

let session: ToolSession;

beforeAll(async () => {
  session = await ToolSession.start((dir) => writeBatchProject(dir));
}, 300_000);

afterAll(async () => {
  await session?.stop();
});

const fileText = (res: string): string => fs.readFileSync(path.join(session.projectDir, res.replace("res://", "")), "utf8");

describe("cross_scene_set_property", () => {
  it("plans by default (dry run) and writes nothing", async () => {
    const before = snapshotFiles(session.projectDir);
    const plan = await session.ok<CrossResult>("cross_scene_set_property", { ...SMALL, property: FONT, value: 12 });
    expect(plan).toMatchObject({ dry_run: true, files_changed: 17, nodes_changed: 17, matched: 17, overrides_left: [] });
    expect(plan.files.map((f) => f.scene).sort()).toEqual(smallScenes);
    for (const file of plan.files) {
      for (const n of file.nodes) {
        expect(n.changes).toEqual([{ property: FONT, old_value: LABEL_FONT_SIZES[`${file.scene}::${n.path}`], value: 12 }]);
      }
      expect(file.saved).toBeUndefined();
    }
    expect(plan.undo).toContain("not in the editor's undo history");
    await new Promise((resolve) => setTimeout(resolve, 1100));
    expect(changedFiles(before, snapshotFiles(session.projectDir))).toEqual([]);
  });

  it("needs confirm to write more than ten files, and refuses what it cannot write", async () => {
    const before = snapshotFiles(session.projectDir);
    const unconfirmed = await session.fail("cross_scene_set_property", { ...SMALL, property: FONT, value: 12, dry_run: false });
    expect(unconfirmed).toMatchObject({ code: "invalid_params", data: { files: 17 } });
    const texture = await session.fail("cross_scene_set_property", { type: "Sprite2D", property: "texture", value: "res://art/coin.png", dry_run: false });
    expect(texture.code).toBe("invalid_params");
    expect(texture.message).toContain("plain values");
    expect((await session.fail("cross_scene_set_property", { type: "Label", property: "nope", value: 1 })).code).toBe("invalid_params");
    expect((await session.fail("cross_scene_set_property", { property: "visible", value: false })).code).toBe("invalid_params");
    expect((await session.fail("cross_scene_set_property", { type: "Label", property: FONT, value: "big" })).code).toBe("invalid_params");
    expect((await session.fail("cross_scene_set_property", { scenes: "nowhere/**", type: "Label", property: FONT, value: 1 })).code).toBe("not_found");
    expect((await session.fail("cross_scene_set_property", { type: "Label", property: FONT, value: 1, limit: 3 })).code).toBe("invalid_params");
    expect(changedFiles(before, snapshotFiles(session.projectDir))).toEqual([]);
  });

  it("writes exactly the reported files, skips an open scene with unsaved changes and reloads a saved one", async () => {
    await session.ok("open_scene", { path: "res://actors/boss.tscn" });
    await session.ok("open_scene", { path: "res://actors/player.tscn" });
    await session.ok("update_property", { path: "Sprite2D", property: "visible", value: false });
    await session.ok("open_scene", { path: "res://main.tscn" });
    const before = snapshotFiles(session.projectDir);
    const playerBefore = fileText("res://actors/player.tscn");
    const level1Before = fileText("res://levels/level_1.tscn");
    const done = await session.ok<CrossResult>("cross_scene_set_property", { ...SMALL, property: FONT, value: 12, dry_run: false, confirm: true });
    expect(done).toMatchObject({ dry_run: false, files_changed: 16, nodes_changed: 16, matched: 17 });
    const skipped = done.files.filter((f) => f.skipped_reason !== undefined);
    expect(skipped.map((f) => f.scene)).toEqual(["res://actors/player.tscn"]);
    expect(skipped[0]?.skipped_reason).toContain("unsaved changes");
    const written = done.files.filter((f) => f.saved === true).map((f) => f.scene).sort();
    expect(written).toEqual(smallScenes.filter((s) => s !== "res://actors/player.tscn"));
    // boss.tscn was written; main.tscn instances written scenes. Both are saved, so both are reloaded.
    expect(done.reloaded_open_scenes?.sort()).toEqual(["res://actors/boss.tscn", "res://main.tscn"]);
    expect(done.open_scenes_not_reloaded).toEqual([]);
    const after = snapshotFiles(session.projectDir);
    expect(changedFiles(before, after)).toEqual(written.map((s) => s.replace("res://", "")).sort());
    // Only the property line changed.
    const level1After = fileText("res://levels/level_1.tscn");
    expect(level1After).toBe(level1Before.replace(`text = "Title"`, `text = "Title"`).replace(/(\[node name="Hint"[^\n]*\n(?:[^\n[]*\n)*?)theme_override_font_sizes\/font_size = 8/, "$1theme_override_font_sizes/font_size = 12"));
    expect(fileText("res://actors/player.tscn")).toBe(playerBefore);
    // The reloaded tab shows the new value; the unsaved one kept its edit.
    await session.ok("open_scene", { path: "res://actors/boss.tscn" });
    const boss = await session.ok<Properties>("get_node_properties", { path: "Title", properties: [FONT] });
    expect(boss.properties[FONT]?.value).toBe(12);
    const tabs = await session.ok<{ tabs: Array<{ path: string; unsaved: boolean }> }>("internal.scene_state");
    expect(tabs.tabs.find((t) => t.path === "res://actors/player.tscn")?.unsaved).toBe(true);
    await session.ok("internal.close_scene", { scene: "res://actors/player.tscn" });
  });

  it("a fresh editor sees the new values", async () => {
    await session.restart();
    const left = await session.ok<{ nodes: Array<{ scene: string; path: string }>; total: number }>("find_nodes_by_type", { ...SMALL, project: true });
    expect(left.nodes.map((n) => `${n.scene}::${n.path}`)).toEqual(["res://actors/player.tscn::Name"]);
    await session.ok("open_scene", { path: "res://levels/level_2.tscn" });
    const title = await session.ok<Properties>("get_node_properties", { path: "Title", properties: [FONT] });
    expect(title.properties[FONT]?.value).toBe(12);
  });

  it("changes nodes where they are defined and reports overrides in instancing and inheriting scenes", async () => {
    const speed = await session.ok<CrossResult>("cross_scene_set_property", { type: "Actor", property: "speed", value: 80 });
    expect(speed.files.map((f) => [f.scene, f.nodes.map((n) => n.path)])).toEqual([
      ["res://actors/enemy.tscn", ["."]],
      ["res://actors/player.tscn", ["."]],
    ]);
    // The script default is not in the file, so the old value is unknown.
    expect(speed.files[0]?.nodes[0]?.changes).toEqual([{ property: "speed", old_value: null, value: 80 }]);
    expect(speed.overrides_left).toEqual([
      { scene: "res://actors/boss.tscn", path: ".", property: "speed", value: "50.0", hides: "res://actors/enemy.tscn ." },
      { scene: "res://levels/level_1.tscn", path: "Enemies/Enemy3", property: "speed", value: "150.0", hides: "res://actors/enemy.tscn ." },
    ]);
    const hp = await session.ok<CrossResult>("cross_scene_set_property", { scenes: ["res://actors/enemy.tscn"], type: "Label", name_pattern: "HP", property: FONT, value: 13, dry_run: false });
    expect(hp).toMatchObject({ files_changed: 1, nodes_changed: 1 });
    expect(hp.overrides_left).toEqual([
      { scene: "res://levels/level_2.tscn", path: "Enemy/HP", property: FONT, value: "7", hides: "res://actors/enemy.tscn HP" },
    ]);
    expect(fileText("res://actors/enemy.tscn")).toContain(`text = "HP"`);
    expect(fileText("res://actors/enemy.tscn")).toMatch(/theme_override_font_sizes\/font_size = 13/);
    const values = await session.ok<CrossResult>("cross_scene_set_property", { scenes: "props/**", type: "Node2D", exact: true, name_pattern: "Prop1*", property: "value", value: 5, dry_run: false, confirm: true });
    expect(values.files.map((f) => f.scene)).toEqual([
      "res://props/prop_1.tscn", "res://props/prop_10.tscn", "res://props/prop_11.tscn", "res://props/prop_12.tscn", "res://props/prop_13.tscn",
      "res://props/prop_14.tscn", "res://props/prop_15.tscn", "res://props/prop_16.tscn", "res://props/prop_17.tscn", "res://props/prop_18.tscn",
      "res://props/prop_19.tscn",
    ]);
    expect(fileText("res://props/prop_1.tscn")).toContain('script = ExtResource("1_s")\nvalue = 5\n');
    await session.restart();
    await session.ok("open_scene", { path: "res://props/prop_12.tscn" });
    const prop = await session.ok<Properties>("get_node_properties", { path: ".", properties: ["value"] });
    expect(prop.properties.value?.value).toBe(5);
  });
});
