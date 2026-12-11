import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { TEMP_PREFIX } from "../helpers/paths.js";
import { TRAVERSAL_PATHS, type ToolSession } from "../helpers/project-tools.js";
import {
  expectNoDialogs,
  SCENE_FIXTURE_ERRORS,
  sceneState,
  startSceneSession,
  treePaths,
  type SceneTree,
  type TreeNode,
} from "../helpers/scene-tools.js";

const LEVEL = "res://scene_fixture/level.tscn";
const ENEMY = "res://scene_fixture/enemy.tscn";
const BOSS = "res://scene_fixture/boss.tscn";

let session: ToolSession;
let reportDir: string;
let toolReport: string;

/** A text scene larger than the smallest max_bytes, generated at test time. */
function writeBigScene(dir: string): void {
  let text = '[gd_scene format=3 uid="uid://cmcpsfbig0001"]\n\n[node name="Big" type="Node"]\n';
  for (let i = 0; i < 60; i++) text += `\n[node name="Child${i}" type="Node" parent="."]\n`;
  fs.writeFileSync(path.join(dir, "scene_fixture", "big.tscn"), text);
}

beforeAll(async () => {
  reportDir = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), TEMP_PREFIX)));
  toolReport = path.join(reportDir, "tool_report.txt");
  session = await startSceneSession({ mutate: writeBigScene, env: { GODOT_MCP_MAX_TOOL_REPORT: toolReport } });
});

afterAll(async () => {
  try {
    await session?.stop(SCENE_FIXTURE_ERRORS);
  } finally {
    if (reportDir) fs.rmSync(reportDir, { recursive: true, force: true });
  }
});

const leaf = (name: string, type: string, nodePath: string, extra: Partial<TreeNode> = {}): TreeNode => ({
  name,
  type,
  path: nodePath,
  children: [],
  ...extra,
});

const ENEMY_SCRIPT = "res://scene_fixture/enemy.gd";

/** The live tree of level.tscn as get_scene_tree reports it. */
const LEVEL_TREE: TreeNode = {
  name: "Level",
  type: "Node2D",
  path: ".",
  children: [
    {
      name: "World",
      type: "Node2D",
      path: "World",
      children: [
        {
          name: "Player",
          type: "Node2D",
          path: "World/Player",
          script: "res://scripts/player.gd",
          groups: ["players"],
          children: [leaf("Sprite", "Sprite2D", "World/Player/Sprite"), leaf("Camera", "Camera2D", "World/Player/Camera")],
        },
        leaf("Enemy", "Node2D", "World/Enemy", { script: ENEMY_SCRIPT, instance: ENEMY, groups: ["enemies"], instance_children: 2 }),
        {
          name: "EditableEnemy",
          type: "Node2D",
          path: "World/EditableEnemy",
          script: ENEMY_SCRIPT,
          instance: ENEMY,
          children: [
            leaf("Body", "Sprite2D", "World/EditableEnemy/Body"),
            {
              name: "Hitbox",
              type: "Area2D",
              path: "World/EditableEnemy/Hitbox",
              children: [leaf("Shape", "CollisionShape2D", "World/EditableEnemy/Hitbox/Shape")],
            },
          ],
        },
      ],
    },
    { name: "UI", type: "CanvasLayer", path: "UI", children: [leaf("ScoreLabel", "Label", "UI/ScoreLabel", { unique_name: true })] },
  ],
};

const tree = async (params: Record<string, unknown> = {}): Promise<SceneTree> => session.ok<SceneTree>("get_scene_tree", params);

