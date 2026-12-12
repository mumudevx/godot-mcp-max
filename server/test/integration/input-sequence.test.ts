import { setTimeout as sleep } from "node:timers/promises";
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it } from "vitest";
import type { ToolSession } from "../helpers/project-tools.js";
import { RawClient } from "../helpers/raw-client.js";
import { bridgeState, gameDiagnostics, playGame } from "../helpers/runtime-tools.js";
import type { Endpoint } from "../../src/bridge/discovery.js";
import {
  clearProbe,
  expectReleased,
  inGame,
  INPUT_ALLOWED_ERRORS,
  INPUT_MAIN,
  probeEvents,
  probeState,
  startInputSession,
} from "../helpers/input-tools.js";
import { eventually } from "../helpers/eventually.js";

// simulate_sequence, and that no simulated input stays pressed: after a
// call the client gave up on, a stop_scene during a hold, a script error
// pause, a client disconnect and the plugin's release.

interface Step {
  index: number;
  kind: string;
  ok: boolean;
  at_ms: number;
  frame: number;
  result?: Record<string, unknown>;
  error?: { code: string; message: string };
}

interface SequenceResult {
  steps: Step[];
  completed: boolean;
  held: string[];
  released_at_end?: string[];
  duration_ms?: number;
  frames?: number;
  screenshots: unknown[];
  ended_by?: string;
  error?: { code: string };
}

let session: ToolSession;

beforeAll(async () => {
  session = await startInputSession();
  expect((await session.fail("simulate_sequence", { steps: [{ wait_frames: 1 }] })).code).toBe("game_not_running");
  await playGame(session, INPUT_MAIN);
});

afterAll(async () => {
  if (session?.editor.running) {
    const state = await bridgeState(session);
    if (state.sessions.some((s) => s.breaked)) await session.ok("internal.debugger_continue");
    await session.ok("stop_scene");
  }
  await session?.stop(INPUT_ALLOWED_ERRORS);
});

// A failed test prints what the editor and the system say about the game,
// so a game that stops answering can be told apart from a tool that is wrong.
afterEach(async (context) => {
  if (context.task.result?.state === "fail" && session) {
    console.error(`[input-sequence] "${context.task.name}" failed; game diagnostics:\n${await gameDiagnostics(session)}`);
  }
});

/** Makes sure a game runs, not stopped in the debugger, with nothing held and an empty probe. */
async function ready(): Promise<void> {
  const state = await bridgeState(session);
  if (state.sessions.some((s) => s.breaked)) await session.ok("internal.debugger_continue");
  if (!state.playing) await playGame(session, INPUT_MAIN);
  await session.ok("simulate_key", { release_all: true });
  await clearProbe(session);
}

const sequence = (args: Record<string, unknown>): Promise<SequenceResult> => session.ok<SequenceResult>("simulate_sequence", args);

