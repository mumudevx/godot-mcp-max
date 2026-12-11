@tool
extends RefCounted
## TileMapLayer and TileSet helpers of the tilemap tools: finding the layer,
## reading cell and tile inputs, describing tile sets and cells, and the
## checks that name what a tile set really has.
##
## A TileSet holds sources by id. An atlas source (TileSetAtlasSource) cuts
## its texture into a grid of texture_region_size cells (after margins, with
## separation between them); a tile sits at an atlas coordinate and may span
## several grid cells (size_in_atlas). Every tile has alternative 0 and may
## have more alternatives (other TileData: other physics, colours,
## terrains). Flips and transpose are not alternatives of their own: they
## are bits added to the alternative id of a cell (TRANSFORM_FLIP_H,
## TRANSFORM_FLIP_V, TRANSFORM_TRANSPOSE). A scenes collection source
## (TileSetScenesCollectionSource) holds scenes by id; a cell shows one with
## atlas coordinate (0, 0) and the scene id as alternative. Physics,
## navigation, occlusion and custom data layers, and terrain sets with their
## terrains, are declared on the TileSet; each tile's TileData has its
## values for them (collision polygons, terrain and peering bits, custom
## values).

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const SceneAccess := preload("res://addons/godot_mcp_max/core/scene_access.gd")
const VariantCodec := preload("res://addons/godot_mcp_max/core/variant_codec.gd")
const LayerNames := preload("res://addons/godot_mcp_max/core/layer_names.gd")

const TRANSFORM_BITS: int = TileSetAtlasSource.TRANSFORM_FLIP_H | TileSetAtlasSource.TRANSFORM_FLIP_V | TileSetAtlasSource.TRANSFORM_TRANSPOSE
const MAX_COORD: int = 32767
## How many tiles near an asked coordinate an error lists.
const NEAR_TILES: int = 12
const SHAPES: PackedStringArray = ["square", "isometric", "half_offset_square", "hexagon"]
const LAYOUTS: PackedStringArray = ["stacked", "stacked_offset", "stairs_right", "stairs_down", "diamond_right", "diamond_down"]
const OFFSET_AXES: PackedStringArray = ["horizontal", "vertical"]
const TERRAIN_MODES: PackedStringArray = ["match_corners_and_sides", "match_corners", "match_sides"]
## Peering bit names, in the order of TileSet.CellNeighbor.
const NEIGHBORS: PackedStringArray = [
	"right_side", "right_corner", "bottom_right_side", "bottom_right_corner", "bottom_side", "bottom_corner",
	"bottom_left_side", "bottom_left_corner", "left_side", "left_corner", "top_left_side", "top_left_corner",
	"top_side", "top_corner", "top_right_side", "top_right_corner",
]
const RECIPE: String = "Make one with tilemap_setup_tileset: {\"path\": \"<layer>\", \"tile_size\": [16, 16], \"add_atlas\": {\"texture\": \"res://tiles.png\"}} (add \"save_as\": \"res://tiles.tres\" to keep it in its own file); it cuts the texture into tiles. Then paint with tilemap_set_cell or tilemap_fill_rect."


## The TileMapLayer at path in the scene of root, or an error. A TileMap
## (the deprecated node) is refused with the editor's way to convert it.
static func layer_at(root: Node, path: String, key: String = "path") -> Variant:
	var resolved: Variant = SceneAccess.resolve(root, path, key)
	if resolved is Errors.McpError:
		return resolved
	var node: Node = resolved
	var label: String = SceneAccess.node_path(root, node)
	if node.get_class() == "TileMap":
		var layers: Array = []
		for child: Node in node.get_children():
			if child is TileMapLayer:
				layers.append(SceneAccess.node_path(root, child))
		return Errors.invalid_params(
			"%s is a TileMap, the node Godot 4.3 deprecated; the tilemap tools work on TileMapLayer nodes." % label,
			"Convert it in the editor: select the TileMap, open the TileMap panel at the bottom and choose \"Extract TileMap layers as individual TileMapLayer nodes\" in its toolbar menu (the tool icon), then address the new layers. Or add a TileMapLayer with add_node.",
			{"path": label, "class": "TileMap", "layers": layers}
		)
	if not node is TileMapLayer:
		return Errors.invalid_params(
			"%s is a %s, not a TileMapLayer." % [label, node.get_class()],
			"Pass the path of a TileMapLayer node (add one with add_node, type TileMapLayer).",
			{"path": label, "class": node.get_class()}
		)
	return node


