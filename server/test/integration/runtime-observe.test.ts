import { setTimeout as sleep } from "node:timers/promises";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";
import type { ToolSession } from "../helpers/project-tools.js";
import { bridgeState, playGame } from "../helpers/runtime-tools.js";
import { inGame, INPUT_ALLOWED_ERRORS, INPUT_MAIN, startInputSession } from "../helpers/input-tools.js";
import { eventually } from "../helpers/eventually.js";

// monitor_properties, watch_signals and set_game_speed against the input
// fixture's Emitter (signals of every arity, a counter per physics frame) and
// Player.

interface Sample {
  frame: number;
  time_ms: number;
  values: Record<string, unknown>;
}

interface Summary {
  path: string;
  property: string;
  first: unknown;
  last: unknown;
  changes: number;
  min?: number | null;
  max?: number | null;
  gone?: { frame: number; time_ms: number };
}

interface MonitorResult {
  samples: Sample[];
  summary: Summary[];
  truncated: boolean;
  frames?: number;
  sampled?: number;
  duration_ms?: number;
  ended_by: string;
  error?: { code: string };
}

interface SignalEvent {
  frame: number;
  time_ms: number;
  path: string;
  signal: string;
  args: unknown[];
}

interface WatchResult {
  events: SignalEvent[];
  counts: Record<string, number>;
  watched?: number;
  truncated: boolean;
  ended_by: string;
  warnings?: string[];
  error?: { code: string };
}

interface SpeedResult {
  speed: number;
  paused: boolean;
  physics_ticks_per_second: number;
  previous: { speed: number; paused: boolean; physics_ticks_per_second: number };
  reset?: boolean;
}

let session: ToolSession;

