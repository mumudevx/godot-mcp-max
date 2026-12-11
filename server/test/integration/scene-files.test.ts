import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { TRAVERSAL_PATHS, type ToolSession } from "../helpers/project-tools.js";
import { mountTrashVolume } from "../helpers/trash-volume.js";
import { expectNoDialogs, SCENE_FIXTURE_ERRORS, sceneState, startSceneSession, type SceneTree } from "../helpers/scene-tools.js";

const LEVEL = "res://scene_fixture/level.tscn";
const ENEMY = "res://scene_fixture/enemy.tscn";

let session: ToolSession;

beforeAll(async () => {
  session = await startSceneSession();
});

afterAll(async () => {
  await session?.stop(SCENE_FIXTURE_ERRORS);
});

const file = (res: string): string => path.join(session.projectDir, res.replace("res://", ""));
const disk = (res: string): string => fs.readFileSync(file(res), "utf8");
const headerUid = (res: string): string | undefined => /^\[gd_scene[^\]]*uid="([^"]+)"/.exec(disk(res))?.[1];
const tree = async (params: Record<string, unknown>): Promise<SceneTree> => session.ok<SceneTree>("get_scene_tree", params);

interface Created {
  path: string;
  uid: string;
  root: { name: string; type: string };
  opened: boolean;
  overwritten: boolean;
}

