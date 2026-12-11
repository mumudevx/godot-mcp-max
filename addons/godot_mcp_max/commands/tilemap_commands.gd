@tool
extends RefCounted
## TileMap tools: tilemap_set_cell, tilemap_fill_rect, tilemap_get_cell,
## tilemap_clear, tilemap_get_info, tilemap_get_used_cells and
## tilemap_setup_tileset.
##
## The tools work on TileMapLayer nodes; a TileMap (deprecated since Godot
## 4.3) is refused with the editor's way to extract its layers
## (core/tilemap_data.gd). A cell edit is one step in the scene's history
## that sets the layer's tile_map_data back and forth (the whole map as
## bytes, 12 per cell): setting cells one by one on undo would put erased
## cells back at the end of the layer's cell list, so the saved scene would
## differ from the one before the edit. Terrain edits change neighbouring
## cells too; the tools compare the cells around the painted ones before and
## after and report the extra changes in also_changed.
##
## tilemap_setup_tileset edits a TileSet. A TileSet built into the scene is
## replaced by an edited copy on every layer of the scene that uses it (one
## step in the scene's history). A TileSet saved in its own file follows the
## file-resource rules: one step in the editor's global history whose do and
## undo save a state to the file and load it into the editor's copy in place
## (ResourceLoader CACHE_MODE_REPLACE), so open scenes that share it see the
## change at once. A new TileSet file is written without undo, as
## create_resource does.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const Paths := preload("res://addons/godot_mcp_max/core/paths.gd")
const SceneAccess := preload("res://addons/godot_mcp_max/core/scene_access.gd")
const ValueParser := preload("res://addons/godot_mcp_max/core/value_parser.gd")
const VariantCodec := preload("res://addons/godot_mcp_max/core/variant_codec.gd")
const Undo := preload("res://addons/godot_mcp_max/core/undo.gd")
const EditorFiles := preload("res://addons/godot_mcp_max/core/editor_files.gd")
const ResourceFiles := preload("res://addons/godot_mcp_max/core/resource_files.gd")
const LayerNames := preload("res://addons/godot_mcp_max/core/layer_names.gd")
const TilemapData := preload("res://addons/godot_mcp_max/core/tilemap_data.gd")
const LogBuffer := preload("res://addons/godot_mcp_max/core/log_buffer.gd")

## Cells one tilemap_set_cell call may list.
const MAX_CELLS: int = 10000
## Terrain cells one call may paint (each is checked with its neighbours).
const MAX_TERRAIN_CELLS: int = 4096
## Cells one tilemap_fill_rect call may cover (1024 x 1024).
const MAX_FILL: int = 1048576
## Cells one terrain fill may cover.
const MAX_TERRAIN_FILL: int = 65536
const MAX_PATTERN_SIDE: int = 64
const MAX_RANDOM_TILES: int = 256
const MAX_GET_CELLS: int = 1000
const MAX_LISTED_CHANGES: int = 500
const MAX_USED_LIMIT: int = 100000
const MAX_ROWS_SIDE: int = 256
const MAX_STALE_LISTED: int = 20
const MAX_TILE_LIST: int = 4096
## How far around a painted terrain cell neighbours are compared.
const TERRAIN_REACH: int = 2
const ROW_CHARS: String = "#ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789@%&*+=~"

var _log_buffer: LogBuffer = null


## Saves a TileSet state to its file and loads it into the editor's copy in
## place: the do and undo of a TileSet file edit.
class TileSetFileState:
	extends RefCounted

	var last_error: Error = OK

	func apply(state: TileSet, path: String) -> void:
		last_error = ResourceSaver.save(state, path)
		if last_error == OK:
			ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_REPLACE)
		var efs: EditorFileSystem = EditorInterface.get_resource_filesystem()
		if efs != null:
			efs.update_file(path)


func _init(log_buffer: LogBuffer) -> void:
	_log_buffer = log_buffer


func register(router: CommandRouter) -> void:
	router.register("tilemap_set_cell", tilemap_set_cell)
	router.register("tilemap_fill_rect", tilemap_fill_rect)
	router.register("tilemap_get_cell", tilemap_get_cell)
	router.register("tilemap_clear", tilemap_clear)
	router.register("tilemap_get_info", tilemap_get_info)
	router.register("tilemap_get_used_cells", tilemap_get_used_cells)
	router.register("tilemap_setup_tileset", tilemap_setup_tileset)


static func _finish(result: Dictionary, fields: Variant, flags: Variant) -> Dictionary:
	if fields is Dictionary:
		var field_values: Dictionary = fields
		result.merge(field_values)
	if flags is Dictionary:
		var flag_fields: Dictionary = flags
		result.merge(flag_fields)
	return result


## {"root", "layer", "label", "flags"} for the layer at params.path, or an
## error.
func _target_layer(params: Dictionary) -> Variant:
	var path_param: Variant = Params.required_string(params, "path")
	if path_param is Errors.McpError:
		return path_param
	var target: Variant = await SceneAccess.target(params, _log_buffer)
	if target is Errors.McpError:
		return target
	var info: Dictionary = target
	var root: Node = info["root"]
	var found: Variant = TilemapData.layer_at(root, str(path_param))
	if found is Errors.McpError:
		return found
	var layer: TileMapLayer = found
	return {"root": root, "layer": layer, "label": SceneAccess.node_path(root, layer), "flags": info["flags"]}


## Records the layer's change from before to its current tile_map_data as
## one step of the scene's history. Returns the edit fields.
##
## Each way first empties the layer and flushes it (update_internals), so
## no erased cell is left as a placeholder: setting tile_map_data on a layer
## that still holds some of the cells keeps those at their old place in the
## cell list, and the saved bytes would come out in another order.
static func _record_cells(root: Node, layer: TileMapLayer, before: PackedByteArray, action: String) -> Dictionary:
	layer.update_internals()
	var after: PackedByteArray = layer.tile_map_data
	var step: Undo.Step = Undo.begin(action, root)
	step.manager.add_do_method(layer, "clear")
	step.manager.add_do_method(layer, "update_internals")
	step.manager.add_do_property(layer, "tile_map_data", after)
	step.manager.add_do_method(layer, "update_internals")
	step.manager.add_undo_method(layer, "clear")
	step.manager.add_undo_method(layer, "update_internals")
	step.manager.add_undo_property(layer, "tile_map_data", before)
	step.manager.add_undo_method(layer, "update_internals")
	return step.commit()


static func _unchanged_fields(root: Node) -> Dictionary:
	return {"scene": SceneAccess.path_or_null(root), "unsaved": SceneAccess.is_unsaved(root), "undo_action": null}


## The cells within reach of every cell in cells (for terrain edits).
static func _around(cells: Array[Vector2i], reach: int) -> Dictionary:
	var out: Dictionary = {}
	for cell: Vector2i in cells:
		for dy: int in range(-reach, reach + 1):
			for dx: int in range(-reach, reach + 1):
				out[cell + Vector2i(dx, dy)] = true
	return out


