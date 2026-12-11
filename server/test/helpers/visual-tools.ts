import fs from "node:fs";
import path from "node:path";
import { REPO_ROOT } from "./paths.js";
import { ToolSession } from "./project-tools.js";
import type { EditFields } from "./node-tools.js";
import { readPixels, type Rgb } from "./pixel-tools.js";

/** Scenes, a mesh library, a particles shader and resource files for the visual tools, copied to res://visual/. */
export const VISUAL_FIXTURE = path.join(REPO_ROOT, "test", "fixtures", "visual");
export const VISUAL_DIR = "res://visual";
export const vis = (name: string): string => `${VISUAL_DIR}/${name}`;
export const TILES = vis("tiles.tres");
export const SWIRL = vis("swirl.gdshader");
export const SHARED_PROCESS = vis("shared_process.tres");
export const SHARED_ENV = vis("shared_env.tres");
export const METAL = vis("metal.tres");
export const RAMP = vis("ramp.tres");

export type SceneKind = "world" | "canvas";

/** Copies the visual fixture into a project folder, with one copy of world.tscn or canvas.tscn per scene name. */
export function addVisualFixture(dir: string, scenes: Record<string, SceneKind> = {}): void {
  const target = path.join(dir, "visual");
  fs.cpSync(VISUAL_FIXTURE, target, { recursive: true });
  for (const [name, kind] of Object.entries(scenes)) {
    const text = fs.readFileSync(path.join(VISUAL_FIXTURE, `${kind}.tscn`), "utf8");
    const root = name.replace(/\.tscn$/, "").replace(/(^|_)(\w)/g, (_m, _s: string, c: string) => c.toUpperCase());
    fs.writeFileSync(path.join(target, name), text.replace(/\[node name="(World|Canvas)"/, `[node name="${root}"`));
  }
}

/** Starts an editor on a fixture copy with the visual fixture and the given scene copies. */
export async function startVisualSession(scenes: Record<string, SceneKind> = {}, options: { headless?: boolean; mutate?: (dir: string) => void } = {}): Promise<ToolSession> {
  return ToolSession.start(
    (dir) => {
      addVisualFixture(dir, scenes);
      options.mutate?.(dir);
    },
    options.headless === undefined ? {} : { headless: options.headless },
  );
}

export interface Change {
  property: string;
  old_value: unknown;
  value: unknown;
  unchanged?: boolean;
}

export interface VisualEdit extends EditFields {
  changes?: Change[];
  warnings?: string[];
}

/** The changes of a result as {property: value}, without unchanged entries. */
export function changed(result: { changes?: Change[] }): Record<string, unknown> {
  const out: Record<string, unknown> = {};
  for (const c of result.changes ?? []) if (!c.unchanged) out[c.property] = c.value;
  return out;
}

/** Mean colour of a grid of points inside a box of fractions [x0, y0, x1, y1]. */
export async function regionMean(session: ToolSession, file: string, box: [number, number, number, number], steps = 6): Promise<Rgb> {
  const points: Array<[number, number]> = [];
  for (let i = 0; i < steps; i++) for (let j = 0; j < steps; j++) points.push([box[0] + ((box[2] - box[0]) * (i + 0.5)) / steps, box[1] + ((box[3] - box[1]) * (j + 0.5)) / steps]);
  const { pixels } = await readPixels(session, file, points);
  const sum = pixels.reduce((acc, p) => [acc[0] + p[0], acc[1] + p[1], acc[2] + p[2]] as Rgb, [0, 0, 0] as Rgb);
  return sum.map((v) => v / pixels.length) as Rgb;
}

/** Sum of absolute channel differences of the points of a box in two images. */
export async function regionDifference(session: ToolSession, a: string, b: string, box: [number, number, number, number], steps = 8): Promise<number> {
  const points: Array<[number, number]> = [];
  for (let i = 0; i < steps; i++) for (let j = 0; j < steps; j++) points.push([box[0] + ((box[2] - box[0]) * (i + 0.5)) / steps, box[1] + ((box[3] - box[1]) * (j + 0.5)) / steps]);
  const [pa, pb] = await Promise.all([readPixels(session, a, points), readPixels(session, b, points)]);
  let total = 0;
  pa.pixels.forEach((p, i) => {
    const q = pb.pixels[i] as Rgb;
    total += Math.abs(p[0] - q[0]) + Math.abs(p[1] - q[1]) + Math.abs(p[2] - q[2]);
  });
  return total / points.length;
}

export const luminance = (c: Rgb): number => 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2];


/**
 * Fraction of a dense grid of points inside a box whose colour differs
 * between two images by more than threshold (sum of channel differences).
 * Small moving things (particles) change few points a lot, which a mean
 * over the box would hide.
 */
export async function changedFraction(session: ToolSession, a: string, b: string, box: [number, number, number, number], steps = 32, threshold = 30): Promise<number> {
  const points: Array<[number, number]> = [];
  for (let i = 0; i < steps; i++) for (let j = 0; j < steps; j++) points.push([box[0] + ((box[2] - box[0]) * (i + 0.5)) / steps, box[1] + ((box[3] - box[1]) * (j + 0.5)) / steps]);
  const [pa, pb] = await Promise.all([readPixels(session, a, points), readPixels(session, b, points)]);
  let changed = 0;
  pa.pixels.forEach((p, i) => {
    const q = pb.pixels[i] as Rgb;
    if (Math.abs(p[0] - q[0]) + Math.abs(p[1] - q[1]) + Math.abs(p[2] - q[2]) > threshold) changed++;
  });
  return changed / points.length;
}

/**
 * How soft the things drawn in a box are: of the grid points brighter than
 * the background (luminance above 12), the fraction whose luminance is
 * between 30 and 220. A hard-edged square is nearly all full or nothing; a
 * soft round particle fades over a wide ring.
 */
export async function softFraction(session: ToolSession, file: string, box: [number, number, number, number], steps = 40): Promise<{ lit: number; soft: number }> {
  const points: Array<[number, number]> = [];
  for (let i = 0; i < steps; i++) for (let j = 0; j < steps; j++) points.push([box[0] + ((box[2] - box[0]) * (i + 0.5)) / steps, box[1] + ((box[3] - box[1]) * (j + 0.5)) / steps]);
  const { pixels } = await readPixels(session, file, points);
  const lit = pixels.map(luminance).filter((l) => l > 12);
  const soft = lit.filter((l) => l > 30 && l < 220).length;
  return { lit: lit.length, soft: lit.length === 0 ? 0 : soft / lit.length };
}