describe("create_scene", () => {
  it("creates a 2D scene, registers it with the editor and opens it", async () => {
    const result = await session.ok<Created>("create_scene", { path: "res://created/level_two.tscn", root_type: "Node2D" });
    expect(result).toEqual({
      path: "res://created/level_two.tscn",
      uid: expect.stringMatching(/^uid:\/\/[a-z0-9]+$/),
      root: { name: "LevelTwo", type: "Node2D" },
      opened: true,
      overwritten: false,
    });
    expect(headerUid(result.path)).toBe(result.uid);
    expect(disk(result.path)).toContain('[node name="LevelTwo" type="Node2D"');
    expect(await session.ok("project_path_to_uid", { path: result.path })).toEqual({ path: result.path, uid: result.uid });
    expect(await session.ok("uid_to_project_path", { uid: result.uid })).toEqual({ uid: result.uid, path: result.path });
    const found = await session.ok<{ matches: Array<{ path: string; type: string }> }>("search_files", { query: "level_two" });
    expect(found.matches).toEqual([{ path: result.path, type: "PackedScene" }]);
    const state = await sceneState(session);
    expect(state.current).toBe(result.path);
    expect(state.tabs.find((t) => t.path === result.path)?.unsaved).toBe(false);
    expect((await tree({})).root).toEqual({ name: "LevelTwo", type: "Node2D", path: ".", children: [] });
  });

  it("creates a 3D scene with a given root name without opening it", async () => {
    const before = (await sceneState(session)).current;
    const result = await session.ok<Created>("create_scene", { path: "created/arena.tscn", root_type: "Node3D", root_name: "Arena3D", open: false });
    expect(result).toMatchObject({ path: "res://created/arena.tscn", root: { name: "Arena3D", type: "Node3D" }, opened: false, overwritten: false });
    expect((await sceneState(session)).current).toBe(before);
    expect((await sceneState(session)).tabs.map((t) => t.path)).not.toContain("res://created/arena.tscn");
    expect(disk("res://created/arena.tscn")).toContain('[node name="Arena3D" type="Node3D"');
  });

  it("creates a Control scene in folders that do not exist yet", async () => {
    const result = await session.ok<Created>("create_scene", { path: "res://created/ui/deep/main_menu.tscn", root_type: "Control" });
    expect(result).toMatchObject({ root: { name: "MainMenu", type: "Control" }, opened: true });
    expect(fs.existsSync(file("res://created/ui/deep/main_menu.tscn"))).toBe(true);
    expect((await tree({})).root).toMatchObject({ name: "MainMenu", type: "Control" });
  });

  it("creates an inherited scene", async () => {
    const result = await session.ok<Created>("create_scene", { path: "res://created/elite_enemy.tscn", inherits: ENEMY });
    expect(result).toMatchObject({ root: { name: "EliteEnemy", type: "Node2D" }, opened: true, overwritten: false });
    const text = disk(result.path);
    expect(text).toContain('[ext_resource type="PackedScene" uid="uid://cmcpsfenemy01" path="res://scene_fixture/enemy.tscn" id="1_base"]');
    expect(text).toContain('[node name="EliteEnemy" instance=ExtResource("1_base")]');
    expect(headerUid(result.path)).toBe(result.uid);
    const live = await tree({});
    expect(live.root).toMatchObject({ name: "EliteEnemy", type: "Node2D", inherits: ENEMY, script: "res://scene_fixture/enemy.gd" });
    expect(live.root.children.map((c) => c.name)).toEqual(["Body", "Hitbox"]);
    const exports = await session.ok<{ nodes: Array<{ path: string; exports: Array<{ overridden: boolean }> }> }>("get_scene_exports", { path: result.path });
    expect(exports.nodes.map((n) => n.path)).toEqual(["."]);
    expect(await session.ok("project_path_to_uid", { path: result.path })).toEqual({ path: result.path, uid: result.uid });
  });

  it("refuses an existing file unless overwrite is set, and reloads it when it is open", async () => {
    const target = "res://created/level_two.tscn";
    const exists = await session.fail("create_scene", { path: target, root_type: "Node2D" });
    expect(exists.code).toBe("already_exists");
    expect(exists.hint).toContain("overwrite");
    const uid = headerUid(target);
    await session.ok("open_scene", { path: target });
    const result = await session.ok<Created>("create_scene", { path: target, root_type: "Node3D", root_name: "Rebuilt", overwrite: true });
    expect(result).toMatchObject({ root: { name: "Rebuilt", type: "Node3D" }, overwritten: true, opened: true, uid });
    expect(disk(target)).toContain('[node name="Rebuilt" type="Node3D"');
    expect((await tree({ scene: target })).root).toMatchObject({ name: "Rebuilt", type: "Node3D" });
    await expectNoDialogs(session);
  });

  it("validates the class, the name, the path and the base scene", async () => {
    const unknown = await session.fail("create_scene", { path: "res://created/x.tscn", root_type: "Nod2D" });
    expect(unknown.code).toBe("invalid_params");
    expect(unknown.data?.suggestions as string[]).toContain("Node2D");
    expect(unknown.hint).toContain("Node2D");
    const abstract = await session.fail("create_scene", { path: "res://created/x.tscn", root_type: "CanvasItem" });
    expect(abstract.message).toContain("abstract");
    const notNode = await session.fail("create_scene", { path: "res://created/x.tscn", root_type: "Resource" });
    expect(notNode.message).toContain("not a Node class");
    const editorOnly = await session.fail("create_scene", { path: "res://created/x.tscn", root_type: "EditorPlugin" });
    expect(editorOnly.code).toBe("invalid_params");
    expect((await session.fail("create_scene", { path: "res://created/x.tscn" })).message).toContain("exactly one of root_type and inherits");
    expect((await session.fail("create_scene", { path: "res://created/x.tscn", root_type: "Node", inherits: ENEMY })).code).toBe("invalid_params");
    expect((await session.fail("create_scene", { path: "res://created/x.tscn", root_type: "Node", root_name: "a/b" })).message).toContain("not a valid node name");
    expect((await session.fail("create_scene", { path: "res://created/x.scn", root_type: "Node" })).message).toContain(".tscn");
    expect((await session.fail("create_scene", { path: "res://created/x.gd", root_type: "Node" })).code).toBe("invalid_params");
    for (const p of ["res://.godot/x.tscn", "res://addons/godot_mcp_max/x.tscn", "res://ignored_assets/x.tscn", ...TRAVERSAL_PATHS]) {
      expect((await session.fail("create_scene", { path: p, root_type: "Node" })).code, p).toBe("invalid_params");
    }
    expect((await session.fail("create_scene", { path: "res://created/x.tscn", inherits: "res://scene_fixture/nope.tscn" })).code).toBe("not_found");
    const deps = await session.fail("create_scene", { path: "res://created/x.tscn", inherits: "res://scene_fixture/missing_dep.tscn" });
    expect(deps.data?.missing_dependencies).toEqual(["res://scene_fixture/does_not_exist.png"]);
    expect((await session.fail("create_scene", { path: ENEMY, inherits: ENEMY, overwrite: true })).message).toContain("itself");
    expect(fs.existsSync(file("res://created/x.tscn"))).toBe(false);
    await expectNoDialogs(session);
  });
});

