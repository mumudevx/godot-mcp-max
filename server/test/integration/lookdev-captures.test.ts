import fs from "node:fs";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { EditorClient } from "../../src/bridge/editor-client.js";
import type { ServerConfig } from "../../src/config.js";
import type { ToolContext } from "../../src/tools/manifest.js";
import { analyzeImage, captureComparison, captureTimeSequence, captureTurntable, captureViewSet } from "../../src/tools/lookdev.js";
import { RichResult } from "../../src/tools/results.js";
import { dump } from "../helpers/node-tools.js";
import { ToolSession } from "../helpers/project-tools.js";

const BOX_SCENE = `[gd_scene format=3]

[sub_resource type="BoxMesh" id="BoxMesh_1"]
size = Vector3(2, 2, 2)

[node name="Prop" type="Node3D"]

[node name="Box" type="MeshInstance3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 1, 0)
mesh = SubResource("BoxMesh_1")
`;


// --- captures with generated images ----------------------------------------------------

/**
 * A headless editor draws nothing; with GODOT_MCP_MAX_TEST_SCREENSHOT=generated
 * the captures get a generated image per view instead (its colour follows
 * the camera's yaw and pitch, a white square in the middle grows with the
 * time), so everything around the render runs here: input, layout, files,
 * marks, particle and animation state, and that nothing is left changed.
 */