## {cell: value} for the given cells.
static func _snapshot(layer: TileMapLayer, cells: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	for cell: Variant in cells:
		var c: Vector2i = cell
		out[c] = TilemapData.cell_value(layer, c)
	return out


## The cells whose value differs from the snapshot.
static func _changed(layer: TileMapLayer, before: Dictionary) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	for cell: Variant in before:
		var c: Vector2i = cell
		var old: PackedInt32Array = before[c]
		if old != TilemapData.cell_value(layer, c):
			out.append(c)
	return out


static func _sorted_cells(cells: Array[Vector2i]) -> Array[Vector2i]:
	var copy: Array[Vector2i] = cells.duplicate()
	copy.sort_custom(func(a: Vector2i, b: Vector2i) -> bool: return a.y < b.y or (a.y == b.y and a.x < b.x))
	return copy


## Paints parsed entries [[cell, tile], ...] in order: runs of terrain
## entries with the same terrain go through one terrain call.
static func _paint(layer: TileMapLayer, entries: Array, terrain_mode: String, ignore_empty: bool) -> void:
	var i: int = 0
	while i < entries.size():
		var entry: Array = entries[i]
		var tile: Dictionary = entry[1]
		if str(tile["kind"]) != "terrain":
			var cell: Vector2i = entry[0]
			TilemapData.put(layer, cell, tile)
			i += 1
			continue
		var run: Array[Vector2i] = []
		var terrain_set: int = Params.whole(tile["terrain_set"])
		var terrain: int = Params.whole(tile["terrain"])
		while i < entries.size():
			var next: Array = entries[i]
			var next_tile: Dictionary = next[1]
			if str(next_tile["kind"]) != "terrain" or Params.whole(next_tile["terrain_set"]) != terrain_set or Params.whole(next_tile["terrain"]) != terrain:
				break
			run.append(next[0])
			i += 1
		if terrain_mode == "path":
			layer.set_cells_terrain_path(run, terrain_set, terrain, ignore_empty)
		else:
			layer.set_cells_terrain_connect(run, terrain_set, terrain, ignore_empty)


## Result fields for cells that changed: changed_cells, and also_changed
## (cells not asked for) when any.
static func _change_fields(changed: Array[Vector2i], asked: Dictionary, out: Dictionary) -> void:
	out["changed_cells"] = changed.size()
	var extra: Array[Vector2i] = []
	for cell: Vector2i in changed:
		if not asked.has(cell):
			extra.append(cell)
	if not extra.is_empty():
		var listed: Array = []
		for cell: Vector2i in _sorted_cells(extra).slice(0, MAX_LISTED_CHANGES):
			listed.append(TilemapData.cell_json(cell))
		out["also_changed"] = listed
		if extra.size() > MAX_LISTED_CHANGES:
			out["also_changed_total"] = extra.size()


# --- tilemap_set_cell ------------------------------------------------------------------


## Returns {"path", "set", "erased", "changed_cells", "also_changed"?,
## "used_rect"} plus the edit fields.
func tilemap_set_cell(params: Dictionary) -> Variant:
	var has_one: bool = params.get("cell") != null
	var has_many: bool = params.get("cells") != null
	if has_one == has_many:
		return Errors.invalid_params(
			"Pass either cell with tile, or cells: [{\"cell\": [x, y], \"tile\": ...}].",
			"For example {\"path\": \"Ground\", \"cell\": [0, 0], \"tile\": {\"atlas\": [1, 0]}}; tile null erases."
		)
	if has_one and not params.has("tile"):
		return Errors.invalid_params("tile is required with cell (null erases the cell).")
	var mode: Variant = Params.optional_enum(params, "terrain_mode", "connect", PackedStringArray(["connect", "path"]))
	if mode is Errors.McpError:
		return mode
	var ignore_empty: Variant = Params.optional_bool(params, "ignore_empty_terrains", true)
	if ignore_empty is Errors.McpError:
		return ignore_empty
	var raw_entries: Array = []
	if has_one:
		raw_entries.append({"cell": params["cell"], "tile": params["tile"]})
	else:
		if not params["cells"] is Array:
			return Errors.invalid_params("cells must be a list of {\"cell\": [x, y], \"tile\": ...}.")
		raw_entries = params["cells"]
		if raw_entries.is_empty():
			return Errors.invalid_params("cells must not be empty.")
		if raw_entries.size() > MAX_CELLS:
			return Errors.invalid_params("cells may hold at most %d entries; got %d." % [MAX_CELLS, raw_entries.size()], "Split the edit, or paint rectangles with tilemap_fill_rect.")
	var found: Variant = await _target_layer(params)
	if found is Errors.McpError:
		return found
	var info: Dictionary = found
	var root: Node = info["root"]
	var layer: TileMapLayer = info["layer"]
	var has_tiles: bool = false
	for raw: Variant in raw_entries:
		if TilemapData.dict_get(raw, "tile") != null:
			has_tiles = true
	var tile_set: TileSet = layer.tile_set
	if has_tiles:
		var checked: Variant = TilemapData.tile_set_of(root, layer)
		if checked is Errors.McpError:
			return checked
		tile_set = checked
	var entries: Array = []
	var terrain_cells: Array[Vector2i] = []
	var asked: Dictionary = {}
	for i: int in raw_entries.size():
		var key: String = "cell" if has_one else "cells[%d]" % i
		var raw: Variant = raw_entries[i]
		if not TilemapData.dict_has(raw, "cell") or not TilemapData.dict_has(raw, "tile"):
			return Errors.invalid_params("%s must be {\"cell\": [x, y], \"tile\": ...} (tile null erases)." % key)
		var item: Dictionary = raw
		var cell: Variant = TilemapData.parse_cell(item["cell"], key if has_one else key + ".cell")
		if cell is Errors.McpError:
			return cell
		var tile: Variant = TilemapData.parse_tile(item["tile"], tile_set, "tile" if has_one else key + ".tile")
		if tile is Errors.McpError:
			return tile
		var parsed: Dictionary = tile
		if str(parsed["kind"]) == "terrain":
			terrain_cells.append(cell)
		entries.append([cell, parsed])
		asked[cell] = true
	if terrain_cells.size() > MAX_TERRAIN_CELLS:
		return Errors.invalid_params("At most %d terrain cells per call; got %d." % [MAX_TERRAIN_CELLS, terrain_cells.size()])
	var watched: Dictionary = asked.duplicate()
	if not terrain_cells.is_empty():
		watched.merge(_around(terrain_cells, TERRAIN_REACH))
	var old: Dictionary = _snapshot(layer, watched)
	var before: PackedByteArray = layer.tile_map_data
	var ignore_flag: bool = ignore_empty == true
	_paint(layer, entries, str(mode), ignore_flag)
	var changed: Array[Vector2i] = _changed(layer, old)
	var set_count: int = 0
	var erased: int = 0
	for entry: Array in entries:
		var tile_entry: Dictionary = entry[1]
		if str(tile_entry["kind"]) == "erase":
			var old_value: PackedInt32Array = old[entry[0]]
			if old_value[0] >= 0:
				erased += 1
		else:
			set_count += 1
	var out: Dictionary = {"path": info["label"], "set": set_count, "erased": erased}
	_change_fields(changed, asked, out)
	out["used_rect"] = TilemapData.rect_json(layer.get_used_rect())
	var fields: Dictionary = _unchanged_fields(root)
	if not changed.is_empty():
		var what: String = "%d cells" % entries.size()
		if entries.size() == 1:
			var first: Array = entries[0]
			var first_cell: Vector2i = first[0]
			what = "cell %s" % str(TilemapData.cell_json(first_cell))
		fields = _record_cells(root, layer, before, "Set %s on %s" % [what, str(layer.name)])
	return _finish(out, fields, info["flags"])


# --- tilemap_fill_rect -------------------------------------------------------------------


## Returns {"path", "rect", "changed_cells", "also_changed"?, "used_rect",
## "time_ms", "seed"?} plus the edit fields.
func tilemap_fill_rect(params: Dictionary) -> Variant:
	var started: int = Time.get_ticks_msec()
	if params.get("rect") == null:
		return Errors.invalid_params("rect is required: {\"from\": [x, y], \"to\": [x, y]} (inclusive) or {\"position\": [x, y], \"size\": [w, h]}.")
	var rect_parsed: Variant = TilemapData.parse_rect(params["rect"], "rect")
	if rect_parsed is Errors.McpError:
		return rect_parsed
	var rect: Rect2i = rect_parsed
	var kinds: int = 0
	for key: String in ["tile", "pattern", "random"]:
		if params.has(key) and (params[key] != null or key == "tile"):
			kinds += 1
	if kinds != 1:
		return Errors.invalid_params(
			"Pass exactly one of tile (one tile, or null to erase), pattern ([[tile, ...], ...], repeated over the rectangle) or random ([{\"tile\", \"weight\"?}])."
		)
	for key: String in ["outline", "only_empty"]:
		var flag: Variant = Params.optional_bool(params, key, false)
		if flag is Errors.McpError:
			return flag
	var mode: Variant = Params.optional_enum(params, "terrain_mode", "connect", PackedStringArray(["connect", "path"]))
	if mode is Errors.McpError:
		return mode
	var ignore_empty: Variant = Params.optional_bool(params, "ignore_empty_terrains", true)
	if ignore_empty is Errors.McpError:
		return ignore_empty
	var outline: bool = params.get("outline") == true
	var total: int = rect.size.x * rect.size.y if not outline else _outline_count(rect)
	if total > MAX_FILL:
		return Errors.invalid_params(
			"The rectangle covers %d cells; one call fills at most %d (1024 x 1024)." % [total, MAX_FILL],
			"Fill it in parts.",
			{"cells": total, "limit": MAX_FILL}
		)
	var cells: Array[Vector2i] = _rect_cells_order(rect, outline, total)
	var found: Variant = await _target_layer(params)
	if found is Errors.McpError:
		return found
	var info: Dictionary = found
	var root: Node = info["root"]
	var layer: TileMapLayer = info["layer"]
	var tile_set: TileSet = layer.tile_set
	var needs_set: bool = params.get("pattern") != null or params.get("random") != null or params.get("tile") != null
	if needs_set:
		var checked: Variant = TilemapData.tile_set_of(root, layer)
		if checked is Errors.McpError:
			return checked
		tile_set = checked
	var out: Dictionary = {"path": info["label"], "rect": TilemapData.rect_json(rect)}
	# Choose a tile per cell (before anything changes).
	var single: Dictionary = {}
	var pattern: Array = []
	var weighted: Array = []
	var total_weight: float = 0.0
	var rng: RandomNumberGenerator = RandomNumberGenerator.new()
	if params.has("tile") and params.get("pattern") == null and params.get("random") == null:
		var tile: Variant = TilemapData.parse_tile(params["tile"], tile_set, "tile")
		if tile is Errors.McpError:
			return tile
		single = tile
	elif params.get("pattern") != null:
		if not TilemapData.is_filled_array(params["pattern"]):
			return Errors.invalid_params("pattern must be a non-empty list of rows, each a list of tiles: [[tile, tile], [tile, tile]].")
		var rows: Array = params["pattern"]
		if rows.size() > MAX_PATTERN_SIDE:
			return Errors.invalid_params("pattern may have at most %d rows." % MAX_PATTERN_SIDE)
		var width: int = -1
		for y: int in rows.size():
			if not TilemapData.is_filled_array(rows[y]):
				return Errors.invalid_params("pattern[%d] must be a non-empty list of tiles." % y)
			var row: Array = rows[y]
			if width >= 0 and row.size() != width:
				return Errors.invalid_params("Every pattern row must have the same length; row 0 has %d tiles, row %d has %d." % [width, y, row.size()])
			width = row.size()
			if width > MAX_PATTERN_SIDE:
				return Errors.invalid_params("pattern rows may hold at most %d tiles." % MAX_PATTERN_SIDE)
			var parsed_row: Array = []
			for x: int in row.size():
				var tile_item: Variant = TilemapData.parse_tile(row[x], tile_set, "pattern[%d][%d]" % [y, x])
				if tile_item is Errors.McpError:
					return tile_item
				if str(TilemapData.dict_get(tile_item, "kind")) == "terrain":
					return Errors.invalid_params("pattern[%d][%d] is a terrain; patterns take atlas or scene tiles (or null)." % [y, x], "Fill a terrain with tile: {\"terrain_set\", \"terrain\"}.")
				parsed_row.append(tile_item)
			pattern.append(parsed_row)
	else:
		if not TilemapData.is_filled_array(params["random"]):
			return Errors.invalid_params("random must be a non-empty list of {\"tile\", \"weight\"?}.")
		var choices: Array = params["random"]
		if choices.size() > MAX_RANDOM_TILES:
			return Errors.invalid_params("random may hold at most %d tiles." % MAX_RANDOM_TILES)
		for i: int in choices.size():
			if not TilemapData.dict_has(choices[i], "tile"):
				return Errors.invalid_params("random[%d] must be {\"tile\": ..., \"weight\"?: number}." % i)
			var choice: Dictionary = choices[i]
			var weight: float = 1.0
			if choice.get("weight") != null:
				if not (choice["weight"] is float or choice["weight"] is int) or Params.num(choice["weight"]) <= 0.0 or not is_finite(Params.num(choice["weight"])):
					return Errors.invalid_params("random[%d].weight must be a number above 0." % i)
				weight = Params.num(choice["weight"])
			var parsed_choice: Variant = TilemapData.parse_tile(choice["tile"], tile_set, "random[%d].tile" % i)
			if parsed_choice is Errors.McpError:
				return parsed_choice
			if str(TilemapData.dict_get(parsed_choice, "kind")) == "terrain":
				return Errors.invalid_params("random[%d].tile is a terrain; random fills take atlas or scene tiles (or null)." % i)
			total_weight += weight
			weighted.append([total_weight, parsed_choice])
		var seed_value: int = 0
		if params.get("seed") != null:
			if not TilemapData._is_whole(params["seed"]):
				return Errors.invalid_params("seed must be a whole number.")
			seed_value = Params.whole(params["seed"])
		else:
			seed_value = randi()
		rng.seed = seed_value
		out["seed"] = seed_value
	var terrain: bool = not single.is_empty() and str(single["kind"]) == "terrain"
	if terrain and total > MAX_TERRAIN_FILL:
		return Errors.invalid_params(
			"A terrain fill covers at most %d cells; this rectangle has %d." % [MAX_TERRAIN_FILL, total],
			"Fill it in parts, or paint atlas tiles.",
			{"cells": total, "limit": MAX_TERRAIN_FILL}
		)
	var only_empty: bool = params.get("only_empty") == true
	var entries: Array = []
	var asked: Dictionary = {}
	for cell: Vector2i in cells:
		if only_empty and layer.get_cell_source_id(cell) >= 0:
			continue
		var tile_for: Dictionary = single
		if not pattern.is_empty():
			var row_tiles: Array = pattern[posmod(cell.y - rect.position.y, pattern.size())]
			tile_for = row_tiles[posmod(cell.x - rect.position.x, row_tiles.size())]
		elif not weighted.is_empty():
			var pick: float = rng.randf() * total_weight
			var last: Array = weighted[weighted.size() - 1]
			tile_for = last[1]
			for option: Array in weighted:
				if pick < Params.num(option[0]):
					tile_for = option[1]
					break
		entries.append([cell, tile_for])
		asked[cell] = true
	var watched: Dictionary = asked.duplicate()
	if terrain:
		var painted: Array[Vector2i] = []
		for cell: Variant in asked:
			painted.append(cell)
		watched.merge(_around(painted, TERRAIN_REACH))
	var old: Dictionary = _snapshot(layer, watched)
	var before: PackedByteArray = layer.tile_map_data
	var ignore_flag: bool = ignore_empty == true
	_paint(layer, entries, str(mode), ignore_flag)
	var changed: Array[Vector2i] = _changed(layer, old)
	_change_fields(changed, asked, out)
	out["used_rect"] = TilemapData.rect_json(layer.get_used_rect())
	var fields: Dictionary = _unchanged_fields(root)
	if not changed.is_empty():
		fields = _record_cells(root, layer, before, "Fill %dx%d cells on %s" % [rect.size.x, rect.size.y, str(layer.name)])
	out["time_ms"] = Time.get_ticks_msec() - started
	return _finish(out, fields, info["flags"])


static func _outline_count(rect: Rect2i) -> int:
	if rect.size.x <= 2 or rect.size.y <= 2:
		return rect.size.x * rect.size.y
	return rect.size.x * 2 + (rect.size.y - 2) * 2


## The cells of a rectangle in row order, or its border clockwise from the
## top-left corner (a path for terrain_mode path). limit < 0 returns an
## empty list (used to size-check first).
static func _rect_cells_order(rect: Rect2i, outline: bool, limit: int) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	if limit < 0:
		return out
	var x0: int = rect.position.x
	var y0: int = rect.position.y
	var x1: int = rect.end.x - 1
	var y1: int = rect.end.y - 1
	if not outline or rect.size.x <= 2 or rect.size.y <= 2:
		for y: int in range(y0, y1 + 1):
			for x: int in range(x0, x1 + 1):
				out.append(Vector2i(x, y))
		return out
	for x: int in range(x0, x1 + 1):
		out.append(Vector2i(x, y0))
	for y: int in range(y0 + 1, y1 + 1):
		out.append(Vector2i(x1, y))
	for x: int in range(x1 - 1, x0 - 1, -1):
		out.append(Vector2i(x, y1))
	for y: int in range(y1 - 1, y0, -1):
		out.append(Vector2i(x0, y))
	return out


# --- tilemap_get_cell ---------------------------------------------------------------------


## Returns {"path", "cells": [...cell info...]}.
func tilemap_get_cell(params: Dictionary) -> Variant:
	var given: int = 0
	for key: String in ["cell", "cells", "at_position"]:
		if params.get(key) != null:
			given += 1
	if given != 1:
		return Errors.invalid_params("Pass one of cell ([x, y]), cells ([[x, y], ...]) or at_position ([x, y], a position; global: true for a global one).")
	var global: Variant = Params.optional_bool(params, "global", false)
	if global is Errors.McpError:
		return global
	var found: Variant = await _target_layer(params)
	if found is Errors.McpError:
		return found
	var info: Dictionary = found
	var layer: TileMapLayer = info["layer"]
	var wanted: Array[Vector2i] = []
	if params.get("cell") != null:
		var one: Variant = TilemapData.parse_cell(params["cell"], "cell")
		if one is Errors.McpError:
			return one
		wanted.append(one)
	elif params.get("cells") != null:
		if not TilemapData.is_filled_array(params["cells"]):
			return Errors.invalid_params("cells must be a non-empty list of [x, y].")
		var list: Array = params["cells"]
		if list.size() > MAX_GET_CELLS:
			return Errors.invalid_params("cells may hold at most %d entries." % MAX_GET_CELLS, "Use tilemap_get_used_cells to list many cells.")
		for i: int in list.size():
			var each: Variant = TilemapData.parse_cell(list[i], "cells[%d]" % i)
			if each is Errors.McpError:
				return each
			wanted.append(each)
	else:
		var parsed: Dictionary = ValueParser.parse(params["at_position"], TYPE_VECTOR2, PROPERTY_HINT_NONE, "", "at_position")
		if not parsed["ok"]:
			return ValueParser.to_error(parsed, "at_position")
		var point: Vector2 = parsed["value"]
		var local: Vector2 = layer.to_local(point) if global == true else point
		wanted.append(layer.local_to_map(local))
	var cells: Array = []
	for cell: Vector2i in wanted:
		cells.append(TilemapData.cell_info(layer, cell))
	var out: Dictionary = {"path": info["label"], "cells": cells}
	return _finish(out, {}, info["flags"])


# --- tilemap_clear ---------------------------------------------------------------------------


## Returns {"path", "erased", "used_rect"} plus the edit fields.
func tilemap_clear(params: Dictionary) -> Variant:
	var confirm: Variant = Params.optional_bool(params, "confirm", false)
	if confirm is Errors.McpError:
		return confirm
	var rect: Variant = null
	if params.get("rect") != null:
		rect = TilemapData.parse_rect(params["rect"], "rect")
		if rect is Errors.McpError:
			return rect
	var found: Variant = await _target_layer(params)
	if found is Errors.McpError:
		return found
	var info: Dictionary = found
	var root: Node = info["root"]
	var layer: TileMapLayer = info["layer"]
	var filter: Variant = null
	if params.get("tile") != null:
		filter = parse_filter(params["tile"], "tile")
		if filter is Errors.McpError:
			return filter
	var used: Array[Vector2i] = layer.get_used_cells()
	if rect == null and filter == null and not used.is_empty() and confirm != true:
		return Errors.invalid_params(
			"Clearing all of %s erases %d cells; pass confirm: true to do it." % [info["label"], used.size()],
			"Or limit it with rect or tile.",
			{"cells": used.size()}
		)
	var erase: Array[Vector2i] = _matching(layer, used, rect, filter)
	var before: PackedByteArray = layer.tile_map_data
	for cell: Vector2i in erase:
		layer.erase_cell(cell)
	var out: Dictionary = {"path": info["label"], "erased": erase.size(), "used_rect": TilemapData.rect_json(layer.get_used_rect())}
	var fields: Dictionary = _unchanged_fields(root)
	if not erase.is_empty():
		fields = _record_cells(root, layer, before, "Clear %d cells on %s" % [erase.size(), str(layer.name)])
	return _finish(out, fields, info["flags"])


## The cells of list inside rect (a Rect2i or null) that match filter (a
## filter Dictionary or null).
static func _matching(layer: TileMapLayer, list: Array[Vector2i], rect: Variant, filter: Variant) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	var area: Rect2i = Rect2i()
	var has_area: bool = rect is Rect2i
	if has_area:
		area = rect
	var conditions: Dictionary = {}
	var has_filter: bool = filter is Dictionary
	if has_filter:
		conditions = filter
	for cell: Vector2i in list:
		if has_area and not area.has_point(cell):
			continue
		if has_filter and not filter_matches(layer, cell, conditions):
			continue
		out.append(cell)
	return out


## A cell filter: {"source"?, "atlas"?, "alternative"?, "terrain_set"?,
## "terrain"?, "scene"?}; every given key must match. Tiles are not checked
## against the TileSet, so cells of removed tiles can be found too.
static func parse_filter(raw: Variant, key: String) -> Variant:
	if not raw is Dictionary or str(raw) == "{}":
		return Errors.invalid_params("%s must be a filter: {\"source\"?, \"atlas\"?: [x, y], \"alternative\"?, \"terrain_set\"?, \"terrain\"?, \"scene\"?}." % key)
	var dict: Dictionary = raw
	var out: Dictionary = {}
	for name: Variant in dict:
		var text: String = str(name)
		match text:
			"source", "alternative", "terrain_set", "terrain", "scene":
				if not TilemapData._is_whole(dict[name]):
					return Errors.invalid_params("%s.%s must be a whole number." % [key, text])
				out[text] = Params.whole(dict[name])
			"atlas":
				var coords: Variant = TilemapData.parse_cell(dict[name], key + ".atlas")
				if coords is Errors.McpError:
					return coords
				out["atlas"] = coords
			_:
				return Errors.invalid_params("%s has an unknown key %s." % [key, text], "A filter takes source, atlas, alternative, terrain_set, terrain and scene.")
	return out


static func filter_matches(layer: TileMapLayer, cell: Vector2i, filter: Dictionary) -> bool:
	var source_id: int = layer.get_cell_source_id(cell)
	if source_id < 0:
		return false
	if filter.has("source") and source_id != Params.whole(filter["source"]):
		return false
	if filter.has("atlas"):
		var atlas: Vector2i = filter["atlas"]
		if layer.get_cell_atlas_coords(cell) != atlas:
			return false
	var alternative: int = layer.get_cell_alternative_tile(cell)
	if filter.has("alternative") and (alternative & ~TilemapData.TRANSFORM_BITS) != Params.whole(filter["alternative"]):
		return false
	if filter.has("scene") and alternative != Params.whole(filter["scene"]):
		return false
	if filter.has("terrain_set") or filter.has("terrain"):
		if not TilemapData.missing_reason(layer, cell).is_empty():
			return false
		var data: TileData = layer.get_cell_tile_data(cell)
		if data == null:
			return false
		if filter.has("terrain_set") and data.terrain_set != Params.whole(filter["terrain_set"]):
			return false
		if filter.has("terrain") and data.terrain != Params.whole(filter["terrain"]):
			return false
	return true


# --- tilemap_get_info ----------------------------------------------------------------------


## Returns {"path", "class", "enabled", "tile_set", "used_cells",
## "used_rect", "collision_enabled", "problems"}.
func tilemap_get_info(params: Dictionary) -> Variant:
	var include_tiles: Variant = Params.optional_bool(params, "include_tiles", true)
	if include_tiles is Errors.McpError:
		return include_tiles
	var limit: Variant = Params.optional_int(params, "limit", 500, 1, MAX_TILE_LIST)
	if limit is Errors.McpError:
		return limit
	var found: Variant = await _target_layer(params)
	if found is Errors.McpError:
		return found
	var info: Dictionary = found
	var layer: TileMapLayer = info["layer"]
	var used: Array[Vector2i] = layer.get_used_cells()
	var out: Dictionary = {
		"path": info["label"],
		"class": layer.get_class(),
		"enabled": layer.enabled,
		"collision_enabled": layer.collision_enabled,
		"tile_set": null,
		"used_cells": used.size(),
		"used_rect": TilemapData.rect_json(layer.get_used_rect()),
	}
	var problems: Array = []
	if layer.tile_set == null:
		problems.append({"problem": "no_tile_set", "message": "The layer has no TileSet.", "hint": TilemapData.RECIPE})
	else:
		var with_tiles: bool = include_tiles == true
		out["tile_set"] = TilemapData.describe_tile_set(layer.tile_set, with_tiles, Params.whole(limit))
		for i: int in layer.tile_set.get_source_count():
			var id: int = layer.tile_set.get_source_id(i)
			var source: TileSetSource = layer.tile_set.get_source(id)
			if source is TileSetAtlasSource:
				var atlas: TileSetAtlasSource = source
				if atlas.texture == null:
					problems.append({"problem": "missing_texture", "source": id, "message": "Atlas source %d has no texture." % id})
				elif not atlas.texture.resource_path.is_empty() and not atlas.texture.resource_path.contains("::") and not FileAccess.file_exists(atlas.texture.resource_path):
					problems.append({"problem": "missing_texture", "source": id, "message": "The texture %s of atlas source %d is missing." % [atlas.texture.resource_path, id]})
				elif atlas.get_tiles_count() == 0:
					problems.append({"problem": "no_tiles", "source": id, "message": "Atlas source %d has no tiles." % id, "hint": "Make tiles with tilemap_setup_tileset (create_tiles)."})
		var stale: Array = []
		var stale_count: int = 0
		for cell: Vector2i in used:
			var reason: String = TilemapData.missing_reason(layer, cell)
			if reason.is_empty():
				continue
			stale_count += 1
			if stale.size() < MAX_STALE_LISTED:
				stale.append({"cell": TilemapData.cell_json(cell), "reason": reason})
		if stale_count > 0:
			problems.append({
				"problem": "stale_cells",
				"message": "%d cells point at tiles the TileSet does not have; they draw nothing and have no collision." % stale_count,
				"count": stale_count,
				"cells": stale,
				"hint": "Erase them with tilemap_clear (tile: the source and atlas they name), or add the tiles back.",
			})
	out["problems"] = problems
	return _finish(out, {}, info["flags"])


# --- tilemap_get_used_cells ---------------------------------------------------------------


## Returns {"path", "cells", "total", "truncated", "used_rect"} or, with
## format rows, {"path", "rows", "legend", "origin", "total", "used_rect"}.
func tilemap_get_used_cells(params: Dictionary) -> Variant:
	var limit: Variant = Params.optional_int(params, "limit", 2000, 1, MAX_USED_LIMIT)
	if limit is Errors.McpError:
		return limit
	var format: Variant = Params.optional_enum(params, "format", "cells", PackedStringArray(["cells", "rows"]))
	if format is Errors.McpError:
		return format
	var rect: Variant = null
	if params.get("rect") != null:
		rect = TilemapData.parse_rect(params["rect"], "rect")
		if rect is Errors.McpError:
			return rect
	var filter: Variant = null
	if params.get("tile") != null:
		filter = parse_filter(params["tile"], "tile")
		if filter is Errors.McpError:
			return filter
	var found: Variant = await _target_layer(params)
	if found is Errors.McpError:
		return found
	var info: Dictionary = found
	var layer: TileMapLayer = info["layer"]
	var matching: Array[Vector2i] = _sorted_cells(_matching(layer, layer.get_used_cells(), rect, filter))
	var out: Dictionary = {"path": info["label"], "total": matching.size(), "used_rect": TilemapData.rect_json(layer.get_used_rect())}
	if format == "rows":
		var area: Rect2i = rect if rect is Rect2i else layer.get_used_rect()
		if area.size.x > MAX_ROWS_SIDE or area.size.y > MAX_ROWS_SIDE:
			return Errors.invalid_params(
				"The area is %dx%d cells; rows shows at most %dx%d." % [area.size.x, area.size.y, MAX_ROWS_SIDE, MAX_ROWS_SIDE],
				"Pass a smaller rect, or use format cells.",
				{"area": TilemapData.rect_json(area)}
			)
		var chars: Dictionary = {}
		var legend: Dictionary = {".": "empty"}
		var lines: Array = []
		var grid: Dictionary = {}
		for cell: Vector2i in matching:
			grid[cell] = true
		for y: int in range(area.position.y, area.end.y):
			var line: String = ""
			for x: int in range(area.position.x, area.end.x):
				var cell: Vector2i = Vector2i(x, y)
				if not grid.has(cell):
					line += "."
					continue
				var value: PackedInt32Array = TilemapData.cell_value(layer, cell)
				var key: String = "%d:%d,%d:%d" % [value[0], value[1], value[2], value[3]]
				if not chars.has(key):
					var index: int = chars.size()
					var symbol: String = ROW_CHARS[index] if index < ROW_CHARS.length() else "?"
					chars[key] = symbol
					var described: Dictionary = {"source": value[0], "atlas": [value[1], value[2]], "alternative": value[3] & ~TilemapData.TRANSFORM_BITS}
					if (value[3] & TilemapData.TRANSFORM_BITS) != 0:
						described["flip_h"] = (value[3] & TileSetAtlasSource.TRANSFORM_FLIP_H) != 0
						described["flip_v"] = (value[3] & TileSetAtlasSource.TRANSFORM_FLIP_V) != 0
						described["transpose"] = (value[3] & TileSetAtlasSource.TRANSFORM_TRANSPOSE) != 0
					if symbol == "?":
						var others: Array = legend.get("?", [])
						others.append(described)
						legend["?"] = others
					else:
						legend[symbol] = described
				line += str(chars[key])
			lines.append(line)
		out["rows"] = lines
		out["legend"] = legend
		out["origin"] = TilemapData.cell_json(area.position)
		return _finish(out, {}, info["flags"])
	var cells: Array = []
	for cell: Vector2i in matching.slice(0, Params.whole(limit)):
		var value_of: PackedInt32Array = TilemapData.cell_value(layer, cell)
		var entry: Dictionary = {"cell": TilemapData.cell_json(cell), "source": value_of[0], "atlas": [value_of[1], value_of[2]], "alternative": value_of[3] & ~TilemapData.TRANSFORM_BITS}
		if (value_of[3] & TilemapData.TRANSFORM_BITS) != 0:
			entry["flip_h"] = (value_of[3] & TileSetAtlasSource.TRANSFORM_FLIP_H) != 0
			entry["flip_v"] = (value_of[3] & TileSetAtlasSource.TRANSFORM_FLIP_V) != 0
			entry["transpose"] = (value_of[3] & TileSetAtlasSource.TRANSFORM_TRANSPOSE) != 0
		cells.append(entry)
	out["cells"] = cells
	out["truncated"] = matching.size() > Params.whole(limit)
	return _finish(out, {}, info["flags"])


# --- tilemap_setup_tileset ----------------------------------------------------------------


const TILESET_OPTIONS: PackedStringArray = [
	"tile_size", "tile_shape", "tile_layout", "tile_offset_axis", "add_atlas", "create_tiles", "remove_tiles",
	"physics", "terrains", "custom_data",
]


## Returns {"tile_set": {...}, "created", "changes", "layers"?} plus the edit
## fields of the history the change went to.
func tilemap_setup_tileset(params: Dictionary) -> Variant:
	var has_layer: bool = params.get("path") != null
	var has_file: bool = params.get("tile_set") != null
	if has_layer == has_file:
		return Errors.invalid_params(
			"Pass either path (a TileMapLayer: its TileSet, or a new one when it has none) or tile_set (a TileSet file to edit or create).",
			"To give a layer a TileSet that is already saved, use update_property: {\"path\": \"<layer>\", \"property\": \"tile_set\", \"value\": \"res://tiles.tres\"}."
		)
	var any_edit: bool = false
	for key: String in TILESET_OPTIONS:
		if params.get(key) != null:
			any_edit = true
	var save_as: String = ""
	if params.get("save_as") != null:
		if not has_layer:
			return Errors.invalid_params("save_as goes with path (a layer without a TileSet); with tile_set the file is already named.")
		var save_param: Variant = Params.required_string(params, "save_as")
		if save_param is Errors.McpError:
			return save_param
		var writable: Variant = _tileset_file_path(str(save_param), "save_as")
		if writable is Errors.McpError:
			return writable
		save_as = writable
	var overwrite: Variant = Params.optional_bool(params, "overwrite", false)
	if overwrite is Errors.McpError:
		return overwrite
	var not_ready: Errors.McpError = await EditorFiles.wait_until_ready()
	if not_ready != null:
		return not_ready
	# Find what is edited: mode file, new_file, builtin or new_builtin.
	var mode: String = ""
	var file: String = ""
	var live: TileSet = null
	var root: Node = null
	var layer: TileMapLayer = null
	var flags: Dictionary = {}
	if has_file:
		var file_param: Variant = Params.required_string(params, "tile_set")
		if file_param is Errors.McpError:
			return file_param
		var checked: Variant = _tileset_file_path(str(file_param), "tile_set")
		if checked is Errors.McpError:
			return checked
		file = checked
		if Paths.file_exists(file):
			var loaded: Resource = ResourceLoader.load(file)
			if not loaded is TileSet:
				return Errors.invalid_params("%s is a %s, not a TileSet." % [file, loaded.get_class() if loaded != null else "file Godot cannot load"])
			live = loaded
			mode = "file"
		else:
			mode = "new_file"
	else:
		var found: Variant = await _target_layer(params)
		if found is Errors.McpError:
			return found
		var info: Dictionary = found
		root = info["root"]
		layer = info["layer"]
		flags = info["flags"]
		live = layer.tile_set
		if live == null:
			mode = "new_file" if not save_as.is_empty() else "new_builtin"
			file = save_as
		else:
			if not save_as.is_empty():
				return Errors.invalid_params(
					"%s already has a TileSet; save_as is for a layer without one." % info["label"],
					"Edit it with path alone, or save it with the editor's TileSet menu (Save As)."
				)
			var own: String = ResourceFiles.own_file(live, root)
			if own.is_empty():
				mode = "builtin"
			elif live.resource_path.contains("::"):
				return Errors.invalid_params(
					"The TileSet of %s is built into %s; change it there." % [info["label"], own],
					"Open %s and edit the TileSet through its layer." % own
				)
			else:
				mode = "file"
				file = own
	if mode == "new_file" and Paths.file_exists(file) and overwrite != true:
		return Errors.already_exists("%s already exists." % file, "Pass overwrite: true to replace it, or pass it as tile_set to edit it.", {"path": file})
	if (mode == "file" or mode == "builtin") and not any_edit:
		return Errors.invalid_params(
			"Nothing to change: pass at least one of %s." % ", ".join(TILESET_OPTIONS),
			"Read the TileSet with tilemap_get_info."
		)
	if mode == "file" and ResourceFiles.is_imported(file):
		return Errors.invalid_params("%s is an imported asset; its TileSet would be replaced on the next import." % file)
	var working: TileSet = TileSet.new() if live == null else live.duplicate(true)
	var changes: Array = []
	var edited: Variant = _edit_tile_set(working, params, changes)
	if edited is Errors.McpError:
		return edited
	var out: Dictionary = {"created": live == null, "changes": changes}
	var fields: Dictionary = {}
	if changes.is_empty() and (mode == "file" or mode == "builtin"):
		out["tile_set"] = _tileset_summary(live)
		if mode == "file":
			fields = {"resource": file, "saved": false, "undo_action": null}
		else:
			fields = _unchanged_fields(root)
		return _finish(out, fields, flags)
	match mode:
		"new_file":
			var dir_error: Error = DirAccess.make_dir_recursive_absolute(file.get_base_dir())
			if dir_error != OK:
				return Errors.internal("Could not create the folder %s: %s." % [file.get_base_dir(), error_string(dir_error)])
			var err: Error = ResourceSaver.save(working, file)
			if err != OK:
				return Errors.internal("Could not save %s: %s." % [file, error_string(err)])
			await EditorFiles.file_written(file)
			var saved_set: TileSet = ResourceLoader.load(file, "", ResourceLoader.CACHE_MODE_REPLACE)
			out["saved"] = true
			out["uid"] = ResourceFiles.uid_text(file)
			fields = {"resource": file, "undo_action": null}
			if layer != null:
				var step: Undo.Step = Undo.begin("Set TileSet of %s" % str(layer.name), root)
				step.manager.add_do_property(layer, "tile_set", saved_set)
				step.manager.add_undo_property(layer, "tile_set", null)
				fields = step.commit()
				out["layers"] = [SceneAccess.node_path(root, layer)]
			out["tile_set"] = _tileset_summary(saved_set)
		"new_builtin":
			var step_new: Undo.Step = Undo.begin("Set TileSet of %s" % str(layer.name), root)
			step_new.manager.add_do_property(layer, "tile_set", working)
			step_new.manager.add_undo_property(layer, "tile_set", null)
			fields = step_new.commit()
			out["layers"] = [SceneAccess.node_path(root, layer)]
			out["tile_set"] = _tileset_summary(working)
		"builtin":
			var users: Array[Node] = _scene_users(root, live)
			var step_builtin: Undo.Step = Undo.begin("Edit TileSet of %s" % str(layer.name), root)
			for user: Node in users:
				step_builtin.manager.add_do_property(user, "tile_set", working)
				step_builtin.manager.add_undo_property(user, "tile_set", live)
			fields = step_builtin.commit()
			var labels: Array = []
			for user: Node in users:
				labels.append(SceneAccess.node_path(root, user))
			out["layers"] = labels
			out["tile_set"] = _tileset_summary(working)
		"file":
			var before: TileSet = live.duplicate(true)
			var state: TileSetFileState = TileSetFileState.new()
			var manager: EditorUndoRedoManager = EditorInterface.get_editor_undo_redo()
			var action: String = "Edit TileSet %s" % file.get_file()
			manager.create_action(action, UndoRedo.MERGE_DISABLE, live)
			manager.add_do_method(state, "apply", working, file)
			manager.add_undo_method(state, "apply", before, file)
			manager.commit_action()
			if state.last_error != OK:
				return Errors.internal(
					"The TileSet was changed in the editor but %s could not be saved: %s." % [file, error_string(state.last_error)],
					"Check that the file is writable; the change is on the undo history.",
					{"resource": file, "undo_action": action}
				)
			await EditorFiles.file_written(file)
			fields = {"resource": file, "saved": true, "undo_action": action}
			out["tile_set"] = _tileset_summary(live)
			out["used_by_open_scenes"] = ResourceFiles.open_scenes_using(live)
	return _finish(out, fields, flags)


## A writable .tres/.res path for a TileSet file, or an error.
static func _tileset_file_path(input: String, key: String) -> Variant:
	var writable: Variant = Paths.check_writable(input)
	if writable is Errors.McpError:
		return writable
	var path: String = writable
	if Paths.dir_exists(path):
		return Errors.invalid_params("%s is a folder; %s must name a .tres file." % [path, key])
	if path.get_extension().is_empty():
		path += ".tres"
	if not path.get_extension().to_lower() in ["tres", "res"]:
		return Errors.invalid_params("%s must be a .tres (text) or .res (binary) file; got %s." % [key, path])
	return path


## The nodes of the scene of root whose tile_set is tile_set.
static func _scene_users(root: Node, tile_set: TileSet) -> Array[Node]:
	var out: Array[Node] = []
	var stack: Array[Node] = [root]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		if node is TileMapLayer and (node as TileMapLayer).tile_set == tile_set:
			out.append(node)
		for child: Node in node.get_children():
			if child.owner != null or child == root:
				stack.append(child)
	return out


static func _tileset_summary(tile_set: TileSet) -> Dictionary:
	var described: Dictionary = TilemapData.describe_tile_set(tile_set, false, 0)
	return described


## Applies the edit options to a TileSet that is not live (a copy or a new
## one). Appends a line per change. Returns null or an error.
func _edit_tile_set(tile_set: TileSet, params: Dictionary, changes: Array) -> Variant:
	if params.get("tile_size") != null:
		var size: Variant = TilemapData.parse_cell(params["tile_size"], "tile_size")
		if size is Errors.McpError:
			return size
		var tile_size: Vector2i = size
		if tile_size.x < 1 or tile_size.y < 1:
			return Errors.invalid_params("tile_size must be at least [1, 1].")
		if tile_set.tile_size != tile_size:
			changes.append("tile_size %s -> %s" % [str(TilemapData.cell_json(tile_set.tile_size)), str(TilemapData.cell_json(tile_size))])
			tile_set.tile_size = tile_size
	for setting: Array in [["tile_shape", TilemapData.SHAPES], ["tile_layout", TilemapData.LAYOUTS], ["tile_offset_axis", TilemapData.OFFSET_AXES]]:
		var key: String = setting[0]
		if params.get(key) == null:
			continue
		var allowed: PackedStringArray = setting[1]
		var picked: Variant = Params.optional_enum(params, key, "", allowed)
		if picked is Errors.McpError:
			return picked
		var index: int = allowed.find(str(picked))
		if Params.whole(tile_set.get(key)) != index:
			changes.append("%s -> %s" % [key, str(picked)])
			tile_set.set(key, index)
	var source_id: int = -1
	if params.get("add_atlas") != null:
		var added: Variant = _add_atlas(tile_set, params["add_atlas"], changes)
		if added is Errors.McpError:
			return added
		source_id = added
	if params.get("source") != null:
		var picked_source: Variant = TilemapData.pick_source(params["source"], tile_set, "atlas", "source")
		if picked_source is Errors.McpError:
			return picked_source
		source_id = picked_source
	var needs_source: bool = false
	for key: String in ["create_tiles", "remove_tiles"]:
		if params.get(key) != null:
			needs_source = true
	for key: String in ["physics", "terrains", "custom_data"]:
		if TilemapData.dict_has(params.get(key), "tiles") or TilemapData.dict_has(params.get(key), "collision_tiles") or TilemapData.dict_has(params.get(key), "no_collision_tiles"):
			needs_source = true
	if needs_source and source_id < 0:
		var only: Variant = TilemapData.pick_source(null, tile_set, "atlas", "source")
		if only is Errors.McpError:
			return only
		source_id = only
	var atlas: TileSetAtlasSource = tile_set.get_source(source_id) if source_id >= 0 else null
	if params.get("create_tiles") != null:
		var made: Variant = _create_tiles(atlas, params["create_tiles"], "create_tiles")
		if made is Errors.McpError:
			return made
		if Params.whole(made) > 0:
			changes.append("created %d tiles in source %d" % [Params.whole(made), source_id])
	if params.get("remove_tiles") != null:
		var list: Variant = _coords_list(params["remove_tiles"], "remove_tiles")
		if list is Errors.McpError:
			return list
		var removed: int = 0
		for coords: Vector2i in list:
			if not atlas.has_tile(coords):
				return Errors.invalid_params("remove_tiles: source %d has no tile at %s." % [source_id, str(TilemapData.cell_json(coords))], TilemapData.describe_near(atlas, coords))
			atlas.remove_tile(coords)
			removed += 1
		changes.append("removed %d tiles from source %d" % [removed, source_id])
	if params.get("physics") != null:
		var physics_error: Variant = _edit_physics(tile_set, atlas, params["physics"], changes)
		if physics_error is Errors.McpError:
			return physics_error
	if params.get("terrains") != null:
		var terrain_error: Variant = _edit_terrains(tile_set, atlas, params["terrains"], changes)
		if terrain_error is Errors.McpError:
			return terrain_error
	if params.get("custom_data") != null:
		var custom_error: Variant = _edit_custom_data(tile_set, atlas, params["custom_data"], changes)
		if custom_error is Errors.McpError:
			return custom_error
	return null


## Adds an atlas source. Returns its id or an error.
func _add_atlas(tile_set: TileSet, raw: Variant, changes: Array) -> Variant:
	if not raw is Dictionary:
		return Errors.invalid_params("add_atlas must be {\"texture\": \"res://tiles.png\", \"id\"?, \"texture_region_size\"?, \"margins\"?, \"separation\"?, \"create_tiles\"?}.")
	var spec: Dictionary = raw
	for name: Variant in spec:
		if not str(name) in ["texture", "id", "texture_region_size", "margins", "separation", "create_tiles", "use_texture_padding"]:
			return Errors.invalid_params("add_atlas has an unknown key %s." % str(name), "It takes texture, id, texture_region_size, margins, separation, create_tiles and use_texture_padding.")
	if not spec.get("texture") is String or str(spec["texture"]).is_empty():
		return Errors.invalid_params("add_atlas.texture is required: the res:// path of an image (PNG, ...).")
	var normalized: Variant = Paths.normalize(str(spec["texture"]))
	if normalized is Errors.McpError:
		return normalized
	var texture_path: String = normalized
	if not Paths.file_exists(texture_path):
		return Paths.not_found(texture_path, "texture")
	var texture: Resource = ResourceLoader.load(texture_path) if ResourceLoader.exists(texture_path) else null
	if not texture is Texture2D:
		return Errors.invalid_params(
			"%s is not an imported texture." % texture_path,
			"Images are usable after the editor imported them: call wait_for_import (it imports new files) and try again.",
			{"texture": texture_path}
		)
	var id: int = tile_set.get_next_source_id()
	if spec.get("id") != null:
		if not TilemapData._is_whole(spec["id"]) or Params.whole(spec["id"]) < 0:
			return Errors.invalid_params("add_atlas.id must be a whole number of 0 or more.")
		id = Params.whole(spec["id"])
		if tile_set.has_source(id):
			return Errors.already_exists("The TileSet already has a source with id %d." % id, "Sources: %s. Leave id out to take the next free one." % JSON.stringify(TilemapData.sources_brief(tile_set)))
	var atlas: TileSetAtlasSource = TileSetAtlasSource.new()
	atlas.texture = texture
	atlas.texture_region_size = tile_set.tile_size
	for key: String in ["texture_region_size", "margins", "separation"]:
		if spec.get(key) == null:
			continue
		var value: Variant = TilemapData.parse_cell(spec[key], "add_atlas." + key)
		if value is Errors.McpError:
			return value
		var vector: Vector2i = value
		if (key == "texture_region_size" and (vector.x < 1 or vector.y < 1)) or vector.x < 0 or vector.y < 0:
			return Errors.invalid_params("add_atlas.%s must be %s." % [key, "at least [1, 1]" if key == "texture_region_size" else "0 or more on both axes"])
		atlas.set(key, vector)
	if spec.get("use_texture_padding") != null:
		if not spec["use_texture_padding"] is bool:
			return Errors.invalid_params("add_atlas.use_texture_padding must be true or false.")
		atlas.use_texture_padding = spec["use_texture_padding"]
	var grid: Vector2i = atlas.get_atlas_grid_size()
	if grid.x < 1 or grid.y < 1:
		var texture_size: Vector2 = (texture as Texture2D).get_size()
		return Errors.invalid_params(
			"%s (%dx%d pixels) holds no whole tile of %s pixels with these margins." % [texture_path, int(texture_size.x), int(texture_size.y), str(TilemapData.cell_json(atlas.texture_region_size))],
			"Pass a smaller texture_region_size (or tile_size), or smaller margins."
		)
	tile_set.add_source(atlas, id)
	changes.append("added atlas source %d (%s, a %dx%d grid of %dx%d pixels)" % [id, texture_path, grid.x, grid.y, atlas.texture_region_size.x, atlas.texture_region_size.y])
	var made: Variant = _create_tiles(atlas, spec.get("create_tiles", "opaque"), "add_atlas.create_tiles")
	if made is Errors.McpError:
		tile_set.remove_source(id)
		return made
	if Params.whole(made) > 0:
		changes.append("created %d tiles in source %d" % [Params.whole(made), id])
	return id


## Creates tiles in an atlas: "opaque" (every grid cell with a visible
## pixel), "all", "none" or a list of [x, y]. Returns the count or an error.
static func _create_tiles(atlas: TileSetAtlasSource, raw: Variant, key: String) -> Variant:
	var grid: Vector2i = atlas.get_atlas_grid_size()
	var wanted: Array[Vector2i] = []
	if raw is String:
		match str(raw):
			"none":
				return 0
			"all", "opaque":
				var image: Image = null
				if str(raw) == "opaque" and atlas.texture != null:
					image = atlas.texture.get_image()
					if image != null and image.is_compressed():
						image.decompress()
				for y: int in grid.y:
					for x: int in grid.x:
						var coords: Vector2i = Vector2i(x, y)
						if image != null:
							var origin: Vector2i = atlas.margins + coords * (atlas.texture_region_size + atlas.separation)
							var region: Image = image.get_region(Rect2i(origin, atlas.texture_region_size))
							if region.is_invisible():
								continue
						wanted.append(coords)
			_:
				return Errors.invalid_params("%s must be \"opaque\", \"all\", \"none\" or a list of [x, y]." % key)
	else:
		var list: Variant = _coords_list(raw, key)
		if list is Errors.McpError:
			return list
		wanted = list
	var made: int = 0
	for coords: Vector2i in wanted:
		if coords.x < 0 or coords.y < 0 or coords.x >= grid.x or coords.y >= grid.y:
			return Errors.invalid_params("%s: %s is outside the atlas grid of %dx%d." % [key, str(TilemapData.cell_json(coords)), grid.x, grid.y])
		if atlas.has_tile(coords) or atlas.get_tile_at_coords(coords) != Vector2i(-1, -1):
			continue
		atlas.create_tile(coords)
		made += 1
	return made


static func _coords_list(raw: Variant, key: String) -> Variant:
	if not TilemapData.is_filled_array(raw):
		return Errors.invalid_params("%s must be a non-empty list of [x, y]." % key)
	var list: Array = raw
	if list.size() > MAX_TILE_LIST:
		return Errors.invalid_params("%s may hold at most %d coordinates." % [key, MAX_TILE_LIST])
	var out: Array[Vector2i] = []
	for i: int in list.size():
		var coords: Variant = TilemapData.parse_cell(list[i], "%s[%d]" % [key, i])
		if coords is Errors.McpError:
			return coords
		out.append(coords)
	return out


## The atlas tiles a list names ("all" or [[x, y], ...]); each must exist.
static func _tiles_of(atlas: TileSetAtlasSource, raw: Variant, key: String) -> Variant:
	var out: Array[Vector2i] = []
	if raw is String and str(raw) == "all":
		for i: int in atlas.get_tiles_count():
			out.append(atlas.get_tile_id(i))
		return out
	var list: Variant = _coords_list(raw, key)
	if list is Errors.McpError:
		return list
	for coords: Vector2i in list:
		if not atlas.has_tile(coords):
			return Errors.invalid_params("%s: the atlas has no tile at %s." % [key, str(TilemapData.cell_json(coords))], TilemapData.describe_near(atlas, coords))
		out.append(coords)
	return out


func _edit_physics(tile_set: TileSet, atlas: TileSetAtlasSource, raw: Variant, changes: Array) -> Variant:
	if not raw is Dictionary:
		return Errors.invalid_params("physics must be {\"layer\"?, \"collision_layer\"?, \"collision_mask\"?, \"collision_tiles\"?: \"all\" | [[x, y], ...], \"no_collision_tiles\"?}.")
	var spec: Dictionary = raw
	for name: Variant in spec:
		if not str(name) in ["layer", "collision_layer", "collision_mask", "collision_tiles", "no_collision_tiles"]:
			return Errors.invalid_params("physics has an unknown key %s." % str(name), "It takes layer, collision_layer, collision_mask, collision_tiles and no_collision_tiles.")
	var index: int = 0
	if spec.get("layer") != null:
		if not TilemapData._is_whole(spec["layer"]) or Params.whole(spec["layer"]) < 0 or Params.whole(spec["layer"]) > tile_set.get_physics_layers_count():
			return Errors.invalid_params("physics.layer must be from 0 to %d (the next new one)." % tile_set.get_physics_layers_count())
		index = Params.whole(spec["layer"])
	if index >= tile_set.get_physics_layers_count():
		tile_set.add_physics_layer()
		changes.append("added physics layer %d" % index)
	for pair: Array in [["collision_layer", "collision_layer"], ["collision_mask", "collision_mask"]]:
		var key: String = pair[0]
		if spec.get(key) == null:
			continue
		var current: int = tile_set.get_physics_layer_collision_layer(index) if key == "collision_layer" else tile_set.get_physics_layer_collision_mask(index)
		var bits: Variant = LayerNames.apply(spec[key], current, "2d_physics", "physics." + key)
		if bits is Errors.McpError:
			return bits
		if Params.whole(bits) != current:
			if key == "collision_layer":
				tile_set.set_physics_layer_collision_layer(index, Params.whole(bits))
			else:
				tile_set.set_physics_layer_collision_mask(index, Params.whole(bits))
			changes.append("physics layer %d %s -> %s" % [index, key, str(LayerNames.numbers(Params.whole(bits)))])
	for pair: Array in [["collision_tiles", true], ["no_collision_tiles", false]]:
		var key_tiles: String = pair[0]
		if spec.get(key_tiles) == null:
			continue
		if atlas == null:
			return Errors.invalid_params("physics.%s needs an atlas source." % key_tiles)
		var tiles: Variant = _tiles_of(atlas, spec[key_tiles], "physics." + key_tiles)
		if tiles is Errors.McpError:
			return tiles
		var touched: int = 0
		for coords: Vector2i in tiles:
			var half: Vector2 = Vector2(atlas.texture_region_size * atlas.get_tile_size_in_atlas(coords)) / 2.0
			for a: int in atlas.get_alternative_tiles_count(coords):
				var data: TileData = atlas.get_tile_data(coords, atlas.get_alternative_tile_id(coords, a))
				data.set_collision_polygons_count(index, 0)
				if pair[1] == true:
					data.add_collision_polygon(index)
					data.set_collision_polygon_points(index, 0, PackedVector2Array([Vector2(-half.x, -half.y), Vector2(half.x, -half.y), Vector2(half.x, half.y), Vector2(-half.x, half.y)]))
			touched += 1
		changes.append("%s full-tile collision on %d tiles (physics layer %d)" % ["set" if pair[1] == true else "removed", touched, index])
	return null


func _edit_terrains(tile_set: TileSet, atlas: TileSetAtlasSource, raw: Variant, changes: Array) -> Variant:
	if not raw is Dictionary:
		return Errors.invalid_params("terrains must be {\"set\"?, \"mode\"?, \"terrains\"?: [{\"name\", \"color\"?}], \"tiles\"?: [{\"atlas\", \"terrain\", \"peering\"?}]}.")
	var spec: Dictionary = raw
	for name: Variant in spec:
		if not str(name) in ["set", "mode", "terrains", "tiles"]:
			return Errors.invalid_params("terrains has an unknown key %s." % str(name), "It takes set, mode, terrains and tiles.")
	var set_index: int = 0
	if spec.get("set") != null:
		if not TilemapData._is_whole(spec["set"]) or Params.whole(spec["set"]) < 0 or Params.whole(spec["set"]) > tile_set.get_terrain_sets_count():
			return Errors.invalid_params("terrains.set must be from 0 to %d (the next new one)." % tile_set.get_terrain_sets_count())
		set_index = Params.whole(spec["set"])
	if set_index >= tile_set.get_terrain_sets_count():
		tile_set.add_terrain_set()
		changes.append("added terrain set %d" % set_index)
	if spec.get("mode") != null:
		var mode_text: Variant = Params.optional_enum(spec, "mode", "", TilemapData.TERRAIN_MODES)
		if mode_text is Errors.McpError:
			var err: Errors.McpError = mode_text
			err.message = "terrains." + err.message
			return err
		var mode: int = TilemapData.TERRAIN_MODES.find(str(mode_text))
		if tile_set.get_terrain_set_mode(set_index) != mode:
			tile_set.set_terrain_set_mode(set_index, mode)
			changes.append("terrain set %d mode -> %s" % [set_index, str(mode_text)])
	if spec.get("terrains") != null:
		if not spec["terrains"] is Array:
			return Errors.invalid_params("terrains.terrains must be a list of {\"name\", \"color\"?}.")
		var list: Array = spec["terrains"]
		for i: int in list.size():
			if not TilemapData.dict_get(list[i], "name") is String:
				return Errors.invalid_params("terrains.terrains[%d] must be {\"name\": \"grass\", \"color\"?: colour}." % i)
			var item: Dictionary = list[i]
			var terrain: int = -1
			for t: int in tile_set.get_terrains_count(set_index):
				if tile_set.get_terrain_name(set_index, t) == str(item["name"]):
					terrain = t
			if terrain < 0:
				terrain = tile_set.get_terrains_count(set_index)
				tile_set.add_terrain(set_index)
				tile_set.set_terrain_name(set_index, terrain, str(item["name"]))
				changes.append("added terrain %d (%s) to set %d" % [terrain, str(item["name"]), set_index])
			if item.get("color") != null:
				var color: Dictionary = ValueParser.parse(item["color"], TYPE_COLOR, PROPERTY_HINT_NONE, "", "terrains.terrains[%d].color" % i)
				if not color["ok"]:
					return ValueParser.to_error(color, "terrains.terrains[%d].color" % i)
				var terrain_color: Color = color["value"]
				tile_set.set_terrain_color(set_index, terrain, terrain_color)
	if spec.get("tiles") != null:
		if atlas == null:
			return Errors.invalid_params("terrains.tiles needs an atlas source.")
		if not spec["tiles"] is Array:
			return Errors.invalid_params("terrains.tiles must be a list of {\"atlas\": [x, y], \"terrain\", \"peering\"?: {\"right_side\": terrain, ...}}.")
		var tiles: Array = spec["tiles"]
		for i: int in tiles.size():
			var key: String = "terrains.tiles[%d]" % i
			if not tiles[i] is Dictionary:
				return Errors.invalid_params("%s must be {\"atlas\", \"terrain\", \"peering\"?}." % key)
			var item_tile: Dictionary = tiles[i]
			var parsed_coords: Variant = TilemapData.parse_cell(item_tile.get("atlas"), key + ".atlas")
			if parsed_coords is Errors.McpError:
				return parsed_coords
			var coords: Vector2i = parsed_coords
			if not atlas.has_tile(coords):
				return Errors.invalid_params("%s: the atlas has no tile at %s." % [key, str(TilemapData.cell_json(coords))], TilemapData.describe_near(atlas, coords))
			var terrain_of: Variant = _terrain_index(tile_set, set_index, item_tile.get("terrain"), key + ".terrain", false)
			if terrain_of is Errors.McpError:
				return terrain_of
			var data: TileData = atlas.get_tile_data(coords, 0)
			data.terrain_set = set_index
			data.terrain = Params.whole(terrain_of)
			if item_tile.get("peering") != null:
				if not item_tile["peering"] is Dictionary:
					return Errors.invalid_params("%s.peering must be {\"<neighbour>\": terrain}; neighbours: %s." % [key, ", ".join(TilemapData.NEIGHBORS)])
				var peering: Dictionary = item_tile["peering"]
				for neighbor: Variant in peering:
					var bit: int = TilemapData.NEIGHBORS.find(str(neighbor))
					if bit < 0 or not data.is_valid_terrain_peering_bit(bit):
						var valid: Array = []
						for b: int in TilemapData.NEIGHBORS.size():
							if data.is_valid_terrain_peering_bit(b):
								valid.append(TilemapData.NEIGHBORS[b])
						return Errors.invalid_params("%s.peering: %s is not a peering bit of this terrain set's mode and tile shape." % [key, str(neighbor)], "Valid: %s." % ", ".join(PackedStringArray(valid)))
					var peer: Variant = _terrain_index(tile_set, set_index, peering[neighbor], "%s.peering.%s" % [key, str(neighbor)], true)
					if peer is Errors.McpError:
						return peer
					data.set_terrain_peering_bit(bit, Params.whole(peer))
		changes.append("set terrains of %d tiles (terrain set %d)" % [tiles.size(), set_index])
	return null


## A Variant type from its name, case-insensitively ("int", "String",
## "color", ...); -1 when unknown.
static func _value_type(name: String) -> int:
	for t: int in TYPE_MAX:
		if type_string(t).to_lower() == name.to_lower():
			return t
	return -1


## A terrain by index or name (allow_none: -1 or null for no terrain).
static func _terrain_index(tile_set: TileSet, set_index: int, raw: Variant, key: String, allow_none: bool) -> Variant:
	if allow_none and (raw == null or (TilemapData._is_whole(raw) and Params.whole(raw) == -1)):
		return -1
	if raw is String:
		for t: int in tile_set.get_terrains_count(set_index):
			if tile_set.get_terrain_name(set_index, t) == str(raw):
				return t
	elif TilemapData._is_whole(raw) and Params.whole(raw) >= 0 and Params.whole(raw) < tile_set.get_terrains_count(set_index):
		return Params.whole(raw)
	var names: Array = []
	for t: int in tile_set.get_terrains_count(set_index):
		names.append(tile_set.get_terrain_name(set_index, t))
	return Errors.invalid_params("%s must be a terrain of set %d by index or name; got %s." % [key, set_index, JSON.stringify(raw)], "Terrains: %s." % JSON.stringify(names))


func _edit_custom_data(tile_set: TileSet, atlas: TileSetAtlasSource, raw: Variant, changes: Array) -> Variant:
	if not raw is Dictionary:
		return Errors.invalid_params("custom_data must be {\"layers\"?: [{\"name\", \"type\"}], \"tiles\"?: [{\"atlas\", \"values\": {\"<layer>\": value}}]}.")
	var spec: Dictionary = raw
	for name: Variant in spec:
		if not str(name) in ["layers", "tiles"]:
			return Errors.invalid_params("custom_data has an unknown key %s." % str(name), "It takes layers and tiles.")
	if spec.get("layers") != null:
		if not spec["layers"] is Array:
			return Errors.invalid_params("custom_data.layers must be a list of {\"name\", \"type\"}.")
		var layers: Array = spec["layers"]
		for i: int in layers.size():
			if not TilemapData.dict_get(layers[i], "name") is String or str(TilemapData.dict_get(layers[i], "name")).is_empty():
				return Errors.invalid_params("custom_data.layers[%d] must be {\"name\": \"damage\", \"type\": \"int\"}." % i)
			var item: Dictionary = layers[i]
			var type: int = _value_type(str(item.get("type", "")))
			if type <= TYPE_NIL or type == TYPE_OBJECT or type >= TYPE_MAX:
				return Errors.invalid_params("custom_data.layers[%d].type must be a value type name such as int, float, bool, String, Color or Vector2; got %s." % [i, JSON.stringify(item.get("type"))])
			var existing: int = tile_set.get_custom_data_layer_by_name(str(item["name"]))
			if existing >= 0:
				if tile_set.get_custom_data_layer_type(existing) != type:
					return Errors.already_exists("The custom data layer %s exists with type %s." % [str(item["name"]), type_string(tile_set.get_custom_data_layer_type(existing))])
				continue
			var index: int = tile_set.get_custom_data_layers_count()
			tile_set.add_custom_data_layer()
			tile_set.set_custom_data_layer_name(index, str(item["name"]))
			tile_set.set_custom_data_layer_type(index, type)
			changes.append("added custom data layer %s (%s)" % [str(item["name"]), type_string(type)])
	if spec.get("tiles") != null:
		if atlas == null:
			return Errors.invalid_params("custom_data.tiles needs an atlas source.")
		if not spec["tiles"] is Array:
			return Errors.invalid_params("custom_data.tiles must be a list of {\"atlas\": [x, y], \"values\": {\"<layer>\": value}}.")
		var tiles: Array = spec["tiles"]
		for i: int in tiles.size():
			var key: String = "custom_data.tiles[%d]" % i
			if not TilemapData.dict_get(tiles[i], "values") is Dictionary:
				return Errors.invalid_params("%s must be {\"atlas\": [x, y], \"values\": {\"<layer>\": value}}." % key)
			var item_tile: Dictionary = tiles[i]
			var parsed_coords: Variant = TilemapData.parse_cell(item_tile.get("atlas"), key + ".atlas")
			if parsed_coords is Errors.McpError:
				return parsed_coords
			var coords: Vector2i = parsed_coords
			if not atlas.has_tile(coords):
				return Errors.invalid_params("%s: the atlas has no tile at %s." % [key, str(TilemapData.cell_json(coords))], TilemapData.describe_near(atlas, coords))
			var values: Dictionary = item_tile["values"]
			for layer_name: Variant in values:
				var layer_index: int = tile_set.get_custom_data_layer_by_name(str(layer_name))
				if layer_index < 0:
					var names: Array = []
					for c: int in tile_set.get_custom_data_layers_count():
						names.append(tile_set.get_custom_data_layer_name(c))
					return Errors.invalid_params("%s.values: there is no custom data layer %s." % [key, str(layer_name)], "Layers: %s. Add one with custom_data.layers." % JSON.stringify(names))
				var parsed: Dictionary = ValueParser.parse(values[layer_name], tile_set.get_custom_data_layer_type(layer_index), PROPERTY_HINT_NONE, "", "%s.values.%s" % [key, str(layer_name)])
				if not parsed["ok"]:
					return ValueParser.to_error(parsed, "%s.values.%s" % [key, str(layer_name)])
				for a: int in atlas.get_alternative_tiles_count(coords):
					atlas.get_tile_data(coords, atlas.get_alternative_tile_id(coords, a)).set_custom_data_by_layer_id(layer_index, parsed["value"])
		changes.append("set custom data on %d tiles" % tiles.size())
	return null
