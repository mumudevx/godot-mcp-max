extends RefCounted
## The game world around a node, and moving a character: find_nearby_nodes,
## navigate_to and move_to, game side.
##
## Navigation (verified on Godot 4.7.2, headless): a NavigationServer map
## answers queries only after its first synchronisation (iteration id above
## 0); a query before that logs an engine error, so nothing here queries a
## map that has not synchronised or has no regions. A navigation mesh baked
## at runtime (NavigationRegion3D.bake_navigation_mesh from static
## colliders) works headless and is part of the map a few physics frames
## later; map_get_path then returns a path around obstacles, and for a
## target off the mesh a path to the closest point.
##
## Moving with simulated input only: the character is steered by holding
## the game's movement actions (found in the input map or given by the
## caller) through the input path of game_input.gd, the way a player's
## keyboard would; nothing sets its position. With digital actions the
## character moves in eight directions and an axis is let go when it is
## within half the arrive distance, so it does not overshoot back and forth.
## A game window that loses the focus makes the engine let go of every
## input (Input.release_pressed_events on focus out); a held action the
## engine let go of is pressed again (pressed_again in the result counts
## it), so a focus change during a walk does not stop it.
## Without up and down actions (a platformer) only the horizontal distance
## counts. In 3D, forward is the current camera's view direction flattened
## onto the ground (relative_to "camera", when there is a current camera) or
## -Z (relative_to "world").

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const VariantCodec := preload("res://addons/godot_mcp_max/core/variant_codec.gd")
const GameInput := preload("res://addons/godot_mcp_max/runtime/game_input.gd")

const METHODS: PackedStringArray = ["auto", "agent", "path_input", "direct_input"]
const MOVE_MODES: PackedStringArray = ["teleport", "input"]
const RELATIVE: PackedStringArray = ["auto", "camera", "world"]
const NEARBY_DEFAULT_LIMIT: int = 50
const NEARBY_MAX_LIMIT: int = 1000
const NAV_DEFAULT_TIMEOUT_MS: int = 15000
const NAV_MAX_TIMEOUT_MS: int = 120000
const DEFAULT_STUCK_MS: int = 1500
const PATH_WAIT_MS: int = 1500
const PROGRESS_MSEC: int = 250
const TRAIL_EVERY_MSEC: int = 100
const MAX_TRAIL: int = 600
const ACTION_KEYS: PackedStringArray = ["left", "right", "up", "down", "forward", "back"]
## Input map names tried for each direction when actions are not given.
const GUESSES: Dictionary = {
	"left": ["move_left", "left", "walk_left", "run_left", "strafe_left", "player_left", "p1_left"],
	"right": ["move_right", "right", "walk_right", "run_right", "strafe_right", "player_right", "p1_right"],
	"up": ["move_up", "up", "walk_up", "player_up", "p1_up"],
	"down": ["move_down", "down", "walk_down", "player_down", "p1_down"],
	"forward": ["move_forward", "forward", "walk_forward", "move_up", "up", "player_forward"],
	"back": ["move_back", "move_backward", "back", "backward", "walk_back", "move_down", "down", "player_back"],
}

var _commands: Object = null
var _input: GameInput = null


func _init(commands: Object, input: GameInput) -> void:
	_commands = commands
	_input = input


static func tree() -> SceneTree:
	return Engine.get_main_loop() as SceneTree


static func _r(value: float) -> float:
	return roundf(value * 1000.0) / 1000.0


static func point_json(point: Variant) -> Array:
	if point is Vector3:
		var v3: Vector3 = point
		return [_r(v3.x), _r(v3.y), _r(v3.z)]
	var v2: Vector2 = point
	return [_r(v2.x), _r(v2.y)]


## "2d" for Node2D and Control, "3d" for Node3D, "" otherwise.
static func dimension_of(node: Node) -> String:
	if node is Node3D:
		return "3d"
	if node is Node2D or node is Control:
		return "2d"
	return ""


## The global position of a 2D or 3D node (a Control's centre).
static func position_of(node: Node) -> Variant:
	if node is Node3D:
		var spatial: Node3D = node
		return spatial.global_position
	if node is Node2D:
		var item: Node2D = node
		return item.global_position
	if node is Control:
		var control: Control = node
		return control.get_global_rect().get_center()
	return null


