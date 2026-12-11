import fs from "node:fs";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { EditorClient } from "../../src/bridge/editor-client.js";
import type { ServerConfig } from "../../src/config.js";
import { compareScreenshots } from "../../src/tools/editor.js";
import type { ToolContext } from "../../src/tools/manifest.js";
import { RichResult } from "../../src/tools/results.js";
import { captureFrames, getGameScreenshot, recordFrames } from "../../src/tools/runtime.js";
import type { ToolSession } from "../helpers/project-tools.js";
import { addPixelFixture, BLUE, expectColor, GREEN, PIXEL_GAME, readPixels, RED, WINDOWED } from "../helpers/pixel-tools.js";
import { playGame, RUNTIME_ALLOWED_ERRORS, startRuntimeSession } from "../helpers/runtime-tools.js";

// get_game_screenshot, capture_frames and record_frames. A headless game
// draws nothing (its refusal is tested in runtime-inspect), so here the game
// runs with the test hook GODOT_MCP_MAX_TEST_SCREENSHOT=generated: a
// generated image that moves with the frame number stands in for its pixels,
// and the whole file and image pipeline runs. Tests of real pixels need a
// game with a window and run only with GODOT_MCP_MAX_WINDOWED_TESTS=1.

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

const pngSize = (file: string): { width: number; height: number } => {
  const bytes = fs.readFileSync(file);
  expect(bytes.subarray(1, 4).toString()).toBe("PNG");
  return { width: bytes.readUInt32BE(16), height: bytes.readUInt32BE(20) };
};

