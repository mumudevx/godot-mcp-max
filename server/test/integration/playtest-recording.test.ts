import fs from "node:fs";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { ToolSession } from "../helpers/project-tools.js";
import { inGame } from "../helpers/input-tools.js";
import { playGame } from "../helpers/runtime-tools.js";
import { PLAYTEST_ALLOWED_ERRORS, PLAYTEST_LEVEL, startPlaytestSession } from "../helpers/playtest-tools.js";

// start_recording, stop_recording and replay_recording. A session played
// with the input tools is recorded and replayed in a fresh game; the
// platformer character keeps its position of every physics tick (trail), so
// the replayed path can be compared with the recorded one.

interface Recording {
  format: string;
  version: number;
  duration_ms: number;
  frames: number;
  physics_ticks: number;
  events: Array<Record<string, unknown> & { type: string; frame: number; tick: number; ms: number }>;
  [key: string]: unknown;
}

interface Stopped {
  events: number;
  duration_ms: number;
  frames: number;
  physics_ticks: number;
  ended_by: string;
  inline: boolean;
  path?: string;
  recording?: Recording;
}

interface Replayed {
  events_replayed: number;
  frames: number;
  physics_ticks: number;
  completed: boolean;
  timing: string;
  speed: number;
  checkpoints: Array<{ value: unknown; passed?: boolean; at_ms?: number; at_event?: number }>;
  released: string[];
  held: string[];
  source: string;
}

type Trail = Array<[number, number, number]>;
/** [process frame, move axis, jump just pressed], one entry per change. */
type Inputs = Array<[number, number, boolean]>;

let session: ToolSession;

beforeAll(async () => {
  session = await startPlaytestSession();
  expect((await session.fail("start_recording")).code).toBe("game_not_running");
  await playGame(session, PLAYTEST_LEVEL);
});

afterAll(async () => {
  if (session?.editor.running) await session.raw("stop_scene");
  await session?.stop(PLAYTEST_ALLOWED_ERRORS);
});

/** Restarts the level and waits until the character stands on the floor. */
async function freshLevel(): Promise<void> {
  await playGame(session, PLAYTEST_LEVEL, { restart: true });
  await session.ok("simulate_sequence", { steps: [{ wait_frames: 40 }] });
}

/** The character's positions per physics tick, from the first tick it moved sideways. */
async function movedTrail(): Promise<Trail> {
  const trail = await inGame<Trail>(session, 'return scene.get_node("Player").trail');
  const startX = trail[0]?.[1] as number;
  const first = trail.findIndex((entry) => Math.abs(entry[1] - startX) > 0.001);
  expect(first, "the character never moved").toBeGreaterThan(0);
  return trail.slice(first);
}

/**
 * The input the character read in its _process from the first frame it read
 * a move: each change as [frames since then, move axis, jump just pressed].
 */
async function frameInputs(): Promise<Inputs> {
  const inputs = await inGame<Inputs>(session, 'return scene.get_node("Player").inputs');
  const first = inputs.findIndex((entry) => entry[1] !== 0);
  expect(first, "the character never read a move").toBeGreaterThanOrEqual(0);
  const start = (inputs[first] as Inputs[number])[0];
  return inputs.slice(first).map(([frame, axis, jump]) => [frame - start, axis, jump]);
}

const PLAY = [
  { wait_frames: 5 },
  { key: "D", duration_ms: 400 },
  { action: "jump" },
  { key: "D", duration_ms: 250 },
  { wait_ms: 150 },
  { key: "A", duration_ms: 200 },
  { wait_ms: 700 },
];

