@tool
extends RefCounted
## Navigation tools: setup_navigation_region, bake_navigation_mesh,
## setup_navigation_agent, set_navigation_layers, get_navigation_info.
##
## Bakes use the region's own bake (NavigationRegion2D.bake_navigation_polygon,
## NavigationRegion3D.bake_navigation_mesh) on a thread, as the editor's Bake
## button does, and wait for bake_finished. The baked vertices and polygons
## are stored properties of the NavigationPolygon / NavigationMesh, so the
## batch (core/visual_batch.gd) snapshots the resource before the bake and
## records what changed: undo restores the previous mesh. A bake that runs
## past its timeout leaves nothing changed: the old mesh is put back when the
## thread finishes. A region whose mesh is saved in its own file is baked in
## the editor's global history and the file is saved (as edit_resource
## does). The region must be in the scene tree to bake (source geometry is
## parsed from the tree), so a new region is added for the bake and then
## recorded as an ordinary add.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const Paths := preload("res://addons/godot_mcp_max/core/paths.gd")
const SceneAccess := preload("res://addons/godot_mcp_max/core/scene_access.gd")
const ValueParser := preload("res://addons/godot_mcp_max/core/value_parser.gd")
const VariantCodec := preload("res://addons/godot_mcp_max/core/variant_codec.gd")
const NodeRules := preload("res://addons/godot_mcp_max/core/node_rules.gd")
const EditorFiles := preload("res://addons/godot_mcp_max/core/editor_files.gd")
const VisualBatch := preload("res://addons/godot_mcp_max/core/visual_batch.gd")
const LayerNames := preload("res://addons/godot_mcp_max/core/layer_names.gd")
const PhysicsData := preload("res://addons/godot_mcp_max/core/physics_data.gd")
const GameSession := preload("res://addons/godot_mcp_max/core/game_session.gd")
const LogBuffer := preload("res://addons/godot_mcp_max/core/log_buffer.gd")

const GAME_CALL_TIMEOUT_MS: int = 15000
const MAX_INSTANCE: int = 63
const MAX_PATHS: int = 200
const MAX_POINTS: int = 4096
const DEFAULT_BAKE_TIMEOUT_MS: int = 30000
const MAX_BAKE_TIMEOUT_MS: int = 600000
const SOURCE_MODES: PackedStringArray = ["root_children", "group_with_children", "group_explicit"]
const GEOMETRY_TYPES: PackedStringArray = ["meshes", "colliders", "both"]
## Region agent setting: [property, dimensions that have it].
const REGION_SETTINGS: Dictionary = {
	"agent_radius": ["agent_radius", [2, 3]],
	"agent_height": ["agent_height", [3]],
	"agent_max_climb": ["agent_max_climb", [3]],
	"agent_max_slope": ["agent_max_slope", [3]],
	"cell_size": ["cell_size", [2, 3]],
	"cell_height": ["cell_height", [3]],
}
## Agent setting: [property, dimensions that have it].
const AGENT_SETTINGS: Dictionary = {
	"radius": ["radius", [2, 3]],
	"height": ["height", [3]],
	"max_speed": ["max_speed", [2, 3]],
	"path_desired_distance": ["path_desired_distance", [2, 3]],
	"target_desired_distance": ["target_desired_distance", [2, 3]],
	"path_max_distance": ["path_max_distance", [2, 3]],
}
## avoidance key: agent property.
const AVOIDANCE_SETTINGS: Dictionary = {
	"enabled": "avoidance_enabled",
	"neighbor_distance": "neighbor_distance",
	"max_neighbors": "max_neighbors",
	"time_horizon": "time_horizon_agents",
	"time_horizon_obstacles": "time_horizon_obstacles",
	"priority": "avoidance_priority",
}

## Restorers waiting for timed-out bakes (a Callable does not keep its
## RefCounted object alive).
static var _restorers: Array[Restorer] = []

var _log_buffer: LogBuffer = null
var _session: GameSession = null


## Waits for a region's bake_finished.
class BakeWaiter:
	extends RefCounted

	var done: bool = false

	func finish() -> void:
		done = true


## Puts stored values back on an object (a bake that finished after its
## call timed out).
class Restorer:
	extends RefCounted

	var target: Object = null
	var values: Dictionary = {}
	var done: bool = false

	func run() -> void:
		done = true
		if is_instance_valid(target):
			for key: Variant in values:
				target.set(str(key), values[key])


func _init(log_buffer: LogBuffer, session: GameSession) -> void:
	_log_buffer = log_buffer
	_session = session


func register(router: CommandRouter) -> void:
	router.register("setup_navigation_region", setup_navigation_region)
	router.register("bake_navigation_mesh", bake_navigation_mesh)
	router.register("setup_navigation_agent", setup_navigation_agent)
	router.register("set_navigation_layers", set_navigation_layers)
	router.register("get_navigation_info", get_navigation_info)


static func _finish(result: Dictionary, fields: Variant, flags: Variant) -> Dictionary:
	if fields is Dictionary:
		var field_values: Dictionary = fields
		result.merge(field_values)
	if flags is Dictionary:
		var flag_fields: Dictionary = flags
		result.merge(flag_fields)
	return result


static func _tree() -> SceneTree:
	return Engine.get_main_loop() as SceneTree


## 2 or 3 for a navigation node (agents are plain Nodes, so the dimension
## comes from the class), else the node's own dimension.
static func nav_dimension(node: Node) -> int:
	var name: String = node.get_class()
	if name.ends_with("2D"):
		return 2
	if name.ends_with("3D"):
		return 3
	return PhysicsData.dimension_of(node)


static func is_region(node: Node) -> bool:
	return node is NavigationRegion2D or node is NavigationRegion3D


static func is_agent(node: Node) -> bool:
	return node is NavigationAgent2D or node is NavigationAgent3D


static func is_link(node: Node) -> bool:
	return node is NavigationLink2D or node is NavigationLink3D


static func is_obstacle(node: Node) -> bool:
	return node is NavigationObstacle2D or node is NavigationObstacle3D


## The navigation resource property of a region.
static func resource_property(region: Node) -> String:
	return "navigation_polygon" if region is NavigationRegion2D else "navigation_mesh"


static func region_resource(region: Node) -> Resource:
	var value: Variant = region.get(resource_property(region))
	if value is Resource:
		var resource: Resource = value
		return resource
	return null


## A new navigation resource for a dimension.
static func new_resource(dimension: int) -> Resource:
	if dimension == 2:
		return NavigationPolygon.new()
	return NavigationMesh.new()


## A new region node for a dimension.
static func new_region(dimension: int) -> Node:
	if dimension == 2:
		return NavigationRegion2D.new()
	return NavigationRegion3D.new()


## A new agent node for a dimension.
static func new_agent(dimension: int) -> Node:
	if dimension == 2:
		return NavigationAgent2D.new()
	return NavigationAgent3D.new()


