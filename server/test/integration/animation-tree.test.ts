import fs from "node:fs";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { dump, editCycle, node, nodeBlock, rejected, reopenClean, sceneText, type EditFields } from "../helpers/node-tools.js";
import type { ToolSession } from "../helpers/project-tools.js";
import { godotAtLeast } from "../helpers/godot-version.js";
import { fileText, globalHistory } from "../helpers/resource-tools.js";
import {
  ANIMATION_ALLOWED_ERRORS,
  CHARACTER,
  anim,
  startAnimationSession,
  type Connection,
  type Transition,
  type TreeStructure,
} from "../helpers/animation-tools.js";

// The AnimationTree tools: create_animation_tree,
// get_animation_tree_structure, add/remove_state_machine_state,
// add/remove_state_machine_transition, set_blend_tree_node and
// set_tree_parameter, in the editor (the game: true paths are in
// animation-runtime.test.ts). character.tscn has a tree with a state machine
// (Idle, Walk, Jump, a Blend blend tree) and a RESET animation; stage.tscn
// has a player without RESET.

interface CreateTree extends EditFields {
  path: string;
  player: string;
  anim_player: string;
  root: { type: string };
  created: boolean;
  active: boolean;
  states: Array<{ name: string; type: string }>;
  transitions: Transition[];
  other_trees: string[];
  saved_as?: string;
  posed?: Array<{ node: string; property: string; before: unknown; now: unknown }>;
  warnings?: string[];
  hint?: string;
}

interface StateResult extends EditFields {
  path: string;
  machine: string;
  state: { name: string; type: string; animation?: string; position: string };
  start_transition: boolean;
  resource?: string;
  saved?: boolean;
}

interface TransitionResult extends EditFields {
  path: string;
  machine: string;
  transitions: Transition[];
  replaced: boolean;
  condition_parameter?: string;
}

interface BlendResult extends EditFields {
  path: string;
  tree: string;
  node: { name: string; type: string; position: string; inputs?: string[]; animation?: string; properties?: Record<string, unknown> };
  created?: boolean;
  updated?: boolean;
  removed?: boolean;
  replaced?: boolean;
  connections: Connection[];
  connections_removed?: Connection[];
}

interface ParamResult extends EditFields {
  path: string;
  changes: Array<{ parameter: string; old_value: unknown; value: unknown; unchanged?: boolean }>;
}

const STAGE_TREE = anim("stage_tree.tscn");
/** Copies of character.tscn, one per test that saves its scene. */
const CHAR_COPIES = ["char_a", "char_b", "char_c", "char_d", "char_e", "char_f", "char_g", "char_h", "char_i"];
const char = (name: string): string => anim(`${name}.tscn`);
/** A copy no test saves: tests that only read or undo use it. */
const CLEAN = char("char_i");

async function structure(session: ToolSession, extra: Record<string, unknown> = {}): Promise<TreeStructure> {
  return session.ok<TreeStructure>("get_animation_tree_structure", { path: "Tree", ...extra });
}

const names = (s: TreeStructure): string[] => (s.root.nodes ?? []).map((n) => n.name);
const pairs = (list: Transition[] | undefined): string[] => (list ?? []).map((t) => `${t.from}>${t.to}`);

