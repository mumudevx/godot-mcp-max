import fs from "node:fs";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { EditorClient } from "../../src/bridge/editor-client.js";
import type { ServerConfig } from "../../src/config.js";
import { compareScreenshots, getEditorScreenshot } from "../../src/tools/editor.js";
import type { ToolContext } from "../../src/tools/manifest.js";
import { RichResult } from "../../src/tools/results.js";
import { ToolSession } from "../helpers/project-tools.js";

let session: ToolSession;
let client: EditorClient;
let ctx: ToolContext;

beforeAll(async () => {
  session = await ToolSession.start();
  client = new EditorClient({ locateProject: () => session.projectDir });
  ctx = { editor: client, config: {} as ServerConfig };
});

afterAll(async () => {
  client?.close();
  await session?.stop();
});

type Rgba = [number, number, number, number];

async function makeImage(
  name: string,
  width: number,
  height: number,
  color: Rgba,
  rects: Array<{ x: number; y: number; w: number; h: number; color: Rgba }> = [],
  format = "png",
): Promise<string> {
  const made = await session.ok<{ path: string }>("internal.make_image", {
    path: `res://shots/${name}.png`,
    width,
    height,
    color,
    rects,
    format,
  });
  return made.path;
}

type Compare = {
  same_size: boolean;
  width: number;
  height: number;
  changed_ratio: number;
  mean_difference: number;
  max_difference: number;
  bounding_box: { x: number; y: number; width: number; height: number } | null;
  regions: Array<{ row: number; column: number; changed_ratio: number }>;
  identical: boolean;
  diff_path?: string;
};

const compare = async (args: Record<string, unknown>): Promise<Compare> =>
  (await compareScreenshots.handler({ tolerance: 8, grid: 4, ...args }, ctx)) as Compare;

const tmpFiles = (): string[] => {
  const dir = path.join(session.projectDir, ".godot", "mcp_max", "tmp");
  return fs.existsSync(dir) ? fs.readdirSync(dir) : [];
};

describe("get_editor_screenshot", () => {
  it("fails with headless_editor in a headless editor", async () => {
    const error = await session.fail("get_editor_screenshot");
    expect(error.code).toBe("headless_editor");
    expect(error.message).toMatch(/headless/);
    expect(error.data).toEqual({ display_server: "headless" });
    for (const target of ["3d", "2d"]) expect((await session.fail("get_editor_screenshot", { target })).code).toBe("headless_editor");
  });

  it("checks its arguments before capturing", async () => {
    expect((await session.fail("get_editor_screenshot", { target: "game" })).code).toBe("invalid_params");
    expect((await session.fail("get_editor_screenshot", { max_size: 0 })).code).toBe("invalid_params");
    expect((await session.fail("get_editor_screenshot", { max_size: 5000 })).code).toBe("invalid_params");
    expect((await session.fail("get_editor_screenshot", { save_path: "res://shot.jpg" })).code).toBe("invalid_params");
    expect((await session.fail("get_editor_screenshot", { save_path: "res://.godot/x.png" })).code).toBe("invalid_params");
  });

  it("the pipeline scales to max_size, writes the PNG and keeps the newest 20", async () => {
    const first = await session.ok<Record<string, unknown>>("internal.screenshot_pipeline", { width: 1920, height: 1080, max_size: 640 });
    expect(first).toMatchObject({ width: 640, height: 360, original_width: 1920, original_height: 1080 });
    expect(String(first.path)).toMatch(/^res:\/\/\.godot\/mcp_max\/screenshots\/editor_\d+_\d{3}\.png$/);
    expect(fs.existsSync(String(first.absolute_path))).toBe(true);
    const small = await session.ok<Record<string, unknown>>("internal.screenshot_pipeline", { width: 300, height: 200 });
    expect(small).toMatchObject({ width: 300, height: 200 });
    for (let i = 0; i < 21; i++) await session.ok("internal.screenshot_pipeline", { width: 16, height: 16 });
    const dir = path.join(session.projectDir, ".godot", "mcp_max", "screenshots");
    const files = fs.readdirSync(dir).filter((f) => f.endsWith(".png"));
    expect(files).toHaveLength(20);
    expect(files).not.toContain(path.basename(String(first.path)));
  });

  it("writes to save_path inside the project", async () => {
    const saved = await session.ok<Record<string, unknown>>("internal.screenshot_pipeline", {
      width: 100,
      height: 50,
      save_path: "res://shots/kept.png",
    });
    expect(saved.path).toBe("res://shots/kept.png");
    expect(fs.existsSync(path.join(session.projectDir, "shots", "kept.png"))).toBe(true);
  });

  it("the server tool passes the headless error on", async () => {
    const error = (await getEditorScreenshot.handler({ target: "editor", max_size: 1280 }, ctx).catch((e: unknown) => e)) as {
      code?: string;
    };
    expect(error.code).toBe("headless_editor");
  });
});