## True when a resource is saved in its own file (not built into a scene).
static func is_external(resource: Resource) -> bool:
	return resource != null and not resource.resource_path.is_empty() and not resource.resource_path.contains("::")


static func _layer_kind(dimension: int) -> String:
	return "2d_navigation" if dimension == 2 else "3d_navigation"


## {"polygons", "vertices", "bounds"} of a NavigationPolygon or NavigationMesh.
static func mesh_stats(resource: Resource) -> Dictionary:
	if resource is NavigationPolygon:
		var polygon: NavigationPolygon = resource
		var vertices_2d: PackedVector2Array = polygon.vertices
		var rect: Rect2 = Rect2()
		for i: int in vertices_2d.size():
			if i == 0:
				rect = Rect2(vertices_2d[0], Vector2.ZERO)
			else:
				rect = rect.expand(vertices_2d[i])
		return {"polygons": polygon.get_polygon_count(), "vertices": vertices_2d.size(), "bounds": VariantCodec.encode(rect) if not vertices_2d.is_empty() else null}
	if resource is NavigationMesh:
		var mesh: NavigationMesh = resource
		var vertices_3d: PackedVector3Array = mesh.vertices
		var box: AABB = AABB()
		for i: int in vertices_3d.size():
			if i == 0:
				box = AABB(vertices_3d[0], Vector3.ZERO)
			else:
				box = box.expand(vertices_3d[i])
		return {"polygons": mesh.get_polygon_count(), "vertices": vertices_3d.size(), "bounds": VariantCodec.encode(box) if not vertices_3d.is_empty() else null}
	return {"polygons": 0, "vertices": 0, "bounds": null}


## {"mode", "geometry", "group"?} of a navigation resource's source settings.
static func source_json(resource: Resource) -> Dictionary:
	if resource == null:
		return {}
	var mode: int = 0
	var geometry: int = 0
	var group: String = ""
	if resource is NavigationPolygon:
		var polygon: NavigationPolygon = resource
		mode = polygon.source_geometry_mode
		geometry = polygon.parsed_geometry_type
		group = str(polygon.source_geometry_group_name)
	else:
		var mesh: NavigationMesh = resource
		mode = mesh.geometry_source_geometry_mode
		geometry = mesh.geometry_parsed_geometry_type
		group = str(mesh.geometry_source_group_name)
	var out: Dictionary = {"mode": SOURCE_MODES[mode], "geometry": GEOMETRY_TYPES[geometry]}
	if mode != 0:
		out["group"] = group
	return out


## Nodes of the parsed set that can give geometry, for the empty-bake hint.
static func source_candidates(region: Node, resource: Resource) -> int:
	var source: Dictionary = source_json(resource)
	var starts: Array[Node] = []
	var with_children: bool = true
	if source["mode"] == "root_children":
		starts.append(region)
	else:
		for node: Node in region.get_tree().get_nodes_in_group(StringName(str(source.get("group", "")))):
			starts.append(node)
		with_children = source["mode"] == "group_with_children"
	var geometry: String = source["geometry"]
	var count: int = 0
	var stack: Array[Node] = starts.duplicate()
	var first: bool = true
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		if node != region and _gives_geometry(node, geometry):
			count += 1
		if with_children or first:
			stack.append_array(node.get_children())
		first = false
	return count


static func _gives_geometry(node: Node, geometry: String) -> bool:
	var meshes: bool = geometry != "colliders"
	var colliders: bool = geometry != "meshes"
	if meshes and (node is MeshInstance3D or node is MultiMeshInstance3D or node is CSGShape3D or node is GridMap or node is MeshInstance2D or node is MultiMeshInstance2D or node is Polygon2D or node is TileMapLayer):
		return true
	if colliders and (node is StaticBody3D or node is StaticBody2D or node is GridMap or node is TileMapLayer or (node is CSGShape3D and (node as CSGShape3D).use_collision)):
		return true
	return false


## The bake problems of a region after a bake.
static func bake_warnings(root: Node, region: Node, resource: Resource) -> Array:
	var out: Array = []
	var label: String = SceneAccess.node_path(root, region)
	var dimension: int = 2 if region is NavigationRegion2D else 3
	var map_cell: float = Params.num(ProjectSettings.get_setting("navigation/%dd/default_cell_size" % dimension, 1.0 if dimension == 2 else 0.25))
	var cell: float = Params.num(resource.get("cell_size"))
	if not is_equal_approx(cell, map_cell):
		out.append("%s: cell_size %s differs from the navigation map's cell size %s (navigation/%dd/default_cell_size); the map rasterizes the mesh at its own size and the engine reports the mismatch at runtime" % [label, str(cell), str(map_cell), dimension])
	if dimension == 3:
		var map_height: float = Params.num(ProjectSettings.get_setting("navigation/3d/default_cell_height", 0.25))
		var height: float = Params.num(resource.get("cell_height"))
		if not is_equal_approx(height, map_height):
			out.append("%s: cell_height %s differs from the map's cell height %s (navigation/3d/default_cell_height)" % [label, str(height), str(map_height)])
	if Params.whole(mesh_stats(resource)["polygons"]) > 0:
		return out
	var source: Dictionary = source_json(resource)
	var candidates: int = source_candidates(region, resource)
	if dimension == 2 and (resource as NavigationPolygon).get_outline_count() == 0:
		out.append("%s: the bake made no polygons: the navigation polygon has no outline (in 2D the walkable area comes from outlines; parsed geometry only cuts holes). Pass outline." % label)
	elif candidates == 0:
		if source["mode"] == "root_children":
			out.append("%s: the bake made no polygons: nothing under the region gives %s geometry (source mode root_children parses the region's children). Move the floor under the region, or use source mode group_with_children with a group." % [label, source["geometry"]])
		else:
			out.append("%s: the bake made no polygons: no node of group %s gives %s geometry." % [label, str(source.get("group", "")), source["geometry"]])
	else:
		out.append("%s: the bake made no polygons from %d source node(s): the walkable area may be smaller than the agent (agent_radius %s), steeper than agent_max_slope, or below the cell size" % [label, candidates, str(resource.get("agent_radius"))])
	return out


