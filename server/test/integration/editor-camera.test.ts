import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { ToolSession } from "../helpers/project-tools.js";
import { addSceneFixture, SCENE_FIXTURE_ERRORS } from "../helpers/scene-tools.js";

interface Camera3D {
  position: string;
  rotation_degrees: string;
  fov: number;
  projection: string;
  size?: number;
  camera_position?: string;
  near: number;
  far: number;
  distance: number | null;
  pivot: string | null;
  main_screen?: string;
}

let session: ToolSession;

beforeAll(async () => {
  session = await ToolSession.start(addSceneFixture);
  await session.ok("open_scene", { path: "res://main.tscn" });
});

afterAll(async () => {
  await session?.stop(SCENE_FIXTURE_ERRORS);
});

const vec = (text: string | null): number[] => {
  const match = /\(([^)]*)\)/.exec(text ?? "");
  if (!match) throw new Error(`not a vector: ${text}`);
  return (match[1] as string).split(",").map(Number);
};

function expectVec(text: string | null, wanted: number[], tolerance = 0.01): void {
  const got = vec(text);
  expect(got).toHaveLength(wanted.length);
  got.forEach((value, i) => expect(Math.abs(value - (wanted[i] as number)), `${text} vs ${wanted.join(", ")}`).toBeLessThan(tolerance));
}

/** Yaw difference in degrees, wrapped to [-180, 180]. */
const yawDiff = (a: number, b: number): number => ((((a - b) % 360) + 540) % 360) - 180;

