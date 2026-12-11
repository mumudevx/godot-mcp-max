extends RefCounted
## Physics, navigation and audio state of the running game: the game: true
## paths of get_collision_info, get_navigation_info and get_audio_info.
##
## No editor classes: this runs in the game. Node paths are resolved by the
## game commands' resolver and reported relative to the current scene
## (absolute for nodes outside it). Reading a RayCast or ShapeCast forces an
## update first, so the result is for this frame. A headless game uses the
## dummy audio driver, which still mixes: players advance, report playing
## and their position, and buses report peak volumes (verified on Godot
## 4.7.2).

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const VariantCodec := preload("res://addons/godot_mcp_max/core/variant_codec.gd")
const ValueParser := preload("res://addons/godot_mcp_max/core/value_parser.gd")

const MAX_NODES: int = 200
const ALL_LAYERS: int = 0xFFFFFFFF

var _resolve: Callable


func _init(resolve: Callable) -> void:
	_resolve = resolve


static func _tree() -> SceneTree:
	return Engine.get_main_loop() as SceneTree


## A node's path relative to the current scene, or absolute.
static func label(node: Node) -> String:
	var current: Node = _tree().current_scene
	if node == null:
		return ""
	if current != null and (node == current or current.is_ancestor_of(node)):
		return "." if node == current else str(current.get_path_to(node))
	return str(node.get_path())


## The label of a collider (a node path), or its encoding, or null.
static func _hit(object: Object) -> Variant:
	if object is Node:
		var node: Node = object
		return label(node)
	if object == null:
		return null
	return VariantCodec.encode(object)


## value when keep, else null.
static func _when(keep: bool, value: Variant) -> Variant:
	return value if keep else null


static func _labels(objects: Array) -> Array:
	var out: Array = []
	for object: Variant in objects:
		if object is Node:
			var node: Node = object
			out.append(label(node))
		elif object is Object:
			out.append(VariantCodec.encode(object))
	return out


## The nodes a call is about: the node at params.path (with matching
## descendants when it does not match itself), or every matching node of
## the current scene. Returns Array[Node] or an error.
func _nodes(params: Dictionary, matches: Callable) -> Variant:
	var start: Node = _tree().current_scene
	var path: Variant = params.get("path")
	if path != null:
		if not path is String or str(path).is_empty():
			return Errors.invalid_params("path must be a node path.")
		var resolved: Variant = _resolve.call(str(path), "path")
		if resolved is Errors.McpError:
			return resolved
		start = resolved
	if start == null:
		return Errors.not_found("The game has no current scene.", "Pass an absolute path such as /root/Main/Player.")
	var out: Array[Node] = []
	if path != null and matches.call(start) == true:
		out.append(start)
		return out
	var stack: Array[Node] = [start]
	while not stack.is_empty() and out.size() < MAX_NODES:
		var node: Node = stack.pop_back()
		if matches.call(node) == true:
			out.append(node)
		var children: Array[Node] = node.get_children()
		children.reverse()
		stack.append_array(children)
	return out


# --- collisions ------------------------------------------------------------------


static func _is_collision_node(node: Node) -> bool:
	return node is CollisionObject2D or node is CollisionObject3D or node is RayCast2D or node is RayCast3D or node is ShapeCast2D or node is ShapeCast3D


static func _bits(bits: int) -> Array:
	var out: Array = []
	for layer: int in range(1, 33):
		if (bits & (1 << (layer - 1))) != 0:
			out.append(layer)
	return out


## Returns {"nodes": [{"path", "class", "position", ...state}], "game": true}.
func get_collision_state(params: Dictionary) -> Variant:
	var found: Variant = _nodes(params, _is_collision_node)
	if found is Errors.McpError:
		return found
	var nodes: Array[Node] = found
	var out: Array = []
	for node: Node in nodes:
		out.append(collision_state(node))
	return {"nodes": out, "physics_frame": Engine.get_physics_frames(), "game": true}


