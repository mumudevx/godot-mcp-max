import { execFileSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { afterAll, describe, expect, it } from "vitest";
import { EditorClient } from "../../src/bridge/editor-client.js";
import { expectNoUnexpectedErrors } from "../helpers/editor-logs.js";
import { assertNoEditorsLeft, createTestProject, GODOT_BIN, godotEnv, startEditor, type GodotEditor } from "../helpers/godot.js";

/** Version of the Godot binary under test, from `godot --version` (e.g. 4.7.2.stable.official.ed1daf0bf). */
function binaryVersion(): { string: string; major: number; minor: number; patch: number; status: string } {
  const text = execFileSync(GODOT_BIN, ["--version"], { encoding: "utf8", env: godotEnv() }).trim().split("\n").pop() as string;
  const [major, minor, third, fourth] = text.split(".");
  const hasPatch = /^\d+$/.test(third ?? "");
  const patch = hasPatch ? Number(third) : 0;
  const status = (hasPatch ? fourth : third) as string;
  return { string: `${major}.${minor}.${patch}-${status}`, major: Number(major), minor: Number(minor), patch, status };
}

function expected(projectDir: string): Record<string, unknown> {
  return {
    name: "MCP Max Fixture",
    description: "Fixture project for godot-mcp-max tests.",
    version: "1.2.3",
    project_path: projectDir,
    godot_version: binaryVersion(),
    main_scene: "res://main.tscn",
    main_scene_uid: "uid://b8mcpmaxmain1",
    features: ["4.7", "Forward Plus"],
    rendering_method: "forward_plus",
    viewport: { width: 1280, height: 720, stretch_mode: "canvas_items", stretch_aspect: "expand" },
    autoloads: [
      { name: "Game", path: "res://game.gd", singleton: true },
      { name: "Settings", path: "res://settings.gd", singleton: false },
    ],
    enabled_plugins: ["res://addons/godot_mcp_max/plugin.cfg"],
    headless: true,
  };
}

const editors: GodotEditor[] = [];

afterAll(async () => {
  for (const editor of editors) await editor.stop();
  assertNoEditorsLeft();
});

async function projectInfo(mutate?: (dir: string) => void): Promise<{ info: unknown; editor: GodotEditor }> {
  const editor = await startEditor(mutate ? { projectDir: await createTestProject({ mutate }), removeProjectOnStop: true } : {});
  editors.push(editor);
  const client = new EditorClient({ locateProject: () => editor.projectDir });
  try {
    const info = await client.call("get_project_info");
    await expectNoUnexpectedErrors(editor.endpoint!);
    return { info, editor };
  } finally {
    client.close();
  }
}

function rewriteMainScene(dir: string, line: string | null): void {
  const file = path.join(dir, "project.godot");
  const text = fs.readFileSync(file, "utf8");
  const replaced = text.replace(/^run\/main_scene=.*\n/m, line === null ? "" : `${line}\n`);
  if (replaced === text) throw new Error("fixture has no run/main_scene line");
  fs.writeFileSync(file, replaced);
}

describe("get_project_info", () => {
  it("matches the fixture exactly (uid:// main scene, two autoloads)", async () => {
    const { info, editor } = await projectInfo();
    expect(info).toEqual(expected(editor.projectDir));
  });

  it("returns a res:// main scene as is, with main_scene_uid null", async () => {
    const { info, editor } = await projectInfo((dir) => rewriteMainScene(dir, 'run/main_scene="res://main.tscn"'));
    expect(info).toEqual({ ...expected(editor.projectDir), main_scene: "res://main.tscn", main_scene_uid: null });
  });

  it("returns null when no main scene is set", async () => {
    const { info, editor } = await projectInfo((dir) => rewriteMainScene(dir, null));
    expect(info).toEqual({ ...expected(editor.projectDir), main_scene: null, main_scene_uid: null });
  });
});