## A position parameter ([x, y] or [x, y, z]) as a Vector2 or Vector3.
static func parse_point(value: Variant, key: String) -> Variant:
	if value is Array:
		var arr: Array = value
		for item: Variant in arr:
			if not (item is float or item is int):
				return Errors.invalid_params("%s must be [x, y] or [x, y, z] (numbers)." % key)
		if arr.size() == 2:
			return Vector2(Params.num(arr[0]), Params.num(arr[1]))
		if arr.size() == 3:
			return Vector3(Params.num(arr[0]), Params.num(arr[1]), Params.num(arr[2]))
	return Errors.invalid_params("%s must be [x, y] or [x, y, z]." % key)


## A node path or a position: {"position", "dimension", "node"?} or an error.
func _place(value: Variant, key: String) -> Variant:
	if value is String:
		var resolved: Variant = _commands.call("resolve_node", str(value), key)
		if resolved is Errors.McpError:
			return resolved
		var node: Node = resolved
		var dims: String = dimension_of(node)
		if dims.is_empty():
			return Errors.invalid_params("%s %s is a %s, which has no position (use a Node2D, Control or Node3D)." % [key, str(node.get_path()), node.get_class()])
		return {"position": position_of(node), "dimension": dims, "node": node}
	var point: Variant = parse_point(value, key)
	if point is Errors.McpError:
		return point
	return {"position": point, "dimension": "3d" if point is Vector3 else "2d"}


static func _groups_of(node: Node) -> Array:
	var out: Array = []
	for group: StringName in node.get_groups():
		if not str(group).begins_with("_"):
			out.append(str(group))
	return out


# --- find_nearby_nodes ---------------------------------------------------------


## Returns {"origin", "dimension", "nodes": [{"path", "type", "distance",
## "position", "groups"}], "total", "truncated"}.
func find_nearby_nodes(params: Dictionary) -> Variant:
	if params.get("origin") == null:
		return Errors.invalid_params("origin is required: a node path, [x, y] or [x, y, z].")
	var origin: Variant = _place(params["origin"], "origin")
	if origin is Errors.McpError:
		return origin
	var raw_radius: Variant = params.get("radius")
	if not (raw_radius is float or raw_radius is int) or Params.num(raw_radius) <= 0.0:
		return Errors.invalid_params("radius is required: a distance above 0 (pixels in 2D, units in 3D).")
	var radius: float = Params.num(raw_radius)
	var type: Variant = Params.optional_string(params, "type", "")
	if type is Errors.McpError:
		return type
	var group: Variant = Params.optional_string(params, "group", "")
	if group is Errors.McpError:
		return group
	var limit: Variant = Params.optional_int(params, "limit", NEARBY_DEFAULT_LIMIT, 1, NEARBY_MAX_LIMIT)
	if limit is Errors.McpError:
		return limit
	var include_hidden: Variant = Params.optional_bool(params, "include_hidden", false)
	if include_hidden is Errors.McpError:
		return include_hidden
	var place: Dictionary = origin
	var dims: String = place["dimension"]
	var type_name: String = str(type).strip_edges()
	if not type_name.is_empty():
		if ClassDB.class_exists(type_name):
			var is_3d: bool = type_name == "Node3D" or ClassDB.is_parent_class(type_name, "Node3D")
			var is_2d: bool = type_name in ["Node2D", "Control", "CanvasItem"] or ClassDB.is_parent_class(type_name, "Node2D") or ClassDB.is_parent_class(type_name, "Control")
			if (dims == "2d" and is_3d) or (dims == "3d" and is_2d):
				return Errors.invalid_params(
					"type %s is a %s class, but the origin is %s: 2D and 3D positions cannot be compared." % [type_name, "3D" if is_3d else "2D", dims.to_upper()],
					"Use a %s origin, or a %s type." % ["3D" if is_3d else "2D", dims.to_upper()]
				)
		elif not _is_global_class(type_name):
			return Errors.invalid_params("type: %s is not an engine class or a script class_name." % type_name)
	var origin_node: Node = place.get("node")
	var from: Variant = place["position"]
	var found: Array = []
	var stack: Array[Node] = [tree().root]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		for child: Node in node.get_children():
			stack.append(child)
		if node == origin_node or dimension_of(node) != dims:
			continue
		if node.name == &"GodotMcpMaxBridge":
			continue
		if include_hidden != true:
			if node is CanvasItem and not (node as CanvasItem).is_visible_in_tree():
				continue
			if node is Node3D and not (node as Node3D).is_visible_in_tree():
				continue
		if not str(group).is_empty() and not node.is_in_group(StringName(str(group))):
			continue
		if not type_name.is_empty() and not _commands.call("is_of_type", node, type_name):
			continue
		var at: Variant = position_of(node)
		var distance: float = 0.0
		if dims == "3d":
			var a3: Vector3 = at
			var b3: Vector3 = from
			distance = a3.distance_to(b3)
		else:
			var a2: Vector2 = at
			var b2: Vector2 = from
			distance = a2.distance_to(b2)
		if distance > radius:
			continue
		found.append([distance, node, at])
	found.sort_custom(func(a: Array, b: Array) -> bool:
		var da: float = a[0]
		var db: float = b[0]
		if da != db:
			return da < db
		var na: Node = a[1]
		var nb: Node = b[1]
		return str(na.get_path()) < str(nb.get_path()))
	var nodes: Array = []
	for entry: Array in found.slice(0, Params.whole(limit)):
		var node: Node = entry[1]
		nodes.append({
			"path": str(node.get_path()),
			"type": node.get_class(),
			"distance": _r(Params.num(entry[0])),
			"position": point_json(entry[2]),
			"groups": _groups_of(node),
		})
	var origin_out: Dictionary = {"position": point_json(from)}
	if origin_node != null:
		origin_out["path"] = str(origin_node.get_path())
	return {
		"origin": origin_out,
		"dimension": dims,
		"radius": radius,
		"nodes": nodes,
		"total": found.size(),
		"truncated": found.size() > nodes.size(),
	}