static func collision_state(node: Node) -> Dictionary:
	var entry: Dictionary = {"path": label(node), "class": node.get_class()}
	if node is Node2D:
		entry["position"] = VariantCodec.encode((node as Node2D).global_position)
	elif node is Node3D:
		entry["position"] = VariantCodec.encode((node as Node3D).global_position)
	if node is CollisionObject2D or node is CollisionObject3D:
		entry["layer"] = _bits(Params.whole(node.get("collision_layer")))
	entry["mask"] = _bits(Params.whole(node.get("collision_mask")))
	if node is Area2D:
		var area_2d: Area2D = node
		entry["monitoring"] = area_2d.monitoring
		entry["overlapping_bodies"] = _labels(area_2d.get_overlapping_bodies()) if area_2d.monitoring else []
		entry["overlapping_areas"] = _labels(area_2d.get_overlapping_areas()) if area_2d.monitoring else []
	elif node is Area3D:
		var area_3d: Area3D = node
		entry["monitoring"] = area_3d.monitoring
		entry["overlapping_bodies"] = _labels(area_3d.get_overlapping_bodies()) if area_3d.monitoring else []
		entry["overlapping_areas"] = _labels(area_3d.get_overlapping_areas()) if area_3d.monitoring else []
	elif node is RigidBody2D:
		var rigid_2d: RigidBody2D = node
		entry["linear_velocity"] = VariantCodec.encode(rigid_2d.linear_velocity)
		entry["sleeping"] = rigid_2d.sleeping
		entry["freeze"] = rigid_2d.freeze
		entry["contact_monitor"] = rigid_2d.contact_monitor
		# Asking a body without contact monitoring for its contacts logs an engine error.
		entry["contacts"] = null
		if rigid_2d.contact_monitor:
			entry["contacts"] = _labels(rigid_2d.get_colliding_bodies())
	elif node is RigidBody3D:
		var rigid_3d: RigidBody3D = node
		entry["linear_velocity"] = VariantCodec.encode(rigid_3d.linear_velocity)
		entry["sleeping"] = rigid_3d.sleeping
		entry["freeze"] = rigid_3d.freeze
		entry["contact_monitor"] = rigid_3d.contact_monitor
		# Asking a body without contact monitoring for its contacts logs an engine error.
		entry["contacts"] = null
		if rigid_3d.contact_monitor:
			entry["contacts"] = _labels(rigid_3d.get_colliding_bodies())
	elif node is CharacterBody2D:
		var character_2d: CharacterBody2D = node
		entry["velocity"] = VariantCodec.encode(character_2d.velocity)
		entry["on_floor"] = character_2d.is_on_floor()
		entry["on_wall"] = character_2d.is_on_wall()
		entry["on_ceiling"] = character_2d.is_on_ceiling()
		var slides: Array = []
		for i: int in character_2d.get_slide_collision_count():
			var hit: KinematicCollision2D = character_2d.get_slide_collision(i)
			slides.append({"collider": _hit(hit.get_collider()), "position": VariantCodec.encode(hit.get_position()), "normal": VariantCodec.encode(hit.get_normal())})
		entry["contacts"] = slides
	elif node is CharacterBody3D:
		var character_3d: CharacterBody3D = node
		entry["velocity"] = VariantCodec.encode(character_3d.velocity)
		entry["on_floor"] = character_3d.is_on_floor()
		entry["on_wall"] = character_3d.is_on_wall()
		entry["on_ceiling"] = character_3d.is_on_ceiling()
		var slides_3d: Array = []
		for i: int in character_3d.get_slide_collision_count():
			var hit_3d: KinematicCollision3D = character_3d.get_slide_collision(i)
			slides_3d.append({"collider": _hit(hit_3d.get_collider()), "position": VariantCodec.encode(hit_3d.get_position()), "normal": VariantCodec.encode(hit_3d.get_normal())})
		entry["contacts"] = slides_3d
	elif node is RayCast2D:
		var ray_2d: RayCast2D = node
		ray_2d.force_raycast_update()
		entry["enabled"] = ray_2d.enabled
		entry["is_colliding"] = ray_2d.is_colliding()
		if ray_2d.is_colliding():
			var collider_2d: Object = ray_2d.get_collider()
			entry["collider"] = _hit(collider_2d)
			entry["point"] = VariantCodec.encode(ray_2d.get_collision_point())
			entry["normal"] = VariantCodec.encode(ray_2d.get_collision_normal())
	elif node is RayCast3D:
		var ray_3d: RayCast3D = node
		ray_3d.force_raycast_update()
		entry["enabled"] = ray_3d.enabled
		entry["is_colliding"] = ray_3d.is_colliding()
		if ray_3d.is_colliding():
			var collider_3d: Object = ray_3d.get_collider()
			entry["collider"] = _hit(collider_3d)
			entry["point"] = VariantCodec.encode(ray_3d.get_collision_point())
			entry["normal"] = VariantCodec.encode(ray_3d.get_collision_normal())
	elif node is ShapeCast2D:
		var cast_2d: ShapeCast2D = node
		# A shape cast without a shape logs an engine error when updated.
		if cast_2d.shape != null:
			cast_2d.force_shapecast_update()
		entry["enabled"] = cast_2d.enabled
		entry["is_colliding"] = cast_2d.is_colliding()
		var hits_2d: Array = []
		for i: int in cast_2d.get_collision_count():
			var other_2d: Object = cast_2d.get_collider(i)
			hits_2d.append({"collider": _hit(other_2d), "point": VariantCodec.encode(cast_2d.get_collision_point(i)), "normal": VariantCodec.encode(cast_2d.get_collision_normal(i))})
		entry["collisions"] = hits_2d
	elif node is ShapeCast3D:
		var cast_3d: ShapeCast3D = node
		if cast_3d.shape != null:
			cast_3d.force_shapecast_update()
		entry["enabled"] = cast_3d.enabled
		entry["is_colliding"] = cast_3d.is_colliding()
		var hits_3d: Array = []
		for i: int in cast_3d.get_collision_count():
			var other_3d: Object = cast_3d.get_collider(i)
			hits_3d.append({"collider": _hit(other_3d), "point": VariantCodec.encode(cast_3d.get_collision_point(i)), "normal": VariantCodec.encode(cast_3d.get_collision_normal(i))})
		entry["collisions"] = hits_3d
	return entry