describe("open_scene", () => {
  it("opens a scene and returns once it is current", async () => {
    const before = (await sceneState(session)).tabs.map((t) => t.path);
    const result = await session.ok("open_scene", { path: LEVEL });
    expect(result).toEqual({
      path: LEVEL,
      root: { name: "Level", type: "Node2D" },
      already_open: false,
      open_scenes: [...before, LEVEL],
      node_count: 12,
    });
    expect((await sceneState(session)).current).toBe(LEVEL);
  });

  it("switches to a scene that is already open", async () => {
    expect(await session.ok("open_scene", { path: LEVEL })).toMatchObject({ already_open: true });
    expect(await session.ok("open_scene", { path: "res://main.tscn" })).toMatchObject({ path: "res://main.tscn", already_open: true, node_count: 1 });
    expect((await sceneState(session)).current).toBe("res://main.tscn");
  });

  it("names the cause when a scene cannot be opened, and leaves no dialog", async () => {
    const deps = await session.fail("open_scene", { path: "res://scene_fixture/missing_dep.tscn" });
    expect(deps.code).toBe("invalid_params");
    expect(deps.message).toContain("missing dependencies: res://scene_fixture/does_not_exist.png");
    const broken = await session.fail("open_scene", { path: "res://scene_fixture/broken.tscn" });
    expect(broken.code).toBe("invalid_params");
    expect(broken.data?.errors as string[]).toContain("res://scene_fixture/broken.tscn:1 - Parse Error: Expected '['.");
    expect((await sceneState(session)).current).toBe("res://main.tscn");
    await expectNoDialogs(session);
    expect((await session.fail("open_scene", { path: "res://scene_fixture/lvl.tscn" })).code).toBe("not_found");
    expect((await session.fail("open_scene", { path: "res://game.gd" })).code).toBe("invalid_params");
    for (const p of TRAVERSAL_PATHS) expect((await session.fail("open_scene", { path: p })).code, p).toBe("invalid_params");
  });

  it("the editor's own open raises a dependency dialog, which the tools avoid", async () => {
    const raw = await session.ok<{ dialogs: Array<{ class: string; title: string }> }>("internal.raw_open_scene", { path: "res://scene_fixture/missing_dep.tscn" });
    expect(raw.dialogs).toEqual([{ class: "DependencyErrorDialog", title: "Error loading: missing_dep.tscn", text: "" }]);
    await expectNoDialogs(session);
  });
});

