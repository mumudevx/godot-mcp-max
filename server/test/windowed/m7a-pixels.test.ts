// Real pixels of the M7a tools: a windowed game shows painted tiles in their
// atlas colours where the cells are, a themed button in its normal stylebox
// colour and in its hover colour after the (simulated, in-game) mouse moves
// onto it, and the script joystick drawn where add_virtual_joystick says.
// Not run by default (it opens a window); set GODOT_MCP_MAX_WINDOWED_TESTS=1.
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { ToolSession } from "../helpers/project-tools.js";
import { type Box, GREEN, MAGENTA, type Rgb, readPixels, YELLOW } from "../helpers/pixel-tools.js";
import { playGame, RUNTIME_ALLOWED_ERRORS, startRuntimeSession } from "../helpers/runtime-tools.js";
import { nums, until } from "../helpers/systems-tools.js";
import { addTilemapFixture, TILE_COLORS, TILES } from "../helpers/twod-tools.js";
import { retryNotDrawing, WINDOWED } from "../helpers/windowed.js";

interface Shot {
  path: string;
  width: number;
  height: number;
}

const SCENE = "res://m7a/pixels.tscn";

describe.skipIf(!WINDOWED)("M7a tools in a windowed game", () => {
  let session: ToolSession;
  let stickCenter: number[] = [];

  beforeAll(async () => {
    session = await startRuntimeSession({ headlessGame: false, mutate: (dir) => addTilemapFixture(dir) });
    await session.ok("create_scene", { path: SCENE, root_type: "Node2D", root_name: "Pixels" });
    // Tiles: a red block (cells 10..19 x 10..14) and a blue block (cells 30..39 x 10..14), 16 px each.
    await session.ok("add_node", { parent: ".", type: "TileMapLayer", name: "Tiles", properties: { tile_set: TILES } });
    await session.ok("tilemap_fill_rect", { path: "Tiles", rect: { from: [10, 10], to: [19, 14] }, tile: { source: 0, atlas: [0, 0] } });
    await session.ok("tilemap_fill_rect", { path: "Tiles", rect: { from: [30, 10], to: [39, 14] }, tile: { source: 0, atlas: [2, 0] } });
    // A button with a green normal and a magenta hover stylebox from a theme.
    await session.ok("add_node", { parent: ".", type: "Button", name: "Button", properties: { position: [800, 120], size: [240, 100], focus_mode: 0 } });
    await session.ok("create_theme", {
      path: "res://m7a/button_theme.tres",
      styleboxes: { Button: { normal: { type: "flat", bg_color: "#00ff00" }, hover: { type: "flat", bg_color: "#ff00ff" } } },
      assign_to: "Button",
    });
    // The script joystick: an opaque yellow base.
    await session.ok("add_node", { parent: ".", type: "CanvasLayer", name: "HUD" });
    const stick = await session.ok<{ center: string; radius: number }>("add_virtual_joystick", {
      parent: "HUD",
      implementation: "script",
      position: [200, 400],
      size: 160,
      colors: { base: "#ffff00", tip: "#ffff00" },
    });
    stickCenter = nums(stick.center);
    expect(stickCenter).toEqual([280, 480]);
    await session.ok("save_scene");
    await playGame(session, SCENE);
  });

  afterAll(async () => {
    if (session?.editor.running) await session.ok("stop_scene");
    await session?.stop(RUNTIME_ALLOWED_ERRORS);
  });

  /** The canvas scale of a shot: the fixture project stretches a 1280 x 720 view (aspect expand). */
  const scaleOf = (shot: Shot): number => Math.min(shot.width / 1280, shot.height / 720);

  async function box(shot: Shot, color: Rgb, what: string): Promise<Box> {
    const info = await readPixels(session, shot.path, [], { color, tolerance: 50 });
    expect(info.found?.count ?? 0, `${what}: not found`).toBeGreaterThan(100);
    return info.found?.box as Box;
  }

  function expectBox(found: Box, wanted: [number, number, number, number], scale: number, what: string): void {
    const tolerance = Math.max(3, 2 * scale);
    expect(Math.abs(found.x - wanted[0] * scale), `${what} x`).toBeLessThanOrEqual(tolerance);
    expect(Math.abs(found.y - wanted[1] * scale), `${what} y`).toBeLessThanOrEqual(tolerance);
    expect(Math.abs(found.width - wanted[2] * scale), `${what} width`).toBeLessThanOrEqual(tolerance);
    expect(Math.abs(found.height - wanted[3] * scale), `${what} height`).toBeLessThanOrEqual(tolerance);
  }

  const shoot = (name: string): Promise<Shot> =>
    retryNotDrawing(`get_game_screenshot ${name}`, () => session.ok<Shot>("get_game_screenshot", { save_path: `res://shots/${name}.png` }));

  it("painted tiles show in their atlas colours at their cells", async () => {
    const shot = await shoot("tiles");
    const scale = scaleOf(shot);
    // Atlas 0:0 is red and 2:0 blue (each tile has a darker 1 px frame).
    const red = TILE_COLORS[0]?.[0] as Rgb;
    const blue = TILE_COLORS[0]?.[2] as Rgb;
    expectBox(await box(shot, red, "red tiles"), [160, 160, 160, 80], scale, "red tiles");
    expectBox(await box(shot, blue, "blue tiles"), [480, 160, 160, 80], scale, "blue tiles");
  });

  it("the themed button shows its normal stylebox, and its hover stylebox once the mouse is on it", async () => {
    await session.ok("simulate_mouse_move", { position: [600, 650] });
    const normal = await shoot("button-normal");
    const scale = scaleOf(normal);
    expectBox(await box(normal, GREEN, "normal button"), [800, 120, 240, 100], scale, "normal button");
    // The hover style shows from the next drawn frame. The move is sent again on each try: a real
    // pointer event (the machine's owner moving the mouse over the window) would end the hover.
    const hovered = await until("the hover style to show", async () => {
      await session.ok("simulate_mouse_move", { position: [920, 170] });
      const shot = await shoot("button-hover");
      const magenta = await readPixels(session, shot.path, [], { color: MAGENTA, tolerance: 50 });
      return (magenta.found?.count ?? 0) > 100 ? shot : undefined;
    });
    expectBox(await box(hovered, MAGENTA, "hovered button"), [800, 120, 240, 100], scale, "hovered button");
    const green = await readPixels(session, hovered.path, [], { color: GREEN, tolerance: 50 });
    expect(green.found?.count ?? 0, "no green left once hovered").toBeLessThan(20);
  });

  it("the joystick is drawn where add_virtual_joystick placed it", async () => {
    const shot = await shoot("joystick");
    const scale = scaleOf(shot);
    const found = await box(shot, YELLOW, "joystick");
    expect(Math.abs(found.x + found.width / 2 - (stickCenter[0] as number) * scale)).toBeLessThanOrEqual(3);
    expect(Math.abs(found.y + found.height / 2 - (stickCenter[1] as number) * scale)).toBeLessThanOrEqual(3);
    expect(Math.abs(found.width - 160 * scale)).toBeLessThanOrEqual(4);
  });
});