describe("simulate_sequence", () => {
  beforeEach(ready);

  it("runs steps with frame-exact waits; each step's events reach the game the frame after the step starts", async () => {
    const result = await sequence({
      steps: [
        { key: "Space", frames: 4 },
        { wait_frames: 10 },
        { action: "jump" },
        { wait_frames: 1 },
        { click: "UI/StartButton" },
        { move: [600, 600] },
        { wait_ms: 100 },
        { key: "W", action: "press" },
        { wait_frames: 3 },
      ],
    });
    expect(result.completed).toBe(true);
    expect(result.steps.map((s) => [s.index, s.kind, s.ok])).toEqual([
      [0, "key", true],
      [1, "wait_frames", true],
      [2, "action", true],
      [3, "wait_frames", true],
      [4, "click", true],
      [5, "move", true],
      [6, "wait_ms", true],
      [7, "key", true],
      [8, "wait_frames", true],
    ]);
    const [tap, wait10, action] = result.steps as [Step, Step, Step];
    expect(action.frame - wait10.frame).toBe(10);
    // at_ms grows with the steps; the wait_ms step lasted at least 100 ms.
    for (let i = 1; i < result.steps.length; i++) expect(result.steps[i]?.at_ms).toBeGreaterThanOrEqual(result.steps[i - 1]?.at_ms as number);
    expect((result.steps[7]?.at_ms as number) - (result.steps[6]?.at_ms as number)).toBeGreaterThanOrEqual(100);
    const events = await probeEvents(session);
    const space = events.filter((e) => e.class === "InputEventKey" && e.keycode === 32);
    expect(space[0]?.frame).toBe(tap.frame + 1);
    // The tap was held for 4 frames.
    expect((space[1]?.frame as number) - (space[0]?.frame as number)).toBeGreaterThanOrEqual(4);
    const jump = events.find((e) => e.class === "InputEventAction" && e.pressed);
    expect(jump?.frame).toBe(action.frame + 1);
    expect(await inGame(session, "return InputProbe.button_presses")).toEqual({ StartButton: 1 });
    // W was pressed by the sequence and released at its end.
    expect(result.released_at_end).toEqual(["W"]);
    expect(result.held).toEqual([]);
    expect(result.frames).toBeGreaterThanOrEqual(20);
    expectReleased(await probeState(session));
  });

  it("a failed step stops the sequence (or not, with stop_on_error false) and everything is released", async () => {
    const stopped = await sequence({
      steps: [{ key: "D", action: "press" }, { click: "UI/HiddenButton" }, { action: "jump" }],
    });
    expect(stopped.completed).toBe(false);
    expect(stopped.steps.map((s) => s.ok)).toEqual([true, false]);
    expect(stopped.steps[1]?.error?.code).toBe("invalid_params");
    expect(stopped.released_at_end).toEqual(["D"]);
    expectReleased(await probeState(session));

    const going = await sequence({
      stop_on_error: false,
      steps: [{ wait_for: { node: "Nowhere", timeout_ms: 100 } }, { action: "jump" }],
    });
    expect(going.completed).toBe(false);
    expect(going.steps.map((s) => s.ok)).toEqual([false, true]);
    expect(going.steps[0]?.error?.code).toBe("timeout");
    expect(going.steps[0]?.error?.message).toBe("Nowhere did not appear within 100 ms.");

    const values = await sequence({
      stop_on_error: false,
      steps: [
        { wait_for: { node: "Player", property: "jumps_physics", equals: 7, timeout_ms: 150 } },
        { wait_for: { node: "Ghost", property: "hp", equals: 1, timeout_ms: 100 } },
        { wait_for: { node: "Player", gone: true, timeout_ms: 100 } },
      ],
    });
    const jumps = await inGame<number>(session, 'return scene.get_node("Player").jumps_physics');
    expect(values.steps.map((s) => s.error?.message)).toEqual([
      `Player.jumps_physics did not become 7 within 150 ms (last value ${jumps}).`,
      "Ghost.hp did not become 1 within 100 ms (the node Ghost does not exist).",
      "Player was still there after 100 ms.",
    ]);
  });

  it("wait_for waits for a node or property; a screenshot step fails in a headless game", async () => {
    await inGame(session, 'var p = scene.get_node("Player")\np.set_meta("x", 1)\nreturn true');
    const result = await sequence({
      stop_on_error: false,
      steps: [
        { wait_for: { node: "Player", property: "jumps_physics", equals: 0, timeout_ms: 500 } },
        { wait_for: { node: "UI/StartButton", timeout_ms: 500 } },
        { screenshot: true },
      ],
    });
    expect(result.steps.map((s) => s.ok)).toEqual([expect.any(Boolean), true, false]);
    expect(result.steps[2]?.error?.code).toBe("headless_game");
    expect(result.screenshots).toEqual([]);
  });

  it("checks every step's fields and actions before running any (targets are checked when their step runs)", async () => {
    const before = await inGame(session, 'return scene.get_node("Player").jumps_physics');
    for (const [steps, text] of [
      [[{ action: "jump" }, { bogus: 1 }], "Step 1"],
      [[{ action: "jump" }, { key: "Spcae" }], "Step 1"],
      [[{ action: "nope" }], "Step 0"],
      [[], ""],
      [[{ key: "W", click: "UI/StartButton" }], "Step 0"],
    ] as const) {
      const error = await session.fail("simulate_sequence", { steps });
      expect(["invalid_params", "not_found"]).toContain(error.code);
      expect(error.message).toContain(text);
    }
    expect((await session.fail("simulate_sequence", { steps: Array.from({ length: 501 }, () => ({ wait_frames: 1 })) })).code).toBe("invalid_params");
    expect(await inGame(session, 'return scene.get_node("Player").jumps_physics')).toBe(before);
  });

  it("a game that stops during a sequence ends the call with the steps done so far", async () => {
    const running = sequence({ steps: [{ key: "W", action: "press" }, { wait_ms: 8000 }, { action: "jump" }] });
    await sleep(700);
    await session.ok("stop_scene");
    const result = await running;
    expect(result).toMatchObject({ completed: false, ended_by: "game_exited" });
    expect(result.error?.code).toBe("game_exited");
    expect(result.steps.map((s) => s.kind)).toEqual(["key"]);
  });

  it("a game stopped in the debugger during a sequence ends the call with ended_by game_paused", async () => {
    const running = sequence({ steps: [{ key: "W", action: "press" }, { wait_ms: 1500 }] });
    await sleep(500);
    await session.ok("set_game_node_property", { path: "/root/InputProbe", property: "explode", value: true });
    const result = await running;
    expect(result).toMatchObject({ completed: false, ended_by: "game_paused" });
    expect(result.steps.map((s) => s.kind)).toEqual(["key"]);
    // Continued, the sequence finishes in the game and releases W.
    await session.ok("internal.debugger_continue");
    await eventually(async () => expectReleased(await probeState(session)));
  });
});

