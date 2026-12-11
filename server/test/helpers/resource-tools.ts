import fs from "node:fs";
import path from "node:path";
import { expect } from "vitest";
import { REPO_ROOT } from "./paths.js";
import { ToolSession, type ToolError } from "./project-tools.js";

/** Resources, scenes and shaders the resource and shader tests use, copied to res://resource_fixture/. */
export const RESOURCE_FIXTURE = path.join(REPO_ROOT, "test", "fixtures", "resources");
export const RES_DIR = "res://resource_fixture";
export const res = (name: string): string => `${RES_DIR}/${name}`;
export const RED = res("red.tres");
export const USER_A = res("user_a.tscn");
export const USER_B = res("user_b.tscn");
export const NESTED = res("nested.tres");
export const USES_RED = res("uses_red.tres");
export const LOOT = res("loot.tres");
export const FLAT = res("flat.gdshader");
export const FLAT_2D = res("flat_2d.gdshader");
export const COMMON_INC = res("common.gdshaderinc");
export const FLAT_MATERIAL = res("flat_material.tres");
export const SHADED = res("shaded.tscn");
export const GAME_3D = res("game3d.tscn");

/** Copies the resource fixture into a project folder. */
export function addResourceFixture(dir: string): void {
  fs.cpSync(RESOURCE_FIXTURE, path.join(dir, "resource_fixture"), { recursive: true });
}

/** Starts an editor on a fixture copy with the resource fixture. */
export async function startResourceSession(
  options: { mutate?: (dir: string) => void; headless?: boolean } = {},
): Promise<ToolSession> {
  return ToolSession.start(
    (dir) => {
      addResourceFixture(dir);
      options.mutate?.(dir);
    },
    options.headless === undefined ? {} : { headless: options.headless },
  );
}

/** Absolute path of a res:// file of the session's project. */
export function filePath(session: ToolSession, resPath: string): string {
  return path.join(session.projectDir, resPath.replace("res://", ""));
}

/** Text of a res:// file of the session's project. */
export function fileText(session: ToolSession, resPath: string): string {
  return fs.readFileSync(filePath(session, resPath), "utf8");
}

/** Bytes of a res:// file of the session's project. */
export function fileBytes(session: ToolSession, resPath: string): Buffer {
  return fs.readFileSync(filePath(session, resPath));
}

export interface GlobalHistory {
  history_count: number;
  current_action: string;
  has_undo: boolean;
  has_redo: boolean;
}

export async function globalHistory(session: ToolSession): Promise<GlobalHistory> {
  return session.ok<GlobalHistory>("internal.global_history");
}

export interface PropertyInfo {
  value: unknown;
  type: string;
  changed: boolean;
  default?: unknown;
  hint?: string;
  hint_string?: string;
}

export interface SubResource {
  property: string;
  class: string;
  path?: string;
  properties?: Record<string, PropertyInfo>;
  sub_resources?: SubResource[];
  sub_resources_omitted?: number;
  repeated?: boolean;
}

export interface ReadResource {
  path: string;
  uid: string | null;
  type: string;
  script?: string;
  script_class?: string;
  properties: Record<string, PropertyInfo>;
  total: number;
  truncated: boolean;
  sub_resources: SubResource[];
  used_by: string[];
  imported: boolean;
  unsaved: boolean;
}

export interface EditResource {
  path: string;
  changes: Array<{ property: string; old_value: unknown; value: unknown; type: string; unchanged?: boolean }>;
  saved: boolean;
  used_by_open_scenes: string[];
  undo_action: string | null;
}

/** The stored state of a resource as read_resource reports it, for comparisons. */
export async function resourceState(session: ToolSession, resPath: string): Promise<{ properties: unknown; sub_resources: unknown; unsaved: boolean }> {
  const read = await session.ok<ReadResource>("read_resource", { path: resPath, changed_only: false, depth: 4, limit: 1000 });
  return { properties: read.properties, sub_resources: read.sub_resources, unsaved: read.unsaved };
}

export interface ResourceCycle<T> {
  path: string;
  call: () => Promise<T>;
  /** Checks right after the edit. */
  live?: (result: T) => void | Promise<void>;
  /** Checks the saved file text. */
  disk?: (text: string) => void;
  /** Checks the text after undo. */
  undoneDisk?: (text: string) => void;
  restart?: boolean;
  allowedErrors?: RegExp[];
}

/**
 * The edit cycle of a saved resource edit: apply (one step of the global
 * history, file saved); undo and compare the resource with the state before
 * (file saved again, nothing unsaved); redo and compare with the state
 * after; start a fresh editor and compare again.
 */
export async function resourceCycle<T extends { undo_action: string | null }>(session: ToolSession, cycle: ResourceCycle<T>): Promise<T> {
  const historyBefore = await globalHistory(session);
  expect(historyBefore.has_redo, "the global history must have no redo steps before a cycle").toBe(false);
  const before = await resourceState(session, cycle.path);
  const result = await cycle.call();
  expect(typeof result.undo_action).toBe("string");
  const historyAfter = await globalHistory(session);
  expect(historyAfter.history_count, "one call is exactly one undo step").toBe(historyBefore.history_count + 1);
  expect(historyAfter.current_action).toBe(result.undo_action);
  const after = await resourceState(session, cycle.path);
  expect(after.unsaved, "the edit is saved").toBe(false);
  await cycle.live?.(result);
  cycle.disk?.(fileText(session, cycle.path));

  const undone = await session.ok<{ done: boolean; action: string }>("internal.undo", { history: "global" });
  expect(undone).toMatchObject({ done: true, action: result.undo_action });
  const afterUndo = await resourceState(session, cycle.path);
  expect(afterUndo, "undo restores the resource and saves it").toEqual(before);
  cycle.undoneDisk?.(fileText(session, cycle.path));

  const redone = await session.ok<{ done: boolean; action: string }>("internal.redo", { history: "global" });
  expect(redone).toMatchObject({ done: true, action: result.undo_action });
  expect(await resourceState(session, cycle.path), "redo applies the edit again and saves it").toEqual(after);

  if (cycle.restart !== false) {
    await session.restart(cycle.allowedErrors ?? []);
    expect(await resourceState(session, cycle.path), "a fresh editor loads the saved resource as it was").toEqual(after);
  }
  return result;
}

/** Calls a method that must fail and checks that the files are byte-identical afterwards. */
export async function refusedUnchanged(session: ToolSession, method: string, params: Record<string, unknown>, files: string[], code?: string): Promise<ToolError> {
  const before = files.map((f) => (fs.existsSync(filePath(session, f)) ? fileBytes(session, f) : null));
  const history = await globalHistory(session);
  const err = await session.fail(method, params);
  if (code) expect(err.code, JSON.stringify(err)).toBe(code);
  files.forEach((f, i) => {
    const now = fs.existsSync(filePath(session, f)) ? fileBytes(session, f) : null;
    expect(now, `${method} ${JSON.stringify(params)} must leave ${f} byte-identical`).toEqual(before[i]);
  });
  expect(await globalHistory(session), `${method} must not add an undo step`).toEqual(history);
  return err;
}