## The layer's TileSet, or an error with the recipe for making one.
static func tile_set_of(root: Node, layer: TileMapLayer) -> Variant:
	if layer.tile_set != null:
		return layer.tile_set
	return Errors.invalid_params(
		"%s has no TileSet, so it has no tiles to paint." % SceneAccess.node_path(root, layer),
		RECIPE,
		{"path": SceneAccess.node_path(root, layer)}
	)


# --- typed access to JSON values ------------------------------------------------------


static func is_filled_array(value: Variant) -> bool:
	if not value is Array:
		return false
	var arr: Array = value
	return not arr.is_empty()


static func dict_has(value: Variant, key: String) -> bool:
	if not value is Dictionary:
		return false
	var dict: Dictionary = value
	return dict.has(key)


## dict[key] when value is a Dictionary that has key, else null.
static func dict_get(value: Variant, key: String) -> Variant:
	if not value is Dictionary:
		return null
	var dict: Dictionary = value
	return dict.get(key)


# --- inputs --------------------------------------------------------------------------


## A map or atlas coordinate from [x, y] (or {"x", "y"}). Returns a Vector2i
## or an error.
static func parse_cell(raw: Variant, key: String) -> Variant:
	var x: Variant = null
	var y: Variant = null
	if raw is Array:
		var arr: Array = raw
		if arr.size() == 2:
			x = arr[0]
			y = arr[1]
	elif raw is Dictionary:
		var dict: Dictionary = raw
		x = dict.get("x")
		y = dict.get("y")
	elif raw is Vector2i:
		return raw
	if not _is_whole(x) or not _is_whole(y):
		return Errors.invalid_params("%s must be [x, y] with two integers; got %s." % [key, JSON.stringify(raw)], "Cells and atlas coordinates are whole numbers, for example [3, -2].")
	var cx: int = Params.whole(x)
	var cy: int = Params.whole(y)
	if absi(cx) > MAX_COORD or absi(cy) > MAX_COORD:
		return Errors.invalid_params("%s is out of range: coordinates go from -%d to %d." % [key, MAX_COORD, MAX_COORD])
	return Vector2i(cx, cy)


static func _is_whole(value: Variant) -> bool:
	if value is int:
		return true
	if value is float:
		var f: float = value
		return is_finite(f) and f == floorf(f)
	return false


## A rectangle of cells from {"from": [x, y], "to": [x, y]} (inclusive) or
## {"position": [x, y], "size": [w, h]}. Returns a Rect2i or an error.
static func parse_rect(raw: Variant, key: String) -> Variant:
	if not raw is Dictionary:
		return Errors.invalid_params("%s must be {\"from\": [x, y], \"to\": [x, y]} (inclusive) or {\"position\": [x, y], \"size\": [w, h]}." % key)
	var dict: Dictionary = raw
	if dict.has("from") or dict.has("to"):
		var a: Variant = parse_cell(dict.get("from"), key + ".from")
		if a is Errors.McpError:
			return a
		var b: Variant = parse_cell(dict.get("to"), key + ".to")
		if b is Errors.McpError:
			return b
		var from: Vector2i = a
		var to: Vector2i = b
		var low: Vector2i = Vector2i(mini(from.x, to.x), mini(from.y, to.y))
		var high: Vector2i = Vector2i(maxi(from.x, to.x), maxi(from.y, to.y))
		return Rect2i(low, high - low + Vector2i.ONE)
	var p: Variant = parse_cell(dict.get("position"), key + ".position")
	if p is Errors.McpError:
		return p
	var s: Variant = parse_cell(dict.get("size"), key + ".size")
	if s is Errors.McpError:
		return s
	var size: Vector2i = s
	if size.x < 1 or size.y < 1:
		return Errors.invalid_params("%s.size must be at least [1, 1]." % key)
	var position: Vector2i = p
	return Rect2i(position, size)


static func rect_json(rect: Rect2i) -> Dictionary:
	return {"position": [rect.position.x, rect.position.y], "size": [rect.size.x, rect.size.y]}


static func cell_json(cell: Vector2i) -> Array:
	return [cell.x, cell.y]