static func _is_global_class(name: String) -> bool:
	for entry: Dictionary in ProjectSettings.get_global_class_list():
		if str(entry.get("class", "")) == name:
			return true
	return false


# --- movement actions ----------------------------------------------------------


## The movement actions to use: {"actions": {direction: action}, "guessed":
## bool} or an error. 3D uses left, right, forward and back (up and down
## stand in for forward and back).
static func movement_actions(value: Variant, dims: String) -> Variant:
	var out: Dictionary = {}
	var guessed: bool = false
	if value != null:
		if not value is Dictionary:
			return Errors.invalid_params("actions must be {\"left\", \"right\", \"up\", \"down\"} (2D) or {\"left\", \"right\", \"forward\", \"back\"} (3D), naming input map actions.")
		var given: Dictionary = value
		for key: Variant in given:
			var direction: String = str(key)
			if direction == "backward":
				direction = "back"
			if not ACTION_KEYS.has(direction):
				return Errors.invalid_params("actions.%s is not a direction; use %s." % [str(key), ", ".join(ACTION_KEYS)])
			if not given[key] is String or str(given[key]).is_empty():
				return Errors.invalid_params("actions.%s must be an input map action name." % str(key))
			var missing: Errors.McpError = GameInput.check_action(str(given[key]), "actions.%s" % str(key))
			if missing != null:
				return missing
			out[direction] = str(given[key])
	else:
		guessed = true
		for direction: String in ACTION_KEYS:
			var candidates: Array = GUESSES[direction]
			for candidate: String in candidates:
				if InputMap.has_action(StringName(candidate)):
					out[direction] = candidate
					break
	if dims == "3d":
		if not out.has("forward") and out.has("up"):
			out["forward"] = out["up"]
		if not out.has("back") and out.has("down"):
			out["back"] = out["down"]
		out.erase("up")
		out.erase("down")
	else:
		out.erase("forward")
		out.erase("back")
	if not out.has("left") or not out.has("right"):
		var names: Array = []
		for action: StringName in InputMap.get_actions():
			if not str(action).begins_with("ui_"):
				names.append(str(action))
		names.sort()
		return Errors.invalid_params(
			"No movement actions were %s: left and right are needed." % ("found in the game's input map" if guessed else "given"),
			"Pass actions, for example {\"left\": \"move_left\", \"right\": \"move_right\"%s}." % (", \"forward\": \"move_forward\", \"back\": \"move_back\"" if dims == "3d" else ""),
			{"actions": names, "found": out}
		)
	return {"actions": out, "guessed": guessed}


