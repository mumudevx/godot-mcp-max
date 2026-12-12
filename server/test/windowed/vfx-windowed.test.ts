import fs from "node:fs";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { BUNDLED_LIBRARY, readRecipes, readTemplates } from "../../src/tools/vfx-catalogue.js";
import { readPixels, type Rgb } from "../helpers/pixel-tools.js";
import type { ToolSession } from "../helpers/project-tools.js";
import { playGame, startRuntimeSession, RUNTIME_ALLOWED_ERRORS } from "../helpers/runtime-tools.js";
import { retryNotDrawing, WINDOWED } from "../helpers/windowed.js";

// Real pixels for the shader and effect library: a windowed editor opens on
// the screen for a few minutes. Run only with GODOT_MCP_MAX_WINDOWED_TESTS=1.
// Every template is rendered against the plain material, every recipe over
// its life, and a one-shot effect spawned in the game must report finished
// and free itself. The suite's log check fails on any shader or engine error.

const TEMPLATES = readTemplates(BUNDLED_LIBRARY);
const RECIPES = readRecipes(BUNDLED_LIBRARY);

// A lit stage: a ball, a panel in front of a striped box, a tall quad, a
// floor quad and a pool.
const STAGE_3D = `[gd_scene format=3]

[sub_resource type="Environment" id="Env"]
background_mode = 1
background_color = Color(0.45, 0.55, 0.7, 1)
ambient_light_source = 2
ambient_light_color = Color(0.6, 0.62, 0.66, 1)
ambient_light_energy = 0.5

[sub_resource type="PlaneMesh" id="GroundMesh"]
size = Vector2(40, 40)

[sub_resource type="StandardMaterial3D" id="Grey"]
albedo_color = Color(0.7, 0.7, 0.7, 1)

[sub_resource type="StandardMaterial3D" id="GroundMat"]
albedo_color = Color(0.4, 0.38, 0.35, 1)

[sub_resource type="SphereMesh" id="BallMesh"]
radius = 0.8
height = 1.6

[sub_resource type="CylinderMesh" id="PillarMesh"]
top_radius = 0.06
bottom_radius = 0.18
height = 2.0
rings = 16

[sub_resource type="QuadMesh" id="PanelMesh"]
size = Vector2(2, 2)

[sub_resource type="QuadMesh" id="TallMesh"]
size = Vector2(1.2, 4)

[sub_resource type="QuadMesh" id="FloorMesh"]
size = Vector2(3, 3)
orientation = 1

[sub_resource type="BoxMesh" id="StripeMesh"]
size = Vector3(2.4, 2, 0.2)

[sub_resource type="Gradient" id="StripeGrad"]
offsets = PackedFloat32Array(0, 0.5, 0.51, 1)
colors = PackedColorArray(0.9, 0.3, 0.2, 1, 0.9, 0.3, 0.2, 1, 0.95, 0.9, 0.8, 1, 0.95, 0.9, 0.8, 1)

[sub_resource type="GradientTexture2D" id="StripeTex"]
gradient = SubResource("StripeGrad")
width = 64
height = 8

[sub_resource type="StandardMaterial3D" id="StripeMat"]
albedo_texture = SubResource("StripeTex")
uv1_scale = Vector3(8, 1, 1)

[sub_resource type="PlaneMesh" id="PoolMesh"]
size = Vector2(5, 5)
subdivide_width = 48
subdivide_depth = 48

[sub_resource type="SphereMesh" id="RockMesh"]
radius = 0.9
height = 1.8

[node name="Stage" type="Node3D"]

[node name="Env" type="WorldEnvironment" parent="."]
environment = SubResource("Env")

[node name="Sun" type="DirectionalLight3D" parent="."]
transform = Transform3D(0.866, -0.354, 0.354, 0, 0.707, 0.707, -0.5, -0.612, 0.612, 0, 6, 0)

[node name="Ground" type="MeshInstance3D" parent="."]
mesh = SubResource("GroundMesh")
material_override = SubResource("GroundMat")

[node name="Ball" type="MeshInstance3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0.6, 0)
mesh = SubResource("BallMesh")
material_override = SubResource("Grey")

[node name="Pillar" type="MeshInstance3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 4, 1, 0)
mesh = SubResource("PillarMesh")
material_override = SubResource("Grey")

[node name="Stripes" type="MeshInstance3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, -4, 1, -1)
mesh = SubResource("StripeMesh")
material_override = SubResource("StripeMat")

[node name="Panel" type="MeshInstance3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, -4, 1.1, 0)
mesh = SubResource("PanelMesh")
material_override = SubResource("Grey")

[node name="Tall" type="MeshInstance3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, -8, 2, 0)
mesh = SubResource("TallMesh")
material_override = SubResource("Grey")

[node name="FloorQuad" type="MeshInstance3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 8, 0.02, 0)
mesh = SubResource("FloorMesh")
material_override = SubResource("Grey")

[node name="Rock" type="MeshInstance3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 0.8, 0.35, 8.6)
mesh = SubResource("RockMesh")
material_override = SubResource("GroundMat")

[node name="Pool" type="MeshInstance3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0.6, 8)
mesh = SubResource("PoolMesh")
material_override = SubResource("Grey")

[node name="Camera" type="Camera3D" parent="."]
transform = Transform3D(0.94, -0.13, 0.32, 0, 0.93, 0.37, -0.34, -0.35, 0.87, 1.3, 2.2, 3.6)
current = true
`;

