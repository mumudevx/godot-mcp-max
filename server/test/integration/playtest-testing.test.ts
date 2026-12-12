import fs from "node:fs";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { ToolSession } from "../helpers/project-tools.js";
import { inGame } from "../helpers/input-tools.js";
import { bridgeState, playGame, trackGames } from "../helpers/runtime-tools.js";
import { PLAYTEST_ALLOWED_ERRORS, PLAYTEST_LEVEL, startPlaytestSession } from "../helpers/playtest-tools.js";

// assert_node_state, run_test_scenario, run_stress_test and get_test_report.

interface Check {
  property: string;
  expected: Record<string, unknown>;
  actual: unknown;
  passed: boolean;
  reason?: string;
  difference?: number;
}

interface Asserted {
  passed: boolean;
  node: string;
  found: boolean;
  checks: Check[];
  waited_ms: number;
}

interface Step {
  index: number;
  kind: string;
  ok: boolean;
  duration_ms: number;
  result?: Record<string, unknown>;
  failure?: { code: string; message: string; data?: Record<string, unknown> };
}

interface Scenario {
  name: string;
  passed: boolean;
  completed: boolean;
  steps: Step[];
  failed_step?: number;
  failure?: { code: string; message: string };
  errors: Array<{ message: string; file?: string; line?: number }>;
  screenshots: unknown[];
  scene: string;
  started_game: boolean;
  stopped_game: boolean;
  ended_by?: string;
  id: number;
}

interface Stress {
  passed: boolean;
  completed: boolean;
  frames: number;
  fps: { avg: number; min: number; p5: number };
  frame_ms: { avg: number; p50: number; p95: number; p99: number; max: number };
  memory: { start: number; end: number; peak: number };
  nodes: { start: number; end: number; peak: number };
  orphans: { start: number; end: number; peak: number };
  draw_calls: { avg: number; max: number };
  seed: number;
  spawned: number;
  spawned_removed: number;
  inputs: number;
  errors: unknown[];
  budget: { passed: boolean; violations: Array<{ budget: string; message: string }> };
}

interface Report {
  format: string;
  totals: { runs: number; passed: number; failed: number; scenarios: number; stress_tests: number; steps: number; failed_steps: number };
  runs?: Array<Record<string, unknown>>;
  report?: string;
  path?: string;
  cleared?: number;
}

let session: ToolSession;

beforeAll(async () => {
  session = await startPlaytestSession();
  expect((await session.fail("assert_node_state", { node: "Player", checks: [{ property: "jumps", equals: 0 }] })).code).toBe("game_not_running");
  await playGame(session, PLAYTEST_LEVEL);
  await session.ok("simulate_sequence", { steps: [{ wait_frames: 30 }] });
});

afterAll(async () => {
  if (session?.editor.running) {
    const state = await bridgeState(session);
    if (state.sessions.some((s) => s.breaked)) await session.ok("internal.debugger_continue");
    await session.raw("stop_scene");
  }
  await session?.stop(PLAYTEST_ALLOWED_ERRORS);
});

const assertState = (params: Record<string, unknown>): Promise<Asserted> => session.ok<Asserted>("assert_node_state", params);