## Bakes a region on a thread and waits. The region must be in the tree.
## Returns {"time_ms"} or an error; after a timeout the old vertices and
## polygons are put back when the thread finishes.
static func bake_region(region: Node, timeout_ms: int) -> Variant:
	var resource: Resource = region_resource(region)
	if region.call("is_baking") == true:
		return Errors.invalid_params("%s is already baking." % str(region.name), "Wait for that bake to finish, then call again.")
	var waiter: BakeWaiter = BakeWaiter.new()
	region.connect("bake_finished", waiter.finish, CONNECT_ONE_SHOT)
	var before: Dictionary = {}
	for key: String in ["vertices", "polygons"]:
		before[key] = resource.get(key)
	var started: int = Time.get_ticks_msec()
	if region is NavigationRegion2D:
		(region as NavigationRegion2D).bake_navigation_polygon(true)
	else:
		(region as NavigationRegion3D).bake_navigation_mesh(true)
	var deadline: int = started + timeout_ms
	while not waiter.done and Time.get_ticks_msec() < deadline:
		await _tree().process_frame
	if not waiter.done:
		if region.is_connected("bake_finished", waiter.finish):
			region.disconnect("bake_finished", waiter.finish)
		var restorer: Restorer = Restorer.new()
		restorer.target = resource
		restorer.values = before
		region.connect("bake_finished", restorer.run, CONNECT_ONE_SHOT)
		_restorers = _restorers.filter(func(item: Restorer) -> bool: return not item.done)
		_restorers.append(restorer)
		return Errors.timeout(
			"Baking %s did not finish within %d ms." % [str(region.name), timeout_ms],
			"Raise timeout_ms, or lower the detail (a larger cell_size, a smaller source). Nothing was changed: the old mesh is put back when the bake finishes.",
			{"timeout_ms": timeout_ms}
		)
	return {"time_ms": Time.get_ticks_msec() - started}


## Saves a new navigation resource to path and returns the loaded copy.
static func save_resource(resource: Resource, path: String) -> Variant:
	var dir_error: Error = DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	if dir_error != OK:
		return Errors.internal("Could not create the folder %s: %s." % [path.get_base_dir(), error_string(dir_error)])
	var err: Error = ResourceSaver.save(resource, path)
	if err != OK:
		return Errors.internal("Could not save %s: %s." % [path, error_string(err)])
	await EditorFiles.file_written(path)
	var loaded: Resource = ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_REPLACE)
	if loaded == null:
		return Errors.internal("%s was saved but could not be loaded back." % path)
	return loaded


## Checks a save_as input. Returns the path ("" when absent) or an error.
static func check_save_as(params: Dictionary) -> Variant:
	var raw: Variant = Params.optional_string(params, "save_as", "")
	if raw is Errors.McpError:
		return raw
	if str(raw).is_empty():
		return ""
	var writable: Variant = Paths.check_writable(str(raw))
	if writable is Errors.McpError:
		return writable
	var path: String = writable
	if path.get_extension().is_empty():
		path += ".tres"
	if not ["tres", "res"].has(path.get_extension().to_lower()):
		return Errors.invalid_params("save_as must name a .tres or .res file.")
	if Paths.file_exists(path):
		return Errors.already_exists("%s already exists." % path, "Pick another save_as path.", {"path": path})
	return path


func _game_call(method: String, params: Dictionary) -> Variant:
	var instance: Variant = Params.optional_int(params, "instance", 0, 0, MAX_INSTANCE)
	if instance is Errors.McpError:
		return instance
	var forwarded: Dictionary = params.duplicate()
	for key: String in ["game", "instance", "scene"]:
		forwarded.erase(key)
	return await _session.call_game(method, forwarded, GAME_CALL_TIMEOUT_MS, Params.whole(instance))


# --- setup_navigation_region -----------------------------------------------------


