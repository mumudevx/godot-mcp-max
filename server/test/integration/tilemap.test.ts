// The TileMap cell tools on a TileMapLayer with a fixture TileSet (two atlas
// sources, a match_sides terrain, a physics layer and a custom data layer):
// tilemap_set_cell, tilemap_fill_rect, tilemap_get_cell, tilemap_clear,
// tilemap_get_info and tilemap_get_used_cells, and what the physics tools
// see of tile collision. TileSet creation is in tilemap-tileset.test.ts.
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { dump, editCycle, nodeBlock, rejected, reopenClean } from "../helpers/node-tools.js";
import { ToolSession } from "../helpers/project-tools.js";
import { globalHistory } from "../helpers/resource-tools.js";
import { LEVEL, TILES, addTilemapFixture } from "../helpers/twod-tools.js";
import { slowLimit } from "../helpers/slow.js";

type Cell = [number, number];

interface CellEdit {
  scene: string | null;
  unsaved: boolean;
  undo_action: string | null;
  path: string;
  changed_cells: number;
  also_changed?: Cell[];
  also_changed_total?: number;
  used_rect: { position: Cell; size: Cell };
  set?: number;
  erased?: number;
  rect?: { position: Cell; size: Cell };
  time_ms?: number;
  seed?: number;
}

interface CellInfo {
  cell: Cell;
  empty: boolean;
  source?: number;
  atlas?: Cell;
  alternative?: number;
  flip_h?: boolean;
  flip_v?: boolean;
  transpose?: boolean;
  terrain_set?: number;
  terrain?: number;
  custom_data?: Record<string, unknown>;
  has_collision?: boolean;
  missing?: boolean;
  local_position: string;
}

interface UsedCells {
  path: string;
  cells?: Array<{ cell: Cell; source: number; atlas: Cell; alternative: number; flip_h?: boolean; flip_v?: boolean; transpose?: boolean }>;
  total: number;
  truncated?: boolean;
  rows?: string[];
  legend?: Record<string, unknown>;
  origin?: Cell;
  used_rect: { position: Cell; size: Cell };
}

const RED = { source: 0, atlas: [0, 0] };
const GREEN = { source: 0, atlas: [1, 0] };
const BLUE = { source: 0, atlas: [2, 0] };
const YELLOW = { source: 0, atlas: [0, 1] };
const GROUND = { terrain_set: 0, terrain: "ground" };

/** The terrain atlas tile that connects to the given sides (bits right 1, bottom 2, left 4, top 8). */
const terrainTile = (bits: number): Cell => [bits % 4, Math.floor(bits / 4)];

