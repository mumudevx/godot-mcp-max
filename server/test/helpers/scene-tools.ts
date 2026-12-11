import fs from "node:fs";
import path from "node:path";
import { expect } from "vitest";
import { trackGame } from "./godot.js";
import { REPO_ROOT } from "./paths.js";
import { ToolSession } from "./project-tools.js";

/** Scenes, scripts and broken files the scene tests need, copied to res://scene_fixture/. */
export const SCENE_FIXTURE = path.join(REPO_ROOT, "test", "fixtures", "scenes");
export const SCENE_DIR = "res://scene_fixture";

/**
 * Errors the editor logs because of the fixture's deliberately broken files
 * (the unparsable scene and the scene with a missing dependency), whenever
 * something reads them, plus the ones a test provokes by loading them.
 */
export const SCENE_FIXTURE_ERRORS: RegExp[] = [
  /broken\.tscn/,
  /does_not_exist\.png/,
  /Parse Error: Expected '\['/,
  // Logged by ResourceLoader.get_dependencies() when it reads broken.tscn.
  /^Condition "error != OK" is true\.$/,
];

/**
 * Copies the scene fixture into a project and makes every game the editor
 * starts run with --headless, so no window opens on the developer's screen.
 */
export function addSceneFixture(dir: string): void {
  fs.cpSync(SCENE_FIXTURE, path.join(dir, "scene_fixture"), { recursive: true });
  fs.appendFileSync(path.join(dir, "project.godot"), '\n[editor]\n\nrun/main_run_args="--headless"\n');
}

export async function startSceneSession(
  options: { mutate?: (dir: string) => void; env?: NodeJS.ProcessEnv } = {},
): Promise<ToolSession> {
  return ToolSession.start(
    (dir) => {
      addSceneFixture(dir);
      options.mutate?.(dir);
    },
    options.env ? { env: options.env } : {},
  );
}

export interface TreeNode {
  name: string;
  type: string;
  path: string;
  script?: string;
  instance?: string;
  inherits?: string;
  groups?: string[];
  unique_name?: boolean;
  children: TreeNode[];
  children_omitted?: number;
  instance_children?: number;
  properties?: Record<string, unknown>;
}

export interface SceneTree {
  scene: string | null;
  unsaved: boolean;
  root: TreeNode;
  total_nodes: number;
  returned_nodes: number;
  truncated: boolean;
  scene_switched?: boolean;
  scene_opened?: boolean;
}

export interface SceneState {
  current: string | null;
  current_name: string | null;
  tabs: Array<{ path: string; name: string; unsaved: boolean }>;
  dialogs: Array<{ class: string; title: string; text: string }>;
  playing: boolean;
  playing_scene: string;
  history?: { history_count: number; current_action: string; current_index: number; has_undo: boolean; has_redo: boolean };
}

/** Every node path of a tree, depth first. */
export function treePaths(node: TreeNode): string[] {
  return [node.path, ...node.children.flatMap(treePaths)];
}

export async function sceneState(session: ToolSession): Promise<SceneState> {
  return session.ok<SceneState>("internal.scene_state");
}

/** Asserts that no editor dialog is open. */
export async function expectNoDialogs(session: ToolSession): Promise<void> {
  expect((await sceneState(session)).dialogs).toEqual([]);
}

/** Records the pid of a game a play_scene call started, so the suite checks it ends. */
export function trackPlayed(session: ToolSession, result: { pid?: number }): void {
  if (typeof result.pid === "number") trackGame(result.pid, session.projectDir);
}
