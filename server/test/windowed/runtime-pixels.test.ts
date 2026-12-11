import fs from "node:fs";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { EditorClient } from "../../src/bridge/editor-client.js";
import type { ServerConfig } from "../../src/config.js";
import { compareScreenshots } from "../../src/tools/editor.js";
import type { ToolContext } from "../../src/tools/manifest.js";
import { RichResult } from "../../src/tools/results.js";
import { captureFrames, getGameScreenshot } from "../../src/tools/runtime.js";
import type { ToolSession } from "../helpers/project-tools.js";
import { addPixelFixture, BLUE, expectColor, GREEN, PIXEL_GAME, readPixels, RED } from "../helpers/pixel-tools.js";
import { playGame, RUNTIME_ALLOWED_ERRORS, startRuntimeSession } from "../helpers/runtime-tools.js";
import { retryNotDrawing, WINDOWED } from "../helpers/windowed.js";

interface Shot {
  path: string;
  absolute_path: string;
  width: number;
  height: number;
  original_width: number;
  original_height: number;
  frame: number;
}

interface Captured {
  folder: string;
  frames: Array<{ index: number; frame: number; time_ms: number; path: string; absolute_path: string; width: number; height: number }>;
}

interface Recorded {
  folder: string;
  absolute_folder: string;
  frames: number;
  fps: number;
  duration_ms: number;
  dropped_frames: number;
}

