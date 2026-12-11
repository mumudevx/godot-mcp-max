import fs from "node:fs";
import path from "node:path";
import { expect } from "vitest";
import { REPO_ROOT } from "./paths.js";
import type { ToolError, ToolSession } from "./project-tools.js";
import { SCENE_FIXTURE_ERRORS, startSceneSession } from "./scene-tools.js";

/** Scenes and scripts the node tests need, copied to res://node_fixture/. */
export const NODE_FIXTURE = path.join(REPO_ROOT, "test", "fixtures", "nodes");
export const NODES = "res://node_fixture/nodes.tscn";
export const LEVEL = "res://scene_fixture/level.tscn";
export const BOSS = "res://scene_fixture/boss.tscn";
export const ENEMY = "res://scene_fixture/enemy.tscn";

/**
 * Starts an editor on a fixture copy with the scene and node fixtures.
 * copies maps new file names in res://node_fixture/ to fixture scenes (paths
 * relative to res://) to copy before the import, so each test can edit its
 * own pristine scene. The copies get no UID of their own in the header; the
 * editor assigns one.
 */
export async function startNodeSession(copies: Record<string, string> = {}): Promise<ToolSession> {
  return startSceneSession({
    mutate: (dir) => {
      fs.cpSync(NODE_FIXTURE, path.join(dir, "node_fixture"), { recursive: true });
      // One global group, for get_node_groups.
      fs.appendFileSync(path.join(dir, "project.godot"), '\n[global_group]\n\nmovers="Nodes that move"\n');
      for (const [name, source] of Object.entries(copies)) {
        const text = fs.readFileSync(path.join(dir, source), "utf8").replace(/^(\[gd_scene[^\]]*?) uid="[^"]+"/, "$1");
        fs.writeFileSync(path.join(dir, "node_fixture", name), text);
      }
    },
  });
}

/** res:// path of a copy made by startNodeSession. */
export const copyPath = (name: string): string => `res://node_fixture/${name}`;

export const NODE_ERRORS: RegExp[] = [...SCENE_FIXTURE_ERRORS];

export interface DumpNode {
  path: string;
  class: string;
  owner: string | null;
  index: number;
  instance: string;
  editable: boolean;
  groups: string[];
  properties: Record<string, unknown>;
  connections: Array<{ signal: string; target: string; method: string; flags: number; binds: unknown[]; unbinds: number }>;
}

export interface SceneDump {
  scene: string | null;
  nodes: DumpNode[];
  unsaved: boolean;
  history: { history_count: number; current_action: string; current_index: number; has_undo: boolean; has_redo: boolean };
}

export interface EditFields {
  scene: string | null;
  unsaved: boolean;
  undo_action: string | null;
}

export async function dump(session: ToolSession, scene?: string): Promise<SceneDump> {
  return session.ok<SceneDump>("internal.scene_dump", scene ? { scene } : {});
}

/** The dump entry of one node. */
export function node(d: SceneDump, nodePath: string): DumpNode {
  const found = d.nodes.find((n) => n.path === nodePath);
  expect(found, `no node ${nodePath} in ${d.nodes.map((n) => n.path).join(", ")}`).toBeDefined();
  return found as DumpNode;
}

export function paths(d: SceneDump): string[] {
  return d.nodes.map((n) => n.path);
}

/**
 * Properties whose value the engine regenerates when a scene is saved or
 * loaded, so they are not compared across a save and a fresh editor.
 */
const VOLATILE_PROPERTIES = new Set(["resource_scene_unique_id"]);

function normalize(value: unknown): unknown {
  if (Array.isArray(value)) return value.map(normalize);
  if (value && typeof value === "object") {
    const out: Record<string, unknown> = {};
    for (const [key, item] of Object.entries(value as Record<string, unknown>)) {
      if (VOLATILE_PROPERTIES.has(key)) continue;
      out[key] = normalize(item);
    }
    return out;
  }
  return value;
}

/** The nodes of a dump without volatile values, for comparisons. */
export function comparable(d: SceneDump): unknown {
  return normalize(d.nodes);
}

export interface EditCycle<T> {
  scene: string;
  /** Performs the edit; must succeed. */
  call: () => Promise<T>;
  /** Checks the live scene right after the edit. */
  live?: (result: T, after: SceneDump, before: SceneDump) => void | Promise<void>;
  /** Checks the saved .tscn text. */
  disk?: (text: string) => void;
  /** Checks the scene in a fresh editor (after the dump comparison). */
  fresh?: (fresh: SceneDump) => void | Promise<void>;
  /** Start a fresh editor and compare (default true). */
  restart?: boolean;
  allowedErrors?: RegExp[];
}

