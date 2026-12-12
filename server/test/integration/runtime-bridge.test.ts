import fs from "node:fs";
import path from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { afterAll, afterEach, beforeAll, describe, expect, it } from "vitest";
import { gameProcessesOf } from "../helpers/godot.js";
import { isAlive } from "../helpers/pid-registry.js";
import type { ToolError, ToolSession } from "../helpers/project-tools.js";
import {
  bridgeState,
  playGame,
  RUNTIME_ALLOWED_ERRORS,
  RUNTIME_MAIN,
  startRuntimeSession,
  trackGames,
  waitGamesGone,
} from "../helpers/runtime-tools.js";

// The game bridge itself (spec sections 1 and 4): hello, a call before the
// game is ready, a game that quits or crashes mid-call, a game stopped in
// the debugger, a paused scene tree, payloads over 1 MB, and repeated play
// and stop.

let session: ToolSession;

beforeAll(async () => {
  session = await startRuntimeSession();
});

afterEach(async () => {
  if (session?.editor.running) {
    // A game left stopped in the debugger would keep stop_scene waiting.
    const state = await bridgeState(session);
    if (state.sessions.some((s) => s.breaked)) await session.ok("internal.debugger_continue");
    await session.ok("stop_scene");
  }
});

afterAll(async () => {
  await session?.stop(RUNTIME_ALLOWED_ERRORS);
});

interface Tree {
  current_scene: string | null;
  paused: boolean;
  total_nodes: number;
  returned_nodes: number;
}

const tmpFiles = (): string[] => {
  const dir = path.join(session.projectDir, ".godot", "mcp_max", "tmp");
  return fs.existsSync(dir) ? fs.readdirSync(dir) : [];
};

describe("hello and calls", () => {
  it("the game says hello with the protocol version, its pid and whether it is headless", async () => {
    const played = await playGame(session);
    // play_scene returns once the debugger session exists; the hello can
    // come later on a slow machine (see the next tests), so wait for it.
    let state = await bridgeState(session);
    const deadline = Date.now() + 30_000;
    while (state.sessions.length === 1 && !state.sessions[0]?.hello && Date.now() < deadline) {
      await new Promise((resolve) => setTimeout(resolve, 100));
      state = await bridgeState(session);
    }
    expect(state.sessions).toHaveLength(1);
    expect(state.sessions[0]?.hello).toEqual({
      protocol: 1,
      pid: played.pid,
      godot_version: expect.stringMatching(/^4\.\d+/),
      headless: true,
      display_server: "headless",
    });
    expect(state.sessions[0]?.breaked).toBe(false);
  });

  it("refuses every game call with game_not_running when no game runs", async () => {
    const error = await session.fail("get_game_scene_tree");
    expect(error.code).toBe("game_not_running");
    expect(error.hint).toMatch(/play_scene/);
  });

  it("a call sent while the game is still starting waits for its hello", async () => {
    const play = session.raw("play_scene", { mode: "custom", path: RUNTIME_MAIN });
    // The game process exists before its bridge is ready.
    const deadline = Date.now() + 10_000;
    while (gameProcessesOf(session.editor.pid).length === 0 && Date.now() < deadline) await sleep(10);
    trackGames(session);
    const tree = await session.ok<Tree>("get_game_scene_tree", { max_depth: 1 });
    expect(tree.current_scene).toBe("/root/Main");
    expect((await play).ok).toBe(true);
  });

  it("refuses an instance that does not run", async () => {
    await playGame(session);
    const error = await session.fail("get_game_scene_tree", { instance: 1 });
    expect(error.code).toBe("invalid_params");
    expect(error.data).toEqual({ instances: 1 });
  });
});