describe("save_scene", () => {
  it("saves the current scene and clears its unsaved state", async () => {
    await session.ok("open_scene", { path: LEVEL });
    expect(await session.ok("save_scene")).toEqual({ path: LEVEL, saved: true, was_unsaved: false });
    await session.ok("internal.mark_unsaved");
    expect((await sceneState(session)).tabs.find((t) => t.path === LEVEL)?.unsaved).toBe(true);
    expect(await session.ok("save_scene")).toEqual({ path: LEVEL, saved: true, was_unsaved: true });
    expect((await sceneState(session)).tabs.find((t) => t.path === LEVEL)?.unsaved).toBe(false);
    await expectNoDialogs(session);
  });

  it("saves another scene given by path", async () => {
    await session.ok("internal.mark_unsaved", { scene: "res://main.tscn" });
    await session.ok("open_scene", { path: LEVEL });
    expect(await session.ok("save_scene", { scene: "res://main.tscn" })).toEqual({
      path: "res://main.tscn",
      saved: true,
      was_unsaved: true,
      scene_switched: true,
    });
  });

  it("saves as a new file, and the editor tab follows it", async () => {
    await session.ok("open_scene", { path: LEVEL });
    const original = disk(LEVEL);
    const result = await session.ok("save_scene", { save_as: "res://copies/level_copy.tscn" });
    expect(result).toEqual({ path: "res://copies/level_copy.tscn", saved: true, was_unsaved: false, saved_as: "res://copies/level_copy.tscn" });
    expect(disk(LEVEL)).toBe(original);
    const copy = disk("res://copies/level_copy.tscn");
    expect(copy).toContain('[node name="Level" type="Node2D"');
    expect(headerUid("res://copies/level_copy.tscn")).not.toBe(headerUid(LEVEL));
    const state = await sceneState(session);
    expect(state.current).toBe("res://copies/level_copy.tscn");
    expect(state.tabs.map((t) => t.path)).not.toContain(LEVEL);
    const uid = headerUid("res://copies/level_copy.tscn") as string;
    expect(await session.ok("project_path_to_uid", { path: "res://copies/level_copy.tscn" })).toEqual({ path: "res://copies/level_copy.tscn", uid });
    expect(await session.ok("uid_to_project_path", { uid })).toEqual({ uid, path: "res://copies/level_copy.tscn" });
    // The tab keeps working under its new path.
    await session.ok("internal.mark_unsaved");
    expect((await sceneState(session)).tabs.find((t) => t.path === "res://copies/level_copy.tscn")?.unsaved).toBe(true);
    expect(await session.ok("save_scene")).toEqual({ path: "res://copies/level_copy.tscn", saved: true, was_unsaved: true });
    expect(await session.ok("save_scene", { save_as: "res://copies/level_copy.tscn" })).toMatchObject({ path: "res://copies/level_copy.tscn", saved: true });
  });

  it("refuses to overwrite unless asked, and refuses a path open in another tab", async () => {
    await session.ok("open_scene", { path: LEVEL });
    const exists = await session.fail("save_scene", { save_as: "res://copies/level_copy.tscn" });
    expect(exists.code).toBe("invalid_params");
    expect(exists.message).toContain("open in another editor tab");
    expect((await session.fail("save_scene", { save_as: "res://scene_fixture/boss.tscn" })).code).toBe("already_exists");
    expect(await session.ok("save_scene", { save_as: "res://copies/boss_over.tscn" })).toMatchObject({ saved: true });
    await session.ok("open_scene", { path: LEVEL });
    expect((await session.fail("save_scene", { save_as: "res://copies/boss_over.tscn" })).code).toBe("invalid_params");
    expect(disk("res://scene_fixture/boss.tscn")).toContain('[node name="Boss"');
    for (const p of ["res://copies/x.gd", "res://.godot/x.tscn", "res://addons/godot_mcp_max/x.tscn", ...TRAVERSAL_PATHS]) {
      expect((await session.fail("save_scene", { save_as: p })).code, p).toBe("invalid_params");
    }
  });

  it("overwrites an existing file that is not open when overwrite is set", async () => {
    fs.mkdirSync(file("res://copies"), { recursive: true });
    fs.copyFileSync(file("res://scene_fixture/boss.tscn"), file("res://copies/replace_me.tscn"));
    await session.ok("open_scene", { path: LEVEL });
    expect((await session.fail("save_scene", { save_as: "res://copies/replace_me.tscn" })).code).toBe("already_exists");
    expect(await session.ok("save_scene", { save_as: "res://copies/replace_me.tscn", overwrite: true })).toMatchObject({
      path: "res://copies/replace_me.tscn",
      saved: true,
    });
    expect(disk("res://copies/replace_me.tscn")).toContain('[node name="Level" type="Node2D"');
  });

  it("needs save_as for a scene that was never saved, and saves it without a dialog", async () => {
    await session.ok("internal.new_unsaved_scene", { type: "Node2D", name: "Fresh" });
    const state = await sceneState(session);
    expect(state.current).toBeNull();
    expect(state.current_name).toBe("Fresh");
    const err = await session.fail("save_scene");
    expect(err.code).toBe("invalid_params");
    expect(err.hint).toContain("save_as");
    expect(await session.ok("save_scene", { save_as: "res://created/fresh.tscn" })).toEqual({
      path: "res://created/fresh.tscn",
      saved: true,
      was_unsaved: true,
      saved_as: "res://created/fresh.tscn",
    });
    expect(disk("res://created/fresh.tscn")).toContain('[node name="Fresh" type="Node2D"');
    expect((await sceneState(session)).current).toBe("res://created/fresh.tscn");
    await expectNoDialogs(session);
  });
});

