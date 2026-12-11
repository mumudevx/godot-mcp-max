@tool
extends RefCounted
## GridMap tools: add_gridmap, get_gridmap_info.
##
## GridMap lives in the gridmap module, which a custom engine build can leave
## out. The class is therefore never named as a type here: nodes are made
## with ClassDB.instantiate("GridMap") and used through call(), and both
## tools refuse with a clear error when ClassDB has no GridMap.
##
## Cells are written with set_cell_item(position, item, orientation). One
## call is one undo step: the do part sets every changed cell, the undo part
## puts back the GridMap's stored cell data ("data", the property scenes
## save), which restores the cells and their order exactly.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const SceneAccess := preload("res://addons/godot_mcp_max/core/scene_access.gd")
const ValueParser := preload("res://addons/godot_mcp_max/core/value_parser.gd")
const VariantCodec := preload("res://addons/godot_mcp_max/core/variant_codec.gd")
const Undo := preload("res://addons/godot_mcp_max/core/undo.gd")
const VisualBatch := preload("res://addons/godot_mcp_max/core/visual_batch.gd")
const LogBuffer := preload("res://addons/godot_mcp_max/core/log_buffer.gd")
const VisualSceneCommands := preload("res://addons/godot_mcp_max/commands/visual_scene_commands.gd")

const GRIDMAP_CLASS: String = "GridMap"
const INVALID_ITEM: int = -1
const MAX_CELLS_PER_CALL: int = 20000
const MAX_ORIENTATION: int = 23
const LIMIT_DEFAULT: int = 200
const LIMIT_MAX: int = 5000

var _log_buffer: LogBuffer = null


func _init(log_buffer: LogBuffer) -> void:
	_log_buffer = log_buffer


func register(router: CommandRouter) -> void:
	router.register("add_gridmap", add_gridmap)
	router.register("get_gridmap_info", get_gridmap_info)


static func _missing_module() -> Errors.McpError:
	return Errors.invalid_params(
		"This Godot build has no GridMap class (the gridmap module was left out when the engine was built).",
		"Use an official Godot build, or build the level from MeshInstance3D nodes (add_mesh_instance)."
	)


static func _summary_or_null(resource: Resource) -> Variant:
	if resource == null:
		return null
	return VisualSceneCommands.summary(resource)


static func _used_count(grid: Node) -> int:
	var used: Array = grid.call("get_used_cells")
	return used.size()


static func _has_keys(value: Variant, keys: Array) -> bool:
	var dict: Dictionary = value
	for key: Variant in keys:
		if not dict.has(key):
			return false
	return true


static func _bounds(has_bounds: bool, low: Vector3i, high: Vector3i) -> Variant:
	if not has_bounds:
		return null
	return {"from": [low.x, low.y, low.z], "to": [high.x, high.y, high.z]}


static func _is_gridmap(node: Node) -> bool:
	return node.is_class(GRIDMAP_CLASS)


## The mesh library item a JSON value names: an id or an item name. Returns
## the id (INVALID_ITEM for null) or an error listing the items.
static func _item_id(library: MeshLibrary, raw: Variant, key: String) -> Variant:
	if raw == null:
		return INVALID_ITEM
	if library == null:
		return Errors.invalid_params("%s needs a mesh library; the GridMap has none." % key, "Pass mesh_library (a MeshLibrary file).")
	var id: int = INVALID_ITEM
	if raw is String:
		id = library.find_item_by_name(str(raw))
	elif raw is int or (raw is float and Params.num(raw) == floorf(Params.num(raw))):
		id = Params.whole(raw)
		if not library.get_item_list().has(id):
			id = INVALID_ITEM
	else:
		return Errors.invalid_params("%s must be an item id, an item name or null (clears the cell)." % key)
	if id == INVALID_ITEM:
		var items: Array = _library_items(library)
		var names: Array = []
		for item: Dictionary in items:
			names.append(item["name"])
		return Errors.invalid_params(
			"The mesh library has no item %s (at %s)." % [JSON.stringify(raw), key],
			"Items: %s." % (", ".join(PackedStringArray(names.map(func(n: Variant) -> String: return str(n)))) if not names.is_empty() else "none; the library is empty"),
			{"items": items}
		)
	return id


static func _library_items(library: MeshLibrary) -> Array:
	var out: Array = []
	if library == null:
		return out
	for id: int in library.get_item_list():
		out.append({"id": id, "name": library.get_item_name(id)})
	return out


