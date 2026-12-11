import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { ToolSession } from "../helpers/project-tools.js";
import { inGame } from "../helpers/input-tools.js";
import { playGame } from "../helpers/runtime-tools.js";
import { PLAYTEST_ALLOWED_ERRORS, PLAYTEST_LEVEL, PLAYTEST_UI, PLAYTEST_WORLD, startPlaytestSession } from "../helpers/playtest-tools.js";

// find_nearby_nodes, navigate_to and move_to. The 3D world bakes a
// navigation mesh at start with a wall between the character (-6, 0, 0) and
// the goal (6, 0, 0); the 2D level has no navigation data and a wall at
// x 1100.

interface Nearby {
  origin: { path?: string; position: number[] };
  dimension: string;
  nodes: Array<{ path: string; type: string; distance: number; position: number[]; groups: string[] }>;
  total: number;
  truncated: boolean;
}

interface Navigated {
  node: string;
  arrived: boolean;
  ended_by: string;
  method: string;
  target: number[];
  distance_left: number;
  position: number[];
  duration_ms: number;
  path: number[][];
  trail: number[][];
  actions_used: Record<string, string>;
  actions_guessed: boolean;
  released: string[];
  held: string[];
  stuck?: { position: number[]; for_ms: number; distance_left: number };
  unreachable?: boolean;
  horizontal_only?: boolean;
  notes?: string[];
}

let session: ToolSession;

beforeAll(async () => {
  session = await startPlaytestSession();
  expect((await session.fail("navigate_to", { node: "Hero", target: [0, 0, 0] })).code).toBe("game_not_running");
  await playGame(session, PLAYTEST_WORLD);
  // The navigation map is ready a few physics frames after the bake.
  await session.ok("simulate_sequence", { steps: [{ wait_frames: 10 }] });
});

afterAll(async () => {
  if (session?.editor.running) await session.raw("stop_scene");
  await session?.stop(PLAYTEST_ALLOWED_ERRORS);
});

const navigate = (params: Record<string, unknown>): Promise<Navigated> => session.ok<Navigated>("navigate_to", params);
const home = (): Promise<unknown> => session.ok("move_to", { node: "Hero", position: [-6, 0.7, 0] });

describe("find_nearby_nodes", () => {
  it("lists 3D nodes around a node, nearest first, with type and group filters", async () => {
    const near = await session.ok<Nearby>("find_nearby_nodes", { origin: "Hero", radius: 20 });
    expect(near.dimension).toBe("3d");
    expect(near.origin.path).toBe("/root/World/Hero");
    const distances = near.nodes.map((n) => n.distance);
    expect([...distances].sort((a, b) => a - b)).toEqual(distances);
    expect(near.nodes.some((n) => n.path === "/root/World/Hero")).toBe(false);
    expect(near.nodes.find((n) => n.path === "/root/World/Goal")).toMatchObject({ type: "Marker3D", distance: 12 });
    const labels = await session.ok<Nearby>("find_nearby_nodes", { origin: [6, 2, 0], radius: 1, type: "Label3D" });
    expect(labels.nodes.map((n) => n.path)).toEqual(["/root/World/Sign"]);
    const players = await session.ok<Nearby>("find_nearby_nodes", { origin: [0, 0, 0], radius: 50, group: "players" });
    expect(players.nodes).toHaveLength(1);
    expect(players.nodes[0]?.groups).toEqual(["players"]);
    const limited = await session.ok<Nearby>("find_nearby_nodes", { origin: "Hero", radius: 50, limit: 2 });
    expect(limited.nodes).toHaveLength(2);
    expect(limited.truncated).toBe(true);
  });

  it("refuses mixed dimensions and bad origins", async () => {
    expect((await session.fail("find_nearby_nodes", { origin: "Hero", radius: 5, type: "Node2D" })).code).toBe("invalid_params");
    expect((await session.fail("find_nearby_nodes", { origin: [0, 0], radius: 5, type: "Node3D" })).code).toBe("invalid_params");
    expect((await session.fail("find_nearby_nodes", { origin: "Nowhere", radius: 5 })).code).toBe("not_found");
    expect((await session.fail("find_nearby_nodes", { origin: [1], radius: 5 })).code).toBe("invalid_params");
    expect((await session.fail("find_nearby_nodes", { origin: "Hero", radius: 0 })).code).toBe("invalid_params");
    expect((await session.fail("find_nearby_nodes", { origin: "/root", radius: 5 })).code).toBe("invalid_params");
  });
});

