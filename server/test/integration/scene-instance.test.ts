import fs from "node:fs";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { TRAVERSAL_PATHS, type ToolSession } from "../helpers/project-tools.js";
import {
  expectNoDialogs,
  SCENE_FIXTURE_ERRORS,
  sceneState,
  startSceneSession,
  type SceneTree,
  type TreeNode,
} from "../helpers/scene-tools.js";

const LEVEL = "res://scene_fixture/level.tscn";
const ENEMY = "res://scene_fixture/enemy.tscn";
const BOSS = "res://scene_fixture/boss.tscn";

let session: ToolSession;

beforeAll(async () => {
  session = await startSceneSession();
  await session.ok("open_scene", { path: LEVEL });
});

afterAll(async () => {
  await session?.stop(SCENE_FIXTURE_ERRORS);
});

const disk = (res: string): string => fs.readFileSync(path.join(session.projectDir, res.replace("res://", "")), "utf8");
const tree = async (params: Record<string, unknown> = {}): Promise<SceneTree> => session.ok<SceneTree>("get_scene_tree", params);
const childNames = async (nodePath: string, scene = LEVEL): Promise<string[]> =>
  (await tree({ scene, root: nodePath, max_depth: 2 })).root.children.map((c) => c.name);
const historyCount = async (): Promise<number> => (await sceneState(session)).history?.history_count ?? -1;
const unsaved = async (scene: string): Promise<boolean | undefined> => (await sceneState(session)).tabs.find((t) => t.path === scene)?.unsaved;

function find(node: TreeNode, nodePath: string): TreeNode | undefined {
  if (node.path === nodePath) return node;
  for (const child of node.children) {
    const found = find(child, nodePath);
    if (found) return found;
  }
  return undefined;
}

interface Undone {
  done: boolean;
  action: string;
  unsaved: boolean;
  history: { history_count: number; current_index: number };
}

