import fs from "node:fs";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { createTestProject, removeTestProject, runGodot } from "../helpers/godot.js";
import type { ToolSession } from "../helpers/project-tools.js";
import { addRuntimeFixture, bridgeState, playGame, RUNTIME_ALLOWED_ERRORS, startRuntimeSession } from "../helpers/runtime-tools.js";

// Two games at once (Debug > Run Multiple Instances) and the bridge in a game
// started without the editor's debugger.

describe("two running instances", () => {
  let session: ToolSession;

  beforeAll(async () => {
    session = await startRuntimeSession({ instances: 2 });
  });

  afterAll(async () => {
    if (session?.editor.running) await session.ok("stop_scene");
    await session?.stop(RUNTIME_ALLOWED_ERRORS);
  });

  it("both games say hello, and instance picks the game a call goes to", async () => {
    await playGame(session);
    const deadline = Date.now() + 10_000;
    let state = await bridgeState(session);
    while (state.sessions.filter((s) => s.hello !== null).length < 2 && Date.now() < deadline) {
      await new Promise((r) => setTimeout(r, 100));
      state = await bridgeState(session);
    }
    expect(state.sessions).toHaveLength(2);
    const pids = state.sessions.map((s) => s.hello?.pid as number);
    expect(new Set(pids).size).toBe(2);
    const pidOf = async (instance: number): Promise<number> =>
      (await session.ok<{ returned: number }>("execute_game_script", { code: "return OS.get_process_id()", instance })).returned;
    expect(await pidOf(0)).toBe(pids[0]);
    expect(await pidOf(1)).toBe(pids[1]);
    // A change in one game does not reach the other.
    await session.ok("set_game_node_property", { path: "/root/RuntimeState", property: "score", value: 7, instance: 1 });
    const score = async (instance: number): Promise<unknown> =>
      (await session.ok<{ properties: { score: { value: number } } }>("get_autoload", { name: "RuntimeState", names: ["score"], instance })).properties.score.value;
    expect(await score(0)).toBe(42);
    expect(await score(1)).toBe(7);
    const missing = await session.fail("get_game_scene_tree", { instance: 2 });
    expect(missing.code).toBe("invalid_params");
    expect(missing.data).toEqual({ instances: 2 });
    expect(missing.hint).toMatch(/instance/);
    await session.ok("stop_scene");
    expect((await bridgeState(session)).sessions).toEqual([]);
  });
});

describe("a game started without the editor's debugger", () => {
  let dir: string;

  beforeAll(async () => {
    dir = await createTestProject({
      mutate: (d) => {
        addRuntimeFixture(d);
        const file = path.join(d, "project.godot");
        fs.writeFileSync(file, fs.readFileSync(file, "utf8").replace('run/main_scene="uid://b8mcpmaxmain1"', 'run/main_scene="res://runtime_fixture/probe.tscn"'));
      },
    });
  });

  afterAll(() => {
    if (dir) removeTestProject(dir);
  });

  it("keeps the bridge inert: no capture, no processing, no children, the command scripts never loaded", async () => {
    const game = await runGodot(["--headless", "--path", dir], { projectDir: dir, timeoutMs: 60_000 });
    expect(game.code).toBe(0);
    const line = /BRIDGE_REPORT (.*)/.exec(game.output)?.[1];
    expect(line, game.output).toBeDefined();
    expect(JSON.parse(line as string)).toEqual({
      debugger_active: false,
      bridge_exists: true,
      bridge_children: 0,
      bridge_processing: false,
      bridge_physics_processing: false,
      capture_registered: false,
      commands_loaded: false,
    });
    expect(game.output).not.toMatch(/ERROR|SCRIPT ERROR|WARNING/);
    expect(fs.existsSync(path.join(dir, ".godot", "mcp_max", "tmp"))).toBe(false);
  });

  it("with only runtime/game_bridge.gd left of the addon (an export that excludes the rest), the game starts cleanly", async () => {
    const addon = path.join(dir, "addons", "godot_mcp_max");
    const keep = path.join(dir, "game_bridge_keep.gd");
    fs.copyFileSync(path.join(addon, "runtime", "game_bridge.gd"), keep);
    fs.rmSync(addon, { recursive: true, force: true });
    fs.mkdirSync(path.join(addon, "runtime"), { recursive: true });
    fs.renameSync(keep, path.join(addon, "runtime", "game_bridge.gd"));
    const game = await runGodot(["--headless", "--path", dir], { projectDir: dir, timeoutMs: 60_000 });
    expect(game.code).toBe(0);
    const line = /BRIDGE_REPORT (.*)/.exec(game.output)?.[1];
    expect(line, game.output).toBeDefined();
    expect(JSON.parse(line as string)).toMatchObject({ debugger_active: false, bridge_exists: true, capture_registered: false });
    expect(game.output).not.toMatch(/ERROR|SCRIPT ERROR|WARNING/);
  });
});