describe("with generated game pixels", () => {
  let session: ToolSession;
  let client: EditorClient;
  let ctx: ToolContext;
  const dataDir = (...parts: string[]): string => path.join(session.projectDir, ".godot", "mcp_max", ...parts);

  beforeAll(async () => {
    session = await startRuntimeSession({ env: { GODOT_MCP_MAX_TEST_SCREENSHOT: "generated" } });
    client = new EditorClient({ locateProject: () => session.projectDir });
    ctx = { editor: client, config: {} as ServerConfig };
    await playGame(session);
  });

  afterAll(async () => {
    client?.close();
    if (session?.editor.running) await session.ok("stop_scene");
    await session?.stop(RUNTIME_ALLOWED_ERRORS);
  });

  it("get_game_screenshot writes a scaled PNG to the screenshot folder and removes the game's temp file", async () => {
    const shot = await session.ok<Shot>("get_game_screenshot", { max_size: 320 });
    expect(shot).toMatchObject({ width: 320, height: 180, original_width: 640, original_height: 360 });
    expect(shot.path).toMatch(/^res:\/\/\.godot\/mcp_max\/screenshots\/game_\d+_\d{3}\.png$/);
    expect(shot.frame).toBeGreaterThan(0);
    expect(pngSize(shot.absolute_path)).toEqual({ width: 320, height: 180 });
    const tmp = dataDir("tmp");
    expect(fs.existsSync(tmp) ? fs.readdirSync(tmp).filter((f) => f.startsWith("game_screenshot")) : []).toEqual([]);
    const full = await session.ok<Shot>("get_game_screenshot");
    expect(full).toMatchObject({ width: 640, height: 360 });
  });

  it("get_game_screenshot keeps the image at save_path, and refuses bad paths and sizes", async () => {
    const saved = await session.ok<Shot>("get_game_screenshot", { save_path: "res://shots/game.png" });
    expect(saved.path).toBe("res://shots/game.png");
    expect(pngSize(path.join(session.projectDir, "shots", "game.png"))).toEqual({ width: 640, height: 360 });
    expect((await session.fail("get_game_screenshot", { save_path: "res://shots/game.jpg" })).code).toBe("invalid_params");
    expect((await session.fail("get_game_screenshot", { save_path: "res://../x.png" })).code).toBe("invalid_params");
    expect((await session.fail("get_game_screenshot", { max_size: 0 })).code).toBe("invalid_params");
    expect((await session.fail("get_game_screenshot", { max_size: 4097 })).code).toBe("invalid_params");
  });

  it("capture_frames writes count frames interval_frames apart, scaled, into a new folder", async () => {
    const captured = await session.ok<Captured>("capture_frames", { count: 3, interval_frames: 5, max_size: 160 });
    expect(captured.folder).toMatch(/^res:\/\/\.godot\/mcp_max\/captures\/\d+_\d+_\d+$/);
    expect(captured.frames.map((f) => f.index)).toEqual([0, 1, 2]);
    for (const [i, frame] of captured.frames.entries()) {
      expect(frame.path).toBe(`${captured.folder}/frame_0${i}.png`);
      expect(frame).toMatchObject({ width: 160, height: 90 });
      expect(pngSize(frame.absolute_path)).toEqual({ width: 160, height: 90 });
      if (i > 0) {
        expect(frame.frame - (captured.frames[i - 1]?.frame as number)).toBe(5);
        expect(frame.time_ms).toBeGreaterThanOrEqual(captured.frames[i - 1]?.time_ms as number);
      }
    }
    expect(captured.frames[0]?.time_ms).toBe(0);
    // The frames differ (the generated square moves), which compare_screenshots sees.
    const compared = (await compareScreenshots.handler({ a: captured.frames[0]?.path as string, b: captured.frames[2]?.path as string, tolerance: 0, grid: 4 }, ctx)) as {
      identical: boolean;
      changed_ratio: number;
    };
    expect(compared.identical).toBe(false);
    expect(compared.changed_ratio).toBeGreaterThan(0);
  });

  it("capture_frames keeps the newest five folders and refuses bad input", async () => {
    for (let i = 0; i < 6; i++) await session.ok("capture_frames", { count: 1, max_size: 32 });
    expect(fs.readdirSync(dataDir("captures"))).toHaveLength(5);
    expect((await session.fail("capture_frames", { count: 31 })).code).toBe("invalid_params");
    expect((await session.fail("capture_frames", { count: 0 })).code).toBe("invalid_params");
    expect((await session.fail("capture_frames", { interval_frames: 0 })).code).toBe("invalid_params");
    expect((await session.fail("capture_frames", { interval_frames: 121 })).code).toBe("invalid_params");
    expect((await session.fail("capture_frames", { max_size: 0 })).code).toBe("invalid_params");
  });

  it("record_frames writes numbered PNGs at the requested rate", async () => {
    const recorded = await session.ok<Recorded>("record_frames", { duration_ms: 600, fps: 10, max_size: 64 });
    expect(recorded).toMatchObject({ fps: 10, duration_ms: 600 });
    expect(recorded.folder).toMatch(/^res:\/\/\.godot\/mcp_max\/recordings\/\d+_\d+_\d+$/);
    expect(recorded.frames + recorded.dropped_frames).toBe(6);
    expect(recorded.frames).toBeGreaterThanOrEqual(3);
    const files = fs.readdirSync(recorded.absolute_folder).sort();
    expect(files).toEqual(Array.from({ length: recorded.frames }, (_, i) => `frame_${String(i + 1).padStart(5, "0")}.png`));
    expect(pngSize(path.join(recorded.absolute_folder, files[0] as string))).toEqual({ width: 64, height: 36 });
  });

  it("record_frames keeps the newest five recordings and refuses bad input", async () => {
    for (let i = 0; i < 5; i++) await session.ok("record_frames", { duration_ms: 50, fps: 20, max_size: 16 });
    expect(fs.readdirSync(dataDir("recordings"))).toHaveLength(5);
    expect((await session.fail("record_frames", { duration_ms: 30_001 })).code).toBe("invalid_params");
    expect((await session.fail("record_frames", { duration_ms: 0 })).code).toBe("invalid_params");
    expect((await session.fail("record_frames", { fps: 61 })).code).toBe("invalid_params");
    expect((await session.fail("record_frames", { fps: 0 })).code).toBe("invalid_params");
  });
});