describe("get_scene_tree", () => {
  it("reads the scene open at startup when no scene is given", async () => {
    expect(await tree()).toEqual({
      scene: "res://main.tscn",
      unsaved: false,
      root: leaf("Main", "Node3D", "."),
      total_nodes: 1,
      returned_nodes: 1,
      truncated: false,
    });
  });

  it("opens a scene that is not open, and reports the whole tree exactly", async () => {
    const result = await tree({ scene: LEVEL });
    expect(result).toEqual({
      scene: LEVEL,
      unsaved: false,
      root: LEVEL_TREE,
      total_nodes: 12,
      returned_nodes: 12,
      truncated: false,
      scene_opened: true,
    });
    const state = await sceneState(session);
    expect(state.current).toBe(LEVEL);
    expect(state.tabs.map((t) => t.path)).toEqual(["res://main.tscn", LEVEL]);
  });

  it("acts on the current scene without flags, and switches to a scene open in another tab", async () => {
    const current = await tree({ scene: LEVEL });
    expect(current.scene_opened).toBeUndefined();
    expect(current.scene_switched).toBeUndefined();
    const switched = await tree({ scene: "res://main.tscn" });
    expect(switched).toMatchObject({ scene: "res://main.tscn", scene_switched: true });
    expect((await sceneState(session)).current).toBe("res://main.tscn");
    expect((await sceneState(session)).tabs.map((t) => t.path)).toEqual(["res://main.tscn", LEVEL]);
    expect(await tree({ scene: LEVEL })).toMatchObject({ scene: LEVEL, scene_switched: true });
  });

  it("reports an inherited scene with its base, without the base's groups", async () => {
    const result = await tree({ scene: BOSS });
    expect(result).toEqual({
      scene: BOSS,
      unsaved: false,
      root: {
        name: "Boss",
        type: "Node2D",
        path: ".",
        script: ENEMY_SCRIPT,
        inherits: ENEMY,
        children: [
          leaf("Body", "Sprite2D", "Body"),
          { name: "Hitbox", type: "Area2D", path: "Hitbox", children: [leaf("Shape", "CollisionShape2D", "Hitbox/Shape")] },
          leaf("Crown", "Sprite2D", "Crown"),
        ],
      },
      total_nodes: 5,
      returned_nodes: 5,
      truncated: false,
      scene_opened: true,
    });
    // The enemy scene itself saves its "mobs" group.
    expect((await tree({ scene: ENEMY })).root.groups).toEqual(["mobs"]);
  });

  it("starts from any node with root", async () => {
    const result = await tree({ scene: LEVEL, root: "World/Player" });
    expect(result.root).toEqual(LEVEL_TREE.children[0]?.children[0]);
    expect(result).toMatchObject({ total_nodes: 3, returned_nodes: 3, truncated: false });
  });

  it("cuts the tree at max_depth and marks the omitted children", async () => {
    const one = await tree({ scene: LEVEL, max_depth: 1 });
    expect(one.root).toEqual({ name: "Level", type: "Node2D", path: ".", children: [], children_omitted: 2 });
    expect(one).toMatchObject({ total_nodes: 12, returned_nodes: 1, truncated: true });
    const two = await tree({ scene: LEVEL, max_depth: 2 });
    expect(treePaths(two.root)).toEqual([".", "World", "UI"]);
    expect(two.root.children[0]?.children_omitted).toBe(3);
    expect(two.root.children[1]?.children_omitted).toBe(1);
    expect(two).toMatchObject({ total_nodes: 12, returned_nodes: 3, truncated: true });
    const deep = await tree({ scene: LEVEL, max_depth: 64 });
    expect(deep.root).toEqual(LEVEL_TREE);
  });

  it("keeps the shallow nodes first when max_nodes cuts the tree (breadth-first)", async () => {
    const four = await tree({ scene: LEVEL, max_nodes: 4 });
    expect(treePaths(four.root)).toEqual([".", "World", "World/Player", "UI"]);
    expect(four.root.children[0]?.children_omitted).toBe(2);
    expect(four.root.children[0]?.children[0]?.children_omitted).toBe(2);
    expect(four.root.children[1]?.children_omitted).toBe(1);
    expect(four).toMatchObject({ total_nodes: 12, returned_nodes: 4, truncated: true });
    const single = await tree({ scene: LEVEL, max_nodes: 1 });
    expect(single).toMatchObject({ returned_nodes: 1, total_nodes: 12, truncated: true });
    expect(single.root.children_omitted).toBe(2);
    expect((await tree({ scene: LEVEL, max_nodes: 12 })).truncated).toBe(false);
    expect((await tree({ scene: LEVEL, max_nodes: 11 })).truncated).toBe(true);
    expect((await tree({ scene: LEVEL, max_nodes: 5000 })).root).toEqual(LEVEL_TREE);
  });

  it("reads the requested properties on the nodes that have them", async () => {
    const result = await tree({ scene: LEVEL, include_properties: ["position", "text", "no_such_property"] });
    const byPath = new Map<string, TreeNode>();
    const walk = (n: TreeNode): void => {
      byPath.set(n.path, n);
      n.children.forEach(walk);
    };
    walk(result.root);
    expect(byPath.get(".")?.properties).toEqual({ position: "Vector2(0, 0)" });
    expect(byPath.get("World/Player")?.properties).toEqual({ position: "Vector2(10, 20)" });
    expect(byPath.get("World/Enemy")?.properties).toEqual({ position: "Vector2(100, 0)" });
    expect(byPath.get("UI")?.properties).toBeUndefined();
    expect(byPath.get("UI/ScoreLabel")?.properties).toEqual({ position: "Vector2(0, 0)", text: "0" });
  });

  it("validates its limits in the plugin too", async () => {
    for (const params of [{ max_depth: 0 }, { max_depth: 65 }, { max_nodes: 0 }, { max_nodes: 5001 }, { max_depth: "3" }, { include_properties: "x" }]) {
      expect((await session.fail("get_scene_tree", params)).code, JSON.stringify(params)).toBe("invalid_params");
    }
  });
});