# --- navigation ------------------------------------------------------------------


static func _is_agent(node: Node) -> bool:
	return node is NavigationAgent2D or node is NavigationAgent3D


static func _map_info(map: RID, dimension: int) -> Dictionary:
	if dimension == 2:
		return {
			"dimension": "2d", "active": NavigationServer2D.map_is_active(map),
			"regions": NavigationServer2D.map_get_regions(map).size(), "agents": NavigationServer2D.map_get_agents(map).size(),
			"links": NavigationServer2D.map_get_links(map).size(), "obstacles": NavigationServer2D.map_get_obstacles(map).size(),
			"cell_size": NavigationServer2D.map_get_cell_size(map), "edge_connection_margin": NavigationServer2D.map_get_edge_connection_margin(map),
			"iteration_id": NavigationServer2D.map_get_iteration_id(map),
		}
	return {
		"dimension": "3d", "active": NavigationServer3D.map_is_active(map),
		"regions": NavigationServer3D.map_get_regions(map).size(), "agents": NavigationServer3D.map_get_agents(map).size(),
		"links": NavigationServer3D.map_get_links(map).size(), "obstacles": NavigationServer3D.map_get_obstacles(map).size(),
		"cell_size": NavigationServer3D.map_get_cell_size(map), "cell_height": NavigationServer3D.map_get_cell_height(map),
		"edge_connection_margin": NavigationServer3D.map_get_edge_connection_margin(map),
		"iteration_id": NavigationServer3D.map_get_iteration_id(map),
	}


