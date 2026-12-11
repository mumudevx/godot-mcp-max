import fs from "node:fs";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { centerX, centerY, expectColor, foundBox, GREEN, MAGENTA, readPixels, RED, WINDOWED } from "../helpers/pixel-tools.js";
import type { ToolSession } from "../helpers/project-tools.js";
import { addResourceFixture, FLAT } from "../helpers/resource-tools.js";
import { playGame, RUNTIME_ALLOWED_ERRORS, startRuntimeSession } from "../helpers/runtime-tools.js";
import { addVisualFixture, changedFraction, luminance, regionMean, softFraction, vis } from "../helpers/visual-tools.js";

// Real pixels for the visual tools: a windowed editor and a windowed game
// open on the screen for a few seconds. Run only with
// GODOT_MCP_MAX_WINDOWED_TESTS=1.

interface Shot {
  path: string;
  width: number;
  height: number;
}

const SCENE = vis("pix.tscn");
const LIT = vis("pix_lit.tscn");
const SKY = vis("pix_sky.tscn");
const GAME = vis("pix_game.tscn");
const BURST = vis("pix_burst.tscn");
const SOFT = vis("pix_soft.tscn");
const NULL_MATERIAL = vis("null_params.tres");

describe.skipIf(!WINDOWED)("visual tools in a windowed editor and game", () => {
  let session: ToolSession;
  let shotIndex = 0;

  beforeAll(async () => {
    session = await startRuntimeSession({
      headlessGame: false,
      headlessEditor: false,
      mutate: (dir) => {
        addResourceFixture(dir);
        addVisualFixture(dir, { "pix.tscn": "world", "pix_lit.tscn": "world", "pix_sky.tscn": "world", "pix_game.tscn": "world", "pix_burst.tscn": "world", "pix_soft.tscn": "world" });
        // A material file as the headless editor writes it: never-set uniforms saved as null.
        fs.writeFileSync(
          path.join(dir, "visual", "null_params.tres"),
          '[gd_resource type="ShaderMaterial" load_steps=2 format=3]\n\n[ext_resource type="Shader" path="res://resource_fixture/flat.gdshader" id="1_flat"]\n\n[resource]\nshader = ExtResource("1_flat")\nshader_parameter/color = null\nshader_parameter/strength = null\n',
        );
      },
    });
  });

  afterAll(async () => {
    if (session?.editor.running) await session.raw("stop_scene");
    await session?.stop(RUNTIME_ALLOWED_ERRORS);
  });

  const editorShot = async (): Promise<Shot> => session.ok<Shot>("get_editor_screenshot", { target: "3d", max_size: 640, save_path: `res://shots/visual_${shotIndex++}.png` });

  it("add_mesh_instance shows its colour in the 3D view and set_material_3d changes it", async () => {
    await session.ok("open_scene", { path: SCENE });
    await session.ok("add_mesh_instance", { primitive: "box", name: "Box", mesh_properties: { size: [2, 2, 2] }, material: { color: "#00ff00", unshaded: true } });
    await session.ok("set_editor_camera", { position: [0, 1, 6], look_at: [0, 0, 0], fov: 50 });
    const green = await editorShot();
    const box = foundBox(await readPixels(session, green.path, [], { color: GREEN, tolerance: 40 }), "green box");
    expect(Math.abs(centerX(box) - 0.5)).toBeLessThan(0.1);
    await session.ok("set_material_3d", { path: "Box", properties: { color: "#ff00ff" } });
    const magenta = await editorShot();
    expectColor((await readPixels(session, magenta.path, [[centerX(box), centerY(box)]])).pixels[0], MAGENTA, 40, "the box after set_material_3d");
    expect((await readPixels(session, magenta.path, [], { color: GREEN, tolerance: 40 })).found?.count ?? 0).toBeLessThan(20);
  });

  it("focus_node puts a far node in the centre of the view", async () => {
    await session.ok("open_scene", { path: SCENE });
    await session.ok("add_mesh_instance", { primitive: "sphere", name: "Far", position: [30, 5, -40], material: { color: "#ff0000", unshaded: true } });
    await session.ok("focus_node", { path: "Far" });
    const shot = await editorShot();
    const red = foundBox(await readPixels(session, shot.path, [], { color: RED, tolerance: 40 }), "red sphere");
    expect(Math.abs(centerX(red) - 0.5)).toBeLessThan(0.08);
    expect(Math.abs(centerY(red) - 0.5)).toBeLessThan(0.08);
    expect(red.width).toBeGreaterThan(0.15);
  });

  it("setup_lighting: the side facing the sun is brighter, and night is darker than sunny_day", async () => {
    await session.ok("open_scene", { path: LIT });
    await session.ok("add_mesh_instance", { primitive: "box", name: "Box", mesh_properties: { size: [2, 2, 2] }, material: { color: "white", roughness: 1 } });
    await session.ok("setup_environment", { sky: { type: "color", color: "#000000" }, ambient: { source: "color", color: "#202020", energy: 1 }, tonemap: { mode: "linear" } });
    // Looking at the +x and +z faces; the light comes from +x.
    await session.ok("set_editor_camera", { position: [5, 1, 5], look_at: [0, 0, 0], fov: 50 });
    await session.ok("setup_lighting", { sun: { direction: [-1, -0.2, -0.1], energy: 1.5, color: "white", shadows: false } });
    const sided = await editorShot();
    // The +x face is on the right half of the box, the +z face on the left half.
    const right = luminance(await regionMean(session, sided.path, [0.52, 0.45, 0.6, 0.55]));
    const left = luminance(await regionMean(session, sided.path, [0.4, 0.45, 0.48, 0.55]));
    expect(right, `lit face ${right}, other face ${left}`).toBeGreaterThan(left + 40);
    await session.ok("setup_lighting", { preset: "sunny_day" });
    const day = luminance(await regionMean(session, (await editorShot()).path, [0.4, 0.35, 0.6, 0.6]));
    await session.ok("setup_lighting", { preset: "night" });
    const night = luminance(await regionMean(session, (await editorShot()).path, [0.4, 0.35, 0.6, 0.6]));
    expect(day, `sunny_day ${day}, night ${night}`).toBeGreaterThan(night + 30);
  });

  it("setup_environment: the background takes the colour or the sky that was set", async () => {
    await session.ok("open_scene", { path: SKY });
    await session.ok("set_editor_camera", { position: [0, 1, 6], look_at: [0, 1, 0], fov: 60 });
    await session.ok("setup_environment", { sky: { type: "color", color: "#ff00ff" }, tonemap: { mode: "linear" } });
    const colour = await editorShot();
    expectColor(await regionMean(session, colour.path, [0.1, 0.1, 0.3, 0.3]), MAGENTA, 40, "custom colour background");
    await session.ok("setup_environment", { preset: "clear_day" });
    const sky = await editorShot();
    const top = await regionMean(session, sky.path, [0.2, 0.05, 0.8, 0.2]);
    expect(top[2], `sky ${top.join(", ")}`).toBeGreaterThan(top[0] + 30);
    expect(luminance(top)).toBeGreaterThan(60);
  });

  it("a material file with null shader parameters renders with the shader's defaults", async () => {
    await session.ok("open_scene", { path: SCENE });
    await session.ok("add_mesh_instance", { primitive: "box", name: "Nulls", position: [0, 0, 0], mesh_properties: { size: [2, 2, 2] }, material: NULL_MATERIAL });
    await session.ok("update_property", { path: "Box", property: "visible", value: false });
    await session.ok("set_editor_camera", { position: [0, 1, 6], look_at: [0, 0, 0], fov: 50 });
    const shot = await editorShot();
    // flat.gdshader defaults: color red, strength 1.
    const red = foundBox(await readPixels(session, shot.path, [], { color: RED, tolerance: 40 }), "red box from the defaults");
    expectColor((await readPixels(session, shot.path, [[centerX(red), centerY(red)]])).pixels[0], RED, 40, "box with null parameters");
    expect(FLAT).toContain("flat.gdshader");
  });

  it("particles in a running game move, show the gradient's colours, and a one-shot explosion ends", async () => {
    await session.ok("open_scene", { path: GAME });
    await session.ok("setup_environment", { sky: { type: "color", color: "#000000" }, ambient: { source: "disabled" }, tonemap: { mode: "linear" }, glow: { enabled: false } });
    await session.ok("setup_camera_3d", { position: [0, 1.5, 6], look_at: [0, 1.5, 0], current: true });
    await session.ok("create_particles", { name: "Fountain", amount: 200, lifetime: 1.5 });
    await session.ok("set_particle_material", { path: "Fountain", direction: [0, 1, 0], spread: 20, velocity: [2, 3], gravity: [0, -2, 0], emission_shape: { shape: "sphere", radius: 0.3 }, scale: [1, 1], draw: { size: 0.3 } });
    await session.ok("set_particle_color_gradient", { path: "Fountain", colors: ["#ff0000", "#ff0000"] });
    await session.ok("save_scene");
    await playGame(session, GAME);
    const region: [number, number, number, number] = [0.3, 0.15, 0.7, 0.75];
    const a = await session.ok<Shot>("get_game_screenshot", { max_size: 400, save_path: "res://shots/particles_a.png" });
    await new Promise((resolve) => setTimeout(resolve, 400));
    const b = await session.ok<Shot>("get_game_screenshot", { max_size: 400, save_path: "res://shots/particles_b.png" });
    const moved = await changedFraction(session, a.path, b.path, region);
    expect(moved, `frames differ over time (${moved} of the region changed)`).toBeGreaterThan(0.01);
    const reds = await readPixels(session, b.path, [], { color: RED, tolerance: 60 });
    foundBox(reds, "red particles", 20);
    await session.ok("stop_scene");

    await session.ok("open_scene", { path: BURST });
    await session.ok("setup_environment", { sky: { type: "color", color: "#000000" }, ambient: { source: "disabled" }, tonemap: { mode: "linear" }, glow: { enabled: false } });
    await session.ok("setup_camera_3d", { position: [0, 0, 8], look_at: [0, 0, 0], current: true });
    // A longer burst than the preset's, so the first screenshot is taken while it lasts.
    const boom = await session.ok<{ one_shot: { plays_on_start: boolean } }>("create_particles", { preset: "explosion", name: "Boom", lifetime: 3 });
    expect(boom.one_shot.plays_on_start).toBe(true);
    // The editor plays the preview shot and turns emitting off when it ends; the scene is still saved emitting.
    await new Promise((resolve) => setTimeout(resolve, 3500));
    await session.ok("save_scene");
    await playGame(session, BURST);
    const early = await session.ok<Shot>("get_game_screenshot", { max_size: 400, save_path: "res://shots/boom_early.png" });
    const earlyLight = luminance(await regionMean(session, early.path, [0.25, 0.25, 0.75, 0.75], 10));
    await new Promise((resolve) => setTimeout(resolve, 4500));
    const late = await session.ok<Shot>("get_game_screenshot", { max_size: 400, save_path: "res://shots/boom_late.png" });
    const lateLight = luminance(await regionMean(session, late.path, [0.25, 0.25, 0.75, 0.75], 10));
    expect(earlyLight, `early ${earlyLight}, late ${lateLight}`).toBeGreaterThan(lateLight + 2);
    expect(lateLight, "nothing is left after the burst").toBeLessThan(3);
    await session.ok("stop_scene");
  });

  it("particles draw soft and round by default in a running game; shape square draws hard squares", async () => {
    await session.ok("open_scene", { path: SOFT });
    await session.ok("setup_environment", { sky: { type: "color", color: "#000000" }, ambient: { source: "disabled" }, tonemap: { mode: "linear" }, glow: { enabled: false } });
    await session.ok("setup_camera_3d", { position: [0, 0, 6], look_at: [0, 0, 0], fov: 50, current: true });
    // One still, white, large particle each: the default (soft) on the left, a square on the right.
    for (const [name, x, draw] of [
      ["Soft", -1.5, { size: 2 }],
      ["Square", 1.5, { size: 2, shape: "square" }],
    ] as const) {
      await session.ok("create_particles", { name, position: [x, 0, 0], amount: 1, lifetime: 60, explosiveness: 1 });
      await session.ok("set_particle_material", { path: name, velocity: 0, gravity: [0, 0, 0], spread: 0, emission_shape: "point", scale: 1, draw });
      await session.ok("set_particle_color_gradient", { path: name, colors: ["#ffffff", "#ffffff"] });
    }
    await session.ok("save_scene");
    await playGame(session, SOFT);
    await new Promise((resolve) => setTimeout(resolve, 500));
    const shot = await session.ok<Shot>("get_game_screenshot", { max_size: 400, save_path: "res://shots/soft.png" });
    const soft = await softFraction(session, shot.path, [0.05, 0.1, 0.5, 0.9]);
    const square = await softFraction(session, shot.path, [0.5, 0.1, 0.95, 0.9]);
    expect(soft.lit, "the soft particle is drawn").toBeGreaterThan(50);
    expect(square.lit, "the square particle is drawn").toBeGreaterThan(50);
    expect(soft.soft, `soft particle: ${soft.soft} of its pixels are in between`).toBeGreaterThan(0.4);
    expect(square.soft, `square particle: ${square.soft} of its pixels are in between`).toBeLessThan(0.15);
    await session.ok("stop_scene");
  });
});