describe("node paths", () => {
  const rootOf = async (root: string): Promise<string> => (await tree({ scene: LEVEL, root, max_depth: 1 })).root.path;

  it("accepts the root forms and a leading root name", async () => {
    for (const form of [".", "", "./", "Level"]) expect(await rootOf(form), form).toBe(".");
    expect(await rootOf("World/Player")).toBe("World/Player");
    expect(await rootOf("./World/Player")).toBe("World/Player");
    expect(await rootOf("Level/World/Player")).toBe("World/Player");
    expect(await rootOf("World/EditableEnemy/Hitbox/Shape")).toBe("World/EditableEnemy/Hitbox/Shape");
  });

  it("finds unique-name nodes with %Name", async () => {
    expect(await rootOf("%ScoreLabel")).toBe("UI/ScoreLabel");
  });

  it("returns not_found with the closest node paths", async () => {
    const err = await session.fail("get_scene_tree", { scene: LEVEL, root: "World/Playr" });
    expect(err.code).toBe("not_found");
    expect(err.message).toBe("No node at World/Playr in the scene Level.");
    const suggestions = err.data?.suggestions as string[];
    expect(suggestions[0]).toBe("World/Player");
    expect(suggestions.length).toBeLessThanOrEqual(5);
    expect(err.hint).toContain("World/Player");
    const missing = await session.fail("get_scene_tree", { scene: LEVEL, root: "Nothing/Here" });
    expect(missing.code).toBe("not_found");
    expect((missing.data?.suggestions as string[]).length).toBeLessThanOrEqual(5);
  });

  it("refuses absolute paths with a hint", async () => {
    for (const p of ["/root/Level/World", "/root"]) {
      const err = await session.fail("get_scene_tree", { scene: LEVEL, root: p });
      expect(err.code).toBe("invalid_params");
      expect(err.message).toContain("absolute paths");
      expect(err.hint).toContain("relative");
    }
  });

  it("refuses nodes inside an instanced scene whose children are not editable", async () => {
    const err = await session.fail("get_scene_tree", { scene: LEVEL, root: "World/Enemy/Body" });
    expect(err.code).toBe("invalid_params");
    expect(err.message).toContain("inside an instanced scene");
  });
});

describe("scene targeting errors", () => {
  it("refuses scene paths that are not scenes, missing, outside the project or broken", async () => {
    const notScene = await session.fail("get_scene_tree", { scene: "res://game.gd" });
    expect(notScene.code).toBe("invalid_params");
    const missing = await session.fail("get_scene_tree", { scene: "res://scene_fixture/levl.tscn" });
    expect(missing.code).toBe("not_found");
    expect(missing.data?.suggestions as string[]).toContain(LEVEL);
    for (const p of TRAVERSAL_PATHS) {
      expect((await session.fail("get_scene_tree", { scene: p })).code, p).toBe("invalid_params");
    }
    const deps = await session.fail("get_scene_tree", { scene: "res://scene_fixture/missing_dep.tscn" });
    expect(deps.code).toBe("invalid_params");
    expect(deps.data?.missing_dependencies).toEqual(["res://scene_fixture/does_not_exist.png"]);
    const broken = await session.fail("get_scene_tree", { scene: "res://scene_fixture/broken.tscn" });
    expect(broken.code).toBe("invalid_params");
    expect(broken.message).toContain("Parse Error");
    await expectNoDialogs(session);
  });

  it("returns no_scene_open when no scene is open and none is given", async () => {
    for (let i = 0; i < 10 && (await sceneState(session)).current !== null; i++) await session.ok("internal.close_scene");
    expect((await sceneState(session)).current).toBeNull();
    const err = await session.fail("get_scene_tree");
    expect(err.code).toBe("no_scene_open");
    expect(err.hint).toContain("open_scene");
    expect(err.hint).toContain("create_scene");
    expect((await session.fail("save_scene")).code).toBe("no_scene_open");
    expect((await session.fail("add_scene_instance", { instance: ENEMY })).code).toBe("no_scene_open");
    expect((await session.fail("play_scene", { mode: "current" })).code).toBe("no_scene_open");
    // A scene given explicitly is opened.
    expect(await tree({ scene: LEVEL })).toMatchObject({ scene: LEVEL, scene_opened: true });
  });
});

