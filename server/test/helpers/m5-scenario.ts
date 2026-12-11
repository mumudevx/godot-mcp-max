import fs from "node:fs";
import path from "node:path";
import { expect } from "vitest";
import type { ToolSession } from "./project-tools.js";
import { trackGames } from "./runtime-tools.js";

/**
 * The M5 acceptance scenario, shared by the headless file
 * (integration/m5-acceptance) and the windowed one (windowed/m5-acceptance).
 */

export interface Step {
  index: number;
  kind: string;
  ok: boolean;
  failure?: { code: string; message: string };
  result?: Record<string, unknown>;
  screenshot?: string;
}

export interface Scenario {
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

export interface Report {
  totals: { runs: number; passed: number; failed: number; steps: number; failed_steps: number };
  report?: string;
  runs?: Array<{ name: string; passed: boolean; steps: Step[] }>;
}

export function playtest(withScreenshot: boolean, scoreExpected: number): Record<string, unknown> {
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

export async function acceptance(session: ToolSession, windowed: boolean): Promise<{ passed: Scenario; failed: Scenario; report: Report }> {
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
