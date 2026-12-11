import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";
import type { ToolSession } from "../helpers/project-tools.js";
import { playGame } from "../helpers/runtime-tools.js";
import {
  clearProbe,
  expectReleased,
  inGame,
  INPUT_ALLOWED_ERRORS,
  INPUT_LOOK3D,
  INPUT_MAIN,
  probeEvents,
  probeState,
  startInputSession,
} from "../helpers/input-tools.js";

// simulate_mouse_click and simulate_mouse_move: positions and node targets
// under stretch modes, viewport sizes and a moved Camera2D, controls, and 3D.

interface ClickResult {
  position: [number, number];
  button: string;
  node?: string;
  events_sent: number;
  held: string[];
  target?: { path: string; type: string };
  frame: number;
}

interface MoveResult {
  from: [number, number];
  to: [number, number];
  node?: string;
  events_sent: number;
  held: string[];
}

let session: ToolSession;

beforeAll(async () => {
  session = await startInputSession();
  expect((await session.fail("simulate_mouse_click", { position: [10, 10] })).code).toBe("game_not_running");
  expect((await session.fail("simulate_mouse_move", { position: [10, 10] })).code).toBe("game_not_running");
  await playGame(session, INPUT_MAIN);
});

afterAll(async () => {
  if (session?.editor.running) await session.ok("stop_scene");
  await session?.stop(INPUT_ALLOWED_ERRORS);
});

const click = (args: Record<string, unknown>): Promise<ClickResult> => session.ok<ClickResult>("simulate_mouse_click", args);
const move = (args: Record<string, unknown>): Promise<MoveResult> => session.ok<MoveResult>("simulate_mouse_move", args);
const presses = (): Promise<Record<string, number>> => inGame(session, "return InputProbe.button_presses");

/** Restarts the game after changing project settings it reads at startup. */
async function replay(scene = INPUT_MAIN): Promise<void> {
  await session.ok("stop_scene");
  await playGame(session, scene);
}