## Steers a character with held actions. One per navigation.
class Steering:
	extends RefCounted
	var input: GameInput = null
	var op: GameInput.Op = GameInput.Op.new()
	var actions: Dictionary = {}
	var dims: String = "2d"
	var camera_relative: bool = false
	var dead: float = 1.0
	## Direction -> process frame its action was (last) pressed in.
	var held: Dictionary = {}
	var represses: int = 0

	## Holds the actions that move towards to from at, lets go of the rest.
	func toward(at: Variant, to: Variant) -> void:
		var wanted: Dictionary = {}
		if dims == "3d":
			var a3: Vector3 = at
			var b3: Vector3 = to
			var delta: Vector3 = b3 - a3
			delta.y = 0.0
			var forward: Vector3 = Vector3(0, 0, -1)
			var right: Vector3 = Vector3(1, 0, 0)
			if camera_relative:
				var camera: Camera3D = GameInput.root().get_camera_3d()
				if camera != null:
					var cam_forward: Vector3 = -camera.global_basis.z
					cam_forward.y = 0.0
					var cam_right: Vector3 = camera.global_basis.x
					cam_right.y = 0.0
					if cam_forward.length() > 0.01 and cam_right.length() > 0.01:
						forward = cam_forward.normalized()
						right = cam_right.normalized()
			var along_right: float = delta.dot(right)
			var along_forward: float = delta.dot(forward)
			if along_right > dead:
				wanted["right"] = true
			elif along_right < -dead:
				wanted["left"] = true
			if along_forward > dead and actions.has("forward"):
				wanted["forward"] = true
			elif along_forward < -dead and actions.has("back"):
				wanted["back"] = true
		else:
			var a2: Vector2 = at
			var b2: Vector2 = to
			var d2: Vector2 = b2 - a2
			if d2.x > dead:
				wanted["right"] = true
			elif d2.x < -dead:
				wanted["left"] = true
			if d2.y > dead and actions.has("down"):
				wanted["down"] = true
			elif d2.y < -dead and actions.has("up"):
				wanted["up"] = true
		for direction: String in held.keys():
			if not wanted.has(direction):
				input.release_action(op, str(actions[direction]))
				held.erase(direction)
		var frame: int = Engine.get_process_frames()
		for direction: String in wanted:
			var action: String = str(actions[direction])
			if not held.has(direction):
				input.hold_action(op, action)
				held[direction] = frame
			elif frame - Params.whole(held[direction]) > 2 and not Input.is_action_pressed(StringName(action)):
				# The engine let go of every input (the window lost the focus):
				# press it again, as a player would keep the key down.
				input.hold_action(op, action)
				held[direction] = frame
				represses += 1

	func stop() -> Array:
		held.clear()
		return input.release_pressed_by(op)

	## Horizontal-only steering in 2D (no up and down actions).
	func horizontal_only() -> bool:
		return dims == "2d" and not actions.has("up") and not actions.has("down")


## The distance navigate_to measures: horizontal in 3D, horizontal in 2D
## without vertical actions.
static func measure(at: Variant, to: Variant, dims: String, flat_2d: bool) -> float:
	if dims == "3d":
		var a3: Vector3 = at
		var b3: Vector3 = to
		return Vector2(a3.x, a3.z).distance_to(Vector2(b3.x, b3.z))
	var a2: Vector2 = at
	var b2: Vector2 = to
	if flat_2d:
		return absf(a2.x - b2.x)
	return a2.distance_to(b2)


# --- navigation data ------------------------------------------------------------


static func _agent_of(node: Node, dims: String) -> Node:
	for child: Node in node.get_children():
		if dims == "3d" and child is NavigationAgent3D:
			return child
		if dims == "2d" and child is NavigationAgent2D:
			return child
	return null


