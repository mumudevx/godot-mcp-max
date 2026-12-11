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
  // Many new files make the next editor's first scan take seconds.
  for (let d = 0; d < 40; d++) {
    const dir = path.join(session.projectDir, "bulk", `d${d}`);
    fs.mkdirSync(dir, { recursive: true });
    for (let i = 0; i < 150; i++) fs.writeFileSync(path.join(dir, `f${i}.gd`), `extends Node\nvar x${i}: int = ${i}\n`);
  }
  await session.restart(NODE_ERRORS);
  const scanning = await session.ok<{ returned: boolean }>("execute_editor_script", {
    code: "return EditorInterface.get_resource_filesystem().is_scanning()",
  });
  expect(scanning.returned, "the first scan must still run, or this test proves nothing").toBe(true);
  const opened = await session.ok<{ path: string }>("open_scene", { path: NODES });
  expect(opened.path).toBe(NODES);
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
});