## Reads a tile input against a TileSet. Returns {"kind": "atlas" | "scene"
## | "terrain" | "erase", "source", "atlas", "alternative", "terrain_set",
## "terrain"} or an error that names what the TileSet has.
static func parse_tile(raw: Variant, tile_set: TileSet, key: String) -> Variant:
	if raw == null:
		return {"kind": "erase", "source": -1, "atlas": Vector2i(-1, -1), "alternative": -1}
	if not raw is Dictionary:
		return Errors.invalid_params(
			"%s must be a tile: {\"source\"?, \"atlas\": [x, y], \"alternative\"?, \"flip_h\"?, \"flip_v\"?, \"transpose\"?}, {\"terrain_set\", \"terrain\"}, {\"scene\": id} or null to erase." % key,
			"Read the tiles the TileSet has with tilemap_get_info."
		)
	var dict: Dictionary = raw
	for name: Variant in dict:
		if not str(name) in ["source", "atlas", "alternative", "flip_h", "flip_v", "transpose", "terrain_set", "terrain", "scene"]:
			return Errors.invalid_params("%s has an unknown key %s." % [key, str(name)], "A tile takes source, atlas, alternative, flip_h, flip_v, transpose; or terrain_set and terrain; or scene.")
	if dict.has("terrain_set") or dict.has("terrain"):
		return _parse_terrain(dict, tile_set, key)
	if dict.has("scene"):
		return _parse_scene_tile(dict, tile_set, key)
	if not dict.has("atlas"):
		return Errors.invalid_params("%s needs atlas ([x, y]), terrain_set and terrain, or scene." % key, "Read the tiles with tilemap_get_info.")
	var source_id: Variant = pick_source(dict.get("source"), tile_set, "atlas", key)
	if source_id is Errors.McpError:
		return source_id
	var source: TileSetAtlasSource = tile_set.get_source(Params.whole(source_id))
	var coords: Variant = parse_cell(dict["atlas"], key + ".atlas")
	if coords is Errors.McpError:
		return coords
	var atlas: Vector2i = coords
	if not source.has_tile(atlas):
		var origin: Vector2i = source.get_tile_at_coords(atlas)
		if origin != Vector2i(-1, -1):
			return Errors.invalid_params(
				"%s.atlas %s is inside the larger tile at %s of source %d; cells name a tile by its top-left atlas coordinate." % [key, str(cell_json(atlas)), str(cell_json(origin)), Params.whole(source_id)],
				"Use atlas %s." % str(cell_json(origin)),
				{"source": Params.whole(source_id), "atlas": cell_json(atlas), "tile": cell_json(origin)}
			)
		return Errors.invalid_params(
			"Source %d has no tile at atlas %s." % [Params.whole(source_id), str(cell_json(atlas))],
			"%s Make tiles with tilemap_setup_tileset (create_tiles)." % describe_near(source, atlas),
			{"source": Params.whole(source_id), "atlas": cell_json(atlas), "atlas_size": cell_json(source.get_atlas_grid_size()), "near": near_tiles(source, atlas), "tiles_total": source.get_tiles_count()}
		)
	var alternative: int = 0
	if dict.get("alternative") != null:
		if not _is_whole(dict["alternative"]) or Params.whole(dict["alternative"]) < 0:
			return Errors.invalid_params("%s.alternative must be a whole number of 0 or more." % key)
		alternative = Params.whole(dict["alternative"])
	var base: int = alternative & ~TRANSFORM_BITS
	if not source.has_alternative_tile(atlas, base):
		var alternatives: Array = []
		for i: int in source.get_alternative_tiles_count(atlas):
			alternatives.append(source.get_alternative_tile_id(atlas, i))
		return Errors.invalid_params(
			"The tile at atlas %s of source %d has no alternative %d." % [str(cell_json(atlas)), Params.whole(source_id), base],
			"Its alternatives: %s. Flips and transpose are flip_h, flip_v and transpose, not alternatives." % str(alternatives),
			{"alternatives": alternatives}
		)
	for flag: Array in [["flip_h", TileSetAtlasSource.TRANSFORM_FLIP_H], ["flip_v", TileSetAtlasSource.TRANSFORM_FLIP_V], ["transpose", TileSetAtlasSource.TRANSFORM_TRANSPOSE]]:
		var value: Variant = dict.get(str(flag[0]))
		if value == null:
			continue
		if not value is bool:
			return Errors.invalid_params("%s.%s must be true or false." % [key, str(flag[0])])
		if value == true:
			alternative |= Params.whole(flag[1])
		else:
			alternative &= ~Params.whole(flag[1])
	return {"kind": "atlas", "source": Params.whole(source_id), "atlas": atlas, "alternative": alternative}