## {"map": RID, "layers": int, "ready": bool, "regions": int} for the map a
## character navigates on.
static func nav_map(node: Node, dims: String) -> Dictionary:
	var agent: Node = _agent_of(node, dims)
	var map: RID = RID()
	var layers: int = 1
	if dims == "3d":
		if agent != null:
			var agent3: NavigationAgent3D = agent
			map = agent3.get_navigation_map()
			layers = agent3.navigation_layers
		else:
			var spatial: Node3D = node
			map = spatial.get_world_3d().navigation_map
		var iteration3: int = NavigationServer3D.map_get_iteration_id(map)
		var regions3: int = NavigationServer3D.map_get_regions(map).size()
		return {"map": map, "layers": layers, "ready": iteration3 > 0 and regions3 > 0, "regions": regions3, "iteration": iteration3}
	if agent != null:
		var agent2: NavigationAgent2D = agent
		map = agent2.get_navigation_map()
		layers = agent2.navigation_layers
	else:
		var item: CanvasItem = node
		map = item.get_world_2d().navigation_map
	var iteration2: int = NavigationServer2D.map_get_iteration_id(map)
	var regions2: int = NavigationServer2D.map_get_regions(map).size()
	return {"map": map, "layers": layers, "ready": iteration2 > 0 and regions2 > 0, "regions": regions2, "iteration": iteration2}


static func _query_path(info: Dictionary, from: Variant, to: Variant, dims: String) -> Array:
	var out: Array = []
	var map: RID = info["map"]
	var layers: int = info["layers"]
	if dims == "3d":
		var from3: Vector3 = from
		var to3: Vector3 = to
		var path3: PackedVector3Array = NavigationServer3D.map_get_path(map, from3, to3, true, layers)
		for point: Vector3 in path3:
			out.append(point)
	else:
		var from2: Vector2 = from
		var to2: Vector2 = to
		var path2: PackedVector2Array = NavigationServer2D.map_get_path(map, from2, to2, true, layers)
		for point: Vector2 in path2:
			out.append(point)
	return out


# --- navigate_to -----------------------------------------------------------------


## The checked parameters of a navigation: a Dictionary or an error.
func parse_navigation(params: Dictionary, method_key: String = "method") -> Variant:
	var node_param: Variant = Params.required_string(params, "node")
	if node_param is Errors.McpError:
		return node_param
	var resolved: Variant = _commands.call("resolve_node", str(node_param), "node")
	if resolved is Errors.McpError:
		return resolved
	var character: Node = resolved
	var dims: String = dimension_of(character)
	if dims.is_empty() or character is Control:
		return Errors.invalid_params("node %s is a %s; navigate_to moves a Node2D or Node3D character." % [str(character.get_path()), character.get_class()])
	if params.get("target") == null:
		return Errors.invalid_params("target is required: a position ([x, y] or [x, y, z]) or a node path.")
	var target: Variant = _place(params["target"], "target")
	if target is Errors.McpError:
		return target
	var place: Dictionary = target
	if place["dimension"] != dims:
		return Errors.invalid_params("The character is %s but the target is %s." % [dims.to_upper(), str(place["dimension"]).to_upper()], "Give a %s target." % dims.to_upper())
	var method: Variant = Params.optional_enum(params, method_key, "auto", METHODS)
	if method is Errors.McpError:
		return method
	var timeout: Variant = Params.optional_int(params, "timeout_ms", NAV_DEFAULT_TIMEOUT_MS, 100, NAV_MAX_TIMEOUT_MS)
	if timeout is Errors.McpError:
		return timeout
	var stuck_ms: Variant = Params.optional_int(params, "stuck_ms", DEFAULT_STUCK_MS, 100, 60000)
	if stuck_ms is Errors.McpError:
		return stuck_ms
	var relative: Variant = Params.optional_enum(params, "relative_to", "auto", RELATIVE)
	if relative is Errors.McpError:
		return relative
	var arrive: float = 0.5 if dims == "3d" else 16.0
	if params.get("arrive_distance") != null:
		var raw: Variant = params["arrive_distance"]
		if not (raw is float or raw is int) or Params.num(raw) <= 0.0:
			return Errors.invalid_params("arrive_distance must be a distance above 0.")
		arrive = Params.num(raw)
	var agent: Node = _agent_of(character, dims)
	if method == "agent" and agent == null:
		return Errors.invalid_params("%s has no NavigationAgent%s child, so method agent cannot be used." % [str(character.get_path()), dims.to_upper()], "Use method path_input or direct_input, or add an agent.")
	var actions: Variant = movement_actions(params.get("actions"), dims)
	if actions is Errors.McpError:
		# An agent the game itself follows needs no actions.
		if method != "agent":
			return actions
		actions = {"actions": {}, "guessed": false, "none": true}
	return {
		"character": character, "dims": dims, "target": place, "method": method, "timeout_ms": timeout,
		"stuck_ms": stuck_ms, "arrive": arrive, "agent": agent, "actions": actions,
		"camera_relative": relative == "camera" or (relative == "auto" and dims == "3d" and GameInput.root().get_camera_3d() != null),
	}