describe("assert_node_state", () => {
  it("checks with every operator; a failure is a normal result with expected and actual", async () => {
    const passing = await assertState({
      node: "Player",
      checks: [
        { property: "jumps", equals: 0 },
        { property: "jumps", not_equals: 3 },
        { property: "position:x", greater: 100 },
        { property: "position:x", less: 300 },
        { property: "position:x", between: [150, 250] },
        { property: "position", approx: { value: [200, 556], tolerance: 2 } },
        { property: "name", matches: "^Play" },
        { property: "velocity", exists: true },
        { property: "no_such_thing", exists: false },
        { exists: true },
      ],
      in_group: "players",
      visible: true,
    });
    expect(passing.passed, JSON.stringify(passing.checks)).toBe(true);
    expect(passing.checks).toHaveLength(12);
    expect(passing.checks[5]?.difference).toBeLessThan(2);

    const failing = await assertState({
      node: "Player",
      checks: [
        { property: "jumps", equals: 2 },
        { property: "position:x", greater: 1000 },
        { property: "name", matches: "^Hero" },
        { property: "no_such_thing", equals: 1 },
      ],
      in_group: "enemies",
    });
    expect(failing.passed).toBe(false);
    expect(failing.checks.map((c) => c.passed)).toEqual([false, false, false, false, false]);
    expect(failing.checks[0]).toMatchObject({ property: "jumps", expected: { equals: 2 }, actual: 0 });
    expect(failing.checks[3]?.reason).toBeDefined();
    expect(failing.checks[4]).toMatchObject({ property: "(in_group)", actual: ["players"] });
  });

  it("a missing node fails every check except exists: false", async () => {
    const missing = await assertState({ node: "Ghost", checks: [{ property: "hp", equals: 1 }, { exists: false }] });
    expect(missing).toMatchObject({ passed: false, found: false });
    expect(missing.checks.map((c) => c.passed)).toEqual([false, true]);
    expect(missing.checks[0]?.reason).toContain("does not exist");
    expect((await assertState({ node: "Ghost", checks: [{ exists: false }] })).passed).toBe(true);
  });

  it("wait_ms retries until the checks pass", async () => {
    const before = Date.now();
    await inGame(session, 'scene.get_tree().create_timer(0.3).timeout.connect(func() -> void: scene.add_score(7))\nreturn true');
    const waited = await assertState({ node: ".", checks: [{ property: "score", equals: 7 }], wait_ms: 3000 });
    expect(waited.passed).toBe(true);
    // It waited for the 0.3 s timer. How much of the 0.3 s is left when the
    // assertion starts depends on the round trips before it (on a slow
    // machine most of it is gone), so the wait is checked from the test's
    // clock, which started before the timer.
    expect(waited.waited_ms).toBeGreaterThan(0);
    expect(Date.now() - before).toBeGreaterThanOrEqual(250);
    const timedOut = await assertState({ node: ".", checks: [{ property: "score", equals: 99 }], wait_ms: 200 });
    expect(timedOut.passed).toBe(false);
    expect(timedOut.waited_ms).toBeGreaterThanOrEqual(200);
  });

  it("refuses malformed checks", async () => {
    for (const checks of [
      [{ property: "jumps" }],
      [{ property: "jumps", equals: 1, less: 2 }],
      [{ property: "jumps", greater: "a" }],
      [{ property: "jumps", between: [1] }],
      [{ property: "jumps", approx: { value: 1 } }],
      [{ property: "name", matches: "(" }],
      [{ equals: 1 }],
    ]) {
      expect((await session.fail("assert_node_state", { node: "Player", checks })).code, JSON.stringify(checks)).toBe("invalid_params");
    }
    expect((await session.fail("assert_node_state", { node: "Player" })).code).toBe("invalid_params");
  });
});

