import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";
import type { ToolSession } from "../helpers/project-tools.js";
import { playGame } from "../helpers/runtime-tools.js";
import {
  clearProbe,
  expectReleased,
  inGame,
  INPUT_ALLOWED_ERRORS,
  INPUT_MAIN,
  probeEvents,
  probePolls,
  probeState,
  startInputSession,
} from "../helpers/input-tools.js";

// simulate_key and simulate_action against the input fixture: what polling
// (_process and _physics_process) and the input callbacks see.

interface KeyResult {
  key?: string;
  text?: string;
  events_sent: number;
  held: string[];
  actions_triggered?: string[];
  frame?: number;
  was_held?: boolean;
  released?: string[];
}

let session: ToolSession;

beforeAll(async () => {
  session = await startInputSession();
  for (const [tool, args] of [
    ["simulate_key", { key: "W" }],
    ["simulate_action", { action: "jump" }],
  ] as const) {
    expect((await session.fail(tool, args)).code).toBe("game_not_running");
  }
  await playGame(session, INPUT_MAIN);
});

afterAll(async () => {
  if (session?.editor.running) await session.ok("stop_scene");
  await session?.stop(INPUT_ALLOWED_ERRORS);
});

beforeEach(async () => {
  await session.ok("simulate_key", { release_all: true });
  await clearProbe(session);
});

const key = (args: Record<string, unknown>): Promise<KeyResult> => session.ok<KeyResult>("simulate_key", args);
const action = (args: Record<string, unknown>): Promise<KeyResult> => session.ok<KeyResult>("simulate_action", args);
const counters = (): Promise<{ process: number; physics: number }> =>
  inGame(session, 'var p = scene.get_node("Player")\nreturn {"process": p.jumps_process, "physics": p.jumps_physics}');