describe("AnimationTree tools", () => {
  let session: ToolSession;

  beforeAll(async () => {
    session = await startAnimationSession({
      stageCopies: ["stage_tree.tscn"],
      mutate: (dir) => {
        const text = fs.readFileSync(path.join(dir, "animation", "character.tscn"), "utf8").replace(/ uid="uid:\/\/[a-z0-9]+"/, "");
        for (const name of CHAR_COPIES) fs.writeFileSync(path.join(dir, "animation", `${name}.tscn`), text);
      },
    });
  });

  afterAll(async () => {
    // Godot 4.6's own AnimationTree panel logs this when an AnimationTree is
    // selected in the editor (the last test does that); 4.5 and 4.7 do not.
    const panelNoise = godotAtLeast("4.6") && !godotAtLeast("4.7") ? [/^Can't add animation library twice with name: $/] : [];
    await session?.stop([...ANIMATION_ALLOWED_ERRORS, ...panelNoise]);
  });

  describe("get_animation_tree_structure", () => {
    it("reads states, transitions, nested blend trees, parameters with defaults and no problems", async () => {
      await session.ok("open_scene", { path: CHARACTER });
      const s = await structure(session);
      expect(s).toMatchObject({ path: "Tree", player: "Player", anim_player: "../Player", active: false, node: "", problems: [] });
      expect(names(s)).toEqual(["Blend", "End", "Idle", "Jump", "Start", "Walk"]);
      expect(s.root.start).toEqual(["Idle"]);
      expect(pairs(s.root.transitions)).toEqual(["Start>Idle", "Idle>Walk", "Walk>Idle", "Idle>Jump", "Jump>Idle", "Idle>Blend", "Blend>Idle"]);
      expect(s.root.transitions?.[1]).toMatchObject({ advance_mode: "auto", advance_condition: "moving", switch_mode: "immediate" });
      expect(s.root.transitions?.[4]).toMatchObject({ switch_mode: "at_end" });
      const blend = s.root.nodes?.find((n) => n.name === "Blend");
      expect(blend?.type).toBe("blend_tree");
      expect(blend?.connections).toEqual([
        { node: "output", input: 0, from: "Mix" },
        { node: "Mix", input: 0, from: "IdleAnim", input_name: "in" },
        { node: "Mix", input: 1, from: "WalkAnim", input_name: "blend" },
      ]);
      expect(s.parameters).toEqual([
        { path: "Blend/Mix/blend_amount", type: "float", value: 0, default: 0 },
        { path: "conditions/jumping", type: "bool", value: false, default: false },
        { path: "conditions/moving", type: "bool", value: false, default: false },
        { path: "conditions/stopped", type: "bool", value: false, default: false },
      ]);
      const sub = await structure(session, { node: "Blend", depth: 1 });
      expect(sub.root.type).toBe("blend_tree");
      expect(sub.root.nodes?.map((n) => n.name)).toEqual(["IdleAnim", "Mix", "WalkAnim", "output"]);
      const shallow = await structure(session, { depth: 1 });
      expect(shallow.root.nodes?.find((n) => n.name === "Blend")?.nodes).toBeUndefined();
    });

    it("refuses a node that is not a tree, an unknown sub-node and game reads without a game", async () => {
      expect((await session.fail("get_animation_tree_structure", { path: "Player" })).code).toBe("invalid_params");
      const err = await session.fail("get_animation_tree_structure", { path: "Tree", node: "Blnd" });
      expect(err.code).toBe("not_found");
      expect(JSON.stringify(err)).toContain("Blend");
      expect((await session.fail("get_animation_tree_structure", { path: "Tree", game: true })).code).toBe("game_not_running");
    });
  });

  describe("create_animation_tree", () => {
    it("builds a whole state machine in one undoable call", async () => {
      await editCycle<CreateTree>(session, {
        scene: char("char_a"),
        call: () =>
          session.ok<CreateTree>("create_animation_tree", {
            player: "Player",
            name: "Brain",
            // Inactive: an active tree keeps playing in the editor, so the
            // scene would change between the dumps this test compares.
            active: false,
            states: [
              { name: "Rest", animation: "idle" },
              { name: "Go", animation: "walk" },
              { name: "Mix", type: "blend_space_1d", points: [{ animation: "idle", position: 0 }, { animation: "walk", position: 1 }] },
            ],
            transitions: [
              { from: "Rest", to: "Go", advance_condition: "go", both_ways: true },
              { from: "Rest", to: "Mix", switch_mode: "sync", xfade_time: 0.25 },
            ],
          }),
        live: async (result, after) => {
          expect(result).toMatchObject({ path: "Brain", player: "Player", anim_player: "../Player", root: { type: "state_machine" }, created: true, active: false });
          expect(result.other_trees).toEqual(["Tree"]);
          expect(result.states.map((s) => [s.name, s.type])).toEqual([
            ["Rest", "animation"],
            ["Go", "animation"],
            ["Mix", "blend_space_1d"],
          ]);
          expect(pairs(result.transitions)).toEqual(["Rest>Go", "Go>Rest", "Rest>Mix", "Start>Rest"]);
          expect(result.transitions[0]).toMatchObject({ advance_mode: "auto", advance_condition: "go" });
          expect(result.transitions[2]).toMatchObject({ switch_mode: "sync", xfade_time: 0.25 });
          expect(result.posed).toBeUndefined();
          expect(node(after, "Brain").class).toBe("AnimationTree");
          const s = await session.ok<TreeStructure>("get_animation_tree_structure", { path: "Brain" });
          expect(s.problems).toEqual([expect.objectContaining({ problem: expect.stringContaining("Tree") })]);
          expect(s.parameters.map((p) => p.path)).toEqual(["Mix/blend_position", "conditions/go"]);
        },
        disk: (text) => expect(nodeBlock(text, "Brain", ".")).toContain('anim_player = NodePath("../Player")'),
        allowedErrors: ANIMATION_ALLOWED_ERRORS,
      });
    });

    it("reports and undoes the pose an active tree gives a scene without RESET", async () => {
      await reopenClean(session, STAGE_TREE);
      const before = await dump(session);
      const result = await session.ok<CreateTree>("create_animation_tree", { player: "Player", parent: "Dot", states: [{ name: "Resting", animation: "idle" }] });
      expect(result.path).toBe("Dot/AnimationTree");
      expect(result.anim_player).toBe("../../Player");
      expect(result.posed?.map((p) => `${p.node}:${p.property}`)).toContain("Tint:color");
      expect(result.warnings?.[0]).toContain("saved with the scene");
      expect(result.hint).toContain("RESET");
      await session.ok("internal.undo");
      const undone = await dump(session);
      expect(undone.nodes).toEqual(before.nodes);
      await reopenClean(session, STAGE_TREE);
      const inactive = await session.ok<CreateTree>("create_animation_tree", { player: "Player", active: false, root: "blend_tree" });
      expect(inactive).toMatchObject({ active: false, root: { type: "blend_tree" } });
      expect(inactive.posed).toBeUndefined();
      await reopenClean(session, STAGE_TREE);
    });

    it("writes the tree root to a file with save_as and edits it there in the global history", async () => {
      await reopenClean(session, STAGE_TREE);
      const file = anim("brain_root.tres");
      const created = await session.ok<CreateTree>("create_animation_tree", { player: "Player", active: false, save_as: file, states: [{ name: "Idle", animation: "idle" }] });
      expect(created.saved_as).toBe(file);
      expect(fileText(session, file)).toContain("AnimationNodeStateMachine");
      const history = await globalHistory(session);
      const added = await session.ok<StateResult>("add_state_machine_state", { path: "AnimationTree", name: "Move", animation: "move", start: false });
      expect(added).toMatchObject({ resource: file, saved: true });
      expect(fileText(session, file)).toContain("states/Move/node");
      expect((await globalHistory(session)).history_count).toBe(history.history_count + 1);
      await session.ok("internal.undo", { history: "global" });
      expect(fileText(session, file)).not.toContain("states/Move/node");
      await reopenClean(session, STAGE_TREE);
    });

    it("refuses bad input without changing anything", async () => {
      await reopenClean(session, STAGE_TREE);
      await rejected(session, "create_animation_tree", { player: "Nope" }, "not_found");
      await rejected(session, "create_animation_tree", { player: "Box" }, "invalid_params");
      await rejected(session, "create_animation_tree", { player: "Player", states: [{ name: "A", animation: "nope" }] }, "not_found");
      await rejected(session, "create_animation_tree", { player: "Player", states: [{ name: "A", animation: "idle" }, { name: "A", animation: "move" }] }, "already_exists");
      await rejected(session, "create_animation_tree", { player: "Player", states: [{ name: "A", animation: "idle" }], transitions: [{ from: "A", to: "B" }] }, "not_found");
      await rejected(session, "create_animation_tree", { player: "Player", states: [{ name: "A", animation: "idle" }], transitions: [{ from: "A", to: "Start" }] }, "invalid_params");
      await rejected(session, "create_animation_tree", { player: "Player", root: "blend_tree", states: [{ name: "A", animation: "idle" }] }, "invalid_params");
      await rejected(session, "create_animation_tree", { player: "Player", root: "animation" }, "invalid_params");
      await rejected(session, "create_animation_tree", { player: "Player", name: "Box" }, "already_exists");
      await rejected(session, "create_animation_tree", { player: "Player", states: [{ name: "A/B", animation: "idle" }] }, "invalid_params");
    });
  });

  describe("states and transitions", () => {
    it("adds a state laid out right of the others, with its Start transition", async () => {
      await editCycle<StateResult>(session, {
        scene: char("char_b"),
        call: () => session.ok<StateResult>("add_state_machine_state", { path: "Tree", name: "Run", animation: "walk", start: true }),
        live: async (result) => {
          expect(result).toMatchObject({ path: "Tree", machine: "", state: { name: "Run", type: "animation", animation: "walk", position: "Vector2(1280, 100)" }, start_transition: true });
          const s = await structure(session);
          expect(s.root.start).toEqual(["Idle", "Run"]);
        },
        restart: false,
      });
    });

    it("adds nested state machines and blend spaces, and states inside them", async () => {
      await reopenClean(session, CLEAN);
      const air = await session.ok<StateResult>("add_state_machine_state", { path: "Tree", name: "Air", type: "state_machine", position: [600, 400] });
      expect(air.state).toMatchObject({ type: "state_machine", position: "Vector2(600, 400)" });
      const inner = await session.ok<StateResult>("add_state_machine_state", { path: "Tree", machine: "Air", name: "Rise", animation: "jump", start: true });
      expect(inner.machine).toBe("Air");
      const points = [{ animation: "idle", position: [0, 0] }, { animation: "walk", position: [1, 0], name: "right" }];
      // Blend point names came with Godot 4.7; before it a name is refused.
      const named = godotAtLeast("4.7");
      if (!named) {
        const refused = await session.fail("add_state_machine_state", { path: "Tree", name: "Aim", type: "blend_space_2d", points });
        expect(refused).toMatchObject({ code: "unsupported_version", data: { needed: "4.7" } });
        delete (points[1] as { name?: string }).name;
      }
      const space = await session.ok<StateResult>("add_state_machine_state", { path: "Tree", name: "Aim", type: "blend_space_2d", points });
      expect(space.state.type).toBe("blend_space_2d");
      const s = await structure(session);
      const airNode = s.root.nodes?.find((n) => n.name === "Air");
      expect(airNode?.nodes?.map((n) => n.name)).toEqual(["End", "Rise", "Start"]);
      const aim = s.root.nodes?.find((n) => n.name === "Aim") as { points?: Array<{ animation: string; position: string; name: string }> };
      expect(aim.points?.map((p) => [p.animation, p.position, p.name])).toEqual([
        ["idle", "Vector2(0, 0)", "0"],
        ["walk", "Vector2(1, 0)", named ? "right" : "1"],
      ]);
      expect(s.parameters.map((p) => p.path)).toContain("Aim/blend_position");
      await reopenClean(session, CLEAN);
    });

    it("refuses unknown animations, taken names, built-in states and machines that are not state machines", async () => {
      await rejected(session, "add_state_machine_state", { path: "Tree", name: "X", animation: "nope" }, "not_found");
      await rejected(session, "add_state_machine_state", { path: "Tree", name: "Idle", animation: "idle" }, "already_exists");
      await rejected(session, "add_state_machine_state", { path: "Tree", name: "Start", animation: "idle" }, "invalid_params");
      await rejected(session, "add_state_machine_state", { path: "Tree", name: "X" }, "invalid_params");
      await rejected(session, "add_state_machine_state", { path: "Tree", machine: "Blend", name: "X", animation: "idle" }, "invalid_params");
      await rejected(session, "add_state_machine_state", { path: "Tree", machine: "Nope", name: "X", animation: "idle" }, "not_found");
      await rejected(session, "add_state_machine_state", { path: "Player", name: "X", animation: "idle" }, "invalid_params");
      await rejected(session, "remove_state_machine_state", { path: "Tree", name: "End" }, "invalid_params");
      await rejected(session, "remove_state_machine_state", { path: "Tree", name: "Nope" }, "not_found");
    });

    it("removes a state with its transitions and puts them back in order on undo", async () => {
      await editCycle<{ removed: { name: string; type: string }; transitions_removed: Transition[] } & EditFields>(session, {
        scene: char("char_c"),
        call: () => session.ok("remove_state_machine_state", { path: "Tree", name: "Walk" }),
        live: async (result) => {
          expect(result.removed).toEqual({ name: "Walk", type: "animation" });
          expect(pairs(result.transitions_removed)).toEqual(["Idle>Walk", "Walk>Idle"]);
          const s = await structure(session);
          expect(names(s)).not.toContain("Walk");
          // The moving and stopped conditions went with the transitions.
          expect(s.parameters.map((p) => p.path)).toEqual(["Blend/Mix/blend_amount", "conditions/jumping"]);
        },
        restart: false,
      });
      await reopenClean(session, CLEAN);
    });

    it("adds a transition with a condition, updates an existing one, and adds both ways", async () => {
      await editCycle<TransitionResult>(session, {
        scene: char("char_d"),
        call: () => session.ok<TransitionResult>("add_state_machine_transition", { path: "Tree", from: "Walk", to: "Jump", advance_condition: "jumping", xfade_time: 0.1, priority: 2 }),
        live: (result) => {
          expect(result).toMatchObject({ replaced: false, condition_parameter: "conditions/jumping" });
          expect(result.transitions).toEqual([
            expect.objectContaining({ from: "Walk", to: "Jump", advance_mode: "auto", advance_condition: "jumping", xfade_time: 0.1, priority: 2 }),
          ]);
        },
        restart: false,
      });
      const updated = await session.ok<TransitionResult>("add_state_machine_transition", { path: "Tree", from: "Idle", to: "Walk", xfade_time: 0.3, switch_mode: "at_end" });
      expect(updated.replaced).toBe(true);
      expect(updated.transitions[0]).toMatchObject({ xfade_time: 0.3, switch_mode: "at_end", advance_condition: "moving", advance_mode: "auto" });
      const both = await session.ok<TransitionResult>("add_state_machine_transition", { path: "Tree", from: "Jump", to: "Walk", both_ways: true, advance_expression: "true" });
      expect(pairs(both.transitions)).toEqual(["Jump>Walk", "Walk>Jump"]);
      expect(both.transitions[0]).toMatchObject({ advance_mode: "auto", advance_expression: "true" });
      const end = await session.ok<TransitionResult>("add_state_machine_transition", { path: "Tree", from: "Jump", to: "End", advance_mode: "disabled" });
      expect(end.transitions[0]).toMatchObject({ to: "End", advance_mode: "disabled" });
      await reopenClean(session, CLEAN);
    });

    it("refuses transitions to Start, from End, between unknown states and bad modes", async () => {
      await rejected(session, "add_state_machine_transition", { path: "Tree", from: "Idle", to: "Start" }, "invalid_params");
      await rejected(session, "add_state_machine_transition", { path: "Tree", from: "End", to: "Idle" }, "invalid_params");
      const typo = await rejected(session, "add_state_machine_transition", { path: "Tree", from: "Idel", to: "Walk" }, "not_found");
      expect(JSON.stringify(typo)).toContain("Idle");
      await rejected(session, "add_state_machine_transition", { path: "Tree", from: "Idle", to: "Idle" }, "invalid_params");
      await rejected(session, "add_state_machine_transition", { path: "Tree", from: "Idle", to: "Walk", switch_mode: "later" }, "invalid_params");
      await rejected(session, "add_state_machine_transition", { path: "Tree", from: "Idle", to: "Walk", advance_condition: "a/b" }, "invalid_params");
      await rejected(session, "remove_state_machine_transition", { path: "Tree", from: "Walk", to: "Jump" }, "not_found");
    });

    it("removes a transition (both ways) and restores the order on undo", async () => {
      await editCycle<{ removed: Transition[] } & EditFields>(session, {
        scene: char("char_e"),
        call: () => session.ok("remove_state_machine_transition", { path: "Tree", from: "Idle", to: "Walk", both_ways: true }),
        live: async (result) => {
          expect(pairs(result.removed)).toEqual(["Idle>Walk", "Walk>Idle"]);
          const s = await structure(session);
          expect(pairs(s.root.transitions)).toEqual(["Start>Idle", "Idle>Jump", "Jump>Idle", "Idle>Blend", "Blend>Idle"]);
          expect(s.problems).toEqual([expect.objectContaining({ state: "Walk" })]);
        },
        restart: false,
      });
      await reopenClean(session, CLEAN);
    });
  });

  describe("set_blend_tree_node", () => {
    it("adds a node wired between others and the output in one step", async () => {
      await editCycle<BlendResult>(session, {
        scene: char("char_f"),
        call: () =>
          session.ok<BlendResult>("set_blend_tree_node", {
            path: "Tree",
            tree: "Blend",
            name: "Speed",
            type: "time_scale",
            connect: [{ input: "in", from: "Mix" }],
            connect_to: { node: "output" },
            position: [400, 50],
          }),
        live: (result) => {
          expect(result).toMatchObject({ tree: "Blend", created: true, node: { name: "Speed", type: "time_scale", position: "Vector2(400, 50)", inputs: ["in"] } });
          expect(result.connections).toEqual([
            { node: "output", input: 0, from: "Speed" },
            { node: "Mix", input: 0, from: "IdleAnim", input_name: "in" },
            { node: "Mix", input: 1, from: "WalkAnim", input_name: "blend" },
            { node: "Speed", input: 0, from: "Mix", input_name: "in" },
          ]);
        },
        allowedErrors: ANIMATION_ALLOWED_ERRORS,
      });
      const s = await structure(session);
      expect(s.parameters.map((p) => p.path)).toContain("Blend/Speed/scale");
      expect(s.parameters.find((p) => p.path === "Blend/Speed/scale")?.default).toBe(1);
    });

    it("changes properties and the animation of a node, replaces its type and removes it", async () => {
      await reopenClean(session, CLEAN);
      const changed = await session.ok<BlendResult>("set_blend_tree_node", { path: "Tree", tree: "Blend", name: "Mix", properties: { sync: true } });
      expect(changed).toMatchObject({ updated: true, node: { properties: { sync: true } } });
      const anim2 = await session.ok<BlendResult>("set_blend_tree_node", { path: "Tree", tree: "Blend", name: "WalkAnim", animation: "jump" });
      expect(anim2.node.animation).toBe("jump");
      const replaced = await session.ok<BlendResult>("set_blend_tree_node", { path: "Tree", tree: "Blend", name: "Mix", type: "add2", connect: [{ input: 0, from: "IdleAnim" }, { input: 1, from: "WalkAnim" }] });
      expect(replaced).toMatchObject({ updated: true, replaced: true, node: { type: "add2", inputs: ["in", "add"] } });
      // A replaced node keeps the connection from its output; its inputs come from connect.
      expect(replaced.connections.map((c) => `${c.from}>${c.node}`)).toEqual(["Mix>output", "IdleAnim>Mix", "WalkAnim>Mix"]);
      const removed = await session.ok<BlendResult>("set_blend_tree_node", { path: "Tree", tree: "Blend", name: "Mix", remove: true });
      expect(removed.removed).toBe(true);
      expect(removed.connections_removed?.map((c) => `${c.from}>${c.node}`)).toEqual(["Mix>output", "IdleAnim>Mix", "WalkAnim>Mix"]);
      expect(removed.connections).toEqual([]);
      const d = await dump(session);
      await session.ok("internal.undo");
      await session.ok("internal.redo");
      expect((await dump(session)).nodes).toEqual(d.nodes);
      await reopenClean(session, CLEAN);
    });

    it("undoes a removal with its connections exactly", async () => {
      await editCycle<BlendResult>(session, {
        scene: char("char_g"),
        call: () => session.ok<BlendResult>("set_blend_tree_node", { path: "Tree", tree: "Blend", name: "Mix", remove: true }),
        live: (result) => expect(result.connections_removed).toHaveLength(3),
        restart: false,
      });
      await reopenClean(session, CLEAN);
    });

    it("refuses cycles, unknown nodes and inputs, and nodes of a tree that is not a blend tree", async () => {
      const cycle = await rejected(session, "set_blend_tree_node", { path: "Tree", tree: "Blend", name: "IdleAnim", type: "time_scale", connect: [{ input: 0, from: "Mix" }] }, "invalid_params");
      expect(cycle.message).toContain("cycle");
      await rejected(session, "set_blend_tree_node", { path: "Tree", tree: "Blend", name: "Mix", connect: [{ input: 5, from: "IdleAnim" }] }, "invalid_params");
      await rejected(session, "set_blend_tree_node", { path: "Tree", tree: "Blend", name: "Mix", connect: [{ input: "blend", from: "Nope" }] }, "not_found");
      await rejected(session, "set_blend_tree_node", { path: "Tree", tree: "Blend", name: "Ghost", properties: { sync: true } }, "invalid_params");
      await rejected(session, "set_blend_tree_node", { path: "Tree", tree: "Blend", name: "Ghost", remove: true }, "not_found");
      await rejected(session, "set_blend_tree_node", { path: "Tree", tree: "Blend", name: "Mix", properties: { nope: 1 } }, "not_found");
      await rejected(session, "set_blend_tree_node", { path: "Tree", tree: "Blend", name: "X", type: "animation", animation: "nope" }, "not_found");
      await rejected(session, "set_blend_tree_node", { path: "Tree", tree: "Blend", name: "output", type: "blend2" }, "invalid_params");
      await rejected(session, "set_blend_tree_node", { path: "Tree", name: "X", type: "blend2" }, "invalid_params");
      await rejected(session, "set_blend_tree_node", { path: "Tree", tree: "Blend", name: "Mix", inputs: 3 }, "invalid_params");
    });
  });

  describe("set_tree_parameter", () => {
    it("sets parameters in the editor as one undo step that is saved with the scene", async () => {
      await editCycle<ParamResult>(session, {
        scene: char("char_h"),
        call: () => session.ok<ParamResult>("set_tree_parameter", { path: "Tree", parameters: { "conditions/moving": true, "parameters/Blend/Mix/blend_amount": 0.5 } }),
        live: (result) => {
          expect(result.changes).toEqual([
            { parameter: "conditions/moving", old_value: false, value: true },
            { parameter: "Blend/Mix/blend_amount", old_value: 0, value: 0.5 },
          ]);
        },
        disk: (text) => expect(nodeBlock(text, "Tree", ".")).toContain("parameters/conditions/moving = true"),
        allowedErrors: ANIMATION_ALLOWED_ERRORS,
      });
      const same = await session.ok<ParamResult>("set_tree_parameter", { path: "Tree", parameter: "conditions/moving", value: true });
      expect(same).toMatchObject({ undo_action: null, changes: [{ parameter: "conditions/moving", unchanged: true }] });
    });

    it("refuses unknown parameters with suggestions, values of the wrong type and game-only fields", async () => {
      await reopenClean(session, CLEAN);
      const typo = await rejected(session, "set_tree_parameter", { path: "Tree", parameter: "conditions/movin", value: true }, "not_found");
      expect(typo.hint).toContain("conditions/moving");
      await rejected(session, "set_tree_parameter", { path: "Tree", parameter: "conditions/moving", value: "fast" }, "invalid_params");
      const computed = await rejected(session, "set_tree_parameter", { path: "Tree", parameter: "playback", value: 1 }, "invalid_params");
      expect(computed.message).toContain("read-only");
      await rejected(session, "set_tree_parameter", { path: "Tree", travel: { to: "Walk" } }, "invalid_params");
      await rejected(session, "set_tree_parameter", { path: "Tree" }, "invalid_params");
      expect((await session.fail("set_tree_parameter", { path: "Tree", parameter: "conditions/moving", value: true, game: true })).code).toBe("game_not_running");
    });
  });

  it("keeps the AnimationTree panel working while the tools edit an open tree (question 4)", async () => {
    await reopenClean(session, CLEAN);
    await session.ok("execute_editor_script", { code: 'EditorInterface.edit_node(EditorInterface.get_edited_scene_root().get_node("Tree"))\nreturn "ok"' });
    await session.ok("add_state_machine_state", { path: "Tree", name: "Panel", animation: "idle" });
    await session.ok("add_state_machine_transition", { path: "Tree", from: "Idle", to: "Panel" });
    await session.ok("set_blend_tree_node", { path: "Tree", tree: "Blend", name: "Mix", properties: { sync: true } });
    await session.ok("internal.undo");
    await session.ok("internal.undo");
    await session.ok("internal.undo");
    const s = await structure(session);
    expect(names(s)).not.toContain("Panel");
    await session.ok("execute_editor_script", { code: 'EditorInterface.edit_node(EditorInterface.get_edited_scene_root().get_node("Player"))\nreturn "ok"' });
    await session.ok("set_animation_keyframe", { player: "Player", animation: "idle", track: 0, keys: [{ time: 0.25, value: [1, 1] }] });
    await session.ok("internal.undo");
    expect(sceneText(session, CLEAN)).toContain("Idle");
    await reopenClean(session, CLEAN);
  });
});