describe("get_scene_file_content", () => {
  const disk = (res: string): string => fs.readFileSync(path.join(session.projectDir, res.replace("res://", "")), "utf8");

  it("returns the file on disk with its header fields", async () => {
    const text = disk(LEVEL);
    expect(await session.ok("get_scene_file_content", { path: LEVEL })).toEqual({
      path: LEVEL,
      content: text,
      size: Buffer.byteLength(text),
      lines: text.split("\n").length - 1,
      truncated: false,
      format_version: 3,
      uid: "uid://cmcpsflevel01",
    });
    expect(await session.ok("get_scene_file_content", { path: "scene_fixture/level.tscn" })).toMatchObject({ path: LEVEL });
  });

  it("cuts a large file at a line boundary", async () => {
    const big = "res://scene_fixture/big.tscn";
    const text = disk(big);
    expect(Buffer.byteLength(text)).toBeGreaterThan(1024);
    const result = await session.ok<{ content: string; size: number; truncated: boolean; lines: number }>("get_scene_file_content", { path: big, max_bytes: 1024 });
    expect(result.truncated).toBe(true);
    expect(result.size).toBe(Buffer.byteLength(text));
    expect(Buffer.byteLength(result.content)).toBeLessThanOrEqual(1024);
    expect(result.content.endsWith("\n")).toBe(true);
    expect(text.startsWith(result.content)).toBe(true);
    // The next line would not have fitted.
    const nextLine = text.slice(result.content.length).split("\n")[0] as string;
    expect(Buffer.byteLength(result.content) + Buffer.byteLength(nextLine) + 1).toBeGreaterThan(1024);
    expect(result.lines).toBe(result.content.split("\n").length - 1);
    const whole = await session.ok<{ truncated: boolean; content: string }>("get_scene_file_content", { path: big, max_bytes: 2 * 1024 * 1024 });
    expect(whole).toMatchObject({ truncated: false, content: text });
  });

  it("reports files without a header uid and refuses other files", async () => {
    const broken = await session.ok("get_scene_file_content", { path: "res://scene_fixture/broken.tscn" });
    expect(broken).toMatchObject({ format_version: null, truncated: false });
    expect(broken).not.toHaveProperty("uid");
    fs.writeFileSync(path.join(session.projectDir, "scene_fixture", "binary.scn"), Buffer.from([0x52, 0x53, 0x43, 0x43, 0, 1, 2]));
    const binary = await session.fail("get_scene_file_content", { path: "res://scene_fixture/binary.scn" });
    expect(binary.code).toBe("invalid_params");
    expect(binary.hint).toContain("get_scene_tree");
    expect((await session.fail("get_scene_file_content", { path: "res://resources/materials/red.tres" })).code).toBe("invalid_params");
    expect((await session.fail("get_scene_file_content", { path: "res://scene_fixture/nope.tscn" })).code).toBe("not_found");
    for (const p of TRAVERSAL_PATHS) {
      expect((await session.fail("get_scene_file_content", { path: p })).code, p).toBe("invalid_params");
    }
    for (const max of [1023, 2 * 1024 * 1024 + 1]) {
      expect((await session.fail("get_scene_file_content", { path: LEVEL, max_bytes: max })).code).toBe("invalid_params");
    }
    expect((await session.fail("get_scene_file_content", {})).code).toBe("invalid_params");
  });

  it("says when the open scene has unsaved changes the file does not have", async () => {
    await session.ok("internal.mark_unsaved", { scene: LEVEL });
    expect(await session.ok("get_scene_file_content", { path: LEVEL })).toMatchObject({ open_with_unsaved_changes: true });
    expect(await tree({ scene: LEVEL })).toMatchObject({ unsaved: true });
    await session.ok("save_scene", { scene: LEVEL });
    expect(await session.ok("get_scene_file_content", { path: LEVEL })).not.toHaveProperty("open_with_unsaved_changes");
  });
});

