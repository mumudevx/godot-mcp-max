# M7a spec: TileMap and Theme & UI

Thirteen new tools in two new toolsets: `tilemap` (6) and `ui` (7). Scene tools take `scene?` like the node tools, make one undo step per call and return the edit fields. Theme files follow the file-resource rules (global undo history, the saver, the loaded copy shared by open scenes). Use the existing code paths (`PropertyAccess`, `ValueParser`, `VisualBatch`, the `$new` value form). Conventions as in the existing code and earlier specs.

## 1. Things to find out first

Write the answers in the report.

1. **TileMapLayer and TileSet.** How a TileSet stores sources (atlas with texture, tile size, margins, separation; scenes collection), atlas coordinates and alternative tiles, terrain sets and terrains, physics, navigation, occlusion and custom data layers. The deprecated `TileMap` node against `TileMapLayer`: the tools work on TileMapLayer; given a TileMap they say so and name the editor's "Extract TileMap layers" way, or work on one of its layers through `layer` if that is safe: decide and document.
2. **Cell edits and undo.** How to make one undo step for many cells cheaply (the `tile_map_data` byte array before and after, or per cell), how large an edit stays fast (measure 100, 10 000 and 250 000 cells), and how the 2D editor and the TileMap panel react to tool edits.
3. **Terrains.** `set_cells_terrain_connect` and `set_cells_terrain_path`: what they need in the TileSet, what they do to neighbouring cells, and how to report cells changed beyond the ones asked for.
4. **Making a TileSet from nothing.** What the smallest working TileSet is (a texture, an atlas source, `create_tile` per region), so that a test and a user can go from one PNG to a painted map with tools only. The parity list has no "create tileset" tool: decide how `tilemap_get_info` and the resource tools (`create_resource`, `edit_resource`, `$new`) cover it, and where they cannot, add the missing ability to a tilemap tool as an option (for example `tilemap_set_cell`/`tilemap_fill_rect` refusing with an exact recipe, or `tilemap_get_info {"create_tileset": {...}}` is NOT acceptable: reads stay reads). If a seventh tool is the honest answer, say so in the report and do not add it without that note.
5. **Physics on tiles.** M6b's `set_physics_layers` refuses a TileMapLayer with a hint about TileSet physics layers. Make that path work or point to the tilemap way, and make `get_collision_info`/`get_physics_layers` see tile collisions.
6. **Themes.** How a Theme stores colours, constants, fonts, font sizes, icons and styleboxes per type; type variations (`theme_type_variation`), the default theme and the project theme (`gui/theme/custom`), per-control overrides (`theme_override_*`), and how the editor and open scenes pick up a changed theme file. The StyleBox classes and their properties.
7. **Controls.** Anchors and offsets, layout presets, size flags, containers (which properties a container takes over from its children and the warnings the editor shows), minimum size, focus neighbours, mouse filter, and how the existing `set_anchor_preset` relates to `setup_control`.
8. **Virtual joystick.** Godot 4.7 has no built-in virtual joystick node (check; if a version in range has one, use it there). Decide what the tool creates: a small self-contained scene and script written into the project (where, with what name, never overwriting a user file without `overwrite`), which emits input map actions through `Input.parse_input_event` or `Input.action_press` with strength, works with touch and with the mouse for testing, and can be proved in a running game with the existing input tools (touch simulation is not a tool yet: add what the proof needs to the bridge, or drive it with the mouse).

## 2. TileMap tools

Cells are `[x, y]` map coordinates. A tile is `{"source"?: id (default: the only source, or refused naming them), "atlas": [x, y], "alternative"?: n}`, or `{"terrain_set", "terrain"}`, or `{"scene": id}` for a scenes-collection source, or `null` to erase.

### `tilemap_set_cell`
Input: `path` (a TileMapLayer), `cell` with `tile`, or `cells: [{"cell", "tile"}]` (up to a documented limit), `terrain_mode?` (`connect` default, `path`) for terrain tiles, `ignore_empty_terrains?`.
Result: `{"path", "set", "erased", "changed_cells": n, "also_changed"?: [<neighbours a terrain edit changed>], "used_rect"}`. A tile that does not exist in the TileSet is refused naming what exists (sources, the atlas size, the tiles near the asked coordinates). A layer without a TileSet is refused with the recipe from question 4.

### `tilemap_fill_rect`
Input: `path`, `rect: {"from": [x, y], "to": [x, y]}` (inclusive) or `{"position", "size"}`, `tile` (one tile, or `pattern: [[tile, ...], ...]` repeated over the rectangle, or `random: [{"tile", "weight"?}]` with `seed?`), `outline?` (only the border), `terrain_mode?`, `only_empty?`.
Result: `{"path", "rect", "changed_cells", "used_rect", "time_ms"}`. A rectangle above the documented limit is refused naming the limit.