describe("add_scene_instance", () => {
  it("adds an instance in one undo step that undo, redo, save and a fresh editor all agree on", async () => {
    const before = await historyCount();
    expect(await unsaved(LEVEL)).toBe(false);
    const result = await session.ok("add_scene_instance", {
      instance: ENEMY,
      parent: "World",
      properties: { health: 33, position: [5, 6], kind: "brute", look_texture: "res://icon.svg" },
    });
    expect(result).toEqual({
      path: "World/Enemy2",
      name: "Enemy2",
      type: "Node2D",
      instance: ENEMY,
      parent: "World",
      index: 3,
      scene: LEVEL,
      unsaved: true,
      undo_action: "Add instance of enemy.tscn",
    });
    expect(await historyCount()).toBe(before + 1);
    expect(await unsaved(LEVEL)).toBe(true);
    const live = await tree({ include_properties: ["position", "health", "kind", "look_texture"] });
    expect(live.unsaved).toBe(true);
    expect(find(live.root, "World/Enemy2")).toEqual({
      name: "Enemy2",
      type: "Node2D",
      path: "World/Enemy2",
      script: "res://scene_fixture/enemy.gd",
      instance: ENEMY,
      instance_children: 2,
      children: [],
      properties: {
        position: "Vector2(5, 6)",
        health: 33,
        kind: 2,
        look_texture: { $resource: "res://icon.svg", class: "CompressedTexture2D" },
      },
    });
    expect(await childNames("World")).toEqual(["Player", "Enemy", "EditableEnemy", "Enemy2"]);

    const undone = await session.ok<Undone>("internal.undo");
    expect(undone).toMatchObject({ done: true, action: "Add instance of enemy.tscn", unsaved: false });
    expect(undone.history.history_count).toBe(before + 1);
    expect(await childNames("World")).toEqual(["Player", "Enemy", "EditableEnemy"]);
    expect((await tree()).total_nodes).toBe(12);

    const redone = await session.ok<Undone>("internal.redo");
    expect(redone).toMatchObject({ done: true, action: "Add instance of enemy.tscn", unsaved: true });
    expect(await childNames("World")).toEqual(["Player", "Enemy", "EditableEnemy", "Enemy2"]);
    expect(find((await tree({ include_properties: ["position"] })).root, "World/Enemy2")?.properties).toEqual({ position: "Vector2(5, 6)" });

    expect(await session.ok("save_scene")).toMatchObject({ path: LEVEL, was_unsaved: true });
    expect(await unsaved(LEVEL)).toBe(false);
    const text = disk(LEVEL);
    const block = /\[node name="Enemy2" parent="World"[^\]]*instance=ExtResource\("([^"]+)"\)\]\n((?:[^\n[]+\n)*)/.exec(text);
    expect(block, text).not.toBeNull();
    expect(text).toContain(`[ext_resource type="PackedScene" uid="uid://cmcpsfenemy01" path="${ENEMY}" id="${block?.[1]}"]`);
    const props = block?.[2] ?? "";
    expect(props).toContain("position = Vector2(5, 6)");
    expect(props).toContain("health = 33");
    expect(props).toContain("kind = 2");
    expect(props).toMatch(/look_texture = ExtResource\("[^"]+"\)/);

    await session.restart(SCENE_FIXTURE_ERRORS);
    const fresh = await tree({ scene: LEVEL, include_properties: ["position"] });
    expect(find(fresh.root, "World/Enemy2")).toMatchObject({ instance: ENEMY, properties: { position: "Vector2(5, 6)" } });
    expect(fresh.total_nodes).toBe(13);
    const exports = await session.ok<{ nodes: Array<{ path: string; exports: Array<{ name: string; value: unknown; overridden: boolean }> }> }>(
      "get_scene_exports",
      { path: LEVEL },
    );
    const enemy2 = exports.nodes.find((n) => n.path === "World/Enemy2");
    expect(enemy2?.exports.find((e) => e.name === "health")).toMatchObject({ value: 33, overridden: true });
    expect(enemy2?.exports.find((e) => e.name === "kind")).toMatchObject({ value: 2, overridden: true });
  });

  it("names the node after the instanced scene's root and keeps sibling names unique", async () => {
    await session.ok("open_scene", { path: LEVEL });
    expect(await session.ok("add_scene_instance", { instance: BOSS })).toMatchObject({ path: "Boss", name: "Boss", parent: ".", index: 2 });
    expect(await session.ok("add_scene_instance", { instance: BOSS })).toMatchObject({ path: "Boss2", name: "Boss2", index: 3 });
    expect(await session.ok("add_scene_instance", { instance: ENEMY, name: "Guard" })).toMatchObject({ name: "Guard" });
    expect(await session.ok("add_scene_instance", { instance: ENEMY, name: "Guard" })).toMatchObject({ name: "Guard2", path: "Guard2" });
    expect(await childNames(".")).toEqual(["World", "UI", "Boss", "Boss2", "Guard", "Guard2"]);
  });

  it("places the instance at index", async () => {
    expect(await session.ok("add_scene_instance", { instance: ENEMY, parent: "UI", name: "First", index: 0 })).toMatchObject({ index: 0 });
    expect(await childNames("UI")).toEqual(["First", "ScoreLabel"]);
    expect(await session.ok("add_scene_instance", { instance: ENEMY, parent: "UI", name: "Last", index: 2 })).toMatchObject({ index: 2 });
    expect(await childNames("UI")).toEqual(["First", "ScoreLabel", "Last"]);
    const err = await session.fail("add_scene_instance", { instance: ENEMY, parent: "UI", index: 4 });
    expect(err.code).toBe("invalid_params");
    expect(err.message).toContain("between 0 and 3");
  });

  it("can add under an instance root and under editable children, but not inside a closed instance", async () => {
    expect(await session.ok("add_scene_instance", { instance: ENEMY, parent: "World/Enemy", name: "Rider" })).toMatchObject({ path: "World/Enemy/Rider" });
    expect(await session.ok("add_scene_instance", { instance: ENEMY, parent: "World/EditableEnemy/Hitbox", name: "Inner" })).toMatchObject({
      path: "World/EditableEnemy/Hitbox/Inner",
    });
    const inside = await session.fail("add_scene_instance", { instance: ENEMY, parent: "World/Enemy/Body" });
    expect(inside.message).toContain("inside an instanced scene");
    const missing = await session.fail("add_scene_instance", { instance: ENEMY, parent: "World/Playr" });
    expect(missing.code).toBe("not_found");
    expect(missing.data?.suggestions as string[]).toContain("World/Player");
    expect((await session.fail("add_scene_instance", { instance: ENEMY, parent: "/root/Level" })).code).toBe("invalid_params");
    await session.ok("save_scene");
    expect(disk(LEVEL)).toMatch(/\[node name="Rider" parent="World\/Enemy"[^\]]*instance=/);
    expect(disk(LEVEL)).toMatch(/\[node name="Inner" parent="World\/EditableEnemy\/Hitbox"[^\]]*instance=/);
  });

  it("applies nothing when a property is unknown or does not parse", async () => {
    const count = await historyCount();
    const children = await childNames(".");
    const unknown = await session.fail("add_scene_instance", { instance: ENEMY, properties: { healht: 3 } });
    expect(unknown.code).toBe("invalid_params");
    expect(unknown.message).toBe("Node2D has no property healht.");
    expect(unknown.data?.suggestions as string[]).toContain("health");
    const bad = await session.fail("add_scene_instance", { instance: ENEMY, properties: { health: 4, position: "far away" } });
    expect(bad.code).toBe("invalid_params");
    expect(bad.data).toMatchObject({ path: "properties.position", expected: "Vector2" });
    const wrongResource = await session.fail("add_scene_instance", { instance: ENEMY, properties: { look_texture: "res://resources/materials/red.tres" } });
    expect(wrongResource.code).toBe("invalid_params");
    expect(await historyCount()).toBe(count);
    expect(await childNames(".")).toEqual(children);
  });

  it("refuses to make a scene contain itself", async () => {
    const self = await session.fail("add_scene_instance", { instance: LEVEL });
    expect(self.message).toContain("cannot be instanced into itself");
    await session.ok("open_scene", { path: ENEMY });
    const contains = await session.fail("add_scene_instance", { instance: LEVEL });
    expect(contains.message).toContain("already contains");
    expect(contains.data?.chain).toEqual([LEVEL, ENEMY]);
    const inherits = await session.fail("add_scene_instance", { instance: BOSS });
    expect(inherits.data?.chain).toEqual([BOSS, ENEMY]);
    expect((await sceneState(session)).history?.history_count).toBe(0);
  });

  it("refuses scenes that cannot be instanced", async () => {
    const deps = await session.fail("add_scene_instance", { scene: LEVEL, instance: "res://scene_fixture/missing_dep.tscn" });
    expect(deps.data?.missing_dependencies).toEqual(["res://scene_fixture/does_not_exist.png"]);
    expect((await session.fail("add_scene_instance", { instance: "res://scene_fixture/broken.tscn" })).code).toBe("invalid_params");
    expect((await session.fail("add_scene_instance", { instance: "res://scene_fixture/nope.tscn" })).code).toBe("not_found");
    expect((await session.fail("add_scene_instance", { instance: "res://game.gd" })).code).toBe("invalid_params");
    expect((await session.fail("add_scene_instance", { instance: ENEMY, name: "bad/name" })).message).toContain("not a valid node name");
    expect((await session.fail("add_scene_instance", { instance: ENEMY, properties: [1] })).code).toBe("invalid_params");
    expect((await session.fail("add_scene_instance", {})).code).toBe("invalid_params");
    for (const p of TRAVERSAL_PATHS) expect((await session.fail("add_scene_instance", { instance: p })).code, p).toBe("invalid_params");
    await expectNoDialogs(session);
  });

  it("opens the target scene when it is not open", async () => {
    const result = await session.ok("add_scene_instance", { scene: "res://scene_fixture/exports.tscn", instance: BOSS });
    expect(result).toMatchObject({ scene: "res://scene_fixture/exports.tscn", path: "Boss", scene_opened: true, unsaved: true });
    expect(await session.ok("add_scene_instance", { scene: LEVEL, instance: BOSS, name: "Third" })).toMatchObject({ scene_switched: true });
  });

  it("works in a scene that was never saved", async () => {
    await session.ok("internal.new_unsaved_scene", { type: "Node3D", name: "Draft" });
    const result = await session.ok("add_scene_instance", { instance: "res://main.tscn" });
    expect(result).toMatchObject({ scene: null, unsaved: true, path: "Main", type: "Node3D" });
    expect((await tree()).root.children.map((c) => c.name)).toEqual(["Main"]);
    expect((await session.ok<Undone>("internal.undo")).done).toBe(true);
    expect((await tree()).root.children).toEqual([]);
  });
});
