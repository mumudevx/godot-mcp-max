import { execFileSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { afterAll, afterEach, beforeAll, describe, expect, it } from "vitest";
import { isAlive } from "../helpers/pid-registry.js";
import { TEMP_PREFIX } from "../helpers/paths.js";
import type { ToolSession } from "../helpers/project-tools.js";
import { expectNoDialogs, SCENE_FIXTURE_ERRORS, sceneState, startSceneSession, trackPlayed } from "../helpers/scene-tools.js";

const LEVEL = "res://scene_fixture/level.tscn";

interface Played {
  playing: boolean;
  mode: string;
  scene: string;
  pid?: number;
  restarted: boolean;
  saved_before_play: string[];
  not_saved?: string[];
  exited_early?: boolean;
  stopped_at_error?: boolean;
  errors?: Array<{ kind: string; message: string; file?: string; line?: number }>;
}

interface GameState {
  playing: boolean;
  playing_scene: string;
  pid: number;
  session_active: boolean;
  session_breaked: boolean;
}

let session: ToolSession;
let reportDir: string;
let gameReport: string;

beforeAll(async () => {
  reportDir = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), TEMP_PREFIX)));
  gameReport = path.join(reportDir, "game_report.txt");
  session = await startSceneSession({ env: { GODOT_MCP_MAX_GAME_REPORT: gameReport } });
});

afterEach(async () => {
  // Leave no game running between tests.
  if (session?.editor.running) await session.ok("stop_scene");
});

afterAll(async () => {
  try {
    await session?.stop(SCENE_FIXTURE_ERRORS);
  } finally {
    if (reportDir) fs.rmSync(reportDir, { recursive: true, force: true });
  }
});

const commandOf = (pid: number): string => {
  try {
    return execFileSync("ps", ["-o", "command=", "-p", String(pid)], { encoding: "utf8" }).trim();
  } catch {
    return "";
  }
};

async function play(params: Record<string, unknown> = {}): Promise<Played> {
  const result = await session.ok<Played>("play_scene", params);
  trackPlayed(session, result);
  return result;
}

const gameState = async (): Promise<GameState> => session.ok<GameState>("internal.game_state");

async function waitUntil(check: () => Promise<boolean>, timeoutMs = 5_000): Promise<void> {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (await check()) return;
    await sleep(50);
  }
  throw new Error("condition not reached in time");
}