describe("get_editor_camera and set_editor_camera (3D)", () => {
  it("reads the 3D view", async () => {
    const camera = await session.ok<Camera3D>("get_editor_camera");
    expect(camera.projection).toMatch(/perspective|orthogonal/);
    expect(camera.fov).toBeGreaterThan(1);
    expect(camera.near).toBeGreaterThan(0);
    expect(camera.far).toBeGreaterThan(camera.near);
    vec(camera.position);
  });

  it("puts the camera at a position looking at a point, and get_editor_camera agrees", async () => {
    const set = await session.ok<Camera3D>("set_editor_camera", { position: [3, 4, 5], look_at: [0, 0, 0] });
    expectVec(set.position, [3, 4, 5]);
    const rotation = vec(set.rotation_degrees);
    expect(rotation[0]).toBeCloseTo(-34.45, 1);
    expect(rotation[1]).toBeCloseTo(30.96, 1);
    expect(rotation[2]).toBeCloseTo(0, 3);
    expect(set.distance).toBeCloseTo(Math.sqrt(50), 3);
    expectVec(set.pivot, [0, 0, 0]);
    const read = await session.ok<Camera3D>("get_editor_camera");
    expectVec(read.position, [3, 4, 5]);
    expect(read.distance).toBeCloseTo(Math.sqrt(50), 3);
  });

  it("keeps the view when the user orbits afterwards: it turns around the pivot that was set", async () => {
    await session.ok("set_editor_camera", { position: [0, 2, 6], look_at: [0, 2, 0] });
    const code = [
      "var vp: Node = EditorInterface.get_editor_viewport_3d(0)",
      "while vp != null and not vp.is_class(\"Node3DEditorViewport\"):",
      "\tvp = vp.get_parent()",
      "var surface: Control = null",
      "for child: Node in vp.get_children(true):",
      "\tif child is Control:",
      "\t\tfor connection: Dictionary in (child as Control).get_signal_connection_list(\"gui_input\"):",
      "\t\t\tif str((connection[\"callable\"] as Callable).get_method()).ends_with(\"_sinput\"):",
      "\t\t\t\tsurface = child",
      "var drag := InputEventMouseMotion.new()",
      "drag.button_mask = MOUSE_BUTTON_MASK_MIDDLE",
      "drag.relative = Vector2(40, 0)",
      "drag.position = surface.size / 2",
      "surface.gui_input.emit(drag)",
      "var release := InputEventMouseMotion.new()",
      "release.position = surface.size / 2",
      "surface.gui_input.emit(release)",
      "for i in 20:",
      "\tawait tree.process_frame",
      "var cam: Camera3D = EditorInterface.get_editor_viewport_3d(0).get_camera_3d()",
      "return [cam.global_position, cam.global_rotation_degrees]",
    ].join("\n");
    const orbit = await session.ok<{ returned: [string, string] }>("execute_editor_script", { code });
    const [position, rotation] = orbit.returned;
    // Still 6 units from the pivot (0, 2, 0), at the same height, turned by the drag.
    const p = vec(position);
    expect(Math.hypot((p[0] as number) - 0, (p[1] as number) - 2, (p[2] as number) - 0)).toBeCloseTo(6, 2);
    expect(p[1]).toBeCloseTo(2, 2);
    expect(Math.abs(yawDiff(vec(rotation)[1] as number, 0))).toBeGreaterThan(1);
  });

  it("sets rotation and distance directly, and keeps the pivot for a projection or fov change", async () => {
    const set = await session.ok<Camera3D>("set_editor_camera", {
      position: [-10, 2, 8],
      rotation_degrees: [-10, 200, 0],
      distance: 3,
      projection: "perspective",
    });
    expectVec(set.position, [-10, 2, 8]);
    const rotation = vec(set.rotation_degrees);
    expect(rotation[0]).toBeCloseTo(-10, 1);
    expect(Math.abs(yawDiff(rotation[1] as number, 200))).toBeLessThan(0.1);
    expect(set.distance).toBeCloseTo(3, 3);
    const pivot = vec(set.pivot);

    const ortho = await session.ok<Camera3D>("set_editor_camera", { projection: "orthogonal" });
    expect(ortho.projection).toBe("orthogonal");
    expect(ortho.size).toBeGreaterThan(0);
    expectVec(ortho.pivot, pivot, 0.02);
    expectVec(ortho.position, [-10, 2, 8], 0.02);
    expect(ortho.camera_position).toBeDefined();

    const back = await session.ok<Camera3D>("set_editor_camera", { projection: "perspective", fov: 50 });
    expect(back.projection).toBe("perspective");
    expect(back.fov).toBeCloseTo(50, 1);
    expectVec(back.pivot, pivot, 0.02);
    await session.ok("set_editor_camera", { fov: 70 });
  });

  it("frames a node with focus", async () => {
    const set = await session.ok<Camera3D>("set_editor_camera", { focus: ".", rotation_degrees: [-30, 45, 0] });
    expect(set.distance).toBeGreaterThan(0);
    const rotation = vec(set.rotation_degrees);
    expect(rotation[0]).toBeCloseTo(-30, 1);
    expect(rotation[1]).toBeCloseTo(45, 1);
  });

  it("refuses invalid combinations and values", async () => {
    const cases: Array<Record<string, unknown>> = [
      {},
      { rotation_degrees: [0, 0, 0], look_at: [0, 0, 0] },
      { focus: ".", position: [1, 1, 1] },
      { rotation_degrees: [0, 0, 10] },
      { rotation_degrees: [95, 0, 0] },
      { fov: 0.5 },
      { fov: 200 },
      { projection: "fisheye" },
      { distance: -1 },
      { position: [0, 0, 0], look_at: [0, 0, 0] },
      { position: [0, 0, 0], look_at: [0, 5, 0] },
      { zoom: 2 },
      { position: "not a vector" },
    ];
    for (const params of cases) {
      const error = await session.fail("set_editor_camera", params);
      expect(error.code, JSON.stringify(params)).toBe("invalid_params");
    }
    expect((await session.fail("set_editor_camera", { focus: "Nope" })).code).toBe("not_found");
  });
});

describe("get_editor_camera and set_editor_camera (2D)", () => {
  it("sets zoom and offset, switching to the 2D screen, and reads them back", async () => {
    const set = await session.ok<{ offset: string; zoom: number; main_screen?: string }>("set_editor_camera", {
      viewport: "2d",
      zoom: 2,
      offset: [100, -50],
    });
    expect(set.zoom).toBeCloseTo(2, 5);
    expectVec(set.offset, [100, -50], 0.6);
    expect(set.main_screen).toBe("2D");
    const read = await session.ok<{ offset: string; zoom: number }>("get_editor_camera", { viewport: "2d" });
    expect(read).toEqual({ offset: set.offset, zoom: set.zoom });
  });

  it("refuses 3D-only values and a zoom out of range", async () => {
    expect((await session.fail("set_editor_camera", { viewport: "2d", fov: 50 })).code).toBe("invalid_params");
    expect((await session.fail("set_editor_camera", { viewport: "2d", zoom: 0 })).code).toBe("invalid_params");
    expect((await session.fail("set_editor_camera", { viewport: "2d", zoom: 500 })).code).toBe("invalid_params");
    expect((await session.fail("get_editor_camera", { viewport: "4d" })).code).toBe("invalid_params");
  });
});