### `tilemap_get_cell`
Input: `path`, `cell` or `cells`, or `at_position` (a local or global position: which cell is there).
Result: `{"cells": [{"cell", "empty", "source"?, "atlas"?, "alternative"?, "terrain_set"?, "terrain"?, "custom_data"?, "flip_h"?, "flip_v"?, "transpose"?, "local_position"}]}`.

### `tilemap_clear`
Input: `path`, `rect?` (default everything, which needs `confirm: true` when the layer is not empty), `tile?` (erase only cells with this tile).
Result: `{"path", "erased", "used_rect"}`.

### `tilemap_get_info`
Input: `path`, `include_tiles` (default true; `limit`).
Result: `{"path", "class", "enabled", "tile_set": {"path"?, "tile_size", "tile_shape", "tile_layout", "sources": [{"id", "type", "texture"?, "texture_region_size"?, "atlas_size"?, "tiles": [{"atlas", "size_in_atlas", "alternatives", "terrain_set"?, "terrain"?, "has_collision"?}], "tiles_total"}], "terrain_sets": [{"mode", "terrains": [{"name", "color"}]}], "physics_layers", "navigation_layers", "occlusion_layers", "custom_data_layers"}, "used_cells", "used_rect", "problems": [<no tile set, cells that point at tiles the set no longer has, a texture that is missing>]}`.

### `tilemap_get_used_cells`
Input: `path`, `tile?` (filter by source, atlas, alternative or terrain), `rect?`, `limit` (default 2000), `format` (`cells` default, `rows`: a compact text grid with a legend, for looking at a map).
Result: `{"path", "cells": [{"cell", "source", "atlas", "alternative"}], "total", "truncated", "used_rect"}` or `{"rows": [...], "legend", "origin"}`.

## 3. Theme & UI tools

### `create_theme`
Input: `path` (a `.tres`), `base_font?`, `base_font_size?`, `base_scale?`, `colors?`, `constants?`, `font_sizes?`, `styleboxes?`, `fonts?`, `icons?` (each `{"<Type>": {"<name>": value}}`, in the forms of the setters below, so a whole theme can be made in one call), `preset?` (a few documented starting points, for example `dark` and `light`: flat styleboxes with consistent colours for Button, Panel, LineEdit, Label and the containers), `assign_to?` (a Control in the open scene), `set_as_project_theme?`, `overwrite`.
Result: `{"path", "uid", "created", "overwritten", "types": [...], "items": {"colors": n, ...}, "assigned_to"?, "project_theme"?}`.

### `set_theme_color`, `set_theme_constant`, `set_theme_font_size`
Input: `theme` (a theme file) or `path` (a Control: a per-control override, `theme_override_*`), `type` (a Control class or a type variation; not needed for an override), `name`, `value`; or `items: [{"type", "name", "value"}]`; `remove?`.
Result: `{"theme" | "path", "changes": [{"type", "name", "old_value", "value"}], "saved"?}`. A name the type does not have in the default theme is accepted only for a type variation or with `allow_new: true`; otherwise refused with the type's item names. Colours take the usual colour forms.

### `set_theme_stylebox`
Input: as above, with `value` one of: `{"type": "flat", "bg_color", "border_width"? (one number or `{left, top, right, bottom}`), "border_color"?, "corner_radius"? (one number or four), "content_margin"? , "shadow_color"?, "shadow_size"?, "shadow_offset"?, "expand_margin"?, "anti_aliasing"?, "skew"?, "draw_center"?}`, `{"type": "texture", "texture", "texture_margin"?, "region"?, "axis_stretch"?, "modulate"?}`, `{"type": "line", ...}`, `{"type": "empty", "content_margin"?}`, a path to a saved StyleBox, or `{"copy_from": {"type", "name"}}` with changes; `states?` to set several stylebox names of a type in one call (`{"normal": {...}, "hover": {...}, "pressed": {...}, "disabled": {...}, "focus": {...}}`).
Result: as above, with each stylebox's class and properties.

### `get_theme_info`
Input: `theme?` (a file), or `path?` (a Control: what it actually uses and where each value comes from), `type?`, `include_default?` (default false: only what the theme itself defines).
Result (file): `{"theme", "default_font", "default_font_size", "types": [{"type", "base_type"?, "colors": {...}, "constants": {...}, "font_sizes": {...}, "fonts": {...}, "icons": {...}, "styleboxes": {"<name>": {"class", <properties>}}}], "used_by": [<open-scene controls and the project setting>]}`. Result (control): `{"path", "class", "theme_type_variation", "items": [{"kind", "name", "value", "source": "override" | "theme <file> on <node>" | "project theme" | "default theme"}]}`.