describe("play_scene and stop_scene", () => {
  it("runs games headless when the project passes --headless to them", async () => {
    const result = await play({ mode: "custom", path: "res://scene_fixture/headless_probe.tscn" });
    expect(result).toMatchObject({ playing: true, mode: "custom", scene: "res://scene_fixture/headless_probe.tscn" });
    const pid = result.pid as number;
    const command = commandOf(pid);
    expect(command).toContain("--headless");
    expect(command).toContain(`--editor-pid ${session.editor.pid}`);
    expect(command).toContain(session.projectDir);
    await waitUntil(async () => fs.existsSync(gameReport) && fs.readFileSync(gameReport, "utf8") === "headless");
  });

  it("plays the main scene and reports the game's pid", async () => {
    const result = await play();
    expect(result).toEqual({ playing: true, mode: "main", scene: "res://main.tscn", pid: expect.any(Number), restarted: false, saved_before_play: [] });
    const state = await gameState();
    expect(state).toMatchObject({ playing: true, playing_scene: "res://main.tscn", pid: result.pid, session_active: true, session_breaked: false });
    expect(isAlive(result.pid as number)).toBe(true);
  });

  it("refuses a second game unless restart is set, which replaces the running one", async () => {
    const first = await play({ mode: "custom", path: LEVEL });
    const err = await session.fail("play_scene", {});
    expect(err.code).toBe("already_playing");
    expect(err.data).toEqual({ playing_scene: LEVEL });
    expect(err.hint).toContain("restart");
    const second = await play({ restart: true });
    expect(second).toMatchObject({ playing: true, mode: "main", scene: "res://main.tscn", restarted: true });
    expect(second.pid).not.toBe(first.pid);
    expect(isAlive(first.pid as number)).toBe(false);
    expect((await gameState()).playing_scene).toBe("res://main.tscn");
  });

  it("stop_scene returns once the game process is gone, and is fine when nothing runs", async () => {
    const result = await play();
    expect(await session.ok("stop_scene")).toEqual({ was_playing: true, stopped: true });
    expect(isAlive(result.pid as number)).toBe(false);
    expect(await gameState()).toMatchObject({ playing: false, pid: -1, session_active: false });
    expect(await session.ok("stop_scene")).toEqual({ was_playing: false, stopped: true });
  });

  it("plays the current scene", async () => {
    await session.ok("open_scene", { path: LEVEL });
    expect(await play({ mode: "current" })).toMatchObject({ playing: true, mode: "current", scene: LEVEL, saved_before_play: [] });
  });

  it("plays a custom scene and validates path", async () => {
    expect(await play({ mode: "custom", path: "scene_fixture/level.tscn" })).toMatchObject({ playing: true, scene: LEVEL });
    await session.ok("stop_scene");
    expect((await session.fail("play_scene", { mode: "custom" })).message).toContain("path is required");
    expect((await session.fail("play_scene", { mode: "main", path: LEVEL })).message).toContain("only used with mode");
    expect((await session.fail("play_scene", { mode: "custom", path: "res://scene_fixture/none.tscn" })).code).toBe("not_found");
    expect((await session.fail("play_scene", { mode: "custom", path: "res://game.gd" })).code).toBe("invalid_params");
    for (const params of [{ mode: "editor" }, { timeout_seconds: 0 }, { timeout_seconds: 121 }, { restart: "yes" }]) {
      expect((await session.fail("play_scene", params)).code, JSON.stringify(params)).toBe("invalid_params");
    }
    expect((await gameState()).playing).toBe(false);
  });

  it("refuses mode main without a main scene", async () => {
    await session.ok("set_project_setting", { name: "application/run/main_scene", reset: true });
    try {
      const err = await session.fail("play_scene", {});
      expect(err.code).toBe("invalid_params");
      expect(err.message).toBe("The project has no main scene.");
      expect(err.hint).toContain("application/run/main_scene");
    } finally {
      await session.ok("set_project_setting", { name: "application/run/main_scene", value: "uid://b8mcpmaxmain1" });
    }
    expect((await gameState()).playing).toBe(false);
  });

  it("reports a game that stops at a script error on startup, with the error", async () => {
    const result = await play({ mode: "custom", path: "res://scene_fixture/startup_error.tscn" });
    expect(result).toEqual({
      playing: true,
      mode: "custom",
      scene: "res://scene_fixture/startup_error.tscn",
      pid: expect.any(Number),
      restarted: false,
      saved_before_play: [],
      stopped_at_error: true,
      errors: [{ kind: "error", message: "_ready: Cannot call method 'call' on a null value.", file: "res://scene_fixture/startup_error.gd", line: 8 }],
    });
    expect(await gameState()).toMatchObject({ playing: true, session_breaked: true });
    expect(await session.ok("stop_scene")).toEqual({ was_playing: true, stopped: true });
    expect(isAlive(result.pid as number)).toBe(false);
  });

  it("reports a game that ends within the first second, with its errors", async () => {
    const result = await play({ mode: "custom", path: "res://scene_fixture/quits_early.tscn" });
    expect(result).toEqual({
      playing: false,
      mode: "custom",
      scene: "res://scene_fixture/quits_early.tscn",
      restarted: false,
      saved_before_play: [],
      exited_early: true,
      errors: [{ kind: "error", message: "quits_early.gd:8 @ _ready(): fixture game quits early", file: "res://scene_fixture/quits_early.gd", line: 8 }],
    });
    // Errors of an earlier run are not reported again.
    const next = await play();
    expect(next.errors).toBeUndefined();
  });

  it("stops a game that does not connect within timeout_seconds", async () => {
    // A later --remote-debug points the game at a port nobody listens on, so
    // it runs without ever connecting to the editor's debugger.
    await session.ok("set_project_setting", { name: "editor/run/main_run_args", value: "--headless --remote-debug tcp://127.0.0.1:9" });
    try {
      const started = Date.now();
      const err = await session.fail("play_scene", { timeout_seconds: 1 });
      expect(err.code).toBe("timeout");
      expect(err.message).toBe("The game did not connect to the editor within 1 s, so it was stopped.");
      expect(err.data).toEqual({ scene: "res://main.tscn" });
      expect(Date.now() - started).toBeLessThan(15_000);
      expect(await gameState()).toMatchObject({ playing: false, pid: -1 });
    } finally {
      await session.ok("set_project_setting", { name: "editor/run/main_run_args", value: "--headless" });
    }
    expect(await play()).toMatchObject({ playing: true });
  });

  it("notices a game killed from outside the editor", async () => {
    const result = await play();
    const pid = result.pid as number;
    expect(commandOf(pid)).toContain(session.projectDir);
    process.kill(pid, "SIGKILL");
    await waitUntil(async () => !(await gameState()).playing);
    expect(await gameState()).toMatchObject({ playing: false, pid: -1, session_active: false });
    expect(await session.ok("stop_scene")).toEqual({ was_playing: false, stopped: true });
    expect(await play()).toMatchObject({ playing: true, restarted: false });
  });
});

