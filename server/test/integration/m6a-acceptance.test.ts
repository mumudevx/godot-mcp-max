import { afterAll, afterEach, beforeAll, describe, expect, it } from "vitest";
import { readPixels, BLUE, RED, WINDOWED, centerX, foundBox } from "../helpers/pixel-tools.js";
import type { ToolSession } from "../helpers/project-tools.js";
import { playGame, RUNTIME_ALLOWED_ERRORS } from "../helpers/runtime-tools.js";
import { ANIMATION_ALLOWED_ERRORS, HERO, anim, startAnimationSession, type TreeStructure } from "../helpers/animation-tools.js";

// The M6a acceptance scenario: with the tools only, give a simple character
// (hero.tscn: a Body with a Rect and a driver script that turns input into
// tree conditions) an AnimationPlayer with idle, walk and jump animations
// and a state machine with conditions, then drive it in the game with
// simulated input: the tree's state and the animated properties follow.
// Headless here; the windowed part (game screenshots of an animated colour
// and position at two times) runs only with GODOT_MCP_MAX_WINDOWED_TESTS=1.

interface Monitor {
  summary: Array<{ path: string; property: string; first: unknown; last: unknown; changes: number; min?: number; max?: number }>;
}

const v2 = (x: number, y: number): number[] => [x, y];

async function buildHero(session: ToolSession): Promise<void> {
  await session.ok("open_scene", { path: HERO });
  const body = (keys: Array<[number, number[]]>): Record<string, unknown> => ({ node: "Body", property: "position", keys: keys.map(([time, value]) => ({ time, value })) });
  await session.ok("create_animation", {
    player: "AnimationPlayer",
    create_player: true,
    name: "RESET",
    length: 0.001,
    tracks: [body([[0, v2(0, 0)]]), { node: "Body/Rect", property: "color", keys: [{ time: 0, value: "white" }] }],
  });
  await session.ok("create_animation", { player: "AnimationPlayer", name: "idle", length: 1, loop_mode: "linear", tracks: [body([[0, v2(0, 0)], [0.5, v2(0, -2)], [1, v2(0, 0)]])] });
  await session.ok("create_animation", {
    player: "AnimationPlayer",
    name: "walk",
    length: 0.5,
    loop_mode: "linear",
    tracks: [body([[0, v2(0, 0)], [0.25, v2(8, 0)], [0.5, v2(0, 0)]]), { node: "Body/Rect", property: "color", keys: [{ time: 0, value: "white" }, { time: 0.25, value: "blue" }, { time: 0.5, value: "white" }] }],
  });
  await session.ok("create_animation", { player: "AnimationPlayer", name: "jump", length: 0.6, tracks: [body([[0, v2(0, 0)], [0.3, v2(0, -30)], [0.6, v2(0, 0)]])] });
  const tree = await session.ok<{ posed?: unknown[] }>("create_animation_tree", {
    player: "AnimationPlayer",
    states: [
      { name: "Idle", animation: "idle" },
      { name: "Walk", animation: "walk" },
      { name: "Jump", animation: "jump" },
    ],
    transitions: [
      { from: "Idle", to: "Walk", advance_condition: "moving" },
      { from: "Walk", to: "Idle", advance_condition: "stopped" },
      { from: "Idle", to: "Jump", advance_condition: "jumping" },
      { from: "Jump", to: "Idle", switch_mode: "at_end", advance_mode: "auto" },
    ],
  });
  expect(tree.posed).toBeUndefined();
  await session.ok("set_input_action", { action: "move_right", events: ["D"] });
  await session.ok("set_input_action", { action: "jump", events: ["Space"] });
  await session.ok("save_scene");
  const s = await session.ok<TreeStructure>("get_animation_tree_structure", { path: "AnimationTree" });
  expect(s.problems).toEqual([]);
}

async function state(session: ToolSession): Promise<string> {
  const s = await session.ok<TreeStructure>("get_animation_tree_structure", { path: "AnimationTree", game: true, depth: 1 });
  return s.game?.state_machines[0]?.current ?? "";
}

async function frames(session: ToolSession, count: number): Promise<void> {
  await session.ok("execute_game_script", { code: `for i in ${count}:\n\tawait tree.physics_frame` });
}

async function watchBody(session: ToolSession, ms: number): Promise<Monitor> {
  return session.ok<Monitor>("monitor_properties", {
    targets: [
      { path: "Body", property: "position:x" },
      { path: "Body", property: "position:y" },
      { path: "Body/Rect", property: "color:r" },
    ],
    duration_ms: ms,
    physics: true,
  });
}

