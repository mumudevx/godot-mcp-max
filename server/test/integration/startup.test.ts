import fs from "node:fs";
import path from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { afterAll, beforeAll, expect, it } from "vitest";
import { LEVEL, NODES, NODE_ERRORS, startNodeSession } from "../helpers/node-tools.js";
import type { ToolSession } from "../helpers/project-tools.js";

// Right after an editor starts, its first file system scan runs while the
// plugin already answers. When the scan ends, the editor restores the scenes
// of the last session (or opens the main scene) and makes one of them
// current. A scene opened before that was pushed aside, so a tool call
// right after an editor start could work on another scene than the one it
// had just opened (the cause of a rare failure in node-structure.test.ts).
// Tools that open or target a scene now wait for the first scan.

let session: ToolSession;

beforeAll(async () => {
  session = await startNodeSession();
});

afterAll(async () => {
  await session?.stop(NODE_ERRORS);
});

interface SceneState {
  current: string | null;
  tabs: Array<{ path: string }>;
}

it("a scene opened while the first scan runs stays the current scene after the scan", async (ctx) => {
  await session.ok("open_scene", { path: LEVEL });
  // Many new files make the next editor's first scan take a while. Godot
  // offers no way to hold the scan open (it refuses to read anything but
  // regular files, so a named pipe does not work), so how many files it
  // takes depends on the file system: on Linux CI runners 6000 files were
  // scanned before the restarted editor answered. So the project grows until
  // the first call after a restart finds the scan still running, and the
  // test is skipped, saying so, when that does not happen within the time
  // budget. The files are small resources, not scripts: thousands of new
  // scripts kept the editor busy on its main thread for over a minute at the
  // end of the scan (every class is parsed there), so it did not answer.
  const budget = Date.now() + 150_000;
  let dirs = 0;
  let scanning = false;
  for (const total of [40, 160, 480]) {
    if (Date.now() > budget) break;
    for (; dirs < total; dirs++) {
      const dir = path.join(session.projectDir, "bulk", `d${dirs}`);
      fs.mkdirSync(dir, { recursive: true });
      for (let i = 0; i < 150; i++) fs.writeFileSync(path.join(dir, `r${i}.tres`), '[gd_resource type="Resource" format=3]\n\n[resource]\n');
    }
    await session.restart(NODE_ERRORS);
    const probe = await session.ok<{ returned: boolean }>("execute_editor_script", {
      code: "return EditorInterface.get_resource_filesystem().is_scanning()",
    });
    scanning = probe.returned;
    if (scanning) break;
  }
  if (!scanning) {
    ctx.skip(`the editor's first scan of ${dirs * 150} new files ended before the editor answered, so a scene could not be opened during it`);
    return;
  }
  // open_scene waits up to 20 s for the first scan and then refuses with
  // editor_busy; on a loaded machine this scan takes longer, so ask again.
  type Reply = { ok: boolean; result?: unknown; error?: { code: string } };
  let opened = (await session.raw("open_scene", { path: NODES })) as Reply;
  while (!opened.ok && opened.error?.code === "editor_busy") opened = (await session.raw("open_scene", { path: NODES })) as Reply;
  expect(opened.ok, JSON.stringify(opened)).toBe(true);
  expect((opened.result as { path: string }).path).toBe(NODES);
  const idle = await session.ok<{ returned: boolean }>("execute_editor_script", {
    code: "return EditorInterface.get_resource_filesystem().is_scanning()",
  });
  expect(idle.returned, "open_scene returns after the first scan").toBe(false);
  // Watch for a while: nothing pushes the scene aside.
  const deadline = Date.now() + 1500;
  while (Date.now() < deadline) {
    const state = await session.ok<SceneState>("internal.scene_state");
    expect(state.current).toBe(NODES);
    await sleep(100);
  }
  const state = await session.ok<SceneState>("internal.scene_state");
  expect(state.tabs.map((t) => t.path)).toContain(NODES);
}, 420_000);
