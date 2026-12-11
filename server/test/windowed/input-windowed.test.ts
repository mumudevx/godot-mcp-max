import fs from "node:fs";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { EditorClient } from "../../src/bridge/editor-client.js";
import type { ServerConfig } from "../../src/config.js";
import type { ToolContext } from "../../src/tools/manifest.js";
import { simulateSequence } from "../../src/tools/input.js";
import { RichResult } from "../../src/tools/results.js";
import { WINDOWED } from "../helpers/pixel-tools.js";
import type { ToolSession } from "../helpers/project-tools.js";
import { playGame } from "../helpers/runtime-tools.js";
import { clearProbe, inGame, INPUT_ALLOWED_ERRORS, INPUT_LOOK3D, INPUT_MAIN, probeEvents, startInputSession } from "../helpers/input-tools.js";

// Input simulation in a windowed game: a game window opens on the screen for
// a few seconds. Run only with GODOT_MCP_MAX_WINDOWED_TESTS=1. The tools
// never move the real pointer: these tests check that with
// DisplayServer.mouse_get_position, which reports the real pointer.

describe.skipIf(!WINDOWED)("input in a windowed game", () => {
  let session: ToolSession;
  let client: EditorClient;
  let ctx: ToolContext;

  beforeAll(async () => {
    session = await startInputSession({ headlessGame: false });
    client = new EditorClient({ locateProject: () => session.projectDir });
    ctx = { editor: client, config: {} as ServerConfig };
    await playGame(session, INPUT_MAIN);
  });

  afterAll(async () => {
    client?.close();
    if (session?.editor.running) await session.ok("stop_scene");
    await session?.stop(INPUT_ALLOWED_ERRORS);
  });

  const pointer = (): Promise<[number, number]> => inGame(session, "var p = DisplayServer.mouse_get_position()\nreturn [p.x, p.y]");
  const presses = (): Promise<Record<string, number>> => inGame(session, "return InputProbe.button_presses");

  it("clicks, glides and drags hit their targets without moving the real pointer", async () => {
    const before = await pointer();
    await session.ok("simulate_mouse_click", { node: "UI/StartButton" });
    await session.ok("simulate_mouse_move", { position: [900, 500], duration_ms: 200 });
    await session.ok("simulate_mouse_move", { position: [250, 315] });
    await session.ok("simulate_mouse_move", { position: [399, 315], buttons: ["left"], steps: 8 });
    await session.ok("simulate_key", { key: "Space" });
    expect(await presses()).toEqual({ StartButton: 1 });
    expect(await inGame<number>(session, 'return scene.get_node("UI/Volume").value')).toBeGreaterThan(95);
    expect(await pointer()).toEqual(before);
  });

  it("clicks still hit after the window is resized", async () => {
    await inGame(session, "DisplayServer.window_set_size(Vector2i(900, 700))\nawait tree.process_frame\nawait tree.process_frame\nreturn true");
    const scale = await inGame<number>(session, "return scene.get_viewport().get_final_transform().x.x");
    expect(scale).toBeLessThan(0.9);
    await session.ok("simulate_mouse_click", { node: "UI/StartButton" });
    await session.ok("simulate_mouse_click", { position: [104, 104] });
    expect(await presses()).toEqual({ StartButton: 3 });
  });

  it("a sequence's screenshot steps come back as images with the steps", async () => {
    const result = await simulateSequence.handler(
      { steps: [{ click: "UI/StartButton" }, { wait_frames: 2 }, { screenshot: true }], stop_on_error: true },
      ctx,
    );
    expect(result).toBeInstanceOf(RichResult);
    const rich = result as RichResult;
    expect(rich.images).toHaveLength(1);
    expect(rich.images[0]?.mimeType).toBe("image/png");
    const shots = rich.structured.screenshots as Array<Record<string, unknown>>;
    expect(shots).toHaveLength(1);
    expect(shots[0]?.absolute_path).toBeUndefined();
    expect(String(shots[0]?.path)).toMatch(/^res:\/\/\.godot\/mcp_max\/captures\/sequences\/.+\.png$/);
    expect(fs.existsSync(`${session.projectDir}/${String(shots[0]?.path).replace("res://", "")}`)).toBe(true);
    expect(await presses()).toEqual({ StartButton: 4 });
  });

  it("the viewport stretch mode and a 3D target through a 16:9 camera", async () => {
    await session.ok("set_project_setting", { name: "display/window/stretch/mode", value: "viewport" });
    await session.ok("stop_scene");
    await playGame(session, INPUT_MAIN);
    await session.ok("simulate_mouse_click", { node: "UI/StartButton" });
    expect(await presses()).toEqual({ StartButton: 1 });
    await session.ok("stop_scene");
    await playGame(session, INPUT_LOOK3D);
    const before = await pointer();
    const target = await session.ok<{ to: [number, number] }>("simulate_mouse_move", { node: "Target" });
    const expected = 640 + (2 / (6 * Math.tan((37.5 * Math.PI) / 180)) / (1280 / 720)) * 640;
    expect(target.to[0]).toBeCloseTo(expected, 0);
    expect(target.to[1]).toBeCloseTo(360, 0);
    // The real pointer moving over the window also turns this camera, so check the event itself.
    await clearProbe(session);
    await session.ok("simulate_mouse_move", { relative: [50, 0] });
    const motions = (await probeEvents(session)).filter((e) => e.class === "InputEventMouseMotion");
    expect(motions.some((e) => e.relative?.[0] === 50 && e.relative?.[1] === 0)).toBe(true);
    expect(await pointer()).toEqual(before);
  });
});
