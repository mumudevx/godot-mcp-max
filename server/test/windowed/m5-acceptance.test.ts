import fs from "node:fs";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { EditorClient } from "../../src/bridge/editor-client.js";
import type { ServerConfig } from "../../src/config.js";
import type { ToolContext } from "../../src/tools/manifest.js";
import { RichResult } from "../../src/tools/results.js";
import { runTestScenario } from "../../src/tools/testing.js";
import { acceptance, playtest, type Scenario } from "../helpers/m5-scenario.js";
import type { ToolSession } from "../helpers/project-tools.js";
import { trackGames } from "../helpers/runtime-tools.js";
import { PLAYTEST_ALLOWED_ERRORS, startPlaytestSession } from "../helpers/playtest-tools.js";
import { WINDOWED } from "../helpers/windowed.js";

// The M5 acceptance scenario in a windowed game, with screenshots (see
// integration/m5-acceptance.test.ts for the headless run).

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