describe("recording", () => {
  it("records what the input tools send, with frame, tick and time, in a documented format", async () => {
    await freshLevel();
    const started = await session.ok<Record<string, unknown>>("start_recording");
    expect(started).toMatchObject({
      recording: true,
      include: ["key", "mouse_button", "mouse_motion", "action", "joypad"],
      sources: "all",
      max_events: 20000,
      max_duration_ms: 600000,
    });
    expect(typeof started.started_frame).toBe("number");
    expect((await session.fail("start_recording")).code).toBe("invalid_params");
    await session.ok("simulate_sequence", { steps: PLAY });
    await session.ok("simulate_mouse_click", { position: [100, 100] });
    const stopped = await session.ok<Stopped>("stop_recording");
    expect(stopped).toMatchObject({ ended_by: "stop", inline: true });
    const recording = stopped.recording as Recording;
    expect(recording).toMatchObject({ format: "godot-mcp-max/input-recording", version: 1, scene: PLAYTEST_LEVEL, physics_ticks_per_second: 60 });
    expect(recording.events.length).toBe(stopped.events);
    const types = recording.events.map((e) => e.type);
    expect(types).toEqual(expect.arrayContaining(["key", "action", "mouse_button", "mouse_motion"]));
    const keyDown = recording.events.find((e) => e.type === "key" && e.pressed === true) as Record<string, unknown>;
    expect(keyDown).toMatchObject({ physical_keycode: "D", pressed: true });
    for (let i = 1; i < recording.events.length; i++) {
      const [a, b] = [recording.events[i - 1], recording.events[i]] as [Recording["events"][number], Recording["events"][number]];
      expect(b.frame).toBeGreaterThanOrEqual(a.frame);
      expect(b.tick).toBeGreaterThanOrEqual(a.tick);
      expect(b.ms).toBeGreaterThanOrEqual(a.ms);
    }
    const click = recording.events.find((e) => e.type === "mouse_button" && e.pressed === true) as Record<string, unknown>;
    expect(click).toMatchObject({ button: "left", position: [100, 100] });
    expect((await session.fail("stop_recording")).code).toBe("invalid_params");
  });

  it("include and sources filter; max_events ends a recording by itself; restart and discard", async () => {
    await session.ok("start_recording", { include: ["action"], sources: "simulated", max_events: 3 });
    const restarted = await session.ok<Record<string, unknown>>("start_recording", { include: ["action"], max_events: 3, restart: true });
    expect(restarted.restarted).toBe(true);
    await session.ok("simulate_key", { key: "D" });
    for (let i = 0; i < 3; i++) await session.ok("simulate_action", { action: "jump" });
    const stopped = await session.ok<Stopped>("stop_recording");
    expect(stopped.ended_by).toBe("max_events");
    expect(stopped.events).toBe(3);
    expect(stopped.recording?.events.every((e) => e.type === "action")).toBe(true);
    expect(stopped.recording?.truncated).toBe(true);

    await session.ok("start_recording", { sources: "device" });
    await session.ok("simulate_key", { key: "D" });
    const device = await session.ok<Stopped>("stop_recording", { discard: true });
    expect(device).toMatchObject({ events: 0 });
    expect(device.recording).toBeUndefined();

    for (const bad of [{ include: [] }, { include: ["nope"] }, { sources: "both" }, { max_events: 0 }]) {
      expect((await session.fail("start_recording", bad)).code).toBe("invalid_params");
    }
  });

  it("stop_recording writes save_path (res:// or user://) and refuses bad paths", async () => {
    await session.ok("start_recording");
    await session.ok("simulate_action", { action: "jump" });
    const saved = await session.ok<Stopped>("stop_recording", { save_path: "res://recordings/jump.json" });
    expect(saved.path).toBe("res://recordings/jump.json");
    const file = JSON.parse(fs.readFileSync(path.join(session.projectDir, "recordings", "jump.json"), "utf8")) as Recording;
    expect(file).toEqual(saved.recording);

    await session.ok("start_recording");
    await session.ok("simulate_action", { action: "jump" });
    expect((await session.ok<Stopped>("stop_recording", { save_path: "user://jump.json" })).path).toBe("user://jump.json");

    for (const save_path of ["res://recordings/jump.txt", "res://.godot/x.json", "res://../x.json", "user://../x.json"]) {
      await session.ok("start_recording", { restart: true });
      expect((await session.fail("stop_recording", { save_path })).code).toBe("invalid_params");
    }
    expect((await session.fail("stop_recording", { save_path: "res://a.json", discard: true })).code).toBe("invalid_params");
    await session.ok("stop_recording", { discard: true });
  });
});