describe("controls", () => {
  beforeEach(async () => {
    await session.ok("simulate_mouse_click", { release_all: true });
    await clearProbe(session);
  });

  it("clicking a Button by node presses it, and the result names the control under the pointer", async () => {
    const result = await click({ node: "UI/StartButton" });
    expect(result).toMatchObject({
      position: [200, 130],
      button: "left",
      node: "/root/Main/UI/StartButton",
      events_sent: 3,
      held: [],
      target: { path: "/root/Main/UI/StartButton", type: "Button" },
    });
    expect(await presses()).toEqual({ StartButton: 1 });
    // _input sees the click; the button handles it, so _unhandled_input does not.
    expect((await probeEvents(session, "input")).filter((e) => e.class === "InputEventMouseButton")).toHaveLength(2);
    expect((await probeEvents(session, "unhandled")).filter((e) => e.class === "InputEventMouseButton")).toHaveLength(0);
    const gui = (await probeEvents(session, "gui:StartButton")).filter((e) => e.class === "InputEventMouseButton");
    expect(gui.map((e) => e.pressed)).toEqual([true, false]);
    // Control events carry positions local to the control.
    expect(gui[0]?.position?.[0]).toBeCloseTo(100, 3);
    expect(gui[0]?.position?.[1]).toBeCloseTo(30, 3);
    expectReleased(await probeState(session));
    // A position works the same.
    await click({ position: [120, 110] });
    expect(await presses()).toEqual({ StartButton: 2 });
  });

  it("double, right and wheel clicks send the right buttons", async () => {
    await click({ node: "UI/StartButton", double: true });
    const buttons = (await probeEvents(session)).filter((e) => e.class === "InputEventMouseButton");
    expect(buttons.map((e) => [e.pressed, e.double_click])).toEqual([
      [true, false],
      [false, false],
      [true, true],
      [false, false],
    ]);
    await clearProbe(session);
    await click({ position: [640, 640], button: "right" });
    await click({ position: [640, 640], button: "wheel_up" });
    const more = (await probeEvents(session)).filter((e) => e.class === "InputEventMouseButton");
    expect(more.map((e) => [e.button, e.pressed])).toEqual([
      [2, true],
      [2, false],
      [4, true],
      [4, false],
    ]);
    expect((await session.fail("simulate_mouse_click", { position: [1, 1], double: true, action: "press" })).code).toBe("invalid_params");
    expect((await session.fail("simulate_mouse_click", { position: [1, 1], button: "fourth" })).code).toBe("invalid_params");
  });

  it("press holds a button (Input sees it and the fire action) until release", async () => {
    const press = await click({ position: [640, 640], action: "press" });
    expect(press.held).toEqual(["mouse left"]);
    // Away from the controls, the press is unhandled.
    expect((await probeEvents(session, "unhandled")).filter((e) => e.class === "InputEventMouseButton")).toHaveLength(1);
    expect(await probeState(session)).toMatchObject({ mouse_left: true, fire: true, mouse_mask: 1 });
    await click({ action: "release" });
    expectReleased(await probeState(session));
  });

  it("moving over a control hovers it; a drag with buttons moves a slider", async () => {
    const hover = await move({ node: "UI/StartButton" });
    expect(hover).toMatchObject({ to: [200, 130], node: "/root/Main/UI/StartButton", events_sent: 1 });
    expect(await inGame(session, 'return scene.get_node("UI/StartButton").is_hovered()')).toBe(true);
    const glide = await move({ position: [600, 600], duration_ms: 200 });
    expect(glide.events_sent).toBeGreaterThan(3);
    expect(await inGame(session, 'return scene.get_node("UI/StartButton").is_hovered()')).toBe(false);

    await move({ position: [250, 315] });
    const drag = await move({ position: [399, 315], buttons: ["left"], steps: 10 });
    expect(drag).toMatchObject({ from: [250, 315], to: [399, 315], held: [] });
    expect(await inGame<number>(session, 'return scene.get_node("UI/Volume").value')).toBeGreaterThan(95);
    expectReleased(await probeState(session));

    // A drag can keep its button held.
    const held = await move({ position: [300, 315], buttons: ["left"], hold: true });
    expect(held.held).toEqual(["mouse left"]);
    await move({ release_all: true });
    expectReleased(await probeState(session));
  });

  it("refuses positions outside the viewport and nodes that are hidden, off screen or not drawable", async () => {
    const outside = await session.fail("simulate_mouse_click", { position: [5000, 10] });
    expect(outside.code).toBe("invalid_params");
    expect(outside.data).toEqual({ position: [5000, 10], viewport_size: [1280, 1280] });
    const hidden = await session.fail("simulate_mouse_click", { node: "UI/HiddenButton" });
    expect(hidden.message).toContain("hidden");
    const far = await session.fail("simulate_mouse_click", { node: "UI/FarButton" });
    expect(far.code).toBe("invalid_params");
    expect(far.data?.viewport_size).toEqual([1280, 1280]);
    expect(far.data?.rect).toBeDefined();
    const plain = await session.fail("simulate_mouse_click", { node: "/root/InputProbe" });
    expect(plain.code).toBe("invalid_params");
    const missing = await session.fail("simulate_mouse_click", { node: "UI/StartButon" });
    expect(missing.code).toBe("not_found");
    expect(missing.data?.suggestions).toContain("UI/StartButton");
    expect((await session.fail("simulate_mouse_click", { node: "UI/StartButton", position: [1, 1] })).code).toBe("invalid_params");
    expect((await session.fail("simulate_mouse_move", {})).code).toBe("invalid_params");
    expect((await session.fail("simulate_mouse_move", { position: [1, 1], buttons: ["wheel_up"] })).code).toBe("invalid_params");
    // Nothing was pressed by the refusals.
    expect(await presses()).toEqual({});
  });
});