describe("delete_scene", () => {
  it("refuses the main scene and scenes other files depend on, listing them", async () => {
    const main = await session.fail("delete_scene", { path: "res://main.tscn" });
    expect(main.code).toBe("invalid_params");
    expect(main.data).toEqual({ path: "res://main.tscn", main_scene: true, dependents: [] });
    expect(main.hint).toBe("Pass force: true to delete it anyway; the project will have no valid main scene.");
    const enemy = await session.fail("delete_scene", { path: ENEMY });
    expect(enemy.hint).toBe("Pass force: true to delete it anyway; the dependents will have a missing dependency.");
    expect(enemy.data).toEqual({
      path: ENEMY,
      main_scene: false,
      // The copies of level.tscn saved above instance the enemy too.
      dependents: [
        "res://copies/boss_over.tscn",
        "res://copies/level_copy.tscn",
        "res://copies/replace_me.tscn",
        "res://created/elite_enemy.tscn",
        "res://scene_fixture/boss.tscn",
        "res://scene_fixture/exports.tscn",
        "res://scene_fixture/level.tscn",
      ],
    });
    expect(fs.existsSync(file("res://main.tscn"))).toBe(true);
    expect(fs.existsSync(file(ENEMY))).toBe(true);
  });

  it("counts an autoload as a dependent", async () => {
    await session.ok("add_autoload", { name: "ArenaScene", path: "res://created/arena.tscn" });
    const err = await session.fail("delete_scene", { path: "res://created/arena.tscn" });
    expect(err.data?.dependents).toEqual(["res://project.godot"]);
    await session.ok("remove_autoload", { name: "ArenaScene" });
  });

  it("deletes a scene with dependents when forced", async () => {
    await session.ok("create_scene", { path: "res://created/base_a.tscn", root_type: "Node", open: false });
    await session.ok("create_scene", { path: "res://created/child_a.tscn", inherits: "res://created/base_a.tscn", open: false });
    expect((await session.fail("delete_scene", { path: "res://created/base_a.tscn" })).data?.dependents).toEqual(["res://created/child_a.tscn"]);
    expect(await session.ok("delete_scene", { path: "res://created/base_a.tscn", force: true, permanent: true })).toEqual({
      path: "res://created/base_a.tscn",
      deleted: true,
      trashed: false,
      was_open: false,
      dependents: ["res://created/child_a.tscn"],
    });
    expect(fs.existsSync(file("res://created/base_a.tscn"))).toBe(false);
  });

  it("deletes permanently and updates the editor's file system", async () => {
    const created = await session.ok<Created>("create_scene", { path: "res://created/temp_perm.tscn", root_type: "Node", open: false });
    expect(await session.ok("delete_scene", { path: created.path, permanent: true })).toEqual({
      path: created.path,
      deleted: true,
      trashed: false,
      was_open: false,
      dependents: [],
    });
    expect(fs.existsSync(file(created.path))).toBe(false);
    expect((await session.ok<{ matches: unknown[] }>("search_files", { query: "temp_perm" })).matches).toEqual([]);
    expect((await session.fail("project_path_to_uid", { path: created.path })).code).toBe("not_found");
    expect((await session.fail("uid_to_project_path", { uid: created.uid })).code).toBe("not_found");
  });

  it("refuses an open scene with unsaved changes unless forced, and closes an open scene", async () => {
    await session.ok("create_scene", { path: "res://created/open_one.tscn", root_type: "Node2D" });
    await session.ok("internal.mark_unsaved");
    await session.ok("open_scene", { path: LEVEL });
    const err = await session.fail("delete_scene", { path: "res://created/open_one.tscn", permanent: true });
    expect(err.code).toBe("invalid_params");
    expect(err.message).toContain("unsaved changes");
    const result = await session.ok("delete_scene", { path: "res://created/open_one.tscn", permanent: true, force: true });
    expect(result).toMatchObject({ deleted: true, was_open: true, trashed: false });
    const state = await sceneState(session);
    expect(state.tabs.map((t) => t.path)).not.toContain("res://created/open_one.tscn");
    expect(state.current).toBe(LEVEL);
    await session.ok("create_scene", { path: "res://created/open_two.tscn", root_type: "Node2D" });
    await session.ok("open_scene", { path: LEVEL });
    expect(await session.ok("delete_scene", { path: "res://created/open_two.tscn", permanent: true })).toMatchObject({ was_open: true });
    expect((await sceneState(session)).current).toBe(LEVEL);
    await expectNoDialogs(session);
  });

  it("reports an unavailable trash instead of deleting", async () => {
    await session.ok("create_scene", { path: "res://created/keep_me.tscn", root_type: "Node", open: false });
    await session.ok("internal.set_trash_failure", { fail: true });
    try {
      const err = await session.fail("delete_scene", { path: "res://created/keep_me.tscn" });
      expect(err.message).toContain("trash is not available");
      expect(err.hint).toContain("permanent: true");
      expect(err.data).toMatchObject({ trash_available: false });
      expect(fs.existsSync(file("res://created/keep_me.tscn"))).toBe(true);
      expect(await session.ok("delete_scene", { path: "res://created/keep_me.tscn", permanent: true })).toMatchObject({ trashed: false });
    } finally {
      await session.ok("internal.set_trash_failure", { fail: false });
    }
  });

  // The real system trash, on a disk image mounted for the test: files on
  // the startup volume would go to the developer's ~/.Trash even with HOME
  // redirected, files on another volume go to that volume's .Trashes folder.
  it.runIf(process.platform === "darwin")("moves a scene to the system trash by default", async () => {
    const volume = mountTrashVolume(session.projectDir);
    try {
      const name = "trash_me.tscn";
      const scene = `${volume.resDir}/${name}`;
      const developerTrash = path.join(os.homedir(), ".Trash", name);
      const alreadyInDeveloperTrash = fs.existsSync(developerTrash);
      await session.ok("create_scene", { path: scene, root_type: "Node", open: false });
      expect(fs.existsSync(file(scene))).toBe(true);
      expect(await session.ok("delete_scene", { path: scene })).toEqual({
        path: scene,
        deleted: true,
        trashed: true,
        was_open: false,
        dependents: [],
      });
      expect(fs.existsSync(file(scene))).toBe(false);
      const trashed = path.join(volume.trashDir, name);
      expect(fs.existsSync(trashed)).toBe(true);
      expect(fs.readFileSync(trashed, "utf8")).toContain('type="Node"');
      if (!alreadyInDeveloperTrash) expect(fs.existsSync(developerTrash)).toBe(false);
      const listing = await session.ok<{ matches: unknown[] }>("search_files", { query: "trash_me" });
      expect(listing.matches).toEqual([]);
    } finally {
      volume.detach();
    }
  });

  it("validates the path", async () => {
    expect((await session.fail("delete_scene", { path: "res://created/none.tscn" })).code).toBe("not_found");
    expect((await session.fail("delete_scene", { path: "res://game.gd" })).code).toBe("invalid_params");
    for (const p of ["res://addons/godot_mcp_max/plugin.cfg", "res://.godot/x.tscn", ...TRAVERSAL_PATHS]) {
      expect((await session.fail("delete_scene", { path: p })).code, p).toBe("invalid_params");
    }
  });
});

