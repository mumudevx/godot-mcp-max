import fs from "node:fs";
import path from "node:path";
import { expect } from "vitest";
import { REPO_ROOT } from "./paths.js";
import type { ToolSession } from "./project-tools.js";

/**
 * Scenes with known colours for the windowed pixel tests, copied to
 * res://pixels/. These tests open windows and run only with
 * GODOT_MCP_MAX_WINDOWED_TESTS=1.
 */
export const PIXEL_FIXTURE = path.join(REPO_ROOT, "test", "fixtures", "pixels");
export const BOXES_3D = "res://pixels/boxes3d.tscn";
export const RECTS_2D = "res://pixels/rects2d.tscn";
export const PIXEL_GAME = "res://pixels/game.tscn";

export const WINDOWED = process.env.GODOT_MCP_MAX_WINDOWED_TESTS === "1";

export function addPixelFixture(dir: string): void {
  fs.cpSync(PIXEL_FIXTURE, path.join(dir, "pixels"), { recursive: true });
}

export type Rgb = [number, number, number];

export interface Box {
  x: number;
  y: number;
  width: number;
  height: number;
}

export interface PixelInfo {
  width: number;
  height: number;
  pixels: Rgb[];
  found?: { count: number; box?: Box; fraction?: Box };
}

/**
 * Reads pixels of an image in the session's project: colours at points
 * ([x, y] fractions) and, with find, the box of the pixels near a colour.
 */
export async function readPixels(
  session: ToolSession,
  file: string,
  points: Array<[number, number]> = [],
  find?: { color: Rgb; tolerance?: number },
): Promise<PixelInfo> {
  return session.ok<PixelInfo>("internal.image_pixels", { path: file, points, ...(find ? { find } : {}) });
}

/** Asserts that a colour is close to the wanted one (each channel within tolerance). */
export function expectColor(actual: Rgb | undefined, wanted: Rgb, tolerance = 40, what = "pixel"): void {
  expect(actual, `${what} missing`).toBeDefined();
  const got = actual as Rgb;
  const close = got.every((value, i) => Math.abs(value - (wanted[i] as number)) <= tolerance);
  expect(close, `${what} is rgb(${got.join(", ")}), expected about rgb(${wanted.join(", ")})`).toBe(true);
}

/** The found box of readPixels as fractions; fails when nothing matched (at least minCount pixels). */
export function foundBox(info: PixelInfo, what: string, minCount = 50): Box {
  expect(info.found?.count ?? 0, `${what}: not enough matching pixels`).toBeGreaterThanOrEqual(minCount);
  return info.found?.fraction as Box;
}

export const centerX = (box: Box): number => box.x + box.width / 2;
export const centerY = (box: Box): number => box.y + box.height / 2;

export const YELLOW: Rgb = [255, 255, 0];
export const MAGENTA: Rgb = [255, 0, 255];
export const GREEN: Rgb = [0, 255, 0];
export const RED: Rgb = [255, 0, 0];
export const BLUE: Rgb = [0, 0, 255];