describe("the server side of the pixel tools", () => {
  let session: ToolSession;
  let client: EditorClient;
  let ctx: ToolContext;

  beforeAll(async () => {
    session = await startRuntimeSession({ env: { GODOT_MCP_MAX_TEST_SCREENSHOT: "generated" } });
    client = new EditorClient({ locateProject: () => session.projectDir });
    ctx = { editor: client, config: {} as ServerConfig };
    await playGame(session);
  });

  afterAll(async () => {
    client?.close();
    if (session?.editor.running) await session.ok("stop_scene");
    await session?.stop(RUNTIME_ALLOWED_ERRORS);
  });

  it("get_game_screenshot returns the PNG as an image block and the JSON without the absolute path", async () => {
    const result = await getGameScreenshot.handler({ max_size: 200 }, ctx);
    expect(result).toBeInstanceOf(RichResult);
    const rich = result as RichResult;
    expect(rich.structured).toMatchObject({ width: 200, height: 113, path: expect.stringMatching(/^res:\/\/\.godot\/mcp_max\/screenshots\/game_/) });
    expect(rich.structured.absolute_path).toBeUndefined();
    expect(rich.images).toHaveLength(1);
    expect(rich.images[0]?.mimeType).toBe("image/png");
    expect(Buffer.from(rich.images[0]?.data as string, "base64").subarray(1, 4).toString()).toBe("PNG");
  });

  it("capture_frames returns every frame as an image block, in order, without absolute paths", async () => {
    const rich = (await captureFrames.handler({ count: 3, interval_frames: 2, max_size: 64 }, ctx)) as RichResult;
    const frames = rich.structured.frames as Array<Record<string, unknown>>;
    expect(frames.map((f) => f.index)).toEqual([0, 1, 2]);
    for (const frame of frames) expect(frame.absolute_path).toBeUndefined();
    expect(rich.structured.not_inlined).toBeUndefined();
    expect(rich.images).toHaveLength(3);
  });

  it("record_frames returns no images", async () => {
    const result = await recordFrames.handler({ duration_ms: 200, fps: 10, max_size: 32 }, ctx);
    expect(result).not.toBeInstanceOf(RichResult);
    expect(result).toMatchObject({ fps: 10, duration_ms: 200 });
  });
});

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

    const rich = (await getGameScreenshot.handler({ max_size: 400 }, ctx)) as RichResult;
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

    const rich = (await captureFrames.handler({ count: 2, interval_frames: 5, max_size: 320 }, ctx)) as RichResult;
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

// A game window that draws no frame (macOS skips drawing a minimised or
// fully covered window) makes the capture tools fail with game_not_drawing
// within about two seconds instead of hanging until the call times out. The
// test hook GODOT_MCP_MAX_TEST_SCREENSHOT=stalled makes a headless game
// behave like such a window.
describe("with a game that stopped drawing", () => {
  let session: ToolSession;

  beforeAll(async () => {
    session = await startRuntimeSession({ env: { GODOT_MCP_MAX_TEST_SCREENSHOT: "stalled" } });
    await playGame(session);
  });

  afterAll(async () => {
    if (session?.editor.running) await session.ok("stop_scene");
    await session?.stop(RUNTIME_ALLOWED_ERRORS);
  });

  it("get_game_screenshot, capture_frames and record_frames fail with game_not_drawing after about 2 s", async () => {
    for (const [method, params] of [
      ["get_game_screenshot", {}],
      ["capture_frames", { count: 3, interval_frames: 2 }],
      ["record_frames", { duration_ms: 500, fps: 10 }],
    ] as const) {
      const started = Date.now();
      const err = await session.fail(method, params);
      const took = Date.now() - started;
      expect(err.code, method).toBe("game_not_drawing");
      expect(err.message).toMatch(/drew no frame within \d+ ms/);
      expect(err.data).toMatchObject({ can_draw: true });
      expect(took, method).toBeGreaterThanOrEqual(1900);
      expect(took, method).toBeLessThan(8000);
    }
    // The game keeps answering.
    expect((await session.ok<{ returned: number }>("execute_game_script", { code: "return 1 + 1" })).returned).toBe(2);
  });
});