describe("no stuck inputs", () => {
  beforeEach(ready);

  it("a call the client gave up on still releases when its hold ends", async () => {
    await expect(session.client.request("gave-up", "simulate_key", { key: "W", duration_ms: 1500 }, 300)).rejects.toThrow();
    expect((await probeState(session)).key_w).toBe(true);
    await eventually(async () => expectReleased(await probeState(session)));
  });

  it("stop_scene during a hold ends the call with game_exited and leaves nothing behind", async () => {
    await session.ok("simulate_key", { key: "D", hold: true });
    const tap = session.raw("simulate_key", { key: "Space", duration_ms: 5000 });
    await sleep(300);
    await session.ok("stop_scene");
    const answer = (await tap) as { ok: boolean; error?: { code: string } };
    expect(answer.ok).toBe(false);
    expect(answer.error?.code).toBe("game_exited");
    await playGame(session, INPUT_MAIN);
    expectReleased(await probeState(session));
    expect((await session.ok<{ released: string[] }>("simulate_key", { release_all: true })).released).toEqual([]);
  });

  it("a hold interrupted by a script error pause is released after the game continues", async () => {
    await session.ok("simulate_key", { key: "W", hold: true });
    const tap = session.raw("simulate_key", { key: "Space", duration_ms: 800 });
    await sleep(200);
    await session.ok("set_game_node_property", { path: "/root/InputProbe", property: "explode", value: true });
    const answer = (await tap) as { ok: boolean; error?: { code: string } };
    expect(answer.error?.code).toBe("game_paused");
    await session.ok("internal.debugger_continue");
    // The timed tap ends in the game; the key held on purpose is still held until released.
    await eventually(async () => {
      const state = await probeState(session);
      expect(state.jump).toBe(false);
      expect(state.key_w).toBe(true);
    });
    await session.ok("simulate_key", { release_all: true });
    expectReleased(await probeState(session));
  });

  it("held inputs are released when the last client disconnects, not while another stays", async () => {
    const endpoint = session.editor.endpoint as Endpoint;
    const other = await RawClient.authenticated(endpoint.port, endpoint.token);
    await session.ok("simulate_key", { key: "W", hold: true });
    other.close();
    await other.closed;
    await sleep(300);
    expect((await probeState(session)).key_w).toBe(true);
    session.client.close();
    await session.client.closed;
    // No client is connected now, so nothing can ask whether the editor saw
    // the disconnect; give it a moment before connecting again.
    await sleep(500);
    session.client = await RawClient.authenticated(endpoint.port, endpoint.token);
    await eventually(async () => expectReleased(await probeState(session)));
  });

  it("the plugin's release (when it is disabled) releases every game's held inputs", async () => {
    await session.ok("simulate_action", { action: "jump", mode: "press" });
    await session.ok("simulate_mouse_click", { position: [640, 640], action: "press" });
    expect(await probeState(session)).toMatchObject({ jump: true, mouse_left: true });
    expect(await session.ok("internal.release_inputs_everywhere")).toEqual({ sent: 1 });
    await eventually(async () => expectReleased(await probeState(session)));
  });
});