## Returns {"path", "class", "created", "baked"?, "saved_as"?, "changes",
## "warnings"} plus the edit fields.
func setup_navigation_region(params: Dictionary) -> Variant:
	for key: String in ["bake", "enabled"]:
		var flag: Variant = Params.optional_bool(params, key, true)
		if flag is Errors.McpError:
			return flag
	var path_param: Variant = Params.optional_string(params, "path", "")
	if path_param is Errors.McpError:
		return path_param
	var parent_param: Variant = Params.optional_string(params, "parent", ".")
	if parent_param is Errors.McpError:
		return parent_param
	var name_param: Variant = Params.optional_string(params, "name", "")
	if name_param is Errors.McpError:
		return name_param
	var dimension_param: Variant = Params.optional_enum(params, "dimension", "", PackedStringArray(["", "2d", "3d"]))
	if dimension_param is Errors.McpError:
		return dimension_param
	var timeout: Variant = Params.optional_int(params, "timeout_ms", DEFAULT_BAKE_TIMEOUT_MS, 100, MAX_BAKE_TIMEOUT_MS)
	if timeout is Errors.McpError:
		return timeout
	var save_as: Variant = check_save_as(params)
	if save_as is Errors.McpError:
		return save_as
	if params.get("source") != null and not params["source"] is Dictionary:
		return Errors.invalid_params("source must be an object: {\"mode\": root_children | group_with_children | group_explicit, \"group\"?, \"geometry\"?: meshes | colliders | both}.")
	var configure: bool = not str(path_param).is_empty()
	if configure and (params.get("parent") != null or params.get("name") != null):
		return Errors.invalid_params("Pass path to configure an existing region, or parent (and name) to add one, not both.")
	if params.get("name") != null:
		var bad_name: Errors.McpError = NodeRules.check_node_name(str(name_param))
		if bad_name != null:
			return bad_name
	var target: Variant = await SceneAccess.target(params, _log_buffer)
	if target is Errors.McpError:
		return target
	var info: Dictionary = target
	var root: Node = info["root"]
	var region: Node = null
	var parent: Node = null
	var dimension: int = 0
	if configure:
		var resolved: Variant = SceneAccess.resolve(root, str(path_param), "path")
		if resolved is Errors.McpError:
			return resolved
		region = resolved
		if not is_region(region):
			return Errors.invalid_params(
				"%s is a %s, not a NavigationRegion2D or NavigationRegion3D." % [SceneAccess.node_path(root, region), region.get_class()],
				"Pass parent (and name) to add a region, or the path of a region.",
				{"path": SceneAccess.node_path(root, region), "class": region.get_class()}
			)
		dimension = 2 if region is NavigationRegion2D else 3
		if params.get("dimension") != null and str(dimension_param) != "%dd" % dimension:
			return Errors.invalid_params("%s is a %dD region; dimension %s does not apply." % [SceneAccess.node_path(root, region), dimension, str(dimension_param)])
	else:
		var parent_resolved: Variant = SceneAccess.resolve(root, str(parent_param), "parent")
		if parent_resolved is Errors.McpError:
			return parent_resolved
		parent = parent_resolved
		dimension = PhysicsData.dimension_of(parent)
		if params.get("dimension") != null:
			var wanted: int = 2 if dimension_param == "2d" else 3
			if dimension != 0 and dimension != wanted:
				return Errors.invalid_params("%s is a %dD node; a %s region cannot go under it." % [SceneAccess.node_path(root, parent), dimension, str(dimension_param)], "Pick a %s parent, or leave dimension out." % str(dimension_param))
			dimension = wanted
		if dimension == 0:
			return Errors.invalid_params(
				"%s is a %s, so the region's dimension cannot be taken from it." % [SceneAccess.node_path(root, parent), parent.get_class()],
				"Pass dimension: 2d or 3d.",
				{"parent": SceneAccess.node_path(root, parent)}
			)
	# Check settings against the dimension before anything changes.
	for key: Variant in REGION_SETTINGS:
		var setting: Array = REGION_SETTINGS[key]
		var dims: Array = setting[1]
		if params.get(key) != null and not dims.has(dimension):
			return Errors.invalid_params("%s is a 3D setting (NavigationMesh); a NavigationPolygon has agent_radius and cell_size." % str(key))
	if params.get("outline") != null and dimension == 3:
		return Errors.invalid_params("outline is a 2D setting: a 3D region's walkable area comes from its source geometry.", "Use source to choose the geometry.")
	var outline: PackedVector2Array = PackedVector2Array()
	if params.get("outline") != null:
		var parsed_outline: Variant = _outline(params["outline"])
		if parsed_outline is Errors.McpError:
			return parsed_outline
		outline = parsed_outline
	var source: Dictionary = params.get("source", {})
	var source_values: Variant = _source_values(source)
	if source_values is Errors.McpError:
		return source_values
	var warnings: Array = []
	var external: bool = configure and is_external(region_resource(region))
	var resource_edits: bool = params.get("outline") != null or params.get("source") != null or not str(save_as).is_empty()
	for key: Variant in REGION_SETTINGS:
		if params.get(key) != null:
			resource_edits = true
	var bake: bool = params.get("bake", true) == true
	if external:
		var file: String = region_resource(region).resource_path
		if resource_edits:
			return Errors.invalid_params(
				"The navigation %s of %s is saved in %s, so this tool does not change it here." % ["polygon" if dimension == 2 else "mesh", SceneAccess.node_path(root, region), file],
				"Change its settings with edit_resource on %s, then bake it with bake_navigation_mesh." % file,
				{"resource": file}
			)
		if bake:
			if params.get("bake") == true:
				return Errors.invalid_params("%s keeps its mesh in %s; bake it with bake_navigation_mesh {\"path\": \"%s\"}, which saves the file." % [SceneAccess.node_path(root, region), file, SceneAccess.node_path(root, region)])
			bake = false
			warnings.append("Not baked: the mesh is saved in %s; bake it with bake_navigation_mesh." % file)
	var kind: String = _layer_kind(dimension)
	var batch: VisualBatch = VisualBatch.new(root)
	var live: bool = configure
	var resource: Resource = null
	if configure:
		resource = region_resource(region)
		if resource == null:
			resource = new_resource(dimension)
			batch.assign(region, resource_property(region), resource, resource_property(region))
		elif not external:
			batch.watch(resource)
	else:
		region = new_region(dimension)
		var node_name: String = str(name_param)
		if node_name.is_empty():
			node_name = VisualBatch.unique_name(parent, "NavigationRegion%dD" % dimension)
		elif parent.get_node_or_null(NodePath(node_name)) != null:
			region.free()
			return Errors.already_exists("%s already has a child named %s." % [SceneAccess.node_path(root, parent), node_name], "Pick another name, or pass path to configure that region.")
		region.name = node_name
		resource = new_resource(dimension)
		region.set(resource_property(region), resource)
	# Resource settings: set directly (the batch watches the resource).
	for key: Variant in REGION_SETTINGS:
		if params.get(key) == null:
			continue
		var raw: Variant = params[key]
		if not (raw is float or raw is int) or not is_finite(Params.num(raw)) or Params.num(raw) < 0.0 or (str(key) in ["cell_size", "cell_height"] and Params.num(raw) <= 0.0):
			_abort(batch, region, configure)
			return Errors.invalid_params("%s must be a number%s." % [str(key), " above 0" if str(key) in ["cell_size", "cell_height"] else " of 0 or more"])
		var setting_entry: Array = REGION_SETTINGS[key]
		resource.set(str(setting_entry[0]), Params.num(raw))
	if source_values is Dictionary:
		var values: Dictionary = source_values
		for key: Variant in values:
			var property: String = str(key)
			if dimension == 3:
				property = {"mode": "geometry_source_geometry_mode", "geometry": "geometry_parsed_geometry_type", "group": "geometry_source_group_name"}[str(key)]
			else:
				property = {"mode": "source_geometry_mode", "geometry": "parsed_geometry_type", "group": "source_geometry_group_name"}[str(key)]
			resource.set(property, values[key])
	if params.get("outline") != null:
		var polygon: NavigationPolygon = resource
		polygon.clear_outlines()
		polygon.add_outline(outline)
	# Node settings.
	if params.get("layers") != null:
		var bits: Variant = LayerNames.apply(params["layers"], Params.whole(region.get("navigation_layers")), kind, "layers")
		if bits is Errors.McpError:
			_abort(batch, region, configure)
			return bits
		var err_layers: Errors.McpError = batch.set_value(region, live, "navigation_layers", bits, "navigation_layers", "layers")
		if err_layers != null:
			_abort(batch, region, configure)
			return err_layers
	if params.get("enabled") != null:
		var err_enabled: Errors.McpError = batch.set_value(region, live, "enabled", params["enabled"] == true, "enabled")
		if err_enabled != null:
			_abort(batch, region, configure)
			return err_enabled
	var baked: Variant = null
	if bake:
		var added_for_bake: bool = false
		if not configure:
			parent.add_child(region, true)
			added_for_bake = true
		var result: Variant = await bake_region(region, Params.whole(timeout))
		if added_for_bake:
			parent.remove_child(region)
		if result is Errors.McpError:
			_abort(batch, region, configure)
			return result
		var timing: Dictionary = result
		var stats: Dictionary = mesh_stats(resource)
		stats["time_ms"] = timing["time_ms"]
		baked = stats
		if not configure:
			parent.add_child(region, true)
		warnings.append_array(bake_warnings(root, region, resource))
		if not configure:
			parent.remove_child(region)
	elif dimension == 2 and (resource as NavigationPolygon).get_outline_count() == 0 and not external:
		warnings.append("The navigation polygon has no outline: in 2D the walkable area comes from outlines, so a bake makes nothing until one is set.")
	if not str(save_as).is_empty():
		var copy: Resource = resource.duplicate(true)
		var loaded: Variant = await save_resource(copy, str(save_as))
		if loaded is Errors.McpError:
			_abort(batch, region, configure)
			return loaded
		var saved: Resource = loaded
		if configure:
			batch.assign(region, resource_property(region), saved, resource_property(region))
		else:
			region.set(resource_property(region), saved)
	if not configure:
		batch.add_node(parent, region)
	var fields: Variant = batch.commit(("Set up %s" % str(region.name)) if configure else ("Add %s" % str(region.name)))
	if fields is Errors.McpError:
		return fields
	var out: Dictionary = {
		"path": SceneAccess.node_path(root, region),
		"class": region.get_class(),
		"created": not configure,
		"changes": batch.changes(),
		"source": source_json(region_resource(region)),
		"warnings": warnings,
	}
	if baked != null:
		out["baked"] = baked
	if not str(save_as).is_empty():
		out["saved_as"] = save_as
	return _finish(out, fields, info["flags"])