describe("coordinates", () => {
  it("a 2D node under a moved Camera2D is hit where the camera shows it", async () => {
    await clearProbe(session);
    await session.ok("set_game_node_property", { path: "Camera", property: "position", value: [900, 500] });
    await inGame(session, "await tree.process_frame\nawait tree.process_frame\nreturn true");
    const target = await click({ node: "Target2D" });
    // The camera centres (900, 500): Target2D is in the middle of the 1280 x 1280 viewport.
    expect(target.position).toEqual([640, 640]);
    const state = await probeState(session);
    expect(state.global_mouse[0]).toBeCloseTo(900, 0);
    expect(state.global_mouse[1]).toBeCloseTo(500, 0);
    const player = await click({ node: "Player/Marker" });
    // Marker is a 20 x 20 ColorRect: a Control is aimed at the centre of its rectangle.
    const global = await inGame<[number, number]>(session, 'var g = scene.get_node("Player/Marker").get_global_rect().get_center()\nreturn [g.x, g.y]');
    const after = await probeState(session);
    expect(after.global_mouse[0]).toBeCloseTo(global[0], 0);
    expect(after.global_mouse[1]).toBeCloseTo(global[1], 0);
    expect(player.node).toBe("/root/Main/Player/Marker");
    await session.ok("set_game_node_property", { path: "Camera", property: "position", value: [640, 360] });
  });

  it("clicks hit under the viewport stretch mode, without stretching, and with a non-default viewport size", async () => {
    await session.ok("set_project_setting", { name: "display/window/stretch/mode", value: "viewport" });
    await replay();
    await clearProbe(session);
    expect((await click({ node: "UI/StartButton" })).target?.path).toBe("/root/Main/UI/StartButton");
    await click({ position: [290, 150] });
    expect(await presses()).toEqual({ StartButton: 2 });

    // Without stretching the headless window (64 x 64) is the whole viewport.
    await session.ok("set_project_setting", { name: "display/window/stretch/mode", value: "disabled" });
    await replay();
    const off = await session.fail("simulate_mouse_click", { node: "UI/StartButton" });
    expect(off.code).toBe("invalid_params");
    expect(off.data?.viewport_size).toEqual([64, 64]);
    expect((await session.fail("simulate_mouse_click", { position: [200, 130] })).data?.viewport_size).toEqual([64, 64]);

    await session.ok("set_project_setting", { name: "display/window/stretch/mode", value: "canvas_items" });
    await session.ok("set_project_setting", { name: "display/window/stretch/aspect", value: "keep" });
    await session.ok("set_project_setting", { name: "display/window/size/viewport_width", value: 800 });
    await session.ok("set_project_setting", { name: "display/window/size/viewport_height", value: 600 });
    await replay();
    await clearProbe(session);
    const size = await inGame<[number, number]>(session, "var s = scene.get_viewport().get_visible_rect().size\nreturn [s.x, s.y]");
    expect(size).toEqual([800, 600]);
    await click({ node: "UI/StartButton" });
    await click({ position: [102, 102] });
    expect(await presses()).toEqual({ StartButton: 2 });
    expect((await session.fail("simulate_mouse_click", { position: [801, 10] })).data?.viewport_size).toEqual([800, 600]);

    for (const name of ["display/window/stretch/aspect", "display/window/size/viewport_width", "display/window/size/viewport_height"]) {
      await session.ok("set_project_setting", { name, reset: true });
    }
    await session.ok("set_project_setting", { name: "display/window/stretch/aspect", value: "expand" });
    await session.ok("set_project_setting", { name: "display/window/size/viewport_width", value: 1280 });
    await session.ok("set_project_setting", { name: "display/window/size/viewport_height", value: 720 });
    await replay();
  });
});

describe("3D", () => {
  beforeAll(async () => {
    await replay(INPUT_LOOK3D);
  });

  it("a 3D node is aimed at through the current Camera3D; one behind the camera is refused", async () => {
    const target = await move({ node: "Target" });
    // Camera at the origin looking down -Z, vertical fov 75, square 1280 viewport.
    const expected = 640 + (2 / (6 * Math.tan((37.5 * Math.PI) / 180))) * 640;
    expect(target.to[0]).toBeCloseTo(expected, 0);
    expect(target.to[1]).toBeCloseTo(640, 0);
    const behind = await session.fail("simulate_mouse_click", { node: "Behind" });
    expect(behind.code).toBe("invalid_params");
    expect(behind.message).toContain("behind");
  });

  it("relative motion turns a mouse-look camera", async () => {
    const before = await inGame<number>(session, 'return scene.get_node("Camera").rotation.y');
    const turn = await move({ relative: [100, 0] });
    expect(turn.events_sent).toBe(1);
    const after = await inGame<number>(session, 'return scene.get_node("Camera").rotation.y');
    expect(after - before).toBeCloseTo(-0.5, 3);
    // A glide splits the relative motion over several events with the same total.
    await move({ relative: [-100, 0], steps: 5 });
    expect(await inGame<number>(session, 'return scene.get_node("Camera").rotation.y')).toBeCloseTo(before, 3);
    await session.ok("stop_scene");
  });
});