static func _parse_scene_tile(dict: Dictionary, tile_set: TileSet, key: String) -> Variant:
	var source_id: Variant = pick_source(dict.get("source"), tile_set, "scenes", key)
	if source_id is Errors.McpError:
		return source_id
	var source: TileSetScenesCollectionSource = tile_set.get_source(Params.whole(source_id))
	if not _is_whole(dict["scene"]):
		return Errors.invalid_params("%s.scene must be the id of a scene in the scenes collection source." % key)
	var scene_id: int = Params.whole(dict["scene"])
	if not source.has_scene_tile_id(scene_id):
		var ids: Array = []
		for i: int in source.get_scene_tiles_count():
			ids.append(source.get_scene_tile_id(i))
		return Errors.invalid_params("Source %d has no scene with id %d." % [Params.whole(source_id), scene_id], "Its scene ids: %s." % str(ids), {"scenes": ids})
	return {"kind": "scene", "source": Params.whole(source_id), "atlas": Vector2i(0, 0), "alternative": scene_id}


static func _parse_terrain(dict: Dictionary, tile_set: TileSet, key: String) -> Variant:
	if dict.has("atlas") or dict.has("scene") or dict.has("source"):
		return Errors.invalid_params("%s mixes a terrain with an atlas tile; pass either terrain_set and terrain, or source and atlas." % key)
	if tile_set.get_terrain_sets_count() == 0:
		return Errors.invalid_params(
			"The TileSet has no terrain sets.",
			"Add one with tilemap_setup_tileset (terrains: {\"mode\": \"match_sides\", \"terrains\": [{\"name\": \"grass\"}], \"tiles\": [...]}), or paint atlas tiles."
		)
	var set_raw: Variant = dict.get("terrain_set", 0)
	if not _is_whole(set_raw) or Params.whole(set_raw) < 0 or Params.whole(set_raw) >= tile_set.get_terrain_sets_count():
		return Errors.invalid_params("%s.terrain_set must be from 0 to %d." % [key, tile_set.get_terrain_sets_count() - 1], "Terrain sets: %s." % JSON.stringify(terrain_sets_json(tile_set)))
	var terrain_set: int = Params.whole(set_raw)
	var terrain_raw: Variant = dict.get("terrain")
	var terrain: int = -2
	if terrain_raw is String:
		for i: int in tile_set.get_terrains_count(terrain_set):
			if tile_set.get_terrain_name(terrain_set, i) == str(terrain_raw):
				terrain = i
	elif _is_whole(terrain_raw):
		terrain = Params.whole(terrain_raw)
	if terrain < 0 or terrain >= tile_set.get_terrains_count(terrain_set):
		var names: Array = []
		for i: int in tile_set.get_terrains_count(terrain_set):
			names.append("%d (%s)" % [i, tile_set.get_terrain_name(terrain_set, i)])
		return Errors.invalid_params(
			"%s.terrain must be a terrain of terrain set %d, by index or name; got %s." % [key, terrain_set, JSON.stringify(terrain_raw)],
			"Its terrains: %s." % (", ".join(PackedStringArray(names)) if not names.is_empty() else "none"),
			{"terrain_set": terrain_set}
		)
	return {"kind": "terrain", "source": -1, "atlas": Vector2i(-1, -1), "alternative": -1, "terrain_set": terrain_set, "terrain": terrain}


## The source id a tile input names, or the only source of the wanted kind
## ("atlas" or "scenes"). Returns the id or an error naming the sources.
static func pick_source(raw: Variant, tile_set: TileSet, kind: String, key: String) -> Variant:
	var fitting: Array = []
	for i: int in tile_set.get_source_count():
		var id: int = tile_set.get_source_id(i)
		var source: TileSetSource = tile_set.get_source(id)
		if (kind == "atlas" and source is TileSetAtlasSource) or (kind == "scenes" and source is TileSetScenesCollectionSource):
			fitting.append(id)
	if raw == null:
		if fitting.size() == 1:
			return fitting[0]
		if fitting.is_empty():
			return Errors.invalid_params(
				"The TileSet has no %s source." % ("atlas" if kind == "atlas" else "scenes collection"),
				"Sources: %s. %s" % [JSON.stringify(sources_brief(tile_set)), "Add an atlas with tilemap_setup_tileset (add_atlas)." if kind == "atlas" else "Add a scenes collection in the editor's TileSet panel."],
				{"sources": sources_brief(tile_set)}
			)
		return Errors.invalid_params(
			"The TileSet has %d %s sources; %s.source must name one." % [fitting.size(), kind, key],
			"Sources: %s." % JSON.stringify(sources_brief(tile_set)),
			{"sources": sources_brief(tile_set)}
		)
	if not _is_whole(raw) or not tile_set.has_source(Params.whole(raw)):
		return Errors.invalid_params(
			"The TileSet has no source with id %s." % JSON.stringify(raw),
			"Sources: %s." % JSON.stringify(sources_brief(tile_set)),
			{"sources": sources_brief(tile_set)}
		)
	if not Params.whole(raw) in fitting:
		return Errors.invalid_params(
			"Source %d is not %s source." % [Params.whole(raw), "an atlas" if kind == "atlas" else "a scenes collection"],
			"Sources: %s." % JSON.stringify(sources_brief(tile_set)),
			{"sources": sources_brief(tile_set)}
		)
	return Params.whole(raw)


