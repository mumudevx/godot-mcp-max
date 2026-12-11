import { z } from "zod";
import { defineTool, type ToolContext } from "./manifest.js";

/**
 * Navigation tools: regions and their baked meshes, agents, navigation
 * layers and a navigation report for the editor or the running game. Every
 * scene edit is one undo step; a bake is undone by restoring the previous
 * mesh. Layer names are project settings, saved at once without undo.
 */

const DEFAULT_BAKE_TIMEOUT_MS = 30_000;
/** Time on top of a bake's own timeout for the rest of the call. */
const BAKE_MARGIN_MS = 15_000;

const handler =
  (method: string) =>
  async (args: Record<string, unknown>, ctx: ToolContext): Promise<Record<string, unknown>> =>
    ctx.editor.call<Record<string, unknown>>(method, args);

/** For calls that may bake: the editor answers after the bake. */
const bakeHandler =
  (method: string) =>
  async (args: Record<string, unknown>, ctx: ToolContext): Promise<Record<string, unknown>> => {
    const bakeMs = typeof args.timeout_ms === "number" ? args.timeout_ms : DEFAULT_BAKE_TIMEOUT_MS;
    const timeoutMs = Math.max(ctx.config.requestTimeoutMs, bakeMs + BAKE_MARGIN_MS);
    return ctx.editor.call<Record<string, unknown>>(method, args, { timeoutMs });
  };

const sceneTarget = z
  .string()
  .min(1)
  .optional()
  .describe("Scene to work on (res:// path). Default: the scene currently edited; another scene is switched to or opened.");

const LAYER_LIST =
  'A layer list is an array of layer numbers (1-32) and layer names, or {"add": [...], "remove": [...]} to change ' +
  "the current bits.";

const EDIT_RESULT =
  "Every call is one undo step and the result carries scene, unsaved and undo_action (null when nothing changed). " +
  "A call that fails changes nothing.";

const gameInstance = z.number().int().min(0).max(63).optional().describe("With game: which running game (0 = the first).");
const timeout = z
  .number()
  .int()
  .min(100)
  .max(600_000)
  .optional()
  .describe("How long to wait for a bake. Default 30000 ms. A bake that times out changes nothing.");