describe("replay", () => {
  let recording: Recording;
  let recorded: Trail;
  let recordedInputs: Inputs;

  beforeAll(async () => {
    await freshLevel();
    await session.ok("start_recording");
    await session.ok("simulate_sequence", { steps: PLAY });
    recording = (await session.ok<Stopped>("stop_recording")).recording as Recording;
    recorded = await movedTrail();
    recordedInputs = await frameInputs();
  });

  /** Largest distance between the recorded and the replayed path, tick by tick. */
  function deviation(replayed: Trail): number {
    const count = Math.min(recorded.length, replayed.length, 120);
    let worst = 0;
    for (let i = 0; i < count; i++) {
      const [a, b] = [recorded[i] as Trail[number], replayed[i] as Trail[number]];
      worst = Math.max(worst, Math.hypot(a[1] - b[1], a[2] - b[2]));
    }
    return worst;
  }

  /** Physics ticks per frame of a run: above 1 the game ran slower than its physics rate. */
  const ticksPerFrame = (run: { frames: number; physics_ticks: number }): number => run.physics_ticks / Math.max(1, run.frames);

  // physics_tick sends each event when as many physics ticks have run as in
  // the recording, so the physics path repeats exactly (measured: 0 px).
  //
  // frame keeps the frame numbers. How many physics ticks run in a frame
  // depends on how fast the machine renders the frames at that moment (a
  // headless game on a fast machine: about 0.4 ticks per frame; a loaded CI
  // runner: 1.05 to 1.2), so an event sent on the recorded frame meets
  // physics on another tick, and the shift grows with every frame since the
  // start (0.2 ticks per frame over 100 frames is 20 ticks, 100 px of the
  // 300 px/s run): the physics path is not what frame timing keeps. What it
  // keeps is checked instead: the input the game reads in _process changes
  // on the same frames as in the recording.
  //
  // time keeps the milliseconds: each event lands within a frame of its
  // recorded time, and physics ticks follow the clock, so the path may shift
  // by one physics tick (5 px) per event, or by a frame's worth of ticks
  // when the game runs slower than its physics rate (several ticks per
  // frame), in the recording and in the replay.
  it("replays the session in a fresh game by physics_tick, along the recorded path", async () => {
    await freshLevel();
    const replayed = await session.ok<Replayed>("replay_recording", { recording, timing: "physics_tick" });
    expect(replayed).toMatchObject({ completed: true, timing: "physics_tick", events_replayed: recording.events.length, held: [], source: "inline" });
    const trail = await movedTrail();
    expect(deviation(trail)).toBeLessThanOrEqual(0.5);
    const last = Math.min(recorded.length, trail.length) - 1;
    expect(Math.abs((recorded[last] as Trail[number])[1] - (trail[last] as Trail[number])[1])).toBeLessThanOrEqual(0.5);
  });

  // Several physics steps in one frame (here a game limited to 7 frames per
  // second, about 9 steps a frame) used to deliver an event a tick late; the
  // replay now sends each event at the end of the right physics tick.
  it("replays by physics_tick exactly when the game runs several physics ticks per frame", async () => {
    await freshLevel();
    await inGame(session, "Engine.max_fps = 7\nreturn true");
    try {
      const replayed = await session.ok<Replayed>("replay_recording", { recording, timing: "physics_tick" });
      expect(replayed.physics_ticks / replayed.frames).toBeGreaterThan(3);
      expect(deviation(await movedTrail())).toBeLessThanOrEqual(0.5);
    } finally {
      await inGame(session, "Engine.max_fps = 0\nreturn true");
    }
  });

  it("replays the session in a fresh game by frame: the game reads each input on the recorded frame", async () => {
    await freshLevel();
    const replayed = await session.ok<Replayed>("replay_recording", { recording, timing: "frame" });
    expect(replayed).toMatchObject({ completed: true, timing: "frame", events_replayed: recording.events.length, held: [], source: "inline" });
    // The move right, the jump, the stop, the move left, the stop.
    expect(recordedInputs.length).toBeGreaterThanOrEqual(6);
    expect(await frameInputs()).toEqual(recordedInputs);
    expect(replayed.frames).toBeGreaterThanOrEqual(recording.frames);
  });

  it("replays the session in a fresh game by time, along the recorded path", async () => {
    await freshLevel();
    const replayed = await session.ok<Replayed>("replay_recording", { recording, timing: "time" });
    expect(replayed).toMatchObject({ completed: true, timing: "time", events_replayed: recording.events.length, held: [], source: "inline" });
    const trail = await movedTrail();
    const worst = deviation(trail);
    const slowest = Math.max(ticksPerFrame(recording), ticksPerFrame(replayed));
    // 5 px per tick: a few ticks over all events, plus a frame's worth of
    // ticks in the recording and in the replay when a frame runs more than one.
    const allowed = slowest <= 1.05 ? 25 : 25 + 15 * 2 * Math.ceil(slowest);
    const note = `time: largest deviation ${worst} px, ${slowest.toFixed(2)} ticks per frame (allowed ${allowed} px)`;
    expect(worst, note).toBeLessThanOrEqual(allowed);
    const last = Math.min(recorded.length, trail.length) - 1;
    expect(Math.abs((recorded[last] as Trail[number])[1] - (trail[last] as Trail[number])[1]), note).toBeLessThanOrEqual(allowed);
  });

  it("replays a file at double speed, a range of events, and checks checkpoints", async () => {
    fs.mkdirSync(path.join(session.projectDir, "recordings"), { recursive: true });
    fs.writeFileSync(path.join(session.projectDir, "recordings", "play.json"), JSON.stringify(recording));
    await freshLevel();
    const fast = await session.ok<Replayed & { duration_ms: number }>("replay_recording", { path: "res://recordings/play.json", speed: 2 });
    expect(fast).toMatchObject({ completed: true, speed: 2, source: "res://recordings/play.json" });
    expect(fast.duration_ms).toBeLessThan(recording.duration_ms * 0.75);
    expect(await inGame(session, "return Engine.time_scale")).toBe(1);

    await freshLevel();
    const startX = await inGame<number>(session, 'return scene.get_node("Player").position.x');
    const checked = await session.ok<Replayed>("replay_recording", {
      recording,
      checkpoints: [
        { at_ms: 50, node: "Player", property: "position:x", equals: startX },
        { at_event: 1, node: "Player", property: "jumps" },
        { at_ms: 900, node: "Player", property: "position:x", equals: startX },
      ],
    });
    expect(checked.checkpoints.map((c) => c.passed ?? null)).toEqual([true, null, false]);
    expect(typeof checked.checkpoints[1]?.value).toBe("number");

    // Only the first key press: the replay releases it at the end.
    const pressIndex = recording.events.findIndex((e) => e.type === "key" && e.pressed === true);
    const partial = await session.ok<Replayed>("replay_recording", { recording, from: pressIndex, to: pressIndex });
    expect(partial.events_replayed).toBe(1);
    expect(partial.released).toEqual(["D"]);
    expect(partial.held).toEqual([]);
  });

  it("refuses a replay during a recording or another replay, and bad recordings", async () => {
    await session.ok("start_recording");
    expect((await session.fail("replay_recording", { recording })).code).toBe("invalid_params");
    await session.ok("stop_recording", { discard: true });

    const background = await session.ok<Record<string, unknown>>("replay_recording", { recording, wait: false });
    expect(background).toMatchObject({ replaying: true, events: recording.events.length });
    expect((await session.fail("replay_recording", { recording })).code).toBe("invalid_params");
    expect((await session.fail("start_recording")).code).toBe("invalid_params");
    await session.ok("simulate_sequence", { steps: [{ wait_ms: recording.duration_ms + 300 }] });
    expect(await inGame(session, "return Input.is_action_pressed(\"move_right\")")).toBe(false);

    const bad: Array<Record<string, unknown>> = [
      {},
      { recording, path: "res://recordings/play.json" },
      { recording: { format: "something else", version: 1, events: [] } },
      { recording: { ...recording, version: 99 } },
      { recording: { ...recording, events: [{ type: "key", frame: 0, tick: 0, ms: 0 }] } },
      { recording: { ...recording, events: [{ type: "warp", frame: 0, tick: 0, ms: 0 }] } },
      { recording, speed: 50 },
      { recording, from: 5, to: 2 },
      { recording, checkpoints: [{ node: "Player", property: "position" }] },
    ];
    for (const params of bad) {
      expect(["invalid_params", "not_found"], JSON.stringify(params).slice(0, 200)).toContain((await session.fail("replay_recording", params)).code);
    }
    expect((await session.fail("replay_recording", { path: "res://recordings/missing.json" })).code).toBe("not_found");
    fs.writeFileSync(path.join(session.projectDir, "recordings", "broken.json"), "{ not json");
    expect((await session.fail("replay_recording", { path: "res://recordings/broken.json" })).code).toBe("invalid_params");
  });

  it("a game that stops during a replay ends the call with what was replayed", async () => {
    await freshLevel();
    const long = { ...recording, events: [...recording.events, { type: "action", action: "jump", pressed: true, frame: 2000, tick: 900, ms: 15000 }] };
    const running = session.ok<Replayed & { ended_by?: string; error?: { code: string } }>("replay_recording", { recording: long });
    await new Promise((resolve) => setTimeout(resolve, 1500));
    await session.ok("stop_scene");
    const ended = await running;
    expect(ended).toMatchObject({ completed: false, ended_by: "game_exited" });
    expect(ended.events_replayed).toBeGreaterThan(0);
    await playGame(session, PLAYTEST_LEVEL);
  });
});