## An orientation index from an int (0..23) or rotation degrees [x, y, z]
## in multiples of 90. Returns the index or an error.
static func _orientation(grid: Node, raw: Variant, key: String) -> Variant:
	if raw == null:
		return 0
	if raw is int or (raw is float and Params.num(raw) == floorf(Params.num(raw))):
		var index: int = Params.whole(raw)
		if index < 0 or index > MAX_ORIENTATION:
			return Errors.invalid_params("%s must be an orientation index from 0 to %d, or rotation degrees [x, y, z] in steps of 90." % [key, MAX_ORIENTATION])
		return index
	var parsed: Dictionary = ValueParser.parse(raw, TYPE_VECTOR3, PROPERTY_HINT_NONE, "", key)
	if not parsed["ok"]:
		return Errors.invalid_params("%s must be an orientation index from 0 to %d, or rotation degrees [x, y, z] in steps of 90." % [key, MAX_ORIENTATION])
	var degrees: Vector3 = parsed["value"]
	for i: int in 3:
		if absf(fmod(degrees[i], 90.0)) > 0.001:
			return Errors.invalid_params("%s: GridMap cells turn in steps of 90 degrees; got %s." % [key, degrees])
	var basis: Basis = Basis.from_euler(Vector3(deg_to_rad(degrees.x), deg_to_rad(degrees.y), deg_to_rad(degrees.z)))
	var index_value: Variant = grid.call("get_orthogonal_index_from_basis", basis)
	return Params.whole(index_value)


static func _cell(raw: Variant, key: String) -> Variant:
	var parsed: Dictionary = ValueParser.parse(raw, TYPE_VECTOR3I, PROPERTY_HINT_NONE, "", key)
	if not parsed["ok"]:
		return ValueParser.to_error(parsed, key)
	return parsed["value"]


# --- add_gridmap -----------------------------------------------------------------


## Returns {"path", "created", "mesh_library", "cell_size", "cells_set",
## "cells_cleared", "used_cells", "changes"} plus the edit fields.
func add_gridmap(params: Dictionary) -> Variant:
	if not ClassDB.class_exists(GRIDMAP_CLASS):
		return _missing_module()
	var path_param: Variant = Params.optional_string(params, "path", "")
	if path_param is Errors.McpError:
		return path_param
	var clear: Variant = Params.optional_bool(params, "clear", false)
	if clear is Errors.McpError:
		return clear
	for key: String in ["cells", "fill"]:
		if params.get(key) != null and not params[key] is Array:
			return Errors.invalid_params("%s must be an array." % key)
	var target: Variant = await SceneAccess.target(params, _log_buffer)
	if target is Errors.McpError:
		return target
	var info: Dictionary = target
	var root: Node = info["root"]
	var batch: VisualBatch = VisualBatch.new(root)
	var grid: Node = null
	var created: bool = false
	if not str(path_param).is_empty():
		var resolved: Variant = SceneAccess.resolve(root, str(path_param), "path")
		if resolved is Errors.McpError:
			return resolved
		var found: Node = resolved
		if not _is_gridmap(found):
			return Errors.invalid_params("%s is a %s, not a GridMap." % [SceneAccess.node_path(root, found), found.get_class()], "Leave path out to create a GridMap.")
		grid = found
	else:
		var parent_result: Variant = VisualSceneCommands.parent_node(root, params)
		if parent_result is Errors.McpError:
			return parent_result
		var parent: Node = parent_result
		var name_result: Variant = VisualSceneCommands.new_name(params, parent, GRIDMAP_CLASS)
		if name_result is Errors.McpError:
			return name_result
		grid = ClassDB.instantiate(GRIDMAP_CLASS)
		grid.name = str(name_result)
		created = true
		batch.add_node(parent, grid)
	var live: bool = not created
	for key: String in ["mesh_library", "cell_size"]:
		if params.get(key) != null:
			var err: Errors.McpError = batch.set_value(grid, live, key, params[key], key)
			if err != null:
				batch.discard()
				return err
	# The library the cells refer to: the one being set, else the node's.
	var library: MeshLibrary = null
	for plan: Dictionary in batch.plans:
		if plan["property"] == "mesh_library":
			library = plan["new"]
	if params.get("mesh_library") == null:
		library = grid.get("mesh_library")
	var wanted: Variant = _wanted_cells(grid, library, params)
	if wanted is Errors.McpError:
		batch.discard()
		return wanted
	var cells: Dictionary = wanted
	var old_cells: Dictionary = {}
	for position: Vector3i in grid.call("get_used_cells"):
		old_cells[position] = [Params.whole(grid.call("get_cell_item", position)), Params.whole(grid.call("get_cell_item_orientation", position))]
	var cleared_all: bool = clear == true
	var final_cells: Dictionary = {} if cleared_all else old_cells.duplicate()
	var cells_set: int = 0
	var cells_cleared: int = 0
	var touched: Dictionary = {}
	if cleared_all:
		for position: Vector3i in old_cells:
			touched[position] = true
	for position: Vector3i in cells:
		var cell: Array = cells[position]
		var item: int = cell[0]
		var before: Array = final_cells.get(position, [INVALID_ITEM, 0])
		if item == INVALID_ITEM:
			if final_cells.has(position):
				cells_cleared += 1
			final_cells.erase(position)
		else:
			if before[0] != item or before[1] != cell[1]:
				cells_set += 1
			final_cells[position] = cell
		touched[position] = true
	if cleared_all:
		cells_cleared += old_cells.size()
	var changed_cells: Array[Vector3i] = []
	for position: Vector3i in touched:
		var now: Array = final_cells.get(position, [INVALID_ITEM, 0])
		var was: Array = old_cells.get(position, [INVALID_ITEM, 0])
		if now[0] != was[0] or (now[0] != INVALID_ITEM and now[1] != was[1]):
			changed_cells.append(position)
	if created:
		for position: Vector3i in changed_cells:
			var now: Array = final_cells.get(position, [INVALID_ITEM, 0])
			grid.call("set_cell_item", position, now[0], now[1])
	var fields: Dictionary = {}
	var action: String = ("Add GridMap %s" % grid.name) if created else ("Edit GridMap %s" % SceneAccess.node_path(root, grid))
	if created or changed_cells.is_empty():
		var committed: Variant = batch.commit(action)
		if committed is Errors.McpError:
			return committed
		fields = committed
	else:
		var step: Undo.Step = Undo.begin(action, root)
		batch._record(step.manager)
		for position: Vector3i in changed_cells:
			var now: Array = final_cells.get(position, [INVALID_ITEM, 0])
			step.manager.add_do_method(grid, "set_cell_item", position, now[0], now[1])
		# The stored cell data keeps cells in the order they were added; putting
		# the old data back restores that order too (cell by cell it would not).
		step.manager.add_undo_property(grid, "data", grid.get("data"))
		fields = step.commit()
	var library_now: MeshLibrary = grid.get("mesh_library")
	var result: Dictionary = {
		"path": SceneAccess.node_path(root, grid),
		"created": created,
		"mesh_library": _summary_or_null(library_now),
		"cell_size": VariantCodec.encode(grid.get("cell_size")),
		"cells_set": cells_set,
		"cells_cleared": cells_cleared,
		"used_cells": _used_count(grid),
		"changes": batch.changes(),
	}
	return VisualSceneCommands.finish(result, fields, info["flags"])


