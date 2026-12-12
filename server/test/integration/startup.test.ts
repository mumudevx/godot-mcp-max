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

it("a scene opened while the first scan runs stays the current scene after the scan", async () => {
  await session.ok("open_scene", { path: LEVEL });
  // Many new files make the next editor's first scan take seconds. How many
  // depends on the machine: on a fast file system (Linux CI runners) 6000
  // files were scanned before the restarted editor answered. So the project
  // grows until the first call after a restart finds the scan still running.
  let dirs = 0;
  let scanning = false;
  for (const total of [40, 160, 480]) {
    for (; dirs < total; dirs++) {
      const dir = path.join(session.projectDir, "bulk", `d${dirs}`);
      fs.mkdirSync(dir, { recursive: true });
      for (let i = 0; i < 150; i++) fs.writeFileSync(path.join(dir, `f${i}.gd`), `extends Node\nvar x${i}: int = ${i}\n`);
    }
    await session.restart(NODE_ERRORS);
    const probe = await session.ok<{ returned: boolean }>("execute_editor_script", {
      code: "return EditorInterface.get_resource_filesystem().is_scanning()",
    });
    scanning = probe.returned;
    if (scanning) break;
  }
  expect(scanning, `the first scan must still run, or this test proves nothing (tried up to ${dirs * 150} files)`).toBe(true);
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
}, 300_000);