describe("run_test_scenario", () => {
  it("runs a passing playtest in the running game and keeps it running", async () => {
    await playGame(session, PLAYTEST_LEVEL, { restart: true });
    const result = await session.ok<Scenario>("run_test_scenario", {
      name: "coin pickup",
      steps: [
        { wait_frames: 20 },
        { assert_text: "Score: 0" },
        { navigate: { node: "Player", target: "Coin", actions: { left: "move_left", right: "move_right" } } },
        { assert_node: { node: ".", checks: [{ property: "score", equals: 10 }] } },
        { assert_text: { text: "Score: 10", exact: true } },
        { key: "Space" },
        { wait_ms: 100 },
        { assert_node: { node: "Player", checks: [{ property: "jumps", equals: 1 }] } },
        { set: { node: "Player", property: "position:x", value: 400 } },
        { call: { node: ".", method: "add_score", args: [5] } },
        { assert_text: "Score: 15" },
        { speed: 2 },
        { wait_frames: 2 },
        { screenshot: "end" },
      ],
    });
    expect(result.passed, JSON.stringify(result.steps.filter((s) => !s.ok))).toBe(true);
    expect(result).toMatchObject({ name: "coin pickup", completed: true, started_game: false, stopped_game: false, errors: [] });
    expect(result.steps).toHaveLength(14);
    expect(result.steps[13]?.result).toMatchObject({ skipped: expect.stringContaining("headless") });
    expect(await inGame(session, "return Engine.time_scale")).toBe(1);
    expect((await bridgeState(session)).playing).toBe(true);
  });

  it("a failing assertion fails at the right step; stop_on_failure decides whether the rest runs", async () => {
    const steps = [{ wait_frames: 2 }, { assert_node: { node: ".", checks: [{ property: "score", equals: 999 }] } }, { wait_frames: 2 }];
    const stopped = await session.ok<Scenario>("run_test_scenario", { name: "wrong score", steps });
    expect(stopped).toMatchObject({ passed: false, completed: false, failed_step: 1 });
    expect(stopped.steps.map((s) => s.ok)).toEqual([true, false]);
    expect(stopped.failure?.code).toBe("assertion_failed");
    expect(stopped.failure?.message).toMatch(/^\/root\/Level\.score: expected equals 999, got \d+$/);
    const going = await session.ok<Scenario>("run_test_scenario", { name: "wrong score, all steps", steps, stop_on_failure: false });
    expect(going).toMatchObject({ passed: false, completed: true, failed_step: 1 });
    expect(going.steps.map((s) => s.ok)).toEqual([true, false, true]);
  });

  it("a script error during a step fails the scenario with the error, and the game keeps running", async () => {
    const result = await session.ok<Scenario>("run_test_scenario", {
      name: "explodes",
      steps: [{ call: { node: ".", method: "explode" } }, { wait_frames: 2 }],
      stop_on_failure: false,
    });
    expect(result).toMatchObject({ passed: false, failed_step: 0 });
    expect(result.steps[0]?.failure?.code).toBe("script_error");
    expect(result.errors[0]).toMatchObject({ file: "res://playtest_fixture/level.gd", line: 28 });
    expect(result.errors[0]?.message).toContain("Out of bounds get index '3'");
    const state = await bridgeState(session);
    expect(state.sessions.some((s) => s.breaked)).toBe(false);
    expect(state.playing).toBe(true);
  });

  it("starts the game itself (the main scene: the menu) and stops it afterwards", async () => {
    await session.ok("stop_scene");
    const result = await session.ok<Scenario>("run_test_scenario", {
      name: "from the menu",
      steps: [
        { assert_text: "Playtest Fixture" },
        { click_text: "Start Game" },
        { wait_for: { node: "/root/Level/Player", timeout_ms: 3000 } },
        { assert_text: "Score: 0" },
      ],
    });
    trackGames(session);
    expect(result.passed, JSON.stringify(result.steps.filter((s) => !s.ok))).toBe(true);
    expect(result).toMatchObject({ started_game: true, stopped_game: true, scene: "res://playtest_fixture/menu.tscn" });
    expect((await bridgeState(session)).playing).toBe(false);

    const scened = await session.ok<Scenario>("run_test_scenario", {
      name: "level scene",
      scene: PLAYTEST_LEVEL,
      stop_game_after: false,
      steps: [{ assert_text: "Score: 0" }],
    });
    trackGames(session);
    expect(scened).toMatchObject({ passed: true, started_game: true, stopped_game: false, scene: PLAYTEST_LEVEL });
    expect((await bridgeState(session)).playing).toBe(true);
  });

  it("checks every step before running any, and a game that exits ends the run with the steps so far", async () => {
    for (const steps of [[{ wait_frames: 1 }, { bogus: 1 }], [{ assert_node: { checks: [] } }], [{ click_text: 5 }], [{ speed: 500 }], [{ set: { node: "x" } }]]) {
      expect((await session.fail("run_test_scenario", { name: "bad", steps })).code, JSON.stringify(steps)).toBe("invalid_params");
    }
    expect((await session.fail("run_test_scenario", { steps: [{ wait_frames: 1 }] })).code).toBe("invalid_params");
    expect((await session.fail("run_test_scenario", { name: "none", steps: [] })).code).toBe("invalid_params");

    const running = session.ok<Scenario>("run_test_scenario", { name: "interrupted", steps: [{ wait_frames: 2 }, { wait_ms: 8000 }, { wait_frames: 2 }] });
    await new Promise((resolve) => setTimeout(resolve, 1500));
    await session.ok("stop_scene");
    const ended = await running;
    expect(ended).toMatchObject({ passed: false, completed: false, ended_by: "game_exited" });
    expect(ended.steps.map((s) => s.ok)).toEqual([true]);
    await playGame(session, PLAYTEST_LEVEL);
  });
});

describe("run_stress_test", () => {
  it("measures the game under random input and spawning, checks the budget and cleans up", async () => {
    await session.ok("simulate_sequence", { steps: [{ wait_frames: 10 }] });
    const result = await session.ok<Stress>("run_stress_test", {
      name: "crates",
      duration_ms: 1500,
      seed: 42,
      actions: { names: ["move_left", "move_right", "jump"], rate: 20 },
      spawn: { scene: "res://playtest_fixture/crate.tscn", count: 50, area: [100, 100, 900, 300] },
      budget: { fps_min: 1, nodes_max: 100000, orphans_max: 0 },
    });
    expect(result).toMatchObject({ completed: true, passed: true, seed: 42, spawned: 50, spawned_removed: 50, errors: [] });
    expect(result.frames).toBeGreaterThan(30);
    expect(result.inputs).toBeGreaterThanOrEqual(25);
    expect(result.frame_ms.p50).toBeLessThanOrEqual(result.frame_ms.p95);
    expect(result.frame_ms.p95).toBeLessThanOrEqual(result.frame_ms.max);
    expect(result.fps.avg).toBeGreaterThan(10);
    expect(result.nodes.peak).toBeGreaterThanOrEqual(result.nodes.start + 50 * 3);
    expect(result.draw_calls.max).toBe(0);
    expect(result.budget.violations).toEqual([]);
    expect(await inGame(session, 'return scene.get_tree().get_nodes_in_group("crates").size()')).toBe(0);
    expect(await inGame(session, 'return Input.is_action_pressed("move_left") or Input.is_action_pressed("move_right")')).toBe(false);

    const tight = await session.ok<Stress>("run_stress_test", { duration_ms: 300, budget: { nodes_max: 5, fps_min: 100000 } });
    expect(tight.passed).toBe(false);
    expect(tight.budget.violations.map((v) => v.budget).sort()).toEqual(["fps_min", "nodes_max"]);
  });

  it("refuses bad input", async () => {
    for (const params of [
      { duration_ms: 1 },
      { actions: { names: ["nope"] } },
      { actions: { keys: ["Spcae"] } },
      { spawn: { scene: "res://missing.tscn", count: 2 } },
      { spawn: { scene: "res://playtest_fixture/crate.tscn", count: 2, area: [1, 2, 3] } },
      { budget: { fast: 1 } },
    ]) {
      expect(["invalid_params", "not_found"], JSON.stringify(params)).toContain((await session.fail("run_stress_test", params)).code);
    }
  });
});