## The requested cells: {Vector3i: [item, orientation]} (item INVALID_ITEM
## clears), cells after fill boxes. Returns the dictionary or an error.
static func _wanted_cells(grid: Node, library: MeshLibrary, params: Dictionary) -> Variant:
	var out: Dictionary = {}
	var fill: Variant = params.get("fill")
	if fill is Array:
		var boxes: Array = fill
		for i: int in boxes.size():
			if not boxes[i] is Dictionary:
				return Errors.invalid_params("fill[%d] must be an object {from, to, item, orientation?}." % i)
			var box: Dictionary = boxes[i]
			for key: String in ["from", "to"]:
				if not box.has(key):
					return Errors.invalid_params("fill[%d] needs %s." % [i, key])
			if not box.has("item"):
				return Errors.invalid_params("fill[%d] needs item (an id, a name, or null to clear)." % i)
			var from: Variant = _cell(box["from"], "fill[%d].from" % i)
			if from is Errors.McpError:
				return from
			var to: Variant = _cell(box["to"], "fill[%d].to" % i)
			if to is Errors.McpError:
				return to
			var item: Variant = _item_id(library, box["item"], "fill[%d].item" % i)
			if item is Errors.McpError:
				return item
			var orientation: Variant = _orientation(grid, box.get("orientation"), "fill[%d].orientation" % i)
			if orientation is Errors.McpError:
				return orientation
			var a: Vector3i = from
			var b: Vector3i = to
			var low: Vector3i = a.min(b)
			var high: Vector3i = a.max(b)
			var size: Vector3i = high - low + Vector3i.ONE
			if size.x * size.y * size.z + out.size() > MAX_CELLS_PER_CALL:
				return Errors.invalid_params("One call may set at most %d cells." % MAX_CELLS_PER_CALL, "Split the fill into several calls.")
			for x: int in range(low.x, high.x + 1):
				for y: int in range(low.y, high.y + 1):
					for z: int in range(low.z, high.z + 1):
						out[Vector3i(x, y, z)] = [item, orientation]
	var cells: Variant = params.get("cells")
	if cells is Array:
		var list: Array = cells
		if list.size() + out.size() > MAX_CELLS_PER_CALL:
			return Errors.invalid_params("One call may set at most %d cells." % MAX_CELLS_PER_CALL, "Split the cells into several calls.")
		for i: int in list.size():
			if not list[i] is Dictionary:
				return Errors.invalid_params("cells[%d] must be an object {position, item, orientation?}." % i)
			var entry: Dictionary = list[i]
			if not entry.has("position"):
				return Errors.invalid_params("cells[%d] needs position [x, y, z]." % i)
			if not entry.has("item"):
				return Errors.invalid_params("cells[%d] needs item (an id, a name, or null to clear)." % i)
			var position: Variant = _cell(entry["position"], "cells[%d].position" % i)
			if position is Errors.McpError:
				return position
			var item: Variant = _item_id(library, entry["item"], "cells[%d].item" % i)
			if item is Errors.McpError:
				return item
			var orientation: Variant = _orientation(grid, entry.get("orientation"), "cells[%d].orientation" % i)
			if orientation is Errors.McpError:
				return orientation
			out[position] = [item, orientation]
	return out


