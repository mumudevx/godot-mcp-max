import fs from "node:fs";
import path from "node:path";
import { expect } from "vitest";
import { REPO_ROOT } from "./paths.js";
import type { ToolSession } from "./project-tools.js";
import type { EditFields } from "./node-tools.js";

/** Fixtures of the physics, navigation and audio tools, copied to res://physics/, res://navigation/ and res://audio/. */
export const PHYSICS_FIXTURE = path.join(REPO_ROOT, "test", "fixtures", "physics");
export const NAVIGATION_FIXTURE = path.join(REPO_ROOT, "test", "fixtures", "navigation");
export const AUDIO_FIXTURE = path.join(REPO_ROOT, "test", "fixtures", "audio");

export const WORLD_3D = "res://physics/world3d.tscn";
export const WORLD_2D = "res://physics/world2d.tscn";

export interface Change {
  property: string;
  old_value: unknown;
  value: unknown;
  unchanged?: boolean;
}

export interface SystemsEdit extends EditFields {
  changes?: Change[];
  warnings?: string[];
}

/**
 * Copies the physics fixture into a project folder, plus copies of
 * world3d.tscn or world2d.tscn under other names (for tests that save).
 */
export function addPhysicsFixture(dir: string, copies: Record<string, "world3d" | "world2d" | "wrap3d" | "wrap2d"> = {}): void {
  const target = path.join(dir, "physics");
  fs.cpSync(PHYSICS_FIXTURE, target, { recursive: true });
  for (const [name, from] of Object.entries(copies)) fs.copyFileSync(path.join(target, `${from}.tscn`), path.join(target, name));
}

/** The res:// path of a physics fixture copy. */
export const physicsCopy = (name: string): string => `res://physics/${name}`;

/** Copies the navigation fixture into a project folder, plus copies of nav3d.tscn or nav2d.tscn under other names. */
export function addNavigationFixture(dir: string, copies: Record<string, "nav3d" | "nav2d"> = {}): void {
  const target = path.join(dir, "navigation");
  fs.cpSync(NAVIGATION_FIXTURE, target, { recursive: true });
  for (const [name, from] of Object.entries(copies)) fs.copyFileSync(path.join(target, `${from}.tscn`), path.join(target, name));
}

/** The res:// path of a navigation fixture copy. */
export const navigationCopy = (name: string): string => `res://navigation/${name}`;

/**
 * A mono 16-bit PCM WAV file: a sine tone of the given frequency and length
 * at half volume. Used as the fixture sounds, so no binary files live in the
 * repository.
 */
export function sineWav(frequency: number, seconds: number, rate = 22_050): Buffer {
  const samples = Math.round(seconds * rate);
  const data = Buffer.alloc(samples * 2);
  for (let i = 0; i < samples; i++) {
    const value = Math.round(Math.sin((2 * Math.PI * frequency * i) / rate) * 0.5 * 32767);
    data.writeInt16LE(value, i * 2);
  }
  const header = Buffer.alloc(44);
  header.write("RIFF", 0, "ascii");
  header.writeUInt32LE(36 + data.length, 4);
  header.write("WAVE", 8, "ascii");
  header.write("fmt ", 12, "ascii");
  header.writeUInt32LE(16, 16);
  header.writeUInt16LE(1, 20);
  header.writeUInt16LE(1, 22);
  header.writeUInt32LE(rate, 24);
  header.writeUInt32LE(rate * 2, 28);
  header.writeUInt16LE(2, 32);
  header.writeUInt16LE(16, 34);
  header.write("data", 36, "ascii");
  header.writeUInt32LE(data.length, 40);
  return Buffer.concat([header, data]);
}

/** Copies the audio fixture into a project folder and writes its generated sounds. */
export function addAudioFixture(dir: string): void {
  const target = path.join(dir, "audio");
  fs.cpSync(AUDIO_FIXTURE, target, { recursive: true });
  fs.writeFileSync(path.join(target, "step.wav"), sineWav(440, 0.25));
  fs.writeFileSync(path.join(target, "step2.wav"), sineWav(520, 0.25));
  fs.writeFileSync(path.join(target, "pickup.wav"), sineWav(880, 0.4));
  fs.writeFileSync(path.join(target, "hum.wav"), sineWav(110, 2));
  fs.writeFileSync(path.join(target, "notes.txt"), "not a sound\n");
}

/** Parses "Vector2(x, y)", "Vector3(x, y, z)", "Rect2(...)" and similar into numbers. */
export function nums(text: unknown): number[] {
  const m = /\(([^)]*)\)/.exec(String(text));
  return (m?.[1] ?? "").split(",").map((v) => Number(v.trim()));
}

/** Expects two number lists to be equal within a tolerance. */
export function expectClose(actual: number[], expected: number[], digits = 3): void {
  expect(actual.length, `${JSON.stringify(actual)} vs ${JSON.stringify(expected)}`).toBe(expected.length);
  actual.forEach((v, i) => expect(v, `${JSON.stringify(actual)} vs ${JSON.stringify(expected)}`).toBeCloseTo(expected[i] as number, digits));
}

/** Polls a check until it returns a value (not undefined) or the time runs out. */
export async function until<T>(what: string, check: () => Promise<T | undefined>, timeoutMs = 15_000, stepMs = 150): Promise<T> {
  const deadline = Date.now() + timeoutMs;
  let last: unknown;
  while (Date.now() < deadline) {
    try {
      const value = await check();
      if (value !== undefined) return value;
    } catch (err) {
      last = err;
    }
    await new Promise((resolve) => setTimeout(resolve, stepMs));
  }
  throw new Error(`Timed out waiting for ${what}${last ? `: ${String(last)}` : ""}`);
}

/** Game collision state of one node. */
export interface GameCollisionNode {
  path: string;
  class: string;
  position?: string;
  layer?: number[];
  mask?: number[];
  overlapping_bodies?: string[];
  overlapping_areas?: string[];
  contacts?: unknown;
  linear_velocity?: string;
  sleeping?: boolean;
  is_colliding?: boolean;
  collider?: string | null;
  point?: string;
  normal?: string;
  on_floor?: boolean;
  velocity?: string;
}

/** Reads one node's collision state from the running game. */
export async function gameCollision(session: ToolSession, nodePath: string): Promise<GameCollisionNode> {
  const state = await session.ok<{ nodes: GameCollisionNode[] }>("get_collision_info", { game: true, path: nodePath });
  const found = state.nodes[0];
  expect(found, JSON.stringify(state)).toBeDefined();
  return found as GameCollisionNode;
}