describe("tilemap cell tools", () => {
  let session: ToolSession;
  const cells = async (layer = "Ground", extra: Record<string, unknown> = {}): Promise<UsedCells> =>
    session.ok<UsedCells>("tilemap_get_used_cells", { path: layer, limit: 100000, ...extra });
  const cell = async (at: Cell, layer = "Ground"): Promise<CellInfo> =>
    (await session.ok<{ cells: CellInfo[] }>("tilemap_get_cell", { path: layer, cell: at })).cells[0] as CellInfo;

  /** Undoes the last scene step and checks the cells are back exactly as before the edit. */
  async function undoTo(before: UsedCells, layer = "Ground"): Promise<void> {
    await session.ok("internal.undo");
    expect(await cells(layer)).toEqual(before);
  }

  beforeAll(async () => {
    session = await ToolSession.start((dir) => addTilemapFixture(dir));
    await session.ok("open_scene", { path: LEVEL });
  });

  afterAll(async () => {
    await session?.stop();
  });

  describe("tilemap_get_info", () => {
    it("describes the layer and its TileSet: sources, tiles, terrains, physics and custom data", async () => {
      const info = await session.ok<Record<string, any>>("tilemap_get_info", { path: "Ground" });
      expect(info).toMatchObject({ path: "Ground", class: "TileMapLayer", enabled: true, collision_enabled: true, used_cells: 0, problems: [] });
      expect(info.tile_set).toMatchObject({ path: TILES, built_in: false, tile_size: [16, 16], tile_shape: "square", tile_layout: "stacked" });
      const [tiles, terrain] = info.tile_set.sources;
      expect(tiles).toMatchObject({ id: 0, type: "atlas", texture: "res://tilemap/tiles.png", texture_region_size: [16, 16], atlas_size: [4, 2], tiles_total: 6 });
      expect(tiles.tiles.map((t: { atlas: Cell }) => t.atlas)).toEqual([[0, 0], [0, 1], [1, 0], [1, 1], [2, 0], [3, 1]]);
      expect(tiles.tiles[0]).toMatchObject({ atlas: [0, 0], size_in_atlas: [1, 1], alternatives: [0], has_collision: true, custom_data: { damage: 5 } });
      expect(tiles.tiles.find((t: { atlas: Cell }) => t.atlas[0] === 1 && t.atlas[1] === 1).alternatives).toEqual([0, 1]);
      expect(terrain).toMatchObject({ id: 1, atlas_size: [4, 4], tiles_total: 16 });
      expect(terrain.tiles.find((t: { atlas: Cell }) => t.atlas[0] === 3 && t.atlas[1] === 3)).toMatchObject({ terrain_set: 0, terrain: 0 });
      expect(info.tile_set.terrain_sets).toEqual([{ index: 0, mode: "match_sides", terrains: [{ name: "ground", color: "Color(0.6, 0.45, 0.25, 1)" }] }]);
      expect(info.tile_set.physics_layers).toMatchObject([{ index: 0, collision_layer: [1], collision_mask: [1] }]);
      expect(info.tile_set.custom_data_layers).toEqual([{ index: 0, name: "damage", type: "int" }]);
      const short = await session.ok<Record<string, any>>("tilemap_get_info", { path: "Ground", include_tiles: false });
      expect(short.tile_set.sources[0].tiles).toBeUndefined();
    });

    it("reports a layer without a TileSet with the recipe, and refuses a TileMap and other nodes", async () => {
      const empty = await session.ok<Record<string, any>>("tilemap_get_info", { path: "Empty" });
      expect(empty.tile_set).toBeNull();
      expect(empty.problems).toEqual([{ problem: "no_tile_set", message: "The layer has no TileSet.", hint: expect.stringContaining("tilemap_setup_tileset") }]);
      const old = await rejected(session, "tilemap_get_info", { path: "Old" }, "invalid_params");
      expect(old.message).toMatch(/TileMap, the node Godot 4\.3 deprecated/);
      expect(old.hint).toMatch(/Extract TileMap layers as individual TileMapLayer nodes/);
      const marker = await rejected(session, "tilemap_get_info", { path: "Marker" }, "invalid_params");
      expect(marker.message).toMatch(/Marker is a Node2D/);
      await rejected(session, "tilemap_get_info", { path: "Nope" }, "not_found");
    });
  });

  describe("tilemap_set_cell", () => {
    it("paints one cell at negative coordinates: one undo step; saved and loaded as painted", async () => {
      const { result } = await editCycle<CellEdit>(session, {
        scene: LEVEL,
        call: () => session.ok<CellEdit>("tilemap_set_cell", { path: "Ground", cell: [-3, -2], tile: RED }),
        live: async (r) => {
          expect(r).toMatchObject({ path: "Ground", set: 1, erased: 0, changed_cells: 1, used_rect: { position: [-3, -2], size: [1, 1] } });
          expect(r.also_changed).toBeUndefined();
          expect(await cell([-3, -2])).toMatchObject({
            cell: [-3, -2], empty: false, source: 0, atlas: [0, 0], alternative: 0, flip_h: false, custom_data: { damage: 5 }, has_collision: true,
            local_position: "Vector2(-40, -24)",
          });
        },
        disk: (text) => expect(nodeBlock(text, "Ground", ".")).toMatch(/tile_map_data = PackedByteArray\(/),
        fresh: async () => expect(await cell([-3, -2])).toMatchObject({ source: 0, atlas: [0, 0] }),
      });
      expect(result.undo_action).toBe("Set cell [-3, -2] on Ground");
      // Back to an empty saved layer for the other tests.
      await session.ok("tilemap_clear", { path: "Ground", confirm: true });
      await session.ok("save_scene");
    });

    it("round-trips every tile form: alternatives, flips, transpose, a terrain tile and erasing", async () => {
      await reopenClean(session, LEVEL);
      const before = await cells();
      const edit = await session.ok<CellEdit>("tilemap_set_cell", {
        path: "Ground",
        cells: [
          { cell: [0, 0], tile: GREEN },
          { cell: [1, 0], tile: { source: 0, atlas: [1, 1], alternative: 1 } },
          { cell: [2, 0], tile: { ...BLUE, flip_h: true, flip_v: true } },
          { cell: [3, 0], tile: { ...YELLOW, transpose: true } },
          { cell: [4, 0], tile: { terrain_set: 0, terrain: 0 } },
          { cell: [5, 0], tile: null },
        ],
      });
      expect(edit).toMatchObject({ set: 5, erased: 0, changed_cells: 5 });
      const read = (await session.ok<{ cells: CellInfo[] }>("tilemap_get_cell", { path: "Ground", cells: [[0, 0], [1, 0], [2, 0], [3, 0], [4, 0], [5, 0]] })).cells;
      expect(read[0]).toMatchObject({ source: 0, atlas: [1, 0], alternative: 0, has_collision: true });
      expect(read[1]).toMatchObject({ atlas: [1, 1], alternative: 1, flip_h: false });
      expect(read[2]).toMatchObject({ atlas: [2, 0], alternative: 0, flip_h: true, flip_v: true, transpose: false });
      expect(read[3]).toMatchObject({ atlas: [0, 1], transpose: true, flip_h: false });
      expect(read[4]).toMatchObject({ source: 1, atlas: terrainTile(0), terrain_set: 0, terrain: 0 });
      expect(read[5]).toEqual({ cell: [5, 0], empty: true, local_position: "Vector2(88, 8)" });
      const listed = await cells();
      expect(listed.cells?.find((c) => c.cell[0] === 2)).toMatchObject({ flip_h: true, flip_v: true });
      // Erasing counts only cells that held a tile.
      const erased = await session.ok<CellEdit>("tilemap_set_cell", { path: "Ground", cells: [{ cell: [0, 0], tile: null }, { cell: [9, 9], tile: null }] });
      expect(erased).toMatchObject({ set: 0, erased: 1, changed_cells: 1 });
      // Nothing to change: no undo step.
      const history = (await dump(session)).history;
      const same = await session.ok<CellEdit>("tilemap_set_cell", { path: "Ground", cell: [1, 0], tile: { source: 0, atlas: [1, 1], alternative: 1 } });
      expect(same).toMatchObject({ changed_cells: 0, undo_action: null });
      expect((await dump(session)).history).toEqual(history);
      await session.ok("internal.undo");
      await undoTo(before);
    });

    it("paints terrain cells and reports the neighbours the terrain changed", async () => {
      await reopenClean(session, LEVEL);
      const first = await session.ok<CellEdit>("tilemap_set_cell", { path: "Ground", cell: [10, 0], tile: GROUND });
      expect(first).toMatchObject({ changed_cells: 1 });
      expect((await cell([10, 0])).atlas).toEqual(terrainTile(0));
      const before = await cells();
      const second = await session.ok<CellEdit>("tilemap_set_cell", { path: "Ground", cell: [11, 0], tile: GROUND });
      expect(second).toMatchObject({ set: 1, changed_cells: 2, also_changed: [[10, 0]] });
      expect((await cell([10, 0])).atlas).toEqual(terrainTile(1));
      expect((await cell([11, 0])).atlas).toEqual(terrainTile(4));
      await undoTo(before);
      // A path draws a line: each cell connects to the next.
      await session.ok("tilemap_set_cell", {
        path: "Ground",
        terrain_mode: "path",
        cells: [[20, 0], [20, 1], [21, 1]].map((c) => ({ cell: c, tile: GROUND })),
      });
      expect((await cell([20, 0])).atlas).toEqual(terrainTile(2));
      expect((await cell([20, 1])).atlas).toEqual(terrainTile(8 + 1));
      expect((await cell([21, 1])).atlas).toEqual(terrainTile(4));
    });

    it("refuses tiles the TileSet does not have, naming what it has; nothing changes", async () => {
      await reopenClean(session, LEVEL);
      const missing = await rejected(session, "tilemap_set_cell", { path: "Ground", cell: [0, 0], tile: { source: 0, atlas: [3, 0] } }, "invalid_params");
      expect(missing.message).toBe("Source 0 has no tile at atlas [3, 0].");
      expect(missing.hint).toMatch(/The atlas grid is 4x2 with 6 tiles; the nearest: \[\[2,0\],/);
      expect(missing.data).toMatchObject({ source: 0, atlas: [3, 0], atlas_size: [4, 2], tiles_total: 6 });
      const outside = await rejected(session, "tilemap_set_cell", { path: "Ground", cell: [0, 0], tile: { source: 0, atlas: [9, 9] } }, "invalid_params");
      expect(outside.data).toMatchObject({ atlas_size: [4, 2] });
      const which = await rejected(session, "tilemap_set_cell", { path: "Ground", cell: [0, 0], tile: { atlas: [0, 0] } }, "invalid_params");
      expect(which.message).toMatch(/2 atlas sources; tile\.source must name one/);
      expect(which.data).toMatchObject({ sources: [{ id: 0, texture: "res://tilemap/tiles.png" }, { id: 1, texture: "res://tilemap/terrain.png" }] });
      await rejected(session, "tilemap_set_cell", { path: "Ground", cell: [0, 0], tile: { source: 7, atlas: [0, 0] } }, "invalid_params");
      const alternative = await rejected(session, "tilemap_set_cell", { path: "Ground", cell: [0, 0], tile: { ...RED, alternative: 2 } }, "invalid_params");
      expect(alternative.hint).toMatch(/Its alternatives: \[0\]/);
      const terrain = await rejected(session, "tilemap_set_cell", { path: "Ground", cell: [0, 0], tile: { terrain_set: 0, terrain: "water" } }, "invalid_params");
      expect(terrain.hint).toMatch(/0 \(ground\)/);
      await rejected(session, "tilemap_set_cell", { path: "Ground", cell: [0, 0], tile: { source: 0, terrain_set: 0, terrain: 0 } }, "invalid_params");
      await rejected(session, "tilemap_set_cell", { path: "Ground", cell: [0, 0], tile: { ...RED, colour: "red" } }, "invalid_params");
      await rejected(session, "tilemap_set_cell", { path: "Ground", cell: [0.5, 0], tile: RED }, "invalid_params");
      await rejected(session, "tilemap_set_cell", { path: "Ground", cell: [0, 0] }, "invalid_params");
      await rejected(session, "tilemap_set_cell", { path: "Ground", cell: [0, 0], tile: RED, cells: [] }, "invalid_params");
      const many = Array.from({ length: 10001 }, (_, i) => ({ cell: [i, 0], tile: RED }));
      expect((await rejected(session, "tilemap_set_cell", { path: "Ground", cells: many }, "invalid_params")).message).toMatch(/at most 10000/);
      // One bad entry fails the whole call.
      await rejected(session, "tilemap_set_cell", { path: "Ground", cells: [{ cell: [0, 0], tile: RED }, { cell: [1, 0], tile: { source: 0, atlas: [3, 0] } }] }, "invalid_params");
      const noSet = await rejected(session, "tilemap_set_cell", { path: "Empty", cell: [0, 0], tile: { atlas: [0, 0] } }, "invalid_params");
      expect(noSet.message).toMatch(/Empty has no TileSet/);
      expect(noSet.hint).toMatch(/tilemap_setup_tileset.*add_atlas/);
      const old = await rejected(session, "tilemap_set_cell", { path: "Old", cell: [0, 0], tile: RED }, "invalid_params");
      expect(old.hint).toMatch(/Extract TileMap layers/);
    });
  });

  describe("tilemap_fill_rect", () => {
    it("fills a rectangle with one tile: one undo step; saved and loaded", async () => {
      await reopenClean(session, LEVEL);
      await editCycle<CellEdit>(session, {
        scene: LEVEL,
        call: () => session.ok<CellEdit>("tilemap_fill_rect", { path: "Decor", rect: { from: [2, 3], to: [-1, 1] }, tile: YELLOW }),
        live: async (r) => {
          expect(r).toMatchObject({ rect: { position: [-1, 1], size: [4, 3] }, changed_cells: 12, used_rect: { position: [-1, 1], size: [4, 3] } });
          expect(typeof r.time_ms).toBe("number");
          expect((await cells("Decor")).total).toBe(12);
        },
        fresh: async () => expect((await cells("Decor")).total).toBe(12),
      });
      await session.ok("tilemap_clear", { path: "Decor", confirm: true });
      await session.ok("save_scene");
    });

    it("repeats a pattern, fills at random repeatably by seed, draws an outline and keeps painted cells with only_empty", async () => {
      await reopenClean(session, LEVEL);
      await session.ok("tilemap_fill_rect", { path: "Ground", rect: { position: [0, 0], size: [5, 3] }, pattern: [[RED, GREEN], [BLUE, null]] });
      const rows = await cells("Ground", { format: "rows" });
      expect(rows.rows).toEqual(["#A#A#", "B.B.B", "#A#A#"]);
      expect(rows.legend).toEqual({
        ".": "empty",
        "#": { source: 0, atlas: [0, 0], alternative: 0 },
        A: { source: 0, atlas: [1, 0], alternative: 0 },
        B: { source: 0, atlas: [2, 0], alternative: 0 },
      });
      expect(rows.origin).toEqual([0, 0]);

      const random = { path: "Decor", rect: { position: [0, 0], size: [20, 20] }, random: [{ tile: RED, weight: 3 }, { tile: GREEN }, { tile: null }], seed: 42 };
      const first = await session.ok<CellEdit>("tilemap_fill_rect", random);
      expect(first.seed).toBe(42);
      const map = await cells("Decor");
      const reds = map.cells?.filter((c) => c.atlas[0] === 0).length ?? 0;
      const greens = map.cells?.filter((c) => c.atlas[0] === 1).length ?? 0;
      expect(reds).toBeGreaterThan(greens);
      expect(map.total).toBeLessThan(400);
      await session.ok("internal.undo");
      expect((await cells("Decor")).total).toBe(0);
      await session.ok("tilemap_fill_rect", random);
      expect(await cells("Decor")).toEqual(map);
      const unseeded = await session.ok<CellEdit>("tilemap_fill_rect", { ...random, seed: undefined, path: "Decor" });
      expect(typeof unseeded.seed).toBe("number");

      await reopenClean(session, LEVEL);
      const outline = await session.ok<CellEdit>("tilemap_fill_rect", { path: "Ground", rect: { from: [0, 0], to: [3, 2] }, tile: RED, outline: true });
      expect(outline.changed_cells).toBe(10);
      expect((await cells("Ground", { format: "rows" })).rows).toEqual(["####", "#..#", "####"]);
      const filled = await session.ok<CellEdit>("tilemap_fill_rect", { path: "Ground", rect: { from: [0, 0], to: [3, 2] }, tile: GREEN, only_empty: true });
      expect(filled.changed_cells).toBe(2);
      expect((await cells("Ground", { format: "rows" })).rows).toEqual(["####", "#AA#", "####"]);
    });

    it("fills a terrain block whose tiles connect, and refuses rectangles above the limits", async () => {
      await reopenClean(session, LEVEL);
      const filled = await session.ok<CellEdit>("tilemap_fill_rect", { path: "Ground", rect: { position: [0, 0], size: [3, 3] }, tile: GROUND });
      expect(filled.changed_cells).toBe(9);
      expect((await cell([0, 0])).atlas).toEqual(terrainTile(1 + 2));
      expect((await cell([1, 1])).atlas).toEqual(terrainTile(15));
      expect((await cell([2, 2])).atlas).toEqual(terrainTile(4 + 8));
      const outline = await session.ok<CellEdit>("tilemap_fill_rect", { path: "Ground", rect: { position: [10, 0], size: [3, 3] }, tile: GROUND, outline: true, terrain_mode: "path" });
      expect(outline.changed_cells).toBe(8);
      expect((await cell([11, 0])).atlas).toEqual(terrainTile(1 + 4));
      expect((await cell([11, 1])).empty).toBe(true);

      const big = await rejected(session, "tilemap_fill_rect", { path: "Ground", rect: { position: [0, 0], size: [1025, 1024] }, tile: RED }, "invalid_params");
      expect(big.message).toMatch(/covers 1049600 cells; one call fills at most 1048576/);
      expect(big.data).toEqual({ cells: 1049600, limit: 1048576 });
      const terrain = await rejected(session, "tilemap_fill_rect", { path: "Ground", rect: { position: [0, 0], size: [300, 300] }, tile: GROUND }, "invalid_params");
      expect(terrain.message).toMatch(/terrain fill covers at most 65536 cells/);
      await rejected(session, "tilemap_fill_rect", { path: "Ground", rect: { position: [0, 0], size: [0, 3] }, tile: RED }, "invalid_params");
      await rejected(session, "tilemap_fill_rect", { path: "Ground", rect: { from: [0, 0] }, tile: RED }, "invalid_params");
      await rejected(session, "tilemap_fill_rect", { path: "Ground", rect: { from: [0, 0], to: [1, 1] }, tile: RED, pattern: [[RED]] }, "invalid_params");
      await rejected(session, "tilemap_fill_rect", { path: "Ground", rect: { from: [0, 0], to: [1, 1] }, pattern: [[RED, GREEN], [RED]] }, "invalid_params");
      await rejected(session, "tilemap_fill_rect", { path: "Ground", rect: { from: [0, 0], to: [1, 1] }, pattern: [[GROUND]] }, "invalid_params");
      await rejected(session, "tilemap_fill_rect", { path: "Ground", rect: { from: [0, 0], to: [1, 1] }, random: [{ tile: RED, weight: 0 }] }, "invalid_params");
      await rejected(session, "tilemap_fill_rect", { path: "Ground", rect: { from: [0, 0], to: [1, 1] } }, "invalid_params");
    });

    it("fills 250 000 cells in one step quickly; undo restores the map exactly", async () => {
      await reopenClean(session, LEVEL);
      await session.ok("tilemap_set_cell", { path: "Ground", cells: [{ cell: [-5, -5], tile: BLUE }, { cell: [600, 3], tile: GREEN }] });
      const before = await cells("Ground");
      const started = Date.now();
      const filled = await session.ok<CellEdit>("tilemap_fill_rect", { path: "Ground", rect: { position: [0, 0], size: [500, 500] }, tile: RED });
      const elapsed = Date.now() - started;
      expect(filled.changed_cells).toBe(250_000);
      expect(filled.time_ms).toBeLessThan(slowLimit(5000));
      expect(elapsed).toBeLessThan(slowLimit(10_000));
      console.log(`tilemap_fill_rect 250000 cells: time_ms ${filled.time_ms}, round trip ${elapsed} ms`);
      expect((await session.ok<UsedCells>("tilemap_get_used_cells", { path: "Ground", limit: 1 })).total).toBe(250_002);
      await undoTo(before);
      await session.ok("internal.redo");
      expect((await session.ok<UsedCells>("tilemap_get_used_cells", { path: "Ground", limit: 1 })).total).toBe(250_002);
      await reopenClean(session, LEVEL);
    });
  });

  describe("tilemap_get_cell and tilemap_get_used_cells", () => {
    it("finds the cell at a local or global position, and lists and filters cells", async () => {
      await reopenClean(session, LEVEL);
      await session.ok("tilemap_fill_rect", { path: "Ground", rect: { from: [0, 0], to: [3, 1] }, pattern: [[RED, GREEN]] });
      expect((await session.ok<{ cells: CellInfo[] }>("tilemap_get_cell", { path: "Ground", at_position: [24, 8] })).cells).toMatchObject([{ cell: [1, 0], atlas: [1, 0] }]);
      expect((await session.ok<{ cells: CellInfo[] }>("tilemap_get_cell", { path: "Ground", at_position: [-1, -1], global: true })).cells).toMatchObject([{ cell: [-1, -1], empty: true }]);
      const all = await cells();
      expect(all).toMatchObject({ total: 8, truncated: false, used_rect: { position: [0, 0], size: [4, 2] } });
      expect(all.cells?.map((c) => c.cell)).toEqual([[0, 0], [1, 0], [2, 0], [3, 0], [0, 1], [1, 1], [2, 1], [3, 1]]);
      const greens = await cells("Ground", { tile: { atlas: [1, 0] } });
      expect(greens.cells?.map((c) => c.cell)).toEqual([[1, 0], [3, 0], [1, 1], [3, 1]]);
      const limited = await session.ok<UsedCells>("tilemap_get_used_cells", { path: "Ground", limit: 3, rect: { from: [0, 0], to: [3, 0] } });
      expect(limited).toMatchObject({ total: 4, truncated: true });
      expect(limited.cells).toHaveLength(3);
      const rows = await cells("Ground", { format: "rows", rect: { from: [-1, 0], to: [4, 0] } });
      expect(rows).toMatchObject({ rows: [".#A#A."], origin: [-1, 0] });
      await rejected(session, "tilemap_get_used_cells", { path: "Ground", format: "rows", rect: { position: [0, 0], size: [257, 1] } }, "invalid_params");
      await rejected(session, "tilemap_get_used_cells", { path: "Ground", tile: { atlas: [1, 0], color: 1 } }, "invalid_params");
      await rejected(session, "tilemap_get_cell", { path: "Ground", cell: [0, 0], at_position: [0, 0] }, "invalid_params");
      await rejected(session, "tilemap_get_cell", { path: "Ground" }, "invalid_params");
    });
  });

  describe("tilemap_clear", () => {
    it("clears a rectangle, cells of one tile, or everything with confirm", async () => {
      await reopenClean(session, LEVEL);
      await session.ok("tilemap_fill_rect", { path: "Ground", rect: { from: [0, 0], to: [3, 1] }, pattern: [[RED, GREEN]] });
      await editCycle<CellEdit>(session, {
        scene: LEVEL,
        call: () => session.ok<CellEdit>("tilemap_clear", { path: "Ground", rect: { from: [0, 0], to: [1, 1] } }),
        live: async (r) => {
          expect(r).toMatchObject({ erased: 4, used_rect: { position: [2, 0], size: [2, 2] } });
          expect((await cells("Ground", { format: "rows" })).rows).toEqual(["#A", "#A"]);
        },
        restart: false,
      });
      expect(await session.ok("tilemap_clear", { path: "Ground", tile: { source: 0, atlas: [1, 0] } })).toMatchObject({ erased: 2 });
      expect((await cells()).total).toBe(2);
      const refused = await rejected(session, "tilemap_clear", { path: "Ground" }, "invalid_params");
      expect(refused.message).toMatch(/erases 2 cells; pass confirm: true/);
      expect(await session.ok("tilemap_clear", { path: "Ground", confirm: true })).toMatchObject({ erased: 2, used_rect: { size: [0, 0] } });
      // An empty layer clears without confirm and without an undo step.
      expect(await session.ok("tilemap_clear", { path: "Ground" })).toMatchObject({ erased: 0, undo_action: null });
      await session.ok("save_scene");
    });
  });

  describe("stale cells and tile collision", () => {
    it("reports cells whose tile the TileSet lost, and erases them by tile", async () => {
      await reopenClean(session, LEVEL);
      await session.ok("tilemap_set_cell", { path: "Ground", cells: [{ cell: [0, 0], tile: BLUE }, { cell: [1, 0], tile: RED }] });
      const history = await globalHistory(session);
      const removed = await session.ok<{ undo_action: string }>("tilemap_setup_tileset", { tile_set: TILES, source: 0, remove_tiles: [[2, 0]] });
      expect(removed.undo_action).toBe("Edit TileSet tiles.tres");
      const info = await session.ok<{ problems: Array<Record<string, unknown>> }>("tilemap_get_info", { path: "Ground" });
      expect(info.problems).toEqual([
        expect.objectContaining({ problem: "stale_cells", count: 1, cells: [{ cell: [0, 0], reason: "source 0 has no tile at [2, 0]" }] }),
      ]);
      expect(await cell([0, 0])).toMatchObject({ source: 0, atlas: [2, 0], missing: true });
      expect(await session.ok("tilemap_clear", { path: "Ground", tile: { source: 0, atlas: [2, 0] } })).toMatchObject({ erased: 1 });
      await session.ok("internal.undo", { history: "global" });
      expect((await globalHistory(session)).history_count).toBe(history.history_count + 1);
    });

    it("get_collision_info lists tile layers and their collision; set_physics_layers points to the tilemap way", async () => {
      await reopenClean(session, LEVEL);
      await session.ok("tilemap_fill_rect", { path: "Ground", rect: { from: [0, 0], to: [3, 0] }, pattern: [[RED, BLUE]] });
      await session.ok("add_node", { parent: ".", type: "CharacterBody2D", name: "Hero" });
      const info = await session.ok<{ tile_layers: Array<Record<string, any>>; pairs: Array<Record<string, unknown>>; problems: Array<{ path: string; problem: string }> }>("get_collision_info", {});
      const ground = info.tile_layers.find((l) => l.path === "Ground");
      expect(ground).toMatchObject({
        class: "TileMapLayer",
        collision_enabled: true,
        tile_set: TILES,
        physics_layers: [{ index: 0, layer: [1], mask: [1], tiles_with_collision: 2, cells_with_collision: 2 }],
        layer_bits: 1,
      });
      expect(info.pairs).toContainEqual({ a: "Hero", b: "Ground", a_detects_b: true, b_detects_a: true });
      const refused = await rejected(session, "set_physics_layers", { path: "Ground", layer: [2] }, "invalid_params");
      expect(refused.hint).toMatch(/tilemap_setup_tileset \{"path": "Ground", "physics"/);
      const layers = await session.ok<{ "2d": Array<{ layer: number; on?: string[] }> }>("get_physics_layers", {});
      expect(layers["2d"].find((l) => l.layer === 1)?.on).toEqual(expect.arrayContaining(["Ground"]));
    });
  });
});
