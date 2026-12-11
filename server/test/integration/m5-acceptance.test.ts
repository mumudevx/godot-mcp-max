import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { acceptance } from "../helpers/m5-scenario.js";
import type { ToolSession } from "../helpers/project-tools.js";
import { PLAYTEST_ALLOWED_ERRORS, startPlaytestSession } from "../helpers/playtest-tools.js";

// The M5 acceptance scenario: a scripted playtest starts the game from the
// menu with click_button_by_text, drives the character with simulated input
// to a pickup, asserts the node state and the score text on screen, and
// produces a report with every step passed; a second run with a wrong
// assertion fails at the right step with the right message. Headless here;
// the windowed variant (with screenshots) is windowed/m5-acceptance.test.ts.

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