## Returns {"arrived", "distance_left", "duration_ms", "path", "method",
## "actions_used", "actions_guessed", "ended_by", "position", "trail",
## "stuck"?, "unreachable"?}.
func navigate_to(params: Dictionary, progress: Callable = Callable()) -> Variant:
	var parsed: Variant = parse_navigation(params)
	if parsed is Errors.McpError:
		return parsed
	var plan: Dictionary = parsed
	return await run_navigation(plan, progress)


func run_navigation(plan: Dictionary, progress: Callable = Callable()) -> Dictionary:
	var main_loop: SceneTree = tree()
	var character: Node = plan["character"]
	var dims: String = plan["dims"]
	var target_place: Dictionary = plan["target"]
	var method: String = plan["method"]
	var arrive: float = plan["arrive"]
	var actions_info: Dictionary = plan["actions"]
	var actions: Dictionary = actions_info["actions"]
	var steering: Steering = Steering.new()
	steering.input = _input
	steering.actions = actions
	steering.dims = dims
	steering.camera_relative = plan["camera_relative"]
	steering.dead = arrive * 0.5
	var flat: bool = steering.horizontal_only()
	var started: int = Time.get_ticks_msec()
	var target_node: Node = target_place.get("node")
	var target: Variant = target_place["position"]
	var notes: Array = []
	# Pick the method and plan the path.
	var info: Dictionary = nav_map(character, dims)
	if method == "auto":
		method = "path_input" if info["ready"] == true else "direct_input"
		if info["ready"] != true:
			notes.append("No navigation data for this character's map, so it steers straight at the target.")
	var path: Array = []
	var unreachable: bool = false
	var agent: Node = plan["agent"]
	if method == "path_input":
		var path_until: int = Time.get_ticks_msec() + PATH_WAIT_MS
		while true:
			info = nav_map(character, dims)
			if info["ready"] == true:
				path = _query_path(info, position_of(character), target, dims)
			if not path.is_empty() or Time.get_ticks_msec() >= path_until:
				break
			await main_loop.physics_frame
		if path.is_empty():
			var reason: String = "the map has no navigation regions" if Params.whole(info["regions"]) == 0 else "the navigation map returned no path"
			return _nav_result(plan, steering, started, false, "no_path", method, [], {"error": "No navigation path: %s." % reason}, notes)
		var last: Variant = path[path.size() - 1]
		if measure(last, target, dims, false) > arrive:
			unreachable = true
			notes.append("The target is not on the navigation map; the path ends at the closest point.")
	elif method == "agent":
		if dims == "3d":
			var agent3: NavigationAgent3D = agent
			agent3.target_position = target
		else:
			var agent2: NavigationAgent2D = agent
			agent2.target_position = target
		if actions_info.get("none") == true:
			notes.append("No movement actions were found, so the game's own code is expected to move the character after its agent.")
	else:
		path = [position_of(character), target]
	var waypoint: int = 1 if method == "path_input" and path.size() > 1 else 0
	var best: float = INF
	var best_at: int = started
	var trail: Array = []
	var trail_at: int = 0
	var last_progress: int = started
	var ended_by: String = ""
	var stuck: Dictionary = {}
	var min_progress: float = 0.05 if dims == "3d" else 2.0
	while true:
		if not is_instance_valid(character) or not character.is_inside_tree():
			ended_by = "node_gone"
			break
		if target_node != null and is_instance_valid(target_node) and target_node.is_inside_tree():
			target = position_of(target_node)
		var at: Variant = position_of(character)
		var now: int = Time.get_ticks_msec()
		if now - trail_at >= TRAIL_EVERY_MSEC and trail.size() < MAX_TRAIL:
			trail_at = now
			trail.append(point_json(at))
		var left: float = measure(at, target, dims, flat)
		if left <= arrive:
			ended_by = "arrived"
			break
		# Where to steer now, and how much way is left (for progress).
		var aim: Variant = target
		var remaining: float = left
		if method == "path_input":
			while waypoint < path.size() - 1 and measure(at, path[waypoint], dims, flat) <= arrive:
				waypoint += 1
			aim = path[waypoint]
			remaining = measure(at, aim, dims, flat)
			for i: int in range(waypoint, path.size() - 1):
				remaining += measure(path[i], path[i + 1], dims, false)
			if unreachable and waypoint == path.size() - 1 and measure(at, aim, dims, flat) <= arrive:
				ended_by = "closest_point"
				break
		elif method == "agent":
			var finished: bool = false
			if dims == "3d":
				var agent_3d: NavigationAgent3D = agent
				aim = agent_3d.get_next_path_position()
				finished = agent_3d.is_navigation_finished()
			else:
				var agent_2d: NavigationAgent2D = agent
				aim = agent_2d.get_next_path_position()
				finished = agent_2d.is_navigation_finished()
			if finished:
				ended_by = "navigation_finished"
				break
		if remaining < best - min_progress:
			best = remaining
			best_at = now
		elif now - best_at >= Params.whole(plan["stuck_ms"]):
			ended_by = "stuck"
			stuck = {"position": point_json(at), "for_ms": now - best_at, "distance_left": _r(left)}
			if method == "path_input":
				stuck["waypoint"] = waypoint
			break
		if now - started >= Params.whole(plan["timeout_ms"]):
			ended_by = "timeout"
			break
		if not actions.is_empty():
			steering.toward(at, aim)
		if progress.is_valid() and now - last_progress >= PROGRESS_MSEC:
			last_progress = now
			progress.call({"set": {"position": point_json(at), "distance_left": _r(left), "method": method, "duration_ms": now - started}})
		await main_loop.process_frame
	if method == "agent":
		path = []
		var agent_path: Variant = null
		if is_instance_valid(agent):
			agent_path = agent.call("get_current_navigation_path")
		if agent_path is PackedVector3Array or agent_path is PackedVector2Array:
			for point: Variant in agent_path:
				path.append(point)
	var extra: Dictionary = {"trail": trail}
	if not stuck.is_empty():
		extra["stuck"] = stuck
	if unreachable:
		extra["unreachable"] = true
	var arrived: bool = ended_by == "arrived"
	var result: Dictionary = _nav_result(plan, steering, started, arrived, ended_by, method, path, extra, notes)
	# Let the releases arrive before answering.
	await main_loop.process_frame
	if is_instance_valid(character) and character.is_inside_tree():
		var final_at: Variant = position_of(character)
		result["position"] = point_json(final_at)
		result["distance_left"] = _r(measure(final_at, target, dims, flat))
	return result