describe("simulate_key", () => {
  it("a default tap is seen once by _process and once by _physics_process, and is released after", async () => {
    const before = await counters();
    const tap = await key({ key: "Space" });
    expect(tap).toMatchObject({ key: "Space", events_sent: 2, held: [] });
    expect(tap.actions_triggered).toEqual(expect.arrayContaining(["jump", "ui_accept"]));
    const after = await counters();
    expect(after.process - before.process).toBe(1);
    expect(after.physics - before.physics).toBe(1);
    // is_action_pressed was true in both steps for at least one frame.
    const polls = await probePolls(session);
    expect(polls.some((p) => p.step === "process" && p.state.jump)).toBe(true);
    expect(polls.some((p) => p.step === "physics" && p.state.jump)).toBe(true);
    expect(polls.some((p) => p.state.jump_just_released)).toBe(true);
    // _input saw the press and the release, a frame after the tool's frame.
    const events = (await probeEvents(session)).filter((e) => e.class === "InputEventKey");
    expect(events.map((e) => e.pressed)).toEqual([true, false]);
    expect(events[0]?.keycode).toBe(32);
    expect(events[0]?.frame).toBeGreaterThanOrEqual(tap.frame as number);
    // Unhandled by the UI, the key reaches _unhandled_input too.
    const unhandled = (await probeEvents(session, "unhandled")).filter((e) => e.class === "InputEventKey");
    expect(unhandled.map((e) => e.pressed)).toEqual([true, false]);
    expectReleased(await probeState(session));
  });

  it("frames and duration_ms set how long a tap is held", async () => {
    await key({ key: "Space", frames: 10 });
    const held = (await probePolls(session, "process")).filter((p) => p.state.jump);
    const first = held[0]?.frame as number;
    const last = held.at(-1)?.frame as number;
    // Polls are recorded on changes: the press shows once; the release shows as the next change.
    const release = (await probePolls(session, "process")).find((p) => p.frame > first && !p.state.jump);
    expect(release, "the release is seen").toBeDefined();
    expect((release?.frame as number) - first).toBeGreaterThanOrEqual(10);
    expect((release?.frame as number) - first).toBeLessThanOrEqual(12);
    expect(last).toBeGreaterThanOrEqual(first);

    await clearProbe(session);
    const started = Date.now();
    await key({ key: "Space", duration_ms: 400 });
    expect(Date.now() - started).toBeGreaterThanOrEqual(400);
    const polls = await probePolls(session, "physics");
    const down = polls.find((p) => p.state.jump);
    const up = polls.find((p) => down && p.physics_frame > down.physics_frame && !p.state.jump);
    // 60 physics ticks per second: 400 ms is about 24 ticks.
    expect((up?.physics_frame as number) - (down?.physics_frame as number)).toBeGreaterThanOrEqual(22);
    expect((await session.fail("simulate_key", { key: "Space", frames: 2, duration_ms: 10 })).code).toBe("invalid_params");
  });

  it("press keeps a key held across calls until release or release_all", async () => {
    const press = await key({ key: "W", action: "press" });
    expect(press.held).toEqual(["W"]);
    expect(press.actions_triggered).toEqual(["move_up"]);
    await new Promise((resolve) => setTimeout(resolve, 200));
    let state = await probeState(session);
    // move_up is bound to the physical W key: the key carries keycode and physical keycode alike.
    expect(state).toMatchObject({ key_w: true, physical_w: true, vector: [0, -1] });
    const y = await inGame<number>(session, 'return scene.get_node("Player").position.y');
    expect(y).toBeLessThan(360);
    // A second press of a held key is not sent again.
    expect((await key({ key: "W", action: "press" })).held).toEqual(["W"]);
    const release = await key({ key: "W", action: "release" });
    expect(release).toMatchObject({ was_held: true, held: [] });
    expectReleased(await probeState(session));
    // Releasing a key that is not held sends the release anyway and says so.
    expect(await key({ key: "W", action: "release" })).toMatchObject({ was_held: false, held: [] });

    await key({ key: "W", hold: true });
    await action({ action: "fire", mode: "press" });
    state = await probeState(session);
    expect(state).toMatchObject({ key_w: true, fire: true });
    const released = await key({ release_all: true });
    expect(released.released?.sort()).toEqual(["W", "action fire"]);
    expect(released.held).toEqual([]);
    expectReleased(await probeState(session));
  });

  it("a combination presses the modifier keys around the key, and the key event carries the flags", async () => {
    const combo = await key({ key: "Shift+A" });
    expect(combo).toMatchObject({ key: "Shift+A", events_sent: 4, actions_triggered: ["move_left"] });
    const events = (await probeEvents(session)).filter((e) => e.class === "InputEventKey");
    // The Shift key's own press carries the shift flag, as a real one does (as_text "Shift+Shift").
    expect(events.map((e) => [e.keycode, e.pressed, e.shift])).toEqual([
      [4194325, true, true],
      [65, true, true],
      [65, false, true],
      [4194325, false, false],
    ]);
    expect(events[1]?.shift).toBe(true);
    expect(events[1]?.unicode).toBe(65);
    expect((await probePolls(session)).some((p) => p.state.key_shift)).toBe(true);
    // modifiers adds flags the same way.
    await clearProbe(session);
    await key({ key: "S", modifiers: ["ctrl"] });
    const ctrl = (await probeEvents(session)).filter((e) => e.class === "InputEventKey");
    expect(ctrl.map((e) => e.keycode)).toEqual([4194326, 83, 83, 4194326]);
    expect(ctrl[1]?.ctrl).toBe(true);
    expectReleased(await probeState(session));
  });

  it("an object key sets keycode, physical keycode or unicode", async () => {
    await key({ key: { physical_keycode: "W" } });
    const physical = (await probeEvents(session)).filter((e) => e.class === "InputEventKey");
    expect(physical[0]?.physical_keycode).toBe(87);
    await clearProbe(session);
    await key({ key: { unicode: "é" } });
    const unicode = (await probeEvents(session)).filter((e) => e.class === "InputEventKey");
    expect(unicode[0]?.unicode).toBe(233);
  });

  it("text types into the focused LineEdit, case and punctuation included", async () => {
    await session.ok("simulate_mouse_click", { node: "UI/NameEdit" });
    const typed = await key({ text: "Hello, World! 42" });
    expect(typed).toMatchObject({ text: "Hello, World! 42", events_sent: 32, held: [] });
    // The spaces are Space key events, which a real keyboard also turns into
    // the actions mapped to Space.
    expect((typed as { actions_triggered?: string[] }).actions_triggered).toEqual(expect.arrayContaining(["jump", "ui_accept"]));
    expect(await inGame(session, 'return scene.get_node("UI/NameEdit").text')).toBe("Hello, World! 42");
    await key({ key: "Backspace" });
    expect(await inGame(session, 'return scene.get_node("UI/NameEdit").text')).toBe("Hello, World! 4");
    await inGame(session, 'scene.get_node("UI/NameEdit").release_focus()\nreturn true');
    expect((await session.fail("simulate_key", { key: "A", text: "a" })).code).toBe("invalid_params");
  });

  it("an unknown key name is invalid_params with suggestions; a key is required", async () => {
    const typo = await session.fail("simulate_key", { key: "Spcae" });
    expect(typo.code).toBe("invalid_params");
    expect(typo.data?.suggestions).toContain("Space");
    const escape = await session.fail("simulate_key", { key: "Escpae" });
    expect(escape.data?.suggestions).toContain("Escape");
    expect((await session.fail("simulate_key", {})).code).toBe("invalid_params");
    expect((await session.fail("simulate_key", { key: "W", action: "hold" })).code).toBe("invalid_params");
    // Like every runtime tool, a game instance that is not running is invalid_params.
    expect((await session.fail("simulate_key", { key: "W", instance: 3 })).code).toBe("invalid_params");
  });
});