describe("navigate_to in 3D", () => {
  it("follows the navigation path around the obstacle with the movement actions", async () => {
    await home();
    const result = await navigate({ node: "Hero", target: "Goal" });
    expect(result).toMatchObject({ arrived: true, ended_by: "arrived", method: "path_input", actions_guessed: true, held: [] });
    expect(result.actions_used).toEqual({ left: "move_left", right: "move_right", forward: "move_up", back: "move_down" });
    expect(result.distance_left).toBeLessThanOrEqual(0.5);
    // The path and the walk go around the wall (|z| > 4 near x = 0).
    expect(Math.max(...result.path.map((p) => Math.abs(p[2] as number)))).toBeGreaterThan(4);
    const nearWall = result.trail.filter((p) => Math.abs(p[0] as number) < 0.6);
    expect(nearWall.length).toBeGreaterThan(0);
    expect(nearWall.every((p) => Math.abs(p[2] as number) > 3.9)).toBe(true);
    expect(await inGame(session, 'return Input.is_action_pressed("move_right") or Input.is_action_pressed("move_up")')).toBe(false);
  });

  it("drives a NavigationAgent3D with method agent", async () => {
    await home();
    const result = await navigate({ node: "Hero", target: [6, 0.7, 0], method: "agent" });
    expect(result).toMatchObject({ arrived: true, method: "agent" });
    expect(result.path.length).toBeGreaterThan(2);
  });

  it("direct_input runs into the wall and reports stuck as a normal result", async () => {
    await home();
    const result = await navigate({ node: "Hero", target: "Goal", method: "direct_input", stuck_ms: 800 });
    expect(result).toMatchObject({ arrived: false, ended_by: "stuck", method: "direct_input", held: [] });
    expect(result.stuck?.position[0]).toBeLessThan(-0.5);
    expect(result.stuck?.for_ms).toBeGreaterThanOrEqual(800);
  });

  it("an unreachable target ends at the closest point of the navigation mesh", async () => {
    await home();
    const result = await navigate({ node: "Hero", target: [50, 0.7, 0] });
    expect(result).toMatchObject({ arrived: false, ended_by: "closest_point", unreachable: true });
    expect(result.position[0]).toBeGreaterThan(13);
    expect(result.distance_left).toBeGreaterThan(30);
  });

  it("a timeout is a normal result; refusals for bad nodes, targets and methods", async () => {
    await home();
    const result = await navigate({ node: "Hero", target: "Goal", timeout_ms: 300 });
    expect(result).toMatchObject({ arrived: false, ended_by: "timeout", held: [] });
    expect((await session.fail("navigate_to", { node: "Hero", target: [1, 2] })).code).toBe("invalid_params");
    expect((await session.fail("navigate_to", { node: "Nowhere", target: [1, 2, 3] })).code).toBe("not_found");
    expect((await session.fail("navigate_to", { node: "/root", target: [1, 2, 3] })).code).toBe("invalid_params");
    expect((await session.fail("navigate_to", { node: "Goal", target: [1, 2, 3], method: "agent" })).code).toBe("invalid_params");
    expect((await session.fail("navigate_to", { node: "Hero", target: [1, 2, 3], actions: { left: "move_left", right: "nope" } })).code).toBe("not_found");
    expect((await session.fail("navigate_to", { node: "Hero", target: [1, 2, 3], actions: { sideways: "move_left" } })).code).toBe("invalid_params");
  });

  it("move_to teleports with a physics reset, or walks with mode input", async () => {
    const teleported = await session.ok<Record<string, unknown>>("move_to", { node: "Hero", position: [0, 0.7, 8] });
    expect(teleported).toMatchObject({ node: "/root/World/Hero", to: [0, 0.7, 8], mode: "teleport", reset_physics: true });
    const walked = await session.ok<Navigated & { mode: string; from: number[] }>("move_to", { node: "Hero", position: [4, 0.7, 8], mode: "input" });
    expect(walked).toMatchObject({ mode: "input", arrived: true, method: "direct_input" });
    expect(walked.from[0]).toBeCloseTo(0, 0);
    expect((await session.fail("move_to", { node: "Hero", position: [1, 2] })).code).toBe("invalid_params");
    expect((await session.fail("move_to", { node: "/root", position: [1, 2, 3] })).code).toBe("invalid_params");
  });
});