describe("after a restart", () => {
  it("a fresh editor sees the created, saved and deleted scenes the same way", async () => {
    const expectCreated = async (): Promise<void> => {
      expect((await tree({ scene: "res://created/level_two.tscn" })).root).toMatchObject({ name: "Rebuilt", type: "Node3D" });
      expect((await tree({ scene: "res://created/arena.tscn" })).root).toMatchObject({ name: "Arena3D", type: "Node3D" });
      expect((await tree({ scene: "res://created/ui/deep/main_menu.tscn" })).root).toMatchObject({ name: "MainMenu", type: "Control" });
      const elite = await tree({ scene: "res://created/elite_enemy.tscn" });
      expect(elite.root).toMatchObject({ name: "EliteEnemy", inherits: ENEMY });
      expect(elite.root.children.map((c) => c.name)).toEqual(["Body", "Hitbox"]);
      expect((await tree({ scene: "res://copies/level_copy.tscn" })).root).toMatchObject({ name: "Level", type: "Node2D" });
      expect((await tree({ scene: "res://created/fresh.tscn" })).root).toMatchObject({ name: "Fresh", type: "Node2D" });
      expect((await session.fail("open_scene", { path: "res://created/open_one.tscn" })).code).toBe("not_found");
    };
    await expectCreated();
    const uid = headerUid("res://created/elite_enemy.tscn") as string;
    await session.restart(SCENE_FIXTURE_ERRORS);
    await expectCreated();
    expect(await session.ok("uid_to_project_path", { uid })).toEqual({ uid, path: "res://created/elite_enemy.tscn" });
  });
});