// Sprites of four flat bands (red, green, blue, yellow), one per 2D template.
const SPRITE_COUNT = 8;
const STAGE_2D = (): string => {
  let nodes = "";
  for (let i = 0; i < SPRITE_COUNT; i++) {
    nodes += `\n[node name="Sprite${i}" type="Sprite2D" parent="."]\nposition = Vector2(${100 + i * 150}, 300)\nscale = Vector2(2, 2)\ntexture = SubResource("Bands")\n`;
  }
  return `[gd_scene format=3]

[sub_resource type="Gradient" id="BandGrad"]
interpolation_mode = 1
offsets = PackedFloat32Array(0, 0.25, 0.5, 0.75)
colors = PackedColorArray(1, 0, 0, 1, 0, 1, 0, 1, 0, 0, 1, 1, 1, 1, 0, 1)

[sub_resource type="GradientTexture2D" id="Bands"]
gradient = SubResource("BandGrad")
width = 48
height = 48
fill_to = Vector2(0, 1)

[node name="Stage2D" type="Node2D"]
texture_filter = 1

[node name="Back" type="ColorRect" parent="."]
offset_right = 1280.0
offset_bottom = 720.0
color = Color(0.25, 0.3, 0.38, 1)
${nodes}`;
};

// Flat dark backgrounds for the effects: every pixel that differs from the
// background is the effect. (The 3D background colour renders darker than
// its value: the captures draw it through the scene's tonemapping.)
const BACK_3D: Rgb = [1, 1, 2];
const RANGE_3D = `[gd_scene format=3]

[sub_resource type="Environment" id="Env"]
background_mode = 1
background_color = Color(0.05, 0.05, 0.07, 1)
ambient_light_source = 2
ambient_light_color = Color(0.5, 0.5, 0.55, 1)
volumetric_fog_enabled = true
volumetric_fog_density = 0.0

[node name="Range" type="Node3D"]

[node name="Env" type="WorldEnvironment" parent="."]
environment = SubResource("Env")

[node name="Sun" type="DirectionalLight3D" parent="."]
transform = Transform3D(0.866, -0.354, 0.354, 0, 0.707, 0.707, -0.5, -0.612, 0.612, 0, 6, 0)
`;

const BACK_2D: Rgb = [20, 22, 30];
const RANGE_2D = `[gd_scene format=3]

[node name="Range2D" type="Node2D"]

[node name="Back" type="ColorRect" parent="."]
offset_right = 1280.0
offset_bottom = 720.0
color = Color(0.0784, 0.0863, 0.1176, 1)

[node name="Camera" type="Camera2D" parent="."]
position = Vector2(640, 360)
`;

// Spawns a one-shot effect from its scene and reports its signal and its end.
const SPAWNER = `extends Node3D


func _ready() -> void:
	var effect: Node = (load("res://vfx/spawned_spark.tscn") as PackedScene).instantiate()
	effect.connect("finished", func() -> void: print("VFX_FINISHED"))
	effect.tree_exited.connect(func() -> void: print("VFX_FREED"))
	add_child(effect)
`;