describe("navigate_to in 2D without navigation data", () => {
  beforeAll(async () => {
    await playGame(session, PLAYTEST_LEVEL, { restart: true });
    await session.ok("simulate_sequence", { steps: [{ wait_frames: 30 }] });
  });

  it("steers straight at the target and picks up the coin", async () => {
    const result = await navigate({ node: "Player", target: [600, 556], actions: { left: "move_left", right: "move_right" } });
    expect(result).toMatchObject({ arrived: true, method: "direct_input", horizontal_only: true, actions_guessed: false });
    expect(result.notes?.[0]).toContain("No navigation data");
    expect(await inGame(session, "return scene.score")).toBe(10);
    const noPath = await navigate({ node: "Player", target: [800, 556], method: "path_input", actions: { left: "move_left", right: "move_right" } });
    expect(noPath).toMatchObject({ arrived: false, ended_by: "no_path" });
    expect((noPath as unknown as { error: string }).error).toContain("no navigation regions");
  });

  it("a character held by a wall is stuck", async () => {
    const result = await navigate({ node: "Player", target: [1500, 556], actions: { left: "move_left", right: "move_right" }, stuck_ms: 600 });
    expect(result).toMatchObject({ arrived: false, ended_by: "stuck" });
    expect(result.position[0]).toBeLessThan(1100);
  });

  it("guesses the actions from the input map and refuses a game without movement actions", async () => {
    await session.ok("move_to", { node: "Player", position: [300, 550] });
    const result = await navigate({ node: "Player", target: [200, 550] });
    expect(result.actions_guessed).toBe(true);
    expect(result.actions_used).toMatchObject({ left: "move_left", right: "move_right" });
    await inGame(session, 'for name in ["move_left", "move_right"]:\n\tInputMap.erase_action(name)\nreturn true');
    const none = await session.fail("navigate_to", { node: "Player", target: [400, 550] });
    expect(none.code).toBe("invalid_params");
    expect(none.data?.actions).toEqual(expect.arrayContaining(["jump", "move_up"]));
  });

  it("a 2D origin finds 2D nodes; a Control target and a Node3D type are refused", async () => {
    // Both coins were picked up on the way to the wall.
    expect((await session.ok<Nearby>("find_nearby_nodes", { origin: "Player", radius: 2000, group: "pickups" })).total).toBe(0);
    const near = await session.ok<Nearby>("find_nearby_nodes", { origin: [640, 600], radius: 1000, type: "StaticBody2D" });
    expect(near.dimension).toBe("2d");
    expect(near.nodes.map((n) => n.path)).toEqual(["/root/Level/Floor", "/root/Level/Wall"]);
    expect((await session.fail("navigate_to", { node: "HUD/ScoreLabel", target: [1, 2] })).code).toBe("invalid_params");
    await playGame(session, PLAYTEST_UI, { restart: true });
    const controls = await session.ok<Nearby>("find_nearby_nodes", { origin: "PlayButton", radius: 200, type: "Button" });
    expect(controls.nodes.map((n) => n.path)).toContain("/root/UI/LockedButton");
  });
});