## Undoes what a failed setup did.
static func _abort(batch: VisualBatch, region: Node, configured: bool) -> void:
	batch.discard()
	if not configured and is_instance_valid(region) and not region.is_inside_tree():
		region.free()


static func _outline(raw: Variant) -> Variant:
	if not raw is Array:
		return Errors.invalid_params("outline must be a list of at least 3 [x, y] points.")
	var list: Array = raw
	if list.size() < 3 or list.size() > MAX_POINTS:
		return Errors.invalid_params("outline needs 3 to %d points; got %d." % [MAX_POINTS, list.size()])
	var out: PackedVector2Array = PackedVector2Array()
	for i: int in list.size():
		var parsed: Dictionary = ValueParser.parse(list[i], TYPE_VECTOR2, PROPERTY_HINT_NONE, "", "outline[%d]" % i)
		if not parsed["ok"]:
			return ValueParser.to_error(parsed, "outline[%d]" % i)
		var point: Vector2 = parsed["value"]
		out.append(point)
	if absf(_area(out)) < 0.000001:
		return Errors.invalid_params("outline encloses no area: its points are on one line.")
	return out


static func _area(points: PackedVector2Array) -> float:
	var total: float = 0.0
	for i: int in points.size():
		var a: Vector2 = points[i]
		var b: Vector2 = points[(i + 1) % points.size()]
		total += a.x * b.y - b.x * a.y
	return total / 2.0


## {"mode": int, "geometry": int, "group": String} for the keys given, or an
## error.
static func _source_values(source: Dictionary) -> Variant:
	var out: Dictionary = {}
	for key: Variant in source:
		if not str(key) in ["mode", "group", "geometry"]:
			return Errors.invalid_params("source takes mode, group and geometry; %s is not one of them." % str(key))
	if source.has("mode"):
		var mode: Variant = source["mode"]
		if not mode is String or not SOURCE_MODES.has(str(mode)):
			return Errors.invalid_params("source.mode must be one of %s." % ", ".join(SOURCE_MODES))
		out["mode"] = SOURCE_MODES.find(str(mode))
		if str(mode) != "root_children":
			var group: Variant = source.get("group")
			if not group is String or str(group).is_empty():
				return Errors.invalid_params("source.mode %s needs source.group: the group whose nodes give the geometry." % str(mode))
	if source.has("group"):
		if not source["group"] is String or str(source["group"]).is_empty():
			return Errors.invalid_params("source.group must be a group name.")
		out["group"] = StringName(str(source["group"]))
	if source.has("geometry"):
		var geometry: Variant = source["geometry"]
		if not geometry is String or not GEOMETRY_TYPES.has(str(geometry)):
			return Errors.invalid_params("source.geometry must be one of %s." % ", ".join(GEOMETRY_TYPES))
		out["geometry"] = GEOMETRY_TYPES.find(str(geometry))
	return out


# --- bake_navigation_mesh --------------------------------------------------------


static func regions_under(root: Node, start: Node) -> Array[Node]:
	var out: Array[Node] = []
	var stack: Array[Node] = [start]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		if is_region(node):
			out.append(node)
		var children: Array[Node] = node.get_children()
		children.reverse()
		for child: Node in children:
			if child.owner != null or child == root:
				stack.append(child)
	return out


## Returns {"regions": [...], "skipped"?, "warnings"} plus the edit fields.
func bake_navigation_mesh(params: Dictionary) -> Variant:
	var path_param: Variant = Params.optional_string(params, "path", "")
	if path_param is Errors.McpError:
		return path_param
	var timeout: Variant = Params.optional_int(params, "timeout_ms", DEFAULT_BAKE_TIMEOUT_MS, 100, MAX_BAKE_TIMEOUT_MS)
	if timeout is Errors.McpError:
		return timeout
	var save: Variant = Params.optional_bool(params, "save", false)
	if save is Errors.McpError:
		return save
	var target: Variant = await SceneAccess.target(params, _log_buffer)
	if target is Errors.McpError:
		return target
	var info: Dictionary = target
	var root: Node = info["root"]
	var regions: Array[Node] = []
	if not str(path_param).is_empty():
		var resolved: Variant = SceneAccess.resolve(root, str(path_param), "path")
		if resolved is Errors.McpError:
			return resolved
		var node: Node = resolved
		if not is_region(node):
			return Errors.invalid_params("%s is a %s, not a navigation region." % [SceneAccess.node_path(root, node), node.get_class()], "Pass the path of a NavigationRegion2D or NavigationRegion3D, or leave path out to bake every region of the scene.")
		regions.append(node)
	else:
		regions = regions_under(root, root)
		if regions.is_empty():
			return Errors.not_found("%s has no navigation regions." % str(root.name), "Add one with setup_navigation_region.")
	var warnings: Array = []
	var skipped: Array = []
	var built_in: Array[Node] = []
	var external: Node = null
	for region: Node in regions:
		var resource: Resource = region_resource(region)
		if resource == null:
			if regions.size() == 1:
				return Errors.invalid_params("%s has no navigation %s to bake." % [SceneAccess.node_path(root, region), "polygon" if region is NavigationRegion2D else "mesh"], "Give it one with setup_navigation_region {\"path\": ...}.")
			skipped.append({"path": SceneAccess.node_path(root, region), "reason": "no navigation resource"})
		elif is_external(resource):
			if regions.size() == 1:
				external = region
			else:
				skipped.append({"path": SceneAccess.node_path(root, region), "reason": "its mesh is saved in %s; bake it alone with path, which saves the file" % resource.resource_path})
		else:
			built_in.append(region)
	var to_bake: Array[Node] = built_in.duplicate()
	if external != null:
		to_bake = [external]
	var batch: VisualBatch = VisualBatch.new(root)
	if external != null:
		var file_resource: Resource = region_resource(external)
		batch.begin_file(file_resource.resource_path, file_resource)
	var befores: Array = []
	for region: Node in to_bake:
		var resource: Resource = region_resource(region)
		batch.watch(resource)
		befores.append([resource.get("vertices"), resource.get("polygons")])
	var reports: Array = []
	for i: int in to_bake.size():
		var region: Node = to_bake[i]
		var result: Variant = await bake_region(region, Params.whole(timeout))
		if result is Errors.McpError:
			batch.discard()
			return result
		var resource: Resource = region_resource(region)
		var timing: Dictionary = result
		var entry: Dictionary = {"path": SceneAccess.node_path(root, region)}
		entry.merge(mesh_stats(resource))
		entry["time_ms"] = timing["time_ms"]
		var before: Array = befores[i]
		entry["changed"] = not (resource.get("vertices") == before[0] and resource.get("polygons") == before[1])
		if is_external(resource):
			entry["resource"] = resource.resource_path
		reports.append(entry)
		warnings.append_array(bake_warnings(root, region, resource))
	var action: String = ("Bake %s" % str(to_bake[0].name)) if to_bake.size() == 1 else "Bake navigation"
	var fields: Variant = batch.commit(action)
	if fields is Errors.McpError:
		return fields
	var out: Dictionary = {"regions": reports, "warnings": warnings}
	if not skipped.is_empty():
		out["skipped"] = skipped
	if save == true and external == null and SceneAccess.is_unsaved(root):
		var saved: Variant = _save_scene(root)
		if saved is Errors.McpError:
			return saved
		var field_values: Dictionary = fields
		field_values["unsaved"] = SceneAccess.is_unsaved(root)
	return _finish(out, fields, info["flags"])