# --- describing ----------------------------------------------------------------------


## [{"id", "type", "texture"?, "atlas_size"?, "tiles_total"}] of a TileSet.
static func sources_brief(tile_set: TileSet) -> Array:
	var out: Array = []
	for i: int in tile_set.get_source_count():
		var id: int = tile_set.get_source_id(i)
		var source: TileSetSource = tile_set.get_source(id)
		var entry: Dictionary = {"id": id, "type": source_type(source)}
		if source is TileSetAtlasSource:
			var atlas: TileSetAtlasSource = source
			entry["texture"] = _path_or_null(atlas.texture)
			entry["atlas_size"] = cell_json(atlas.get_atlas_grid_size())
			entry["tiles_total"] = atlas.get_tiles_count()
		elif source is TileSetScenesCollectionSource:
			entry["tiles_total"] = (source as TileSetScenesCollectionSource).get_scene_tiles_count()
		out.append(entry)
	return out


static func source_type(source: TileSetSource) -> String:
	if source is TileSetAtlasSource:
		return "atlas"
	if source is TileSetScenesCollectionSource:
		return "scenes"
	return source.get_class()


static func _path_or_null(resource: Resource) -> Variant:
	if resource == null:
		return null
	var path: String = resource.resource_path
	if path.is_empty() or path.contains("::"):
		return null
	return path


## The tiles of an atlas closest to coords (by grid distance), as [x, y].
static func near_tiles(source: TileSetAtlasSource, coords: Vector2i) -> Array:
	var all: Array = []
	for i: int in source.get_tiles_count():
		all.append(source.get_tile_id(i))
	all.sort_custom(func(a: Vector2i, b: Vector2i) -> bool:
		var da: int = absi(a.x - coords.x) + absi(a.y - coords.y)
		var db: int = absi(b.x - coords.x) + absi(b.y - coords.y)
		if da != db:
			return da < db
		return a.y < b.y or (a.y == b.y and a.x < b.x))
	var out: Array = []
	for tile: Vector2i in all.slice(0, NEAR_TILES):
		out.append(cell_json(tile))
	return out


static func describe_near(source: TileSetAtlasSource, coords: Vector2i) -> String:
	var grid: Vector2i = source.get_atlas_grid_size()
	var near: Array = near_tiles(source, coords)
	if near.is_empty():
		return "The source has no tiles yet (its atlas grid is %dx%d)." % [grid.x, grid.y]
	return "The atlas grid is %dx%d with %d tiles; the nearest: %s." % [grid.x, grid.y, source.get_tiles_count(), JSON.stringify(near)]


static func terrain_sets_json(tile_set: TileSet) -> Array:
	var out: Array = []
	for s: int in tile_set.get_terrain_sets_count():
		var terrains: Array = []
		for t: int in tile_set.get_terrains_count(s):
			terrains.append({"name": tile_set.get_terrain_name(s, t), "color": VariantCodec.encode(tile_set.get_terrain_color(s, t))})
		out.append({"index": s, "mode": TERRAIN_MODES[tile_set.get_terrain_set_mode(s)], "terrains": terrains})
	return out


