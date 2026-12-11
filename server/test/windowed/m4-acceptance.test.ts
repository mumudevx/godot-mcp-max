import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { readPixels, WINDOWED, type Rgb } from "../helpers/pixel-tools.js";
import type { ToolSession } from "../helpers/project-tools.js";
import { playGame, RUNTIME_ALLOWED_ERRORS, startRuntimeSession } from "../helpers/runtime-tools.js";
import { changedFraction, regionDifference } from "../helpers/visual-tools.js";

// The M4 acceptance scenario: a small lit scene with a custom shader and two
// particle effects, built with tools only from the plain test project, then
// run. A windowed editor and game open on the screen for a few seconds. Run
// only with GODOT_MCP_MAX_WINDOWED_TESTS=1.

interface Shot {
  path: string;
}

const LEVEL = "res://m4/level.tscn";
const SHADER = "res://m4/cyan.gdshader";
const SHADER_CODE = "shader_type spatial;\nrender_mode unshaded;\n\nuniform vec4 tint : source_color = vec4(0.0, 1.0, 1.0, 1.0);\n\nvoid fragment() {\n\tALBEDO = tint.rgb;\n}\n";

const WHOLE: [number, number, number, number] = [0, 0, 1, 1];
/** Where the middle mesh (the one with the shader) is drawn from the camera used here. */
const MIDDLE: [number, number, number, number] = [0.42, 0.4, 0.58, 0.6];
/** The sky above the meshes. */
const SKY: [number, number, number, number] = [0.05, 0.02, 0.95, 0.15];
/** Where the fire and the smoke rise. */
const EFFECTS: [number, number, number, number] = [0.1, 0.1, 0.9, 0.55];

const isCyan = (c: Rgb | undefined): boolean => c !== undefined && c[1] > 150 && c[2] > 150 && c[0] < 90;

describe.skipIf(!WINDOWED)("M4 acceptance: a lit scene with a shader and particles, built with tools and run", () => {
  let session: ToolSession;
  let index = 0;

  beforeAll(async () => {
    session = await startRuntimeSession({ headlessGame: false, headlessEditor: false });
  });

  afterAll(async () => {
    if (session?.editor.running) await session.raw("stop_scene");
    await session?.stop(RUNTIME_ALLOWED_ERRORS);
  });

  const shot = async (): Promise<string> => (await session.ok<Shot>("get_editor_screenshot", { target: "3d", max_size: 640, save_path: `res://shots/m4_${index++}.png` })).path;
  const changedIn = async (a: string, b: string, box: [number, number, number, number], what: string): Promise<void> => {
    const difference = await regionDifference(session, a, b, box);
    expect(difference, `${what}: the region changed (mean channel difference ${difference})`).toBeGreaterThan(4);
  };

  it("builds the scene step by step, each step visible, and the game shows the shader and moving particles", async () => {
    await session.ok("create_scene", { path: LEVEL, root_type: "Node3D", root_name: "Level" });
    await session.ok("set_editor_camera", { position: [0, 3, 9], look_at: [0, 0.5, 0], fov: 50 });
    const empty = await shot();

    await session.ok("add_mesh_instance", { primitive: "box", name: "Floor", mesh_properties: { size: [12, 0.2, 12] }, position: [0, -0.1, 0], material: { color: "#7a7a7a" }, collision: "box" });
    await session.ok("add_mesh_instance", { primitive: "box", name: "Crate", position: [-2.5, 0.75, 0], mesh_properties: { size: [1.5, 1.5, 1.5] }, material: { color: "#b5803a" } });
    await session.ok("add_mesh_instance", { primitive: "sphere", name: "Orb", position: [0, 0.9, 0], mesh_properties: { radius: 0.9, height: 1.8 }, material: { color: "white" } });
    await session.ok("add_mesh_instance", { primitive: "cylinder", name: "Pillar", position: [2.5, 1, 0], mesh_properties: { height: 2 }, material: { color: "#3a6fb5" } });
    const meshes = await shot();
    await changedIn(empty, meshes, MIDDLE, "meshes");

    await session.ok("setup_lighting", { preset: "sunset" });
    const lit = await shot();
    await changedIn(meshes, lit, WHOLE, "lighting");

    await session.ok("setup_environment", { preset: "clear_day" });
    const sky = await shot();
    await changedIn(lit, sky, SKY, "environment");

    const created = await session.ok<{ valid: boolean }>("create_shader", { path: SHADER, content: SHADER_CODE });
    expect(created.valid).toBe(true);
    await session.ok("assign_shader_material", { path: "Orb", shader: SHADER });
    const shaded = await shot();
    await changedIn(sky, shaded, MIDDLE, "shader");
    expect(isCyan((await readPixels(session, shaded, [[0.5, 0.5]])).pixels[0]), "the orb is cyan in the editor").toBe(true);

    await session.ok("create_particles", { preset: "fire", name: "Fire", position: [-2.5, 1.5, 0] });
    await session.ok("create_particles", { preset: "smoke", name: "Smoke", position: [2.5, 2, 0] });
    const effects = await shot();
    await changedIn(shaded, effects, EFFECTS, "particles");

    await session.ok("setup_camera_3d", { position: [0, 3, 9], look_at: [0, 0.5, 0], fov: 50, current: true });
    await session.ok("save_scene");
    await playGame(session, LEVEL);
    const first = (await session.ok<Shot>("get_game_screenshot", { max_size: 640, save_path: "res://shots/m4_game_a.png" })).path;
    await new Promise((resolve) => setTimeout(resolve, 500));
    const second = (await session.ok<Shot>("get_game_screenshot", { max_size: 640, save_path: "res://shots/m4_game_b.png" })).path;
    expect(isCyan((await readPixels(session, second, [[0.5, 0.5]])).pixels[0]), "the orb is cyan in the game").toBe(true);
    const moved = await changedFraction(session, first, second, EFFECTS);
    expect(moved, `moving particles in the game: ${moved} of the effects region changed`).toBeGreaterThan(0.004);
    await session.ok("stop_scene");

    const errors = await session.ok<{ errors: unknown[] }>("get_editor_errors");
    expect(errors.errors).toEqual([]);
  });
});
