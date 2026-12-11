import { z } from "zod";
import { defineTool, type ToolContext } from "./manifest.js";

/**
 * TileMap tools: paint, read and clear cells of a TileMapLayer, and set up
 * its TileSet. A cell edit is one step in the scene's undo history (the
 * layer's tile_map_data before and after). The deprecated TileMap node is
 * refused with the editor's way to extract its layers.
 */

const handler =
  (method: string, timeoutMs?: number) =>
  async (args: Record<string, unknown>, ctx: ToolContext): Promise<Record<string, unknown>> =>
    ctx.editor.call<Record<string, unknown>>(method, args, timeoutMs ? { timeoutMs } : undefined);

const sceneTarget = z
  .string()
  .min(1)
  .optional()
  .describe("Scene to work on (res:// path). Default: the scene currently edited; another scene is switched to or opened.");

const layerPath = z.string().min(1).describe("Path of a TileMapLayer in the scene, relative to the root.");

const cell = z.array(z.number().int()).length(2).describe("[x, y] map coordinates (may be negative).");

const tile = z
  .union([z.record(z.string(), z.unknown()), z.null()])
  .describe(
    'A tile: {"source"?: id (default the only atlas source), "atlas": [x, y], "alternative"?: n, "flip_h"?, ' +
      '"flip_v"?, "transpose"?}, or {"terrain_set": n, "terrain": n or name}, or {"source"?, "scene": id} for a ' +
      "scenes-collection source, or null to erase.",
  );

const rect = z
  .record(z.string(), z.unknown())
  .describe('{"from": [x, y], "to": [x, y]} (inclusive) or {"position": [x, y], "size": [w, h]}.');

const filter = z
  .record(z.string(), z.unknown())
  .describe('A cell filter: {"source"?, "atlas"?: [x, y], "alternative"?, "terrain_set"?, "terrain"?, "scene"?}; every key given must match.');

const terrainMode = z
  .enum(["connect", "path"])
  .optional()
  .describe("For terrain tiles: connect (default, set_cells_terrain_connect) or path (set_cells_terrain_path: cells in order form a line).");

const EDIT_RESULT =
  "One step in the scene's undo history (none when nothing changed); the result carries scene, unsaved and undo_action. " +
  "A call that fails changes nothing.";

const NO_TILESET =
  "A layer without a TileSet is refused with the recipe: tilemap_setup_tileset with add_atlas makes one from a PNG.";

