import fs from "node:fs";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { TRAVERSAL_PATHS, type ToolSession } from "../helpers/project-tools.js";
import {
  FLAT,
  LOOT,
  NESTED,
  RED,
  USER_A,
  USER_B,
  USES_RED,
  fileBytes,
  filePath,
  fileText,
  globalHistory,
  refusedUnchanged,
  res,
  resourceCycle,
  resourceState,
  startResourceSession,
  type EditResource,
  type ReadResource,
} from "../helpers/resource-tools.js";

interface Created {
  path: string;
  uid: string;
  type: string;
  created: boolean;
  overwritten: boolean;
}

async function colorIn(session: ToolSession, scene: string, node: string, property: string): Promise<unknown> {
  const props = await session.ok<{ properties: Record<string, { value: unknown }> }>("get_node_properties", {
    scene,
    path: node,
    names: [property],
  });
  return props.properties[property]?.value;
}

describe("read_resource", () => {
  let session: ToolSession;

  beforeAll(async () => {
    session = await startResourceSession();
  });

  afterAll(async () => {
    await session?.stop();
  });

  it("reads changed properties, the uid, the files that use it and no editor-managed fields", async () => {
    const read = await session.ok<ReadResource>("read_resource", { path: RED });
    expect(read).toMatchObject({ path: RED, type: "StandardMaterial3D", imported: false, unsaved: false, truncated: false, sub_resources: [] });
    expect(Object.keys(read.properties).sort()).toEqual(["albedo_color", "roughness"]);
    expect(read.properties.albedo_color).toMatchObject({ value: "Color(1, 0, 0, 1)", type: "Color", changed: true, default: "Color(1, 1, 1, 1)" });
    expect(read.properties.roughness).toMatchObject({ value: 0.5, hint: "range" });
    expect(read.total).toBe(2);
    expect(read.used_by).toEqual([USER_A, USER_B, USES_RED]);
    const all = await session.ok<ReadResource>("read_resource", { path: RED, changed_only: false });
    expect(all.total).toBeGreaterThan(50);
    expect(all.properties).not.toHaveProperty("resource_path");
    const picked = await session.ok<ReadResource>("read_resource", { path: RED, names: ["albedo_color:g", "metallic"] });
    expect(Object.keys(picked.properties)).toEqual(["albedo_color:g", "metallic"]);
    expect(picked.properties["albedo_color:g"]?.value).toBe(0);
    const limited = await session.ok<ReadResource>("read_resource", { path: RED, changed_only: false, limit: 3 });
    expect(Object.keys(limited.properties)).toHaveLength(3);
    expect(limited.truncated).toBe(true);
  });

  it("expands built-in sub-resources to the requested depth", async () => {
    const shallow = await session.ok<ReadResource>("read_resource", { path: NESTED, depth: 0 });
    expect(shallow.sub_resources).toEqual([]);
    const one = await session.ok<ReadResource>("read_resource", { path: NESTED });
    expect(one.sub_resources).toHaveLength(1);
    const material = one.sub_resources[0];
    expect(material).toMatchObject({ property: "material", class: "StandardMaterial3D", sub_resources_omitted: 1 });
    expect(material?.properties?.albedo_color?.value).toBe("Color(0, 0, 1, 1)");
    expect(material?.properties).not.toHaveProperty("resource_path");
    const deep = await session.ok<ReadResource>("read_resource", { path: NESTED, depth: 3 });
    const texture = deep.sub_resources[0]?.sub_resources?.[0];
    expect(texture).toMatchObject({ property: "albedo_texture", class: "GradientTexture2D" });
    expect(texture?.properties?.width?.value).toBe(32);
    const gradient = texture?.sub_resources?.[0];
    expect(gradient).toMatchObject({ property: "gradient", class: "Gradient" });
    expect(gradient?.properties?.colors?.value).toEqual(["Color(1, 1, 0, 1)", "Color(0, 1, 1, 1)"]);
    const viaFile = await session.ok<ReadResource>("read_resource", { path: USES_RED });
    expect(viaFile.sub_resources).toEqual([{ property: "material", class: "StandardMaterial3D", path: RED }]);
  });

  it("reads a custom Resource class with its script variables", async () => {
    const read = await session.ok<ReadResource>("read_resource", { path: LOOT });
    expect(read).toMatchObject({ type: "Resource", script: res("loot.gd"), script_class: "FixtureLoot" });
    expect(read.properties.title).toMatchObject({ value: "Gem", default: "Coin", changed: true });
    expect(read.properties.count).toMatchObject({ value: 3, changed: true });
    const all = await session.ok<ReadResource>("read_resource", { path: LOOT, changed_only: false });
    expect(all.properties.rarity).toMatchObject({ value: 0, hint: "enum" });
    expect(all.properties.elements).toMatchObject({ hint: "flags" });
  });

  it("reads imported assets and shaders, and shows unsaved changes of the loaded copy", async () => {
    const icon = await session.ok<ReadResource>("read_resource", { path: "res://icon.svg" });
    expect(icon).toMatchObject({ type: "CompressedTexture2D", imported: true });
    const shader = await session.ok<ReadResource>("read_resource", { path: FLAT, names: ["code"] });
    expect(shader.type).toBe("Shader");
    expect(String(shader.properties.code?.value)).toContain("shader_type spatial;");
    const edited = await session.ok<EditResource>("edit_resource", { path: RED, property: "metallic", value: 0.25, save: false });
    expect(edited.saved).toBe(false);
    const read = await session.ok<ReadResource>("read_resource", { path: RED });
    expect(read.unsaved).toBe(true);
    expect(read.properties.metallic?.value).toBe(0.25);
    expect(fileText(session, RED)).not.toContain("metallic");
    await session.ok("internal.undo", { history: "global" });
    expect((await session.ok<ReadResource>("read_resource", { path: RED })).unsaved).toBe(false);
  });

  it("refuses scenes, scripts, folders, missing files and paths outside the project", async () => {
    expect((await session.fail("read_resource", { path: USER_A })).hint).toContain("get_scene_tree");
    expect((await session.fail("read_resource", { path: res("loot.gd") })).hint).toContain("read_script");
    expect((await session.fail("read_resource", { path: "res://resource_fixture" })).code).toBe("invalid_params");
    const missing = await session.fail("read_resource", { path: res("rde.tres") });
    expect(missing.code).toBe("not_found");
    expect((missing.data as { suggestions: string[] }).suggestions).toContain(RED);
    expect((await session.fail("read_resource", { path: "res://data/latin1.txt" })).code).toBe("invalid_params");
    for (const bad of TRAVERSAL_PATHS) expect((await session.fail("read_resource", { path: bad })).code, bad).toBe("invalid_params");
    expect((await session.fail("read_resource", { path: RED, depth: 5 })).code).toBe("invalid_params");
  });
});