static func _save_scene(root: Node) -> Variant:
	if root.scene_file_path.is_empty():
		return Errors.invalid_params("The scene has never been saved, so save cannot write it.", "Save it first with save_scene {\"path\": ...}.")
	if EditorInterface.get_edited_scene_root() != root:
		EditorInterface.open_scene_from_path(root.scene_file_path)
	var err: Error = EditorInterface.save_scene()
	if err != OK:
		return Errors.internal("Saving %s failed: %s." % [root.scene_file_path, error_string(err)])
	return null


# --- setup_navigation_agent ------------------------------------------------------


## Returns {"path", "class", "created", "changes", "warnings", "usage"} plus
## the edit fields.
func setup_navigation_agent(params: Dictionary) -> Variant:
	var path_param: Variant = Params.optional_string(params, "path", "")
	if path_param is Errors.McpError:
		return path_param
	var parent_param: Variant = Params.optional_string(params, "parent", "")
	if parent_param is Errors.McpError:
		return parent_param
	var name_param: Variant = Params.optional_string(params, "name", "")
	if name_param is Errors.McpError:
		return name_param
	var debug: Variant = Params.optional_bool(params, "debug", false)
	if debug is Errors.McpError:
		return debug
	var configure: bool = not str(path_param).is_empty()
	if configure == not str(parent_param).is_empty():
		return Errors.invalid_params("Pass parent (the node that moves) to add an agent, or path to configure an existing one.")
	if params.get("avoidance") != null and not params["avoidance"] is Dictionary:
		return Errors.invalid_params("avoidance must be an object: {enabled?, neighbor_distance?, max_neighbors?, time_horizon?, time_horizon_obstacles?, layers?, mask?, priority?}.")
	if params.get("properties") != null and not params["properties"] is Dictionary:
		return Errors.invalid_params("properties must be an object of property names and values.")
	if params.get("name") != null:
		var bad_name: Errors.McpError = NodeRules.check_node_name(str(name_param))
		if bad_name != null:
			return bad_name
	var target: Variant = await SceneAccess.target(params, _log_buffer)
	if target is Errors.McpError:
		return target
	var info: Dictionary = target
	var root: Node = info["root"]
	var agent: Node = null
	var parent: Node = null
	var dimension: int = 0
	if configure:
		var resolved: Variant = SceneAccess.resolve(root, str(path_param), "path")
		if resolved is Errors.McpError:
			return resolved
		agent = resolved
		if not is_agent(agent):
			return Errors.invalid_params("%s is a %s, not a NavigationAgent2D or NavigationAgent3D." % [SceneAccess.node_path(root, agent), agent.get_class()], "Pass parent to add an agent under the node that moves.")
		dimension = 2 if agent is NavigationAgent2D else 3
		parent = agent.get_parent()
	else:
		var parent_resolved: Variant = SceneAccess.resolve(root, str(parent_param), "parent")
		if parent_resolved is Errors.McpError:
			return parent_resolved
		parent = parent_resolved
		dimension = PhysicsData.dimension_of(parent)
		if dimension == 0:
			return Errors.invalid_params("%s is a %s; an agent goes under the 2D (Node2D) or 3D (Node3D) node that moves." % [SceneAccess.node_path(root, parent), parent.get_class()])
	for key: Variant in AGENT_SETTINGS:
		var entry: Array = AGENT_SETTINGS[key]
		var dims: Array = entry[1]
		if params.get(key) != null and not dims.has(dimension):
			return Errors.invalid_params("%s is a NavigationAgent3D setting; a NavigationAgent2D has radius, max_speed and the path distances." % str(key))
	var batch: VisualBatch = VisualBatch.new(root)
	var live: bool = configure
	if not configure:
		agent = new_agent(dimension)
		var node_name: String = str(name_param)
		if node_name.is_empty():
			node_name = VisualBatch.unique_name(parent, "NavigationAgent%dD" % dimension)
		elif parent.get_node_or_null(NodePath(node_name)) != null:
			agent.free()
			return Errors.already_exists("%s already has a child named %s." % [SceneAccess.node_path(root, parent), node_name], "Pick another name, or pass path to configure that agent.")
		agent.name = node_name
	var err: Errors.McpError = _plan_agent(batch, agent, live, params, dimension)
	if err != null:
		batch.discard()
		if not configure:
			agent.free()
		return err
	if not configure:
		batch.add_node(parent, agent)
	var fields: Variant = batch.commit(("Set up %s" % str(agent.name)) if configure else ("Add %s" % str(agent.name)))
	if fields is Errors.McpError:
		return fields
	var warnings: Array = []
	if not (parent is CharacterBody2D or parent is CharacterBody3D or parent is RigidBody2D or parent is RigidBody3D or parent is Node2D or parent is Node3D):
		warnings.append("The parent %s is a %s; an agent's positions follow its parent, which should be the node that moves." % [str(parent.name), parent.get_class()])
	var has_region: bool = false
	for region: Node in regions_under(root, root):
		if (2 if region is NavigationRegion2D else 3) == dimension and (Params.whole(region.get("navigation_layers")) & Params.whole(agent.get("navigation_layers"))) != 0:
			has_region = true
	if not has_region:
		warnings.append("No %dD navigation region of this scene shares a navigation layer with the agent; it finds no path unless one is added (or comes from another scene)." % dimension)
	var out: Dictionary = {
		"path": SceneAccess.node_path(root, agent),
		"class": agent.get_class(),
		"created": not configure,
		"changes": batch.changes(),
		"warnings": warnings,
		"usage": usage_text(dimension, true if agent.get("avoidance_enabled") == true else false),
	}
	return _finish(out, fields, info["flags"])