## The TileSet part of tilemap_get_info.
static func describe_tile_set(tile_set: TileSet, include_tiles: bool, limit: int) -> Dictionary:
	var out: Dictionary = {
		"path": _path_or_null(tile_set),
		"built_in": _path_or_null(tile_set) == null,
		"tile_size": cell_json(tile_set.tile_size),
		"tile_shape": SHAPES[tile_set.tile_shape],
		"tile_layout": LAYOUTS[tile_set.tile_layout],
		"tile_offset_axis": OFFSET_AXES[tile_set.tile_offset_axis],
	}
	var sources: Array = []
	var listed: int = 0
	for i: int in tile_set.get_source_count():
		var id: int = tile_set.get_source_id(i)
		var source: TileSetSource = tile_set.get_source(id)
		var entry: Dictionary = {"id": id, "type": source_type(source)}
		if source is TileSetAtlasSource:
			var atlas: TileSetAtlasSource = source
			entry["texture"] = _path_or_null(atlas.texture)
			entry["texture_region_size"] = cell_json(atlas.texture_region_size)
			entry["margins"] = cell_json(atlas.margins)
			entry["separation"] = cell_json(atlas.separation)
			entry["atlas_size"] = cell_json(atlas.get_atlas_grid_size())
			entry["tiles_total"] = atlas.get_tiles_count()
			if include_tiles:
				var tiles: Array = []
				for t: int in atlas.get_tiles_count():
					if listed >= limit:
						entry["tiles_truncated"] = true
						break
					tiles.append(tile_json(tile_set, atlas, atlas.get_tile_id(t)))
					listed += 1
				entry["tiles"] = tiles
		elif source is TileSetScenesCollectionSource:
			var scenes: TileSetScenesCollectionSource = source
			entry["tiles_total"] = scenes.get_scene_tiles_count()
			if include_tiles:
				var list: Array = []
				for t: int in scenes.get_scene_tiles_count():
					var scene_id: int = scenes.get_scene_tile_id(t)
					var packed: PackedScene = scenes.get_scene_tile_scene(scene_id)
					list.append({"scene": scene_id, "path": _path_or_null(packed)})
				entry["scenes"] = list
		sources.append(entry)
	out["sources"] = sources
	out["terrain_sets"] = terrain_sets_json(tile_set)
	var physics: Array = []
	for p: int in tile_set.get_physics_layers_count():
		var layer_bits: int = tile_set.get_physics_layer_collision_layer(p)
		var mask_bits: int = tile_set.get_physics_layer_collision_mask(p)
		physics.append({
			"index": p,
			"collision_layer": LayerNames.numbers(layer_bits), "collision_layer_names": LayerNames.names(layer_bits, "2d_physics"),
			"collision_mask": LayerNames.numbers(mask_bits), "collision_mask_names": LayerNames.names(mask_bits, "2d_physics"),
		})
	out["physics_layers"] = physics
	var navigation: Array = []
	for n: int in tile_set.get_navigation_layers_count():
		navigation.append({"index": n, "layers": LayerNames.numbers(tile_set.get_navigation_layer_layers(n))})
	out["navigation_layers"] = navigation
	var occlusion: Array = []
	for o: int in tile_set.get_occlusion_layers_count():
		occlusion.append({"index": o, "light_mask": tile_set.get_occlusion_layer_light_mask(o)})
	out["occlusion_layers"] = occlusion
	var custom: Array = []
	for c: int in tile_set.get_custom_data_layers_count():
		custom.append({"index": c, "name": tile_set.get_custom_data_layer_name(c), "type": type_string(tile_set.get_custom_data_layer_type(c))})
	out["custom_data_layers"] = custom
	return out


## One atlas tile: {"atlas", "size_in_atlas", "alternatives", "terrain_set"?,
## "terrain"?, "peering"?, "has_collision"?, "custom_data"?}.
static func tile_json(tile_set: TileSet, atlas: TileSetAtlasSource, coords: Vector2i) -> Dictionary:
	var alternatives: Array = []
	for i: int in atlas.get_alternative_tiles_count(coords):
		alternatives.append(atlas.get_alternative_tile_id(coords, i))
	var entry: Dictionary = {"atlas": cell_json(coords), "size_in_atlas": cell_json(atlas.get_tile_size_in_atlas(coords)), "alternatives": alternatives}
	var data: TileData = atlas.get_tile_data(coords, 0)
	if data == null:
		return entry
	if data.terrain_set >= 0:
		entry["terrain_set"] = data.terrain_set
		entry["terrain"] = data.terrain
		var peering: Dictionary = {}
		for bit: int in NEIGHBORS.size():
			if data.is_valid_terrain_peering_bit(bit) and data.get_terrain_peering_bit(bit) >= 0:
				peering[NEIGHBORS[bit]] = data.get_terrain_peering_bit(bit)
		entry["peering"] = peering
	if tile_set.get_physics_layers_count() > 0:
		var collision: bool = false
		for p: int in tile_set.get_physics_layers_count():
			if data.get_collision_polygons_count(p) > 0:
				collision = true
		entry["has_collision"] = collision
	var custom: Dictionary = custom_data_json(tile_set, data)
	if not custom.is_empty():
		entry["custom_data"] = custom
	return entry


## {layer name: value} of the custom data a TileData has set.
static func custom_data_json(tile_set: TileSet, data: TileData) -> Dictionary:
	var out: Dictionary = {}
	for c: int in tile_set.get_custom_data_layers_count():
		var name: String = tile_set.get_custom_data_layer_name(c)
		var value: Variant = data.get_custom_data_by_layer_id(c)
		if value != null:
			out[name if not name.is_empty() else str(c)] = VariantCodec.encode(value)
	return out