const SPAWN_SCENE = `[gd_scene format=3]

[ext_resource type="Script" path="res://range/spawner.gd" id="1"]

[node name="Spawn" type="Node3D"]
script = ExtResource("1")

[node name="Camera" type="Camera3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0.5, 4)
`;

// Swings a fire_trail from side to side across the view (or holds it still) in the game.
const MOVER = `extends Node3D

@export var swing: float = 0.0

var _time: float = 0.0


func _ready() -> void:
	var effect: Node = (load("res://vfx/trail.tscn") as PackedScene).instantiate()
	add_child(effect)


func _process(delta: float) -> void:
	_time += delta
	position.x = swing * sin(_time * 2.0)
`;

const TRAIL_SCENE = (swing: number): string => `[gd_scene format=3]

[ext_resource type="Script" path="res://range/mover.gd" id="1"]

[sub_resource type="Environment" id="Env"]
background_mode = 1
background_color = Color(0, 0, 0, 1)

[node name="Trail" type="Node3D"]

[node name="Env" type="WorldEnvironment" parent="."]
environment = SubResource("Env")

[node name="Mover" type="Node3D" parent="."]
script = ExtResource("1")
swing = ${swing}

[node name="Camera" type="Camera3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0.5, 7)
`;

/** Where each 3D template goes, with values that make it show. */
const TARGETS: Record<string, [string, Record<string, unknown>?]> = {
  vertex_wind: ["Pillar"],
  distortion: ["Panel"],
  soft_particle_additive: ["Panel"],
  portal_swirl: ["Panel"],
  soft_glow: ["Panel"],
  shockwave: ["FloorQuad"],
  light_shaft: ["Tall"],
  lightning_bolt: ["Tall"],
  water_stylized: ["Pool"],
  water_simple: ["Pool"],
  hit_flash: ["Ball", { flash: 0.6 }],
  outline: ["Ball", { edge_width: 0.06 }],
};
const VIEWS: Record<string, { yaw: number; pitch: number }> = {
  Ball: { yaw: 25, pitch: 15 }, Pillar: { yaw: 20, pitch: 10 }, Panel: { yaw: 15, pitch: 8 }, Tall: { yaw: 10, pitch: 5 },
  FloorQuad: { yaw: 20, pitch: 45 }, Pool: { yaw: 20, pitch: 35 },
};

/** Distance of the 3D recipe cameras, in metres. */
const DISTANCES: Record<string, number> = {
  explosion: 9, hit_spark: 2.5, muzzle_flash: 2, dust_puff: 4, shockwave: 8, campfire: 5, torch: 3, fire_trail: 4,
  aura: 5, portal: 6, heal: 5, pickup_sparkle: 3, energy_orb: 3, lightning_flash: 12, rain: 14, snow: 14, fog_bank: 14,
  dust_motes: 6, fireflies: 8, falling_leaves: 10, god_rays: 9,
};

const GRID = 24;
const GRID_POINTS: Array<[number, number]> = [];
for (let y = 0; y < GRID; y++) for (let x = 0; x < GRID; x++) GRID_POINTS.push([(x + 0.5) / GRID, (y + 0.5) / GRID]);

/** Mean of the largest channel difference over the points. */
function meanDiff(a: Rgb[], b: Rgb[]): number {
  let sum = 0;
  for (let i = 0; i < a.length; i++) sum += Math.max(...a[i]!.map((v, c) => Math.abs(v - b[i]![c]!)));
  return sum / a.length;
}

const brightness = (c: Rgb): number => (c[0] + c[1] + c[2]) / 3;

interface Image {
  path: string;
  width: number;
  height: number;
}