export const tilemapSetCell = defineTool({
  name: "tilemap_set_cell",
  toolset: "tilemap",
  status: "stable",
  title: "Set tilemap cells",
  description:
    "Sets or erases one cell (cell with tile) or up to 10000 (cells: [{cell, tile}], at most 4096 terrain cells). " +
    "Terrain tiles go through Godot's terrain painting, which also changes neighbouring cells to fit: those are " +
    "listed in also_changed. A tile that is not in the TileSet is refused naming the sources, the atlas size and " +
    "the tiles near the asked coordinates. " +
    NO_TILESET +
    " Result: {path, set, erased, changed_cells, also_changed?: [[x, y], ...] (up to 500; also_changed_total " +
    "when more), used_rect}. " +
    EDIT_RESULT,
  input: z.object({
    scene: sceneTarget,
    path: layerPath,
    cell: cell.optional().describe("One cell; pass tile with it."),
    tile: tile.optional(),
    cells: z
      .array(z.object({ cell, tile }))
      .min(1)
      .max(10000)
      .optional()
      .describe("Several cells, painted in order."),
    terrain_mode: terrainMode,
    ignore_empty_terrains: z
      .boolean()
      .optional()
      .describe("Terrain painting: leave neighbours that have no terrain alone (default true)."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("tilemap_set_cell"),
});

export const tilemapFillRect = defineTool({
  name: "tilemap_fill_rect",
  toolset: "tilemap",
  status: "stable",
  title: "Fill a rectangle of tilemap cells",
  description:
    "Fills a rectangle of cells (or only its border with outline, clockwise from the top-left, which with " +
    "terrain_mode path draws a terrain outline) with one tile, a pattern repeated from the rectangle's top-left, " +
    "or random tiles by weight (seed makes it repeatable; the seed used is returned). only_empty keeps painted " +
    "cells. At most 1048576 cells (1024 x 1024) per call, 65536 for a terrain fill. A 250000-cell fill took 0.6 to 1.4 s on the test machine " +
    "(10000 cells: about 60 ms). " +
    NO_TILESET +
    " Result: {path, rect: {position, size}, changed_cells, also_changed?, used_rect, time_ms, seed?}. " +
    EDIT_RESULT,
  input: z.object({
    scene: sceneTarget,
    path: layerPath,
    rect,
    tile: tile.optional(),
    pattern: z.array(z.array(tile).min(1).max(64)).min(1).max(64).optional().describe("Rows of tiles: [[tile, ...], ...]."),
    random: z
      .array(z.object({ tile, weight: z.number().positive().optional() }))
      .min(1)
      .max(256)
      .optional()
      .describe("Tiles to pick from at random; weight defaults to 1."),
    seed: z.number().int().optional().describe("Seed of a random fill."),
    outline: z.boolean().optional().describe("Only the border of the rectangle."),
    only_empty: z.boolean().optional().describe("Only cells that are empty now."),
    terrain_mode: terrainMode,
    ignore_empty_terrains: z.boolean().optional(),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("tilemap_fill_rect", 120_000),
});

export const tilemapGetCell = defineTool({
  name: "tilemap_get_cell",
  toolset: "tilemap",
  status: "stable",
  title: "Read tilemap cells",
  description:
    "Reads one cell, up to 1000 cells, or the cell at a position (at_position; local to the layer, or global " +
    "with global: true). Result: {path, cells: [{cell, empty, source?, atlas?, alternative?, flip_h?, flip_v?, " +
    "transpose?, scene?, terrain_set?, terrain?, custom_data?: {layer: value}, has_collision?, missing?: why a " +
    "painted cell has no tile in the TileSet, local_position (the cell centre in the layer)}]}.",
  input: z.object({
    scene: sceneTarget,
    path: layerPath,
    cell: cell.optional(),
    cells: z.array(cell).min(1).max(1000).optional(),
    at_position: z.array(z.number()).length(2).optional().describe("[x, y]: which cell is at this position."),
    global: z.boolean().optional().describe("at_position is a global position (default: local to the layer)."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("tilemap_get_cell"),
});

export const tilemapClear = defineTool({
  name: "tilemap_clear",
  toolset: "tilemap",
  status: "stable",
  title: "Clear tilemap cells",
  description:
    "Erases the cells in rect, or the cells matching tile (a filter, which may name tiles the TileSet no longer " +
    "has), or both. Erasing every cell of a non-empty layer needs confirm: true. Result: {path, erased, used_rect}. " +
    EDIT_RESULT,
  input: z.object({
    scene: sceneTarget,
    path: layerPath,
    rect: rect.optional(),
    tile: filter.optional(),
    confirm: z.boolean().optional().describe("Required to erase the whole layer (no rect and no tile)."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("tilemap_clear"),
});

export const tilemapGetInfo = defineTool({
  name: "tilemap_get_info",
  toolset: "tilemap",
  status: "stable",
  title: "Describe a tilemap layer and its TileSet",
  description:
    "Reads a TileMapLayer and its TileSet. Result: {path, class, enabled, collision_enabled, tile_set: {path?, " +
    "tile_size, tile_shape, tile_layout, tile_offset_axis, sources: [{id, type (atlas or scenes), texture?, " +
    "texture_region_size?, margins?, separation?, atlas_size?, tiles: [{atlas, size_in_atlas, alternatives, " +
    "terrain_set?, terrain?, peering?, has_collision?, custom_data?}], tiles_total, scenes?}], terrain_sets: " +
    "[{index, mode, terrains: [{name, color}]}], physics_layers: [{index, collision_layer, collision_mask}], " +
    "navigation_layers, occlusion_layers, custom_data_layers: [{name, type}]} or null, used_cells, used_rect, " +
    "problems: [{problem: no_tile_set (with the recipe) | missing_texture | no_tiles | stale_cells (cells that " +
    "point at tiles the set no longer has, with examples), ...}]}. Read only.",
  input: z.object({
    scene: sceneTarget,
    path: layerPath,
    include_tiles: z.boolean().optional().describe("List each source's tiles (default true)."),
    limit: z.number().int().min(1).max(4096).optional().describe("Most tiles listed, over all sources together (default 500)."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("tilemap_get_info"),
});

export const tilemapGetUsedCells = defineTool({
  name: "tilemap_get_used_cells",
  toolset: "tilemap",
  status: "stable",
  title: "List painted tilemap cells",
  description:
    "Lists the painted cells in row order, optionally only in rect or matching tile (a filter). format cells " +
    "(default): {path, cells: [{cell, source, atlas, alternative, flip_h?, flip_v?, transpose?}], total, " +
    "truncated, used_rect}. format rows (a text picture of the map, at most 256 x 256): {path, rows: [\"..##A.\", " +
    '...], legend: {".": "empty", "#": {source, atlas, alternative}, ...}, origin: [x, y] (the cell of the first ' +
    "character), total, used_rect}. Read only.",
  input: z.object({
    scene: sceneTarget,
    path: layerPath,
    tile: filter.optional(),
    rect: rect.optional(),
    limit: z.number().int().min(1).max(100000).optional().describe("Cells listed (default 2000)."),
    format: z.enum(["cells", "rows"]).optional(),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("tilemap_get_used_cells"),
});

export const tilemapSetupTileset = defineTool({
  name: "tilemap_setup_tileset",
  toolset: "tilemap",
  status: "stable",
  title: "Create or edit a TileSet",
  description:
    "Makes or changes the TileSet of a layer (path) or a TileSet file (tile_set), so one PNG becomes a painted " +
    "map with tools only: add_atlas cuts a texture into tiles (by default only the regions that are not fully " +
    "transparent), physics gives tiles full-cell collision on a physics layer, terrains declares terrain sets " +
    "and assigns tiles, custom_data adds data layers and values. A layer without a TileSet gets a new one, " +
    "built into the scene or saved with save_as. A TileSet built into the scene is replaced by the edited copy " +
    "on every layer that shares it (one step in the scene's history). A TileSet file is saved and the editor's " +
    "copy updated in place, so open scenes see it at once (one step in the editor's global history). A new " +
    "file is written without undo; an existing one needs overwrite. Result: {tile_set: {path?, tile_size, " +
    "sources, terrain_sets, physics_layers, custom_data_layers}, created, changes: [text], layers?, saved?, " +
    "uid?, used_by_open_scenes?} plus the edit fields. A call that fails changes nothing.",
  input: z.object({
    scene: sceneTarget,
    path: layerPath.optional().describe("A TileMapLayer: edit its TileSet, or give it a new one."),
    tile_set: z.string().min(1).optional().describe("A TileSet file (.tres) to edit, or to create when missing."),
    save_as: z.string().min(1).optional().describe("With path, for a layer without a TileSet: save the new TileSet to this file."),
    overwrite: z.boolean().optional(),
    tile_size: z.array(z.number().int().min(1)).length(2).optional().describe("[w, h] in pixels (default [16, 16])."),
    tile_shape: z.enum(["square", "isometric", "half_offset_square", "hexagon"]).optional(),
    tile_layout: z.enum(["stacked", "stacked_offset", "stairs_right", "stairs_down", "diamond_right", "diamond_down"]).optional(),
    tile_offset_axis: z.enum(["horizontal", "vertical"]).optional(),
    add_atlas: z
      .object({
        texture: z.string().min(1).describe("res:// path of an image."),
        id: z.number().int().min(0).optional().describe("Source id (default the next free one)."),
        texture_region_size: z.array(z.number().int().min(1)).length(2).optional().describe("Default the tile size."),
        margins: z.array(z.number().int().min(0)).length(2).optional(),
        separation: z.array(z.number().int().min(0)).length(2).optional(),
        create_tiles: z
          .union([z.enum(["opaque", "all", "none"]), z.array(z.array(z.number().int()).length(2))])
          .optional()
          .describe("Which grid cells become tiles: opaque (default), all, none, or a list of [x, y]."),
        use_texture_padding: z.boolean().optional(),
      })
      .optional(),
    source: z.number().int().min(0).optional().describe("The atlas source the tile options below work on (default the only one, or the one add_atlas made)."),
    create_tiles: z
      .union([z.enum(["opaque", "all"]), z.array(z.array(z.number().int()).length(2))])
      .optional()
      .describe("Create more tiles in the source."),
    remove_tiles: z.array(z.array(z.number().int()).length(2)).optional().describe("Atlas coordinates of tiles to remove."),
    physics: z
      .object({
        layer: z.number().int().min(0).optional().describe("Physics layer index (default 0; the next index adds one)."),
        collision_layer: z.unknown().optional().describe("Layer numbers or names, as in set_physics_layers."),
        collision_mask: z.unknown().optional(),
        collision_tiles: z.union([z.literal("all"), z.array(z.array(z.number().int()).length(2))]).optional().describe("Tiles that get a full-cell collision polygon."),
        no_collision_tiles: z.union([z.literal("all"), z.array(z.array(z.number().int()).length(2))]).optional().describe("Tiles whose collision is removed."),
      })
      .optional(),
    terrains: z
      .object({
        set: z.number().int().min(0).optional().describe("Terrain set index (default 0; the next index adds one)."),
        mode: z.enum(["match_corners_and_sides", "match_corners", "match_sides"]).optional(),
        terrains: z.array(z.object({ name: z.string().min(1), color: z.unknown().optional() })).optional(),
        tiles: z
          .array(z.object({ atlas: z.array(z.number().int()).length(2), terrain: z.unknown(), peering: z.record(z.string(), z.unknown()).optional() }))
          .optional()
          .describe('Tiles of the terrain set: peering bits as {"right_side": terrain, "bottom_right_corner": ...}; -1 or null for none.'),
      })
      .optional(),
    custom_data: z
      .object({
        layers: z.array(z.object({ name: z.string().min(1), type: z.string().min(1) })).optional(),
        tiles: z.array(z.object({ atlas: z.array(z.number().int()).length(2), values: z.record(z.string(), z.unknown()) })).optional(),
      })
      .optional(),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("tilemap_setup_tileset", 60_000),
});

export const TILEMAP_TOOLS = [
  tilemapSetCell,
  tilemapFillRect,
  tilemapGetCell,
  tilemapClear,
  tilemapGetInfo,
  tilemapGetUsedCells,
  tilemapSetupTileset,
];