/** A small check that text is well-formed XML: balanced tags, quoted attributes, known entities. */
function expectWellFormedXml(xml: string): void {
  const body = xml.replace(/^<\?xml[^?]*\?>\s*/, "");
  const stack: string[] = [];
  const tag = /<(\/?)([A-Za-z_][\w.-]*)((?:\s+[A-Za-z_][\w.-]*="[^"<]*")*)\s*(\/?)>/g;
  let last = 0;
  for (let match = tag.exec(body); match; match = tag.exec(body)) {
    const between = body.slice(last, match.index);
    expect(between, "text between tags").not.toMatch(/[<>]/);
    expect(between.replace(/&(amp|lt|gt|quot|apos);/g, "")).not.toContain("&");
    last = match.index + match[0].length;
    const [, closing, name, , selfClosing] = match;
    if (closing) expect(stack.pop(), `closing ${name}`).toBe(name);
    else if (!selfClosing) stack.push(name as string);
  }
  expect(body.slice(last).trim()).toBe("");
  expect(stack).toEqual([]);
}

describe("get_test_report", () => {
  it("reports the runs of this editor session as JSON, Markdown and JUnit XML", async () => {
    const json = await session.ok<Report>("get_test_report");
    expect(json.format).toBe("json");
    expect(json.totals.runs).toBeGreaterThanOrEqual(8);
    expect(json.totals.scenarios).toBeGreaterThanOrEqual(6);
    expect(json.totals.stress_tests).toBe(2);
    expect(json.totals.failed).toBeGreaterThanOrEqual(4);
    expect(json.runs?.map((r) => r.name)).toEqual(expect.arrayContaining(["coin pickup", "wrong score", "explodes", "crates"]));

    const last = await session.ok<Report>("get_test_report", { last: 2 });
    expect(last.runs).toHaveLength(2);

    const markdown = await session.ok<Report>("get_test_report", { format: "markdown", save_path: "res://reports/report.md" });
    expect(markdown.report).toContain("# Test report");
    expect(markdown.report).toContain("## PASS Scenario: coin pickup");
    expect(markdown.report).toContain("## FAIL Scenario: wrong score");
    expect(markdown.report).toContain("/root/Level.score: expected equals 999");
    expect(markdown.report).toContain("Out of bounds get index");
    expect(fs.readFileSync(path.join(session.projectDir, "reports", "report.md"), "utf8")).toBe(markdown.report);

    const junit = await session.ok<Report>("get_test_report", { format: "junit", save_path: "user://report.xml" });
    expect(junit.path).toBe("user://report.xml");
    const xml = junit.report as string;
    expectWellFormedXml(xml);
    expect(xml).toMatch(/<testsuites name="godot-mcp-max" tests="\d+" failures="\d+"/);
    expect(xml).toContain('<testsuite name="scenario: coin pickup" tests="14" failures="0"');
    expect(xml).toContain('<failure type="assertion_failed" message="/root/Level.score: expected equals 999');
    expect(xml).toContain('<failure type="script_error"');
    expect(xml).toContain('<testsuite name="stress: crates" tests="1" failures="0"');

    for (const bad of [{ format: "html" }, { format: "junit", save_path: "res://r.json" }, { save_path: "res://../r.json" }]) {
      expect((await session.fail("get_test_report", bad)).code).toBe("invalid_params");
    }
    const cleared = await session.ok<Report>("get_test_report", { clear: true, last: 1 });
    expect(cleared.cleared).toBe(json.totals.runs);
    const empty = await session.ok<Report>("get_test_report", { format: "markdown" });
    expect(empty.totals.runs).toBe(0);
    expect(empty.report).toContain("No scenarios or stress tests have run");
    expectWellFormedXml((await session.ok<Report>("get_test_report", { format: "junit" })).report as string);
  });
});
