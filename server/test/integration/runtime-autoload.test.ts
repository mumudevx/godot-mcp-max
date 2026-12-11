import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { createTestProject, removeTestProject, runGodot, startEditor } from "../helpers/godot.js";
import { TEMP_PREFIX } from "../helpers/paths.js";
import { ToolSession } from "../helpers/project-tools.js";
import { addRuntimeFixture, BRIDGE_LINE, BRIDGE_LINE_PATTERN, bridgeLines, playGame, RUNTIME_ALLOWED_ERRORS } from "../helpers/runtime-tools.js";

// The bridge autoload entry in project.godot across the plugin's life
// (spec section 2.2): disable and enable, reload_plugin, editor restart, an
// editor crash, and a project opened without the addon folder. Every case
// checks the file on disk.

let session: ToolSession;
let scratch: string;

// Playing a scene after the plugin was disabled and enabled again makes the
// headless editor log this (dummy renderer, also without the bridge: seen
// with reload_plugin on the M2 code), so it is allowed here.
const ALLOWED: RegExp[] = [...RUNTIME_ALLOWED_ERRORS, /^Parameter "t" is null\.$/];

beforeAll(async () => {
  scratch = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), TEMP_PREFIX)));
  // Starts like a project whose owner enabled the plugin long ago, before
  // the bridge existed: the plugin is enabled, the autoload is missing.
  session = await ToolSession.start((dir) => addRuntimeFixture(dir, { bridge: false }));
});

afterAll(async () => {
  try {
    if (session?.editor.running) await session.ok("stop_scene");
    await session?.stop(ALLOWED);
  } finally {
    if (scratch) fs.rmSync(scratch, { recursive: true, force: true });
  }
});

/**
 * Disables and enables the plugin from a helper node outside it (as the
 * Plugins tab does), recording project.godot while it is disabled. The
 * plugin restarts, so the session reconnects.
 */
async function toggleThePlugin(): Promise<{ disabled: string; enabled: string; enabledAfter: boolean }> {
  const out = path.join(scratch, `toggle_${Date.now()}.json`);
  const before = session.editor.endpoint?.token as string;
  const source = [
    "@tool",
    "extends Node",
    "var out_path: String = \"\"",
    "func _ready() -> void:",
    "\t_run()",
    "func _run() -> void:",
    "\tawait get_tree().process_frame",
    "\tEditorInterface.set_plugin_enabled(\"godot_mcp_max\", false)",
    "\tawait get_tree().create_timer(0.5).timeout",
    "\tvar disabled: String = FileAccess.get_file_as_string(\"res://project.godot\")",
    "\tEditorInterface.set_plugin_enabled(\"godot_mcp_max\", true)",
    "\tawait get_tree().create_timer(0.5).timeout",
    "\tvar enabled: String = FileAccess.get_file_as_string(\"res://project.godot\")",
    "\tvar file: FileAccess = FileAccess.open(out_path, FileAccess.WRITE)",
    "\tfile.store_string(JSON.stringify({\"disabled\": disabled, \"enabled\": enabled, \"enabled_after\": EditorInterface.is_plugin_enabled(\"godot_mcp_max\")}))",
    "\tfile.close()",
    "\tqueue_free()",
  ].join("\n");
  await session.ok("execute_editor_script", {
    code: [
      "var helper_script: GDScript = GDScript.new()",
      `helper_script.source_code = ${JSON.stringify(source)}`,
      "helper_script.reload()",
      "var helper: Node = helper_script.new()",
      `helper.set("out_path", ${JSON.stringify(out)})`,
      "EditorInterface.get_base_control().add_child.call_deferred(helper)",
    ].join("\n"),
  });
  await session.reconnect(before);
  const deadline = Date.now() + 15_000;
  while (!fs.existsSync(out) && Date.now() < deadline) await new Promise((r) => setTimeout(r, 100));
  const report = JSON.parse(fs.readFileSync(out, "utf8")) as { disabled: string; enabled: string; enabled_after: boolean };
  return { disabled: report.disabled, enabled: report.enabled, enabledAfter: report.enabled_after };
}

/** Waits until the endpoint file names a process other than oldPid. */
async function newEditorPid(oldPid: number, timeoutMs = 60_000): Promise<number> {
  const file = path.join(session.projectDir, ".godot", "mcp_max", "endpoint.json");
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    try {
      const pid = (JSON.parse(fs.readFileSync(file, "utf8")) as { pid: number }).pid;
      if (pid !== oldPid) return pid;
    } catch {
      // Between editors there is no endpoint file.
    }
    await new Promise((resolve) => setTimeout(resolve, 100));
  }
  throw new Error(`No new editor process after ${timeoutMs} ms. Output:\n${session.editor.output}`);
}

const linesIn = (text: string): string[] => text.split("\n").filter((line) => line.startsWith("GodotMcpMaxBridge="));

/** Exactly one bridge line, in the form the plugin writes. */
function expectOneEntry(lines: string[]): void {
  expect(lines).toHaveLength(1);
  expect(lines[0]).toMatch(BRIDGE_LINE_PATTERN);
}

