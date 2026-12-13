import fs from "node:fs";
import path from "node:path";
import { afterAll, afterEach, beforeAll, describe, expect, it } from "vitest";
import type { ToolSession } from "../helpers/project-tools.js";
import { playGame, RUNTIME_ALLOWED_ERRORS } from "../helpers/runtime-tools.js";
import { ANIMATION_ALLOWED_ERRORS, anim, nums, startAnimationSession, type TreeStructure } from "../helpers/animation-tools.js";
import { itSince } from "../helpers/version-gate.js";

// Runtime proofs, headless: what the animation tools build plays in the
// game. An animation moves a node to its keys; a state machine follows its
// condition parameters and travel; a blend tree's blend amount changes the
// pose; each IK modifier moves the tip bone toward its target.

interface Monitor {
  samples: Array<{ frame: number; time_ms: number; values: Record<string, unknown> }>;
  summary: Array<{ path: string; property: string; first: unknown; last: unknown; changes: number; min?: number; max?: number }>;
}

interface GameTreeState {
  path: string;
  changes: Array<{ parameter: string; old_value: unknown; value: unknown }>;
  travel?: { machine: string; to: string; current: string; travel_path: string[] };
  start?: { machine: string; to: string; current: string };
  game: true;
}

const SLIDE = anim("slide.tscn");
const BUILT = anim("built.tscn");
const IK_TYPES = ["two_bone", "fabrik", "ccdik", "jacobian", "spline", "look_at", "aim", "skeleton_ik"] as const;
const ikScene = (type: string): string => anim(`ik_${type}.tscn`);

// Modifiers change the pose only while the skeleton updates (Godot 4.4+):
// the pose is read when skeleton_updated is emitted, or as it is when the
// skeleton did not update.
const TIP_SCRIPT = [
  'var sk: Skeleton3D = scene.get_node("Skeleton")',
  "var tip: int = sk.find_bone(\"Tip\")",
  "var seen: Array = []",
  "var grab: Callable = func() -> void: seen.append(sk.global_transform * sk.get_bone_global_pose(tip).origin)",
  "sk.skeleton_updated.connect(grab)",
  "for i in 8:",
  "\tawait tree.process_frame",
  "sk.skeleton_updated.disconnect(grab)",
  "return seen[seen.size() - 1] if not seen.is_empty() else sk.global_transform * sk.get_bone_global_pose(tip).origin",
].join("\n");

function distance(a: number[], b: number[]): number {
  return Math.hypot(...a.map((v, i) => v - (b[i] as number)));
}

