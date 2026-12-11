// tilemap_setup_tileset: from one PNG to a painted map with the tools only
// (a TileSet built into the scene, or saved with save_as), edits of a
// built-in TileSet (scene history) and of a TileSet file (global history,
// shared with open scenes), its refusals, and a running game in which a
// character stands on tiles with collision and falls through tiles without.
import fs from "node:fs";
import path from "node:path";
import { afterAll, afterEach, beforeAll, describe, expect, it } from "vitest";
import { dump, editCycle, nodeBlock, rejected, reopenClean } from "../helpers/node-tools.js";
import type { ToolSession } from "../helpers/project-tools.js";
import { globalHistory, refusedUnchanged } from "../helpers/resource-tools.js";
import { RUNTIME_ALLOWED_ERRORS, playGame, startRuntimeSession } from "../helpers/runtime-tools.js";
import { gameCollision, nums, until } from "../helpers/systems-tools.js";
import { LEVEL, TERRAIN_PNG, TILES, TILES_PNG, addTilemapFixture } from "../helpers/twod-tools.js";

const PLATFORM = "res://tilemap/platform.tscn";

interface SetupResult {
  scene?: string | null;
  unsaved?: boolean;
  undo_action: string | null;
  created: boolean;
  changes: string[];
  layers?: string[];
  saved?: boolean;
  uid?: string;
  resource?: string;
  used_by_open_scenes?: string[];
  tile_set: { path: string | null; built_in: boolean; tile_size: [number, number]; sources: Array<Record<string, unknown>>; terrain_sets: unknown[]; physics_layers: unknown[]; custom_data_layers: unknown[] };
}

type CellInfo = Record<string, unknown>;

const SIDES: Record<number, string> = { 1: "right_side", 2: "bottom_side", 4: "left_side", 8: "top_side" };
/** The terrain tiles of the terrain atlas as tilemap_setup_tileset takes them. */
const terrainTiles = (terrain: string): Array<Record<string, unknown>> =>
  Array.from({ length: 16 }, (_, i) => ({
    atlas: [i % 4, Math.floor(i / 4)],
    terrain,
    peering: Object.fromEntries(Object.entries(SIDES).filter(([bit]) => i & Number(bit)).map(([, side]) => [side, terrain])),
  }));