func _plan_agent(batch: VisualBatch, agent: Node, live: bool, params: Dictionary, dimension: int) -> Errors.McpError:
	for key: Variant in AGENT_SETTINGS:
		if params.get(key) == null:
			continue
		var raw: Variant = params[key]
		if not (raw is float or raw is int) or Params.num(raw) < 0.0:
			return Errors.invalid_params("%s must be a number of 0 or more." % str(key))
		var entry: Array = AGENT_SETTINGS[key]
		var err: Errors.McpError = batch.set_value(agent, live, str(entry[0]), raw, str(entry[0]), str(key))
		if err != null:
			return err
	if params.get("layers") != null:
		var bits: Variant = LayerNames.apply(params["layers"], Params.whole(agent.get("navigation_layers")), _layer_kind(dimension), "layers")
		if bits is Errors.McpError:
			return bits
		var err_layers: Errors.McpError = batch.set_value(agent, live, "navigation_layers", bits, "navigation_layers", "layers")
		if err_layers != null:
			return err_layers
	if params.get("debug") != null:
		var err_debug: Errors.McpError = batch.set_value(agent, live, "debug_enabled", params["debug"] == true, "debug_enabled", "debug")
		if err_debug != null:
			return err_debug
	if params.get("avoidance") is Dictionary:
		var avoidance: Dictionary = params["avoidance"]
		for key: Variant in avoidance:
			var text: String = str(key)
			if text == "layers" or text == "mask":
				var property: String = "avoidance_layers" if text == "layers" else "avoidance_mask"
				var avoid_bits: Variant = LayerNames.apply(avoidance[key], Params.whole(agent.get(property)), "avoidance", "avoidance.%s" % text)
				if avoid_bits is Errors.McpError:
					return avoid_bits
				var err_avoid: Errors.McpError = batch.set_value(agent, live, property, avoid_bits, property, "avoidance.%s" % text)
				if err_avoid != null:
					return err_avoid
				continue
			if not AVOIDANCE_SETTINGS.has(text):
				return Errors.invalid_params("avoidance takes %s, layers and mask; %s is not one of them." % [", ".join(PackedStringArray(AVOIDANCE_SETTINGS.keys())), text])
			var err_setting: Errors.McpError = batch.set_value(agent, live, str(AVOIDANCE_SETTINGS[text]), avoidance[key], str(AVOIDANCE_SETTINGS[text]), "avoidance.%s" % text)
			if err_setting != null:
				return err_setting
	if params.get("properties") is Dictionary:
		var values: Dictionary = params["properties"]
		for key: Variant in values:
			var err_property: Errors.McpError = batch.set_value(agent, live, str(key), values[key], str(key), "properties.%s" % str(key))
			if err_property != null:
				return err_property
	return null


## What the parent's script must do with an agent.
static func usage_text(dimension: int, avoidance: bool) -> String:
	var body: String = "CharacterBody%dD" % dimension
	var text: String = (
		"The agent only computes paths; the parent's script moves the parent. Set agent.target_position when the target changes (not before the first physics frame: the navigation map syncs on it). "
		+ "Each _physics_process: if agent.is_navigation_finished(), stop; otherwise var next = agent.get_next_path_position() and velocity = global_position.direction_to(next) * speed. "
	)
	if avoidance:
		text += "With avoidance on, call agent.velocity = velocity and move in a handler of the agent's velocity_computed(safe_velocity) signal (velocity = safe_velocity; move_and_slide() on a %s)." % body
	else:
		text += "Then move: move_and_slide() on a %s, or global_position += velocity * delta. With avoidance enabled, pass velocity to agent.velocity and move in velocity_computed(safe_velocity) instead." % body
	return text


# --- set_navigation_layers -------------------------------------------------------


## Returns {"nodes": [...], "names_changed"?} plus the edit fields when nodes
## were given.
func set_navigation_layers(params: Dictionary) -> Variant:
	var has_nodes: bool = params.get("path") != null or params.get("paths") != null
	var has_names: bool = params.get("names") != null
	if not has_nodes and not has_names:
		return Errors.invalid_params("Pass path or paths with layers, or names to name navigation layers (or both).")
	if has_nodes and params.get("layers") == null:
		return Errors.invalid_params("With path or paths, pass layers.", "For example {\"path\": \"Enemy/NavigationAgent3D\", \"layers\": [\"ground\"]}.")
	if not has_nodes and params.get("layers") != null:
		return Errors.invalid_params("layers needs path or paths: the regions, agents or links to change.")
	var parsed_names: Array = []
	if has_names:
		var parsed: Variant = LayerNames.parse_names(params["names"], PackedStringArray(["2d_navigation", "3d_navigation"]))
		if parsed is Errors.McpError:
			return parsed
		parsed_names = parsed
	var root: Node = null
	var flags: Dictionary = {}
	var nodes: Array[Node] = []
	if has_nodes:
		var target: Variant = await SceneAccess.target(params, _log_buffer)
		if target is Errors.McpError:
			return target
		var info: Dictionary = target
		root = info["root"]
		flags = info["flags"]
		var texts: Array = []
		if params.get("path") != null:
			var one: Variant = Params.required_string(params, "path")
			if one is Errors.McpError:
				return one
			texts.append(one)
		if params.get("paths") != null:
			var many: Variant = Params.optional_string_array(params, "paths", PackedStringArray(), MAX_PATHS)
			if many is Errors.McpError:
				return many
			for text: String in many:
				texts.append(text)
		for text: Variant in texts:
			var resolved: Variant = SceneAccess.resolve(root, str(text), "path")
			if resolved is Errors.McpError:
				return resolved
			var node: Node = resolved
			if not (is_region(node) or is_agent(node) or is_link(node)):
				return Errors.invalid_params(
					"%s is a %s, which has no navigation layers." % [SceneAccess.node_path(root, node), node.get_class()],
					"Navigation layers belong to regions, agents and links. Obstacles use avoidance layers (setup_navigation_agent avoidance for agents, update_property for obstacles).",
					{"path": SceneAccess.node_path(root, node)}
				)
			if not nodes.has(node):
				nodes.append(node)
	var staged: Dictionary = LayerNames.stage_names(parsed_names)
	var batch: VisualBatch = VisualBatch.new(root) if root != null else null
	var befores: Array = []
	for node: Node in nodes:
		var dimension: int = nav_dimension(node)
		befores.append(Params.whole(node.get("navigation_layers")))
		var bits: Variant = LayerNames.apply(params["layers"], Params.whole(node.get("navigation_layers")), _layer_kind(dimension), "layers")
		if bits is Errors.McpError:
			batch.discard()
			LayerNames.unstage_names(staged)
			return bits
		var err: Errors.McpError = batch.set_live(node, "navigation_layers", bits, "%s:navigation_layers" % SceneAccess.node_path(root, node))
		if err != null:
			batch.discard()
			LayerNames.unstage_names(staged)
			return err
	var fields: Variant = null
	if batch != null:
		fields = batch.commit("Set navigation layers" if nodes.size() > 1 else "Set navigation layers of %s" % str(nodes[0].name))
		if fields is Errors.McpError:
			LayerNames.unstage_names(staged)
			return fields
	var saved: Errors.McpError = LayerNames.save_names(staged)
	if saved != null:
		return saved
	var out_nodes: Array = []
	for i: int in nodes.size():
		var node: Node = nodes[i]
		var bits_now: int = Params.whole(node.get("navigation_layers"))
		var kind: String = _layer_kind(nav_dimension(node))
		out_nodes.append({
			"path": SceneAccess.node_path(root, node),
			"layers": LayerNames.numbers(bits_now),
			"layer_names": LayerNames.names(bits_now, kind),
			"changed": bits_now != Params.whole(befores[i]),
		})
	var out: Dictionary = {"nodes": out_nodes}
	if has_names:
		out["names_changed"] = staged["changed"]
	return _finish(out, fields, flags)