func _nav_result(plan: Dictionary, steering: Steering, started: int, arrived: bool, ended_by: String, method: String, path: Array, extra: Dictionary, notes: Array) -> Dictionary:
	var released: Array = steering.stop()
	var character: Node = plan["character"]
	var target_place: Dictionary = plan["target"]
	var target: Variant = target_place["position"]
	var actions_info: Dictionary = plan["actions"]
	var points: Array = []
	for point: Variant in path:
		points.append(point_json(point))
	var out: Dictionary = {
		"node": str(character.get_path()) if is_instance_valid(character) else "",
		"arrived": arrived,
		"ended_by": ended_by,
		"method": method,
		"target": point_json(target),
		"arrive_distance": plan["arrive"],
		"duration_ms": Time.get_ticks_msec() - started,
		"path": points,
		"actions_used": actions_info["actions"],
		"actions_guessed": actions_info.get("guessed", false),
		"released": released,
		"held": _input.held_list(),
	}
	if is_instance_valid(character) and character.is_inside_tree():
		var at: Variant = position_of(character)
		out["position"] = point_json(at)
		out["distance_left"] = _r(measure(at, target, str(plan["dims"]), steering.horizontal_only()))
	if steering.horizontal_only():
		out["horizontal_only"] = true
	if steering.represses > 0:
		out["pressed_again"] = steering.represses
	out.merge(extra)
	if not notes.is_empty():
		out["notes"] = notes
	return out


# --- move_to ---------------------------------------------------------------------