/**
 * The edit cycle every editing tool goes through: apply and check the live
 * tree; undo and compare a full dump of the scene with the one before; redo
 * and compare with the one after; save and check the file; start a fresh
 * editor and compare again. Asserts that the call is exactly one undo step.
 */
export async function editCycle<T extends EditFields>(session: ToolSession, cycle: EditCycle<T>): Promise<{ result: T; after: SceneDump; before: SceneDump }> {
  await session.ok("open_scene", { path: cycle.scene });
  const before = await dump(session);
  expect(before.history.has_redo, "the history must have no redo steps before an edit cycle").toBe(false);
  const result = await cycle.call();
  expect(result.scene).toBe(cycle.scene);
  expect(result.unsaved).toBe(true);
  expect(typeof result.undo_action).toBe("string");
  const after = await dump(session);
  expect(after.history.history_count, "one call is exactly one undo step").toBe(before.history.history_count + 1);
  expect(after.history.current_action).toBe(result.undo_action);
  expect(after.unsaved).toBe(true);
  await cycle.live?.(result, after, before);

  const undone = await session.ok<{ done: boolean; action: string }>("internal.undo");
  expect(undone).toMatchObject({ done: true, action: result.undo_action });
  const afterUndo = await dump(session);
  expect(afterUndo.nodes, "undo restores the whole scene exactly").toEqual(before.nodes);
  expect(afterUndo.history.history_count).toBe(before.history.history_count + 1);

  const redone = await session.ok<{ done: boolean; action: string }>("internal.redo");
  expect(redone).toMatchObject({ done: true, action: result.undo_action });
  const afterRedo = await dump(session);
  expect(afterRedo.nodes, "redo applies the edit again exactly").toEqual(after.nodes);

  await session.ok("save_scene");
  const text = fs.readFileSync(path.join(session.projectDir, cycle.scene.replace("res://", "")), "utf8");
  cycle.disk?.(text);

  if (cycle.restart !== false) {
    await session.restart(cycle.allowedErrors ?? NODE_ERRORS);
    await session.ok("open_scene", { path: cycle.scene });
    const fresh = await dump(session);
    expect(comparable(fresh), "a fresh editor loads the saved scene as it was").toEqual(comparable(after));
    await cycle.fresh?.(fresh);
  }
  return { result, after, before };
}

/**
 * Calls a method that must fail and checks that it changed neither the scene
 * nor its undo history. Returns the error.
 */
export async function rejected(session: ToolSession, method: string, params: Record<string, unknown>, code?: string): Promise<ToolError> {
  const before = await dump(session);
  const err = await session.fail(method, params);
  if (code) expect(err.code, JSON.stringify(err)).toBe(code);
  const after = await dump(session);
  expect(after.nodes, `${method} ${JSON.stringify(params)} must not change the scene`).toEqual(before.nodes);
  expect(after.history, `${method} must not add an undo step`).toEqual(before.history);
  expect(after.unsaved).toBe(before.unsaved);
  return err;
}

/** Reads the text of a scene file in the session's project. */
export function sceneText(session: ToolSession, res: string): string {
  return fs.readFileSync(path.join(session.projectDir, res.replace("res://", "")), "utf8");
}

/** The [node ...] block of a node in a .tscn text, with its property lines. */
export function nodeBlock(text: string, name: string, parent?: string): string {
  const escape = (v: string): string => v.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  const headers = text.split("\n\n").filter((block) => block.startsWith(`[node name="${name}"`));
  const found = headers.find((block) => {
    const header = block.split("\n")[0] ?? "";
    if (parent === undefined) return !header.includes(" parent=");
    return new RegExp(` parent="${escape(parent)}"`).test(header);
  });
  expect(found, `no [node name="${name}"${parent === undefined ? "" : ` parent="${parent}"`}] in:\n${text}`).toBeDefined();
  return found ?? "";
}

/** Reverts the scene to its file by closing the tab without saving and opening it again. */
export async function reopenClean(session: ToolSession, scene: string): Promise<void> {
  const state = await session.ok<{ tabs: Array<{ path: string }> }>("internal.scene_state");
  if (state.tabs.some((t) => t.path === scene)) await session.ok("internal.close_scene", { scene });
  await session.ok("open_scene", { path: scene });
}