describe("bridge autoload entry", () => {
  it("is not added on an ordinary editor start, so a project that never enabled the plugin is not rewritten", () => {
    expect(bridgeLines(session.projectDir)).toEqual([]);
  });

  it("a running game without the entry gets game_not_running with a hint to reload the plugin", async () => {
    await playGame(session);
    const error = await session.fail("get_game_scene_tree");
    expect(error.code).toBe("game_not_running");
    expect(error.message).toMatch(/GodotMcpMaxBridge/);
    expect(error.hint).toMatch(/reload_plugin/);
    expect(error.data).toEqual({ session_active: true, bridge: false });
    await session.ok("stop_scene");
  });

  it("reload_plugin adds a missing entry without an undo step, so a restart right after asks nothing", async () => {
    const before = session.editor.endpoint?.token as string;
    await session.ok("reload_plugin");
    await session.reconnect(before);
    expect(bridgeLines(session.projectDir)).toEqual([BRIDGE_LINE]);
    // The plugin list is saved with the plugin still enabled.
    expect(session.projectFile()).toMatch(/\[editor_plugins\]\n\nenabled=PackedStringArray\([^)]*godot_mcp_max\/plugin\.cfg/);
    expect(await session.ok("get_unsaved_state")).toMatchObject({ any_unsaved: false });
    const restarted = await session.ok<{ restarting: boolean; old_pid: number }>("reload_project", { restart: true });
    expect(restarted.restarting).toBe(true);
    await session.followRestart(await newEditorPid(restarted.old_pid));
    expect(bridgeLines(session.projectDir)).toEqual([BRIDGE_LINE]);
    await playGame(session);
    expect((await session.ok<{ current_scene: string }>("get_game_scene_tree", { max_depth: 1 })).current_scene).toBe("/root/Main");
    await session.ok("stop_scene");
  });

  it("is removed when the plugin is disabled and added when it is enabled, once", async () => {
    const report = await toggleThePlugin();
    expect(linesIn(report.disabled)).toEqual([]);
    expectOneEntry(linesIn(report.enabled));
    expect(report.enabledAfter).toBe(true);
    expect(bridgeLines(session.projectDir)).toEqual(linesIn(report.enabled));
    // The other autoloads are untouched.
    expect(session.projectFile()).toContain('RuntimeState="*res://runtime_fixture/runtime_state.gd"');
    expect(session.projectFile()).toContain('Game="*res://game.gd"');
  });

  it("toggling again keeps exactly one entry", async () => {
    const report = await toggleThePlugin();
    expectOneEntry(linesIn(report.enabled));
    expectOneEntry(bridgeLines(session.projectDir));
  });

  it("survives reload_plugin with exactly one entry, and the game talks to the bridge", async () => {
    const before = session.editor.endpoint?.token as string;
    await session.ok("reload_plugin");
    await session.reconnect(before);
    expectOneEntry(bridgeLines(session.projectDir));
    await playGame(session);
    expect((await session.ok<{ current_scene: string }>("get_game_scene_tree", { max_depth: 1 })).current_scene).toBe("/root/Main");
    await session.ok("stop_scene");
  });

  it("survives an editor restart with exactly one entry", async () => {
    await session.restart(ALLOWED);
    expectOneEntry(bridgeLines(session.projectDir));
  });

  it("an entry left by a crashed editor is not doubled", async () => {
    await session.editor.crash();
    expectOneEntry(bridgeLines(session.projectDir));
    session.editor = await startEditor({ projectDir: session.projectDir, removeProjectOnStop: true });
    session.client = await (await import("../helpers/raw-client.js")).RawClient.authenticated(
      session.editor.endpoint?.port as number,
      session.editor.endpoint?.token as string,
    );
    expectOneEntry(bridgeLines(session.projectDir));
    await playGame(session);
    expect((await session.ok<{ current_scene: string }>("get_game_scene_tree", { max_depth: 1 })).current_scene).toBe("/root/Main");
    await session.ok("stop_scene");
  });
});

describe("a project opened without the addon folder", () => {
  it("keeps the entry; a game started directly then reports the missing autoload script and runs on", async () => {
    const dir = await createTestProject({
      mutate: (d) => {
        addRuntimeFixture(d);
        fs.rmSync(path.join(d, "addons", "godot_mcp_max"), { recursive: true, force: true });
        const file = path.join(d, "project.godot");
        fs.writeFileSync(file, fs.readFileSync(file, "utf8").replace('run/main_scene="uid://b8mcpmaxmain1"', 'run/main_scene="res://runtime_fixture/probe.tscn"'));
      },
    });
    try {
      const editor = await startEditor({ projectDir: dir, waitForEndpoint: false });
      try {
        await editor.waitForOutput(/Godot Engine/);
        await new Promise((r) => setTimeout(r, 4000));
        expect(editor.running).toBe(true);
      } finally {
        await editor.stop({ keepProject: true });
      }
      expect(bridgeLines(dir)).toEqual([BRIDGE_LINE]);
      const game = await runGodot(["--headless", "--path", dir], { projectDir: dir, timeoutMs: 60_000 });
      expect(game.output).toMatch(/godot_mcp_max\/runtime\/game_bridge\.gd/);
      expect(game.output).toContain("BRIDGE_REPORT");
      const report = JSON.parse(/BRIDGE_REPORT (.*)/.exec(game.output)?.[1] ?? "{}") as Record<string, unknown>;
      expect(report.bridge_exists).toBe(false);
    } finally {
      removeTestProject(dir);
    }
  });
});
