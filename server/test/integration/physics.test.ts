// The physics tools in the editor: setup_collision, set_physics_layers,
// get_physics_layers, add_raycast, setup_physics_body, get_collision_info.
// Runtime behaviour of what they make is in physics-runtime.test.ts.
import fs from "node:fs";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { dump, editCycle, node, nodeBlock, rejected, reopenClean } from "../helpers/node-tools.js";
import { ToolSession } from "../helpers/project-tools.js";
import { WORLD_2D, WORLD_3D, addPhysicsFixture, expectClose, nums, physicsCopy, type SystemsEdit } from "../helpers/systems-tools.js";

type Props = Record<string, unknown>;
const builtin = (value: unknown): { $builtin: string; properties: Props } => value as { $builtin: string; properties: Props };

interface CollisionResult extends SystemsEdit {
  path: string;
  shape: Props & { class: string };
  fitted_to?: { path: string; class: string; size: string };
  created: boolean;
  replaced: boolean;
  body: string;
  default_size?: boolean;
}

interface LayerNode {
  path: string;
  layer?: number[];
  layer_names?: string[];
  mask?: number[];
  mask_names?: string[];
  changed: boolean;
}

interface LayersResult extends SystemsEdit {
  nodes: LayerNode[];
  names_changed?: Record<string, Array<{ layer: number; old_name: string; name: string }>>;
}

interface LayerEntry {
  layer: number;
  name: string;
  on?: string[];
  scanned_by?: string[];
}

interface LayerReport {
  "2d"?: LayerEntry[];
  "3d"?: LayerEntry[];
  "2d_navigation"?: LayerEntry[];
  "3d_navigation"?: LayerEntry[];
  avoidance?: LayerEntry[];
  problems: Array<{ kind: string; layer: number; problem: string }>;
}

interface BodyResult extends SystemsEdit {
  path: string;
  class: string;
  converted_from?: string;
  kept?: { name: string; children: number; groups: string[]; script: boolean | null; properties: string[]; connections_from: number; connections_to: number };
  not_kept?: Array<Record<string, unknown>>;
}

interface WrapResult extends BodyResult {
  wrapped: { visual: string; class: string; kept: { script: string | null; metadata: number; children: number; connections: number; transform: string } };
  body: { transform: string; groups: string[]; unique_name: boolean };
  collision: { path: string; shape: Props & { class: string }; fitted_to?: { path: string; class: string; size: string }; default_size?: boolean } | null;
  updated_references: Array<{ node: string; property: string }>;
  stale_references: Array<{ node: string; property: string }>;
}

interface AnimationInfo {
  tracks: Array<{ index: number; path: string }>;
}

interface CollisionInfo {
  nodes: Array<{ path: string; class: string; layer?: number[]; mask?: number[]; shapes: Array<Props>; warnings: string[] | null }>;
  pairs?: Array<{ a: string; b: string; a_detects_b: boolean; b_detects_a: boolean }>;
  problems: Array<{ path: string; problem: string }>;
}