describe("unsaved scenes on play", () => {
  it("saves open scenes with unsaved changes first, as the editor setting asks", async () => {
    await session.ok("open_scene", { path: LEVEL });
    await session.ok("add_scene_instance", { instance: "res://scene_fixture/enemy.tscn", name: "SavedOnPlay" });
    await session.ok("internal.mark_unsaved", { scene: "res://main.tscn" });
    await session.ok("open_scene", { path: LEVEL });
    const result = await play();
    expect(result).toMatchObject({ playing: true, saved_before_play: ["res://main.tscn", LEVEL] });
    expect(fs.readFileSync(path.join(session.projectDir, "scene_fixture", "level.tscn"), "utf8")).toContain('[node name="SavedOnPlay"');
    const state = await sceneState(session);
    expect(state.tabs.every((t) => !t.unsaved)).toBe(true);
    expect(state.current).toBe(LEVEL);
  });

  it("leaves them unsaved when saving before running is off, and says so", async () => {
    await session.ok("internal.set_play_auto_save", { value: false });
    try {
      await session.ok("open_scene", { path: LEVEL });
      await session.ok("add_scene_instance", { instance: "res://scene_fixture/enemy.tscn", name: "NotSavedOnPlay" });
      const result = await play();
      expect(result).toMatchObject({ playing: true, saved_before_play: [], not_saved: [LEVEL] });
      expect(fs.readFileSync(path.join(session.projectDir, "scene_fixture", "level.tscn"), "utf8")).not.toContain("NotSavedOnPlay");
      expect((await sceneState(session)).tabs.find((t) => t.path === LEVEL)?.unsaved).toBe(true);
    } finally {
      await session.ok("internal.set_play_auto_save", { value: null });
    }
    await session.ok("stop_scene");
    await session.ok("save_scene", { scene: LEVEL });
  });

  it("never opens a dialog for a scene that was never saved", async () => {
    await session.ok("internal.new_unsaved_scene", { type: "Node2D", name: "Draft" });
    const current = await session.fail("play_scene", { mode: "current" });
    expect(current.code).toBe("invalid_params");
    expect(current.hint).toContain("save_as");
    await expectNoDialogs(session);
    const result = await play();
    expect(result).toMatchObject({ playing: true, scene: "res://main.tscn", saved_before_play: [] });
    await expectNoDialogs(session);
    const state = await sceneState(session);
    expect(state.current_name).toBe("Draft");
    expect(state.current).toBeNull();
  });
});