## Returns {"node", "from", "to", "mode", "reset_physics"?} (teleport) or the
## navigate_to result with mode "input".
func move_to(params: Dictionary, progress: Callable = Callable()) -> Variant:
	var mode: Variant = Params.optional_enum(params, "mode", "teleport", MOVE_MODES)
	if mode is Errors.McpError:
		return mode
	if mode == "input":
		var nav_params: Dictionary = params.duplicate()
		nav_params["target"] = params.get("position")
		nav_params["method"] = "direct_input"
		nav_params.erase("mode")
		var plan: Variant = parse_navigation(nav_params)
		if plan is Errors.McpError:
			return plan
		var plan_dict: Dictionary = plan
		var character: Node = plan_dict["character"]
		var from_input: Variant = position_of(character)
		var moved: Dictionary = await run_navigation(plan_dict, progress)
		moved["mode"] = "input"
		moved["from"] = point_json(from_input)
		moved["to"] = moved.get("position")
		return moved
	var node_param: Variant = Params.required_string(params, "node")
	if node_param is Errors.McpError:
		return node_param
	var reset: Variant = Params.optional_bool(params, "reset_physics", true)
	if reset is Errors.McpError:
		return reset
	var resolved: Variant = _commands.call("resolve_node", str(node_param), "node")
	if resolved is Errors.McpError:
		return resolved
	var node: Node = resolved
	var dims: String = dimension_of(node)
	if dims.is_empty():
		return Errors.invalid_params("node %s is a %s, which has no position." % [str(node.get_path()), node.get_class()])
	if params.get("position") == null:
		return Errors.invalid_params("position is required: [x, y] (2D) or [x, y, z] (3D), global.")
	var point: Variant = parse_point(params["position"], "position")
	if point is Errors.McpError:
		return point
	if (point is Vector3) != (dims == "3d"):
		return Errors.invalid_params("%s is %s, so position needs %d numbers." % [str(node.get_path()), dims.to_upper(), 3 if dims == "3d" else 2])
	var from: Variant = position_of(node)
	var reset_done: bool = false
	if node is Node3D:
		var spatial: Node3D = node
		spatial.global_position = point
	elif node is Node2D:
		var item: Node2D = node
		item.global_position = point
	else:
		var control: Control = node
		var centre: Vector2 = point
		control.global_position = centre - control.size * control.scale / 2.0
	if reset == true:
		reset_done = _reset_physics(node)
	var out: Dictionary = {"node": str(node.get_path()), "type": node.get_class(), "from": point_json(from), "to": point_json(position_of(node)), "mode": "teleport"}
	if reset_done:
		out["reset_physics"] = true
	return out


## Stops a body's motion after a teleport so the physics step does not carry
## the old velocity; returns true for a physics body.
static func _reset_physics(node: Node) -> bool:
	var done: bool = false
	if node is CharacterBody2D:
		var body2: CharacterBody2D = node
		body2.velocity = Vector2.ZERO
		done = true
	elif node is CharacterBody3D:
		var body3: CharacterBody3D = node
		body3.velocity = Vector3.ZERO
		done = true
	elif node is RigidBody2D:
		var rigid2: RigidBody2D = node
		rigid2.linear_velocity = Vector2.ZERO
		rigid2.angular_velocity = 0.0
		PhysicsServer2D.body_set_state(rigid2.get_rid(), PhysicsServer2D.BODY_STATE_TRANSFORM, rigid2.global_transform)
		PhysicsServer2D.body_set_state(rigid2.get_rid(), PhysicsServer2D.BODY_STATE_LINEAR_VELOCITY, Vector2.ZERO)
		done = true
	elif node is RigidBody3D:
		var rigid3: RigidBody3D = node
		rigid3.linear_velocity = Vector3.ZERO
		rigid3.angular_velocity = Vector3.ZERO
		PhysicsServer3D.body_set_state(rigid3.get_rid(), PhysicsServer3D.BODY_STATE_TRANSFORM, rigid3.global_transform)
		PhysicsServer3D.body_set_state(rigid3.get_rid(), PhysicsServer3D.BODY_STATE_LINEAR_VELOCITY, Vector3.ZERO)
		done = true
	if node is Node3D:
		var spatial: Node3D = node
		spatial.reset_physics_interpolation()
	elif node is Node2D:
		var item: Node2D = node
		item.reset_physics_interpolation()
	return done