describe("physics tools in the editor", () => {
  let session: ToolSession;

  beforeAll(async () => {
    session = await ToolSession.start((dir) =>
      addPhysicsFixture(dir, {
        "fit.tscn": "world3d",
        "poly.tscn": "world2d",
        "replace.tscn": "world3d",
        "layers.tscn": "world3d",
        "ray.tscn": "world3d",
        "body.tscn": "world3d",
        "convert.tscn": "world3d",
        "wrap.tscn": "wrap3d",
        "wrap2.tscn": "wrap2d",
        "wrap2b.tscn": "wrap2d",
        "wrapped.tscn": "wrap3d",
      }),
    );
  });

  afterAll(async () => {
    await session?.stop();
  });

  describe("setup_collision", () => {
    it("fits a box to a scaled, offset mesh as one undo step that survives save and a fresh editor", async () => {
      await editCycle<CollisionResult>(session, {
        scene: physicsCopy("fit.tscn"),
        call: () => session.ok<CollisionResult>("setup_collision", { path: "Crate" }),
        live: (result, after) => {
          expect(result).toMatchObject({
            path: "Crate/CollisionShape3D",
            shape: { class: "BoxShape3D", size: "Vector3(2, 1, 0.5)" },
            fitted_to: { path: "Crate/Mesh", class: "MeshInstance3D", size: "Vector3(2, 1, 0.5)" },
            created: true,
            replaced: false,
            body: "Crate",
            warnings: [],
            undo_action: "Add collision shape to Crate",
          });
          const shape = node(after, "Crate/CollisionShape3D");
          expect(shape.class).toBe("CollisionShape3D");
          expect(shape.owner).toBe(".");
          expect(builtin(shape.properties.shape).properties.size).toBe("Vector3(2, 1, 0.5)");
          // The offset goes to the shape node, the scale into the size.
          expectClose(nums(shape.properties.transform).slice(9), [0, 0.5, 0]);
          expectClose(nums(shape.properties.transform).slice(0, 9), [1, 0, 0, 0, 1, 0, 0, 0, 1]);
        },
        disk: (text) => {
          expect(nodeBlock(text, "CollisionShape3D", "Crate")).toMatch(/shape = SubResource\("BoxShape3D_\w+"\)/);
        },
      });
    });

    it("measures every supported visual, with its scale, offset and rotation", async () => {
      const cases: Array<{ scene: string; args: Props; shape: Props; position?: number[] }> = [
        { scene: WORLD_3D, args: { path: "Floor" }, shape: { class: "BoxShape3D", size: "Vector3(10, 0.2, 10)" }, position: [0, 0, 0] },
        { scene: WORLD_3D, args: { path: "WallBody", fit_to: "Wall" }, shape: { class: "BoxShape3D", size: "Vector3(1, 2, 4)" }, position: [-4, 1, 0] },
        { scene: WORLD_3D, args: { path: "Orb", shape: "sphere" }, shape: { class: "SphereShape3D", radius: 0.75 } },
        { scene: WORLD_3D, args: { path: "Crate", shape: "capsule" }, shape: { class: "CapsuleShape3D", radius: 1, height: 2 } },
        { scene: WORLD_3D, args: { path: "Crate", shape: "cylinder" }, shape: { class: "CylinderShape3D", radius: 1, height: 1 } },
        { scene: WORLD_3D, args: { path: "TileBody" }, shape: { class: "BoxShape3D", size: "Vector3(2.5, 0.5, 0.5)" }, position: [1, 0, 0] },
        { scene: WORLD_2D, args: { path: "Ground" }, shape: { class: "RectangleShape2D", size: "Vector2(200, 20)" } },
        { scene: WORLD_2D, args: { path: "Ball" }, shape: { class: "RectangleShape2D", size: "Vector2(32, 16)" } },
        { scene: WORLD_2D, args: { path: "Ball", shape: "circle" }, shape: { class: "CircleShape2D", radius: 16 } },
        { scene: WORLD_2D, args: { path: "Runner", shape: "capsule" }, shape: { class: "CapsuleShape2D", radius: 12, height: 40 } },
        { scene: WORLD_2D, args: { path: "Panel" }, shape: { class: "RectangleShape2D", size: "Vector2(30, 12)" } },
        { scene: WORLD_2D, args: { path: "Block" }, shape: { class: "RectangleShape2D", size: "Vector2(30, 10)" } },
      ];
      for (const c of cases) {
        await session.ok("open_scene", { path: c.scene });
        const result = await session.ok<CollisionResult>("setup_collision", c.args);
        expect(result.shape, JSON.stringify(c.args)).toMatchObject(c.shape);
        const shapeNode = node(await dump(session), result.path);
        if (c.position) expectClose(nums(shapeNode.properties.transform).slice(9), c.position);
        await reopenClean(session, c.scene);
      }
      // A rotated mesh: the box keeps the mesh's size and the shape node its rotation.
      await session.ok("open_scene", { path: WORLD_3D });
      const rotated = await session.ok<CollisionResult>("setup_collision", { path: "Rotated" });
      expectClose(nums(rotated.shape.size), [1, 1, 1]);
      const basis = nums(node(await dump(session), "Rotated/CollisionShape3D").properties.transform).slice(0, 9);
      expectClose(basis, [0.7071068, 0, 0.7071068, 0, 1, 0, -0.7071068, 0, 0.7071068]);
      // The offset sprite: the shape is centred on the sprite.
      await session.ok("open_scene", { path: WORLD_2D });
      await session.ok("setup_collision", { path: "Ball" });
      expect(node(await dump(session), "Ball/CollisionShape2D").properties.position).toBe("Vector2(4, 0)");
      // ColorRect from its corner: the shape is centred on the rect.
      await session.ok("setup_collision", { path: "Block" });
      expect(node(await dump(session), "Block/CollisionShape2D").properties.position).toBe("Vector2(15, 5)");
      await reopenClean(session, WORLD_2D);
      await reopenClean(session, WORLD_3D);
    });

    it("gives a flat sprite a thin box and a polygon its outline", async () => {
      await session.ok("open_scene", { path: WORLD_3D });
      const sign = await session.ok<CollisionResult>("setup_collision", { path: "SignBody" });
      const size = nums(sign.shape.size);
      expectClose(size.slice(0, 2), [0.64, 0.32]);
      expect(size[2]).toBeGreaterThan(0);
      expect(sign.warnings).toEqual([]);
      await reopenClean(session, WORLD_3D);
      await editCycle<CollisionResult>(session, {
        scene: physicsCopy("poly.tscn"),
        call: () => session.ok<CollisionResult>("setup_collision", { path: "Zone", shape: "polygon" }),
        live: (result, after) => {
          expect(result.shape).toMatchObject({ class: "CollisionPolygon2D", build_mode: "solids", points: 4, bounds: "Rect2(0, 0, 40, 30)" });
          const polygon = node(after, "Zone/CollisionPolygon2D");
          expect(polygon.properties.polygon).toEqual(["Vector2(0, 0)", "Vector2(40, 0)", "Vector2(40, 30)", "Vector2(0, 30)"]);
        },
        restart: false,
      });
    });

    it("makes convex and concave shapes from the mesh, explicit sizes win, and replace changes the shape in place", async () => {
      await session.ok("open_scene", { path: WORLD_3D });
      const hull = await session.ok<CollisionResult>("setup_collision", { path: "Crate", shape: "convex", name: "Hull" });
      expect(hull.shape).toMatchObject({ class: "ConvexPolygonShape3D", points: 8 });
      expect(hull.path).toBe("Crate/Hull");
      const explicit = await session.ok<CollisionResult>("setup_collision", { path: "Crate", shape: "sphere", radius: 0.25, position: [0, 2, 0] });
      expect(explicit.shape).toMatchObject({ class: "SphereShape3D", radius: 0.25 });
      expect(explicit.fitted_to).toBeUndefined();
      expectClose(nums(node(await dump(session), explicit.path).properties.transform).slice(9), [0, 2, 0]);
      await reopenClean(session, WORLD_3D);

      const scene = physicsCopy("replace.tscn");
      await session.ok("open_scene", { path: scene });
      await session.ok("setup_collision", { path: "Floor" });
      await session.ok("save_scene");
      await editCycle<CollisionResult>(session, {
        scene,
        call: () => session.ok<CollisionResult>("setup_collision", { path: "Floor", shape: "trimesh", replace: true }),
        live: (result, after) => {
          expect(result).toMatchObject({ path: "Floor/CollisionShape3D", created: false, replaced: true, shape: { class: "ConcavePolygonShape3D", faces: 12 } });
          expect(after.nodes.filter((n) => n.path.startsWith("Floor/Collision"))).toHaveLength(1);
        },
        restart: false,
      });
      // Same class: the shape resource is swapped on the existing node.
      const resized = await session.ok<CollisionResult>("setup_collision", { path: "Floor", shape: "trimesh", replace: true, fit_to: "Crate/Mesh" });
      expect(resized).toMatchObject({ created: false, replaced: true });
    });

    it("uses the documented default size when there is nothing to measure, and says so", async () => {
      await session.ok("open_scene", { path: WORLD_3D });
      const lonely = await session.ok<CollisionResult>("setup_collision", { path: "Holder/Lonely" });
      expect(lonely).toMatchObject({ default_size: true, shape: { class: "BoxShape3D", size: "Vector3(1, 1, 1)" } });
      expect((lonely.warnings ?? []).join(" ")).toMatch(/default size/);
      await reopenClean(session, WORLD_3D);
    });

    it("refuses what cannot work and changes nothing", async () => {
      await session.ok("open_scene", { path: WORLD_3D });
      const notBody = await rejected(session, "setup_collision", { path: "Prop" }, "invalid_params");
      expect(notBody.message).toMatch(/cannot hold collision shapes/);
      expect(notBody.hint).toMatch(/StaticBody2D\/3D.*Area2D\/3D/);
      expect((await rejected(session, "setup_collision", { path: "Floor", shape: "segment" }, "invalid_params")).message).toMatch(/2D shape/);
      expect((await rejected(session, "setup_collision", { path: "Floor", one_way: true }, "invalid_params")).message).toMatch(/one_way/);
      expect((await rejected(session, "setup_collision", { path: "Floor", shape: "capsule", radius: 1, height: 1 }, "invalid_params")).message).toMatch(/twice its radius/);
      expect((await rejected(session, "setup_collision", { path: "Holder/Lonely", shape: "trimesh" }, "invalid_params")).message).toMatch(/needs faces/);
      await rejected(session, "setup_collision", { path: "Floor", shape: "hexagon" }, "invalid_params");
      await rejected(session, "setup_collision", { path: "Floor", size: [1, 0, 1] }, "invalid_params");
      await rejected(session, "setup_collision", { path: "Floor", fit_to: "Nowhere" }, "not_found");
      await rejected(session, "setup_collision", { path: "Nowhere" }, "not_found");
      await session.ok("setup_collision", { path: "Floor", name: "Shape" });
      await rejected(session, "setup_collision", { path: "Floor", name: "Shape" }, "already_exists");
      await reopenClean(session, WORLD_3D);
      await session.ok("open_scene", { path: WORLD_2D });
      expect((await rejected(session, "setup_collision", { path: "Ground", fit_to: "Ray", shape: "rectangle" }, "invalid_params")).message).toMatch(/nothing to measure/);
      await rejected(session, "setup_collision", { path: "Zone", shape: "polygon", points: [[0, 0], [1, 1]] }, "invalid_params");
      await rejected(session, "setup_collision", { path: "Ground", margin: 2 }, "invalid_params");
    });
  });

  describe("set_physics_layers and get_physics_layers", () => {
    it("names layers in the project and sets nodes by name and number as one undo step; file, editor and a fresh editor agree", async () => {
      const projectFile = path.join(session.projectDir, "project.godot");
      const original = fs.readFileSync(projectFile, "utf8");
      const scene = physicsCopy("layers.tscn");
      await editCycle<LayersResult>(session, {
        scene,
        call: () =>
          session.ok<LayersResult>("set_physics_layers", {
            paths: ["Crate", "Floor"],
            layer: ["props", 3],
            mask: { add: ["world"], remove: [1] },
            names: { "3d_physics": { "2": "props", "4": "world" }, "2d_physics": { "1": "ground" } },
          }),
        live: (result, after) => {
          expect(result.nodes).toEqual([
            { path: "Crate", layer: [2, 3], layer_names: ["props", ""], mask: [4], mask_names: ["world"], changed: true },
            { path: "Floor", layer: [2, 3], layer_names: ["props", ""], mask: [4], mask_names: ["world"], changed: true },
          ]);
          expect(result.names_changed).toEqual({
            "2d_physics": [{ layer: 1, old_name: "", name: "ground" }],
            "3d_physics": [
              { layer: 2, old_name: "", name: "props" },
              { layer: 4, old_name: "", name: "world" },
            ],
          });
          expect(node(after, "Crate").properties.collision_layer).toBe(6);
          expect(node(after, "Floor").properties.collision_mask).toBe(8);
        },
        disk: (text) => {
          expect(nodeBlock(text, "Crate", ".")).toMatch(/collision_layer = 6\ncollision_mask = 8/);
        },
        fresh: async () => {
          const fresh = await session.ok<LayerReport>("get_physics_layers", { include_usage: false });
          expect(fresh["3d"]).toEqual([
            { layer: 2, name: "props" },
            { layer: 4, name: "world" },
          ]);
          expect(fresh["2d"]).toEqual([{ layer: 1, name: "ground" }]);
        },
      });
      const text = fs.readFileSync(projectFile, "utf8");
      expect(text).toMatch(/\[layer_names\]/);
      expect(text).toMatch(/3d_physics\/layer_2="props"/);
      expect(text).toMatch(/3d_physics\/layer_4="world"/);
      expect(text).toMatch(/2d_physics\/layer_1="ground"/);
      // Undoing the node edit leaves the names: they are project settings.
      await session.ok("internal.undo");
      expect(fs.readFileSync(projectFile, "utf8")).toMatch(/3d_physics\/layer_2="props"/);
      // Clearing the names takes them out of the project file again.
      const cleared = await session.ok<LayersResult>("set_physics_layers", { names: { "3d_physics": { "2": "", "4": null }, "2d_physics": { "1": "" } } });
      expect(cleared.nodes).toEqual([]);
      expect(cleared.undo_action).toBeUndefined();
      const restored = fs.readFileSync(projectFile, "utf8");
      expect(restored).not.toMatch(/layer_names/);
      expect(original).not.toMatch(/layer_names/);
      expect((await session.ok<LayerReport>("get_physics_layers", { include_usage: false }))["3d"]).toEqual([]);
    });

    it("lists usage and problems for the open scene, and the navigation layers on request", async () => {
      await session.ok("open_scene", { path: WORLD_3D });
      await session.ok("set_physics_layers", { path: "Crate", layer: [5] });
      const report = await session.ok<LayerReport>("get_physics_layers", { dimension: "3d", include_navigation: true });
      expect(report["2d"]).toBeUndefined();
      const five = report["3d"]?.find((l) => l.layer === 5);
      expect(five).toEqual({ layer: 5, name: "", on: ["Crate"], scanned_by: [] });
      const one = report["3d"]?.find((l) => l.layer === 1);
      expect(one?.on).toContain("Floor");
      expect(one?.scanned_by).toContain("Crate");
      // Rays scan their mask; Box sits on layers 1 and 2.
      expect(report["3d"]?.find((l) => l.layer === 2)?.on).toEqual(["Box"]);
      expect(report.problems).toContainEqual({ kind: "3d_physics", layer: 5, problem: expect.stringMatching(/Crate on it, but nothing in this scene scans it/) });
      expect(report["3d_navigation"]).toEqual([]);
      expect(report.avoidance).toEqual([]);
      await reopenClean(session, WORLD_3D);
    });

    it("refuses unknown names, bad numbers and nodes without layers, and leaves names and scene alone", async () => {
      const projectFile = path.join(session.projectDir, "project.godot");
      const original = fs.readFileSync(projectFile, "utf8");
      await session.ok("open_scene", { path: WORLD_3D });
      const unknown = await rejected(session, "set_physics_layers", { path: "Crate", layer: ["nope"], names: { "3d_physics": { "7": "staged" } } }, "invalid_params");
      expect(unknown.message).toMatch(/nope/);
      expect(fs.readFileSync(projectFile, "utf8")).toBe(original);
      expect(original).not.toMatch(/staged/);
      expect((await session.ok<LayerReport>("get_physics_layers", { include_usage: false }))["3d"]).toEqual([]);
      await rejected(session, "set_physics_layers", { path: "Crate", layer: [33] }, "invalid_params");
      await rejected(session, "set_physics_layers", { path: "Crate", layer: [0] }, "invalid_params");
      await rejected(session, "set_physics_layers", { names: { "3d_physics": { "1": "12" } } }, "invalid_params");
      await rejected(session, "set_physics_layers", { names: { "3d_physics": { "1": "a", "2": "a" } } }, "invalid_params");
      await rejected(session, "set_physics_layers", { names: { "3d_navigation": { "1": "a" } } }, "invalid_params");
      expect((await rejected(session, "set_physics_layers", { path: "Prop", layer: [1] }, "invalid_params")).message).toMatch(/no collision layers/);
      expect((await rejected(session, "set_physics_layers", { path: "Ray", layer: [1] }, "invalid_params")).hint).toMatch(/only mask/);
      await rejected(session, "set_physics_layers", { path: "Crate" }, "invalid_params");
      await rejected(session, "set_physics_layers", {}, "invalid_params");
      const ray = await session.ok<LayersResult>("set_physics_layers", { path: "Ray", mask: [1, 2] });
      expect(ray.nodes[0]).toEqual({ path: "Ray", mask: [1, 2], mask_names: ["", ""], changed: true });
      expect(fs.readFileSync(projectFile, "utf8")).toBe(original);
      await reopenClean(session, WORLD_3D);
    });
  });

  describe("add_raycast", () => {
    it("adds a 3D ray pointing at a node as one undo step", async () => {
      await editCycle<SystemsEdit & { path: string; class: string; target_position: string; mask: number[] }>(session, {
        scene: physicsCopy("ray.tscn"),
        call: () => session.ok("add_raycast", { parent: "Crate", target: { node: "Floor" }, mask: [1, 3], collide_with_areas: true, name: "Down" }),
        live: (result, after) => {
          expect(result).toMatchObject({ path: "Crate/Down", class: "RayCast3D", target_position: "Vector3(0, -3, 0)", mask: [1, 3], created: true });
          const ray = node(after, "Crate/Down");
          expect(ray.properties).toMatchObject({ target_position: "Vector3(0, -3, 0)", collision_mask: 5, collide_with_areas: true });
        },
      });
    });

    it("adds a 2D ray and shape casts with their shapes", async () => {
      await session.ok("open_scene", { path: WORLD_2D });
      const ray = await session.ok<{ path: string; class: string; target_position: string }>("add_raycast", { parent: "Ball", target: [0, 50], hit_from_inside: true });
      expect(ray).toMatchObject({ path: "Ball/RayCast2D", class: "RayCast2D", target_position: "Vector2(0, 50)" });
      const cast = await session.ok<{ class: string; shape: Props }>("add_raycast", { parent: "Ball", target: [40, 0], kind: "shape_cast", shape: { type: "rectangle", size: [8, 4] } });
      expect(cast).toMatchObject({ class: "ShapeCast2D", shape: { class: "RectangleShape2D", size: "Vector2(8, 4)" } });
      await reopenClean(session, WORLD_2D);
      await session.ok("open_scene", { path: WORLD_3D });
      const cast3 = await session.ok<{ class: string; shape: Props }>("add_raycast", { parent: "Crate", target: [0, -2, 0], kind: "shape_cast" });
      expect(cast3).toMatchObject({ class: "ShapeCast3D", shape: { class: "SphereShape3D" } });
      await rejected(session, "add_raycast", { parent: "Crate", target: [0, -1, 0], shape: "box" }, "invalid_params");
      await rejected(session, "add_raycast", { parent: "Crate", target: [0, -1, 0], kind: "shape_cast", hit_from_inside: true }, "invalid_params");
      await rejected(session, "add_raycast", { parent: "AnimationPlayer", target: [0, -1, 0] }, "invalid_params");
      await rejected(session, "add_raycast", { parent: "Crate", target: [0, -1] }, "invalid_params");
      await rejected(session, "add_raycast", { parent: "Crate", target: { node: "Nowhere" } }, "not_found");
      await rejected(session, "add_raycast", { parent: "Crate" }, "invalid_params");
      await rejected(session, "add_raycast", { parent: "Crate", target: [0, -1, 0], kind: "shape_cast", shape: { type: "circle", height: 3 } }, "invalid_params");
      await reopenClean(session, WORLD_3D);
    });
  });

  describe("setup_physics_body", () => {
    it("configures a rigid body with plain settings and a new PhysicsMaterial as one undo step", async () => {
      await editCycle<BodyResult>(session, {
        scene: physicsCopy("body.tscn"),
        call: () => session.ok<BodyResult>("setup_physics_body", { path: "Crate", mass: 3, friction: 0.2, bounce: 0.5, lock_rotation: true, contact_monitor: true, max_contacts: 4, axis_lock_linear_x: true }),
        live: (result, after) => {
          expect(result).toMatchObject({ path: "Crate", class: "RigidBody3D", undo_action: "Set up Crate" });
          const crate = node(after, "Crate");
          expect(crate.properties).toMatchObject({ mass: 3, lock_rotation: true, contact_monitor: true, max_contacts_reported: 4, axis_lock_linear_x: true });
          const material = builtin(crate.properties.physics_material_override);
          expect(material.$builtin).toBe("PhysicsMaterial");
          expect(material.properties.friction).toBeCloseTo(0.2, 5);
          expect(material.properties.bounce).toBeCloseTo(0.5, 5);
        },
      });
    });

    it("converts a static body to a rigid body keeping name, children, groups, script, metadata, connections and animation tracks", async () => {
      await editCycle<BodyResult>(session, {
        scene: physicsCopy("convert.tscn"),
        call: () => session.ok<BodyResult>("setup_physics_body", { path: "Box", type: "rigid", mass: 2 }),
        live: (result, after, before) => {
          expect(result).toMatchObject({
            path: "Box",
            class: "RigidBody3D",
            converted_from: "StaticBody3D",
            kept: { name: "Box", children: 2, groups: ["crates"], script: true, connections_from: 1, connections_to: 1 },
            not_kept: [],
            undo_action: "Convert Box to RigidBody3D",
          });
          const box = node(after, "Box");
          const old = node(before, "Box");
          expect(box.class).toBe("RigidBody3D");
          expect(box.index).toBe(old.index);
          expect(box.groups).toEqual(["crates"]);
          expect(box.properties).toMatchObject({ mass: 2, collision_layer: 3, transform: old.properties.transform, "metadata/note": "keep me" });
          expect(JSON.stringify(box.properties.script)).toMatch(/box\.gd/);
          expect(box.connections).toEqual(old.connections);
          expect(node(after, "Box/Timer").connections).toEqual(node(before, "Box/Timer").connections);
          expect(node(after, "Box/Shape").class).toBe("CollisionShape3D");
        },
        disk: (text) => {
          expect(nodeBlock(text, "Box", ".")).toMatch(/type="RigidBody3D"/);
          expect(text).toMatch(/\[connection signal="ready" from="Box" to="\." method="_on_box_ready"\]/);
          expect(text).toMatch(/\[connection signal="timeout" from="Box\/Timer" to="Box" method="_on_timer_timeout"\]/);
          expect(text).toMatch(/NodePath\("Box:visible"\)/);
        },
      });
    });

    it("reports what a conversion could not keep, and converts 2D nodes", async () => {
      await session.ok("open_scene", { path: WORLD_3D });
      const area = await session.ok<BodyResult>("setup_physics_body", { path: "Box", type: "area", monitoring: false });
      expect(area.class).toBe("Area3D");
      expect(area.kept?.script).toBe(false);
      expect(area.not_kept).toContainEqual(expect.objectContaining({ property: "script", reason: expect.stringMatching(/PhysicsBody3D/) }));
      await reopenClean(session, WORLD_3D);
      await session.ok("open_scene", { path: WORLD_2D });
      const character = await session.ok<BodyResult>("setup_physics_body", { path: "Mover", type: "character", floor_max_angle_degrees: 30, motion_mode: "floating", platform: { on_leave: "do_nothing", floor_layers: [2] } });
      expect(character).toMatchObject({ path: "Mover", class: "CharacterBody2D", converted_from: "Node2D" });
      const mover = node(await dump(session), "Mover");
      expect(mover.properties.floor_max_angle as number).toBeCloseTo(Math.PI / 6, 5);
      expect(mover.properties).toMatchObject({ motion_mode: 1, platform_on_leave: 2, platform_floor_layers: 2 });
      expect(character.warnings?.join(" ")).toMatch(/no collision shape/);
      await reopenClean(session, WORLD_2D);
    });

    it("wraps a scaled 3D mesh in a rigid body with a fitted shape; the visual keeps scale, script and children; references split sensibly", async () => {
      const scene = physicsCopy("wrap.tscn");
      await editCycle<WrapResult>(session, {
        scene,
        call: () => session.ok<WrapResult>("setup_physics_body", { path: "Crate", type: "rigid", mass: 3 }),
        live: async (result, after, before) => {
          expect(result).toMatchObject({
            path: "Crate",
            class: "RigidBody3D",
            converted_from: "MeshInstance3D",
            wrapped: { visual: "Crate/MeshInstance3D", class: "MeshInstance3D", kept: { script: "res://physics/spin.gd", metadata: 1, children: 1, connections: 1 } },
            body: { groups: ["props"], unique_name: true },
            collision: { path: "Crate/CollisionShape3D", shape: { class: "BoxShape3D" }, fitted_to: { path: "Crate/MeshInstance3D", class: "MeshInstance3D" } },
            undo_action: "Wrap Crate in RigidBody3D",
          });
          expectClose(nums(result.collision?.shape.size), [2, 1, 0.5], 1e-4);
          expect(result.warnings).toEqual([]);
          const old = node(before, "Crate");
          const body = node(after, "Crate");
          const visual = node(after, "Crate/MeshInstance3D");
          expect(body).toMatchObject({ class: "RigidBody3D", index: old.index, groups: ["props"] });
          expect(body.properties).toMatchObject({ mass: 3, unique_name_in_owner: true });
          // The body has the position and rotation, no scale; the visual has the scale and no offset.
          const bodyNumbers = nums(body.properties.transform);
          expectClose(bodyNumbers.slice(9), [0, 3, 0], 1e-5);
          for (const axis of [0, 1, 2]) {
            const column = [bodyNumbers[axis * 3], bodyNumbers[axis * 3 + 1], bodyNumbers[axis * 3 + 2]] as number[];
            expect(Math.hypot(...column)).toBeCloseTo(1, 5);
          }
          const visualNumbers = nums(visual.properties.transform);
          expectClose(visualNumbers, [2, 0, 0, 0, 1, 0, 0, 0, 0.5, 0, 0, 0], 1e-5);
          expect(visual.groups).toEqual([]);
          expect(visual.properties).toMatchObject({ unique_name_in_owner: false, "metadata/tag": "wrapped" });
          expect(JSON.stringify(visual.properties.script)).toMatch(/spin\.gd/);
          expect(visual.properties.buddy).toBe("Tip");
          expect(node(after, "Crate/MeshInstance3D/Tip").class).toBe("Marker3D");
          expect(node(after, "Crate/CollisionShape3D").class).toBe("CollisionShape3D");
          // NodePaths to the node reach the body; paths to its children follow them.
          expect(node(after, "Holder").properties.remote_path).toBe("../Crate");
          expect(node(after, "TipHolder").properties.remote_path).toBe("../Crate/MeshInstance3D/Tip");
          expect(node(after, "Timer").connections).toEqual([expect.objectContaining({ signal: "timeout", target: "Crate/MeshInstance3D", method: "_on_tick" })]);
          const info = await session.ok<AnimationInfo>("get_animation_info", { player: "AnimationPlayer", animation: "wobble" });
          expect(info.tracks.map((track) => track.path)).toEqual([
            "Crate:position",
            "Crate/MeshInstance3D:scale",
            "Crate/MeshInstance3D:cast_shadow",
            "Crate/MeshInstance3D/Tip:position",
            "Crate/MeshInstance3D",
          ]);
          expect(result.updated_references).toEqual(expect.arrayContaining([{ node: "TipHolder", property: "remote_path" }]));
          expect(result.stale_references).toEqual([]);
        },
        disk: (text) => {
          expect(nodeBlock(text, "Crate", ".")).toMatch(/type="RigidBody3D"/);
          expect(nodeBlock(text, "Crate", ".")).toMatch(/groups=\["props"\]/);
          expect(nodeBlock(text, "MeshInstance3D", "Crate")).toMatch(/script = ExtResource/);
          expect(text).toMatch(/\[connection signal="timeout" from="Timer" to="Crate\/MeshInstance3D" method="_on_tick"\]/);
          expect(text).toMatch(/NodePath\("Crate:position"\)/);
          expect(text).toMatch(/NodePath\("Crate\/MeshInstance3D:scale"\)/);
        },
      });
    });

    it("wraps a rotated, scaled 2D sprite; collision none leaves the body without a shape", async () => {
      const scene = physicsCopy("wrap2.tscn");
      await editCycle<WrapResult>(session, {
        scene,
        call: () => session.ok<WrapResult>("setup_physics_body", { path: "Coin", type: "area" }),
        live: (result, after) => {
          expect(result).toMatchObject({ path: "Coin", class: "Area2D", converted_from: "Sprite2D", wrapped: { visual: "Coin/Sprite2D" }, body: { groups: ["coins"] }, collision: { path: "Coin/CollisionShape2D", shape: { class: "RectangleShape2D" } } });
          expectClose(nums(result.collision?.shape.size), [48, 32], 1e-3);
          const body = node(after, "Coin");
          expect(body.properties.position).toBe("Vector2(10, -20)");
          expect(body.properties.rotation as number).toBeCloseTo(Math.PI / 6, 5);
          expect(body.properties.scale ?? "Vector2(1, 1)").toBe("Vector2(1, 1)");
          const sprite = node(after, "Coin/Sprite2D");
          expectClose(nums(sprite.properties.scale), [3, 2], 1e-5);
          expect(sprite.properties.position ?? "Vector2(0, 0)").toBe("Vector2(0, 0)");
          expect(sprite.properties.rotation ?? 0).toBeCloseTo(0, 5);
        },
      });
      const other = physicsCopy("wrap2b.tscn");
      await session.ok("open_scene", { path: other });
      const bare = await session.ok<WrapResult>("setup_physics_body", { path: "Coin", type: "static", collision: "none" });
      expect(bare.collision).toBeNull();
      expect(bare.warnings?.join(" ")).toMatch(/no collision shape/);
      expect(node(await dump(session), "Coin").class).toBe("StaticBody2D");
      await reopenClean(session, other);
    });

    it("refuses what a wrap cannot do and changes nothing", async () => {
      const scene = physicsCopy("wrapped.tscn");
      await session.ok("open_scene", { path: scene });
      expect((await rejected(session, "setup_physics_body", { path: "CSG/Part", type: "static" }, "invalid_params")).message).toMatch(/outermost CSG/);
      expect((await rejected(session, "setup_physics_body", { path: "Crate", type: "rigid", collision: "segment" }, "invalid_params")).message).toMatch(/not a 3D shape/);
      expect((await rejected(session, "setup_physics_body", { path: "Floor", type: "rigid", collision: "box" }, "invalid_params")).message).toMatch(/collision applies/);
      expect((await rejected(session, "setup_physics_body", { path: "Floor", collision: "box" }, "invalid_params")).message).toMatch(/collision applies/);
      await rejected(session, "setup_physics_body", { path: "Crate", type: "area", mass: 1 }, "invalid_params");
      // The whole CSG combiner can be wrapped.
      const csg = await session.ok<WrapResult>("setup_physics_body", { path: "CSG", type: "static" });
      expect(csg).toMatchObject({ class: "StaticBody3D", wrapped: { visual: "CSG/CSGCombiner3D" } });
      expect(node(await dump(session), "CSG/CSGCombiner3D/Part").class).toBe("CSGBox3D");
      await reopenClean(session, scene);
    });

    it("refuses settings the class does not have, the scene root and unknown settings", async () => {
      await session.ok("open_scene", { path: WORLD_3D });
      const mass = await rejected(session, "setup_physics_body", { path: "Floor", mass: 2 }, "invalid_params");
      expect(mass.message).toMatch(/mass is not a setting of StaticBody3D/);
      expect(mass.hint).toMatch(/RigidBody3D/);
      expect((await rejected(session, "setup_physics_body", { path: "Prop", mass: 2 }, "invalid_params")).message).toMatch(/not a physics body/);
      expect((await rejected(session, "setup_physics_body", { path: ".", type: "static" }, "invalid_params")).message).toMatch(/scene root/);
      expect((await rejected(session, "setup_physics_body", { path: "Crate", wobble: 1 }, "invalid_params")).message).toMatch(/wobble/);
      await rejected(session, "setup_physics_body", { path: "Crate", properties: { nope: 1 } });
      await rejected(session, "setup_physics_body", { path: "Crate", type: "static", mass: 1 }, "invalid_params");
      await rejected(session, "setup_physics_body", { path: "AnimationPlayer", type: "static" }, "invalid_params");
      await session.ok("open_scene", { path: WORLD_2D });
      expect((await rejected(session, "setup_physics_body", { path: "Ball", axis_lock_linear_x: true }, "invalid_params")).hint).toMatch(/lock_rotation/);
    });
  });

  describe("get_collision_info", () => {
    it("lists shapes, layers, pairs and problems", async () => {
      await session.ok("open_scene", { path: WORLD_3D });
      await session.ok("setup_collision", { path: "Floor" });
      await session.ok("setup_collision", { path: "Crate" });
      const info = await session.ok<CollisionInfo>("get_collision_info", {});
      const floor = info.nodes.find((n) => n.path === "Floor");
      expect(floor).toMatchObject({ class: "StaticBody3D", layer: [1], mask: [1], warnings: [] });
      expect(floor?.shapes[0]).toMatchObject({ path: "Floor/CollisionShape3D", shape: { class: "BoxShape3D", size: "Vector3(10, 0.2, 10)" }, disabled: false });
      expect(info.pairs).toContainEqual({ a: "Floor", b: "Crate", a_detects_b: true, b_detects_a: true });
      const problems = info.problems.map((p) => `${p.path}: ${p.problem}`);
      expect(problems.some((p) => /^Holder\/Lonely: .*no collision shape/.test(p))).toBe(true);
      expect(problems.some((p) => /^Ray: collision_mask is empty/.test(p))).toBe(true);
      // The engine's own warning for a body without a shape.
      expect(info.nodes.find((n) => n.path === "Holder/Lonely")?.warnings?.join(" ")).toMatch(/shape/i);
      const one = await session.ok<CollisionInfo>("get_collision_info", { path: "Crate" });
      expect(one.nodes.map((n) => n.path)).toEqual(["Crate"]);
      await rejected(session, "get_collision_info", { path: "Nowhere" }, "not_found");
      await reopenClean(session, WORLD_3D);
    });
  });
});