## What a cell holds: {"cell", "empty", "source"?, "atlas"?, "alternative"?,
## "flip_h"?, "flip_v"?, "transpose"?, "scene"?, "terrain_set"?, "terrain"?,
## "custom_data"?, "missing"?, "local_position"}.
static func cell_info(layer: TileMapLayer, cell: Vector2i) -> Dictionary:
	var out: Dictionary = {"cell": cell_json(cell)}
	var source_id: int = layer.get_cell_source_id(cell)
	out["empty"] = source_id < 0
	out["local_position"] = VariantCodec.encode(layer.map_to_local(cell))
	if source_id < 0:
		return out
	var atlas: Vector2i = layer.get_cell_atlas_coords(cell)
	var alternative: int = layer.get_cell_alternative_tile(cell)
	out["source"] = source_id
	var tile_set: TileSet = layer.tile_set
	var source: TileSetSource = tile_set.get_source(source_id) if tile_set != null and tile_set.has_source(source_id) else null
	if source is TileSetScenesCollectionSource:
		out["scene"] = alternative
		if not (source as TileSetScenesCollectionSource).has_scene_tile_id(alternative):
			out["missing"] = true
		return out
	out["atlas"] = cell_json(atlas)
	out["alternative"] = alternative & ~TRANSFORM_BITS
	out["flip_h"] = (alternative & TileSetAtlasSource.TRANSFORM_FLIP_H) != 0
	out["flip_v"] = (alternative & TileSetAtlasSource.TRANSFORM_FLIP_V) != 0
	out["transpose"] = (alternative & TileSetAtlasSource.TRANSFORM_TRANSPOSE) != 0
	if source == null or not missing_reason(layer, cell).is_empty():
		out["missing"] = true
		return out
	var data: TileData = layer.get_cell_tile_data(cell)
	if data != null:
		if data.terrain_set >= 0:
			out["terrain_set"] = data.terrain_set
			out["terrain"] = data.terrain
		var custom: Dictionary = custom_data_json(tile_set, data)
		if not custom.is_empty():
			out["custom_data"] = custom
		if tile_set.get_physics_layers_count() > 0:
			var colliding: bool = false
			for i: int in tile_set.get_physics_layers_count():
				if data.get_collision_polygons_count(i) > 0:
					colliding = true
			out["has_collision"] = colliding
	return out


## Why a used cell points at nothing ("" when its tile exists).
static func missing_reason(layer: TileMapLayer, cell: Vector2i) -> String:
	var tile_set: TileSet = layer.tile_set
	var source_id: int = layer.get_cell_source_id(cell)
	if tile_set == null:
		return "no TileSet"
	if not tile_set.has_source(source_id):
		return "source %d does not exist" % source_id
	var source: TileSetSource = tile_set.get_source(source_id)
	var atlas: Vector2i = layer.get_cell_atlas_coords(cell)
	var alternative: int = layer.get_cell_alternative_tile(cell)
	if source is TileSetScenesCollectionSource:
		if not (source as TileSetScenesCollectionSource).has_scene_tile_id(alternative):
			return "source %d has no scene %d" % [source_id, alternative]
		return ""
	if not source.has_tile(atlas):
		return "source %d has no tile at %s" % [source_id, str(cell_json(atlas))]
	if not source.has_alternative_tile(atlas, alternative & ~TRANSFORM_BITS):
		return "the tile at %s of source %d has no alternative %d" % [str(cell_json(atlas)), source_id, alternative & ~TRANSFORM_BITS]
	return ""


## [source, atlas x, atlas y, alternative] of a cell (source -1 when empty).
static func cell_value(layer: TileMapLayer, cell: Vector2i) -> PackedInt32Array:
	var source_id: int = layer.get_cell_source_id(cell)
	if source_id < 0:
		return PackedInt32Array([-1, -1, -1, -1])
	var atlas: Vector2i = layer.get_cell_atlas_coords(cell)
	return PackedInt32Array([source_id, atlas.x, atlas.y, layer.get_cell_alternative_tile(cell)])


