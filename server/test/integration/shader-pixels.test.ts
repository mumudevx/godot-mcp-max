import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { addPixelFixture, BLUE, BOXES_3D, centerX, centerY, expectColor, foundBox, GREEN, MAGENTA, readPixels, RED, WINDOWED, YELLOW } from "../helpers/pixel-tools.js";
import type { ToolSession } from "../helpers/project-tools.js";
import { addResourceFixture, FLAT, FLAT_MATERIAL, GAME_3D, RED as RED_MATERIAL } from "../helpers/resource-tools.js";
import { playGame, RUNTIME_ALLOWED_ERRORS, startRuntimeSession } from "../helpers/runtime-tools.js";
import { BROKEN_SHADERS, type CheckFields } from "../helpers/shader-tools.js";

// Real pixels: a windowed editor and a windowed game open on the screen for
// a few seconds. Run only with GODOT_MCP_MAX_WINDOWED_TESTS=1. The shader
// outputs a flat colour (unshaded), so the colour in a screenshot proves
// which shader and which uniform value the view draws.

interface Shot {
  path: string;
  width: number;
  height: number;
}

interface Preview extends Shot {
  original_width: number;
  original_height: number;
  resource: string;
  type: string;
  source: string;
}

describe.skipIf(!WINDOWED)("shaders and previews in a windowed editor and game", () => {
  let session: ToolSession;

  beforeAll(async () => {
    session = await startRuntimeSession({
      headlessGame: false,
      headlessEditor: false,
      mutate: (dir) => {
        addPixelFixture(dir);
        addResourceFixture(dir);
      },
    });
  });

  afterAll(async () => {
    if (session?.editor.running) await session.raw("stop_scene");
    await session?.stop(RUNTIME_ALLOWED_ERRORS);
  });

  const editorShot = async (name: string): Promise<Shot> =>
    session.ok<Shot>("get_editor_screenshot", { target: "3d", max_size: 800, save_path: `res://shots/${name}.png` });

  it("a windowed editor reports the same diagnostics for the broken shader table", async () => {
    let i = 0;
    for (const broken of BROKEN_SHADERS) {
      const created = await session.ok<CheckFields>("create_shader", { path: `res://made/broken_${i++}.gdshader`, content: broken.code });
      expect(created.valid, broken.name).toBe(false);
      expect(created.errors[0]?.line, `${broken.name}: ${JSON.stringify(created.errors)}`).toBe(broken.line);
      expect(created.errors[0]?.message, broken.name).toContain(broken.message);
    }
  });

  it("the editor's 3D view draws an assigned flat-colour shader and follows set_shader_param", async () => {
    await session.ok("open_scene", { path: BOXES_3D });
    await session.ok("assign_shader_material", { path: "Yellow", shader: FLAT, params: { color: "#0000ff" } });
    await session.ok("set_editor_camera", { position: [0, 1, 7], look_at: [0, 0, 0], fov: 50 });
    const blue = await editorShot("shader_blue");
    const blueBox = foundBox(await readPixels(session, blue.path, [], { color: BLUE, tolerance: 40 }), "blue box");
    expect(centerX(blueBox), "the shader is on the left box").toBeLessThan(0.45);
    expect((await readPixels(session, blue.path, [], { color: YELLOW, tolerance: 40 })).found?.count ?? 0, "no yellow is left").toBeLessThan(20);
    const magenta = foundBox(await readPixels(session, blue.path, [], { color: MAGENTA, tolerance: 60 }), "magenta box");
    expect(centerX(magenta)).toBeGreaterThan(0.55);
    expectColor((await readPixels(session, blue.path, [[centerX(blueBox), centerY(blueBox)]])).pixels[0], BLUE, 40, "centre of the shaded box");

    await session.ok("set_shader_param", { path: "Yellow", param: "color", value: "#00ff00" });
    const green = await editorShot("shader_green");
    const greenBox = foundBox(await readPixels(session, green.path, [], { color: GREEN, tolerance: 40 }), "green box");
    expect(centerX(greenBox)).toBeLessThan(0.45);
    expect((await readPixels(session, green.path, [], { color: BLUE, tolerance: 40 })).found?.count ?? 0, "no blue is left").toBeLessThan(20);

    await session.ok("set_shader_param", { path: "Yellow", param: "strength", value: 0.5 });
    const dim = await editorShot("shader_dim");
    const centre = (await readPixels(session, dim.path, [[centerX(greenBox), centerY(greenBox)]])).pixels[0];
    expect(centre?.[1], "half strength draws a darker green").toBeLessThan(220);
    expect(centre?.[1]).toBeGreaterThan(60);
  });

  it("get_resource_preview returns a non-empty preview of a shader material and a standard material", async () => {
    const shader = await session.ok<Preview>("get_resource_preview", { path: FLAT_MATERIAL, size: 128 });
    expect(shader).toMatchObject({ resource: FLAT_MATERIAL, type: "ShaderMaterial", source: "editor_preview" });
    expect(shader.width).toBeGreaterThan(16);
    expect(shader.height).toBe(shader.width);
    foundBox(await readPixels(session, shader.path, [], { color: BLUE, tolerance: 60 }), "blue in the shader material preview", 20);
    const standard = await session.ok<Preview>("get_resource_preview", { path: RED_MATERIAL });
    expect(standard.type).toBe("StandardMaterial3D");
    const reds = await readPixels(session, standard.path, [], { color: RED, tolerance: 120 });
    expect(reds.found?.count ?? 0, "the red material preview has red pixels").toBeGreaterThan(20);
    const icon = await session.ok<Preview>("get_resource_preview", { path: "res://icon.svg", size: 64 });
    // The fixture icon is 16x16 and previews are never scaled up.
    expect(icon).toMatchObject({ source: "texture", width: 16, height: 16, original_width: 16 });
    const none = await session.fail("get_resource_preview", { path: "res://resource_fixture/loot.tres" });
    expect(none.code).toBe("invalid_params");
  });

  it("the game draws the shader, and set_shader_param with game: true changes it there", async () => {
    await playGame(session, GAME_3D);
    const first = await session.ok<Shot>("get_game_screenshot", { max_size: 400 });
    expectColor((await readPixels(session, first.path, [[0.5, 0.5]])).pixels[0], BLUE, 40, "game centre before");
    const set = await session.ok<{ game: boolean }>("set_shader_param", { path: "Box", param: "color", value: "#ffff00", game: true });
    expect(set.game).toBe(true);
    const second = await session.ok<Shot>("get_game_screenshot", { max_size: 400 });
    expectColor((await readPixels(session, second.path, [[0.5, 0.5]])).pixels[0], YELLOW, 40, "game centre after");
    await session.ok("stop_scene");
  });
});