describe("tilemap_setup_tileset", () => {
  let session: ToolSession;
  const file = (res: string): string => path.join(session.projectDir, res.replace("res://", ""));
  const text = (res: string): string => fs.readFileSync(file(res), "utf8");
  const cell = async (layer: string, at: [number, number]): Promise<CellInfo> =>
    (await session.ok<{ cells: CellInfo[] }>("tilemap_get_cell", { path: layer, cell: at })).cells[0] as CellInfo;

  beforeAll(async () => {
    session = await startRuntimeSession({ mutate: (dir) => addTilemapFixture(dir) });
  });

  afterEach(async () => {
    if (session?.editor.running) await session.raw("stop_scene");
  });

  afterAll(async () => {
    await session?.stop(RUNTIME_ALLOWED_ERRORS);
  });

  it("makes a TileSet from one PNG on a layer that has none: tiles from the opaque regions, collision on one tile", async () => {
    const { result } = await editCycle<SetupResult & { scene: string | null; unsaved: boolean }>(session, {
      scene: PLATFORM,
      call: () =>
        session.ok("tilemap_setup_tileset", {
          path: "Tiles",
          tile_size: [16, 16],
          add_atlas: { texture: TILES_PNG },
          physics: { collision_layer: [1], collision_mask: [], collision_tiles: [[0, 0]] },
        }),
      live: async (r) => {
        expect(r).toMatchObject({ created: true, layers: ["Tiles"], undo_action: "Set TileSet of Tiles" });
        expect(r.changes).toEqual([
          "added atlas source 0 (res://tilemap/tiles.png, a 4x2 grid of 16x16 pixels)",
          "created 6 tiles in source 0",
          "added physics layer 0",
          "physics layer 0 collision_mask -> []",
          "set full-tile collision on 1 tiles (physics layer 0)",
        ]);
        expect(r.tile_set).toMatchObject({ path: null, built_in: true, tile_size: [16, 16], sources: [{ id: 0, atlas_size: [4, 2], tiles_total: 6 }] });
        const info = await session.ok<{ tile_set: { sources: Array<{ tiles: Array<{ atlas: number[]; has_collision: boolean }> }> } }>("tilemap_get_info", { path: "Tiles" });
        expect(info.tile_set.sources[0]?.tiles.filter((t) => t.has_collision).map((t) => t.atlas)).toEqual([[0, 0]]);
      },
      disk: (scene) => {
        expect(scene).toMatch(/\[sub_resource type="TileSet" id="TileSet_/);
        expect(scene).toMatch(/0:0\/0\/physics_layer_0\/polygon_0\/points = PackedVector2Array\(-8, -8, 8, -8, 8, 8, -8, 8\)/);
        expect(nodeBlock(scene, "Tiles", ".")).toMatch(/tile_set = SubResource\("TileSet_/);
      },
    });
    expect(result.tile_set.physics_layers).toMatchObject([{ index: 0, collision_layer: [1], collision_mask: [] }]);
  });

  it("paints with the new tiles; in the running game a body stands on tiles with collision and falls through tiles without", async () => {
    await session.ok("open_scene", { path: PLATFORM });
    await session.ok("tilemap_fill_rect", { path: "Tiles", rect: { from: [0, 10], to: [4, 10] }, tile: { atlas: [0, 0] } });
    await session.ok("tilemap_fill_rect", { path: "Tiles", rect: { from: [10, 10], to: [14, 10] }, tile: { atlas: [1, 0] } });
    expect((await session.ok<{ rows: string[] }>("tilemap_get_used_cells", { path: "Tiles", format: "rows" })).rows).toEqual(["#####.....AAAAA"]);
    const collision = await session.ok<{ tile_layers: Array<Record<string, any>> }>("get_collision_info", {});
    expect(collision.tile_layers[0]?.physics_layers[0]).toMatchObject({ tiles_with_collision: 1, cells_with_collision: 5 });
    await session.ok("save_scene");
    await playGame(session, PLATFORM);
    const hero = await until("the hero to land on the red tiles", async () => {
      const state = await gameCollision(session, "Hero");
      return state.on_floor ? state : undefined;
    });
    expect(nums(hero.position)[1]).toBeCloseTo(154, 0);
    const ghost = await until("the ghost to fall through the green tiles", async () => {
      const state = await gameCollision(session, "Ghost");
      return (nums(state.position)[1] as number) > 400 ? state : undefined;
    });
    expect(ghost.on_floor).toBe(false);
    expect(nums((await gameCollision(session, "Hero")).position)[1]).toBeCloseTo(154, 0);
  });

  it("saves a new TileSet with save_as: the file is written, the layer uses it, undo takes it off the layer", async () => {
    await reopenClean(session, LEVEL);
    const terrain = { mode: "match_sides", terrains: [{ name: "dirt", color: "#806040" }], tiles: terrainTiles("dirt") };
    const { result } = await editCycle<SetupResult & { scene: string | null; unsaved: boolean }>(session, {
      scene: LEVEL,
      call: () => session.ok("tilemap_setup_tileset", { path: "Empty", save_as: "res://tilemap/made/dirt.tres", add_atlas: { texture: TERRAIN_PNG, create_tiles: "all" }, terrains: terrain }),
      live: async (r) => {
        expect(r).toMatchObject({ created: true, saved: true, layers: ["Empty"], tile_set: { path: "res://tilemap/made/dirt.tres", built_in: false } });
        expect(r.uid).toMatch(/^uid:\/\//);
        expect(r.changes).toEqual(expect.arrayContaining(["added terrain set 0", "terrain set 0 mode -> match_sides", "added terrain 0 (dirt) to set 0", "set terrains of 16 tiles (terrain set 0)"]));
        expect(text("res://tilemap/made/dirt.tres")).toMatch(/terrain_set_0\/terrain_0\/name = "dirt"/);
      },
      disk: (scene) => expect(nodeBlock(scene, "Empty", ".")).toMatch(/tile_set = ExtResource\(/),
    });
    expect(result.undo_action).toBe("Set TileSet of Empty");
    await session.ok("tilemap_fill_rect", { path: "Empty", rect: { position: [0, 0], size: [3, 1] }, tile: { terrain_set: 0, terrain: "dirt" } });
    expect(await cell("Empty", [1, 0])).toMatchObject({ source: 0, atlas: [1, 1], terrain: 0 });
    await session.ok("internal.undo");
    // The edit cycle undid the assignment; the written file stayed all along.
    expect(fs.existsSync(file("res://tilemap/made/dirt.tres"))).toBe(true);
    await reopenClean(session, LEVEL);
  });

  it("edits a TileSet built into the scene: one scene step, saved with the scene", async () => {
    await reopenClean(session, PLATFORM);
    await editCycle<SetupResult & { scene: string | null; unsaved: boolean }>(session, {
      scene: PLATFORM,
      call: () =>
        session.ok("tilemap_setup_tileset", {
          path: "Tiles",
          custom_data: { layers: [{ name: "kind", type: "String" }], tiles: [{ atlas: [0, 0], values: { kind: "lava" } }] },
          physics: { no_collision_tiles: [[0, 0]], collision_tiles: [[1, 0]] },
        }),
      live: async (r) => {
        expect(r).toMatchObject({ created: false, layers: ["Tiles"], undo_action: "Edit TileSet of Tiles" });
        expect(await cell("Tiles", [0, 10])).toMatchObject({ custom_data: { kind: "lava" }, has_collision: false });
        expect(await cell("Tiles", [10, 10])).toMatchObject({ custom_data: { kind: "" }, has_collision: true });
      },
      disk: (scene) => expect(scene).toMatch(/custom_data_layer_0\/name = "kind"/),
      fresh: async () => expect(await cell("Tiles", [0, 10])).toMatchObject({ custom_data: { kind: "lava" } }),
    });
  });

  it("edits a TileSet file: one global step that saves it, and open scenes use the change at once", async () => {
    await reopenClean(session, LEVEL);
    await session.ok("tilemap_set_cell", { path: "Ground", cell: [0, 0], tile: { source: 0, atlas: [2, 0] } });
    const before = text(TILES);
    const history = await globalHistory(session);
    const sceneHistory = (await dump(session)).history;
    const edited = await session.ok<SetupResult>("tilemap_setup_tileset", { tile_set: TILES, source: 0, physics: { collision_tiles: [[2, 0]] }, custom_data: { tiles: [{ atlas: [2, 0], values: { damage: 9 } }] } });
    expect(edited).toMatchObject({ created: false, resource: TILES, saved: true, undo_action: "Edit TileSet tiles.tres", used_by_open_scenes: [LEVEL] });
    expect((await globalHistory(session)).history_count).toBe(history.history_count + 1);
    expect((await dump(session)).history).toEqual(sceneHistory);
    const after = text(TILES);
    expect(after).toMatch(/2:0\/0\/physics_layer_0\/polygon_0\/points = PackedVector2Array\(-8, -8, 8, -8, 8, 8, -8, 8\)/);
    expect(after).toMatch(/2:0\/0\/custom_data_0 = 9/);
    expect(await cell("Ground", [0, 0])).toMatchObject({ has_collision: true, custom_data: { damage: 9 } });

    await session.ok("internal.undo", { history: "global" });
    expect(text(TILES)).not.toMatch(/2:0\/0\/physics_layer_0/);
    expect(await cell("Ground", [0, 0])).toMatchObject({ has_collision: false, custom_data: { damage: 0 } });
    await session.ok("internal.redo", { history: "global" });
    expect(text(TILES)).toBe(after);
    await session.restart(RUNTIME_ALLOWED_ERRORS);
    await session.ok("open_scene", { path: LEVEL });
    const info = await session.ok<{ tile_set: { sources: Array<{ tiles: Array<{ atlas: number[]; has_collision: boolean }> }> } }>("tilemap_get_info", { path: "Ground" });
    expect(info.tile_set.sources[0]?.tiles.find((t) => t.atlas[0] === 2 && t.atlas[1] === 0)?.has_collision).toBe(true);
    expect(before).not.toBe(after);
  });

  it("creates a TileSet file without a layer, edits it when it exists, and refuses to overwrite a file with save_as unasked", async () => {
    const made = await session.ok<SetupResult>("tilemap_setup_tileset", { tile_set: "res://tilemap/big.tres", tile_size: [32, 32], add_atlas: { texture: TILES_PNG, texture_region_size: [32, 32], create_tiles: [[0, 0], [1, 0]] } });
    expect(made).toMatchObject({ created: true, saved: true, undo_action: null, tile_set: { path: "res://tilemap/big.tres", tile_size: [32, 32], sources: [{ id: 0, atlas_size: [2, 1], tiles_total: 2 }] } });
    expect(made.uid).toMatch(/^uid:\/\//);
    const edited = await session.ok<SetupResult>("tilemap_setup_tileset", { tile_set: "res://tilemap/big.tres", source: 0, create_tiles: "all" });
    expect(edited).toMatchObject({ created: false, saved: false, undo_action: null, changes: [] });
    await reopenClean(session, LEVEL);
    await session.ok("add_node", { parent: ".", type: "TileMapLayer", name: "Fresh" });
    const err = await refusedUnchanged(session, "tilemap_setup_tileset", { path: "Fresh", save_as: "res://tilemap/big.tres", tile_size: [8, 8] }, ["res://tilemap/big.tres", LEVEL], "already_exists");
    expect(err.hint).toMatch(/overwrite: true/);
    const replaced = await session.ok<SetupResult>("tilemap_setup_tileset", { path: "Fresh", save_as: "res://tilemap/big.tres", overwrite: true, tile_size: [8, 8] });
    expect(replaced).toMatchObject({ created: true, saved: true, layers: ["Fresh"], tile_set: { tile_size: [8, 8], sources: [] } });
    await reopenClean(session, LEVEL);
  });

  it("refuses what it cannot do; nothing changes", async () => {
    await reopenClean(session, LEVEL);
    const files = [TILES, LEVEL];
    expect((await rejected(session, "tilemap_setup_tileset", { path: "Ground", tile_set: TILES, tile_size: [8, 8] }, "invalid_params")).message).toMatch(/Pass either path/);
    expect((await rejected(session, "tilemap_setup_tileset", {}, "invalid_params")).message).toMatch(/Pass either path/);
    expect((await rejected(session, "tilemap_setup_tileset", { path: "Ground" }, "invalid_params")).message).toMatch(/Nothing to change/);
    expect((await rejected(session, "tilemap_setup_tileset", { path: "Ground", save_as: "res://tilemap/x.tres", tile_size: [8, 8] }, "invalid_params")).message).toMatch(/already has a TileSet/);
    await rejected(session, "tilemap_setup_tileset", { path: "Empty", add_atlas: { texture: "res://tilemap/nope.png" } }, "not_found");
    await rejected(session, "tilemap_setup_tileset", { path: "Empty", add_atlas: { texture: TILES_PNG, colour: 1 } }, "invalid_params");
    await rejected(session, "tilemap_setup_tileset", { path: "Empty", add_atlas: { texture: TILES_PNG, create_tiles: [[9, 9]] } }, "invalid_params");
    await rejected(session, "tilemap_setup_tileset", { path: "Old", tile_size: [8, 8] }, "invalid_params");
    await refusedUnchanged(session, "tilemap_setup_tileset", { tile_set: TILES, source: 0, remove_tiles: [[3, 0]] }, files, "invalid_params");
    await refusedUnchanged(session, "tilemap_setup_tileset", { tile_set: TILES, physics: { layer: 5 } }, files, "invalid_params");
    await refusedUnchanged(session, "tilemap_setup_tileset", { tile_set: TILES, source: 1, terrains: { tiles: [{ atlas: [0, 0], terrain: "lava" }] } }, files, "invalid_params");
    await refusedUnchanged(session, "tilemap_setup_tileset", { tile_set: TILES, source: 1, terrains: { tiles: [{ atlas: [0, 0], terrain: 0, peering: { top_left_corner: 0 } }] } }, files, "invalid_params");
    await refusedUnchanged(session, "tilemap_setup_tileset", { tile_set: TILES, custom_data: { layers: [{ name: "thing", type: "Node" }] } }, files, "invalid_params");
    await refusedUnchanged(session, "tilemap_setup_tileset", { tile_set: TILES, custom_data: { tiles: [{ atlas: [0, 0], values: { nope: 1 } }] }, source: 0 }, files, "invalid_params");
    await refusedUnchanged(session, "tilemap_setup_tileset", { tile_set: TILES, physics: { collision_tiles: "all" } }, files, "invalid_params");
    await refusedUnchanged(session, "tilemap_setup_tileset", { tile_set: TILES_PNG, tile_size: [8, 8] }, files, "invalid_params");
  });
});
