// The navigation tools: setup_navigation_region, bake_navigation_mesh,
// setup_navigation_agent, set_navigation_layers, get_navigation_info, in the
// editor and in a running (headless) game, where an agent on a baked region
// walks around a wall in 2D and 3D.
import fs from "node:fs";
import path from "node:path";
import { afterAll, afterEach, beforeAll, describe, expect, it } from "vitest";
import { dump, editCycle, node, NODE_ERRORS, nodeBlock, rejected, reopenClean } from "../helpers/node-tools.js";
import type { ToolSession } from "../helpers/project-tools.js";
import { RUNTIME_ALLOWED_ERRORS, playGame, startRuntimeSession } from "../helpers/runtime-tools.js";
import { addNavigationFixture, navigationCopy, nums, until, type SystemsEdit } from "../helpers/systems-tools.js";

// A region whose mesh has another cell size or height than the navigation
// map (the warnings and timeout tests make such meshes on purpose): Godot 4.5
// logs an error in the editor as soon as the region gets the mesh; later
// versions report it only when a game runs.
const MISMATCH_ERROR = /^Attempted to update a navigation region with a navigation mesh that uses a `cell_(size|height)` of [0-9.]+ while assigned to a navigation map set to a `cell_(size|height)` of [0-9.]+\./;
const NAV_ERRORS = [...NODE_ERRORS, MISMATCH_ERROR];

const NAV_3D = navigationCopy("nav3d.tscn");
const NAV_2D = navigationCopy("nav2d.tscn");
const OUTLINE = [[-300, -200], [300, -200], [300, 200], [-300, 200]];
const SOURCE_2D = { mode: "group_with_children", group: "navigation_geometry", geometry: "colliders" };
const SOURCE_3D = { mode: "group_with_children", group: "navmesh", geometry: "meshes" };

interface Baked {
  polygons: number;
  vertices: number;
  bounds: string | null;
  time_ms: number;
}

interface RegionResult extends SystemsEdit {
  path: string;
  class: string;
  created: boolean;
  baked?: Baked;
  saved_as?: string;
  source: Record<string, unknown>;
}

interface BakeResult extends SystemsEdit {
  regions: Array<Baked & { path: string; changed: boolean; resource?: string }>;
  skipped?: Array<{ path: string; reason: string }>;
  resource?: string;
  saved?: boolean;
}

interface AgentResult extends SystemsEdit {
  path: string;
  class: string;
  created: boolean;
  usage: string;
}

interface NavInfo {
  regions: Array<{ path: string; class: string; enabled: boolean; layers: number[]; layer_names: string[]; polygons: number; baked: boolean; source: Record<string, unknown>; agent_radius: number }>;
  agents: Array<Record<string, unknown> & { path: string }>;
  links: unknown[];
  obstacles: unknown[];
  problems: Array<{ path: string; problem: string }>;
}

interface GameNav {
  maps: Array<{ dimension: string; regions: number; agents: number }>;
  agents: Array<{ path: string; target: string; finished: boolean; reachable: boolean; distance_to_target: number; next_position: string }>;
  path?: { points: string[]; length: number; reachable: boolean };
}

type Read = { properties: Record<string, { value: unknown }> };

