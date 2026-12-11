import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { ToolSession } from "../helpers/project-tools.js";
import { copyPath, dump, editCycle, node, nodeBlock, NODE_ERRORS, rejected, reopenClean, startNodeSession, type EditFields } from "../helpers/node-tools.js";

const COPIES = {
  "values.tscn": "node_fixture/props.tscn",
  "indexed.tscn": "node_fixture/props.tscn",
  "read.tscn": "node_fixture/props.tscn",
  "resources.tscn": "node_fixture/props.tscn",
  "anchors.tscn": "node_fixture/props.tscn",
};

let session: ToolSession;
beforeAll(async () => {
  session = await startNodeSession(COPIES);
});
afterAll(async () => {
  await session?.stop(NODE_ERRORS);
});

type Result = EditFields & Record<string, unknown>;
type Change = { property: string; old_value: unknown; old_type: string; value: unknown; type: string; unchanged?: boolean };
const call = (method: string, params: Record<string, unknown>) => (): Promise<Result> => session.ok<Result>(method, params);
const changes = (result: Result): Change[] => result.changes as Change[];

describe("update_property", () => {
  const scene = copyPath("values.tscn");

  it("sets values of every kind the parser reads, all in one undo step", async () => {
    await editCycle(session, {
      scene,
      call: call("update_property", {
        path: "Sprite",
        properties: {
          visible: false,
          z_index: 3,
          rotation: 0.5,
          editor_description: "the sprite",
          position: [7, 8],
          modulate: "#ff000080",
          region_enabled: true,
          region_rect: "Rect2(1, 2, 3, 4)",
          texture_filter: "Nearest",
          offset: { x: 2, y: -2 },
          frame_coords: [0, 0],
          texture: null,
        },
      }),
      live: (result, after) => {
        expect(result.undo_action).toBe("Set 11 properties on Sprite");
        const byName = Object.fromEntries(changes(result).map((c) => [c.property, c]));
        expect(byName.visible).toEqual({ property: "visible", old_value: true, old_type: "bool", value: false, type: "bool" });
        expect(byName.position).toMatchObject({ old_value: "Vector2(5, 6)", value: "Vector2(7, 8)", type: "Vector2" });
        expect(byName.texture).toMatchObject({ old_type: "CompressedTexture2D", value: null });
        expect(byName.frame_coords).toMatchObject({ unchanged: true, type: "Vector2i" });
        expect(byName.editor_description).toMatchObject({ value: "the sprite", type: "String" });
        expect(node(after, "Sprite").properties).toMatchObject({
          visible: false,
          z_index: 3,
          rotation: 0.5,
          position: "Vector2(7, 8)",
          modulate: expect.stringMatching(/^Color\(1, 0, 0, 0\.50/),
          region_rect: "Rect2(1, 2, 3, 4)",
          texture_filter: 1,
          offset: "Vector2(2, -2)",
          texture: null,
        });
      },
      disk: (text) => {
        const block = nodeBlock(text, "Sprite", ".");
        expect(block).toContain("visible = false");
        expect(block).toContain("position = Vector2(7, 8)");
        expect(block).toContain("region_rect = Rect2(1, 2, 3, 4)");
        expect(block).toContain("texture_filter = 1");
        expect(block).not.toContain("texture = ");
      },
    });
  });

  it("sets NodePaths, StringNames, packed arrays, AABBs, script enums, flags, arrays and dictionaries", async () => {
    await editCycle(session, {
      scene,
      call: call("update_property", {
        path: "Data",
        properties: {
          target_path: "../Sprite",
          targets: ["../Line", "../Timer"],
          mode: "chase",
          elements: ["Fire", "Earth"],
          settings: { level: 3, name: "x" },
          speed: "7.5",
        },
      }),
      live: (_result, after) => {
        expect(node(after, "Data").properties).toMatchObject({
          target_path: "../Sprite",
          targets: ["../Line", "../Timer"],
          mode: 2,
          elements: 5,
          settings: { level: 3, name: "x" },
          speed: 7.5,
        });
      },
      disk: (text) => {
        const block = nodeBlock(text, "Data", ".");
        expect(block).toContain('target_path = NodePath("../Sprite")');
        expect(block).toContain("mode = 2");
        expect(block).toContain("elements = 5");
      },
      restart: false,
    });
    await editCycle(session, {
      scene,
      call: call("update_property", { path: "Line", properties: { points: [[1, 1], [2, 2], [3, 3]], width: 4, default_color: "blue" } }),
      live: (result, after) => {
        expect(changes(result)[0]).toMatchObject({ type: "PackedVector2Array" });
        expect(node(after, "Line").properties.points).toEqual(["Vector2(1, 1)", "Vector2(2, 2)", "Vector2(3, 3)"]);
      },
      restart: false,
    });
    await editCycle(session, {
      scene,
      call: call("update_property", { path: "UI/Panel", properties: { theme_type_variation: "Flat", pivot_offset: [3, 4] } }),
      live: (result) => expect(changes(result).map((c) => c.type)).toEqual(["StringName", "Vector2"]),
      restart: false,
    });
    await editCycle(session, {
      scene,
      call: call("update_property", { path: "Body/Mesh", property: "custom_aabb", value: "AABB(0, 0, 0, 1, 2, 3)" }),
      live: (result) => expect(changes(result)[0]).toMatchObject({ value: "AABB(0, 0, 0, 1, 2, 3)", type: "AABB" }),
      disk: (text) => expect(nodeBlock(text, "Mesh", "Body")).toContain("custom_aabb = AABB(0, 0, 0, 1, 2, 3)"),
    });
  });

  it("reports values equal to the current ones as unchanged without an undo step", async () => {
    await session.ok("open_scene", { path: scene });
    const before = await dump(session);
    const same = await session.ok<Result>("update_property", { path: "Timer", properties: { wait_time: 1, one_shot: false } });
    expect(same.undo_action).toBeNull();
    expect(changes(same).every((c) => c.unchanged)).toBe(true);
    expect((await dump(session)).history).toEqual(before.history);
    const one = await session.ok<Result>("update_property", { path: "Timer", properties: { wait_time: 1, one_shot: true } });
    expect(one.undo_action).toBe("Set one_shot on Timer");
    expect(changes(one).map((c) => Boolean(c.unchanged))).toEqual([true, false]);
  });

  it("refuses unknown, read-only and wrongly typed properties without changing anything", async () => {
    await session.ok("open_scene", { path: scene });
    const unknown = await rejected(session, "update_property", { path: "Sprite", property: "postion", value: [1, 2] }, "not_found");
    expect(unknown.data?.suggestions).toContain("position");
    const sub = await rejected(session, "update_property", { path: "Sprite", property: "position:q", value: 1 }, "not_found");
    expect(sub.data?.suggestions).toEqual(["x", "y"]);
    await rejected(session, "update_property", { path: "Sprite", property: "name", value: "X" }, "invalid_params");
    await rejected(session, "update_property", { path: "Sprite", property: "owner", value: null }, "invalid_params");
    await rejected(session, "update_property", { path: "Sprite", property: "global_transform", value: "Transform2D(1, 0, 0, 1, 0, 0)" }, "invalid_params");
    await rejected(session, "update_property", { path: "Sprite", property: "position", value: "left" }, "invalid_params");
    await rejected(session, "update_property", { path: "Sprite", property: "texture_filter", value: "Blurry" }, "invalid_params");
    await rejected(session, "update_property", { path: "Data", property: "mode", value: "flee" }, "invalid_params");
    await rejected(session, "update_property", { path: "Sprite", property: "texture", value: "res://missing.png" }, "invalid_params");
    await rejected(session, "update_property", { path: "Body/Mesh", property: "mesh:size", value: [1, 1, 1] }, "invalid_params");
    // All entries are checked before any is applied.
    await rejected(session, "update_property", { path: "Sprite", properties: { visible: false, nope: 1 } }, "not_found");
    await rejected(session, "update_property", { path: "Sprite", property: "visible" }, "invalid_params");
    await rejected(session, "update_property", { path: "Sprite", property: "visible", value: true, properties: { z_index: 1 } }, "invalid_params");
    await rejected(session, "update_property", { path: "Sprite", properties: {} }, "invalid_params");
    await rejected(session, "update_property", { path: "Nope", property: "visible", value: true }, "not_found");
  });
});

describe("update_property with indexed paths", () => {
  const scene = copyPath("indexed.tscn");

  it("sets vector components and colour channels", async () => {
    await editCycle(session, {
      scene,
      call: call("update_property", { path: "Sprite", properties: { "position:x": 50, "modulate:a": 0.25 } }),
      live: (result, after) => {
        expect(changes(result)).toEqual([
          { property: "position:x", old_value: 5, old_type: "float", value: 50, type: "float" },
          { property: "modulate:a", old_value: 1, old_type: "float", value: 0.25, type: "float" },
        ]);
        expect(node(after, "Sprite").properties).toMatchObject({ position: "Vector2(50, 6)", modulate: "Color(1, 1, 1, 0.25)" });
      },
      disk: (text) => expect(nodeBlock(text, "Sprite", ".")).toContain("position = Vector2(50, 6)"),
      restart: false,
    });
  });

  it("edits a built-in resource in place, with undo", async () => {
    await editCycle(session, {
      scene,
      call: call("update_property", { path: "Body/Shape", property: "shape:size", value: [4, 5, 6] }),
      live: (result, after) => {
        expect(changes(result)[0]).toMatchObject({ property: "shape:size", old_value: "Vector3(2, 2, 2)", value: "Vector3(4, 5, 6)" });
        expect(node(after, "Body/Shape").properties.shape).toMatchObject({ $builtin: "BoxShape3D", properties: { size: "Vector3(4, 5, 6)" } });
      },
      disk: (text) => expect(text).toMatch(/\[sub_resource type="BoxShape3D" id="[^"]+"\]\nsize = Vector3\(4, 5, 6\)/),
    });
  });

  it("sets a resource by path and an enum by name", async () => {
    await editCycle(session, {
      scene,
      call: call("update_property", { path: "Body/Mesh", properties: { mesh: "res://node_fixture/box_mesh.tres", cast_shadow: "Shadows Only" } }),
      live: (_result, after) => {
        expect(node(after, "Body/Mesh").properties).toMatchObject({ mesh: { $file: "res://node_fixture/box_mesh.tres" }, cast_shadow: 3 });
      },
      disk: (text) => {
        expect(text).toMatch(/\[ext_resource type="BoxMesh"[^\]]*path="res:\/\/node_fixture\/box_mesh\.tres"/);
        expect(nodeBlock(text, "Mesh", "Body")).toContain("cast_shadow = 3");
      },
    });
    // A resource file is not edited through a node: that would change every scene using it.
    const err = await rejected(session, "update_property", { path: "Body/Mesh", property: "mesh:size", value: [1, 1, 1] }, "invalid_params");
    expect(err.message).toContain("box_mesh.tres");
  });
});

describe("get_node_properties", () => {
  const scene = copyPath("read.tscn");

  it("lists changed properties by default and everything with changed_only false", async () => {
    await session.ok("open_scene", { path: scene });
    const changed = await session.ok<{ properties: Record<string, Record<string, unknown>>; total: number; truncated: boolean; type: string }>("get_node_properties", { path: "Sprite" });
    expect(changed.type).toBe("Sprite2D");
    expect(Object.keys(changed.properties).sort()).toEqual(["position", "texture"]);
    expect(changed.properties.position).toMatchObject({ value: "Vector2(5, 6)", type: "Vector2", default: "Vector2(0, 0)", changed: true, category: "Node2D" });
    expect(changed.properties.texture).toMatchObject({ value: { $resource: "res://icon.svg" }, changed: true, category: "Sprite2D" });
    const all = await session.ok<{ properties: Record<string, Record<string, unknown>>; total: number; truncated: boolean }>("get_node_properties", { path: "Sprite", changed_only: false });
    expect(all.total).toBeGreaterThan(30);
    expect(all.properties.visible).toMatchObject({ value: true, default: true, changed: false, category: "CanvasItem" });
    expect(all.properties.texture_filter).toMatchObject({ options: expect.arrayContaining(["Inherit", "Nearest"]), hint: "enum" });
    expect(all.properties).not.toHaveProperty("global_position");
  });

  it("reads script exports under the script category, with enum and flag options", async () => {
    const result = await session.ok<{ script: string; properties: Record<string, Record<string, unknown>>; total: number }>("get_node_properties", {
      path: "Data",
      category: "script",
      changed_only: false,
    });
    expect(result.script).toBe("res://node_fixture/receiver.gd");
    expect(Object.keys(result.properties)).toEqual(["speed", "target_path", "targets", "mode", "elements", "settings", "stats"]);
    expect(result.properties.speed).toMatchObject({ value: 2.5, default: 2.5, changed: false, category: "script" });
    expect(result.properties.mode).toMatchObject({ options: ["Idle", "Patrol", "Chase"] });
    expect(result.properties.elements).toMatchObject({ options: ["Fire", "Water", "Earth"] });
  });

  it("reads named, indexed and hidden properties, and limits", async () => {
    const named = await session.ok<{ properties: Record<string, Record<string, unknown>> }>("get_node_properties", {
      path: "Sprite",
      names: ["position:x", "global_position", "visible"],
    });
    expect(named.properties["position:x"]).toMatchObject({ value: 5, type: "float" });
    expect(named.properties.global_position).toMatchObject({ value: "Vector2(5, 6)" });
    expect(named.properties.visible).toMatchObject({ value: true });
    const limited = await session.ok<{ properties: Record<string, unknown>; total: number; truncated: boolean }>("get_node_properties", {
      path: "Sprite",
      changed_only: false,
      limit: 3,
    });
    expect(Object.keys(limited.properties)).toHaveLength(3);
    expect(limited.truncated).toBe(true);
    const node2d = await session.ok<{ properties: Record<string, Record<string, unknown>> }>("get_node_properties", { path: "Sprite", category: "Node2D", changed_only: false });
    expect(Object.values(node2d.properties).every((p) => p.category === "Node2D")).toBe(true);
    const bad = await session.fail("get_node_properties", { path: "Sprite", category: "Node3D" });
    expect(bad.code).toBe("invalid_params");
    expect(bad.data?.categories).toEqual(expect.arrayContaining(["Node2D", "CanvasItem", "Sprite2D"]));
    expect((await session.fail("get_node_properties", { path: "Sprite", names: ["postion"] })).code).toBe("not_found");
    expect((await session.fail("get_node_properties", { path: "Sprite", limit: 0 })).code).toBe("invalid_params");
  });
});

describe("add_resource", () => {
  const scene = copyPath("resources.tscn");

  it("puts a new shape on a CollisionShape3D, replacing the old one", async () => {
    await editCycle(session, {
      scene,
      call: call("add_resource", { path: "Body/Shape", property: "shape", type: "SphereShape3D", properties: { radius: 1.5 } }),
      live: (result, after) => {
        expect(result).toMatchObject({ path: "Body/Shape", property: "shape", resource: { class: "SphereShape3D" }, replaced: true, undo_action: "Add SphereShape3D to Body/Shape:shape" });
        expect(node(after, "Body/Shape").properties.shape).toMatchObject({ $builtin: "SphereShape3D", properties: { radius: 1.5 } });
      },
      disk: (text) => {
        expect(text).toMatch(/\[sub_resource type="SphereShape3D" id="[^"]+"\]\nradius = 1\.5/);
        expect(text).not.toContain("BoxShape3D");
      },
    });
  });

  it("puts a mesh on a MeshInstance3D, then a material on the mesh and an override", async () => {
    await editCycle(session, {
      scene,
      call: call("add_resource", { path: "Body/Mesh", property: "mesh", type: "BoxMesh", properties: { size: [2, 3, 4] } }),
      live: (result) => expect(result).toMatchObject({ resource: { class: "BoxMesh" }, replaced: false }),
      restart: false,
    });
    await editCycle(session, {
      scene,
      call: call("add_resource", { path: "Body/Mesh", property: "mesh:material", type: "StandardMaterial3D", properties: { albedo_color: "yellow" } }),
      live: (result, after) => {
        expect(result).toMatchObject({ property: "mesh:material", resource: { class: "StandardMaterial3D" } });
        const mesh = node(after, "Body/Mesh").properties.mesh as { properties: Record<string, unknown> };
        expect(mesh.properties.material).toMatchObject({ $builtin: "StandardMaterial3D", properties: { albedo_color: "Color(1, 1, 0, 1)" } });
      },
      restart: false,
    });
    await editCycle(session, {
      scene,
      call: call("add_resource", { path: "Body/Mesh", property: "material_override", resource: "res://node_fixture/red.tres" }),
      live: (result) => expect(result).toMatchObject({ resource: { class: "StandardMaterial3D", path: "res://node_fixture/red.tres" }, replaced: false }),
      disk: (text) => {
        expect(text).toMatch(/\[sub_resource type="BoxMesh"/);
        expect(nodeBlock(text, "Mesh", "Body")).toMatch(/material_override = ExtResource\(/);
      },
    });
    await editCycle(session, {
      scene,
      call: call("update_property", { path: "Body/Mesh", property: "mesh:material:albedo_color", value: "green" }),
      restart: false,
    });
  });

  it("assigns a script resource class and refuses classes that do not fit", async () => {
    await session.ok("open_scene", { path: scene });
    const added = await session.ok<Result>("add_resource", { path: "Data", property: "stats", type: "FixtureStats", properties: { hp: 9 } });
    expect(added).toMatchObject({ resource: { class: "Resource" } });
    const loaded = await session.ok<Result>("add_resource", { path: "Data", property: "stats", resource: "res://node_fixture/stats.tres" });
    expect(loaded).toMatchObject({ replaced: true, resource: { path: "res://node_fixture/stats.tres" } });
    const wrong = await rejected(session, "add_resource", { path: "Body/Shape", property: "shape", type: "StandardMaterial3D" }, "invalid_params");
    expect(wrong.data?.compatible).toEqual(expect.arrayContaining(["BoxShape3D", "SphereShape3D"]));
    await rejected(session, "add_resource", { path: "Body/Shape", property: "shape", type: "Shape3D" }, "invalid_params");
    await rejected(session, "add_resource", { path: "Body/Shape", property: "shape", type: "Nope" }, "invalid_params");
    await rejected(session, "add_resource", { path: "Body/Shape", property: "shape", type: "Node" }, "invalid_params");
    await rejected(session, "add_resource", { path: "Body/Shape", property: "shape", resource: "res://node_fixture/red.tres" }, "invalid_params");
    await rejected(session, "add_resource", { path: "Body/Shape", property: "visible", type: "BoxShape3D" }, "invalid_params");
    await rejected(session, "add_resource", { path: "Body/Shape", property: "shape", type: "BoxShape3D", properties: { radius: 1 } }, "not_found");
    await rejected(session, "add_resource", { path: "Body/Shape", property: "shape", type: "BoxShape3D", resource: "res://node_fixture/red.tres" }, "invalid_params");
    await rejected(session, "add_resource", { path: "Body/Shape", property: "shape" }, "invalid_params");
    await rejected(session, "add_resource", { path: "Body/Mesh", property: "mesh", resource: "res://missing.tres" }, "invalid_params");
  });
});

describe("set_anchor_preset", () => {
  const scene = copyPath("anchors.tscn");
  const ANCHORS: Record<string, [number, number, number, number]> = {
    top_left: [0, 0, 0, 0],
    top_right: [1, 0, 1, 0],
    bottom_left: [0, 1, 0, 1],
    bottom_right: [1, 1, 1, 1],
    center_left: [0, 0.5, 0, 0.5],
    center_top: [0.5, 0, 0.5, 0],
    center_right: [1, 0.5, 1, 0.5],
    center_bottom: [0.5, 1, 0.5, 1],
    center: [0.5, 0.5, 0.5, 0.5],
    left_wide: [0, 0, 0, 1],
    top_wide: [0, 0, 1, 0],
    right_wide: [1, 0, 1, 1],
    bottom_wide: [0, 1, 1, 1],
    vcenter_wide: [0.5, 0, 0.5, 1],
    hcenter_wide: [0, 0.5, 1, 0.5],
    full_rect: [0, 0, 1, 1],
  };

  it("applies full_rect with a margin, saved with the anchors layout mode", async () => {
    await editCycle(session, {
      scene,
      call: call("set_anchor_preset", { path: "UI/Panel", preset: "full_rect", margin: 8 }),
      live: (result, after) => {
        expect(result).toMatchObject({
          preset: "full_rect",
          anchors: { left: 0, top: 0, right: 1, bottom: 1 },
          offsets: { left: 8, top: 8, right: -8, bottom: -8 },
          undo_action: "Set anchor preset full_rect on UI/Panel",
        });
        expect(node(after, "UI/Panel").properties).toMatchObject({ layout_mode: 1, anchors_preset: 15 });
      },
      disk: (text) => {
        const block = nodeBlock(text, "Panel", "UI");
        expect(block).toContain("layout_mode = 1");
        expect(block).toContain("anchors_preset = 15");
        expect(block).toContain("anchor_right = 1.0");
        expect(block).toContain("offset_left = 8.0");
        expect(block).toContain("grow_horizontal = 2");
      },
    });
  });

  it("applies every preset with the anchors Godot defines for it", async () => {
    await session.ok("open_scene", { path: scene });
    await session.ok("add_node", { parent: "UI", type: "Panel", name: "Card", properties: { size: [40, 20] } });
    // The parent UI is 400 x 300.
    let size = { w: 40, h: 20 };
    for (const [preset, anchors] of Object.entries(ANCHORS)) {
      await editCycle(session, {
        scene,
        call: call("set_anchor_preset", { path: "UI/Card", preset, resize_mode: "keep_size" }),
        live: (result) => {
          const [left, top, right, bottom] = anchors;
          expect(result.anchors, preset).toEqual({ left, top, right, bottom });
          const o = result.offsets as { left: number; top: number; right: number; bottom: number };
          const now = { w: o.right - o.left + (right - left) * 400, h: o.bottom - o.top + (bottom - top) * 300 };
          // A stretched axis fills the parent; the other keeps its size.
          if (left === right) expect(now.w, preset).toBe(size.w);
          else expect(now.w, preset).toBe(400);
          if (top === bottom) expect(now.h, preset).toBe(size.h);
          else expect(now.h, preset).toBe(300);
          size = now;
        },
        restart: false,
      });
    }
    await session.ok("update_property", { path: "UI/Card", property: "size", value: [40, 20] });
    const center = await session.ok<Result>("set_anchor_preset", { path: "UI/Card", preset: "center", resize_mode: "keep_size" });
    expect(center.offsets).toEqual({ left: -20, top: -10, right: 20, bottom: 10 });
  });

  // Every preset with every resize mode, from a fixed rectangle (each call
  // undone) and chained (each preset applied to the result of the one
  // before, so wide presets start from a stretched axis). The expected
  // rectangle is the layout menu's: a stretched axis fills the parent less
  // the margin; a point axis keeps the size the control had before the call
  // when the mode keeps it, else takes the minimum size (0 for a Panel).
  for (const chained of [false, true]) {
    it(`gives every preset with every resize mode the expected rectangle, live and after undo and redo (${chained ? "chained" : "from a fixed rectangle"})`, async () => {
      await reopenClean(session, scene);
      await session.ok("add_node", { parent: "UI", type: "Panel", name: "Grid", properties: { position: [30, 40], size: [40, 20] } });
      // The parent UI is 400 x 300.
      const W = 400;
      const H = 300;
      const MARGIN = 6;
      type Props = Record<string, number>;
      const rectOf = (p: Props): number[] => [
        p.anchor_left! * W + p.offset_left!,
        p.anchor_top! * H + p.offset_top!,
        p.anchor_right! * W + p.offset_right!,
        p.anchor_bottom! * H + p.offset_bottom!,
      ];
      const axis = (start: number, end: number, parent: number, keep: boolean, length: number): [number, number] => {
        if (start !== end) return [MARGIN, parent - MARGIN];
        const size = keep ? length : 0;
        if (start === 0) return [MARGIN, MARGIN + size];
        if (start === 1) return [parent - MARGIN - size, parent - MARGIN];
        return [parent / 2 - size / 2, parent / 2 + size / 2];
      };
      const failures: string[] = [];
      for (const mode of ["minsize", "keep_width", "keep_height", "keep_size"]) {
        for (const [preset, [left, top, right, bottom]] of Object.entries(ANCHORS)) {
          const before = await dump(session);
          const [bx0, by0, bx1, by1] = rectOf(node(before, "UI/Grid").properties as Props) as [number, number, number, number];
          const result = await session.ok<Result>("set_anchor_preset", { path: "UI/Grid", preset, resize_mode: mode, margin: MARGIN });
          const keepX = mode === "keep_width" || mode === "keep_size";
          const keepY = mode === "keep_height" || mode === "keep_size";
          const [x0, x1] = axis(left, right, W, keepX, bx1 - bx0);
          const [y0, y1] = axis(top, bottom, H, keepY, by1 - by0);
          const expected = JSON.stringify([x0, y0, x1, y1]);
          const live = await dump(session);
          const got = JSON.stringify(rectOf(node(live, "UI/Grid").properties as Props));
          if (got !== expected) failures.push(`${preset}/${mode} live: ${got} != ${expected}`);
          expect(result.anchors, `${preset}/${mode}`).toEqual({ left, top, right, bottom });
          expect(live.history.current_action, "one undo step").toBe(result.undo_action);
          expect(live.history.current_index, "one undo step").toBe(before.history.current_index + 1);
          await session.ok("internal.undo");
          expect((await dump(session)).nodes, `${preset}/${mode}: undo restores the control`).toEqual(before.nodes);
          await session.ok("internal.redo");
          const redone = JSON.stringify(rectOf(node(await dump(session), "UI/Grid").properties as Props));
          if (redone !== expected) failures.push(`${preset}/${mode} redo: ${redone} != ${expected}`);
          if (!chained) await session.ok("internal.undo");
        }
      }
      expect(failures).toEqual([]);
    });
  }

  it("refuses nodes that are not Controls and Controls inside a Container", async () => {
    await session.ok("open_scene", { path: scene });
    const container = await rejected(session, "set_anchor_preset", { path: "UI/Box/Item", preset: "center" }, "invalid_params");
    expect(container.message).toContain("VBoxContainer");
    await rejected(session, "set_anchor_preset", { path: "Sprite", preset: "center" }, "invalid_params");
    await rejected(session, "set_anchor_preset", { path: "UI/Panel", preset: "middle" }, "invalid_params");
    await rejected(session, "set_anchor_preset", { path: "UI/Panel", preset: "center", resize_mode: "grow" }, "invalid_params");
    await rejected(session, "set_anchor_preset", { path: "UI/Panel" }, "invalid_params");
  });
});