describe("create_resource", () => {
  let session: ToolSession;

  beforeAll(async () => {
    session = await startResourceSession();
  });

  afterAll(async () => {
    await session?.stop();
  });

  it("creates a .tres of an engine class with properties, adding the extension", async () => {
    const created = await session.ok<Created>("create_resource", {
      path: res("made/blue"),
      type: "StandardMaterial3D",
      properties: { albedo_color: "blue", roughness: 0.2, "albedo_color:a": 0.5 },
    });
    expect(created).toMatchObject({ path: res("made/blue.tres"), type: "StandardMaterial3D", created: true, overwritten: false });
    expect(created.uid).toMatch(/^uid:\/\//);
    const text = fileText(session, res("made/blue.tres"));
    expect(text).toContain('[gd_resource type="StandardMaterial3D"');
    expect(text).toContain("albedo_color = Color(0, 0, 1, 0.5)");
    expect(text).toContain("roughness = 0.2");
    const read = await session.ok<ReadResource>("read_resource", { path: res("made/blue.tres") });
    expect(read.uid).toBe(created.uid);
  });

  it("creates binary .res files and resources of project classes", async () => {
    const binary = await session.ok<Created>("create_resource", { path: res("made/curve.res"), type: "Curve", properties: { max_value: 4 } });
    expect(binary.type).toBe("Curve");
    expect(fileBytes(session, res("made/curve.res")).subarray(0, 4).toString("latin1")).toBe("RSRC");
    const loot = await session.ok<Created>("create_resource", { path: res("made/loot.tres"), type: "FixtureLoot", properties: { count: 9, rarity: "RARE", tags: ["x"] } });
    expect(loot.type).toBe("FixtureLoot");
    const read = await session.ok<ReadResource>("read_resource", { path: res("made/loot.tres") });
    expect(read).toMatchObject({ script_class: "FixtureLoot" });
    expect(read.properties.count?.value).toBe(9);
    expect(read.properties.rarity?.value).toBe(1);
  });

  it("refuses an existing file unless overwrite, and an overwrite reaches open scenes", async () => {
    await session.ok("open_scene", { path: USER_A });
    const exists = await refusedUnchanged(session, "create_resource", { path: RED, type: "StandardMaterial3D" }, [RED], "already_exists");
    expect(exists.hint).toContain("overwrite");
    const replaced = await session.ok<Created>("create_resource", { path: RED, type: "StandardMaterial3D", properties: { albedo_color: "yellow" }, overwrite: true });
    expect(replaced.overwritten).toBe(true);
    expect(await colorIn(session, USER_A, "Box", "material_override:albedo_color")).toBe("Color(1, 1, 0, 1)");
  });

  it("refuses classes that are not resources, abstract classes, unknown names and the classes of other tools", async () => {
    const files = [res("x.tres")];
    const node = await refusedUnchanged(session, "create_resource", { path: res("x.tres"), type: "Node3D" }, files, "invalid_params");
    expect(node.message).toContain("not a Resource class");
    const abstract = await refusedUnchanged(session, "create_resource", { path: res("x.tres"), type: "Shape3D" }, files, "invalid_params");
    expect(abstract.message).toContain("Shape3D");
    const unknown = await refusedUnchanged(session, "create_resource", { path: res("x.tres"), type: "StandardMaterial" }, files, "invalid_params");
    expect((unknown.data as { suggestions: string[] }).suggestions).toContain("StandardMaterial3D");
    expect((await refusedUnchanged(session, "create_resource", { path: res("x.tres"), type: "PackedScene" }, files)).hint).toContain("create_scene");
    expect((await refusedUnchanged(session, "create_resource", { path: res("x.tres"), type: "GDScript" }, files)).hint).toContain("create_script");
    expect((await refusedUnchanged(session, "create_resource", { path: res("x.tres"), type: "Shader" }, files)).hint).toContain("create_shader");
  });

  it("refuses bad paths, extensions and values without writing anything", async () => {
    const files = [res("y.tres"), res("y.png"), res("y.tscn")];
    expect((await refusedUnchanged(session, "create_resource", { path: res("y.png"), type: "Gradient" }, files)).message).toContain(".png");
    expect((await refusedUnchanged(session, "create_resource", { path: res("y.tscn"), type: "Gradient" }, files)).message).toContain("scene");
    expect((await refusedUnchanged(session, "create_resource", { path: res("y.gd"), type: "Gradient" }, files)).message).toContain("script");
    const value = await refusedUnchanged(session, "create_resource", { path: res("y.tres"), type: "Gradient", properties: { offsets: "soon" } }, files, "invalid_params");
    expect(value.message).toContain("offsets");
    const unknown = await refusedUnchanged(session, "create_resource", { path: res("y.tres"), type: "Gradient", properties: { colours: [] } }, files, "not_found");
    expect((unknown.data as { suggestions: string[] }).suggestions).toContain("colors");
    expect((await refusedUnchanged(session, "create_resource", { path: res("y.tres"), type: "Gradient", properties: { resource_path: "res://z.tres" } }, files)).code).toBe("invalid_params");
    expect((await session.fail("create_resource", { path: "res://resource_fixture", type: "Gradient" })).code).toBe("invalid_params");
    expect((await session.fail("create_resource", { path: "res://addons/godot_mcp_max/x.tres", type: "Gradient" })).code).toBe("invalid_params");
    for (const bad of TRAVERSAL_PATHS) expect((await session.fail("create_resource", { path: `${bad}.tres`, type: "Gradient" })).code, bad).toBe("invalid_params");
    expect(fs.existsSync(filePath(session, res("y.tres")))).toBe(false);
  });
});

describe("edit_resource", () => {
  let session: ToolSession;

  beforeAll(async () => {
    session = await startResourceSession();
  });

  afterAll(async () => {
    await session?.stop();
  });

  it("changes a material two open scenes share, as one undoable global step that saves the file", async () => {
    await session.ok("open_scene", { path: USER_A });
    await session.ok("open_scene", { path: USER_B });
    const scenesBefore = await session.ok<{ tabs: Array<{ path: string; unsaved: boolean }> }>("internal.scene_state");
    await resourceCycle<EditResource>(session, {
      path: RED,
      call: () => session.ok<EditResource>("edit_resource", { path: RED, property: "albedo_color", value: "#00ff00" }),
      live: async (result) => {
        expect(result).toMatchObject({
          path: RED,
          saved: true,
          used_by_open_scenes: [USER_A, USER_B],
          undo_action: "Set albedo_color on red.tres",
          changes: [{ property: "albedo_color", old_value: "Color(1, 0, 0, 1)", value: "Color(0, 1, 0, 1)", type: "Color" }],
        });
        expect(await colorIn(session, USER_A, "Box", "material_override:albedo_color")).toBe("Color(0, 1, 0, 1)");
        expect(await colorIn(session, USER_B, "Box", "material_override:albedo_color")).toBe("Color(0, 1, 0, 1)");
        const scenes = await session.ok<{ tabs: Array<{ path: string; unsaved: boolean }> }>("internal.scene_state");
        expect(scenes.tabs.map((t) => t.unsaved), "the scenes themselves are not changed").toEqual(scenesBefore.tabs.map((t) => t.unsaved));
      },
      disk: (text) => expect(text).toContain("albedo_color = Color(0, 1, 0, 1)"),
      undoneDisk: (text) => expect(text).toContain("albedo_color = Color(1, 0, 0, 1)"),
      restart: false,
    });
    expect(await colorIn(session, USER_B, "Box", "material_override:albedo_color")).toBe("Color(0, 1, 0, 1)");
    await session.ok("internal.undo", { history: "global" });
    expect(await colorIn(session, USER_A, "Box", "material_override:albedo_color")).toBe("Color(1, 0, 0, 1)");
    await session.ok("internal.redo", { history: "global" });
  });

  it("changes nested sub-resources and survives a fresh editor", async () => {
    await resourceCycle<EditResource>(session, {
      path: NESTED,
      call: () =>
        session.ok<EditResource>("edit_resource", {
          path: NESTED,
          properties: { "material:albedo_texture:gradient:colors": [[1, 0, 0, 1], "green"], "material:roughness": 0.3, size: [3, 1, 1] },
        }),
      live: (result) => {
        expect(result.changes.map((c) => c.property)).toEqual(["material:albedo_texture:gradient:colors", "material:roughness", "size"]);
        expect(result.changes[0]?.value).toEqual(["Color(1, 0, 0, 1)", "Color(0, 1, 0, 1)"]);
        expect(result.undo_action).toBe("Set 3 properties on nested.tres");
      },
      disk: (text) => {
        expect(text).toContain("colors = PackedColorArray(1, 0, 0, 1, 0, 1, 0, 1)");
        expect(text).toContain("size = Vector3(3, 1, 1)");
        expect(text.match(/\[sub_resource /g)).toHaveLength(3);
      },
    });
  });

  it("changes exported variables of many types on a custom Resource class", async () => {
    await resourceCycle<EditResource>(session, {
      path: LOOT,
      call: () =>
        session.ok<EditResource>("edit_resource", {
          path: LOOT,
          properties: {
            title: "Crown",
            count: 12,
            weight: 2.5,
            stackable: false,
            rarity: "EPIC",
            tint: "#ff8000",
            offset: [1, 2],
            spawn: "Vector3(1, 2, 3)",
            cell: [4, 5],
            bounds: [0, 0, 8, 8],
            tags: ["gold", "rare"],
            levels: [1, 2, 3],
            extra: { a: 1 },
            icon: "res://icon.svg",
            material: RED,
            target: "../Player",
            chance: 75,
            elements: 5,
            scene_file: USER_A,
            notes: "line one\nline two",
          },
        }),
      live: (result) => {
        const byName = Object.fromEntries(result.changes.map((c) => [c.property, c]));
        expect(byName.rarity?.value).toBe(2);
        expect(byName.tint?.value).toBe("Color(1, 0.5019608, 0, 1)");
        expect(byName.levels).toMatchObject({ value: [1, 2, 3], type: "Array[int]" });
        expect(byName.icon?.value).toMatchObject({ $resource: "res://icon.svg" });
        expect(byName.target?.value).toBe("../Player");
      },
      disk: (text) => {
        expect(text).toContain('title = "Crown"');
        expect(text).toContain("rarity = 2");
        expect(text).toContain('tags = PackedStringArray("gold", "rare")');
        expect(text).toContain("levels = Array[int]([1, 2, 3])");
        expect(text).toContain('notes = "line one\nline two"');
      },
    });
  });

  it("with save false keeps the change in the editor until the resource is saved", async () => {
    const before = fileBytes(session, RED);
    const edited = await session.ok<EditResource>("edit_resource", { path: RED, property: "roughness", value: 0.9, save: false });
    expect(edited.saved).toBe(false);
    expect(fileBytes(session, RED)).toEqual(before);
    expect((await resourceState(session, RED)).unsaved).toBe(true);
    await session.ok("internal.undo", { history: "global" });
    expect((await resourceState(session, RED)).unsaved).toBe(false);
    expect(fileBytes(session, RED)).toEqual(before);
  });

  it("reports values equal to the current ones without an undo step", async () => {
    const history = await globalHistory(session);
    const same = await session.ok<EditResource>("edit_resource", { path: LOOT, property: "count", value: 12 });
    expect(same).toMatchObject({ undo_action: null, saved: false, changes: [{ property: "count", unchanged: true }] });
    expect(await globalHistory(session)).toEqual(history);
  });

  it("refuses imported assets, scenes, scripts, shaders and paths through other files, leaving every file byte-identical", async () => {
    const icon = await refusedUnchanged(session, "edit_resource", { path: "res://icon.svg", property: "resource_name", value: "x" }, ["res://icon.svg", "res://icon.svg.import"], "invalid_params");
    expect(icon.message).toContain("imported");
    expect(icon.hint).toContain("import");
    expect((await refusedUnchanged(session, "edit_resource", { path: USER_A, property: "x", value: 1 }, [USER_A])).message).toContain("scene");
    expect((await refusedUnchanged(session, "edit_resource", { path: res("loot.gd"), property: "x", value: 1 }, [res("loot.gd")])).hint).toContain("edit_script");
    expect((await refusedUnchanged(session, "edit_resource", { path: FLAT, property: "code", value: "" }, [FLAT])).hint).toContain("edit_shader");
    const through = await refusedUnchanged(session, "edit_resource", { path: USES_RED, property: "material:albedo_color", value: "blue" }, [USES_RED, RED], "invalid_params");
    expect(through.data).toMatchObject({ resource: RED });
    expect(through.hint).toContain(RED);
  });

  it("is all or nothing: a bad value, an unknown or managed property changes nothing", async () => {
    const files = [LOOT, NESTED];
    const bad = await refusedUnchanged(session, "edit_resource", { path: LOOT, properties: { count: 1, weight: "heavy" } }, files, "invalid_params");
    expect(bad.message).toContain("weight");
    expect((await resourceState(session, LOOT)).properties).toMatchObject({ count: { value: 12 } });
    const unknown = await refusedUnchanged(session, "edit_resource", { path: LOOT, property: "counts", value: 1 }, files, "not_found");
    expect((unknown.data as { suggestions: string[] }).suggestions).toContain("count");
    expect((await refusedUnchanged(session, "edit_resource", { path: LOOT, property: "resource_path", value: "res://a.tres" }, files)).code).toBe("invalid_params");
    expect((await refusedUnchanged(session, "edit_resource", { path: LOOT, property: "script", value: null }, files)).code).toBe("invalid_params");
    expect((await refusedUnchanged(session, "edit_resource", { path: NESTED, property: "material:nope", value: 1 }, files)).code).toBe("not_found");
    expect((await refusedUnchanged(session, "edit_resource", { path: LOOT, property: "count" }, files)).message).toContain("value is required");
    expect((await refusedUnchanged(session, "edit_resource", { path: LOOT, property: "count", value: 1, properties: { count: 2 } }, files)).code).toBe("invalid_params");
    expect((await refusedUnchanged(session, "edit_resource", { path: LOOT, properties: {} }, files)).code).toBe("invalid_params");
    expect((await session.fail("edit_resource", { path: res("none.tres"), property: "a", value: 1 })).code).toBe("not_found");
    expect((await session.fail("edit_resource", { path: "res://addons/godot_mcp_max/plugin.cfg", property: "a", value: 1 })).code).toBe("invalid_params");
    for (const bad of TRAVERSAL_PATHS) expect((await session.fail("edit_resource", { path: bad, property: "a", value: 1 })).code, bad).toBe("invalid_params");
  });
});

describe("get_resource_preview in a headless editor", () => {
  let session: ToolSession;

  beforeAll(async () => {
    session = await startResourceSession();
  });

  afterAll(async () => {
    await session?.stop();
  });

  it("is headless_editor, and missing files are not_found", async () => {
    const err = await session.fail("get_resource_preview", { path: RED });
    expect(err.code).toBe("headless_editor");
    expect((await session.fail("get_resource_preview", { path: res("none.tres") })).code).toBe("not_found");
    expect((await session.fail("get_resource_preview", { path: RED, size: 2000 })).code).toBe("invalid_params");
  });
});