describe("captures with generated images", () => {
  let generated: ToolSession;
  let own: EditorClient;
  let gctx: ToolContext;

  const PARTICLES = `[gd_scene format=3]

[sub_resource type="ParticleProcessMaterial" id="Process"]
initial_velocity_min = 2.0
initial_velocity_max = 2.0

[sub_resource type="QuadMesh" id="Quad"]

[sub_resource type="Animation" id="Spin"]
length = 2.0
tracks/0/type = "value"
tracks/0/path = NodePath("Box:rotation")
tracks/0/interp = 1
tracks/0/keys = {"times": PackedFloat32Array(0, 2), "transitions": PackedFloat32Array(1, 1), "update": 0, "values": [Vector3(0, 0, 0), Vector3(0, 3, 0)]}

[sub_resource type="AnimationLibrary" id="Library"]
_data = {"spin": SubResource("Spin")}

[sub_resource type="BoxMesh" id="BoxMesh_1"]

[node name="Effects" type="Node3D"]

[node name="Sparks" type="GPUParticles3D" parent="."]
amount = 10
lifetime = 1.0
one_shot = true
explosiveness = 1.0
process_material = SubResource("Process")
draw_pass_1 = SubResource("Quad")

[node name="Box" type="MeshInstance3D" parent="."]
mesh = SubResource("BoxMesh_1")

[node name="Player" type="AnimationPlayer" parent="."]
libraries = {"": SubResource("Library")}
`;

  beforeAll(async () => {
    generated = await ToolSession.start(
      (dir) => {
        fs.mkdirSync(path.join(dir, "look"), { recursive: true });
        fs.writeFileSync(path.join(dir, "look", "prop.tscn"), BOX_SCENE);
        fs.writeFileSync(path.join(dir, "look", "effects.tscn"), PARTICLES);
      },
      { env: { GODOT_MCP_MAX_TEST_SCREENSHOT: "generated" } },
    );
    own = new EditorClient({ locateProject: () => generated.projectDir });
    gctx = { editor: own, config: {} as ServerConfig };
  });

  afterAll(async () => {
    own?.close();
    await generated?.stop();
  });

  const state = async (): Promise<unknown> => {
    const d = await dump(generated);
    return {
      nodes: d.nodes,
      history: d.history,
      unsaved: d.unsaved,
      selection: await generated.ok("get_editor_selection"),
      camera: await generated.ok("get_editor_camera"),
    };
  };

  async function unchanged<T>(what: string, fn: () => Promise<T>): Promise<T> {
    const before = await state();
    const result = await fn();
    expect(await state(), `${what} must leave the scene, history, selection and camera as they were`).toEqual(before);
    return result;
  }

  const file = (res: string): string => path.join(generated.projectDir, res.replace("res://", ""));

  it("capture_view_set: sheet size and cells, separate files at save_path, one image per view", async () => {
    await generated.ok("open_scene", { path: "res://look/prop.tscn" });
    await generated.ok("select_nodes", { paths: ["Box"] });
    const sheet = (await unchanged("view set", () =>
      captureViewSet.handler({ target: "Box", size: [100, 80], layout: "sheet", orthogonal: false, overlays: false, environment: "scene", max_size: 1024 } as never, gctx),
    )) as RichResult;
    expect(sheet.images).toHaveLength(1);
    expect(sheet.structured).toMatchObject({
      target: "Box",
      bounds: { center: [0, 1, 0], size: [2, 2, 2], found: true },
      layout: { kind: "sheet", count: 4, columns: 2, rows: 2, cell_size: [100, 80], gap: 4, scale: 1 },
      image_size: [204, 164],
      views: [
        { name: "front", yaw: 0, pitch: 0 },
        { name: "right", yaw: 90, pitch: 0 },
        { name: "top", yaw: 0, pitch: 90 },
        { name: "three_quarter", yaw: 45, pitch: 30 },
      ],
    });
    const separate = (await unchanged("view set separate", () =>
      captureViewSet.handler(
        { views: ["back", { yaw: 10, pitch: -20, distance: 5, name: "Low Angle" }], size: [64, 64], layout: "separate", orthogonal: true, overlays: false, environment: "neutral", max_size: 32, save_path: "res://shots/views.png" } as never,
        gctx,
      ),
    )) as RichResult;
    expect(separate.images).toHaveLength(2);
    expect(separate.structured).toMatchObject({
      saved: ["res://shots/views_back.png", "res://shots/views_low_angle.png"],
      image_size: [32, 32],
      views: [{ name: "back", yaw: 180 }, { name: "Low Angle", yaw: 10, pitch: -20, distance: 5 }],
      orthogonal: true,
      environment: "neutral",
    });
    for (const saved of separate.structured.saved as string[]) expect(fs.existsSync(file(saved))).toBe(true);
    const outside = path.join(path.dirname(generated.projectDir), `${path.basename(generated.projectDir)}_out`);
    try {
      const copied = (await captureViewSet.handler(
        { views: ["front", "left"], size: [32, 32], layout: "separate", orthogonal: false, overlays: false, environment: "scene", max_size: 1024, save_path: path.join(outside, "v.png") } as never,
        gctx,
      )) as RichResult;
      expect(copied.structured.saved).toEqual([path.join(outside, "v_front.png"), path.join(outside, "v_left.png")]);
      for (const saved of copied.structured.saved as string[]) expect(fs.existsSync(saved)).toBe(true);
    } finally {
      fs.rmSync(outside, { recursive: true, force: true });
    }
    expect((await generated.fail("capture_view_set", { overlays: true, environment: "neutral" })).code).toBe("invalid_params");
    expect((await generated.fail("capture_view_set", { target: "Nope" })).code).toBe("not_found");
  });

  it("frames particles with no geometry by their emitters, not their visibility box, and says so", async () => {
    await generated.ok("open_scene", { path: "res://look/effects.tscn" });
    const view = (await captureViewSet.handler(
      { target: "Sparks", views: ["front"], size: [80, 60], layout: "separate", orthogonal: false, overlays: false, environment: "scene", max_size: 1024 } as never,
      gctx,
    )) as RichResult;
    const result = view.structured as { bounds: { size: number[]; found: boolean; source: string }; notes: string[] };
    // A point emitter, 2 m/s for 1 s, a 1 m quad: about 2.5 m each way; the visibility box is 8 m.
    expect(result.bounds.found).toBe(true);
    expect(result.bounds.source).toBe("emitters");
    for (const side of result.bounds.size) {
      expect(side).toBeGreaterThan(4);
      expect(side).toBeLessThan(6);
    }
    expect(result.notes.join(" ")).toContain("Framed to the particle emitters");
    // A node with a mesh is framed to the mesh, without the note.
    const box = (await captureViewSet.handler(
      { target: "Box", views: ["front"], size: [80, 60], layout: "separate", orthogonal: false, overlays: false, environment: "scene", max_size: 1024 } as never,
      gctx,
    )) as RichResult;
    const boxResult = box.structured as { bounds: { size: number[]; source: string }; notes: string[] };
    expect(boxResult.bounds.source).toBe("geometry");
    expect(boxResult.bounds.size).toEqual([1, 1, 1]);
    expect(boxResult.notes.join(" ")).not.toContain("particle emitters");
  });

  it("capture_turntable: angles per frame; rotate light needs a light or sky in scene mode", async () => {
    await generated.ok("open_scene", { path: "res://look/prop.tscn" });
    const turned = (await unchanged("turntable", () =>
      captureTurntable.handler({ frames: 6, pitch: 10, rotate: "camera", layout: "sheet", environment: "scene", max_size: 1024, size: [40, 40] } as never, gctx),
    )) as RichResult;
    expect((turned.structured.views as Array<{ angle: number; yaw: number }>).map((v) => [v.angle, v.yaw])).toEqual([
      [0, 0], [60, 60], [120, 120], [180, 180], [240, 240], [300, 300],
    ]);
    expect(turned.structured).toMatchObject({ layout: { columns: 3, rows: 2 }, image_size: [128, 84] });
    const refused = await generated.fail("capture_turntable", { rotate: "light" });
    expect(refused.code).toBe("invalid_params");
    expect(refused.message).toContain("neither");
    const neutral = (await captureTurntable.handler({ frames: 2, pitch: 20, rotate: "light", layout: "sheet", environment: "neutral", max_size: 1024, size: [40, 40] } as never, gctx)) as RichResult;
    expect(neutral.structured).toMatchObject({ rotate: "light", turned: { kind: "studio_key_light" } });
    await generated.ok("setup_light_rig", { rig: "outdoor_sun" });
    const sun = (await unchanged("turntable light", () =>
      captureTurntable.handler({ frames: 4, pitch: 20, rotate: "light", layout: "sheet", environment: "scene", max_size: 1024, size: [40, 40] } as never, gctx),
    )) as RichResult;
    expect(sun.structured.turned).toEqual({ kind: "light", path: "LightRig/Sun" });
    await generated.ok("internal.undo");
  });

  it("capture_time_sequence: times, frames, particles and animations put back as they were", async () => {
    await generated.ok("open_scene", { path: "res://look/effects.tscn" });
    const sequence = (await unchanged("time sequence", () =>
      captureTimeSequence.handler({ times: [0, 0.5, 1.5], camera: { yaw: 30, pitch: 20, distance: 6 }, layout: "sheet", game: false, max_size: 1024, size: [48, 48] } as never, gctx),
    )) as RichResult;
    expect(sequence.structured).toMatchObject({
      frames: [{ time: 0, particles_alive: 10 }, { time: 0.5, particles_alive: 10 }, { time: 1.5, particles_alive: 0 }],
      targets: [{ path: "Sparks", kind: "GPUParticles3D" }, { path: "Player", kind: "AnimationPlayer", animation: "spin" }],
      camera: { kind: "view", yaw: 30, pitch: 20, distance: 6 },
      source: "editor",
      notes: [expect.stringContaining("preview sun"), expect.stringContaining("no WorldEnvironment")],
    });
    const spread = (await captureTimeSequence.handler({ target: "Player", duration: 2, frames: 5, layout: "separate", game: false, max_size: 1024, size: [24, 24] } as never, gctx)) as RichResult;
    expect((spread.structured.frames as Array<{ time: number }>).map((f) => f.time)).toEqual([0, 0.5, 1, 1.5, 2]);
    expect((spread.structured.camera as { kind: string }).kind).toBe("editor");
    expect(spread.images).toHaveLength(5);
    const natural = (await captureTimeSequence.handler({ target: "Sparks", layout: "sheet", game: false, max_size: 1024 } as never, gctx)) as RichResult;
    expect((natural.structured.frames as unknown[]).length).toBe(6);
    expect((await generated.fail("capture_time_sequence", { target: "Box" })).message).toContain("no particle systems or AnimationPlayers");
    expect((await generated.fail("capture_time_sequence", { target: "Player", animation: "jump" })).code).toBe("not_found");
    expect((await generated.fail("capture_time_sequence", { game: true })).code).toBe("game_not_running");
  });

  it("capture_comparison: a mark and a capture against it with nothing changed are identical; analyze_image reads a capture", async () => {
    await generated.ok("open_scene", { path: "res://look/prop.tscn" });
    const marked = (await unchanged("mark", () => captureComparison.handler({ mark: "start", capture: { view: "front", target: "Box" }, mode: "side_by_side", tolerance: 8, grid: 4, max_size: 1024 } as never, gctx))) as RichResult;
    expect(marked.structured).toMatchObject({ mark: "start", path: "res://.godot/mcp_max/lookdev/marks/start.png", width: 512, height: 512 });
    expect(marked.images).toHaveLength(1);
    const same = (await unchanged("against", () => captureComparison.handler({ against: "start", mode: "all", tolerance: 8, grid: 4, max_size: 1024 } as never, gctx))) as RichResult;
    expect(same.structured).toMatchObject({ identical: true, changed_fraction: 0, before: { source: "mark", mark: "start" }, after: { source: "capture" } });
    expect((same.structured.images as Array<{ width: number }>)[0]!.width).toBe(1024);
    const views = (await captureComparison.handler({ before: { capture: { view: "front" } }, after: { capture: { view: "right" } }, mode: "split", tolerance: 8, grid: 4, max_size: 1024 } as never, gctx)) as RichResult;
    expect(views.structured.changed_fraction as number).toBeGreaterThan(0.5);
    const analysis = await analyzeImage.handler({ source: "editor", capture: { view: "top", size: [64, 64] }, grid: [2, 2] } as never, gctx);
    expect(analysis).toMatchObject({ size: [64, 64], image: { source: "editor" }, grid: [[expect.any(Number), expect.any(Number)], [expect.any(Number), expect.any(Number)]] });
  });
});