const stat = (m: Monitor, property: string): { min?: number; max?: number } => m.summary.find((s) => s.property === property) ?? {};

describe("M6a acceptance", () => {
  let session: ToolSession;

  beforeAll(async () => {
    session = await startAnimationSession({ runtime: {} });
    await buildHero(session);
  });

  afterEach(async () => {
    if (session?.editor.running) await session.ok("stop_scene");
  });

  afterAll(async () => {
    await session?.stop([...ANIMATION_ALLOWED_ERRORS, ...RUNTIME_ALLOWED_ERRORS]);
  });

  it("drives the tool-built state machine with simulated input; state and animated properties follow", async () => {
    await playGame(session, HERO);
    await frames(session, 10);
    expect(await state(session)).toBe("Idle");
    const idle = await watchBody(session, 600);
    expect(stat(idle, "position:x").max ?? 0).toBeLessThan(0.01);
    expect(stat(idle, "color:r").min).toBeGreaterThan(0.99);

    await session.ok("simulate_action", { action: "move_right", mode: "press" });
    await frames(session, 5);
    expect(await state(session)).toBe("Walk");
    const walking = await watchBody(session, 600);
    expect(stat(walking, "position:x").max).toBeGreaterThan(6);
    expect(stat(walking, "color:r").min).toBeLessThan(0.3);

    await session.ok("simulate_action", { action: "move_right", mode: "release" });
    await frames(session, 5);
    expect(await state(session)).toBe("Idle");

    await session.ok("simulate_action", { action: "jump", mode: "press" });
    await frames(session, 3);
    await session.ok("simulate_action", { action: "jump", mode: "release" });
    expect(await state(session)).toBe("Jump");
    const jumping = await watchBody(session, 500);
    expect(stat(jumping, "position:y").min).toBeLessThan(-20);
    await frames(session, 30);
    expect(await state(session)).toBe("Idle");
  });
});

// Windowed: an animation made by the tools shows its animated colour and
// position in game screenshots at two times. show.tscn has a green
// background and a 100 px Square; the animation holds it red at x 100 until
// 1 s, then blue at x 500 (nearest interpolation), and the test seeks the
// paused player to 0.5 s and 1.5 s.
describe.skipIf(!WINDOWED)("M6a windowed: animated colour and position in game screenshots", () => {
  let session: ToolSession;

  beforeAll(async () => {
    session = await startAnimationSession({ runtime: { headlessGame: false } });
  });

  afterAll(async () => {
    if (session?.editor.running) await session.ok("stop_scene");
    await session?.stop([...ANIMATION_ALLOWED_ERRORS, ...RUNTIME_ALLOWED_ERRORS]);
  });

  it("shows the keyed colour and position at two times", async () => {
    const show = anim("show.tscn");
    await session.ok("open_scene", { path: show });
    await session.ok("create_animation", {
      player: "Player",
      create_player: true,
      name: "swap",
      length: 2,
      autoplay: true,
      tracks: [
        { node: "Square", property: "position", interpolation: "nearest", keys: [{ time: 0, value: [100, 200] }, { time: 1, value: [500, 200] }] },
        { node: "Square", property: "color", interpolation: "nearest", keys: [{ time: 0, value: "red" }, { time: 1, value: "blue" }] },
      ],
    });
    await session.ok("save_scene");
    await playGame(session, show);
    const shotAt = async (time: number): Promise<string> => {
      await session.ok("execute_game_script", {
        code: `var p: AnimationPlayer = scene.get_node("Player")\np.pause()\np.seek(${time}, true)\nfor i in 4:\n\tawait tree.process_frame`,
      });
      const shot = await session.ok<{ path: string }>("get_game_screenshot", {});
      return shot.path;
    };
    const early = await shotAt(0.5);
    const late = await shotAt(1.5);
    const red = foundBox(await readPixels(session, early, [], { color: RED, tolerance: 60 }), "red square at 0.5 s");
    expect((await readPixels(session, early, [], { color: BLUE, tolerance: 60 })).found?.count ?? 0).toBeLessThan(20);
    const blue = foundBox(await readPixels(session, late, [], { color: BLUE, tolerance: 60 }), "blue square at 1.5 s");
    expect((await readPixels(session, late, [], { color: RED, tolerance: 60 })).found?.count ?? 0).toBeLessThan(20);
    // Moved right by 400 units; both squares are the same size.
    expect(centerX(blue) - centerX(red)).toBeGreaterThan(red.width * 2);
    expect(Math.abs(blue.width - red.width)).toBeLessThan(red.width * 0.1);
    expect(Math.abs(blue.y - red.y)).toBeLessThan(red.height * 0.1);
    await session.ok("stop_scene");
  });
});
