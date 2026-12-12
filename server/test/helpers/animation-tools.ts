import fs from "node:fs";
import path from "node:path";
import { godotAtLeast } from "./godot-version.js";
import { REPO_ROOT } from "./paths.js";
import { ToolSession } from "./project-tools.js";
import { addRuntimeFixture, type RuntimeFixtureOptions } from "./runtime-tools.js";
import type { EditFields } from "./node-tools.js";

/**
 * Scenes, animations, a library file, a hand-written glTF model with a
 * skeleton and an imported animation, and the tree probe and hero driver
 * scripts for the animation tools, copied to res://animation/.
 */
export const ANIMATION_FIXTURE = path.join(REPO_ROOT, "test", "fixtures", "animation");
export const ANIMATION_DIR = "res://animation";
export const anim = (name: string): string => `${ANIMATION_DIR}/${name}`;
export const STAGE = anim("stage.tscn");
export const ROBOT = anim("robot.tscn");
export const CHARACTER = anim("character.tscn");
export const HERO = anim("hero.tscn");
export const FLASH = anim("flash.tres");
export const SHARED_LIB = anim("shared_lib.tres");
export const ROBOT_GLTF = anim("robot_arm.gltf");

/**
 * Warnings the fixtures make on purpose: a track left pointing at a renamed
 * node inside a library file (the rename test), and the mixer warning about
 * it.
 */
export const ANIMATION_ALLOWED_ERRORS: RegExp[] = [/couldn't resolve track/];

/**
 * The fixture scenes store AnimationPlayer libraries as Godot 4.6 and later
 * write them, one `libraries/<name> = ...` line each. Godot 4.5 reads only
 * the older `libraries = {...}` dictionary, so for it the lines are joined.
 * (The dictionary in turn makes Godot 4.6 log "Can't add animation library
 * twice" for a player an AnimationTree uses, so it is not used everywhere.)
 */
export function librariesForThisGodot(text: string): string {
  if (godotAtLeast("4.6")) return text;
  return text.replace(/(?:^libraries\/([^ \n]*) = (.+)\n)+/gm, (block) => {
    const entries = [...block.matchAll(/^libraries\/([^ \n]*) = (.+)$/gm)].map((m) => `&"${m[1]}": ${m[2]}`);
    return `libraries = {\n${entries.join(",\n")}\n}\n`;
  });
}

/** Copies the animation fixture into a project folder, with extra copies of stage.tscn under the given names. */
export function addAnimationFixture(dir: string, stageCopies: string[] = []): void {
  const target = path.join(dir, "animation");
  fs.cpSync(ANIMATION_FIXTURE, target, { recursive: true });
  for (const name of fs.readdirSync(target).filter((n) => n.endsWith(".tscn"))) {
    const file = path.join(target, name);
    fs.writeFileSync(file, librariesForThisGodot(fs.readFileSync(file, "utf8")));
  }
  const stage = fs.readFileSync(path.join(target, "stage.tscn"), "utf8").replace(/ uid="uid:\/\/[a-z0-9]+"/, "");
  for (const name of stageCopies) fs.writeFileSync(path.join(target, name), stage);
}

/** Starts an editor on a fixture copy with the animation fixture (and the runtime fixture when runtime is given). */
export async function startAnimationSession(
  options: { stageCopies?: string[]; runtime?: RuntimeFixtureOptions; headless?: boolean; mutate?: (dir: string) => void } = {},
): Promise<ToolSession> {
  return ToolSession.start(
    (dir) => {
      addAnimationFixture(dir, options.stageCopies ?? []);
      if (options.runtime) addRuntimeFixture(dir, options.runtime);
      options.mutate?.(dir);
    },
    options.headless === undefined ? {} : { headless: options.headless },
  );
}

export interface TrackSummary {
  index: number;
  type: string;
  path: string;
  keys_total: number;
  [key: string]: unknown;
}

export interface Key {
  time: number;
  value?: unknown;
  transition?: number;
  [key: string]: unknown;
}

export interface CreateResult extends EditFields {
  player: string;
  player_created?: boolean;
  library: string;
  name: string;
  length: number;
  loop_mode: string;
  step: number;
  tracks: TrackSummary[];
  created: boolean;
  overwritten: boolean;
  library_created: boolean;
}

export interface TrackInfo {
  index: number;
  type: string;
  path: string;
  node_exists: boolean;
  property_exists: boolean;
  enabled: boolean;
  loop_wrap: boolean;
  interpolation?: string;
  update_mode?: string;
  keys_total: number;
  keys?: Key[];
  value_at?: unknown;
}

export interface AnimationInfo {
  player: string;
  library: string;
  name: string;
  length: number;
  loop_mode: string;
  step: number;
  read_only: boolean;
  read_only_reason?: string;
  file?: string;
  tracks: TrackInfo[];
  problems: Array<{ track: number; path: string; problem: string }>;
}

export interface TreeNode {
  name: string;
  type: string;
  animation?: string;
  position?: string;
  nodes?: TreeNode[];
  [key: string]: unknown;
}

export interface Transition {
  from: string;
  to: string;
  switch_mode: string;
  advance_mode: string;
  advance_condition?: string;
  advance_expression?: string;
  xfade_time: number;
  priority: number;
  reset: boolean;
}

export interface Connection {
  node: string;
  input: number;
  input_name?: string;
  from: string;
}

export interface TreeStructure {
  path: string;
  player: string | null;
  anim_player: string;
  active: boolean;
  node: string;
  file?: string;
  root: { type: string; nodes?: TreeNode[]; transitions?: Transition[]; connections?: Connection[]; start?: string[]; end?: string[]; [key: string]: unknown };
  parameters: Array<{ path: string; type: string; value: unknown; default?: unknown }>;
  problems: Array<{ node: string; state?: string; problem: string }>;
  game?: {
    parameters: Record<string, unknown>;
    state_machines: Array<{ machine: string; current: string; travel_path: string[]; playing: boolean; position: number; length: number }>;
  };
}

/** Info of an animation. */
export async function animationInfo(session: ToolSession, player: string, animation: string, extra: Record<string, unknown> = {}): Promise<AnimationInfo> {
  return session.ok<AnimationInfo>("get_animation_info", { player, animation, ...extra });
}

/** The keys of one track. */
export async function trackKeys(session: ToolSession, player: string, animation: string, track: number): Promise<Key[]> {
  const info = await animationInfo(session, player, animation, { tracks: [track] });
  return info.tracks[0]?.keys ?? [];
}

/** Parses "Vector2(x, y)" or "Vector3(x, y, z)" or "Color(r, g, b, a)" into numbers. */
export function nums(text: unknown): number[] {
  if (Array.isArray(text)) return text.map(Number);
  const m = /\(([^)]*)\)/.exec(String(text));
  return (m?.[1] ?? "").split(",").map((v) => Number(v.trim()));
}

/** Expects two number lists to be equal within a tolerance. */
export function close(actual: number[], expected: number[], tolerance = 1e-3): boolean {
  return actual.length === expected.length && actual.every((v, i) => Math.abs(v - (expected[i] as number)) <= tolerance);
}
