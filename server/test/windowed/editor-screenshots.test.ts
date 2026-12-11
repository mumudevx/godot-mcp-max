import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { EditorClient } from "../../src/bridge/editor-client.js";
import type { ServerConfig } from "../../src/config.js";
import { compareScreenshots, getEditorScreenshot } from "../../src/tools/editor.js";
import type { ToolContext } from "../../src/tools/manifest.js";
import { RichResult } from "../../src/tools/results.js";
import { addPixelFixture, BOXES_3D, centerX, centerY, expectColor, foundBox, MAGENTA, readPixels, RECTS_2D, YELLOW } from "../helpers/pixel-tools.js";
import { ToolSession } from "../helpers/project-tools.js";
import { retryNotDrawing, WINDOWED } from "../helpers/windowed.js";

type Compare = { identical: boolean; changed_ratio: number };

// Real pixels: a windowed editor opens on the screen for a few seconds. Run
// only with GODOT_MCP_MAX_WINDOWED_TESTS=1. The scenes have unshaded boxes
// and rectangles in colours the editor does not use itself (yellow and
// magenta), so their position in a screenshot proves what the view shows.
describe.skipIf(!WINDOWED)("get_editor_screenshot and set_editor_camera in a windowed editor", () => {
  let windowed: ToolSession;
  let own: EditorClient;
  let ownCtx: ToolContext;

  beforeAll(async () => {
    windowed = await ToolSession.start(addPixelFixture, { headless: false });
    own = new EditorClient({ locateProject: () => windowed.projectDir });
    ownCtx = { editor: own, config: {} as ServerConfig };
  });

  afterAll(async () => {
    own?.close();
    await windowed?.stop();
  });

  interface EditorShot {
    path: string;
    width: number;
    height: number;
    original_width: number;
    original_height: number;
    target: string;
  }

  const shot = async (target: "editor" | "3d" | "2d", name: string): Promise<EditorShot> =>
    windowed.ok<EditorShot>("get_editor_screenshot", { target, max_size: 800, save_path: `res://shots/${name}.png` });

  const vec = (text: unknown): number[] => {
    const match = /\(([^)]*)\)/.exec(String(text));
    if (!match) throw new Error(`not a vector: ${String(text)}`);
    return (match[1] as string).split(",").map(Number);
  };

  it("the server tool returns the editor window, the 3D view and the 2D view as images", async () => {
    await windowed.ok("open_scene", { path: BOXES_3D });
    for (const target of ["editor", "3d", "2d"] as const) {
      const result = await retryNotDrawing(`get_editor_screenshot ${target}`, () => getEditorScreenshot.handler({ target, max_size: 800 }, ownCtx));
      expect(result).toBeInstanceOf(RichResult);
      const rich = result as RichResult;
      expect(rich.images).toHaveLength(1);
      expect(Buffer.from(rich.images[0]?.data as string, "base64").subarray(1, 4).toString()).toBe("PNG");
      expect(Math.max(rich.structured.width as number, rich.structured.height as number)).toBe(800);
      expect(rich.structured.original_width as number).toBeGreaterThan(800);
      expect(rich.structured.target).toBe(target);
    }
  });

  it("set_editor_camera moves the 3D view, and the screenshot shows the boxes where the camera puts them", async () => {
    await windowed.ok("open_scene", { path: BOXES_3D });
    const front = await windowed.ok<Record<string, unknown>>("set_editor_camera", { position: [0, 1, 7], look_at: [0, 0, 0], fov: 50 });
    expect(vec(front.position).map((v) => Math.round(v * 100) / 100 + 0)).toEqual([0, 1, 7]);
    expect(front.fov).toBeCloseTo(50, 1);
    const read = await windowed.ok<Record<string, unknown>>("get_editor_camera");
    expect(vec(read.position).map((v) => Math.round(v * 100) / 100 + 0)).toEqual([0, 1, 7]);

    const a = await shot("3d", "front");
    expect(a.target).toBe("3d");
    const yellowA = foundBox(await readPixels(windowed, a.path, [], { color: YELLOW, tolerance: 60 }), "yellow box from the front");
    const magentaA = foundBox(await readPixels(windowed, a.path, [], { color: MAGENTA, tolerance: 60 }), "magenta box from the front");
    // Seen from +z the yellow box (x = -1.5) is on the left, the magenta one (x = 1.5) on the right.
    expect(centerX(yellowA)).toBeLessThan(0.45);
    expect(centerX(magentaA)).toBeGreaterThan(0.55);
    expect(Math.abs(centerY(yellowA) - 0.5)).toBeLessThan(0.15);
    const centres = await readPixels(windowed, a.path, [
      [centerX(yellowA), centerY(yellowA)],
      [centerX(magentaA), centerY(magentaA)],
    ]);
    expectColor(centres.pixels[0], YELLOW, 60, "centre of the yellow box");
    expectColor(centres.pixels[1], MAGENTA, 60, "centre of the magenta box");

    // From behind (-z) the boxes swap sides.
    const back = await windowed.ok<Record<string, unknown>>("set_editor_camera", { position: [0, 1, -7], look_at: [0, 0, 0] });
    expect(vec(back.position).map((v) => Math.round(v * 100) / 100 + 0)).toEqual([0, 1, -7]);
    const b = await shot("3d", "back");
    const yellowB = foundBox(await readPixels(windowed, b.path, [], { color: YELLOW, tolerance: 60 }), "yellow box from behind");
    const magentaB = foundBox(await readPixels(windowed, b.path, [], { color: MAGENTA, tolerance: 60 }), "magenta box from behind");
    expect(centerX(yellowB)).toBeGreaterThan(0.55);
    expect(centerX(magentaB)).toBeLessThan(0.45);

    // Closer, the boxes cover more of the view.
    await windowed.ok("set_editor_camera", { position: [0, 1, 4], look_at: [0, 0, 0] });
    const c = await shot("3d", "close");
    const yellowC = foundBox(await readPixels(windowed, c.path, [], { color: YELLOW, tolerance: 60 }), "yellow box up close");
    expect(yellowC.width * yellowC.height).toBeGreaterThan(yellowA.width * yellowA.height * 1.5);

    const compared = (await compareScreenshots.handler({ a: a.path, b: b.path, tolerance: 8, grid: 4 }, ownCtx)) as Compare;
    expect(compared.identical).toBe(false);
    expect(compared.changed_ratio).toBeGreaterThan(0.02);
  });

  it("set_editor_camera moves the 2D view: focusing a rectangle puts it in the middle of the 2D screenshot", async () => {
    await windowed.ok("open_scene", { path: RECTS_2D });
    const onYellow = await windowed.ok<Record<string, unknown>>("set_editor_camera", { viewport: "2d", focus: "Yellow", zoom: 1 });
    expect(onYellow.zoom).toBeCloseTo(1, 3);
    const a = await shot("2d", "yellow");
    expectColor((await readPixels(windowed, a.path, [[0.5, 0.5]])).pixels[0], YELLOW, 30, "middle of the 2D view on Yellow");

    const onMagenta = await windowed.ok<Record<string, unknown>>("set_editor_camera", { viewport: "2d", focus: "Magenta" });
    expect(vec(onMagenta.offset)[0] as number).toBeGreaterThan(vec(onYellow.offset)[0] as number);
    const b = await shot("2d", "magenta");
    expectColor((await readPixels(windowed, b.path, [[0.5, 0.5]])).pixels[0], MAGENTA, 30, "middle of the 2D view on Magenta");

    // Zoomed out far, both rectangles are in view, yellow left of magenta.
    await windowed.ok("set_editor_camera", { viewport: "2d", offset: [-600, -800], zoom: 0.5 });
    const c = await shot("2d", "both");
    const yellow = foundBox(await readPixels(windowed, c.path, [], { color: YELLOW, tolerance: 30 }), "yellow rectangle zoomed out");
    const magenta = foundBox(await readPixels(windowed, c.path, [], { color: MAGENTA, tolerance: 30 }), "magenta rectangle zoomed out");
    expect(centerX(yellow)).toBeLessThan(centerX(magenta));
    expect(Math.abs(yellow.width - magenta.width)).toBeLessThan(0.02);
  });
});