describe.skipIf(!WINDOWED)("the shader and effect library in a windowed editor", () => {
  let session: ToolSession;

  beforeAll(async () => {
    session = await startRuntimeSession({
      headlessEditor: false,
      headlessGame: false,
      mutate: (dir) => {
        fs.mkdirSync(path.join(dir, "stage"), { recursive: true });
        fs.mkdirSync(path.join(dir, "range"), { recursive: true });
        fs.writeFileSync(path.join(dir, "stage", "s3.tscn"), STAGE_3D);
        fs.writeFileSync(path.join(dir, "stage", "s2.tscn"), STAGE_2D());
        fs.writeFileSync(path.join(dir, "range", "r3.tscn"), RANGE_3D);
        fs.writeFileSync(path.join(dir, "range", "r2.tscn"), RANGE_2D);
        fs.writeFileSync(path.join(dir, "range", "spawner.gd"), SPAWNER);
        fs.writeFileSync(path.join(dir, "range", "spawn.tscn"), SPAWN_SCENE);
        fs.writeFileSync(path.join(dir, "range", "mover.gd"), MOVER);
        fs.writeFileSync(path.join(dir, "range", "trail_still.tscn"), TRAIL_SCENE(0));
        fs.writeFileSync(path.join(dir, "range", "trail_moving.tscn"), TRAIL_SCENE(3));
      },
    });
  });

  afterAll(async () => {
    if (session?.editor.running) await session.raw("stop_scene");
    await session?.stop(RUNTIME_ALLOWED_ERRORS);
  });

  const capture = async (node: string): Promise<Image> => {
    // The editor may still switch to the project's main scene just after it
    // starts, even after this open_scene: then the node is not found, and the
    // scene is opened again once.
    const args = { target: node, views: [{ ...VIEWS[node]! }], size: [240, 180], layout: "separate", environment: "scene" };
    await session.ok("open_scene", { path: "res://stage/s3.tscn" });
    const first = await session.raw("capture_view_set", args);
    if (!first.ok && (first.error as { code?: string } | undefined)?.code === "not_found") {
      console.log(`[windowed retry] ${node} not found: the editor had switched scenes; opening s3 again`);
      await new Promise((resolve) => setTimeout(resolve, 500));
      await session.ok("open_scene", { path: "res://stage/s3.tscn" });
    } else if (first.ok) {
      return (first.result as { images: Image[] }).images[0]!;
    }
    const result = await retryNotDrawing("capture_view_set", () => session.ok<{ images: Image[] }>("capture_view_set", args));
    return result.images[0]!;
  };
  const grid = async (image: Image): Promise<Rgb[]> => (await readPixels(session, image.path, GRID_POINTS)).pixels;
  /** Pixels of an image that differ from a flat background colour. */
  const effectPixels = async (image: Image, back: Rgb): Promise<number> =>
    image.width * image.height - ((await readPixels(session, image.path, [], { color: back, tolerance: 12 })).found?.count ?? 0);

  it("every 3D template changes the render of the plain material; dissolve, hit_flash and outline do what they say", async () => {
    await session.ok("open_scene", { path: "res://stage/s3.tscn" });
    const plain: Record<string, Rgb[]> = {};
    for (const node of Object.keys(VIEWS)) plain[node] = await grid(await capture(node));
    const weak: string[] = [];
    for (const template of TEMPLATES.filter((t) => t.for === "3d")) {
      const [node, params] = TARGETS[template.name] ?? ["Ball"];
      await session.ok("create_shader_from_template", { template: template.name, assign_to: node, params: params ?? {}, overwrite: true });
      const diff = meanDiff(await grid(await capture(node)), plain[node]!);
      if (diff < 2) weak.push(`${template.name} (${diff.toFixed(2)})`);
      await session.ok("internal.undo");
    }
    expect(weak, "templates whose render equals the plain material").toEqual([]);

    // Dissolve: whole at 0, gone at 1 (the render equals the scene without the ball).
    // Fully transparent (not hidden, which would change how the capture frames the ball).
    await session.ok("update_property", { path: "Ball", properties: { transparency: 1, cast_shadow: 0 } });
    const empty = await grid(await capture("Ball"));
    await session.ok("internal.undo");
    const whole = meanDiff(plain.Ball!, empty);
    await session.ok("create_shader_from_template", { template: "dissolve", assign_to: "Ball", params: { progress: 0 }, overwrite: true });
    let wholeDiff = meanDiff(await grid(await capture("Ball")), empty);
    // Once in several runs the first capture after the new material showed no
    // ball at all (the material not drawn yet); a second capture shows it.
    if (wholeDiff <= whole * 0.8) wholeDiff = meanDiff(await grid(await capture("Ball")), empty);
    expect(wholeDiff, "dissolve at 0 shows the whole ball").toBeGreaterThan(whole * 0.8);
    await session.ok("internal.undo");
    await session.ok("create_shader_from_template", { template: "dissolve", assign_to: "Ball", params: { progress: 1 }, overwrite: true });
    expect(meanDiff(await grid(await capture("Ball")), empty), "dissolve at 1 leaves nothing").toBeLessThan(2);
    await session.ok("internal.undo");

    // Hit flash at 1: the ball is the flash colour.
    await session.ok("create_shader_from_template", { template: "hit_flash", assign_to: "Ball", params: { flash: 1, flash_color: "#ff3030" }, overwrite: true });
    const flashed = (await readPixels(session, (await capture("Ball")).path, [[0.5, 0.5], [0.45, 0.55]])).pixels;
    for (const pixel of flashed) {
      expect(pixel[0], `flashed pixel ${pixel.join(",")}`).toBeGreaterThan(200);
      expect(Math.max(pixel[1], pixel[2]), `flashed pixel ${pixel.join(",")}`).toBeLessThan(110);
    }
    await session.ok("internal.undo");

    // Outline: dark pixels appear around the silhouette.
    const dark = async (): Promise<number> =>
      (await readPixels(session, (await capture("Ball")).path, [], { color: [13, 10, 15], tolerance: 25 })).found?.count ?? 0;
    const before = await dark();
    await session.ok("create_shader_from_template", { template: "outline", assign_to: "Ball", params: { edge_width: 0.06 }, overwrite: true });
    const after = await dark();
    expect(after, `dark pixels ${before} -> ${after}`).toBeGreaterThan(before + 300);
    await session.ok("internal.undo");

    // Distortion at its defaults bends the stripes behind the panel visibly; at strength 0 it is a clear pane.
    await session.ok("create_shader_from_template", { template: "distortion", assign_to: "Panel", params: { strength: 0 }, overwrite: true });
    const clear = await grid(await capture("Panel"));
    await session.ok("internal.undo");
    // The defaults bend far more than the faint 0.012 the template had before.
    await session.ok("create_shader_from_template", { template: "distortion", assign_to: "Panel", params: { strength: 0.012 }, overwrite: true });
    const faint = meanDiff(await grid(await capture("Panel")), clear);
    await session.ok("internal.undo");
    await session.ok("create_shader_from_template", { template: "distortion", assign_to: "Panel", overwrite: true });
    const bent = meanDiff(await grid(await capture("Panel")), clear);
    console.log(`distortion, mean difference from strength 0: ${faint.toFixed(2)} at 0.012, ${bent.toFixed(2)} at its defaults`);
    expect(bent, "distortion at its defaults against strength 0").toBeGreaterThan(2);
    expect(bent, "distortion at its defaults against strength 0.012").toBeGreaterThan(faint * 1.8);
    await session.ok("internal.undo");
  }, 300_000);

  it("every 2D template changes its sprite in the game; palette swap and flash give the colours asked for", async () => {
    await session.ok("open_scene", { path: "res://stage/s2.tscn" });
    const templates = TEMPLATES.filter((t) => t.for === "2d");
    expect(templates.length).toBe(SPRITE_COUNT - 1);
    const params: Record<string, Record<string, unknown>> = {
      flash_2d: { flash: 1, flash_color: "#ffffff" },
      wave_2d: { amplitude: 0.05 },
      outline_2d: { edge_width: 8 },
      shine_2d: { speed: 0, progress: 0.5 },
      palette_swap_2d: { to_color_1: "#0066ff" },
    };
    for (let i = 0; i < templates.length; i++) {
      await session.ok("create_shader_from_template", { template: templates[i]!.name, assign_to: `Sprite${i + 1}`, params: params[templates[i]!.name] ?? {}, overwrite: true });
    }
    await session.ok("save_scene", { save_as: "res://stage/s2_shaded.tscn" });
    await playGame(session, "res://stage/s2_shaded.tscn");
    try {
      await new Promise((resolve) => setTimeout(resolve, 1500));
      const shot = await retryNotDrawing("get_game_screenshot", () => session.ok<{ absolute_path: string }>("get_game_screenshot", {}));
      // Points over sprite i (96 x 96 pixels centred at x = 100 + 150 i, y = 300) and a margin around it
      // (outlines and shadows draw outside), as fractions of the screenshot.
      const inside = (i: number): Array<[number, number]> => {
        const out: Array<[number, number]> = [];
        for (let y = 0; y < 16; y++) for (let x = 0; x < 16; x++) out.push([(100 + i * 150 - 64 + x * 8.5) / 1280, (300 - 64 + y * 8.5) / 720]);
        return out;
      };
      const sprite = async (i: number): Promise<Rgb[]> => (await readPixels(session, shot.absolute_path, inside(i))).pixels;
      const plain = await sprite(0);
      const weak: string[] = [];
      for (let i = 0; i < templates.length; i++) {
        const diff = meanDiff(await sprite(i + 1), plain);
        if (diff < 3) weak.push(`${templates[i]!.name} (${diff.toFixed(2)})`);
      }
      expect(weak, "2D templates that left the sprite as it was").toEqual([]);
      const at = async (i: number, y: number): Promise<Rgb> => (await readPixels(session, shot.absolute_path, [[(100 + i * 150) / 1280, y / 720]])).pixels[0]!;
      // The red band (top quarter) of the palette-swapped sprite is blue; the green band stays green.
      const swapped = templates.findIndex((t) => t.name === "palette_swap_2d") + 1;
      const red = await at(swapped, 300 - 36);
      expect(red[2], `swapped red band ${red.join(",")}`).toBeGreaterThan(200);
      expect(red[0], `swapped red band ${red.join(",")}`).toBeLessThan(40);
      const green = await at(swapped, 300 - 12);
      expect(green[1]).toBeGreaterThan(200);
      // Flash at 1 is the flash colour over the whole sprite.
      const flashed = templates.findIndex((t) => t.name === "flash_2d") + 1;
      for (const y of [300 - 36, 300 - 12, 300 + 12, 300 + 36]) {
        const pixel = await at(flashed, y);
        expect(Math.min(...pixel), `flashed sprite ${pixel.join(",")}`).toBeGreaterThan(235);
      }
    } finally {
      await session.ok("stop_scene");
    }
  }, 120_000);

  it("post effects change the game's frame: pixelate makes blocks and vignette darkens the corners", async () => {
    const corners: Array<[number, number]> = [[0.02, 0.02], [0.98, 0.02], [0.02, 0.98], [0.98, 0.98]];
    const row: Array<[number, number]> = [];
    for (let x = 0; x < 200; x++) row.push([(400 + x) / 1280, 0.55]);
    const shoot = async (scene: string): Promise<string> => {
      await playGame(session, scene);
      try {
        await new Promise((resolve) => setTimeout(resolve, 1500));
        const shot = await retryNotDrawing("get_game_screenshot", () => session.ok<{ absolute_path: string }>("get_game_screenshot", { max_size: 1280 }));
        // Keep a copy: later screenshots may replace the file.
        const copy = shot.absolute_path.replace(/\.png$/, `_${path.basename(scene, ".tscn")}.png`);
        fs.copyFileSync(shot.absolute_path, copy);
        return copy;
      } finally {
        await session.ok("stop_scene");
      }
    };
    const plainShot = await shoot("res://stage/s3.tscn");
    const plain = (await readPixels(session, plainShot, GRID_POINTS)).pixels;
    const changes = (values: Rgb[]): number => values.slice(1).filter((v, i) => meanDiff([v], [values[i]!]) > 2).length;
    const weak: string[] = [];
    const diffs: string[] = [];
    // Effects that act on edges and fine detail change less of the frame.
    // Pixelate is checked by its blocks below. Chromatic aberration and the
    // edge outline have defaults meant to be seen: 3.1 to 3.5 and 1.6 to 2.5
    // here, where their faint old defaults gave 0.8 and 0.5.
    const floor: Record<string, number> = { blur: 0.3, film_grain: 0.3, pixelate: 0.3, chromatic_aberration: 1.6, edge_outline: 1.0 };
    for (const template of TEMPLATES.filter((t) => t.for === "post")) {
      await session.ok("open_scene", { path: "res://stage/s3.tscn" });
      const params: Record<string, unknown> = template.name === "pixelate" ? { pixel_size: 8 } : {};
      await session.ok("add_post_process", { effect: template.name, params });
      const scene = `res://stage/post_${template.name}.tscn`;
      await session.ok("save_scene", { save_as: scene });
      const shot = await shoot(scene);
      const diff = meanDiff((await readPixels(session, shot, GRID_POINTS)).pixels, plain);
      diffs.push(`${template.name} ${diff.toFixed(2)}`);
      if (diff < (floor[template.name] ?? 2)) weak.push(`${template.name} (${diff.toFixed(2)})`);
      if (template.name === "vignette") {
        const darkened = (await readPixels(session, shot, corners)).pixels;
        const before = (await readPixels(session, plainShot, corners)).pixels;
        darkened.forEach((pixel, i) => expect(brightness(pixel), `corner ${i}`).toBeLessThan(brightness(before[i]!) - 15));
      }
      if (template.name === "pixelate") {
        const blocks = changes((await readPixels(session, shot, row)).pixels);
        const smooth = changes((await readPixels(session, plainShot, row)).pixels);
        // 200 pixels in blocks of 8 change colour at most 26 times.
        expect(blocks, `colour changes along a row: ${smooth} plain, ${blocks} pixelated`).toBeLessThanOrEqual(26);
      }
    }
    console.log(`post effects, mean difference from the plain frame: ${diffs.join(", ")}`);
    expect(weak, "post effects that left the frame as it was").toEqual([]);
  }, 300_000);

  it("every 3D recipe shows pixels while it plays and none after a one-shot ends", async () => {
    const report: string[] = [];
    const failures: string[] = [];
    for (const recipe of RECIPES.filter((r) => r.dimension === "3d")) {
      await session.ok("open_scene", { path: "res://range/r3.tscn" });
      const made = await session.ok<{ path: string; duration: number }>("create_vfx", { recipe: recipe.name, as_scene: false });
      const d = made.duration;
      const camera = { yaw: 20, pitch: 12, distance: DISTANCES[recipe.name] ?? 8 };
      let frames: Array<{ time: number; pixels: number }>;
      if (recipe.name === "fog_bank") {
        // A FogVolume alone has no time to set.
        const view = await retryNotDrawing("capture_view_set", () =>
          session.ok<{ images: Image[] }>("capture_view_set", { target: made.path, views: [camera], size: [160, 120], layout: "separate", environment: "scene" }),
        );
        frames = [{ time: 0, pixels: await effectPixels(view.images[0]!, BACK_3D) }];
      } else {
        const times = recipe.one_shot ? [0, +(d * 0.25).toFixed(3), +(d * 0.5).toFixed(3), +(d * 1.3 + 0.3).toFixed(3)] : [0.5, 1.5, 3];
        const sequence = await retryNotDrawing("capture_time_sequence", () =>
          session.ok<{ images: Image[] }>("capture_time_sequence", {
            target: made.path, times, camera, size: [160, 120], layout: "separate", environment: "scene",
          }),
        );
        frames = [];
        for (let i = 0; i < times.length; i++) frames.push({ time: times[i]!, pixels: await effectPixels(sequence.images[i]!, BACK_3D) });
      }
      await session.ok("internal.undo");
      const line = `${recipe.name}: ${frames.map((f) => `${f.time}s ${f.pixels}`).join(", ")}`;
      report.push(line);
      const playing = recipe.one_shot ? frames.slice(1, -1) : frames;
      if (Math.max(...playing.map((f) => f.pixels)) <= 40) failures.push(`no pixels while playing: ${line}`);
      if (recipe.one_shot && frames.at(-1)!.pixels >= 10) failures.push(`pixels after the end: ${line}`);
    }
    console.log(report.join("\n"));
    expect(failures).toEqual([]);
  }, 600_000);

  it("every 2D recipe shows pixels in the game while it plays and none after a one-shot ends", async () => {
    const report: string[] = [];
    for (const recipe of RECIPES.filter((r) => r.dimension === "2d")) {
      await session.ok("open_scene", { path: "res://range/r2.tscn" });
      const position = /snow|rain/.test(recipe.name) ? [640, 40] : [640, 400];
      const made = await session.ok<{ path: string; duration: number }>("create_vfx", { recipe: recipe.name, as_scene: false, position });
      const scene = `res://range/play_${recipe.name}.tscn`;
      await session.ok("save_scene", { save_as: scene });
      await playGame(session, scene);
      try {
        await new Promise((resolve) => setTimeout(resolve, 1000));
        const d = made.duration;
        const times = recipe.one_shot ? [+(d * 0.25).toFixed(3), +(d * 0.5).toFixed(3), +(d * 1.3 + 0.3).toFixed(3)] : [0.5, 1.5];
        const sequence = await retryNotDrawing("capture_time_sequence game", () =>
          session.ok<{ images: Image[] }>("capture_time_sequence", { target: made.path, times, game: true, size: [320, 180], layout: "separate" }),
        );
        const frames: number[] = [];
        for (const image of sequence.images) frames.push(await effectPixels(image, BACK_2D));
        report.push(`${recipe.name}: ${frames.join(", ")}`);
        const playing = recipe.one_shot ? frames.slice(0, -1) : frames;
        expect(Math.max(...playing), `${recipe.name} shows pixels (${report.at(-1)})`).toBeGreaterThan(20);
        if (recipe.one_shot) expect(frames.at(-1)!, `${recipe.name} after its end (${report.at(-1)})`).toBeLessThan(10);
      } finally {
        await session.ok("stop_scene");
      }
    }
    console.log(report.join("\n"));
  }, 600_000);

  it("fire_trail is a small flame when still and draws a trail behind it when its node moves", async () => {
    await session.ok("open_scene", { path: "res://range/r3.tscn" });
    await session.ok("create_vfx", { recipe: "fire_trail", scene_path: "res://vfx/trail.tscn" });
    await session.ok("internal.undo");
    // Columns of a 128 x 72 grid over the game frame that hold fire (bright pixels).
    const points: Array<[number, number]> = [];
    for (let y = 0; y < 72; y++) for (let x = 0; x < 128; x++) points.push([(x + 0.5) / 128, (y + 0.5) / 72]);
    const widths: Record<string, number> = {};
    for (const name of ["still", "moving"]) {
      await playGame(session, `res://range/trail_${name}.tscn`);
      try {
        await new Promise((resolve) => setTimeout(resolve, 1200));
        // Three frames a little apart: the widest (a swinging node slows at the ends of its swing).
        widths[name] = 0;
        for (let i = 0; i < 3; i++) {
          if (i > 0) await new Promise((resolve) => setTimeout(resolve, 400));
          const shot = await retryNotDrawing("get_game_screenshot", () => session.ok<{ absolute_path: string }>("get_game_screenshot", {}));
          const pixels = (await readPixels(session, shot.absolute_path, points)).pixels;
          const columns = new Set<number>();
          pixels.forEach((pixel, j) => {
            if (brightness(pixel) > 25) columns.add(j % 128);
          });
          widths[name] = Math.max(widths[name]!, columns.size);
        }
      } finally {
        await session.ok("stop_scene");
      }
    }
    console.log(`fire_trail, columns of fire out of 128: still ${widths.still}, moving ${widths.moving}`);
    expect(widths.still, "a still fire_trail shows a flame").toBeGreaterThan(1);
    expect(widths.still, "a still fire_trail is a small flame").toBeLessThan(20);
    expect(widths.moving, "a moving fire_trail draws a trail").toBeGreaterThan(widths.still! * 2);
  }, 120_000);

  it("a one-shot effect spawned in the game emits finished and frees itself", async () => {
    await session.ok("open_scene", { path: "res://range/r3.tscn" });
    await session.ok("create_vfx", { recipe: "hit_spark", scene_path: "res://vfx/spawned_spark.tscn" });
    await session.ok("internal.undo");
    const start = await session.ok<{ next: number }>("get_output_log", { limit: 1 });
    await playGame(session, "res://range/spawn.tscn");
    try {
      const deadline = Date.now() + 10_000;
      let text = "";
      while (Date.now() < deadline && !text.includes("VFX_FREED")) {
        await new Promise((resolve) => setTimeout(resolve, 200));
        const log = await session.ok<{ entries: Array<{ text: string }> }>("get_output_log", { since: start.next, source: "game" });
        text = log.entries.map((e) => e.text).join("\n");
      }
      expect(text).toContain("VFX_FINISHED");
      expect(text).toContain("VFX_FREED");
      expect(text.indexOf("VFX_FINISHED")).toBeLessThan(text.indexOf("VFX_FREED"));
    } finally {
      await session.ok("stop_scene");
    }
  }, 60_000);
});
