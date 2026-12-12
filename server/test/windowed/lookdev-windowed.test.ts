import fs from "node:fs";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { EditorClient } from "../../src/bridge/editor-client.js";
import type { ServerConfig } from "../../src/config.js";
import { analyzeImage, captureComparison, captureTimeSequence, captureTurntable, captureViewSet } from "../../src/tools/lookdev.js";
import type { ToolContext } from "../../src/tools/manifest.js";
import { RichResult } from "../../src/tools/results.js";
import { BLUE, expectColor, GREEN, readPixels, RED } from "../helpers/pixel-tools.js";
import type { ToolSession } from "../helpers/project-tools.js";
import { dump } from "../helpers/node-tools.js";
import { playGame, startRuntimeSession, RUNTIME_ALLOWED_ERRORS } from "../helpers/runtime-tools.js";
import { retryNotDrawing, WINDOWED } from "../helpers/windowed.js";

// Real pixels for the look-dev captures: a windowed editor opens on the
// screen for a minute. Run only with GODOT_MCP_MAX_WINDOWED_TESTS=1. Every
// capture is followed by a check that the scene, its undo history, its
// unsaved state, the selection and the editor's view camera are as they were.

const unshaded = (id: string, color: string): string =>
  `[sub_resource type="StandardMaterial3D" id="${id}"]\nshading_mode = 0\nalbedo_color = Color(${color})\n`;

// A cube whose front half (+Z) is red and back half blue, with a green box on
// its right (+X) side, and a light the unshaded boxes ignore.
const CUBE = `[gd_scene format=3]

[sub_resource type="BoxMesh" id="Half"]
size = Vector3(2, 2, 1)

[sub_resource type="BoxMesh" id="Small"]
size = Vector3(0.6, 0.6, 0.6)

${unshaded("Red", "1, 0, 0, 1")}
${unshaded("Blue", "0, 0, 1, 1")}
${unshaded("Green", "0, 1, 0, 1")}
[node name="Cube" type="Node3D"]

[node name="Front" type="MeshInstance3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0.5)
mesh = SubResource("Half")
material_override = SubResource("Red")

[node name="Back" type="MeshInstance3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, -0.5)
mesh = SubResource("Half")
material_override = SubResource("Blue")

[node name="Side" type="MeshInstance3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 1.3, 0, 0)
mesh = SubResource("Small")
material_override = SubResource("Green")

[node name="Sun" type="DirectionalLight3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 0.5, 0.866, 0, -0.866, 0.5, 0, 4, 0)
`;

// A shaded grey ball at night: no light, a black background and almost no
// ambient light.
const DARK = `[gd_scene format=3]

[sub_resource type="Environment" id="Night"]
background_mode = 1
background_color = Color(0, 0, 0, 1)
ambient_light_source = 2
ambient_light_color = Color(0.05, 0.05, 0.08, 1)
ambient_light_energy = 0.5

[sub_resource type="SphereMesh" id="Ball"]
radius = 1.0
height = 2.0

[sub_resource type="StandardMaterial3D" id="Grey"]
albedo_color = Color(0.8, 0.8, 0.8, 1)

[node name="Dark" type="Node3D"]

[node name="Ball" type="MeshInstance3D" parent="."]
mesh = SubResource("Ball")
material_override = SubResource("Grey")

[node name="WorldEnvironment" type="WorldEnvironment" parent="."]
environment = SubResource("Night")
`;

// A one-shot burst of white unshaded quads flying out at 3 m/s for 1 s.
const BURST = `[gd_scene format=3]

[sub_resource type="ParticleProcessMaterial" id="Process"]
direction = Vector3(0, 1, 0)
spread = 180.0
initial_velocity_min = 3.0
initial_velocity_max = 3.0
gravity = Vector3(0, 0, 0)

[sub_resource type="StandardMaterial3D" id="White"]
shading_mode = 0
albedo_color = Color(1, 1, 1, 1)
billboard_mode = 1

[sub_resource type="QuadMesh" id="Quad"]
material = SubResource("White")
size = Vector2(0.15, 0.15)

[node name="Burst" type="Node3D"]

[node name="Sparks" type="GPUParticles3D" parent="."]
amount = 64
lifetime = 1.0
one_shot = true
explosiveness = 1.0
visibility_aabb = AABB(-3.5, -3.5, -3.5, 7, 7, 7)
process_material = SubResource("Process")
draw_pass_1 = SubResource("Quad")

[node name="Camera" type="Camera3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 9)
`;