beforeAll(async () => {
  session = await startInputSession();
  for (const [tool, args] of [
    ["monitor_properties", { targets: [{ path: "Player", property: "position" }] }],
    ["watch_signals", { targets: [{ path: "Player" }] }],
    ["set_game_speed", { speed: 2 }],
  ] as const) {
    expect((await session.fail(tool, args)).code).toBe("game_not_running");
  }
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

beforeEach(async () => {
  const state = await bridgeState(session);
  if (!state.playing) await playGame(session, INPUT_MAIN);
});

const monitor = (args: Record<string, unknown>): Promise<MonitorResult> => session.ok<MonitorResult>("monitor_properties", args);
const watch = (args: Record<string, unknown>): Promise<WatchResult> => session.ok<WatchResult>("watch_signals", args);
const speed = (args: Record<string, unknown>): Promise<SpeedResult> => session.ok<SpeedResult>("set_game_speed", args);

describe("monitor_properties", () => {
  it("samples in physics frames: a counter that grows by one per frame, with min, max and changes", async () => {
    const result = await monitor({ targets: [{ path: "Emitter", property: "counter" }], frames: 30, physics: true });
    expect(result.ended_by).toBe("frames");
    expect(result.samples).toHaveLength(30);
    const values = result.samples.map((s) => s.values["/root/Main/Emitter:counter"] as number);
    for (let i = 1; i < values.length; i++) expect((values[i] as number) - (values[i - 1] as number)).toBe(1);
    expect(result.summary).toEqual([
      expect.objectContaining({ path: "/root/Main/Emitter", property: "counter", first: values[0], last: values[29], changes: 29, min: values[0], max: values[29] }),
    ]);
  });

  it("interval_frames spaces the samples; only_changes false records every value", async () => {
    const result = await monitor({
      targets: [
        { path: "Emitter", property: "label" },
        { path: "/root/Main/Player", property: "position:x" },
      ],
      frames: 6,
      interval_frames: 5,
      only_changes: false,
    });
    expect(result.samples).toHaveLength(6);
    for (let i = 1; i < 6; i++) expect((result.samples[i]?.frame as number) - (result.samples[i - 1]?.frame as number)).toBe(5);
    for (const sample of result.samples) expect(Object.keys(sample.values).sort()).toEqual(["/root/Main/Emitter:label", "/root/Main/Player:position:x"]);
    expect(result.summary[1]).toMatchObject({ property: "position:x", changes: 0, min: 640, max: 640 });
  });

  it("follows a value changed by simulated input while it samples", async () => {
    // Long enough that the input call, sent 150 ms later, ends well inside it
    // on a loaded machine too.
    const running = monitor({ targets: [{ path: "Player", property: "position:x" }], duration_ms: 2500 });
    await sleep(150);
    await session.ok("simulate_action", { action: "move_right", duration_ms: 300 });
    const result = await running;
    expect(result.ended_by).toBe("duration");
    const summary = result.summary[0] as Summary;
    expect(summary.changes).toBeGreaterThan(5);
    expect(summary.last as number).toBeGreaterThan((summary.first as number) + 30);
    await session.ok("set_game_node_property", { path: "Player", property: "position", value: [640, 360] });
  });

  it("marks a node freed while it is sampled as gone", async () => {
    const running = monitor({ targets: [{ path: "Emitter", property: "counter" }], duration_ms: 4000 });
    await sleep(300);
    await session.ok("set_game_node_property", { path: "Emitter", property: "vanish", value: true });
    const result = await running;
    const last = result.samples.at(-1) as Sample;
    expect(last.values["/root/Main/Emitter:counter"]).toEqual({ $gone: true });
    expect(result.summary[0]?.gone?.frame).toBe(last.frame);
    await session.ok("stop_scene");
  });

  it("refuses wrong targets before sampling", async () => {
    const wrong = await session.fail("monitor_properties", { targets: [{ path: "Player", property: "positon" }] });
    expect(wrong.data?.suggestions).toContain("position");
    expect((await session.fail("monitor_properties", { targets: [{ path: "Nobody", property: "x" }] })).code).toBe("not_found");
    expect((await session.fail("monitor_properties", { targets: [] })).code).toBe("invalid_params");
    expect((await session.fail("monitor_properties", { targets: [{ path: "Player", property: "position" }], frames: 5, duration_ms: 100 })).code).toBe("invalid_params");
    const many = Array.from({ length: 51 }, () => ({ path: "Player", property: "position" }));
    expect((await session.fail("monitor_properties", { targets: many })).code).toBe("invalid_params");
  });

  it("a game that stops while sampling ends the call with the samples so far", async () => {
    const running = monitor({ targets: [{ path: "Emitter", property: "counter" }], duration_ms: 8000 });
    await sleep(800);
    await session.ok("stop_scene");
    const result = await running;
    expect(result).toMatchObject({ ended_by: "game_exited" });
    expect(result.error?.code).toBe("game_exited");
    expect(result.samples.length).toBeGreaterThan(5);
    expect(result.summary[0]?.changes).toBeGreaterThan(5);
  });
});

describe("watch_signals", () => {
  it("records signals of every arity with their arguments, and disconnects at the end", async () => {
    const running = watch({ targets: [{ path: "Emitter" }], duration_ms: 1000 });
    await sleep(200);
    await session.ok("set_game_node_property", { path: "Emitter", property: "emit_rounds", value: 3 });
    const result = await running;
    expect(result.ended_by).toBe("duration");
    expect(result.counts).toMatchObject({
      "/root/Main/Emitter:zero": 3,
      "/root/Main/Emitter:one": 3,
      "/root/Main/Emitter:two": 3,
      "/root/Main/Emitter:five": 3,
    });
    const bySignal = (name: string): SignalEvent[] => result.events.filter((e) => e.signal === name);
    expect(bySignal("zero")[0]?.args).toEqual([]);
    expect(bySignal("one").map((e) => e.args)).toEqual([[0], [1], [2]]);
    expect(bySignal("two")[1]?.args[0]).toBe("round");
    expect(bySignal("five")[2]?.args).toEqual([2, 0.5, "five", "Vector3(1, 2, 3)", { i: 2 }]);
    // Events carry the frame they were emitted in; the fixture emits a round per frame.
    const frames = bySignal("one").map((e) => e.frame);
    expect(frames[2] as number).toBeGreaterThan(frames[0] as number);
    expect(bySignal("five").map((e) => e.frame)).toEqual(frames);
    expect(await inGame(session, 'return scene.get_node("Emitter").get_signal_connection_list("one").size()')).toBe(0);
  });

  it("ends at a given signal, at a number of emissions, or at max_events", async () => {
    // The until signal is recorded too; Player emits jumped before hit.
    const jump = watch({ targets: [{ group: "players", signal: "hit" }], until: { path: "Player", signal: "jumped" }, duration_ms: 5000 });
    await sleep(200);
    await session.ok("simulate_action", { action: "jump" });
    const jumped = await jump;
    expect(jumped.ended_by).toBe("until");
    expect(jumped.events.map((e) => [e.path, e.signal, e.args])).toEqual([["/root/Main/Player", "jumped", []]]);

    const hit = watch({ targets: [{ group: "players", signal: "hit" }], until: { signal_count: 1 }, duration_ms: 5000 });
    await sleep(200);
    await session.ok("simulate_key", { key: "Space" });
    const hits = await hit;
    expect(hits.events[0]).toMatchObject({ path: "/root/Main/Player", signal: "hit", args: [expect.any(Number), "jump"] });

    const counted = watch({ targets: [{ path: "Emitter", signal: "one" }], until: { signal_count: 2 }, duration_ms: 5000 });
    await sleep(200);
    await session.ok("set_game_node_property", { path: "Emitter", property: "emit_rounds", value: 5 });
    const two = await counted;
    expect(two).toMatchObject({ ended_by: "until", truncated: false });
    expect(two.events).toHaveLength(2);

    const capped = watch({ targets: [{ path: "Emitter" }], max_events: 5, duration_ms: 5000 });
    await sleep(200);
    await session.ok("set_game_node_property", { path: "Emitter", property: "emit_rounds", value: 5 });
    const five = await capped;
    expect(five).toMatchObject({ ended_by: "max_events", truncated: true });
    expect(five.events).toHaveLength(5);
  });

  it("warns about an empty group and refuses a missing signal or node", async () => {
    const empty = await watch({ targets: [{ group: "nobody" }], duration_ms: 50 });
    expect(empty.warnings?.join(" ")).toContain("nobody");
    const missing = await session.fail("watch_signals", { targets: [{ path: "Emitter", signal: "fve" }] });
    expect(missing.code).toBe("not_found");
    expect(missing.data?.suggestions).toContain("five");
    expect((await session.fail("watch_signals", { targets: [{ path: "Nobody" }] })).code).toBe("not_found");
    expect((await session.fail("watch_signals", { targets: [{ signal: "x" }] })).code).toBe("invalid_params");
    expect((await session.fail("watch_signals", { targets: [{ path: "Emitter" }], until: { what: 1 } })).code).toBe("invalid_params");
  });

  it("a game that stops while watching ends the call with the events so far", async () => {
    const running = watch({ targets: [{ path: "Emitter" }], duration_ms: 10000 });
    await sleep(300);
    await session.ok("set_game_node_property", { path: "Emitter", property: "emit_rounds", value: 2 });
    // Both rounds are out once the label names the second (a frame apart).
    await eventually(async () => expect(await inGame(session, 'return scene.get_node("Emitter").label')).toBe("round 1"));
    await sleep(200);
    await session.ok("stop_scene");
    const result = await running;
    expect(result.ended_by).toBe("game_exited");
    expect(result.events.length).toBe(8);
    expect(result.counts["/root/Main/Emitter:five"]).toBe(2);
  });
});

describe("set_game_speed", () => {
  it("changes time scale, pause and physics ticks, and reset restores the values from before", async () => {
    const fast = await speed({ speed: 2.5, physics_ticks: 30 });
    expect(fast).toEqual({
      speed: 2.5,
      paused: false,
      physics_ticks_per_second: 30,
      previous: { speed: 1, paused: false, physics_ticks_per_second: 60 },
    });
    expect(await inGame(session, "return [Engine.time_scale, Engine.physics_ticks_per_second]")).toEqual([2.5, 30]);

    const paused = await speed({ paused: true });
    expect(paused.previous.speed).toBe(2.5);
    const a = await inGame<number>(session, 'return scene.get_node("Emitter").counter');
    await sleep(300);
    // The bridge still answers; paused nodes do not run.
    expect(await inGame<number>(session, 'return scene.get_node("Emitter").counter')).toBe(a);

    const reset = await speed({ reset: true });
    expect(reset).toMatchObject({ speed: 1, paused: false, physics_ticks_per_second: 60, reset: true });
    await sleep(200);
    expect(await inGame<number>(session, 'return scene.get_node("Emitter").counter')).toBeGreaterThan(a);
    // A reset with nothing changed keeps the values.
    expect(await speed({ reset: true })).toMatchObject({ speed: 1, reset: true });
  });

  it("speed 0 stops delta-based motion", async () => {
    await speed({ speed: 0 });
    const before = await inGame<number>(session, 'return scene.get_node("Player").position.x');
    await session.ok("simulate_action", { action: "move_right", duration_ms: 200 });
    expect(await inGame<number>(session, 'return scene.get_node("Player").position.x')).toBe(before);
    await speed({ reset: true });
  });

  it("refuses values out of range and empty calls", async () => {
    expect((await session.fail("set_game_speed", { speed: 101 })).code).toBe("invalid_params");
    expect((await session.fail("set_game_speed", { physics_ticks: 0 })).code).toBe("invalid_params");
    const none = await session.fail("set_game_speed", {});
    expect(none.code).toBe("invalid_params");
    expect(none.data?.current).toMatchObject({ speed: 1 });
    expect((await session.fail("set_game_speed", { reset: true, speed: 2 })).code).toBe("invalid_params");
    expect((await session.fail("set_game_speed", { paused: "yes" })).code).toBe("invalid_params");
  });
});