# --- get_gridmap_info ------------------------------------------------------------


## Returns {"path", "mesh_library", "items": [{"id", "name", "count"}],
## "cell_size", "used_cells", "bounds", "cells": [{"position", "item",
## "name"?, "orientation"}], "truncated"}.
func get_gridmap_info(params: Dictionary) -> Variant:
	if not ClassDB.class_exists(GRIDMAP_CLASS):
		return _missing_module()
	var path_param: Variant = Params.required_string(params, "path")
	if path_param is Errors.McpError:
		return path_param
	var limit: Variant = Params.optional_int(params, "limit", LIMIT_DEFAULT, 0, LIMIT_MAX)
	if limit is Errors.McpError:
		return limit
	var region: Variant = params.get("region")
	var low: Vector3i = Vector3i.ZERO
	var high: Vector3i = Vector3i.ZERO
	if region != null:
		if not region is Dictionary or not _has_keys(region, ["from", "to"]):
			return Errors.invalid_params("region must be an object {from: [x, y, z], to: [x, y, z]}.")
		var region_dict: Dictionary = region
		var from: Variant = _cell(region_dict["from"], "region.from")
		if from is Errors.McpError:
			return from
		var to: Variant = _cell(region_dict["to"], "region.to")
		if to is Errors.McpError:
			return to
		var a: Vector3i = from
		var b: Vector3i = to
		low = a.min(b)
		high = a.max(b)
	var target: Variant = await SceneAccess.target(params, _log_buffer)
	if target is Errors.McpError:
		return target
	var info: Dictionary = target
	var root: Node = info["root"]
	var resolved: Variant = SceneAccess.resolve(root, str(path_param), "path")
	if resolved is Errors.McpError:
		return resolved
	var grid: Node = resolved
	if not _is_gridmap(grid):
		return Errors.invalid_params("%s is a %s, not a GridMap." % [SceneAccess.node_path(root, grid), grid.get_class()])
	var library: MeshLibrary = grid.get("mesh_library")
	var counts: Dictionary = {}
	var used: Array = grid.call("get_used_cells")
	var has_bounds: bool = false
	var min_cell: Vector3i = Vector3i.ZERO
	var max_cell: Vector3i = Vector3i.ZERO
	var listed: Array = []
	var matching: int = 0
	used.sort_custom(func(a: Vector3i, b: Vector3i) -> bool:
		if a.y != b.y:
			return a.y < b.y
		if a.z != b.z:
			return a.z < b.z
		return a.x < b.x)
	for raw: Variant in used:
		var position: Vector3i = raw
		var item: int = Params.whole(grid.call("get_cell_item", position))
		counts[item] = Params.whole(counts.get(item, 0)) + 1
		min_cell = position if not has_bounds else min_cell.min(position)
		max_cell = position if not has_bounds else max_cell.max(position)
		has_bounds = true
		if region != null and (position.x < low.x or position.y < low.y or position.z < low.z or position.x > high.x or position.y > high.y or position.z > high.z):
			continue
		matching += 1
		if listed.size() < Params.whole(limit):
			var cell: Dictionary = {
				"position": [position.x, position.y, position.z],
				"item": item,
				"orientation": Params.whole(grid.call("get_cell_item_orientation", position)),
			}
			if library != null and library.get_item_list().has(item):
				cell["name"] = library.get_item_name(item)
			listed.append(cell)
	var items: Array = []
	for entry: Dictionary in _library_items(library):
		entry["count"] = Params.whole(counts.get(entry["id"], 0))
		items.append(entry)
	for item_id: Variant in counts:
		if library == null or not library.get_item_list().has(Params.whole(item_id)):
			items.append({"id": item_id, "name": null, "count": counts[item_id]})
	var result: Dictionary = {
		"path": SceneAccess.node_path(root, grid),
		"mesh_library": _summary_or_null(library),
		"items": items,
		"cell_size": VariantCodec.encode(grid.get("cell_size")),
		"used_cells": used.size(),
		"bounds": _bounds(has_bounds, min_cell, max_cell),
		"cells": listed,
		"matching_cells": matching,
		"truncated": matching > listed.size(),
	}
	var flags: Dictionary = info["flags"]
	result.merge(flags)
	return result