export const setupNavigationRegion = defineTool({
  name: "setup_navigation_region",
  toolset: "navigation",
  status: "stable",
  title: "Set up a navigation region",
  description:
    "Adds a NavigationRegion2D/3D under parent (2D or 3D from the parent, or dimension), or configures the one " +
    "at path, and bakes it (bake, default true) the way the editor's Bake button does. 2D: the walkable area is " +
    "outline (points); parsed geometry (static colliders, meshes) cuts holes in it. 3D: the walkable area comes " +
    "from the source geometry: source {mode: root_children (the region's children, default) | " +
    "group_with_children | group_explicit, group?, geometry: meshes | colliders | both}. Agent settings: " +
    "agent_radius, cell_size, and in 3D agent_height, agent_max_climb, agent_max_slope, cell_height. A new " +
    "region with mode root_children has no children yet: add the floor under it and bake with " +
    "bake_navigation_mesh, or use a group. save_as writes the mesh or polygon to a .tres the region then uses. " +
    "A bake that makes nothing is not an error: warnings name the likely cause. Result: {path, class, created, " +
    "baked?: {polygons, vertices, bounds, time_ms}, saved_as?, changes, source, warnings}. " +
    EDIT_RESULT,
  input: z.object({
    scene: sceneTarget,
    parent: z.string().min(1).optional().describe('Where to add a region, relative to the scene root. Default ".".'),
    name: z.string().min(1).optional().describe("Name of a new region. Default NavigationRegion2D/3D, made unique."),
    path: z.string().min(1).optional().describe("Configure the existing region at this path instead."),
    dimension: z.enum(["2d", "3d"]).optional().describe("When it cannot be taken from the parent."),
    outline: z.array(z.unknown()).optional().describe("2D: the walkable area, [[x, y], ...] (at least 3 points)."),
    source: z
      .object({
        mode: z.enum(["root_children", "group_with_children", "group_explicit"]).optional(),
        group: z.string().min(1).optional(),
        geometry: z.enum(["meshes", "colliders", "both"]).optional(),
      })
      .optional()
      .describe("Which nodes give the source geometry."),
    agent_radius: z.number().min(0).optional(),
    agent_height: z.number().min(0).optional().describe("3D."),
    agent_max_climb: z.number().min(0).optional().describe("3D."),
    agent_max_slope: z.number().min(0).max(90).optional().describe("3D, degrees."),
    cell_size: z.number().positive().optional().describe("Should match the map's cell size (navigation/2d|3d/default_cell_size)."),
    cell_height: z.number().positive().optional().describe("3D."),
    layers: z.unknown().optional().describe(`Navigation layers of the region. ${LAYER_LIST}`),
    enabled: z.boolean().optional(),
    bake: z.boolean().optional().describe("Bake after setting up. Default true."),
    timeout_ms: timeout,
    save_as: z.string().min(1).optional().describe("Save the navigation mesh or polygon to this .tres (must not exist)."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: bakeHandler("setup_navigation_region"),
});

export const bakeNavigationMesh = defineTool({
  name: "bake_navigation_mesh",
  toolset: "navigation",
  status: "stable",
  title: "Bake navigation",
  description:
    "Bakes one navigation region (path) or every region of the scene and waits until the bakes are finished. " +
    "Undo restores the previous meshes (one step). A region whose mesh is saved in its own file is baked alone " +
    "(pass its path): the file is saved and the step is in the editor's global history; with no path such " +
    "regions are listed under skipped. save: also save the scene. Result: {regions: [{path, polygons, " +
    "vertices, bounds, time_ms, changed, resource?}], skipped?, warnings} plus the edit fields.",
  input: z.object({
    scene: sceneTarget,
    path: z.string().min(1).optional().describe("One region; default every region of the scene."),
    timeout_ms: timeout,
    save: z.boolean().optional().describe("Save the scene after baking. Default false."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: bakeHandler("bake_navigation_mesh"),
});

export const setupNavigationAgent = defineTool({
  name: "setup_navigation_agent",
  toolset: "navigation",
  status: "stable",
  title: "Set up a navigation agent",
  description:
    "Adds a NavigationAgent2D/3D under the node that moves (parent), or configures the agent at path. The tool " +
    "does not write scripts: usage in the result says what the parent's script must do each physics frame. " +
    "Result: {path, class, created, changes, warnings, usage}. " +
    EDIT_RESULT,
  input: z.object({
    scene: sceneTarget,
    parent: z.string().min(1).optional().describe("The node that moves (a CharacterBody2D/3D usually)."),
    name: z.string().min(1).optional().describe("Name. Default NavigationAgent2D/3D, made unique."),
    path: z.string().min(1).optional().describe("Configure the existing agent at this path instead."),
    radius: z.number().min(0).optional(),
    height: z.number().min(0).optional().describe("3D."),
    max_speed: z.number().min(0).optional(),
    path_desired_distance: z.number().min(0).optional(),
    target_desired_distance: z.number().min(0).optional(),
    path_max_distance: z.number().min(0).optional(),
    avoidance: z
      .record(z.string(), z.unknown())
      .optional()
      .describe("{enabled?, neighbor_distance?, max_neighbors?, time_horizon?, time_horizon_obstacles?, layers?, mask?, priority?}."),
    layers: z.unknown().optional().describe(`Navigation layers the agent uses. ${LAYER_LIST}`),
    debug: z.boolean().optional().describe("Draw the path in the running game."),
    properties: z.record(z.string(), z.unknown()).optional().describe("Other agent properties."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("setup_navigation_agent"),
});

export const setNavigationLayers = defineTool({
  name: "set_navigation_layers",
  toolset: "navigation",
  status: "stable",
  title: "Set navigation layers",
  description:
    "Sets navigation_layers of regions, agents and links, and/or names navigation layers in the project " +
    "(saved at once, no undo). " +
    LAYER_LIST +
    " Result: {nodes: [{path, layers, layer_names, changed}], names_changed?} plus the edit fields when nodes changed.",
  input: z.object({
    scene: sceneTarget,
    path: z.string().min(1).optional(),
    paths: z.array(z.string().min(1)).max(200).optional(),
    layers: z.unknown().optional().describe("The layers."),
    names: z
      .record(z.string(), z.record(z.string(), z.string().nullable()))
      .optional()
      .describe('{"2d_navigation": {"1": "ground"}, "3d_navigation": {...}}. "" or null clears a name.'),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("set_navigation_layers"),
});

export const getNavigationInfo = defineTool({
  name: "get_navigation_info",
  toolset: "navigation",
  status: "stable",
  title: "Get navigation info",
  description:
    "Reports the navigation setup of a scene: regions {path, class, enabled, layers, layer_names, polygons, " +
    "vertices, bounds, baked, source, agent_radius, cell_size}, agents with their settings, links, obstacles, " +
    "and problems (unbaked regions, agents whose layers match no region, an agent radius larger than the " +
    "region was baked for). With game: true it reads the running game: maps (regions, agents, links, " +
    "obstacles, cell size, iteration_id), agents {path, target, finished, reachable, target_reached, " +
    "distance_to_target, next_position, path_points, parent_position}, and with from and to the map's path " +
    "{points, length, reachable, end_gap} between two points ([x, y] for 2D, [x, y, z] for 3D). Before the map's " +
    "first synchronization an agent reports only target and map_synced: false, and a path is empty with a note.",
  input: z.object({
    scene: sceneTarget,
    path: z.string().min(1).optional().describe("A node; default the whole scene."),
    game: z.boolean().optional().describe("Read the running game. Default false."),
    from: z.unknown().optional().describe("With game: path start."),
    to: z.unknown().optional().describe("With game: path end."),
    navigation_layers: z.number().int().min(0).optional().describe("With game and from/to: layer bitmask for the path. Default all."),
    instance: gameInstance,
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("get_navigation_info"),
});

export const NAVIGATION_TOOLS = [
  setupNavigationRegion,
  bakeNavigationMesh,
  setupNavigationAgent,
  setNavigationLayers,
  getNavigationInfo,
];