describe("animation at runtime", () => {
  let session: ToolSession;

  beforeAll(async () => {
    session = await startAnimationSession({
      stageCopies: ["slide.tscn", ...IK_TYPES.map((t) => `ik_${t}.tscn`)],
      runtime: {},
      mutate: (dir) => {
        // built.tscn: the character without its tree (the test builds one with the tools).
        const text = fs.readFileSync(path.join(dir, "animation", "character.tscn"), "utf8").replace(/ uid="uid:\/\/[a-z0-9]+"/, "");
        fs.writeFileSync(path.join(dir, "animation", "built.tscn"), text);
      },
    });
  });

  afterEach(async () => {
    if (session?.editor.running) await session.ok("stop_scene");
  });

  afterAll(async () => {
    await session?.stop([...ANIMATION_ALLOWED_ERRORS, ...RUNTIME_ALLOWED_ERRORS]);
  });

  it("an animation made by the tools moves the node to its keys at their times, in physics ticks", async () => {
    await session.ok("open_scene", { path: SLIDE });
    await session.ok("create_animation", {
      player: "Player",
      name: "slide",
      length: 2,
      loop_mode: "linear",
      autoplay: true,
      tracks: [{ node: "Dot", property: "position", keys: [{ time: 0, value: [0, 0] }, { time: 1, value: [50, 10] }, { time: 2, value: [100, 0] }] }],
    });
    await session.ok("update_property", { path: "Player", property: "callback_mode_process", value: "physics" });
    await session.ok("save_scene");
    await playGame(session, SLIDE);
    const run = await session.ok<Monitor>("monitor_properties", {
      targets: [
        { path: "Dot", property: "position" },
        { path: "Player", property: "current_animation_position" },
      ],
      physics: true,
      // Longer than the 2 s loop, so the samples pass t = 2 whatever the
      // phase the game was in when monitoring began (on a slow machine the
      // game starts later relative to this call).
      duration_ms: 3000,
      only_changes: false,
    });
    await session.ok("stop_scene");
    // Every physics tick the node is where the keys put it at the player's time.
    let checked = 0;
    for (const sample of run.samples) {
      const value = (suffix: string): unknown => Object.entries(sample.values).find(([key]) => key.endsWith(suffix))?.[1];
      const t = Number(value("Player:current_animation_position"));
      const [x, y] = nums(value("Dot:position"));
      if (!Number.isFinite(t) || t <= 0 || t >= 2) continue;
      const expectedX = t * 50;
      const expectedY = t <= 1 ? t * 10 : (2 - t) * 10;
      expect(Math.abs((x as number) - expectedX), `x at ${t}`).toBeLessThan(0.01);
      expect(Math.abs((y as number) - expectedY), `y at ${t}`).toBeLessThan(0.01);
      checked++;
    }
    expect(checked).toBeGreaterThan(40);
    // The keyed positions at the keyed times: the samples around t = 1 and t = 2 pass through them.
    const xs = run.samples.map((s) => nums(Object.entries(s.values).find(([key]) => key.endsWith("Dot:position"))?.[1])[0] as number);
    expect(Math.max(...xs)).toBeGreaterThan(98);
  });

  it("a state machine built by the tools follows its conditions and travel in the game", async () => {
    await session.ok("open_scene", { path: BUILT });
    await session.ok("delete_node", { path: "Tree" });
    await session.ok("create_animation_tree", {
      player: "Player",
      name: "Tree",
      states: [
        { name: "Idle", animation: "idle" },
        { name: "Walk", animation: "walk" },
        { name: "Jump", animation: "jump" },
      ],
      transitions: [
        { from: "Start", to: "Idle" },
        { from: "Idle", to: "Walk", advance_condition: "moving" },
        { from: "Walk", to: "Idle", advance_condition: "stopped" },
        { from: "Idle", to: "Jump" },
        { from: "Jump", to: "Idle", switch_mode: "at_end", advance_mode: "auto" },
      ],
    });
    await session.ok("save_scene");
    await playGame(session, BUILT);
    const state = async (): Promise<string> => {
      const s = await session.ok<TreeStructure>("get_animation_tree_structure", { path: "Tree", game: true, depth: 1 });
      return s.game?.state_machines[0]?.current ?? "";
    };
    await session.ok("execute_game_script", { code: "for i in 5:\n\tawait tree.physics_frame" });
    expect(await state()).toBe("Idle");
    const moved = await session.ok<GameTreeState>("set_tree_parameter", { path: "Tree", game: true, parameter: "conditions/moving", value: true });
    expect(moved).toMatchObject({ game: true, changes: [{ parameter: "conditions/moving", old_value: false, value: true }] });
    await session.ok("execute_game_script", { code: "for i in 5:\n\tawait tree.physics_frame" });
    expect(await state()).toBe("Walk");
    await session.ok("set_tree_parameter", { path: "Tree", game: true, parameters: { "conditions/moving": false, "conditions/stopped": true } });
    await session.ok("execute_game_script", { code: "for i in 5:\n\tawait tree.physics_frame" });
    expect(await state()).toBe("Idle");
    // travel reaches a state through enabled transitions; Jump goes back to Idle at its end.
    const travel = await session.ok<GameTreeState>("set_tree_parameter", { path: "Tree", game: true, parameters: {}, travel: { to: "Jump" } });
    expect(travel.travel).toMatchObject({ machine: "", to: "Jump" });
    await session.ok("execute_game_script", { code: "for i in 5:\n\tawait tree.physics_frame" });
    expect(await state()).toBe("Jump");
    const probe = await session.ok<{ returned: string[] }>("execute_game_script", { code: 'return scene.get_node("Probe").visited' });
    // Godot 4.5 reports an empty current state before the machine starts.
    const visited = probe.returned.filter((s) => s !== "Start" && s !== "");
    expect(visited.slice(0, 4)).toEqual(["Idle", "Walk", "Idle", "Jump"]);
    // Jump lasts 0.6 s and returns to Idle at its end: on a slow machine it can
    // already be back in Idle by the time the probe is read.
    expect(visited.slice(4)).toEqual(visited.length > 4 ? ["Idle"] : []);
    await session.ok("execute_game_script", { code: "await tree.create_timer(0.8).timeout" });
    expect(await state()).toBe("Idle");
    const start = await session.ok<GameTreeState>("set_tree_parameter", { path: "Tree", game: true, parameters: {}, start: { to: "Walk" } });
    expect(start.start).toMatchObject({ to: "Walk" });
    const unknown = await session.fail("set_tree_parameter", { path: "Tree", game: true, parameter: "conditions/movng", value: true });
    expect(unknown.code).toBe("not_found");
    expect(JSON.stringify(unknown)).toContain("conditions/moving");
    await session.ok("stop_scene");
  });

  it("a blend tree's blend amount changes the pose the game samples", async () => {
    await playGame(session, anim("character.tscn"));
    // The fixture's tree is saved inactive (an active one plays in the editor).
    await session.ok("set_game_node_property", { path: "Tree", property: "active", value: true });
    await session.ok("set_tree_parameter", { path: "Tree", game: true, parameters: {}, start: { to: "Blend" } });
    const sample = async (amount: number): Promise<Monitor> => {
      await session.ok("set_tree_parameter", { path: "Tree", game: true, parameter: "Blend/Mix/blend_amount", value: amount });
      return session.ok<Monitor>("monitor_properties", { targets: [{ path: "Body/Rect", property: "color:r" }, { path: "Body", property: "position:x" }], duration_ms: 700, physics: true });
    };
    const idle = await sample(0);
    const walk = await sample(1);
    const half = await sample(0.5);
    await session.ok("stop_scene");
    const red = (m: Monitor): { min?: number; max?: number } => m.summary.find((s) => s.property === "color:r") ?? {};
    const x = (m: Monitor): { min?: number; max?: number } => m.summary.find((s) => s.property === "position:x") ?? {};
    // Idle leaves the colour white and the body near x = 0; walk turns it blue and moves it up to x = 8.
    expect(red(idle).min).toBeGreaterThan(0.99);
    expect(x(idle).max ?? 0).toBeLessThan(0.01);
    expect(red(walk).min).toBeLessThan(0.1);
    expect(x(walk).max).toBeGreaterThan(7);
    expect(red(half).min).toBeGreaterThan(0.4);
    expect(red(half).min).toBeLessThan(0.6);
    expect(x(half).max).toBeGreaterThan(3.5);
    expect(x(half).max).toBeLessThan(4.5);
  });

  describe("IK modifiers move the tip bone toward the target", () => {
    for (const type of IK_TYPES) {
      // The solver classes came with Godot 4.6; AimModifier3D aims at nodes from 4.6.
      const gated = ["two_bone", "fabrik", "ccdik", "jacobian", "spline", "aim"].includes(type);
      (gated ? itSince("4.6", type === "aim" ? "AimModifier3D node targets" : "the SkeletonModifier3D IK solver classes") : it)(type, async () => {
        const scene = ikScene(type);
        await session.ok("open_scene", { path: scene });
        const params: Record<string, unknown> = { skeleton: "Skeleton", type, tip_bone: "Tip", target: "Goal" };
        if (["two_bone", "fabrik", "ccdik", "jacobian", "spline", "skeleton_ik"].includes(type)) params.root_bone = "Root";
        if (type === "spline") params.target = "Rail";
        if (type === "two_bone") params.pole = "Pole";
        if (type === "look_at") Object.assign(params, { tip_bone: "Mid", properties: { forward_axis: 2, primary_rotation_axis: 2, use_secondary_rotation: false } });
        if (type === "aim") Object.assign(params, { tip_bone: "Mid", properties: { "settings/0/forward_axis": 2 } });
        const setup = await session.ok<{ class: string; warnings: string[] }>("setup_ik_modifier", params);
        expect(setup.class).toBeTruthy();
        await session.ok("save_scene");
        await playGame(session, scene);
        const start = [0, 2, 0];
        const goal = [1.5, 0.5, 0];
        if (type === "skeleton_ik") {
          // Deprecated SkeletonIK3D solves only after start().
          const idle = nums((await session.ok<{ returned: unknown }>("execute_game_script", { code: TIP_SCRIPT })).returned);
          expect(distance(idle, start)).toBeLessThan(0.01);
          await session.ok("execute_game_script", { code: 'scene.get_node("Skeleton/SkeletonIK3D").start()' });
        }
        const tip = nums((await session.ok<{ returned: unknown }>("execute_game_script", { code: TIP_SCRIPT })).returned);
        if (type === "spline") {
          const onRail = await session.ok<{ returned: number }>("execute_game_script", {
            code: [
              'var rail: Path3D = scene.get_node("Rail")',
              `var tip := Vector3(${tip.join(", ")})`,
              "return rail.to_global(rail.curve.get_closest_point(rail.to_local(tip))).distance_to(tip)",
            ].join("\n"),
          });
          expect(onRail.returned, `tip ${tip}`).toBeLessThan(0.15);
          expect(distance(tip, start)).toBeGreaterThan(0.5);
        } else if (type === "look_at" || type === "aim") {
          // One bone turned toward the target: the tip swings toward it.
          expect(distance(tip, goal), `tip ${tip}`).toBeLessThan(0.7);
        } else {
          expect(distance(tip, goal), `tip ${tip}`).toBeLessThan(0.15);
        }
        await session.ok("stop_scene");
      });
    }
  });
});
