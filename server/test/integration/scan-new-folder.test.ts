import fs from "node:fs";
import path from "node:path";
import { afterAll, beforeAll, expect, it } from "vitest";
import { solidPng } from "../helpers/asset-files.js";
import type { ToolSession } from "../helpers/project-tools.js";
import { res, startResourceSession } from "../helpers/resource-tools.js";

// Files written into a new folder reach the editor's index through a scan.
// scan() does nothing while another scan runs, and a scan that started
// before the folder existed can pass it. Right after an editor starts, its
// first scan runs, so a shader created then had no UID (seen on Linux with
// Godot 4.5), and wait_for_import waited for a copied-in PNG until its
// timeout (seen on macOS with Godot 4.6).

let session: ToolSession;

/** Many new files make the editor's next first scan take a while. */
function addBulk(projectDir: string, from: number): void {
  for (let d = from; d < from + 60; d++) {
    const sub = path.join(projectDir, "bulk", `d${d}`);
    fs.mkdirSync(sub, { recursive: true });
    for (let i = 0; i < 150; i++) fs.writeFileSync(path.join(sub, `f${i}.gd`), `extends Node\nvar x${i}: int = ${i}\n`);
  }
}

beforeAll(async () => {
  session = await startResourceSession({ mutate: (dir) => addBulk(dir, 0) });
});

afterAll(async () => {
  await session?.stop();
});

it("a file created in a new folder while the first scan runs gets a UID", async () => {
  const created = await session.ok<{ uid: unknown }>("create_shader", { path: res("new_folder/a.gdshader"), shader_type: "spatial", template: "blank" });
  expect(created.uid).toMatch(/^uid:\/\//);
  const known = await session.ok<{ returned: string }>("execute_editor_script", {
    code: `return EditorInterface.get_resource_filesystem().get_file_type("${res("new_folder/a.gdshader")}")`,
  });
  expect(known.returned).toBe("Shader");
});

it("wait_for_import sees a file copied into a new folder while the first scan runs", async () => {
  addBulk(session.projectDir, 60);
  await session.restart();
  const file = path.join(session.projectDir, "copied_in", "red.png");
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, solidPng(4, 4, [255, 0, 0]));
  const scanning = await session.ok<{ returned: boolean }>("execute_editor_script", {
    code: "return EditorInterface.get_resource_filesystem().is_scanning()",
  });
  // The first scan of a loaded machine takes long; before the fix, the wait
  // ended only at its timeout whatever it was.
  const waited = await session.ok<{ done: boolean; files: Array<{ state: string }>; waited_ms: number }>("wait_for_import", {
    paths: ["res://copied_in/red.png"],
    timeout_ms: 150_000,
  });
  expect(waited, `the first scan was ${scanning.returned ? "" : "no longer "}running`).toMatchObject({ done: true, files: [{ state: "imported" }] });
  expect(waited.waited_ms).toBeLessThan(150_000);
}, 240_000);