describe("compare_screenshots", () => {
  it("finds identical images identical", async () => {
    const a = await makeImage("same_a", 64, 48, [20, 40, 60, 255]);
    const b = await makeImage("same_b", 64, 48, [20, 40, 60, 255]);
    const result = await compare({ a, b });
    expect(result).toMatchObject({ same_size: true, width: 64, height: 48, changed_ratio: 0, max_difference: 0, bounding_box: null, identical: true });
    expect(result.regions).toHaveLength(16);
    expect(tmpFiles()).toEqual([]);
  });

  it("finds one changed pixel", async () => {
    const a = await makeImage("px_a", 40, 40, [0, 0, 0, 255]);
    const b = await makeImage("px_b", 40, 40, [0, 0, 0, 255], [{ x: 37, y: 2, w: 1, h: 1, color: [255, 255, 255, 255] }]);
    const result = await compare({ a, b });
    expect(result.identical).toBe(false);
    expect(result.changed_ratio).toBeCloseTo(1 / 1600, 6);
    expect(result.max_difference).toBe(255);
    expect(result.bounding_box).toEqual({ x: 37, y: 2, width: 1, height: 1 });
    expect(result.regions.filter((r) => r.changed_ratio > 0)).toEqual([{ row: 0, column: 3, changed_ratio: 0.01 }]);
  });

  it("finds a changed rectangle and writes a diff image", async () => {
    const a = await makeImage("rect_a", 100, 80, [30, 30, 30, 255]);
    const b = await makeImage("rect_b", 100, 80, [30, 30, 30, 255], [{ x: 10, y: 20, w: 30, h: 15, color: [200, 0, 0, 255] }]);
    const result = await compare({ a, b, diff_path: "res://shots/diff.png" });
    expect(result.bounding_box).toEqual({ x: 10, y: 20, width: 30, height: 15 });
    expect(result.changed_ratio).toBeCloseTo((30 * 15) / 8000, 6);
    expect(result.diff_path).toBe("res://shots/diff.png");
    const png = fs.readFileSync(path.join(session.projectDir, "shots", "diff.png"));
    expect(png.subarray(1, 4).toString()).toBe("PNG");
    expect(png.readUInt32BE(16)).toBe(100);
    expect(png.readUInt32BE(20)).toBe(80);
    expect(tmpFiles()).toEqual([]);
  });

  it("ignores a brightness shift within tolerance and reports one beyond it", async () => {
    const a = await makeImage("bright_a", 32, 32, [100, 100, 100, 255]);
    const within = await makeImage("bright_b", 32, 32, [106, 106, 106, 255]);
    const beyond = await makeImage("bright_c", 32, 32, [120, 120, 120, 255]);
    const small = await compare({ a, b: within });
    expect(small).toMatchObject({ changed_ratio: 0, max_difference: 6, identical: false, bounding_box: null });
    expect(small.mean_difference).toBeCloseTo(6, 3);
    const big = await compare({ a, b: beyond });
    expect(big).toMatchObject({ changed_ratio: 1, max_difference: 20, bounding_box: { x: 0, y: 0, width: 32, height: 32 } });
    expect((await compare({ a, b: beyond, tolerance: 20 })).changed_ratio).toBe(0);
  });

  it("compares images of different sizes after scaling b to a", async () => {
    const a = await makeImage("size_a", 64, 64, [0, 128, 0, 255]);
    const b = await makeImage("size_b", 32, 32, [0, 128, 0, 255]);
    const result = await compare({ a, b });
    expect(result).toMatchObject({ same_size: false, width: 64, height: 64, changed_ratio: 0, identical: false });
  });

  it("reads JPG and WebP, and screenshots from the screenshot folder", async () => {
    const png = await makeImage("fmt_png", 16, 16, [10, 200, 30, 255]);
    const jpg = await makeImage("fmt_jpg", 16, 16, [10, 200, 30, 255], [], "jpg");
    const webp = await makeImage("fmt_webp", 16, 16, [10, 200, 30, 255], [], "webp");
    expect((await compare({ a: png, b: webp })).identical).toBe(true);
    expect((await compare({ a: png, b: jpg, tolerance: 10 })).changed_ratio).toBe(0);
    const shot = await session.ok<{ path: string }>("internal.screenshot_pipeline", { width: 16, height: 16 });
    expect((await compare({ a: shot.path, b: shot.path })).identical).toBe(true);
  });

  it("compares a 1920x1080 pair within 2 s", async () => {
    const a = await makeImage("big_a", 1920, 1080, [50, 60, 70, 255]);
    const b = await makeImage("big_b", 1920, 1080, [50, 60, 70, 255], [{ x: 100, y: 100, w: 400, h: 300, color: [255, 255, 0, 255] }]);
    const started = performance.now();
    const result = await compare({ a, b });
    const elapsed = performance.now() - started;
    expect(result.bounding_box).toEqual({ x: 100, y: 100, width: 400, height: 300 });
    expect(elapsed, `took ${Math.round(elapsed)} ms`).toBeLessThan(2_000);
    console.info(`compare_screenshots 1920x1080: ${Math.round(elapsed)} ms`);
  });

  it("refuses paths it may not read or write", async () => {
    const a = await makeImage("ref_a", 8, 8, [0, 0, 0, 255]);
    const cases: Array<[Record<string, unknown>, string]> = [
      [{ a, b: "res://shots/missing.png" }, "not_found"],
      [{ a, b: "res://project.godot" }, "invalid_params"],
      [{ a, b: "res://.godot/mcp_max/endpoint.json" }, "invalid_params"],
      [{ a, b: "res://.godot/imported/x.png" }, "invalid_params"],
      [{ a, b: "/etc/hosts.png" }, "invalid_params"],
      [{ a, b: a, diff_path: "res://shots/diff.jpg" }, "invalid_params"],
      [{ a, b: a, diff_path: "res://.godot/diff.png" }, "invalid_params"],
    ];
    for (const [args, code] of cases) {
      const error = (await compare(args).catch((e: unknown) => e)) as { code?: string };
      expect(error.code, JSON.stringify(args)).toBe(code);
    }
    expect(tmpFiles()).toEqual([]);
  });
});

describe.skipIf(process.env.GODOT_MCP_MAX_WINDOWED_TESTS !== "1")("get_editor_screenshot in a windowed editor", () => {
  it("captures the editor, the 3D view and the 2D view", async () => {
    const windowed = await ToolSession.start(undefined, { headless: false });
    try {
      const own = new EditorClient({ locateProject: () => windowed.projectDir });
      const ownCtx: ToolContext = { editor: own, config: {} as ServerConfig };
      try {
        for (const target of ["editor", "3d", "2d"] as const) {
          const result = await getEditorScreenshot.handler({ target, max_size: 800 }, ownCtx);
          expect(result).toBeInstanceOf(RichResult);
          const rich = result as RichResult;
          expect(rich.images).toHaveLength(1);
          expect(rich.structured.width as number).toBeLessThanOrEqual(800);
          expect(rich.structured.original_width as number).toBeGreaterThan(0);
        }
      } finally {
        own.close();
      }
    } finally {
      // Not ToolSession.stop(): it asserts that no editor of this file is left,
      // and the file's headless editor is still running.
      windowed.client.close();
      await windowed.editor.stop();
    }
  });
});