## Returns {"maps", "agents", "path"?, "game": true}.
func get_navigation_state(params: Dictionary) -> Variant:
	var tree: SceneTree = _tree()
	var maps: Array = []
	var map_2d: RID = tree.root.get_world_2d().navigation_map
	var map_3d: RID = tree.root.get_world_3d().navigation_map
	maps.append(_map_info(map_2d, 2))
	maps.append(_map_info(map_3d, 3))
	var found: Variant = _nodes(params, _is_agent)
	if found is Errors.McpError:
		return found
	var nodes: Array[Node] = found
	var agents: Array = []
	for node: Node in nodes:
		agents.append(agent_state(node))
	var out: Dictionary = {"maps": maps, "agents": agents, "physics_frame": Engine.get_physics_frames(), "game": true}
	if params.get("from") != null or params.get("to") != null:
		if params.get("from") == null or params.get("to") == null:
			return Errors.invalid_params("Pass both from and to to ask for a path.")
		var from_raw: Variant = params["from"]
		var from_list: Array = from_raw if from_raw is Array else []
		var dimension: int = 3 if from_list.size() == 3 else 2
		if from_raw is String and str(from_raw).begins_with("Vector3"):
			dimension = 3
		var vector_type: int = TYPE_VECTOR2 if dimension == 2 else TYPE_VECTOR3
		var parsed_from: Dictionary = ValueParser.parse(from_raw, vector_type, PROPERTY_HINT_NONE, "", "from")
		if not parsed_from["ok"]:
			return ValueParser.to_error(parsed_from, "from")
		var parsed_to: Dictionary = ValueParser.parse(params["to"], vector_type, PROPERTY_HINT_NONE, "", "to")
		if not parsed_to["ok"]:
			return ValueParser.to_error(parsed_to, "to (the same dimension as from)")
		var layers: int = ALL_LAYERS
		if params.get("navigation_layers") != null:
			layers = Params.whole(params["navigation_layers"])
		out["path"] = path_between(dimension, map_2d if dimension == 2 else map_3d, parsed_from["value"], parsed_to["value"], layers)
	return out


## True when the navigation map has synchronized at least once: path
## queries before that log an engine error.
static func map_synced(map: RID, dimension: int) -> bool:
	if not map.is_valid():
		return false
	if dimension == 2:
		return NavigationServer2D.map_get_iteration_id(map) > 0
	return NavigationServer3D.map_get_iteration_id(map) > 0


static func agent_state(node: Node) -> Dictionary:
	var entry: Dictionary = {"path": label(node), "class": node.get_class()}
	var map: RID = node.call("get_navigation_map")
	var synced: bool = map_synced(map, 2 if node is NavigationAgent2D else 3)
	entry["map_synced"] = synced
	if not synced:
		# Path queries before the first map synchronization log an engine
		# error; report the target only.
		entry["target"] = VariantCodec.encode(node.get("target_position"))
		return entry
	if node is NavigationAgent2D:
		var agent_2d: NavigationAgent2D = node
		entry["target"] = VariantCodec.encode(agent_2d.target_position)
		entry["finished"] = agent_2d.is_navigation_finished()
		entry["reachable"] = agent_2d.is_target_reachable()
		entry["target_reached"] = agent_2d.is_target_reached()
		entry["distance_to_target"] = agent_2d.distance_to_target()
		entry["next_position"] = VariantCodec.encode(agent_2d.get_next_path_position())
		entry["path_points"] = agent_2d.get_current_navigation_path().size()
		var parent_2d: Node = agent_2d.get_parent()
		if parent_2d is Node2D:
			entry["parent_position"] = VariantCodec.encode((parent_2d as Node2D).global_position)
	elif node is NavigationAgent3D:
		var agent_3d: NavigationAgent3D = node
		entry["target"] = VariantCodec.encode(agent_3d.target_position)
		entry["finished"] = agent_3d.is_navigation_finished()
		entry["reachable"] = agent_3d.is_target_reachable()
		entry["target_reached"] = agent_3d.is_target_reached()
		entry["distance_to_target"] = agent_3d.distance_to_target()
		entry["next_position"] = VariantCodec.encode(agent_3d.get_next_path_position())
		entry["path_points"] = agent_3d.get_current_navigation_path().size()
		var parent_3d: Node = agent_3d.get_parent()
		if parent_3d is Node3D:
			entry["parent_position"] = VariantCodec.encode((parent_3d as Node3D).global_position)
	return entry