# --- get_navigation_info ---------------------------------------------------------


## Returns {"regions", "agents", "links", "obstacles", "problems", "scene"}
## (editor) or the game's navigation state with game: true.
func get_navigation_info(params: Dictionary) -> Variant:
	var game: Variant = Params.optional_bool(params, "game", false)
	if game is Errors.McpError:
		return game
	var path_param: Variant = Params.optional_string(params, "path", "")
	if path_param is Errors.McpError:
		return path_param
	if game == true:
		var forwarded: Dictionary = {"instance": params.get("instance")}
		for key: String in ["path", "from", "to", "navigation_layers"]:
			if params.get(key) != null:
				forwarded[key] = params[key]
		return await _game_call("get_navigation_state", forwarded)
	if params.get("from") != null or params.get("to") != null:
		return Errors.invalid_params("from and to ask the running game's navigation map for a path; pass game: true with them.", "Run the scene with run_project first.")
	var target: Variant = await SceneAccess.target(params, _log_buffer)
	if target is Errors.McpError:
		return target
	var info: Dictionary = target
	var root: Node = info["root"]
	var start: Node = root
	if not str(path_param).is_empty():
		var resolved: Variant = SceneAccess.resolve(root, str(path_param), "path")
		if resolved is Errors.McpError:
			return resolved
		start = resolved
	var regions: Array = []
	var agents: Array = []
	var links: Array = []
	var obstacles: Array = []
	var problems: Array = []
	var region_nodes: Array[Node] = []
	var agent_nodes: Array[Node] = []
	var stack: Array[Node] = [start]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		var children: Array[Node] = node.get_children()
		children.reverse()
		for child: Node in children:
			if child.owner != null or child == root:
				stack.append(child)
		var label: String = SceneAccess.node_path(root, node)
		var dimension: int = nav_dimension(node)
		if is_region(node):
			region_nodes.append(node)
			var resource: Resource = region_resource(node)
			var bits: int = Params.whole(node.get("navigation_layers"))
			var entry: Dictionary = {
				"path": label, "class": node.get_class(), "enabled": node.get("enabled"),
				"layers": LayerNames.numbers(bits), "layer_names": LayerNames.names(bits, _layer_kind(dimension)),
			}
			entry.merge(mesh_stats(resource))
			entry["baked"] = Params.whole(entry["polygons"]) > 0
			entry["source"] = source_json(resource)
			if resource != null:
				entry["agent_radius"] = resource.get("agent_radius")
				entry["cell_size"] = resource.get("cell_size")
				if is_external(resource):
					entry["resource"] = resource.resource_path
				if resource is NavigationPolygon:
					entry["outlines"] = (resource as NavigationPolygon).get_outline_count()
			if resource == null:
				problems.append({"path": label, "problem": "no navigation %s" % ("polygon" if dimension == 2 else "mesh")})
			elif entry["baked"] == false:
				problems.append({"path": label, "problem": "not baked (no polygons); bake it with bake_navigation_mesh"})
			regions.append(entry)
		elif is_agent(node):
			agent_nodes.append(node)
			var agent_bits: int = Params.whole(node.get("navigation_layers"))
			var agent_entry: Dictionary = {
				"path": label, "class": node.get_class(),
				"radius": node.get("radius"), "max_speed": node.get("max_speed"),
				"path_desired_distance": node.get("path_desired_distance"), "target_desired_distance": node.get("target_desired_distance"),
				"path_max_distance": node.get("path_max_distance"),
				"layers": LayerNames.numbers(agent_bits), "layer_names": LayerNames.names(agent_bits, _layer_kind(dimension)),
				"avoidance_enabled": node.get("avoidance_enabled"),
			}
			if dimension == 3:
				agent_entry["height"] = node.get("height")
			agents.append(agent_entry)
		elif is_link(node):
			var link_bits: int = Params.whole(node.get("navigation_layers"))
			links.append({
				"path": label, "class": node.get_class(), "enabled": node.get("enabled"), "bidirectional": node.get("bidirectional"),
				"start": VariantCodec.encode(node.get("start_position")), "end": VariantCodec.encode(node.get("end_position")),
				"layers": LayerNames.numbers(link_bits), "layer_names": LayerNames.names(link_bits, _layer_kind(dimension)),
			})
		elif is_obstacle(node):
			var vertices: Variant = node.get("vertices")
			var vertex_count: int = 0
			if vertices is PackedVector2Array:
				var flat: PackedVector2Array = vertices
				vertex_count = flat.size()
			elif vertices is PackedVector3Array:
				var spatial: PackedVector3Array = vertices
				vertex_count = spatial.size()
			obstacles.append({
				"path": label, "class": node.get_class(), "radius": node.get("radius"), "vertices": vertex_count,
				"avoidance_enabled": node.get("avoidance_enabled"), "affect_navigation_mesh": node.get("affect_navigation_mesh"),
			})
	# Agent problems against every region of the scene, not only under path.
	var all_regions: Array[Node] = regions_under(root, root)
	for agent: Node in agent_nodes:
		var dimension: int = nav_dimension(agent)
		var agent_bits: int = Params.whole(agent.get("navigation_layers"))
		var matching: Array[Node] = []
		for region: Node in all_regions:
			if nav_dimension(region) == dimension and (Params.whole(region.get("navigation_layers")) & agent_bits) != 0:
				matching.append(region)
		var label: String = SceneAccess.node_path(root, agent)
		if matching.is_empty():
			problems.append({"path": label, "problem": "its navigation layers %s match no %dD region of this scene" % [str(LayerNames.numbers(agent_bits)), dimension]})
		for region: Node in matching:
			var resource: Resource = region_resource(region)
			if resource != null and Params.num(agent.get("radius")) > Params.num(resource.get("agent_radius")) + 0.0001:
				problems.append({"path": label, "problem": "radius %s is larger than the agent_radius %s %s was baked for; paths may pass closer to walls than it fits" % [str(agent.get("radius")), str(resource.get("agent_radius")), SceneAccess.node_path(root, region)]})
	var out: Dictionary = {"scene": SceneAccess.path_or_null(root), "regions": regions, "agents": agents, "links": links, "obstacles": obstacles, "problems": problems}
	return _finish(out, {}, info["flags"])
