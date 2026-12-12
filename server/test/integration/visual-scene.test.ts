import fs from "node:fs";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { dump, editCycle, node, nodeBlock, rejected, reopenClean } from "../helpers/node-tools.js";
import type { ToolSession } from "../helpers/project-tools.js";
import { METAL, changed, startVisualSession, vis, type VisualEdit } from "../helpers/visual-tools.js";

type Props = Record<string, unknown>;
const builtin = (value: unknown): { $builtin: string; properties: Props } => value as { $builtin: string; properties: Props };

interface MeshResult extends VisualEdit {
  path: string;
  mesh: { class: string; path?: string; aabb: string };
  material?: { class: string; path?: string };
  collision?: { body: string; shape: string };
}

interface MaterialResult extends VisualEdit {
  path: string;
  target: string;
  material: { class: string; path?: string };
  created: boolean;
}

interface CameraResult extends VisualEdit {
  path: string;
  created: boolean;
  transform: string;
  position: string;
  rotation_degrees: string;
  fov: number;
  current: boolean;
  other_current_cameras: string[];
}

interface FocusResult {
  path: string;
  view: "3d" | "2d";
  selected: boolean;
  camera: Record<string, unknown>;
  bounds: Record<string, unknown>;
}

const MESHES = vis("meshes.tscn");
const MATERIALS = vis("materials.tscn");
const CAMERAS = vis("cameras.tscn");
const FOCUS_3D = vis("focus3d.tscn");
const FOCUS_2D = vis("focus2d.tscn");

/** Parses "Vector3(x, y, z)". */
function vec(text: unknown): number[] {
  const m = /\(([^)]*)\)/.exec(String(text));
  return (m?.[1] ?? "").split(",").map((v) => Number(v.trim()));
}