// Real pixels: a game with a window. Not run by default (it opens a window
// on the screen); set GODOT_MCP_MAX_WINDOWED_TESTS=1 to run. The game
// (test/fixtures/pixels/game.tscn) has a green background and a red 100 px
// square at y 200 to 300 whose x is (engine frame * 4) mod 800, so every
// frame's content is known from its frame number.
describe.skipIf(!WINDOWED)("with a windowed game", () => {
  let session: ToolSession;
  let client: EditorClient;
  let ctx: ToolContext;

  beforeAll(async () => {
    session = await startRuntimeSession({ headlessGame: false, mutate: addPixelFixture });
    client = new EditorClient({ locateProject: () => session.projectDir });
    ctx = { editor: client, config: {} as ServerConfig };
    await playGame(session, PIXEL_GAME);
  });

  afterAll(async () => {
    client?.close();
    if (session?.editor.running) await session.ok("stop_scene");
    await session?.stop(RUNTIME_ALLOWED_ERRORS);
  });

  /**
   * Checks where the red square is in a frame of the game: x from the frame
   * number, y 200 to 300. The fixture project stretches canvas items to a
   * 720 units high view (aspect expand), so one unit is height / 720 pixels.
   */
  async function expectSquareAt(file: string, frame: number, height: number, what: string): Promise<void> {
    const scale = height / 720;
    const info = await readPixels(session, file, [], { color: RED, tolerance: 60 });
    expect(info.found?.count ?? 0, `${what}: no red square`).toBeGreaterThan(20);
    const box = info.found?.box as { x: number; y: number; width: number; height: number };
    // The frame counter of a capture and of the game's _process may differ by one or two.
    const candidates = [-2, -1, 0, 1, 2].map((d) => (((frame + d) * 4) % 800) * scale);
    const nearest = Math.min(...candidates.map((x) => Math.abs(x - box.x)));
    expect(nearest, `${what}: square at x ${box.x}, frame ${frame} puts it at ${candidates[2]}`).toBeLessThanOrEqual(Math.max(2, 4 * scale));
    expect(Math.abs(box.y - 200 * scale), `${what}: square top`).toBeLessThanOrEqual(2);
    expect(Math.abs(box.width - 100 * scale), `${what}: square width`).toBeLessThanOrEqual(3);
    expect(Math.abs(box.height - 100 * scale), `${what}: square height`).toBeLessThanOrEqual(3);
  }

  it("get_game_screenshot returns the game's pixels, and a change in the game shows in the next one", async () => {
    const before = await session.ok<Shot>("get_game_screenshot", { save_path: "res://shots/before.png" });
    expect(before.original_width).toBeGreaterThan(0);
    const colours = await readPixels(session, before.path, [
      [0.9, 0.1],
      [0.1, 0.9],
    ]);
    expectColor(colours.pixels[0], GREEN, 40, "background top right");
    expectColor(colours.pixels[1], GREEN, 40, "background bottom left");
    await expectSquareAt(before.path, before.frame, before.height, "before");

    await session.ok("set_game_node_property", { path: "Background", property: "color", value: "#0000ff" });
    const after = await session.ok<Shot>("get_game_screenshot", { save_path: "res://shots/after.png" });
    expectColor((await readPixels(session, after.path, [[0.9, 0.1]])).pixels[0], BLUE, 40, "background after the change");
    const compared = (await compareScreenshots.handler({ a: before.path, b: after.path, tolerance: 8, grid: 4 }, ctx)) as {
      identical: boolean;
      changed_ratio: number;
    };
    expect(compared.identical).toBe(false);
    expect(compared.changed_ratio).toBeGreaterThan(0.8);
    await session.ok("set_game_node_property", { path: "Background", property: "color", value: "#00ff00" });

    const rich = (await retryNotDrawing("get_game_screenshot (server tool)", () => getGameScreenshot.handler({ max_size: 400 }, ctx))) as RichResult;
    expect(rich.images).toHaveLength(1);
    expect(Math.max(rich.structured.width as number, rich.structured.height as number)).toBe(400);
  });

  it("capture_frames returns frames in which the square has moved as far as their frame numbers say", async () => {
    const captured = await session.ok<Captured>("capture_frames", { count: 3, interval_frames: 10, max_size: 800 });
    expect(captured.frames).toHaveLength(3);
    for (const [i, frame] of captured.frames.entries()) {
      if (i > 0) expect(frame.frame - (captured.frames[i - 1]?.frame as number)).toBe(10);
      await expectSquareAt(frame.path, frame.frame, frame.height, `frame ${i}`);
    }
    const first = captured.frames[0] as Captured["frames"][number];
    const last = captured.frames[2] as Captured["frames"][number];
    const compared = (await compareScreenshots.handler({ a: first.path, b: last.path, tolerance: 8, grid: 4 }, ctx)) as {
      bounding_box: { y: number; height: number } | null;
    };
    // Only the band the square moves in changed.
    expect(compared.bounding_box).not.toBeNull();
    const box = compared.bounding_box as { y: number; height: number };
    const scale = first.height / 720;
    expect(box.y).toBeGreaterThanOrEqual(Math.floor(200 * scale) - 2);
    expect(box.y + box.height).toBeLessThanOrEqual(Math.ceil(300 * scale) + 2);

    const rich = (await retryNotDrawing("capture_frames (server tool)", () => captureFrames.handler({ count: 2, interval_frames: 5, max_size: 320 }, ctx))) as RichResult;
    expect(rich.images).toHaveLength(2);
  });

  it("record_frames writes frames in which the square moves", async () => {
    const recorded = await session.ok<Recorded>("record_frames", { duration_ms: 1000, fps: 10, max_size: 800 });
    // Every slot is a written or a dropped frame. Slots are dropped only when the game itself stalls (a
    // machine busy with parallel windowed tests); frames are written on worker threads.
    expect(recorded.frames + recorded.dropped_frames).toBe(10);
    expect(recorded.frames).toBeGreaterThanOrEqual(recorded.dropped_frames === 0 ? 10 : 2);
    const files = fs.readdirSync(recorded.absolute_folder).sort();
    expect(files).toHaveLength(recorded.frames);
    const xs: number[] = [];
    for (const file of files) {
      const info = await readPixels(session, path.join(recorded.absolute_folder, file), [[0.9, 0.1]], { color: RED, tolerance: 60 });
      expectColor(info.pixels[0], GREEN, 40, `${file} background`);
      expect(info.found?.count ?? 0, `${file}: no red square`).toBeGreaterThan(20);
      xs.push(info.found?.box?.x as number);
    }
    // The square moves 4 px per frame and wraps at 800: consecutive recorded frames show it in different places.
    const distinct = new Set(xs.map((x) => Math.round(x / 4)));
    expect(distinct.size).toBeGreaterThanOrEqual(Math.min(xs.length, 4));
  });

  // Last in this file's windowed block: the window stays minimised until the
  // game is stopped (restoring it could take the keyboard focus).
  it("a minimised game window is game_not_drawing within about 2 s, not a hang", async () => {
    await session.ok("execute_game_script", {
      code: "DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_MINIMIZED)\nreturn true",
    });
    await session.ok("execute_game_script", { code: "await Engine.get_main_loop().process_frame\nreturn DisplayServer.window_can_draw()" });
    const started = Date.now();
    const shot = await session.fail("get_game_screenshot");
    expect(shot.code).toBe("game_not_drawing");
    const frames = await session.fail("capture_frames", { count: 2, interval_frames: 5 });
    expect(frames.code).toBe("game_not_drawing");
    expect(Date.now() - started).toBeLessThan(10_000);
    expect(shot.data).toMatchObject({ can_draw: false });
  });
});
