import fs from "node:fs";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { EditorClient } from "../../src/bridge/editor-client.js";
import type { ServerConfig } from "../../src/config.js";
import type { ToolContext } from "../../src/tools/manifest.js";
import { RichResult } from "../../src/tools/results.js";
import { runTestScenario } from "../../src/tools/testing.js";
import { WINDOWED } from "../helpers/pixel-tools.js";
import type { ToolSession } from "../helpers/project-tools.js";
import { trackGames } from "../helpers/runtime-tools.js";
import { PLAYTEST_ALLOWED_ERRORS, startPlaytestSession } from "../helpers/playtest-tools.js";

// The M5 acceptance scenario: a scripted playtest starts the game from the
// menu with click_button_by_text, drives the character with simulated input
// to a pickup, asserts the node state and the score text on screen, and
// produces a report with every step passed; a second run with a wrong
// assertion fails at the right step with the right message. Headless here;
// the windowed variant (with screenshots) runs only with
// GODOT_MCP_MAX_WINDOWED_TESTS=1.

interface Step {
  index: number;
  kind: string;
  ok: boolean;
  failure?: { code: string; message: string };
  result?: Record<string, unknown>;
  screenshot?: string;
}

interface Scenario {
  name: string;
  passed: boolean;
  completed: boolean;
  steps: Step[];
  failed_step?: number;
  failure?: { code: string; message: string };
  errors: unknown[];
  screenshots: Array<{ path: string; absolute_path?: string; width: number; height: number }>;
  started_game: boolean;
  stopped_game: boolean;
}

interface Report {
  totals: { runs: number; passed: number; failed: number; steps: number; failed_steps: number };
  report?: string;
  runs?: Array<{ name: string; passed: boolean; steps: Step[] }>;
}

function playtest(withScreenshot: boolean, scoreExpected: number): Record<string, unknown> {
  return {
    name: scoreExpected === 10 ? "menu to first coin" : "menu to first coin (wrong score)",
    steps: [
      { assert_text: "Playtest Fixture" },
      { click_text: "Start Game" },
      { wait_for: { node: "/root/Level/Player", timeout_ms: 5000 } },
      { wait_frames: 20 },
      { navigate: { node: "Player", target: "Coin", actions: { left: "move_left", right: "move_right" }, timeout_ms: 8000 } },
      { assert_node: { node: ".", checks: [{ property: "score", equals: scoreExpected }] } },
      { assert_text: { text: `Score: ${scoreExpected}`, exact: true } },
      ...(withScreenshot ? [{ screenshot: "at the coin" }] : []),
    ],
  };
}

async function acceptance(session: ToolSession, windowed: boolean): Promise<{ passed: Scenario; failed: Scenario; report: Report }> {
  const passed = await session.ok<Scenario>("run_test_scenario", playtest(windowed, 10));
  trackGames(session);
  expect(passed.passed, JSON.stringify(passed.steps.filter((s) => !s.ok))).toBe(true);
  expect(passed).toMatchObject({ completed: true, started_game: true, stopped_game: true, errors: [] });
  const walk = passed.steps.find((s) => s.kind === "navigate")?.result as { arrived: boolean; method: string; released: string[] };
  expect(walk).toMatchObject({ arrived: true, method: "direct_input", released: ["action move_right"] });
  const click = passed.steps.find((s) => s.kind === "click_text")?.result as { pressed_emitted: boolean };
  expect(click.pressed_emitted).toBe(true);

  const failed = await session.ok<Scenario>("run_test_scenario", { ...playtest(false, 20), screenshot_on_failure: windowed });
  trackGames(session);
  expect(failed).toMatchObject({ passed: false, completed: false, failed_step: 5, stopped_game: true });
  expect(failed.failure).toEqual({ code: "assertion_failed", message: "/root/Level.score: expected equals 20, got 10" });
  expect(failed.steps.map((s) => s.ok)).toEqual([true, true, true, true, true, false]);

  const report = await session.ok<Report>("get_test_report", { format: "markdown", save_path: "res://reports/m5.md" });
  expect(report.totals).toMatchObject({ runs: 2, passed: 1, failed: 1, failed_steps: 1 });
  expect(report.report).toContain("## PASS Scenario: menu to first coin");
  expect(report.report).toContain("## FAIL Scenario: menu to first coin (wrong score)");
  expect(report.report).toContain("Failure at step 5: /root/Level.score: expected equals 20, got 10");
  expect(fs.existsSync(path.join(session.projectDir, "reports", "m5.md"))).toBe(true);
  return { passed, failed, report };
}

describe("M5 acceptance, headless", () => {
  let session: ToolSession;

  beforeAll(async () => {
    session = await startPlaytestSession();
  });

  afterAll(async () => {
    if (session?.editor.running) await session.raw("stop_scene");
    await session?.stop(PLAYTEST_ALLOWED_ERRORS);
  });

  it("a scripted playtest from the menu to the first coin passes, and a wrong assertion fails at its step", async () => {
    const { passed } = await acceptance(session, false);
    expect(passed.screenshots).toEqual([]);
    const junit = await session.ok<{ report: string }>("get_test_report", { format: "junit" });
    expect(junit.report).toContain('failures="1"');
  });
});

describe.skipIf(!WINDOWED)("M5 acceptance, windowed game with screenshots", () => {
  let session: ToolSession;
  let client: EditorClient;
  let ctx: ToolContext;

  beforeAll(async () => {
    session = await startPlaytestSession({ headlessGame: false });
    client = new EditorClient({ locateProject: () => session.projectDir });
    ctx = { editor: client, config: {} as ServerConfig };
  });

  afterAll(async () => {
    client?.close();
    if (session?.editor.running) await session.raw("stop_scene");
    await session?.stop(PLAYTEST_ALLOWED_ERRORS);
  });

  it("the same playtest in a window takes a screenshot at the coin and one of the failed step", async () => {
    const { passed, failed } = await acceptance(session, true);
    expect(passed.screenshots).toHaveLength(1);
    const shot = passed.screenshots[0] as Scenario["screenshots"][number];
    expect(shot.width).toBeGreaterThan(100);
    expect(fs.readFileSync(shot.absolute_path as string).subarray(1, 4).toString()).toBe("PNG");
    expect(failed.screenshots).toHaveLength(1);
    expect(failed.steps[5]?.screenshot).toMatch(/^res:\/\/\.godot\/mcp_max\/captures\/scenarios\/.*failure_step_5.*\.png$/);

    // Through the server tool the screenshots come back as images.
    const rich = (await runTestScenario.handler(
      { ...playtest(true, 10), name: "with images", stop_on_failure: true, timeout_ms: 60_000 } as never,
      ctx,
    )) as RichResult;
    trackGames(session);
    expect(rich).toBeInstanceOf(RichResult);
    expect(rich.images).toHaveLength(1);
    expect((rich.structured.screenshots as Array<Record<string, unknown>>)[0]?.absolute_path).toBeUndefined();
  });
});
