# TileMap

Painting and reading the cells of a `TileMapLayer`, and making its TileSet from a PNG. All tools are in the `tilemap` toolset and need Godot 4.5 or newer.

| Tool | Status | Purpose |
|---|---|---|
| [`tilemap_setup_tileset`](#tilemap_setup_tileset) | stable | A TileSet from a PNG: atlas tiles, collision, terrains, custom data. |
| [`tilemap_set_cell`](#tilemap_set_cell) | stable | Set or erase one cell or up to 10000, terrains included. |
| [`tilemap_fill_rect`](#tilemap_fill_rect) | stable | Fill a rectangle or its outline: one tile, a pattern, random tiles or a terrain. |
| [`tilemap_get_cell`](#tilemap_get_cell) | stable | Cells with their tile, terrain, custom data and collision, or the cell at a position. |
| [`tilemap_clear`](#tilemap_clear) | stable | Erase a rectangle or the cells of one tile. |
| [`tilemap_get_info`](#tilemap_get_info) | stable | A layer and its TileSet, with problems. |
| [`tilemap_get_used_cells`](#tilemap_get_used_cells) | stable | Painted cells as a list or as a text picture. |

`tilemap_setup_tileset` is not in the parity list of [TOOLS.md](../TOOLS.md): the resource tools cannot address a TileSet's per-tile properties (`0:0/0/physics_layer_0/polygon_0/points` and the like), so without it a PNG could not become a painted map with tools only.

Examples are real results from a headless Godot 4.7.2 editor with the tilemap fixture (`test/fixtures/tilemap/`, copied to `res://tilemap/`): `tiles.png` (a 4 x 2 grid of 16 px tiles: red, green, blue, empty; yellow, magenta, empty, cyan; each with a darker 1 px frame), `terrain.png` (16 tiles of a `match_sides` terrain), `tiles.tres` (source 0 from `tiles.png` with full collision on `0:0` and `1:0` and an int custom data layer `damage`; source 1 from `terrain.png` with terrain set 0, terrain `ground`), and `level.tscn` (TileMapLayers `Ground` and `Decor` using `tiles.tres`, `Empty` without a TileSet, a deprecated `TileMap` called `Old`, and a `Node2D` `Marker`).

## Cells, tiles and undo

- **TileMapLayer only.** The tools work on `TileMapLayer` nodes. A `TileMap` (the node Godot 4.3 deprecated) is refused with the editor's way to convert it: select it, open the TileMap panel and choose "Extract TileMap layers as individual TileMapLayer nodes" in its toolbar menu.
- **A tile** is `{"source"?, "atlas": [x, y], "alternative"?, "flip_h"?, "flip_v"?, "transpose"?}` for an atlas tile (`source` may be left out when the TileSet has one atlas source), `{"terrain_set": n, "terrain": n or name}` for terrain painting, `{"source"?, "scene": id}` for a tile of a scenes collection, or `null` to erase. A tile the TileSet does not have is refused naming the sources, the atlas size and the tiles near the asked coordinates.
- **Terrain painting** goes through Godot's own terrain functions (`set_cells_terrain_connect`, or `set_cells_terrain_path` with `terrain_mode: "path"`), which also change neighbouring cells so their edges fit. Those cells are listed in `also_changed`. `ignore_empty_terrains` (default true) leaves neighbours without a terrain alone.
- **One undo step per call.** A cell edit records the layer's whole `tile_map_data` before and after (12 bytes per cell), so undo and redo give back exactly the same cells in the same order, also after terrain painting changed neighbours. A call that changes nothing adds no step (`undo_action` null). A call that fails changes nothing.
- **Limits.** `tilemap_set_cell`: 10000 cells per call (4096 terrain cells). `tilemap_fill_rect`: 1048576 cells (1024 x 1024; 65536 for a terrain fill); measured on the test machine (an Apple laptop in use by its owner), a fill of 100 cells took 1 ms in the editor, 10000 cells about 60 ms (undo 6 ms), 250000 cells 0.6 to 1.4 s (undo about 0.1 s); `tilemap_set_cell` with 10000 cells took about 150 ms round trip. The test allows 5 s. `tilemap_get_cell`: 1000 cells. `tilemap_get_used_cells`: `limit` up to 100000 cells, rows at most 256 x 256.
- **A layer without a TileSet** is refused with the recipe: `tilemap_setup_tileset` with `add_atlas` makes one from a PNG.

## tilemap_setup_tileset

Makes or changes a TileSet. Address it with `path` (a layer: its TileSet, or a new one for a layer without), or `tile_set` (a `.tres` file to edit, or to create when missing). With `path`, `save_as` saves a new TileSet to its own file instead of building it into the scene.

| Input | Meaning |
|---|---|
| `tile_size`, `tile_shape`, `tile_layout`, `tile_offset_axis` | The grid (default 16 x 16 square). |
| `add_atlas` | `{texture, id?, texture_region_size?, margins?, separation?, create_tiles?, use_texture_padding?}`: an atlas source cut into tiles. `create_tiles` is `opaque` (default: every grid cell that is not fully transparent), `all`, `none` or a list of `[x, y]`. |
| `source` | The atlas source the options below work on (default the only one, or the one `add_atlas` made). |
| `create_tiles`, `remove_tiles` | More tiles in the source, or tiles to remove. |
| `physics` | `{layer?, collision_layer?, collision_mask?, collision_tiles?, no_collision_tiles?}`: a physics layer (layer numbers or names as in [`set_physics_layers`](Physics.md#set_physics_layers)) and tiles that get (or lose) a full-cell collision polygon (`"all"` or a list). |
| `terrains` | `{set?, mode?, terrains?: [{name, color?}], tiles?: [{atlas, terrain, peering?}]}`: a terrain set and its terrains, and the tiles' terrain with peering bits such as `{"right_side": "dirt"}` (names or indices; `null` or -1 for none). |
| `custom_data` | `{layers?: [{name, type}], tiles?: [{atlas, values}]}`. |
| `overwrite` | Replace an existing file at `save_as` or a new `tile_set` path. |

Undo depends on where the TileSet lives:

- **Built into the scene** (a layer's own TileSet): the edited copy replaces it on every layer of the scene that shares it, in one step of the scene's history.
- **A file**: the file is saved and the editor's loaded copy is updated in place, so open scenes see it at once; one step in the editor's global history (undo saves the old state). A new file (`save_as`, or a new `tile_set`) is written without undo; giving it to the layer is a scene step.

A call that changes nothing returns `undo_action: null`. A call that fails changes nothing.

```json
{"path": "Empty", "tile_size": [16, 16], "add_atlas": {"texture": "res://tilemap/tiles.png"}, "physics": {"collision_layer": [1], "collision_tiles": [[0, 0], [1, 0]]}}
```

```json
{
  "created": true,
  "changes": ["added atlas source 0 (res://tilemap/tiles.png, a 4x2 grid of 16x16 pixels)", "created 6 tiles in source 0", "added physics layer 0", "set full-tile collision on 2 tiles (physics layer 0)"],
  "layers": ["Empty"],
  "tile_set": {"path": null, "built_in": true, "tile_size": [16, 16], "tile_shape": "square", "tile_layout": "stacked", "tile_offset_axis": "horizontal",
               "sources": [{"id": 0, "type": "atlas", "texture": "res://tilemap/tiles.png", "texture_region_size": [16, 16], "margins": [0, 0], "separation": [0, 0], "atlas_size": [4, 2], "tiles_total": 6}],
               "terrain_sets": [], "physics_layers": [{"index": 0, "collision_layer": [1], "collision_layer_names": [""], "collision_mask": [1], "collision_mask_names": [""]}],
               "navigation_layers": [], "occlusion_layers": [], "custom_data_layers": []},
  "scene": "res://tilemap/level.tscn", "unsaved": true, "undo_action": "Set TileSet of Empty"
}
```

A file with a terrain and a custom data layer:

```json
{"path": "Empty", "save_as": "res://tilemap/dirt.tres", "add_atlas": {"texture": "res://tilemap/terrain.png", "create_tiles": "all"},
 "terrains": {"mode": "match_sides", "terrains": [{"name": "dirt", "color": "#806040"}], "tiles": [{"atlas": [0, 0], "terrain": "dirt", "peering": {}}, {"atlas": [1, 0], "terrain": "dirt", "peering": {"right_side": "dirt"}}]},
 "custom_data": {"layers": [{"name": "slippery", "type": "bool"}], "tiles": [{"atlas": [1, 0], "values": {"slippery": true}}]}}
```

```json
{
  "created": true,
  "changes": ["added atlas source 0 (res://tilemap/terrain.png, a 4x4 grid of 16x16 pixels)", "created 16 tiles in source 0", "added terrain set 0", "terrain set 0 mode -> match_sides",
              "added terrain 0 (dirt) to set 0", "set terrains of 2 tiles (terrain set 0)", "added custom data layer slippery (bool)", "set custom data on 1 tiles"],
  "saved": true, "uid": "uid://c3tvyk2iqeo30", "layers": ["Empty"],
  "tile_set": {"path": "res://tilemap/dirt.tres", "built_in": false, "...": "...", "terrain_sets": [{"index": 0, "mode": "match_sides", "terrains": [{"name": "dirt", "color": "Color(0.5019608, 0.3764706, 0.2509804, 1)"}]}],
               "custom_data_layers": [{"index": 0, "name": "slippery", "type": "bool"}]},
  "scene": "res://tilemap/level.tscn", "unsaved": true, "undo_action": "Set TileSet of Empty"
}
```

Refusals: an image that is not imported as a texture, a source id already taken (`already_exists`), tiles outside the atlas grid, an existing file without `overwrite` (`already_exists`), `save_as` for a layer that already has a TileSet, a terrain or peering bit the mode does not have, a custom data value of the wrong type.

## tilemap_set_cell

`cell` with `tile`, or `cells: [{cell, tile}, ...]` painted in order. Inputs also: `terrain_mode`, `ignore_empty_terrains`. Result: `set`, `erased`, `changed_cells`, `also_changed` (terrain neighbours, up to 500; `also_changed_total` when more), `used_rect` and the edit fields.

```json
{"path": "Ground", "cell": [2, 3], "tile": {"source": 0, "atlas": [0, 0]}}
```

```json
{"path": "Ground", "set": 1, "erased": 0, "changed_cells": 1, "used_rect": {"position": [2, 3], "size": [1, 1]}, "scene": "res://tilemap/level.tscn", "unsaved": true, "undo_action": "Set cell [2, 3] on Ground"}
```

A tile the source does not have:

```json
{"code": "invalid_params", "message": "Source 0 has no tile at atlas [2, 1].",
 "hint": "The atlas grid is 4x2 with 6 tiles; the nearest: [[2,0],[1,1],[3,1],[1,0],[0,1],[0,0]]. Make tiles with tilemap_setup_tileset (create_tiles).",
 "data": {"source": 0, "atlas": [2, 1], "atlas_size": [4, 2], "near": [[2, 0], [1, 1], [3, 1], [1, 0], [0, 1], [0, 0]], "tiles_total": 6}}
```

## tilemap_fill_rect

`rect` is `{"from": [x, y], "to": [x, y]}` (inclusive) or `{"position": [x, y], "size": [w, h]}`. Fill with one of `tile`, `pattern` (rows of tiles repeated from the rectangle's top-left; atlas or scene tiles and `null`), or `random` (`[{tile, weight?}]`; `seed` makes it repeatable and the seed used is returned). `outline: true` paints only the border, clockwise from the top-left (with a terrain and `terrain_mode: "path"` that draws a terrain outline). `only_empty: true` keeps painted cells. Result: `rect`, `changed_cells`, `also_changed`, `used_rect`, `time_ms`, `seed` and the edit fields.

```json
{"path": "Ground", "rect": {"from": [0, 5], "to": [9, 6]}, "pattern": [[{"source": 0, "atlas": [0, 0]}, {"source": 0, "atlas": [1, 0]}]]}
```

```json
{"path": "Ground", "rect": {"position": [0, 5], "size": [10, 2]}, "changed_cells": 20, "used_rect": {"position": [0, 3], "size": [10, 4]}, "time_ms": 0, "scene": "res://tilemap/level.tscn", "unsaved": true, "undo_action": "Fill 10x2 cells on Ground"}
```

Random tiles, a quarter of the cells left empty:

```json
{"path": "Decor", "rect": {"position": [0, 0], "size": [8, 2]}, "random": [{"tile": {"source": 0, "atlas": [2, 0]}, "weight": 3}, {"tile": null}], "seed": 7}
```

gives `"seed": 7, "changed_cells": 11`. A terrain fill, `{"tile": {"terrain_set": 0, "terrain": "ground"}}` over 4 x 2 cells, picks the edge and corner tiles of the terrain (see the rows picture below).

## tilemap_get_cell

`cell`, `cells` (up to 1000), or `at_position` (`[x, y]` local to the layer, or global with `global: true`). Each cell: `cell`, `empty`, `local_position` (the cell centre in the layer), and for a painted cell `source`, `atlas`, `alternative`, `flip_h`, `flip_v`, `transpose`, `terrain_set`/`terrain` (terrain tiles), `scene` (scene tiles), `custom_data` (every data layer), `has_collision`, and `missing` when the cell points at a tile the TileSet no longer has.

```json
{"path": "Ground", "cells": [[0, 5], [2, 9], [50, 50]]}
```

```json
{"path": "Ground", "cells": [
  {"cell": [0, 5], "empty": false, "local_position": "Vector2(8, 88)", "source": 0, "atlas": [0, 0], "alternative": 0, "flip_h": false, "flip_v": false, "transpose": false, "custom_data": {"damage": 5}, "has_collision": true},
  {"cell": [2, 9], "empty": false, "local_position": "Vector2(40, 152)", "source": 1, "atlas": [3, 1], "alternative": 0, "flip_h": false, "flip_v": false, "transpose": false, "terrain_set": 0, "terrain": 0, "custom_data": {"damage": 0}, "has_collision": false},
  {"cell": [50, 50], "empty": true, "local_position": "Vector2(808, 808)"}
]}
```

## tilemap_clear

Erases the cells in `rect`, the cells matching `tile` (a filter: `{source?, atlas?, alternative?, terrain_set?, terrain?, scene?}`; every key given must match, and it may name tiles the TileSet no longer has, which is how stale cells are cleaned up), or both. Erasing a whole non-empty layer needs `confirm: true`. Result: `erased`, `used_rect` and the edit fields.

```json
{"path": "Ground", "rect": {"from": [0, 5], "to": [4, 6]}}
```

```json
{"path": "Ground", "erased": 10, "used_rect": {"position": [0, 3], "size": [10, 8]}, "scene": "res://tilemap/level.tscn", "unsaved": true, "undo_action": "Clear 10 cells on Ground"}
```

Without `rect` and `tile`: `{"code": "invalid_params", "message": "Clearing all of Ground erases 19 cells; pass confirm: true to do it.", "hint": "Or limit it with rect or tile."}`.

## tilemap_get_info

The layer (`enabled`, `collision_enabled`, `used_cells`, `used_rect`) and its TileSet: the grid, the sources with their tiles (`atlas`, `size_in_atlas`, `alternatives`, terrain and peering bits, `has_collision`, `custom_data`), terrain sets, physics, navigation, occlusion and custom data layers. `include_tiles: false` leaves the tile lists out; `limit` (default 500) caps the tiles listed over all sources together (`tiles_truncated` marks a cut list). `problems` names a missing TileSet (with the recipe), a missing texture, a source without tiles, and stale cells (cells that point at tiles the set no longer has, with examples).

```json
{"path": "Ground", "limit": 4}
```

```json
{
  "path": "Ground", "class": "TileMapLayer", "enabled": true, "collision_enabled": true,
  "tile_set": {"path": "res://tilemap/tiles.tres", "built_in": false, "tile_size": [16, 16], "...": "...",
    "sources": [
      {"id": 0, "type": "atlas", "texture": "res://tilemap/tiles.png", "atlas_size": [4, 2], "tiles_total": 6, "tiles_truncated": true, "tiles": [
        {"atlas": [0, 0], "size_in_atlas": [1, 1], "alternatives": [0], "has_collision": true, "custom_data": {"damage": 5}},
        {"atlas": [0, 1], "size_in_atlas": [1, 1], "alternatives": [0], "has_collision": false, "custom_data": {"damage": 0}},
        {"atlas": [1, 0], "size_in_atlas": [1, 1], "alternatives": [0], "has_collision": true, "custom_data": {"damage": 0}},
        {"atlas": [1, 1], "size_in_atlas": [1, 1], "alternatives": [0, 1], "has_collision": false, "custom_data": {"damage": 0}}]},
      {"id": 1, "type": "atlas", "texture": "res://tilemap/terrain.png", "atlas_size": [4, 4], "tiles_total": 16, "tiles_truncated": true, "tiles": []}],
    "terrain_sets": [{"index": 0, "mode": "match_sides", "terrains": [{"name": "ground", "color": "Color(0.6, 0.45, 0.25, 1)"}]}],
    "physics_layers": [{"index": 0, "collision_layer": [1], "collision_layer_names": [""], "collision_mask": [1], "collision_mask_names": [""]}],
    "custom_data_layers": [{"index": 0, "name": "damage", "type": "int"}]},
  "used_cells": 19, "used_rect": {"position": [0, 3], "size": [10, 8]}, "problems": []
}
```

The deprecated node:

```json
{"code": "invalid_params", "message": "Old is a TileMap, the node Godot 4.3 deprecated; the tilemap tools work on TileMapLayer nodes.",
 "hint": "Convert it in the editor: select the TileMap, open the TileMap panel at the bottom and choose \"Extract TileMap layers as individual TileMapLayer nodes\" in its toolbar menu (the tool icon), then address the new layers. Or add a TileMapLayer with add_node."}
```

## tilemap_get_used_cells

The painted cells in row order, optionally only in `rect` or matching `tile` (a filter). `format: "cells"` (default) lists `{cell, source, atlas, alternative}` up to `limit` (default 2000) with `total` and `truncated`. `format: "rows"` draws the map as text (at most 256 x 256 cells): one character per cell, `.` for empty, and a `legend`; `origin` is the cell of the first character.

```json
{"path": "Ground", "format": "rows"}
```

```json
{
  "path": "Ground", "total": 29, "used_rect": {"position": [0, 3], "size": [10, 8]}, "origin": [0, 3],
  "rows": ["..#.......", "..........", "#A#A#A#A#A", "#A#A#A#A#A", "..........", "..........", "BCCD......", "EFFG......"],
  "legend": {".": "empty", "#": {"source": 0, "atlas": [0, 0], "alternative": 0}, "A": {"source": 0, "atlas": [1, 0], "alternative": 0},
             "B": {"source": 1, "atlas": [3, 0], "alternative": 0}, "C": {"source": 1, "atlas": [3, 1], "alternative": 0}, "D": {"source": 1, "atlas": [2, 1], "alternative": 0},
             "E": {"source": 1, "atlas": [1, 2], "alternative": 0}, "F": {"source": 1, "atlas": [1, 3], "alternative": 0}, "G": {"source": 1, "atlas": [0, 3], "alternative": 0}}
}
```

(The single tile, the pattern fill and the terrain fill of the examples above: the terrain picked its corner and edge tiles `B` to `G`.)

## Collision of tile layers

[`get_collision_info`](Physics.md#get_collision_info) lists the scene's TileMapLayers in `tile_layers`: per physics layer of the TileSet, its layer and mask, how many tiles have collision and how many painted cells use them, and problems (a TileSet without a physics layer, a layer with collision turned off). Tile layers take part in the layer and mask `pairs` with the scene's bodies. [`set_physics_layers`](Physics.md#set_physics_layers) refuses a TileMapLayer (its layers belong to the TileSet) and names the `tilemap_setup_tileset` call that sets them.

## Worked example

A platform level from one PNG, with the tools only (the [M7a acceptance test](../../server/test/integration/m7a-acceptance.test.ts)); `res://m7a/tiles.png` is the fixture's 4 x 2 atlas:

1. `create_scene {"path": "res://m7a/level.tscn", "root_type": "Node2D", "root_name": "Level"}` and `add_node {"parent": ".", "type": "TileMapLayer", "name": "Ground"}`.
2. `tilemap_setup_tileset {"path": "Ground", "save_as": "res://m7a/tiles.tres", "tile_size": [16, 16], "add_atlas": {"texture": "res://m7a/tiles.png"}, "physics": {"collision_layer": [1], "collision_tiles": "all"}}`: six tiles (the two empty grid cells get none), all solid.
3. `tilemap_fill_rect {"path": "Ground", "rect": {"from": [0, 20], "to": [59, 20]}, "tile": {"atlas": [0, 0]}}`: a floor 60 tiles wide at y 320 to 336. A wall: `tilemap_fill_rect {"path": "Ground", "rect": {"from": [0, 14], "to": [0, 19]}, "tile": {"atlas": [1, 0]}}`.
4. `get_collision_info {}` shows `Ground` with `cells_with_collision` equal to the painted cells.
5. A character: `add_node {"parent": ".", "type": "CharacterBody2D", "name": "Player", "properties": {"position": [200, 280]}, "script": "res://m7a/player.gd"}` (a script with gravity, `move_and_slide()` and `Input.get_axis("ui_left", "ui_right")`), then `setup_collision {"path": "Player", "shape": "rectangle", "size": [12, 12]}`.
6. Play the scene: the character lands on the tiles at y 314. The HUD and the joystick that walk it are in the [UI example](UI.md#worked-example).

## Tests

`tilemap` (tilemap fixture, headless) runs every cell tool through the edit cycle (one undo step, undo and redo give the same layer data, save, and a fresh editor loads it): single cells, batches, terrain painting with neighbours, patterns, random fills with a seed, outlines, `only_empty`, the limits, clearing by rectangle and by tile, stale cells, reading cells and positions, both formats of the used cells, and every refusal (no TileSet with the recipe, the deprecated `TileMap`, unknown tiles with the nearest ones). `tilemap-tileset` makes TileSets built in and as files (global undo, open scenes updated), terrains and custom data, and in the running game a body stands on tiles with collision and falls through tiles without. The windowed `m7a-pixels` test checks that painted tiles show in their atlas colours at their cells.