## {"points", "length", "reachable", "end_gap"} of the map's path between
## two points. reachable: the path ends within a small distance of to (4
## units in 2D, 1 in 3D, where path points sit on the mesh above the floor).
static func path_between(dimension: int, map: RID, from: Variant, to: Variant, layers: int) -> Dictionary:
	if not map_synced(map, dimension):
		return {"points": [], "length": 0.0, "reachable": false, "end_gap": null, "note": "the navigation map has not synchronized yet (it does on the first physics frames); ask again"}
	var length: float = 0.0
	var gap: float = INF
	var points: Array = []
	if dimension == 2:
		var from_2d: Vector2 = from
		var to_2d: Vector2 = to
		var path_2d: PackedVector2Array = NavigationServer2D.map_get_path(map, from_2d, to_2d, true, layers)
		for i: int in path_2d.size():
			points.append(VariantCodec.encode(path_2d[i]))
			if i > 0:
				length += path_2d[i - 1].distance_to(path_2d[i])
		if not path_2d.is_empty():
			gap = path_2d[path_2d.size() - 1].distance_to(to_2d)
		return {"points": points, "length": length, "reachable": gap <= 4.0, "end_gap": _when(is_finite(gap), gap)}
	var from_3d: Vector3 = from
	var to_3d: Vector3 = to
	var path_3d: PackedVector3Array = NavigationServer3D.map_get_path(map, from_3d, to_3d, true, layers)
	for i: int in path_3d.size():
		points.append(VariantCodec.encode(path_3d[i]))
		if i > 0:
			length += path_3d[i - 1].distance_to(path_3d[i])
	if not path_3d.is_empty():
		gap = path_3d[path_3d.size() - 1].distance_to(to_3d)
	return {"points": points, "length": length, "reachable": gap <= 1.0, "end_gap": _when(is_finite(gap), gap)}


# --- audio -----------------------------------------------------------------------


static func _is_player(node: Node) -> bool:
	return node is AudioStreamPlayer or node is AudioStreamPlayer2D or node is AudioStreamPlayer3D


## Returns {"players", "buses", "driver", "game": true}.
func get_audio_state(params: Dictionary) -> Variant:
	var found: Variant = _nodes(params, _is_player)
	if found is Errors.McpError:
		return found
	var nodes: Array[Node] = found
	var players: Array = []
	for node: Node in nodes:
		var stream: Resource = node.get("stream")
		var playing: bool = node.get("playing") == true
		players.append({
			"path": label(node),
			"class": node.get_class(),
			"playing": playing,
			"position": node.call("get_playback_position") if playing else 0.0,
			"stream_paused": node.get("stream_paused"),
			"stream": _when(stream != null, {"class": stream.get_class() if stream != null else "", "path": stream.resource_path if stream != null else ""}),
			"bus": str(node.get("bus")),
			"volume_db": node.get("volume_db"),
		})
	var buses: Array = []
	for i: int in AudioServer.bus_count:
		var peak: float = -200.0
		for channel: int in AudioServer.get_bus_channels(i):
			peak = maxf(peak, maxf(AudioServer.get_bus_peak_volume_left_db(i, channel), AudioServer.get_bus_peak_volume_right_db(i, channel)))
		var effects: Array = []
		for e: int in AudioServer.get_bus_effect_count(i):
			var effect: AudioEffect = AudioServer.get_bus_effect(i, e)
			effects.append({"index": e, "class": effect.get_class(), "enabled": AudioServer.is_bus_effect_enabled(i, e)})
		buses.append({
			"index": i,
			"name": AudioServer.get_bus_name(i),
			"volume_db": AudioServer.get_bus_volume_db(i),
			"mute": AudioServer.is_bus_mute(i),
			"solo": AudioServer.is_bus_solo(i),
			"send": str(AudioServer.get_bus_send(i)),
			"peak_db": peak,
			"effects": effects,
		})
	return {
		"players": players,
		"buses": buses,
		"driver": {"name": AudioServer.get_driver_name(), "mix_rate": AudioServer.get_mix_rate(), "output_latency": AudioServer.get_output_latency()},
		"game": true,
	}