describe("simulate_action", () => {
  it("a tap updates is_action_pressed and just_pressed in both steps, and _input gets an InputEventAction", async () => {
    const before = await counters();
    const tap = await action({ action: "jump" });
    expect(tap).toMatchObject({ action: "jump", strength: 1, events_sent: 2, held: [] });
    const after = await counters();
    expect(after.process - before.process).toBe(1);
    expect(after.physics - before.physics).toBe(1);
    const events = (await probeEvents(session)).filter((e) => e.class === "InputEventAction");
    expect(events.map((e) => [e.action, e.pressed])).toEqual([
      ["jump", true],
      ["jump", false],
    ]);
    expect((await probeEvents(session, "unhandled")).filter((e) => e.class === "InputEventAction")).toHaveLength(2);
    // The physics step saw the press as just pressed with full strength.
    const physics = await probePolls(session, "physics");
    expect(physics.some((p) => p.state.jump_just_pressed && p.state.jump_strength === 1)).toBe(true);
    expectReleased(await probeState(session));
  });

  it("strength reaches get_action_strength, get_axis and get_vector while held", async () => {
    await action({ action: "move_right", strength: 0.5, mode: "press" });
    await new Promise((resolve) => setTimeout(resolve, 100));
    const state = await probeState(session);
    expect(state.axis).toBeCloseTo(0.5, 3);
    expect(state.vector[0]).toBeGreaterThan(0.3);
    expect((await action({ action: "move_right", mode: "release" })).was_held).toBe(true);
    expectReleased(await probeState(session));
    expect((await session.fail("simulate_action", { action: "jump", strength: 2 })).code).toBe("invalid_params");
  });

  it("an unknown action is not_found with suggestions from the game's input map", async () => {
    const missing = await session.fail("simulate_action", { action: "jmp" });
    expect(missing.code).toBe("not_found");
    expect(missing.data?.suggestions).toContain("jump");
    expect((await session.fail("simulate_action", {})).code).toBe("invalid_params");
    // Built-in actions are in every game's map.
    expect(await action({ action: "ui_accept" })).toMatchObject({ action: "ui_accept" });
  });

  it("release_all alone releases everything held and changes nothing else", async () => {
    await action({ action: "jump", mode: "press" });
    await key({ key: "D", action: "press" });
    const released = await action({ release_all: true });
    expect(released.released?.sort()).toEqual(["D", "action jump"]);
    expectReleased(await probeState(session));
    expect((await action({ release_all: true })).released).toEqual([]);
  });
});