describe("3D scene helpers", () => {
  let session: ToolSession;

  beforeAll(async () => {
    session = await startVisualSession({ "meshes.tscn": "world", "materials.tscn": "world", "cameras.tscn": "world", "focus3d.tscn": "world", "focus2d.tscn": "canvas" });
  });

  afterAll(async () => {
    await session?.stop();
  });

  describe("add_mesh_instance", () => {
    it("adds a primitive with its properties, a transform, a new material and box collision as one undo step", async () => {
      await editCycle<MeshResult>(session, {
        scene: MESHES,
        call: () =>
          session.ok<MeshResult>("add_mesh_instance", {
            name: "Floor",
            primitive: "box",
            mesh_properties: { size: [10, 0.2, 10] },
            position: [0, -0.1, 0],
            rotation_degrees: [0, 90, 0],
            material: { color: "#808080", roughness: 0.9, metallic: 0.1 },
            collision: "box",
          }),
        live: (result, after) => {
          expect(result).toMatchObject({
            path: "Floor",
            mesh: { class: "BoxMesh", aabb: "AABB(-5, -0.1, -5, 10, 0.2, 10)" },
            material: { class: "StandardMaterial3D" },
            collision: { body: "Floor/StaticBody3D", shape: "BoxShape3D" },
            undo_action: "Add mesh instance Floor",
          });
          const floor = node(after, "Floor");
          expect(floor.class).toBe("MeshInstance3D");
          expect(builtin(floor.properties.mesh).properties.size).toBe("Vector3(10, 0.2, 10)");
          const material = builtin(floor.properties.material_override);
          expect(material.$builtin).toBe("StandardMaterial3D");
          expect(material.properties.albedo_color).toBe("Color(0.5019608, 0.5019608, 0.5019608, 1)");
          expect(material.properties.roughness).toBeCloseTo(0.9, 5);
          expect(node(after, "Floor/StaticBody3D").owner).toBe(".");
          expect(builtin(node(after, "Floor/StaticBody3D/CollisionShape3D").properties.shape).properties.size).toBe("Vector3(10, 0.2, 10)");
          // Rotated a quarter turn about y: the basis x axis points to -z.
          const t = vec(floor.properties.transform);
          expect(t[0]).toBeCloseTo(0, 5);
          expect(Math.abs(t[2] ?? 0)).toBeCloseTo(1, 5);
          expect(t[10]).toBeCloseTo(-0.1, 5);
        },
        disk: (text) => {
          expect(nodeBlock(text, "Floor", ".")).toMatch(/mesh = SubResource\("BoxMesh_\w+"\)/);
          expect(nodeBlock(text, "StaticBody3D", "Floor")).toBeTruthy();
          expect(nodeBlock(text, "CollisionShape3D", "Floor/StaticBody3D")).toMatch(/shape = SubResource\("BoxShape3D_\w+"\)/);
        },
      });
    });

    it("makes each primitive and each collision kind, a mesh file and a material file, with unique names", async () => {
      await session.ok("open_scene", { path: MESHES });
      for (const primitive of ["sphere", "capsule", "cylinder", "plane", "quad", "prism", "torus", "text"]) {
        const added = await session.ok<MeshResult>("add_mesh_instance", { primitive, ...(primitive === "text" ? { mesh_properties: { text: "Hi" } } : {}) });
        expect(added.mesh.class.toLowerCase()).toBe(`${primitive}mesh`);
      }
      for (const collision of ["sphere", "convex", "trimesh"]) {
        const added = await session.ok<MeshResult>("add_mesh_instance", { primitive: "sphere", name: `Ball_${collision}`, collision });
        expect(added.collision?.shape).toBe({ sphere: "SphereShape3D", convex: "ConvexPolygonShape3D", trimesh: "ConcavePolygonShape3D" }[collision]);
      }
      await session.ok("create_resource", { path: vis("made/cube.tres"), type: "BoxMesh", properties: { size: [3, 3, 3] } });
      const fromFile = await session.ok<MeshResult>("add_mesh_instance", { mesh: vis("made/cube.tres"), material: METAL, name: "Cube" });
      expect(fromFile).toMatchObject({ path: "Cube", mesh: { class: "BoxMesh", path: vis("made/cube.tres"), aabb: "AABB(-1.5, -1.5, -1.5, 3, 3, 3)" }, material: { class: "StandardMaterial3D", path: METAL } });
      const again = await session.ok<MeshResult>("add_mesh_instance", { primitive: "box", name: "Cube" });
      expect(again.path).toBe("Cube2");
      const translucent = await session.ok<MeshResult>("add_mesh_instance", { primitive: "box", material: { color: [1, 0, 0, 0.5] } });
      const d = await dump(session);
      expect(builtin(node(d, translucent.path).properties.material_override).properties.transparency).toBe(1);
      await reopenClean(session, MESHES);
    });

    it("refuses bad input and model files, changing nothing", async () => {
      await session.ok("open_scene", { path: MESHES });
      await rejected(session, "add_mesh_instance", {}, "invalid_params");
      await rejected(session, "add_mesh_instance", { primitive: "box", mesh: METAL }, "invalid_params");
      await rejected(session, "add_mesh_instance", { primitive: "cube" }, "invalid_params");
      const model = await rejected(session, "add_mesh_instance", { mesh: "res://model.glb" }, "invalid_params");
      expect(model.hint).toContain("add_scene_instance");
      await rejected(session, "add_mesh_instance", { mesh: METAL }, "invalid_params");
      await rejected(session, "add_mesh_instance", { primitive: "box", mesh_properties: { sise: [1, 1, 1] } });
      await rejected(session, "add_mesh_instance", { primitive: "box", material: { color: "notacolour" } }, "invalid_params");
      await rejected(session, "add_mesh_instance", { primitive: "box", collision: "capsule" }, "invalid_params");
      await rejected(session, "add_mesh_instance", { primitive: "box", parent: "Nope" }, "not_found");
      await rejected(session, "add_mesh_instance", { primitive: "box", name: "Bad/Name" }, "invalid_params");
    });
  });

  describe("set_material_3d", () => {
    it("creates a material on material_override, then edits that one in place", async () => {
      await session.ok("open_scene", { path: MATERIALS });
      await session.ok("add_mesh_instance", { primitive: "box", name: "Box" });
      await session.ok("save_scene");
      await editCycle<MaterialResult>(session, {
        scene: MATERIALS,
        call: () => session.ok<MaterialResult>("set_material_3d", { path: "Box", properties: { color: "red", metallic: 0.5, emission: "#ff8000", emission_energy: 2, unshaded: true, cull: "disabled", uv_scale: [2, 2, 1] } }),
        live: (result, after) => {
          expect(result).toMatchObject({ path: "Box", target: "material_override", material: { class: "StandardMaterial3D" }, created: true });
          const material = builtin(node(after, "Box").properties.material_override);
          // Unshaded materials hide their emission properties from the property list.
          expect(material.properties).toMatchObject({ albedo_color: "Color(1, 0, 0, 1)", shading_mode: 0, cull_mode: 2, uv1_scale: "Vector3(2, 2, 1)" });
          expect(changed(result)).toMatchObject({ emission_enabled: true, emission: "Color(1, 0.5019608, 0, 1)", emission_energy_multiplier: 2 });
        },
        restart: false,
      });
      await editCycle<MaterialResult>(session, {
        scene: MATERIALS,
        // roughness only shows once the material is shaded again: values apply in order.
        call: () => session.ok<MaterialResult>("set_material_3d", { path: "Box", properties: { unshaded: false, color: "blue", roughness: 0.2 } }),
        live: (result, after, before) => {
          expect(result.created).toBe(false);
          expect(changed(result)).toEqual({ shading_mode: 1, albedo_color: "Color(0, 0, 1, 1)", roughness: 0.20000000298023224 });
          const material = builtin(node(after, "Box").properties.material_override);
          expect(material.properties.metallic).toBeCloseTo(0.5, 5);
          expect(builtin(node(before, "Box").properties.material_override).properties.albedo_color).toBe("Color(1, 0, 0, 1)");
        },
      });
    });

    it("assigns a file, uses surface and overlay targets, saves a new material with save_as, and refuses file materials", async () => {
      await session.ok("open_scene", { path: MATERIALS });
      const assigned = await session.ok<MaterialResult>("set_material_3d", { path: "Box", material: METAL, target: "surface_0" });
      expect(assigned).toMatchObject({ target: "surface_0", material: { path: METAL } });
      const overlay = await session.ok<MaterialResult>("set_material_3d", { path: "Box", target: "material_overlay", properties: { color: [1, 1, 1, 0.2] } });
      expect(overlay).toMatchObject({ target: "material_overlay", created: true });
      await rejected(session, "set_material_3d", { path: "Box", target: "surface_0", properties: { color: "red" } }, "invalid_params");
      const always = await session.ok<MaterialResult>("set_material_3d", { path: "Box", target: "surface_0", properties: { color: "green" }, create: "always" });
      expect(always.created).toBe(true);
      const saved = await session.ok<MaterialResult>("set_material_3d", { path: "Box", properties: { color: "yellow" }, create: "always", save_as: vis("made/yellow.tres") });
      expect(saved.material).toEqual({ class: "StandardMaterial3D", path: vis("made/yellow.tres") });
      expect(fs.readFileSync(path.join(session.projectDir, "visual/made/yellow.tres"), "utf8")).toContain("albedo_color = Color(1, 1, 0, 1)");
      const fileRefusal = await rejected(session, "set_material_3d", { path: "Box", properties: { color: "red" } }, "invalid_params");
      expect(fileRefusal.hint).toContain("edit_resource");
      await reopenClean(session, MATERIALS);
    });

    it("refuses nodes without geometry, unknown targets and create never without a material, changing nothing", async () => {
      await session.ok("open_scene", { path: MATERIALS });
      await rejected(session, "set_material_3d", { path: ".", properties: { color: "red" } }, "invalid_params");
      await rejected(session, "set_material_3d", { path: "Box", target: "surface_9", properties: { color: "red" } }, "invalid_params");
      await rejected(session, "set_material_3d", { path: "Box", target: "materal", properties: { color: "red" } }, "invalid_params");
      await rejected(session, "set_material_3d", { path: "Box", properties: { color: "red" }, create: "never", target: "material_overlay" }, "invalid_params");
      await rejected(session, "set_material_3d", { path: "Box" }, "invalid_params");
      await rejected(session, "set_material_3d", { path: "Box", material: METAL, properties: { color: "red" } }, "invalid_params");
      await rejected(session, "set_material_3d", { path: "Box", properties: { colour: "red" } });
    });
  });

  describe("setup_camera_3d", () => {
    it("creates a camera looking at a point, as one undo step, and a second call changes nothing", async () => {
      const params = { position: [0, 3, 6], look_at: [0, 0, 0], fov: 60, near: 0.1, far: 200, current: true };
      await editCycle<CameraResult>(session, {
        scene: CAMERAS,
        call: () => session.ok<CameraResult>("setup_camera_3d", params),
        live: (result, after) => {
          expect(result).toMatchObject({ path: "Camera3D", created: true, position: "Vector3(0, 3, 6)", fov: 60, current: true, other_current_cameras: [] });
          const r = vec(result.rotation_degrees);
          expect(r[0]).toBeCloseTo(-26.565, 2);
          expect(r[1]).toBeCloseTo(0, 4);
          expect(node(after, "Camera3D").properties.current).toBe(true);
        },
      });
      const before = await dump(session);
      const again = await session.ok<CameraResult>("setup_camera_3d", params);
      expect(again).toMatchObject({ created: false, undo_action: null });
      expect((await dump(session)).nodes).toEqual(before.nodes);
    });

    it("sets orthogonal projection, depth of field and auto exposure, copies the editor view and lists other current cameras", async () => {
      await session.ok("open_scene", { path: CAMERAS });
      const ortho = await session.ok<CameraResult>("setup_camera_3d", { name: "Top", position: [0, 10, 0], rotation_degrees: [-90, 0, 0], projection: "orthogonal", size: 12, depth_of_field: { far_distance: 20, amount: 0.2 }, auto_exposure: true });
      expect(ortho).toMatchObject({ path: "Top", created: true });
      const d = await dump(session);
      const attributes = builtin(node(d, "Top").properties.attributes);
      expect(attributes.$builtin).toBe("CameraAttributesPractical");
      expect(attributes.properties).toMatchObject({ dof_blur_far_enabled: true, auto_exposure_enabled: true });
      expect(node(d, "Top").properties.projection).toBe(1);
      await session.ok("set_editor_camera", { position: [4, 5, 6], look_at: [0, 0, 0] });
      const copied = await session.ok<CameraResult>("setup_camera_3d", { name: "FromView", from_editor_view: true, current: true });
      expect(vec(copied.position).map((v) => Math.round(v) + 0)).toEqual([4, 5, 6]);
      expect(copied.other_current_cameras).toEqual(["Camera3D"]);
      await rejected(session, "setup_camera_3d", { from_editor_view: true, position: [1, 1, 1] }, "invalid_params");
      await rejected(session, "setup_camera_3d", { look_at: [0, 0, 0], rotation_degrees: [0, 0, 0] }, "invalid_params");
      await rejected(session, "setup_camera_3d", { path: "Top", look_at: [0, 10, 0] }, "invalid_params");
      await rejected(session, "setup_camera_3d", { path: ".", fov: 50 }, "invalid_params");
      await rejected(session, "setup_camera_3d", { projection: "fisheye" }, "invalid_params");
      await reopenClean(session, CAMERAS);
    });
  });

  describe("focus_node", () => {
    it("frames a 3D node in the 3D view, selects it and moves the camera to look at it", async () => {
      await session.ok("open_scene", { path: FOCUS_3D });
      await session.ok("add_mesh_instance", { primitive: "box", name: "Far", position: [20, 0, -15], mesh_properties: { size: [2, 2, 2] } });
      const focused = await session.ok<FocusResult>("focus_node", { path: "Far" });
      expect(focused).toMatchObject({ path: "Far", view: "3d", selected: true });
      expect(vec(focused.camera.pivot).map((v) => Math.round(v) + 0)).toEqual([20, 0, -15]);
      const near = Number(focused.camera.distance);
      const wide = await session.ok<FocusResult>("focus_node", { path: "Far", distance_factor: 3, select: false });
      expect(Number(wide.camera.distance)).toBeGreaterThan(near * 2.5);
      expect(wide.selected).toBe(false);
      const empty = await session.ok<FocusResult>("focus_node", { path: "." });
      expect(empty.view).toBe("3d");
      await rejected(session, "focus_node", { path: "Nope" }, "not_found");
      await rejected(session, "focus_node", { path: "Far", distance_factor: 0 }, "invalid_params");
      await reopenClean(session, FOCUS_3D);
    });

    it("frames a 2D node in the 2D view and refuses a node without a position", async () => {
      await session.ok("open_scene", { path: FOCUS_2D });
      await session.ok("add_node", { type: "Sprite2D", name: "Thing", properties: { position: [400, 300] } });
      await session.ok("add_node", { type: "Node", name: "Plain" });
      const focused = await session.ok<FocusResult>("focus_node", { path: "Thing" });
      expect(focused).toMatchObject({ path: "Thing", view: "2d", selected: true });
      await rejected(session, "focus_node", { path: "Plain" }, "invalid_params");
      await reopenClean(session, FOCUS_2D);
    });
  });
});