describe("get_scene_exports", () => {
  const COMBAT_EXPORTS = [
    { name: "attack_speed", type: "float", value: 1.5, default: 1.5, overridden: false, hint: "range", hint_string: "0.0,5.0,0.5", group: "Combat" },
  ];

  it("lists exports with groups, enum, resource, overridden and default values", async () => {
    expect(await session.ok("get_scene_exports", { path: "res://scene_fixture/exports.tscn" })).toEqual({
      path: "res://scene_fixture/exports.tscn",
      nodes: [
        {
          path: "Grunt",
          type: "Node2D",
          script: ENEMY_SCRIPT,
          exports: [
            { name: "health", type: "int", value: 25, default: 10, overridden: true },
            { name: "kind", type: "int", value: 0, default: 0, overridden: false, hint: "enum", hint_string: "Grunt:0,Archer:1,Brute:2" },
            ...COMBAT_EXPORTS,
            { name: "look_tint", type: "Color", value: "Color(1, 0, 0, 1)", default: "Color(1, 1, 1, 1)", overridden: true, group: "Combat/Looks" },
            { name: "look_texture", type: "Texture2D", value: null, default: null, overridden: false, hint: "resource_type", hint_string: "Texture2D", group: "Combat/Looks" },
            { name: "look_scale", type: "float", value: 1, default: 1, overridden: false, group: "Combat/Looks/Extra" },
          ],
        },
        {
          path: "Holder",
          type: "Node",
          script: "res://scene_fixture/holder.gd",
          exports: [
            {
              name: "material",
              type: "StandardMaterial3D",
              value: { $resource: "res://resources/materials/red.tres", class: "StandardMaterial3D" },
              default: null,
              overridden: true,
              hint: "resource_type",
              hint_string: "StandardMaterial3D",
            },
            { name: "label", type: "String", value: "hello", default: "hello", overridden: false },
          ],
        },
      ],
    });
  });

  it("reads an inherited scene through its base", async () => {
    const result = await session.ok<{ nodes: Array<{ path: string; exports: Array<Record<string, unknown>> }> }>("get_scene_exports", { path: BOSS });
    expect(result.nodes.map((n) => n.path)).toEqual(["."]);
    const exports = Object.fromEntries((result.nodes[0]?.exports ?? []).map((e) => [e.name, e]));
    expect(exports.health).toMatchObject({ value: 50, default: 10, overridden: true });
    expect(exports.kind).toMatchObject({ value: 2, default: 0, overridden: true });
    expect(exports.look_texture).toMatchObject({ value: { $resource: "res://icon.svg", class: "CompressedTexture2D" }, default: null, overridden: true });
    expect(exports.look_tint).toMatchObject({ value: "Color(1, 1, 1, 1)", overridden: false });
    const base = await session.ok<{ nodes: Array<{ path: string; exports: Array<{ overridden: boolean }> }> }>("get_scene_exports", { path: ENEMY });
    expect(base.nodes.map((n) => n.path)).toEqual(["."]);
    expect(base.nodes[0]?.exports.every((e) => !e.overridden)).toBe(true);
  });

  it("does not instance the scene or run its scripts", async () => {
    const result = await session.ok<{ nodes: Array<{ exports: Array<Record<string, unknown>> }> }>("get_scene_exports", { path: "res://scene_fixture/tool_probe.tscn" });
    expect(result.nodes[0]?.exports).toEqual([{ name: "power", type: "int", value: 7, default: 3, overridden: true }]);
    expect(fs.existsSync(toolReport)).toBe(false);
  });

  it("returns no nodes for a scene without exported variables and refuses bad paths", async () => {
    expect(await session.ok("get_scene_exports", { path: "res://main.tscn" })).toEqual({ path: "res://main.tscn", nodes: [] });
    expect(await session.ok("get_scene_exports", { path: LEVEL })).toMatchObject({ nodes: [{ path: "World/Enemy" }, { path: "World/EditableEnemy" }] });
    expect((await session.fail("get_scene_exports", { path: "res://scene_fixture/missing_dep.tscn" })).code).toBe("invalid_params");
    expect((await session.fail("get_scene_exports", { path: "res://scene_fixture/broken.tscn" })).code).toBe("invalid_params");
    expect((await session.fail("get_scene_exports", { path: "res://scene_fixture/none.tscn" })).code).toBe("not_found");
    expect((await session.fail("get_scene_exports", { path: "res://game.gd" })).code).toBe("invalid_params");
    for (const p of TRAVERSAL_PATHS) expect((await session.fail("get_scene_exports", { path: p })).code, p).toBe("invalid_params");
    await expectNoDialogs(session);
  });
});