### `setup_control`
Input: `path` (a Control), any of: `preset?` (a layout preset name, as `set_anchor_preset`) with `margin?`, `anchors?`, `offsets?`, `position?`, `size?`, `min_size?`, `size_flags?` (`{"horizontal": ["fill", "expand"], "vertical": [...], "stretch_ratio"}`), `grow?`, `pivot?`, `focus?` (`{"mode", "neighbors": {...}, "next", "previous"}`), `mouse_filter?`, `tooltip?`, `theme?`, `theme_type_variation?`, `overrides?` (`{"colors": {...}, "constants": {...}, "font_sizes": {...}, "styleboxes": {...}, "fonts": {...}}`), `container?` (settings of the control's own container class by plain names: `separation`, `columns`, `alignment`, `margins` for a MarginContainer and so on), `properties?`.
Result: `{"path", "class", "changes": [...], "rect": {"position", "size"}, "warnings": [<a position or size a parent container will override, an anchor preset under a container>]}`. `rect` is the resulting rectangle in the editor after layout.

### `add_virtual_joystick`
Input: `parent` (default: a CanvasLayer it creates when the scene has none), `name?`, `mode?` (`fixed`, `dynamic`, `following`), `actions` (`{"left", "right", "up", "down"}`; default the four `ui_*` actions; each must exist in the input map), `position?`/`preset?` (default bottom-left with a margin), `size?`, `deadzone?`, `clamp_zone?`, `visibility?` (`always`, `touchscreen_only`), `colors?` or `textures?`, `script_path?`, `overwrite?`.
Result: `{"path", "class", "created_files": [...], "actions", "rect", "warnings"}` per question 8.

## 4. Tests

- Fixtures under `test/fixtures/tilemap/` and `test/fixtures/ui/`: a small generated atlas texture (written by a test helper or a hand-written tiny PNG; no binary made by other tools), a TileSet with two sources, terrains, a physics layer and a custom data layer; a UI scene with containers and nested controls; a theme file.
- Per tool: happy path, every refusal, edge cases, with the edit-cycle helper (undo, redo, save, fresh editor); exactly one undo step per call; a failed call changes nothing; file edits agree between disk, the open editor and a fresh editor.
- TileMap: cell round-trips for every tile form, negative coordinates, alternatives and flips, patterns and seeded random fills (same seed, same map), terrain edits with their neighbour changes reported, a 250 000-cell fill inside the time you document, clear with and without a filter, stale cells reported after a tile is removed from the set.
- From one PNG to a painted map with tools only (question 4), then a running game: a character body stands on tiles with collision and falls through tiles without (physics ticks, headless).
- Theme: every item kind on a theme file and as an override; `get_theme_info` on a control names the right source for each value (override, a theme on an ancestor, project theme, default); a changed theme file shows in an open scene without reopening; the project theme setting is restored after its test.
- `setup_control`: every layout preset gives the expected rectangle for a known parent size; container children report the override warning; focus neighbours resolve.
- Virtual joystick, running game: dragging it presses the mapped actions with the expected strength and releases them at the end; a small fixture script reads `Input.get_vector`. Headless through the bridge; one gated windowed test that it draws where the result says.
- Windowed, gated (`test/windowed/`): painted tiles show their texture colours in an editor or game screenshot at the cells' positions; a themed button shows its stylebox colour, and its hover colour after `simulate_mouse_move`.
- **M7a acceptance scenario**: with tools only, build a 2D platformer screen (a tile set from a PNG, a painted level with collision, a character) and a themed HUD (a panel with a label, a button and a virtual joystick), run it, move the character with the joystick, and assert the HUD text with `assert_screen_text`.
- e2e: every new tool once through the MCP client, and `--toolsets tilemap,ui`.
- All default suites green in three consecutive runs and `npm run test:windowed` three times; no Godot process left; isolated home kept.

## 5. Docs

`docs/wiki/TileMap.md` and `docs/wiki/UI.md` (each with a worked example; UI.md documents the stylebox forms and the theme presets with their values); update `docs/wiki/Home.md`, `docs/TOOLS.md`, README. A tool is `stable` only when its tests pass in this environment.

## 6. Ground rules

Same as the earlier specs: English, statically typed GDScript with no analyzer warnings, own code, no commits or pushes, no mention of AI tools, stop Godot processes by pid only, every Godot process through the isolated-home helpers, headless by default and windowed only in gated tests, never move the real pointer or send OS-level input, no sound from the speakers. Prefer public editor APIs; isolate internals in `core/editor_ui.gd` and list them. Report deviations and anything you could not verify.