const CUBE_SCENE = "res://look/cube.tscn";
const DARK_SCENE = "res://look/dark.tscn";
const BURST_SCENE = "res://look/burst.tscn";

describe.skipIf(!WINDOWED)("look-dev captures in a windowed editor", () => {
  let session: ToolSession;
  let client: EditorClient;
  let ctx: ToolContext;

  beforeAll(async () => {
    session = await startRuntimeSession({
      headlessEditor: false,
      headlessGame: false,
      mutate: (dir) => {
        fs.mkdirSync(path.join(dir, "look"), { recursive: true });
        fs.writeFileSync(path.join(dir, "look", "cube.tscn"), CUBE);
        fs.writeFileSync(path.join(dir, "look", "dark.tscn"), DARK);
        fs.writeFileSync(path.join(dir, "look", "burst.tscn"), BURST);
      },
    });
    client = new EditorClient({ locateProject: () => session.projectDir });
    ctx = { editor: client, config: {} as ServerConfig };
  });

  afterAll(async () => {
    client?.close();
    if (session?.editor.running) await session.raw("stop_scene");
    await session?.stop(RUNTIME_ALLOWED_ERRORS);
  });

  /** What a capture must leave as it was. */
  const state = async (): Promise<unknown> => {
    const d = await dump(session);
    return {
      nodes: d.nodes,
      history: d.history,
      unsaved: d.unsaved,
      unsavedState: await session.ok("get_unsaved_state"),
      selection: await session.ok("get_editor_selection"),
      camera: await session.ok("get_editor_camera"),
    };
  };

  /** Runs a capture and checks that it changed nothing. */
  async function unchanged<T>(what: string, fn: () => Promise<T>): Promise<T> {
    const before = await state();
    const result = await fn();
    expect(await state(), `${what} must leave the scene, history, selection and camera as they were`).toEqual(before);
    return result;
  }

  const projectFile = (res: string): string => path.join(session.projectDir, res.replace("res://", ""));

  const imagesOf = (result: unknown): Array<{ path: string; width: number; height: number; label: string }> => {
    expect(result).toBeInstanceOf(RichResult);
    return (result as RichResult).structured.images as Array<{ path: string; width: number; height: number; label: string }>;
  };

  const analyze = async (args: Record<string, unknown>): Promise<Record<string, any>> =>
    (await analyzeImage.handler({ grid: [4, 4], ...args } as never, ctx)) as Record<string, any>;

  it("capture_view_set: a labelled sheet of the right size; front shows red, back blue, right the green box; overlays stay out", async () => {
    await session.ok("open_scene", { path: CUBE_SCENE });
    await session.ok("select_nodes", { paths: ["Front"] });
    await session.ok("set_editor_camera", { position: [3, 2, 5], look_at: [0, 0, 0] });
    const sheet = await unchanged("capture_view_set", () =>
      captureViewSet.handler({ size: [200, 150], layout: "sheet", orthogonal: false, overlays: false, environment: "scene", max_size: 1024 } as never, ctx),
    );
    const rich = sheet as RichResult;
    expect(rich.images).toHaveLength(1);
    expect(rich.structured).toMatchObject({
      layout: { kind: "sheet", count: 4, columns: 2, rows: 2, cell_size: [200, 150] },
      image_size: [404, 304],
      views: [{ name: "front" }, { name: "right" }, { name: "top" }, { name: "three_quarter" }],
    });
    expect(Buffer.from(rich.images[0]!.data, "base64").subarray(1, 4).toString()).toBe("PNG");

    const separate = await unchanged("capture_view_set separate", () =>
      captureViewSet.handler(
        { views: ["front", "back", "right", { yaw: 30, pitch: 10, name: "custom" }], size: [160, 160], layout: "separate", orthogonal: false, overlays: false, environment: "scene", max_size: 1024 } as never,
        ctx,
      ),
    );
    const files = imagesOf(separate);
    expect(files.map((f) => f.label)).toEqual(["front", "back", "right", "custom"]);
    expect((separate as RichResult).images).toHaveLength(4);
    const centre = async (file: string): Promise<[number, number, number]> =>
      (await readPixels(session, file, [[0.5, 0.5]])).pixels[0] as [number, number, number];
    expectColor(await centre(files[0]!.path), RED, 40, "the front view's centre");
    expectColor(await centre(files[1]!.path), BLUE, 40, "the back view's centre");
    expectColor(await centre(files[2]!.path), GREEN, 40, "the right view's centre");
    const views = await captureComparison.handler({ before: files[0]!.path, after: files[2]!.path, mode: "diff", tolerance: 8, grid: 4, max_size: 512 } as never, ctx);
    expect(((views as RichResult).structured.changed_fraction as number)).toBeGreaterThan(0.1);

    // Overlays: the editor's grid, gizmos and selection outline show only when asked for.
    const clean = imagesOf(await unchanged("overlays false", () =>
      captureViewSet.handler({ views: [{ yaw: 20, pitch: 35, distance: 9 }], size: [256, 256], layout: "separate", orthogonal: false, overlays: false, environment: "scene", max_size: 1024 } as never, ctx),
    ))[0]!;
    const overlaid = imagesOf(await unchanged("overlays true", () =>
      captureViewSet.handler({ views: [{ yaw: 20, pitch: 35, distance: 9 }], size: [256, 256], layout: "separate", orthogonal: false, overlays: true, environment: "scene", max_size: 1024 } as never, ctx),
    ))[0]!;
    const difference = (await captureComparison.handler({ before: clean.path, after: overlaid.path, mode: "diff", tolerance: 8, grid: 4, max_size: 512 } as never, ctx)) as RichResult;
    expect(difference.structured.changed_fraction as number, "the grid and gizmos are drawn only with overlays").toBeGreaterThan(0.01);
    // Without overlays the background around the cube is one flat colour.
    const corners = await readPixels(session, clean.path, [[0.03, 0.97], [0.97, 0.97], [0.5, 0.97], [0.03, 0.6]]);
    for (const pixel of corners.pixels.slice(1)) expectColor(pixel, corners.pixels[0]!, 3, "background without overlays");
  });

  it("environment neutral renders the target alone; orthogonal views work", async () => {
    await session.ok("open_scene", { path: CUBE_SCENE });
    const neutral = imagesOf(await unchanged("neutral", () =>
      captureViewSet.handler({ target: "Side", views: ["front"], size: [128, 128], layout: "separate", orthogonal: true, overlays: false, environment: "neutral", max_size: 1024 } as never, ctx),
    ));
    const pixels = await readPixels(session, neutral[0]!.path, [[0.5, 0.5]], { color: RED, tolerance: 60 });
    expectColor(pixels.pixels[0], GREEN, 40, "the green box in the studio");
    expect(pixels.found?.count ?? 0, "the rest of the scene is not in the studio").toBe(0);
  });

  it("capture_turntable: camera frames differ; rotating the light changes the ball's brightness frame to frame and puts the light back", async () => {
    await session.ok("open_scene", { path: DARK_SCENE });
    await session.ok("setup_light_rig", { rig: "three_point", target: "Ball" });
    const turned = await unchanged("turntable light", () =>
      captureTurntable.handler({ frames: 4, pitch: 0, rotate: "light", size: [128, 128], layout: "separate", environment: "scene", max_size: 1024 } as never, ctx),
    );
    expect((turned as RichResult).structured).toMatchObject({ rotate: "light", turned: { kind: "light", path: "LightRig/Key" } });
    const means: number[] = [];
    for (const file of imagesOf(turned)) means.push((await analyze({ image: file.path, region: { x: 32, y: 32, width: 64, height: 64 } })).luminance.mean);
    expect(Math.max(...means) - Math.min(...means), `ball brightness per frame: ${means.join(", ")}`).toBeGreaterThan(0.05);
    const camera = await unchanged("turntable camera", () =>
      captureTurntable.handler({ frames: 3, pitch: 20, rotate: "camera", size: [128, 128], layout: "sheet", environment: "scene", max_size: 1024 } as never, ctx),
    );
    expect((camera as RichResult).structured).toMatchObject({
      layout: { kind: "sheet", count: 3, columns: 2, rows: 2 },
      image_size: [260, 260],
      views: [{ angle: 0 }, { angle: 120 }, { angle: 240 }],
    });
    await session.ok("internal.undo");
  });

  it("capture_time_sequence: a burst has more lit pixels mid-life than at 0 and none after its lifetime; the particles are put back", async () => {
    await session.ok("open_scene", { path: BURST_SCENE });
    const sequence = await unchanged("time sequence", () =>
      captureTimeSequence.handler({ target: "Sparks", times: [0, 0.5, 1.5], camera: "front", size: [200, 200], layout: "separate", game: false, max_size: 1024 } as never, ctx),
    );
    const structured = (sequence as RichResult).structured as { frames: Array<{ time: number; particles_alive?: number }> };
    expect(structured.frames).toEqual([{ time: 0, particles_alive: 64 }, { time: 0.5, particles_alive: 64 }, { time: 1.5, particles_alive: 0 }]);
    const lit: number[] = [];
    for (const file of imagesOf(sequence)) lit.push((await readPixels(session, file.path, [], { color: [255, 255, 255], tolerance: 60 })).found?.count ?? 0);
    expect(lit[1]!, `lit pixels at 0, 0.5 and 1.5 s: ${lit.join(", ")}`).toBeGreaterThan(lit[0]! * 2);
    expect(lit[1]!).toBeGreaterThan(200);
    expect(lit[2]!).toBe(0);
  });

  it("capture_time_sequence with game: true restarts the burst in the running game and grabs its frames", async () => {
    await playGame(session, BURST_SCENE);
    try {
      const sequence = (await retryNotDrawing("capture_time_sequence game", () =>
        captureTimeSequence.handler({ target: "Sparks", times: [0, 0.4], layout: "separate", game: true, max_size: 1024, size: [200, 200] } as never, ctx),
      )) as RichResult;
      const frames = sequence.structured.frames as Array<{ time: number; actual_time: number; particles_alive?: number }>;
      expect(frames.map((f) => f.time)).toEqual([0, 0.4]);
      expect(frames[1]!.actual_time).toBeGreaterThanOrEqual(0.4);
      expect(frames[1]!.actual_time).toBeLessThan(1.5);
      expect(sequence.structured).toMatchObject({ source: "game", camera: { kind: "game" }, targets: [{ path: "/root/Burst/Sparks" }] });
      expect(sequence.images).toHaveLength(2);
      const lit: number[] = [];
      for (const file of imagesOf(sequence)) lit.push((await readPixels(session, file.path, [], { color: [255, 255, 255], tolerance: 60 })).found?.count ?? 0);
      expect(lit[1]!, `lit pixels at 0 and 0.4 s: ${lit.join(", ")}`).toBeGreaterThan(lit[0]!);
    } finally {
      await session.ok("stop_scene");
    }
  });

  it("capture_comparison: mark, change, compare against the mark with the same camera; an unchanged scene compares as the same", async () => {
    await session.ok("open_scene", { path: CUBE_SCENE });
    await session.ok("set_editor_camera", { position: [0, 0, 6], look_at: [0, 0, 0] });
    const marked = await unchanged("mark", () => captureComparison.handler({ mark: "cube", mode: "side_by_side", tolerance: 8, grid: 4, max_size: 1024 } as never, ctx));
    expect((marked as RichResult).structured).toMatchObject({ mark: "cube", path: "res://.godot/mcp_max/lookdev/marks/cube.png" });
    expect((marked as RichResult).images).toHaveLength(1);
    // The view camera moves: against still uses the camera of the mark.
    await session.ok("set_editor_camera", { position: [5, 5, 5], look_at: [0, 0, 0] });
    const same = (await unchanged("against", () => captureComparison.handler({ against: "cube", mode: "all", tolerance: 8, grid: 4, max_size: 1024 } as never, ctx))) as RichResult;
    expect(same.structured.changed_fraction as number).toBeLessThan(0.002);
    await session.ok("set_material_3d", { path: "Front", properties: { color: "#ffff00" } });
    const changed = (await captureComparison.handler({ against: "cube", mode: "split", tolerance: 8, grid: 4, max_size: 1024, save_path: "res://shots/split.png" } as never, ctx)) as RichResult;
    expect(changed.structured.changed_fraction as number).toBeGreaterThan(0.05);
    expect(changed.structured.saved).toEqual(["res://shots/split.png"]);
    expect(fs.existsSync(projectFile("res://shots/split.png"))).toBe(true);
    await session.ok("internal.undo");
  });

  it("the lighting loop: a dark scene reads as too dark; after setup_light_rig it no longer does", async () => {
    await session.ok("open_scene", { path: DARK_SCENE });
    // The ball, framed by its bounds, covers the middle of the image.
    const view = { view: "front", target: "Ball", size: [256, 256] };
    const ball = { x: 104, y: 104, width: 48, height: 48 };
    const before = await unchanged("analyze", () => analyze({ source: "editor", capture: view, region: ball }));
    expect(before.image.source).toBe("editor");
    expect(before.findings.map((f: { what: string }) => f.what).join("\n")).toContain("too dark");
    await session.ok("setup_light_rig", { rig: "studio_soft", target: "Ball" });
    const after = await analyze({ source: "editor", capture: view, region: ball });
    expect(after.luminance.mean).toBeGreaterThan(before.luminance.mean + 0.05);
    expect(after.findings.map((f: { what: string }) => f.what).join("\n")).not.toContain("too dark");
    await session.ok("internal.undo");
  });
});