## True when a cell holds what a parsed tile describes (terrain: its tile
## data's terrain; a tile without the transform bits matches any flip only
## when match_flips is false).
static func cell_matches(layer: TileMapLayer, cell: Vector2i, tile: Dictionary) -> bool:
	var source_id: int = layer.get_cell_source_id(cell)
	match str(tile["kind"]):
		"erase":
			return source_id < 0
		"terrain":
			if source_id < 0:
				return false
			var data: TileData = layer.get_cell_tile_data(cell)
			return data != null and data.terrain_set == Params.whole(tile["terrain_set"]) and data.terrain == Params.whole(tile["terrain"])
		_:
			if source_id != Params.whole(tile["source"]):
				return false
			var atlas: Vector2i = tile["atlas"]
			if layer.get_cell_atlas_coords(cell) != atlas:
				return false
			if tile.get("any_alternative", false) == true:
				return true
			return layer.get_cell_alternative_tile(cell) == Params.whole(tile["alternative"])


## Writes a parsed (non-terrain) tile into a cell.
static func put(layer: TileMapLayer, cell: Vector2i, tile: Dictionary) -> void:
	if str(tile["kind"]) == "erase":
		layer.erase_cell(cell)
	else:
		var atlas: Vector2i = tile["atlas"]
		layer.set_cell(cell, Params.whole(tile["source"]), atlas, Params.whole(tile["alternative"]))


# --- collision ---------------------------------------------------------------------


## The collision of a TileMapLayer for get_collision_info: {"path", "class",
## "collision_enabled", "tile_set", "physics_layers": [{"index", "layer",
## "layer_names", "mask", "mask_names", "tiles_with_collision",
## "cells_with_collision"}], "layer_bits", "mask_bits", "problems"}.
static func collision_json(root: Node, layer: TileMapLayer) -> Dictionary:
	var label: String = SceneAccess.node_path(root, layer)
	var out: Dictionary = {"path": label, "class": layer.get_class(), "collision_enabled": layer.collision_enabled, "tile_set": null, "physics_layers": []}
	var problems: Array = []
	var layer_bits: int = 0
	var mask_bits: int = 0
	var tile_set: TileSet = layer.tile_set
	if tile_set == null:
		out["layer_bits"] = 0
		out["mask_bits"] = 0
		out["problems"] = problems
		return out
	out["tile_set"] = _path_or_null(tile_set)
	# Tiles with at least one collision polygon, per physics layer.
	var count: int = tile_set.get_physics_layers_count()
	var tiles_with: Array[Dictionary] = []
	for i: int in count:
		tiles_with.append({})
	for s: int in tile_set.get_source_count():
		var source_id: int = tile_set.get_source_id(s)
		var source: TileSetSource = tile_set.get_source(source_id)
		if not source is TileSetAtlasSource:
			continue
		var atlas: TileSetAtlasSource = source
		for t: int in atlas.get_tiles_count():
			var coords: Vector2i = atlas.get_tile_id(t)
			for a: int in atlas.get_alternative_tiles_count(coords):
				var alternative: int = atlas.get_alternative_tile_id(coords, a)
				var data: TileData = atlas.get_tile_data(coords, alternative)
				for i: int in count:
					if data.get_collision_polygons_count(i) > 0:
						tiles_with[i][PackedInt32Array([source_id, coords.x, coords.y, alternative])] = true
	var cells_with: PackedInt32Array = PackedInt32Array()
	cells_with.resize(count)
	for cell: Vector2i in layer.get_used_cells():
		var key: PackedInt32Array = cell_value(layer, cell)
		for i: int in count:
			if tiles_with[i].has(key):
				cells_with[i] += 1
	var layers: Array = []
	for i: int in count:
		var bits: int = tile_set.get_physics_layer_collision_layer(i)
		var mask: int = tile_set.get_physics_layer_collision_mask(i)
		layer_bits |= bits
		mask_bits |= mask
		layers.append({
			"index": i,
			"layer": LayerNames.numbers(bits),
			"layer_names": LayerNames.names(bits, "2d_physics"),
			"mask": LayerNames.numbers(mask),
			"mask_names": LayerNames.names(mask, "2d_physics"),
			"tiles_with_collision": tiles_with[i].size(),
			"cells_with_collision": cells_with[i],
		})
		if tiles_with[i].is_empty():
			problems.append("physics layer %d of the tile set has no tile with a collision polygon" % i)
		elif bits == 0:
			problems.append("physics layer %d of the tile set has an empty collision_layer, so bodies cannot detect its tiles" % i)
	out["physics_layers"] = layers
	if count == 0:
		problems.append("the tile set has no physics layer, so its tiles do not collide")
	elif not layer.collision_enabled:
		problems.append("collision_enabled is off, so the tiles do not collide")
	out["layer_bits"] = layer_bits if layer.collision_enabled else 0
	out["mask_bits"] = mask_bits if layer.collision_enabled else 0
	out["problems"] = problems
	return out