describe("navigation tools", () => {
  let session: ToolSession;

  beforeAll(async () => {
    session = await startRuntimeSession({
      mutate: (dir) =>
        addNavigationFixture(dir, {
          "region3d.tscn": "nav3d",
          "region2d.tscn": "nav2d",
          "rebake.tscn": "nav3d",
          "agent.tscn": "nav3d",
          "layers.tscn": "nav2d",
          "saved.tscn": "nav3d",
          "slow.tscn": "nav3d",
        }),
    });
  });

  afterEach(async () => {
    if (session?.editor.running) await session.raw("stop_scene");
  });

  afterAll(async () => {
    await session?.stop([...RUNTIME_ALLOWED_ERRORS, MISMATCH_ERROR]);
  });

  describe("setup_navigation_region", () => {
    it("adds and bakes a 3D region from a group as one undo step", async () => {
      await editCycle<RegionResult>(session, {
        allowedErrors: NAV_ERRORS,
        scene: navigationCopy("region3d.tscn"),
        call: () => session.ok<RegionResult>("setup_navigation_region", { name: "Region", source: SOURCE_3D, agent_radius: 0.5 }),
        live: (result, after) => {
          expect(result).toMatchObject({ path: "Region", class: "NavigationRegion3D", created: true, source: SOURCE_3D, warnings: [], undo_action: "Add Region" });
          expect(result.baked?.polygons).toBeGreaterThan(4);
          const bounds = nums(result.baked?.bounds);
          // The floor is 20 x 20; the walkable area is inset by the agent radius.
          expect(bounds[0]).toBeGreaterThan(-10);
          expect(bounds[3]).toBeGreaterThan(17);
          const region = node(after, "Region");
          const mesh = region.properties.navigation_mesh as { $builtin: string; properties: Record<string, unknown> };
          expect(mesh.$builtin).toBe("NavigationMesh");
          expect(mesh.properties).toMatchObject({ agent_radius: 0.5, geometry_parsed_geometry_type: 0, geometry_source_geometry_mode: 1, geometry_source_group_name: "navmesh" });
          expect((mesh.properties.vertices as unknown[]).length).toBe(result.baked?.vertices);
        },
        disk: (text) => {
          expect(nodeBlock(text, "Region", ".")).toMatch(/navigation_mesh = SubResource\("NavigationMesh_\w+"\)/);
        },
      });
    });

    it("adds a 2D region with an outline; the wall cuts the polygon", async () => {
      await editCycle<RegionResult>(session, {
        allowedErrors: NAV_ERRORS,
        scene: navigationCopy("region2d.tscn"),
        call: () => session.ok<RegionResult>("setup_navigation_region", { name: "Region", outline: OUTLINE, source: SOURCE_2D, layers: [2] }),
        live: (result, after) => {
          expect(result).toMatchObject({ class: "NavigationRegion2D", created: true, warnings: [] });
          expect(result.baked?.polygons).toBeGreaterThan(1);
          const region = node(after, "Region");
          expect(region.properties.navigation_layers).toBe(2);
          const polygon = region.properties.navigation_polygon as { properties: Record<string, unknown> };
          expect(polygon.properties).toMatchObject({ parsed_geometry_type: 1, source_geometry_mode: 1, source_geometry_group_name: "navigation_geometry" });
        },
      });
    });

    it("warns about a bake that makes nothing and names the likely cause", async () => {
      await session.ok("open_scene", { path: NAV_3D });
      const empty = await session.ok<RegionResult>("setup_navigation_region", { name: "Region" });
      expect(empty.baked?.polygons).toBe(0);
      expect(empty.warnings?.join(" ")).toMatch(/nothing under the region gives .* geometry.*root_children/);
      const mismatch = await session.ok<RegionResult>("setup_navigation_region", { path: "Region", source: SOURCE_3D, cell_size: 0.5 });
      expect(mismatch.warnings?.join(" ")).toMatch(/cell_size 0\.5 differs from the navigation map's cell size 0\.25/);
      await reopenClean(session, NAV_3D);
      await session.ok("open_scene", { path: NAV_2D });
      const noOutline = await session.ok<RegionResult>("setup_navigation_region", { name: "Region" });
      expect(noOutline.warnings?.join(" ")).toMatch(/no outline/);
      await reopenClean(session, NAV_2D);
    });

    it("reconfigures and rebakes an existing region; undo restores the old mesh", async () => {
      const scene = navigationCopy("rebake.tscn");
      await session.ok("open_scene", { path: scene });
      await session.ok("setup_navigation_region", { name: "Region", source: SOURCE_3D, agent_radius: 0.5 });
      await session.ok("save_scene");
      const before = await dump(session);
      await editCycle<RegionResult>(session, {
        allowedErrors: NAV_ERRORS,
        scene,
        call: () => session.ok<RegionResult>("setup_navigation_region", { path: "Region", agent_radius: 1.5 }),
        live: (result, after) => {
          expect(result.created).toBe(false);
          const mesh = (node(after, "Region").properties.navigation_mesh as { properties: Record<string, unknown> }).properties;
          const old = (node(before, "Region").properties.navigation_mesh as { properties: Record<string, unknown> }).properties;
          expect(mesh.agent_radius).toBe(1.5);
          expect(mesh.vertices).not.toEqual(old.vertices);
        },
        restart: false,
      });
    });

    it("saves the mesh to a .tres with save_as", async () => {
      const scene = navigationCopy("saved.tscn");
      await editCycle<RegionResult>(session, {
        allowedErrors: NAV_ERRORS,
        scene,
        call: () => session.ok<RegionResult>("setup_navigation_region", { name: "Region", source: SOURCE_3D, save_as: "res://navigation/saved_mesh.tres" }),
        live: (result) => {
          expect(result.saved_as).toBe("res://navigation/saved_mesh.tres");
          expect(result.baked?.polygons).toBeGreaterThan(0);
        },
        disk: (text) => {
          expect(text).toMatch(/path="res:\/\/navigation\/saved_mesh\.tres"/);
        },
        restart: false,
      });
      expect(fs.readFileSync(path.join(session.projectDir, "navigation", "saved_mesh.tres"), "utf8")).toMatch(/\[gd_resource type="NavigationMesh"/);
      // A region with its mesh in a file: baked alone, the file saved, in the global history.
      const baked = await session.ok<BakeResult>("bake_navigation_mesh", { path: "Region" });
      expect(baked.regions[0]).toMatchObject({ path: "Region", resource: "res://navigation/saved_mesh.tres" });
      expect(baked).toMatchObject({ resource: "res://navigation/saved_mesh.tres" });
      expect((await session.fail("setup_navigation_region", { path: "Region", agent_radius: 2 })).hint).toMatch(/edit_resource/);
      await expect(session.ok("setup_navigation_region", { name: "Other", source: SOURCE_3D, save_as: "res://navigation/saved_mesh.tres" })).rejects.toThrow();
    });

    it("refuses what cannot work and changes nothing", async () => {
      await session.ok("open_scene", { path: NAV_3D });
      expect((await rejected(session, "setup_navigation_region", { name: "Region", outline: OUTLINE }, "invalid_params")).message).toMatch(/2D setting/);
      expect((await rejected(session, "setup_navigation_region", { path: "Enemy" }, "invalid_params")).message).toMatch(/not a NavigationRegion/);
      await rejected(session, "setup_navigation_region", { name: "Region", source: { mode: "group_explicit" } }, "invalid_params");
      await rejected(session, "setup_navigation_region", { name: "Region", source: { geometry: "rocks" } }, "invalid_params");
      await rejected(session, "setup_navigation_region", { name: "Region", cell_size: 0 }, "invalid_params");
      await rejected(session, "setup_navigation_region", { name: "Region", layers: ["nope"] }, "invalid_params");
      await rejected(session, "setup_navigation_region", { name: "Enemy" }, "already_exists");
      await rejected(session, "setup_navigation_region", { name: "R", save_as: "res://navigation/nav3d.tscn" }, "invalid_params");
      await session.ok("open_scene", { path: NAV_2D });
      expect((await rejected(session, "setup_navigation_region", { name: "Region", agent_height: 2 }, "invalid_params")).message).toMatch(/3D setting/);
      await rejected(session, "setup_navigation_region", { name: "Region", outline: [[0, 0], [1, 1]] }, "invalid_params");
      await rejected(session, "setup_navigation_region", { name: "Region", outline: [[0, 0], [1, 1], [2, 2]] }, "invalid_params");
      await rejected(session, "setup_navigation_region", { name: "Region", dimension: "3d" }, "invalid_params");
    });
  });

  describe("bake_navigation_mesh", () => {
    it("rebakes every region as one undo step; undo restores the previous meshes", async () => {
      const scene = navigationCopy("rebake.tscn");
      await reopenClean(session, scene);
      await session.ok("setup_navigation_region", { path: "Region", agent_radius: 0.25, bake: false });
      await session.ok("save_scene");
      await editCycle<BakeResult>(session, {
        allowedErrors: NAV_ERRORS,
        scene,
        call: () => session.ok<BakeResult>("bake_navigation_mesh", {}),
        live: (result) => {
          expect(result.regions).toHaveLength(1);
          expect(result.regions[0]).toMatchObject({ path: "Region", changed: true });
          expect(result.undo_action).toBe("Bake Region");
        },
      });
      // Baking again changes nothing and adds no step.
      const again = await session.ok<BakeResult>("bake_navigation_mesh", { path: "Region" });
      expect(again.regions[0]?.changed).toBe(false);
      expect(again.undo_action).toBeNull();
    });

    it("leaves nothing changed when a bake runs past its timeout", async () => {
      const scene = navigationCopy("slow.tscn");
      await session.ok("open_scene", { path: scene });
      await session.ok("setup_navigation_region", { name: "Region", source: SOURCE_3D, cell_size: 0.02, cell_height: 0.02, bake: false });
      const before = await dump(session);
      const err = await session.fail("bake_navigation_mesh", { timeout_ms: 100 });
      expect(err.code).toBe("timeout");
      // The bake keeps running on its thread; when it finishes the old (empty) mesh is put back.
      await new Promise((resolve) => setTimeout(resolve, 200));
      await until("the timed-out bake to finish and be undone", async () => {
        const info = await session.ok<NavInfo>("get_navigation_info", {});
        const now = await dump(session);
        return info.regions[0]?.polygons === 0 && JSON.stringify(now.nodes) === JSON.stringify(before.nodes) ? true : undefined;
      }, 60_000, 500);
      // Wait a little more: the restore must stick.
      await new Promise((resolve) => setTimeout(resolve, 1000));
      expect((await dump(session)).nodes).toEqual(before.nodes);
      expect((await dump(session)).history).toEqual(before.history);
      await reopenClean(session, scene);
    });

    it("refuses non-regions and scenes without regions", async () => {
      await session.ok("open_scene", { path: NAV_3D });
      await rejected(session, "bake_navigation_mesh", {}, "not_found");
      await rejected(session, "bake_navigation_mesh", { path: "Enemy" }, "invalid_params");
    });
  });

  describe("setup_navigation_agent and set_navigation_layers", () => {
    it("adds an agent as one undo step and says what the parent's script must do", async () => {
      await editCycle<AgentResult>(session, {
        allowedErrors: NAV_ERRORS,
        scene: navigationCopy("agent.tscn"),
        call: () => session.ok<AgentResult>("setup_navigation_agent", { parent: "Enemy", radius: 0.4, height: 1.8, max_speed: 4, path_desired_distance: 0.5, avoidance: { enabled: true, max_neighbors: 5, layers: [1, 2] }, debug: true }),
        live: (result, after) => {
          expect(result).toMatchObject({ path: "Enemy/NavigationAgent3D", class: "NavigationAgent3D", created: true });
          expect(result.usage).toMatch(/get_next_path_position/);
          expect(result.usage).toMatch(/velocity_computed/);
          expect(result.warnings?.join(" ")).toMatch(/No 3D navigation region/);
          const agent = node(after, "Enemy/NavigationAgent3D").properties;
          expect(agent).toMatchObject({ max_speed: 4, path_desired_distance: 0.5, avoidance_enabled: true, max_neighbors: 5, avoidance_layers: 3, debug_enabled: true });
          expect(agent.radius as number).toBeCloseTo(0.4, 5);
          expect(agent.height as number).toBeCloseTo(1.8, 5);
        },
      });
      const configured = await session.ok<AgentResult>("setup_navigation_agent", { path: "Enemy/NavigationAgent3D", radius: 0.6 });
      expect(configured.created).toBe(false);
      expect(configured.changes).toEqual([{ property: "radius", old_value: 0.4000000059604645, value: 0.6000000238418579 }]);
      await rejected(session, "setup_navigation_agent", { parent: "Enemy", path: "Enemy/NavigationAgent3D" }, "invalid_params");
      await rejected(session, "setup_navigation_agent", { path: "Enemy" }, "invalid_params");
      await rejected(session, "setup_navigation_agent", { parent: "Enemy", avoidance: { speed: 1 } }, "invalid_params");
      await rejected(session, "setup_navigation_agent", { parent: "Enemy", name: "NavigationAgent3D" }, "already_exists");
      await session.ok("open_scene", { path: NAV_2D });
      await rejected(session, "setup_navigation_agent", { parent: "Enemy", height: 2 }, "invalid_params");
    });

    it("sets navigation layers by name on regions and agents, names saved in the project", async () => {
      const projectFile = path.join(session.projectDir, "project.godot");
      const scene = navigationCopy("layers.tscn");
      await session.ok("open_scene", { path: scene });
      await session.ok("setup_navigation_region", { name: "Region", outline: OUTLINE, bake: false });
      await session.ok("setup_navigation_agent", { parent: "Enemy" });
      await session.ok("save_scene");
      await editCycle<SystemsEdit & { nodes: Array<Record<string, unknown>> }>(session, {
        allowedErrors: NAV_ERRORS,
        scene,
        call: () => session.ok("set_navigation_layers", { paths: ["Region", "Enemy/NavigationAgent2D"], layers: ["ground", 3], names: { "2d_navigation": { "1": "ground" } } }),
        live: (result, after) => {
          expect(result.nodes).toEqual([
            { path: "Region", layers: [1, 3], layer_names: ["ground", ""], changed: true },
            { path: "Enemy/NavigationAgent2D", layers: [1, 3], layer_names: ["ground", ""], changed: true },
          ]);
          expect(node(after, "Region").properties.navigation_layers).toBe(5);
        },
        restart: false,
      });
      expect(fs.readFileSync(projectFile, "utf8")).toMatch(/2d_navigation\/layer_1="ground"/);
      await rejected(session, "set_navigation_layers", { path: "Wall", layers: [1] }, "invalid_params");
      await rejected(session, "set_navigation_layers", { path: "Region", layers: ["nope"] }, "invalid_params");
      await rejected(session, "set_navigation_layers", { names: { "3d_physics": { "1": "x" } } }, "invalid_params");
      await session.ok("set_navigation_layers", { names: { "2d_navigation": { "1": "" } } });
      expect(fs.readFileSync(projectFile, "utf8")).not.toMatch(/layer_names/);
    });
  });

  describe("get_navigation_info and agents in the game", () => {
    it("reports regions, agents and problems in the editor", async () => {
      await session.ok("open_scene", { path: NAV_3D });
      await session.ok("setup_navigation_region", { name: "Region", bake: false });
      await session.ok("setup_navigation_agent", { parent: "Enemy", radius: 2, layers: [2] });
      const info = await session.ok<NavInfo>("get_navigation_info", {});
      expect(info.regions[0]).toMatchObject({ path: "Region", class: "NavigationRegion3D", enabled: true, layers: [1], polygons: 0, baked: false, source: { mode: "root_children" } });
      expect(info.agents[0]).toMatchObject({ path: "Enemy/NavigationAgent3D", radius: 2, layers: [2] });
      const problems = info.problems.map((p) => `${p.path}: ${p.problem}`);
      expect(problems).toContainEqual(expect.stringMatching(/^Region: not baked/));
      expect(problems).toContainEqual(expect.stringMatching(/^Enemy\/NavigationAgent3D: its navigation layers \[2\] match no 3D region/));
      await session.ok("set_navigation_layers", { path: "Enemy/NavigationAgent3D", layers: [1] });
      const radius = await session.ok<NavInfo>("get_navigation_info", {});
      expect(radius.problems.map((p) => p.problem)).toContainEqual(expect.stringMatching(/radius 2(\.0)? is larger than the agent_radius 0\.5 Region was baked for/));
      await rejected(session, "get_navigation_info", { from: [0, 0, 0], to: [1, 0, 1] }, "invalid_params");
      await reopenClean(session, NAV_3D);
    });

    it("3D: an agent on a baked region walks around the wall to the target; the map's path goes around it too", async () => {
      await session.ok("open_scene", { path: NAV_3D });
      await session.ok("setup_navigation_region", { name: "Region", source: SOURCE_3D, agent_radius: 0.5 });
      await session.ok("setup_navigation_agent", { parent: "Enemy", radius: 0.5, max_speed: 4, path_desired_distance: 0.5, target_desired_distance: 1 });
      await session.ok("save_scene");
      await playGame(session, NAV_3D);
      const arrived = await until("the 3D enemy to arrive", async () => {
        const read = await session.ok<Read>("get_game_node_properties", { path: "Enemy", names: ["arrived", "max_offset", "global_position"] });
        return read.properties.arrived?.value === true ? read : undefined;
      }, 30_000);
      expect(arrived.properties.max_offset?.value as number).toBeGreaterThan(4);
      const game = await session.ok<GameNav>("get_navigation_info", { game: true, from: [-6, 0, 0], to: [6, 0, 0] });
      expect(game.maps.find((m) => m.dimension === "3d")?.regions).toBe(1);
      expect(game.agents[0]).toMatchObject({ path: "Enemy/NavigationAgent3D", finished: true, reachable: true });
      expect(game.path?.reachable).toBe(true);
      expect(game.path?.length as number).toBeGreaterThan(12.5);
      expect(Math.max(...(game.path?.points ?? []).map((p) => Math.abs(nums(p)[2] as number)))).toBeGreaterThan(4);
      await session.ok("stop_scene");
      await reopenClean(session, NAV_3D);
    });

    it("2D: an agent on a baked region walks around the wall to the target; the map's path goes around it too", async () => {
      await session.ok("open_scene", { path: NAV_2D });
      await session.ok("setup_navigation_region", { name: "Region", outline: OUTLINE, source: SOURCE_2D });
      await session.ok("setup_navigation_agent", { parent: "Enemy", radius: 10, max_speed: 300, path_desired_distance: 8, target_desired_distance: 8 });
      await session.ok("save_scene");
      await playGame(session, NAV_2D);
      const arrived = await until("the 2D enemy to arrive", async () => {
        const read = await session.ok<Read>("get_game_node_properties", { path: "Enemy", names: ["arrived", "max_offset"] });
        return read.properties.arrived?.value === true ? read : undefined;
      }, 30_000);
      expect(arrived.properties.max_offset?.value as number).toBeGreaterThan(150);
      const game = await session.ok<GameNav>("get_navigation_info", { game: true, from: [-200, 0], to: [200, 0] });
      expect(game.path?.reachable).toBe(true);
      expect(Math.max(...(game.path?.points ?? []).map((p) => Math.abs(nums(p)[1] as number)))).toBeGreaterThan(150);
      await session.ok("stop_scene");
      await reopenClean(session, NAV_2D);
    });
  });
});