describe("a game that ends during a call", () => {
  it("quits: the waiting call ends at once with game_exited", async () => {
    const played = await playGame(session);
    const started = Date.now();
    const waiting = session.raw("wait_for_node", { path: "NeverThere", timeout_ms: 30_000 });
    await sleep(300);
    await session.ok("set_game_node_property", { path: ".", property: "quit_after_ms", value: 200 });
    const response = await waiting;
    expect(response.ok).toBe(false);
    const error = response.error as ToolError;
    expect(error.code).toBe("game_exited");
    expect(error.data).toEqual({ method: "wait_for_node" });
    expect(Date.now() - started).toBeLessThan(5_000);
    await waitGamesGone([played.pid as number]);
  });

  it("crashes (killed by pid): the waiting call ends at once with game_exited", async () => {
    const played = await playGame(session);
    const pid = played.pid as number;
    const waiting = session.raw("wait_for_node", { path: "NeverThere", timeout_ms: 30_000 });
    await sleep(300);
    const killedAt = Date.now();
    process.kill(pid, "SIGKILL");
    const response = await waiting;
    expect((response.error as ToolError).code).toBe("game_exited");
    expect(Date.now() - killedAt).toBeLessThan(3_000);
    await waitGamesGone([pid]);
    const after = await session.fail("get_game_scene_tree");
    expect(after.code).toBe("game_not_running");
  });
});

describe("a game stopped in the debugger", () => {
  it("at a script error: game_paused with the error and its stack, and calls work again after continue", async () => {
    await playGame(session);
    await session.ok("set_game_node_property", { path: ".", property: "explode", value: true });
    const deadline = Date.now() + 5_000;
    while (!(await bridgeState(session)).sessions[0]?.breaked && Date.now() < deadline) await sleep(50);
    const error = await session.fail("get_game_node_properties", { path: ".", names: ["ticks"] });
    expect(error.code).toBe("game_paused");
    expect(error.message).toMatch(/script error at res:\/\/runtime_fixture\/main\.gd:\d+: Out of bounds get index '3'/);
    const data = error.data as { reason: string; stack: Array<{ file: string; line: number; function: string }>; error: { message: string; file: string } };
    expect(data.reason).toBe("error");
    expect(data.stack[0]).toMatchObject({ file: "res://runtime_fixture/main.gd", function: "_explode" });
    expect(data.error).toMatchObject({ file: "res://runtime_fixture/main.gd", message: expect.stringContaining("Out of bounds get index '3'") });
    // Every kind of call is refused, also those that would need a frame.
    expect((await session.fail("wait_for_node", { path: ".", timeout_ms: 100 })).code).toBe("game_paused");
    expect((await session.fail("execute_game_script", { code: "return 1" })).code).toBe("game_paused");
    expect(await session.ok("internal.debugger_continue")).toEqual({ breaked: false });
    const read = await session.ok<{ properties: { ticks: { value: number } } }>("get_game_node_properties", { path: ".", names: ["ticks"] });
    expect(read.properties.ticks.value).toBeGreaterThan(0);
  });

  it("at a breakpoint: game_paused with reason breakpoint and the stack", async () => {
    await playGame(session);
    await session.ok("set_game_node_property", { path: ".", property: "pause_here", value: true });
    const deadline = Date.now() + 5_000;
    while (!(await bridgeState(session)).sessions[0]?.breaked && Date.now() < deadline) await sleep(50);
    const error = await session.fail("get_game_scene_tree");
    expect(error.code).toBe("game_paused");
    const data = error.data as { reason: string; stack: Array<{ file: string; function: string }> };
    expect(data.reason).toBe("breakpoint");
    expect(data.stack[0]).toMatchObject({ file: "res://runtime_fixture/main.gd", function: "_pause" });
    await session.ok("internal.debugger_continue");
    expect((await session.ok<Tree>("get_game_scene_tree", { max_depth: 1 })).current_scene).toBe("/root/Main");
  });

  it("paused with the editor's pause button: game_paused with reason breakpoint", async () => {
    await playGame(session);
    expect(await session.ok("internal.debugger_break")).toEqual({ breaked: true });
    const error = await session.fail("get_game_scene_tree");
    expect(error.code).toBe("game_paused");
    expect((error.data as { reason: string }).reason).toBe("breakpoint");
    await session.ok("internal.debugger_continue");
    expect((await session.ok<Tree>("get_game_scene_tree", { max_depth: 1 })).current_scene).toBe("/root/Main");
  });
});

describe("a paused scene tree", () => {
  it("does not stop the bridge: reads, waits and samples still answer", async () => {
    await playGame(session);
    await session.ok("execute_game_script", { code: "tree.paused = true" });
    const tree = await session.ok<Tree>("get_game_scene_tree", { max_depth: 1 });
    expect(tree.paused).toBe(true);
    const ticks = async (): Promise<number> =>
      (await session.ok<{ properties: { ticks: { value: number } } }>("get_game_node_properties", { path: ".", names: ["ticks"] })).properties.ticks.value;
    const before = await ticks();
    // Frames go on (the wait times out normally) while the scene does not process.
    expect(await session.ok("wait_for_node", { path: "NeverThere", timeout_ms: 300 })).toMatchObject({ found: false });
    expect(await ticks()).toBe(before);
    const perf = await session.ok<{ frames: number }>("get_performance_monitors", { samples: 5, monitors: ["fps"] });
    expect(perf.frames).toBe(5);
    expect(await session.ok("execute_game_script", { code: "await tree.process_frame\ntree.paused = false\nreturn tree.paused" })).toMatchObject({ returned: false });
  });
});

describe("payloads over 1 MB", () => {
  it("a 2 MB reply arrives through a temp file, which is removed", async () => {
    await playGame(session);
    const before = (await bridgeState(session)).payload_files;
    const result = await session.ok<{ returned: string }>("execute_game_script", { code: 'return "x".repeat(2 * 1024 * 1024)' });
    expect(result.returned.length).toBe(2 * 1024 * 1024);
    expect((await bridgeState(session)).payload_files).toEqual({ written: before.written, read: before.read + 1 });
    expect(tmpFiles()).toEqual([]);
  });

  it("a 2 MB request reaches the game through a temp file, which is removed", async () => {
    await playGame(session);
    const big = "y".repeat(2 * 1024 * 1024);
    const before = (await bridgeState(session)).payload_files;
    const set = await session.ok<{ value: string }>("set_game_node_property", { path: "Data", property: "label", value: big });
    // The request went as a file; so did the reply, which holds the value twice.
    expect((await bridgeState(session)).payload_files).toEqual({ written: before.written + 1, read: before.read + 1 });
    expect(set.value.length).toBe(big.length);
    const read = await session.ok<{ returned: number }>("execute_game_script", { code: 'return scene.get_node("Data").label.length()' });
    expect(read.returned).toBe(big.length);
    expect(tmpFiles()).toEqual([]);
  });
});

describe("play and stop", () => {
  it("ten times in a row: every game answers, ends, and leaves no session or process behind", async () => {
    const pids: number[] = [];
    for (let i = 0; i < 10; i++) {
      const played = await playGame(session);
      pids.push(played.pid as number);
      const state = await bridgeState(session);
      expect(state.sessions).toHaveLength(1);
      expect(state.sessions[0]?.hello?.pid).toBe(played.pid);
      expect((await session.ok<Tree>("get_game_scene_tree", { max_depth: 1 })).current_scene).toBe("/root/Main");
      await session.ok("stop_scene");
      expect(isAlive(played.pid as number)).toBe(false);
      expect((await bridgeState(session)).sessions).toEqual([]);
      expect((await session.fail("get_game_scene_tree")).code).toBe("game_not_running");
    }
    expect(new Set(pids).size).toBe(10);
    expect(gameProcessesOf(session.editor.pid)).toEqual([]);
  });

  // The editor's debugger ends a closed session a frame or more after the
  // connection closes, and then ends the current run too when no session is
  // active. A stop now waits for that, so a game started right after a stop
  // keeps running (before, about one restart in twenty on a loaded machine
  // came back with exited_early).
  it("restarts ten times in a row, and every restarted game keeps running", async () => {
    await playGame(session);
    const pids: number[] = [];
    for (let i = 0; i < 10; i++) {
      const played = await playGame(session, RUNTIME_MAIN, { restart: true });
      expect(played.restarted).toBe(true);
      pids.push(played.pid as number);
      const state = await bridgeState(session);
      expect(state.playing).toBe(true);
      expect(state.sessions.map((s) => s.hello?.pid)).toEqual([played.pid]);
    }
    await session.ok("stop_scene");
    pids.push((await playGame(session)).pid as number);
    expect((await bridgeState(session)).playing).toBe(true);
    await session.ok("stop_scene");
    expect(new Set(pids).size).toBe(11);
    await waitGamesGone(pids);
  });
});
