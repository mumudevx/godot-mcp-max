@tool
extends RefCounted
## Physics tools: setup_collision, set_physics_layers, get_physics_layers,
## add_raycast, setup_physics_body, get_collision_info.
##
## Every scene edit is one undo step in the scene's history
## (core/visual_batch.gd, or for a body conversion a swap of the old and the
## new node like the editor's Change Type). Layer names are project settings
## (core/layer_names.gd): saved at once, not on an undo history. Shapes,
## measuring and problems: core/physics_data.gd. The running game is read by
## runtime/game_systems.gd through the bridge.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const SceneAccess := preload("res://addons/godot_mcp_max/core/scene_access.gd")
const ValueParser := preload("res://addons/godot_mcp_max/core/value_parser.gd")
const VariantCodec := preload("res://addons/godot_mcp_max/core/variant_codec.gd")
const NodeRules := preload("res://addons/godot_mcp_max/core/node_rules.gd")
const Undo := preload("res://addons/godot_mcp_max/core/undo.gd")
const VisualBatch := preload("res://addons/godot_mcp_max/core/visual_batch.gd")
const EditorUi := preload("res://addons/godot_mcp_max/core/editor_ui.gd")
const LayerNames := preload("res://addons/godot_mcp_max/core/layer_names.gd")
const PhysicsData := preload("res://addons/godot_mcp_max/core/physics_data.gd")
const GameSession := preload("res://addons/godot_mcp_max/core/game_session.gd")
const LogBuffer := preload("res://addons/godot_mcp_max/core/log_buffer.gd")
const NodeReferences := preload("res://addons/godot_mcp_max/core/node_references.gd")
const NodePropertyCommands := preload("res://addons/godot_mcp_max/commands/node_property_commands.gd")
const ResourceCommands := preload("res://addons/godot_mcp_max/commands/resource_commands.gd")

const MAX_PATHS: int = 200
const MAX_POINTS: int = 4096
const MAX_PAIRS: int = 200
const GAME_CALL_TIMEOUT_MS: int = 15000
const MAX_INSTANCE: int = 63
const BODY_CLASSES: String = "StaticBody2D/3D, RigidBody2D/3D, CharacterBody2D/3D, AnimatableBody2D/3D and Area2D/3D (any CollisionObject2D or CollisionObject3D)"
## Body type: [2D class, 3D class].
const BODY_TYPES: Dictionary = {
	"static": ["StaticBody2D", "StaticBody3D"],
	"rigid": ["RigidBody2D", "RigidBody3D"],
	"character": ["CharacterBody2D", "CharacterBody3D"],
	"animatable": ["AnimatableBody2D", "AnimatableBody3D"],
	"area": ["Area2D", "Area3D"],
}
## Plain setting name: [property (or "" when the tool handles it), body
## types that have it].
const SETTINGS: Dictionary = {
	"mass": ["mass", ["rigid"]],
	"gravity_scale": ["gravity_scale", ["rigid"]],
	"friction": ["", ["static", "animatable", "rigid"]],
	"bounce": ["", ["static", "animatable", "rigid"]],
	"linear_damp": ["linear_damp", ["rigid", "area"]],
	"angular_damp": ["angular_damp", ["rigid", "area"]],
	"freeze": ["freeze", ["rigid"]],
	"freeze_mode": ["freeze_mode", ["rigid"]],
	"continuous_cd": ["", ["rigid"]],
	"lock_rotation": ["lock_rotation", ["rigid"]],
	"contact_monitor": ["contact_monitor", ["rigid"]],
	"max_contacts": ["max_contacts_reported", ["rigid"]],
	"can_sleep": ["can_sleep", ["rigid"]],
	"motion_mode": ["motion_mode", ["character"]],
	"floor_max_angle_degrees": ["", ["character"]],
	"floor_snap_length": ["floor_snap_length", ["character"]],
	"up_direction": ["up_direction", ["character"]],
	"platform": ["", ["character"]],
	"sync_to_physics": ["sync_to_physics", ["animatable"]],
	"monitoring": ["monitoring", ["area"]],
	"monitorable": ["monitorable", ["area"]],
	"priority": ["priority", ["area"]],
	"gravity": ["gravity", ["area"]],
	"gravity_space_override": ["gravity_space_override", ["area"]],
	"gravity_direction": ["gravity_direction", ["area"]],
	"gravity_point": ["gravity_point", ["area"]],
	"gravity_point_center": ["gravity_point_center", ["area"]],
	"gravity_point_unit_distance": ["gravity_point_unit_distance", ["area"]],
	"linear_damp_space_override": ["linear_damp_space_override", ["area"]],
	"angular_damp_space_override": ["angular_damp_space_override", ["area"]],
	"axis_lock_linear_x": ["axis_lock_linear_x", ["rigid", "character", "static", "animatable"]],
	"axis_lock_linear_y": ["axis_lock_linear_y", ["rigid", "character", "static", "animatable"]],
	"axis_lock_linear_z": ["axis_lock_linear_z", ["rigid", "character", "static", "animatable"]],
	"axis_lock_angular_x": ["axis_lock_angular_x", ["rigid", "character", "static", "animatable"]],
	"axis_lock_angular_y": ["axis_lock_angular_y", ["rigid", "character", "static", "animatable"]],
	"axis_lock_angular_z": ["axis_lock_angular_z", ["rigid", "character", "static", "animatable"]],
}
const TilemapData := preload("res://addons/godot_mcp_max/core/tilemap_data.gd")
const PLATFORM_KEYS: PackedStringArray = ["on_leave", "floor_layers", "wall_layers"]

var _log_buffer: LogBuffer = null
var _session: GameSession = null


## Swaps two nodes in the scene tree, as the editor's Change Type does: the
## incoming signal connections move to the new node (with their bound
## arguments), then Node.replace_by() moves the children, keeps the groups
## and puts the new node at the old one's place and owner.
class Swapper:
	extends RefCounted

	func swap(old_node: Node, new_node: Node) -> void:
		for connection: Dictionary in old_node.get_incoming_connections():
			var flags: int = connection["flags"]
			if (flags & Object.CONNECT_PERSIST) == 0:
				continue
			var source_signal: Signal = connection["signal"]
			var callable: Callable = connection["callable"]
			if callable.get_object() != old_node:
				continue
			var moved: Callable = Callable(new_node, callable.get_method())
			var bound: Array = callable.get_bound_arguments()
			if not bound.is_empty():
				moved = moved.bindv(bound)
			if callable.get_unbound_arguments_count() > 0:
				moved = moved.unbind(callable.get_unbound_arguments_count())
			source_signal.disconnect(callable)
			if not source_signal.is_connected(moved):
				source_signal.connect(moved, flags)
		var name: StringName = old_node.name
		old_node.replace_by(new_node, true)
		new_node.name = name


## Puts a new body in a visual's place and the visual under it (do), and
## back (undo). The body takes the visual's name, place, transform without
## scale, groups and unique name; the visual keeps everything else (script,
## metadata, children, signal connections) and its scale.
class Wrapper:
	extends RefCounted

	var root: Node = null
	var parent: Node = null
	var index: int = 0
	var visual: Node = null
	var body: Node = null
	var old_name: StringName = &""
	var new_name: StringName = &""
	var old_transform: Variant = null
	var visual_transform: Variant = null
	var groups: Array[StringName] = []
	var unique: bool = false

	func wrap() -> void:
		visual.name = new_name
		parent.add_child(body)
		parent.move_child(body, index)
		body.name = old_name
		body.owner = root
		for child: Node in body.get_children():
			child.owner = root
		visual.reparent(body, false)
		body.move_child(visual, 0)
		visual.set("transform", visual_transform)
		for group: StringName in groups:
			visual.remove_from_group(group)
			body.add_to_group(group, true)
		if unique:
			visual.unique_name_in_owner = false
			body.unique_name_in_owner = true

	func unwrap() -> void:
		if unique:
			body.unique_name_in_owner = false
		for group: StringName in groups:
			body.remove_from_group(group)
			visual.add_to_group(group, true)
		visual.reparent(parent, false)
		parent.remove_child(body)
		parent.move_child(visual, index)
		visual.name = old_name
		visual.set("transform", old_transform)
		if unique:
			visual.unique_name_in_owner = true


func _init(log_buffer: LogBuffer, session: GameSession) -> void:
	_log_buffer = log_buffer
	_session = session


func register(router: CommandRouter) -> void:
	router.register("setup_collision", setup_collision)
	router.register("set_physics_layers", set_physics_layers)
	router.register("get_physics_layers", get_physics_layers)
	router.register("add_raycast", add_raycast)
	router.register("setup_physics_body", setup_physics_body)
	router.register("get_collision_info", get_collision_info)


static func _finish(result: Dictionary, fields: Variant, flags: Variant) -> Dictionary:
	if fields is Dictionary:
		var field_values: Dictionary = fields
		result.merge(field_values)
	if flags is Dictionary:
		var flag_fields: Dictionary = flags
		result.merge(flag_fields)
	return result


static func _parse(raw: Variant, type: int, key: String) -> Variant:
	var parsed: Dictionary = ValueParser.parse(raw, type, PROPERTY_HINT_NONE, "", key)
	if not parsed["ok"]:
		return ValueParser.to_error(parsed, key)
	return parsed["value"]


static func _positive(params: Dictionary, key: String) -> Variant:
	var raw: Variant = params.get(key)
	if raw == null:
		return null
	if not (raw is float or raw is int) or not is_finite(Params.num(raw)) or Params.num(raw) <= 0.0:
		return Errors.invalid_params("%s must be a number above 0." % key)
	return Params.num(raw)


## Forwards a call to the running game. Returns its result or an error.
func _game_call(method: String, params: Dictionary) -> Variant:
	var instance: Variant = Params.optional_int(params, "instance", 0, 0, MAX_INSTANCE)
	if instance is Errors.McpError:
		return instance
	var forwarded: Dictionary = params.duplicate()
	for key: String in ["game", "instance", "scene"]:
		forwarded.erase(key)
	return await _session.call_game(method, forwarded, GAME_CALL_TIMEOUT_MS, Params.whole(instance))


# --- setup_collision -------------------------------------------------------------


## Returns {"path", "shape", "fitted_to"?, "created", "replaced", "body",
## "default_size"?, "warnings"} plus the edit fields.
func setup_collision(params: Dictionary) -> Variant:
	var path_param: Variant = Params.required_string(params, "path")
	if path_param is Errors.McpError:
		return path_param
	var shape_param: Variant = Params.optional_string(params, "shape", "auto")
	if shape_param is Errors.McpError:
		return shape_param
	var shape_name: String = str(shape_param)
	if shape_name != "auto" and not PhysicsData.SHAPES.has(shape_name):
		return Errors.invalid_params("shape must be auto or one of %s." % ", ".join(PackedStringArray(PhysicsData.SHAPES.keys())), "", {"allowed": ["auto"] + PhysicsData.SHAPES.keys()})
	for key: String in ["replace", "one_way", "disabled"]:
		var flag: Variant = Params.optional_bool(params, key, false)
		if flag is Errors.McpError:
			return flag
	var fit_param: Variant = Params.optional_string(params, "fit_to", "")
	if fit_param is Errors.McpError:
		return fit_param
	var name_param: Variant = Params.optional_string(params, "name", "")
	if name_param is Errors.McpError:
		return name_param
	if params.get("name") != null:
		var bad_name: Errors.McpError = NodeRules.check_node_name(str(name_param))
		if bad_name != null:
			return bad_name
	var target: Variant = await SceneAccess.target(params, _log_buffer)
	if target is Errors.McpError:
		return target
	var info: Dictionary = target
	var root: Node = info["root"]
	var resolved: Variant = SceneAccess.resolve(root, str(path_param), "path")
	if resolved is Errors.McpError:
		return resolved
	var body: Node = resolved
	if not (body is CollisionObject2D or body is CollisionObject3D):
		return Errors.invalid_params(
			"%s is a %s, which cannot hold collision shapes." % [SceneAccess.node_path(root, body), body.get_class()],
			"Collision shapes go directly under %s. Make the node a body with setup_physics_body (type), or pass the path of a body." % BODY_CLASSES,
			{"path": SceneAccess.node_path(root, body), "class": body.get_class()}
		)
	var dimension: int = PhysicsData.dimension_of(body)
	if shape_name == "auto":
		shape_name = "rectangle" if dimension == 2 else "box"
	var classes: Array = PhysicsData.SHAPES[shape_name]
	var shape_class: String = classes[0] if dimension == 2 else classes[1]
	if shape_class.is_empty():
		var other: Array = []
		for key: Variant in PhysicsData.SHAPES:
			var pair: Array = PhysicsData.SHAPES[key]
			if not str(pair[dimension - 2]).is_empty():
				other.append(str(key))
		return Errors.invalid_params(
			"%s is a %dD shape; %s is a %dD body." % [shape_name, 5 - dimension, SceneAccess.node_path(root, body), dimension],
			"Shapes for a %dD body: %s." % [dimension, ", ".join(PackedStringArray(other))],
			{"shape": shape_name, "dimension": dimension}
		)
	if params.get("one_way") == true and dimension == 3:
		return Errors.invalid_params("one_way is a 2D setting (CollisionShape2D and CollisionPolygon2D); 3D shapes have no one-way collision.")
	# What the shape is sized from: explicit sizes, a visual, or defaults.
	var explicit: bool = false
	for key: String in ["size", "radius", "height", "points"]:
		if params.get(key) != null:
			explicit = true
	var measured: Variant = null
	var warnings: Array = []
	var fit_node: Node = null
	if not str(fit_param).is_empty():
		var fit_resolved: Variant = SceneAccess.resolve(root, str(fit_param), "fit_to")
		if fit_resolved is Errors.McpError:
			return fit_resolved
		fit_node = fit_resolved
	elif not explicit and not shape_name in ["world_boundary", "separation_ray"]:
		fit_node = PhysicsData.default_visual(body, dimension)
	if fit_node != null:
		measured = PhysicsData.measure(root, body, fit_node, dimension)
		if measured is Errors.McpError:
			return measured
	var built: Variant = _build_shape(params, shape_name, shape_class, dimension, measured, warnings)
	if built is Errors.McpError:
		return built
	var made: Dictionary = built
	# Find the node to replace, or name the new one.
	var replace: bool = params.get("replace") == true
	var existing: Node = null
	if replace:
		if not str(name_param).is_empty():
			existing = body.get_node_or_null(NodePath(str(name_param)))
			if existing != null and not PhysicsData.is_shape_node(existing):
				return Errors.invalid_params("%s/%s is a %s, not a collision shape node." % [SceneAccess.node_path(root, body), str(name_param), existing.get_class()])
		else:
			var shapes: Array[Node] = PhysicsData.shape_children(body)
			if not shapes.is_empty():
				existing = shapes[0]
	elif not str(name_param).is_empty() and body.get_node_or_null(NodePath(str(name_param))) != null:
		return Errors.already_exists(
			"%s already has a child named %s." % [SceneAccess.node_path(root, body), str(name_param)],
			"Pick another name, or pass replace: true to change that shape.",
			{"path": SceneAccess.node_path(root, body) + "/" + str(name_param)}
		)
	if existing != null:
		var structural: Errors.McpError = NodeRules.check_structure_edit(root, existing, "change")
		if structural != null and existing.get_class() != str(made["node_class"]):
			return structural
	var batch: VisualBatch = VisualBatch.new(root)
	var shape_node: Node = null
	var created: bool = false
	if existing != null and existing.get_class() == str(made["node_class"]):
		shape_node = existing
		var err: Errors.McpError = _apply_live(batch, root, existing, made)
		if err != null:
			batch.discard()
			return err
	else:
		var node_name: String = str(name_param)
		if existing != null:
			node_name = str(existing.name)
			batch.remove_node(existing)
		elif node_name.is_empty():
			node_name = VisualBatch.unique_name(body, str(made["node_class"]))
		var new_node: Node = _new_shape_node(made)
		new_node.name = node_name
		batch.add_node(body, new_node)
		shape_node = new_node
		created = true
	var label: String = SceneAccess.node_path(root, body)
	var fields: Variant = batch.commit("Set collision shape of %s" % str(body.name) if replace else "Add collision shape to %s" % str(body.name))
	if fields is Errors.McpError:
		return fields
	for problem: Variant in PhysicsData.node_problems(body):
		warnings.append(str(problem))
	for problem: Variant in PhysicsData.node_problems(shape_node):
		warnings.append("%s: %s" % [str(shape_node.name), str(problem)])
	var out: Dictionary = {
		"path": SceneAccess.node_path(root, shape_node),
		"shape": PhysicsData.describe_shape_node(root, shape_node)["shape"],
		"created": created,
		"replaced": existing != null,
		"body": label,
		"warnings": warnings,
	}
	if measured is Dictionary:
		var measure: Dictionary = measured
		out["fitted_to"] = {"path": measure["from"], "class": measure["class"], "size": VariantCodec.encode(measure["size"])}
	if made.get("default_size", false) == true:
		out["default_size"] = true
	return _finish(out, fields, info["flags"])


## The shape to make: {"node_class", "shape": Resource or null, "polygon"?,
## "build_mode"?, "position"?, "rotation"?, "disabled", "one_way",
## "margin"?, "default_size"?}. Values are typed; nothing is in the scene.
func _build_shape(params: Dictionary, shape_name: String, shape_class: String, dimension: int, measured: Variant, warnings: Array) -> Variant:
	var out: Dictionary = {"disabled": params.get("disabled") == true, "one_way": params.get("one_way") == true}
	var measure: Dictionary = measured if measured is Dictionary else {}
	var defaults: Dictionary = PhysicsData.DEFAULT_2D if dimension == 2 else PhysicsData.DEFAULT_3D
	var size_type: int = TYPE_VECTOR2 if dimension == 2 else TYPE_VECTOR3
	var size: Variant = null
	if params.get("size") != null:
		size = _parse(params["size"], size_type, "size")
		if size is Errors.McpError:
			return size
		var check: Vector3 = Vector3(1, 1, 1)
		if dimension == 2:
			var check_2d: Vector2 = size
			check = Vector3(check_2d.x, check_2d.y, 1.0)
		else:
			check = size
		if check.x <= 0.0 or check.y <= 0.0 or check.z <= 0.0:
			return Errors.invalid_params("size must be above 0 on every axis.")
	elif not measure.is_empty():
		size = measure["size"]
	var radius: Variant = _positive(params, "radius")
	if radius is Errors.McpError:
		return radius
	var height: Variant = _positive(params, "height")
	if height is Errors.McpError:
		return height
	var used_default: bool = size == null and radius == null and height == null and params.get("points") == null
	if used_default:
		size = defaults["size"]
	var s2: Vector2 = Vector2.ZERO
	var s3: Vector3 = Vector3.ZERO
	if size != null:
		if dimension == 2:
			s2 = size
		else:
			s3 = size
	var m2: Vector2 = Vector2.ZERO
	var m3: Vector3 = Vector3.ZERO
	if not measure.is_empty():
		if dimension == 2:
			m2 = measure["size"]
		else:
			m3 = measure["size"]
	if not measure.is_empty() and params.get("position") == null:
		out["position"] = measure["center"]
		out["rotation"] = measure["rotation"]
	var shape: Resource = null
	match shape_class:
		"RectangleShape2D":
			var rectangle: RectangleShape2D = RectangleShape2D.new()
			rectangle.size = size
			shape = rectangle
		"BoxShape3D":
			var box: BoxShape3D = BoxShape3D.new()
			box.size = size
			shape = box
		"CircleShape2D":
			var circle: CircleShape2D = CircleShape2D.new()
			circle.radius = Params.num(radius) if radius != null else (maxf(s2.x, s2.y) / 2.0 if size != null else Params.num(defaults["radius"]))
			shape = circle
		"SphereShape3D":
			var sphere: SphereShape3D = SphereShape3D.new()
			sphere.radius = Params.num(radius) if radius != null else (maxf(maxf(s3.x, s3.y), s3.z) / 2.0 if size != null else Params.num(defaults["radius"]))
			shape = sphere
		"CapsuleShape2D", "CapsuleShape3D", "CylinderShape3D":
			var r: float = Params.num(defaults["radius"])
			var h: float = Params.num(defaults["height"])
			if size != null:
				if dimension == 2:
					r = s2.x / 2.0
					h = s2.y
				else:
					r = maxf(s3.x, s3.z) / 2.0
					h = s3.y
			if radius != null:
				r = Params.num(radius)
			if height != null:
				h = Params.num(height)
			if shape_class != "CylinderShape3D" and h < r * 2.0:
				if height != null:
					return Errors.invalid_params("A capsule's height (%s) includes both caps, so it must be at least twice its radius (%s)." % [str(h), str(r)], "Pass a height of at least %s, or a smaller radius." % str(r * 2.0))
				h = r * 2.0
			var made: Object = ClassDB.instantiate(shape_class)
			made.set("radius", r)
			made.set("height", h)
			shape = made
		"SegmentShape2D":
			var segment: SegmentShape2D = SegmentShape2D.new()
			if params.get("points") != null:
				var points: Variant = _points_2d(params["points"], 2, 2)
				if points is Errors.McpError:
					return points
				var pair: PackedVector2Array = points
				segment.a = pair[0]
				segment.b = pair[1]
			elif size != null and not used_default:
				var half: Vector2 = s2 / 2.0
				segment.a = Vector2(-half.x, -half.y)
				segment.b = Vector2(half.x, -half.y)
			shape = segment
		"WorldBoundaryShape2D":
			var boundary: WorldBoundaryShape2D = WorldBoundaryShape2D.new()
			if not measure.is_empty():
				boundary.distance = m2.y / 2.0
			shape = boundary
		"WorldBoundaryShape3D":
			var plane_shape: WorldBoundaryShape3D = WorldBoundaryShape3D.new()
			if not measure.is_empty():
				plane_shape.plane = Plane(Vector3.UP, m3.y / 2.0)
			shape = plane_shape
		"SeparationRayShape2D":
			var ray_2d: SeparationRayShape2D = SeparationRayShape2D.new()
			if height != null:
				ray_2d.length = Params.num(height)
			shape = ray_2d
		"SeparationRayShape3D":
			var ray_3d: SeparationRayShape3D = SeparationRayShape3D.new()
			if height != null:
				ray_3d.length = Params.num(height)
			shape = ray_3d
		"CollisionPolygon2D":
			var polygon: PackedVector2Array = PackedVector2Array()
			if params.get("points") != null:
				var parsed_points: Variant = _points_2d(params["points"], 3, MAX_POINTS)
				if parsed_points is Errors.McpError:
					return parsed_points
				polygon = parsed_points
			elif not measure.is_empty():
				polygon = measure["points"]
				out.erase("position")
				out.erase("rotation")
			else:
				var half_size: Vector2 = s2 / 2.0
				polygon = PackedVector2Array([-half_size, Vector2(half_size.x, -half_size.y), half_size, Vector2(-half_size.x, half_size.y)])
			out["polygon"] = polygon
			out["build_mode"] = CollisionPolygon2D.BUILD_SEGMENTS if shape_name in ["concave", "trimesh"] else CollisionPolygon2D.BUILD_SOLIDS
		"ConvexPolygonShape3D":
			var convex: ConvexPolygonShape3D = ConvexPolygonShape3D.new()
			if params.get("points") != null:
				var parsed_3d: Variant = _points_3d(params["points"], 4)
				if parsed_3d is Errors.McpError:
					return parsed_3d
				convex.points = parsed_3d
			elif not measure.is_empty():
				convex.points = _convex_points(measure)
				out.erase("position")
				out.erase("rotation")
			else:
				convex.points = _box_corners(AABB(-s3 / 2.0, s3))
			shape = convex
		"ConcavePolygonShape3D":
			var concave: ConcavePolygonShape3D = ConcavePolygonShape3D.new()
			if params.get("points") != null:
				var parsed_faces: Variant = _points_3d(params["points"], 3)
				if parsed_faces is Errors.McpError:
					return parsed_faces
				var faces: PackedVector3Array = parsed_faces
				if faces.size() % 3 != 0:
					return Errors.invalid_params("concave points are triangle corners: their count must be a multiple of 3 (got %d)." % faces.size())
				concave.set_faces(faces)
			elif not measure.is_empty() and measure.get("mesh") is Mesh:
				var mesh: Mesh = measure["mesh"]
				var transform: Transform3D = measure["transform"]
				var mesh_faces: PackedVector3Array = PackedVector3Array()
				for face_point: Vector3 in mesh.get_faces():
					mesh_faces.append(transform * face_point)
				if mesh_faces.is_empty():
					return Errors.invalid_params("%s has no faces to make a concave shape from." % str(measure["from"]), "Use box or convex.")
				concave.set_faces(mesh_faces)
				out.erase("position")
				out.erase("rotation")
			elif not measure.is_empty():
				return Errors.invalid_params("A concave shape takes the faces of a mesh; %s (%s) has none." % [str(measure["from"]), str(measure["class"])], "Use box or convex, or fit_to a MeshInstance3D or CSG shape.")
			else:
				return Errors.invalid_params("A concave (trimesh) shape needs faces: pass fit_to (a MeshInstance3D or CSG shape) or points (triangle corners).")
			shape = concave
	out["node_class"] = "CollisionPolygon2D" if shape_class == "CollisionPolygon2D" else ("CollisionShape2D" if dimension == 2 else "CollisionShape3D")
	out["shape"] = shape
	if used_default and not shape_name in ["world_boundary", "separation_ray"]:
		out["default_size"] = true
		warnings.append("Nothing to measure (no visual child or sibling, no size given): used the engine's default size %s. Pass size/radius/height or fit_to." % JSON.stringify(VariantCodec.encode(describe_defaults(shape_class, defaults))))
	if params.get("position") != null:
		var position: Variant = _parse(params["position"], size_type, "position")
		if position is Errors.McpError:
			return position
		out["position"] = position
	if params.get("rotation") != null:
		if dimension == 2:
			if not (params["rotation"] is float or params["rotation"] is int):
				return Errors.invalid_params("rotation of a 2D shape is a number of degrees.")
			out["rotation"] = deg_to_rad(Params.num(params["rotation"]))
		else:
			var degrees: Variant = _parse(params["rotation"], TYPE_VECTOR3, "rotation")
			if degrees is Errors.McpError:
				return degrees
			var euler: Vector3 = degrees
			out["rotation"] = Basis.from_euler(Vector3(deg_to_rad(euler.x), deg_to_rad(euler.y), deg_to_rad(euler.z)))
	if params.get("margin") != null:
		var margin: Variant = params["margin"]
		if not (margin is float or margin is int) or Params.num(margin) < 0.0:
			return Errors.invalid_params("margin must be a number of 0 or more.")
		if dimension == 2 and not out["one_way"]:
			return Errors.invalid_params("In 2D, margin is the one-way collision margin; pass one_way: true with it.", "3D shapes have a collision margin of their own.")
		if dimension == 3 and shape == null:
			return Errors.invalid_params("margin is a setting of the shape resource; this shape node has none.")
		out["margin"] = Params.num(margin)
	return out


static func describe_defaults(shape_class: String, defaults: Dictionary) -> Dictionary:
	if shape_class.begins_with("Rectangle") or shape_class.begins_with("Box") or shape_class.begins_with("Collision") or shape_class.begins_with("Convex"):
		return {"size": defaults["size"]}
	if shape_class.begins_with("Circle") or shape_class.begins_with("Sphere"):
		return {"radius": defaults["radius"]}
	return {"radius": defaults["radius"], "height": defaults["height"]}


static func _points_2d(raw: Variant, min_count: int, max_count: int) -> Variant:
	if not raw is Array:
		return Errors.invalid_params("points must be a list of [x, y] points.")
	var list: Array = raw
	if list.size() < min_count or list.size() > max_count:
		return Errors.invalid_params("points needs %s points; got %d." % [str(min_count) if min_count == max_count else "%d to %d" % [min_count, max_count], list.size()])
	var out: PackedVector2Array = PackedVector2Array()
	for i: int in list.size():
		var point: Variant = _parse(list[i], TYPE_VECTOR2, "points[%d]" % i)
		if point is Errors.McpError:
			return point
		var typed_point: Vector2 = point
		out.append(typed_point)
	return out


static func _points_3d(raw: Variant, min_count: int) -> Variant:
	if not raw is Array:
		return Errors.invalid_params("points must be a list of [x, y, z] points.")
	var list: Array = raw
	if list.size() < min_count or list.size() > MAX_POINTS:
		return Errors.invalid_params("points needs %d to %d points; got %d." % [min_count, MAX_POINTS, list.size()])
	var out: PackedVector3Array = PackedVector3Array()
	for i: int in list.size():
		var point: Variant = _parse(list[i], TYPE_VECTOR3, "points[%d]" % i)
		if point is Errors.McpError:
			return point
		var typed_point: Vector3 = point
		out.append(typed_point)
	return out


static func _box_corners(box: AABB) -> PackedVector3Array:
	var out: PackedVector3Array = PackedVector3Array()
	for i: int in 8:
		out.append(box.get_endpoint(i))
	return out


## Convex hull points of a measured 3D visual in the body's space.
static func _convex_points(measure: Dictionary) -> PackedVector3Array:
	var transform: Transform3D = measure["transform"]
	var out: PackedVector3Array = PackedVector3Array()
	var mesh: Variant = measure.get("mesh")
	if mesh is Mesh:
		var source: Mesh = mesh
		var convex: ConvexPolygonShape3D = source.create_convex_shape(true, true)
		if convex != null and convex.points.size() >= 4:
			for point: Vector3 in convex.points:
				out.append(transform * point)
			return out
	var size: Vector3 = measure["size"]
	var center: Vector3 = measure["center"]
	var basis: Basis = measure["rotation"]
	for corner: Vector3 in _box_corners(AABB(-size / 2.0, size)):
		out.append(center + basis * corner)
	return out


## A new shape node holding the made shape.
static func _new_shape_node(made: Dictionary) -> Node:
	var class_text: String = made["node_class"]
	var node: Node = ClassDB.instantiate(class_text)
	if node is CollisionPolygon2D:
		var polygon: CollisionPolygon2D = node
		polygon.polygon = made["polygon"]
		polygon.build_mode = made["build_mode"]
	else:
		node.set("shape", made["shape"])
	if made.has("margin"):
		if node is CollisionShape3D:
			var shape_3d: Shape3D = made["shape"]
			shape_3d.margin = Params.num(made["margin"])
		else:
			node.set("one_way_collision_margin", made["margin"])
	if made.has("position"):
		node.set("position", made["position"])
	if made.has("rotation"):
		if node is Node3D:
			(node as Node3D).basis = made["rotation"]
		else:
			node.set("rotation", made["rotation"])
	node.set("disabled", made["disabled"])
	if node is CollisionShape2D or node is CollisionPolygon2D:
		node.set("one_way_collision", made["one_way"])
	return node


## Applies a made shape to an existing shape node of the same class, as
## planned edits of the batch.
static func _apply_live(batch: VisualBatch, root: Node, node: Node, made: Dictionary) -> Errors.McpError:
	var label: String = SceneAccess.node_path(root, node)
	var err: Errors.McpError = null
	if node is CollisionPolygon2D:
		err = batch.set_live(node, "polygon", VariantCodec.encode(made["polygon"]), label + ":polygon")
		if err == null:
			err = batch.set_live(node, "build_mode", made["build_mode"], label + ":build_mode")
	else:
		var shape: Resource = made["shape"]
		if made.has("margin") and shape is Shape3D:
			var shape_3d: Shape3D = shape
			shape_3d.margin = Params.num(made["margin"])
		batch.assign(node, "shape", shape, label + ":shape")
	if err == null and made.has("margin") and not node is CollisionShape3D:
		err = batch.set_live(node, "one_way_collision_margin", made["margin"], label + ":one_way_collision_margin")
	if err == null and made.has("position"):
		err = batch.set_live(node, "position", VariantCodec.encode(made["position"]), label + ":position")
	if err == null and made.has("rotation"):
		if node is Node3D:
			var basis: Basis = made["rotation"]
			err = batch.set_live(node, "rotation", VariantCodec.encode(basis.get_euler()), label + ":rotation")
		else:
			err = batch.set_live(node, "rotation", made["rotation"], label + ":rotation")
	if err == null:
		err = batch.set_live(node, "disabled", made["disabled"], label + ":disabled")
	if err == null and (node is CollisionShape2D or node is CollisionPolygon2D):
		err = batch.set_live(node, "one_way_collision", made["one_way"], label + ":one_way_collision")
	return err


# --- set_physics_layers ----------------------------------------------------------


## The nodes of path / paths, or an error.
static func _nodes_of(root: Node, params: Dictionary) -> Variant:
	var texts: Array = []
	if params.get("path") != null:
		var one: Variant = Params.required_string(params, "path")
		if one is Errors.McpError:
			return one
		texts.append(str(one))
	if params.get("paths") != null:
		var many: Variant = Params.optional_string_array(params, "paths", PackedStringArray(), MAX_PATHS)
		if many is Errors.McpError:
			return many
		for text: String in many:
			texts.append(text)
	var out: Array[Node] = []
	for text: Variant in texts:
		var resolved: Variant = SceneAccess.resolve(root, str(text), "path")
		if resolved is Errors.McpError:
			return resolved
		var node: Node = resolved
		if not out.has(node):
			out.append(node)
	return out


## Returns {"nodes": [...], "names_changed"?} plus the edit fields when
## nodes were given.
func set_physics_layers(params: Dictionary) -> Variant:
	var has_nodes: bool = params.get("path") != null or params.get("paths") != null
	var has_names: bool = params.get("names") != null
	if not has_nodes and not has_names:
		return Errors.invalid_params("Pass path or paths with layer and/or mask, or names to name layers (or both).")
	if has_nodes and params.get("layer") == null and params.get("mask") == null:
		return Errors.invalid_params("With path or paths, pass layer and/or mask.", "For example {\"path\": \"Player\", \"layer\": [\"player\"], \"mask\": {\"add\": [\"enemies\"]}}.")
	if not has_nodes and (params.get("layer") != null or params.get("mask") != null):
		return Errors.invalid_params("layer and mask need path or paths: the nodes to change.")
	var parsed_names: Array = []
	if has_names:
		var parsed: Variant = LayerNames.parse_names(params["names"], PackedStringArray(["2d_physics", "3d_physics"]))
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
		var found: Variant = _nodes_of(root, params)
		if found is Errors.McpError:
			return found
		nodes = found
		for node: Node in nodes:
			var support: Dictionary = PhysicsData.layer_support(node)
			if not support["mask"]:
				return Errors.invalid_params(
					"%s is a %s, which has no collision layers." % [SceneAccess.node_path(root, node), node.get_class()],
					("A TileMapLayer's tiles collide through its TileSet's physics layers: set them with tilemap_setup_tileset {\"path\": \"%s\", \"physics\": {\"collision_layer\": [1], \"collision_mask\": [], \"collision_tiles\": \"all\"}}." % SceneAccess.node_path(root, node)) if node is TileMapLayer else "Physics layers belong to bodies, areas, rays, shape casts, GridMap and CSG shapes; TileMapLayer keeps them in its TileSet's physics layers (tilemap_setup_tileset).",
					{"path": SceneAccess.node_path(root, node)}
				)
			if params.get("layer") != null and not support["layer"]:
				return Errors.invalid_params(
					"%s is a %s: it has a collision_mask (what it detects) but no collision_layer." % [SceneAccess.node_path(root, node), node.get_class()],
					"Pass only mask for rays and shape casts.",
					{"path": SceneAccess.node_path(root, node)}
				)
	var staged: Dictionary = LayerNames.stage_names(parsed_names)
	var batch: VisualBatch = VisualBatch.new(root) if root != null else null
	var entries: Array = []
	for node: Node in nodes:
		var kind: String = PhysicsData.physics_kind(node)
		var label: String = SceneAccess.node_path(root, node)
		var before: Dictionary = {}
		for pair: Array in [["layer", "collision_layer"], ["mask", "collision_mask"]]:
			var key: String = pair[0]
			var property: String = pair[1]
			if params.get(key) == null:
				continue
			before[property] = Params.whole(node.get(property))
			var bits: Variant = LayerNames.apply(params[key], Params.whole(node.get(property)), kind, key)
			if bits is Errors.McpError:
				batch.discard()
				LayerNames.unstage_names(staged)
				return bits
			var err: Errors.McpError = batch.set_live(node, property, bits, "%s:%s" % [label, property])
			if err != null:
				batch.discard()
				LayerNames.unstage_names(staged)
				return err
		entries.append([node, before])
	var fields: Variant = null
	if batch != null:
		fields = batch.commit("Set physics layers" if nodes.size() > 1 else "Set physics layers of %s" % str(nodes[0].name))
		if fields is Errors.McpError:
			LayerNames.unstage_names(staged)
			return fields
	var saved: Errors.McpError = LayerNames.save_names(staged)
	if saved != null:
		return saved
	var out_nodes: Array = []
	for entry: Array in entries:
		var node: Node = entry[0]
		var before_values: Dictionary = entry[1]
		var item: Dictionary = {"path": SceneAccess.node_path(root, node)}
		item.merge(PhysicsData.layers_json(node))
		var changed: bool = false
		for property: Variant in before_values:
			if Params.whole(before_values[property]) != Params.whole(node.get(str(property))):
				changed = true
		item["changed"] = changed
		out_nodes.append(item)
	var out: Dictionary = {"nodes": out_nodes}
	var changed_names: Dictionary = staged["changed"]
	if has_names:
		out["names_changed"] = changed_names
	return _finish(out, fields, flags)


# --- get_physics_layers ----------------------------------------------------------


## [paths on each layer, paths scanning each layer] of the open scene for a
## layer kind: {layer: {"on": [], "scanned_by": []}}.
static func _usage(root: Node, kind: String) -> Dictionary:
	var out: Dictionary = {}
	if root == null:
		return out
	var stack: Array[Node] = [root]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		var children: Array[Node] = node.get_children()
		children.reverse()
		for child: Node in children:
			if child == root or child.owner != null:
				stack.append(child)
		var on_bits: int = 0
		var scan_bits: int = 0
		var counts: bool = false
		if kind.ends_with("_physics"):
			if PhysicsData.physics_kind(node) != kind:
				continue
			if node is CSGShape3D and not (node as CSGShape3D).use_collision:
				continue
			if node is TileMapLayer:
				var layer_node: TileMapLayer = node
				if layer_node.tile_set != null and layer_node.collision_enabled:
					for i: int in layer_node.tile_set.get_physics_layers_count():
						on_bits |= layer_node.tile_set.get_physics_layer_collision_layer(i)
						scan_bits |= layer_node.tile_set.get_physics_layer_collision_mask(i)
					counts = true
			else:
				if PhysicsData.has_property(node, "collision_layer"):
					on_bits = Params.whole(node.get("collision_layer"))
					counts = true
				if PhysicsData.has_property(node, "collision_mask"):
					scan_bits = Params.whole(node.get("collision_mask"))
					counts = true
		elif kind.ends_with("_navigation"):
			var dimension: int = 2 if kind.begins_with("2d") else 3
			if PhysicsData.dimension_of(node) != dimension or not PhysicsData.has_property(node, "navigation_layers"):
				continue
			var nav_bits: int = Params.whole(node.get("navigation_layers"))
			if node is NavigationRegion2D or node is NavigationRegion3D or node is NavigationLink2D or node is NavigationLink3D:
				on_bits = nav_bits
			else:
				scan_bits = nav_bits
			counts = true
		elif kind == "avoidance":
			if PhysicsData.has_property(node, "avoidance_layers"):
				on_bits = Params.whole(node.get("avoidance_layers"))
				counts = true
			if PhysicsData.has_property(node, "avoidance_mask"):
				scan_bits = Params.whole(node.get("avoidance_mask"))
				counts = true
		if not counts:
			continue
		var label: String = SceneAccess.node_path(root, node)
		for layer: Variant in LayerNames.numbers(on_bits):
			var on_list: Array = _entry(out, Params.whole(layer))["on"]
			on_list.append(label)
		for layer: Variant in LayerNames.numbers(scan_bits):
			var scan_list: Array = _entry(out, Params.whole(layer))["scanned_by"]
			scan_list.append(label)
	return out


static func _entry(usage: Dictionary, layer: int) -> Dictionary:
	if not usage.has(layer):
		usage[layer] = {"on": [], "scanned_by": []}
	return usage[layer]


## The layer list of one kind and its problems.
static func layer_report(root: Node, kind: String, include_usage: bool, problems: Array) -> Array:
	var named: Dictionary = LayerNames.named(kind)
	var usage: Dictionary = _usage(root, kind) if include_usage else {}
	var layers: Array = []
	for layer: int in range(1, LayerNames.LAYER_COUNT + 1):
		if not named.has(layer) and not usage.has(layer):
			continue
		var entry: Dictionary = {"layer": layer, "name": str(named.get(layer, ""))}
		if include_usage:
			var used: Dictionary = usage.get(layer, {"on": [], "scanned_by": []})
			entry["on"] = used["on"]
			entry["scanned_by"] = used["scanned_by"]
			var on_list: Array = used["on"]
			var scan_list: Array = used["scanned_by"]
			var title: String = "%s layer %d%s" % [kind, layer, (" (%s)" % str(named[layer])) if named.has(layer) else ""]
			var navigation: bool = kind.ends_with("_navigation")
			if on_list.is_empty() and not scan_list.is_empty():
				problems.append({"kind": kind, "layer": layer, "problem": "%s is %s by %s, but nothing in this scene is on it" % [title, "used" if navigation else "scanned", ", ".join(PackedStringArray(scan_list.slice(0, 5)))]})
			elif scan_list.is_empty() and not on_list.is_empty() and not navigation:
				problems.append({"kind": kind, "layer": layer, "problem": "%s has %s on it, but nothing in this scene scans it" % [title, ", ".join(PackedStringArray(on_list.slice(0, 5)))]})
			elif navigation and scan_list.is_empty() and not on_list.is_empty():
				pass
		layers.append(entry)
	return layers


## Returns {"2d"?, "3d"?, "2d_navigation"?, "3d_navigation"?, "avoidance"?,
## "problems", "scene"}.
func get_physics_layers(params: Dictionary) -> Variant:
	var dimension: Variant = Params.optional_enum(params, "dimension", "both", PackedStringArray(["2d", "3d", "both"]))
	if dimension is Errors.McpError:
		return dimension
	var include_usage: Variant = Params.optional_bool(params, "include_usage", true)
	if include_usage is Errors.McpError:
		return include_usage
	var include_navigation: Variant = Params.optional_bool(params, "include_navigation", false)
	if include_navigation is Errors.McpError:
		return include_navigation
	var game: Variant = Params.optional_bool(params, "game", false)
	if game is Errors.McpError:
		return game
	if game == true:
		if include_navigation == true:
			return Errors.invalid_params("include_navigation is not available with game: true; the running game's physics layers only.")
		return await _game_call("get_physics_layer_usage", {"dimension": dimension, "instance": params.get("instance")})
	var root: Node = null
	var flags: Dictionary = {}
	if include_usage == true:
		if params.get("scene") != null or SceneAccess.edited_root() != null:
			var target: Variant = await SceneAccess.target(params, _log_buffer)
			if target is Errors.McpError:
				return target
			var info: Dictionary = target
			root = info["root"]
			flags = info["flags"]
	var problems: Array = []
	var usage: bool = include_usage == true and root != null
	var out: Dictionary = {"scene": SceneAccess.path_or_null(root) if root != null else null}
	var dims: Array = ["2d", "3d"] if dimension == "both" else [str(dimension)]
	for dim: Variant in dims:
		out[str(dim)] = layer_report(root, "%s_physics" % str(dim), usage, problems)
		if include_navigation == true:
			out["%s_navigation" % str(dim)] = layer_report(root, "%s_navigation" % str(dim), usage, problems)
	if include_navigation == true:
		out["avoidance"] = layer_report(root, "avoidance", usage, problems)
	out["problems"] = problems
	if include_usage == true and root == null:
		out["note"] = "No scene is open, so only the layer names are listed."
	out.merge(flags)
	return out


# --- add_raycast -----------------------------------------------------------------


## Returns {"path", "class", "target_position", "mask", "mask_names",
## "shape"?, "created"} plus the edit fields.
func add_raycast(params: Dictionary) -> Variant:
	var parent_param: Variant = Params.required_string(params, "parent")
	if parent_param is Errors.McpError:
		return parent_param
	var kind: Variant = Params.optional_enum(params, "kind", "ray", PackedStringArray(["ray", "shape_cast"]))
	if kind is Errors.McpError:
		return kind
	if params.get("target") == null:
		return Errors.invalid_params("target is required: a vector relative to the ray ([x, y] or [x, y, z]), or {\"node\": path} to point at a node.")
	for key: String in ["collide_with_areas", "collide_with_bodies", "hit_from_inside", "exclude_parent", "enabled"]:
		var flag: Variant = Params.optional_bool(params, key, false)
		if flag is Errors.McpError:
			return flag
	if kind == "ray" and params.get("shape") != null:
		return Errors.invalid_params("shape goes with kind: shape_cast; a ray has no shape.")
	if kind == "shape_cast" and params.get("hit_from_inside") != null:
		return Errors.invalid_params("hit_from_inside is a RayCast setting; a ShapeCast always reports shapes it starts inside.")
	var target_scene: Variant = await SceneAccess.target(params, _log_buffer)
	if target_scene is Errors.McpError:
		return target_scene
	var info: Dictionary = target_scene
	var root: Node = info["root"]
	var parent_resolved: Variant = SceneAccess.resolve(root, str(parent_param), "parent")
	if parent_resolved is Errors.McpError:
		return parent_resolved
	var parent: Node = parent_resolved
	var dimension: int = PhysicsData.dimension_of(parent)
	if dimension == 0:
		return Errors.invalid_params("%s is a %s; a ray needs a 2D (Node2D) or 3D (Node3D) parent." % [SceneAccess.node_path(root, parent), parent.get_class()])
	var class_text: String = ("RayCast" if kind == "ray" else "ShapeCast") + ("2D" if dimension == 2 else "3D")
	var name_param: Variant = Params.optional_string(params, "name", "")
	if name_param is Errors.McpError:
		return name_param
	var node_name: String = str(name_param)
	if params.get("name") != null:
		var bad: Errors.McpError = NodeRules.check_node_name(node_name)
		if bad != null:
			return bad
		if parent.get_node_or_null(NodePath(node_name)) != null:
			return Errors.already_exists("%s already has a child named %s." % [SceneAccess.node_path(root, parent), node_name], "Pick another name.")
	else:
		node_name = VisualBatch.unique_name(parent, class_text)
	var vector_type: int = TYPE_VECTOR2 if dimension == 2 else TYPE_VECTOR3
	var position: Variant = null
	if dimension == 2:
		position = Vector2.ZERO
	else:
		position = Vector3.ZERO
	if params.get("position") != null:
		position = _parse(params["position"], vector_type, "position")
		if position is Errors.McpError:
			return position
	var target_position: Variant = null
	var target_raw: Variant = params["target"]
	var target_spec: Dictionary = target_raw if target_raw is Dictionary else {}
	if target_spec.has("node"):
		var target_node_text: Variant = target_spec["node"]
		if not target_node_text is String:
			return Errors.invalid_params("target.node must be a node path.")
		var target_resolved: Variant = SceneAccess.resolve(root, str(target_node_text), "target.node")
		if target_resolved is Errors.McpError:
			return target_resolved
		var target_node: Node = target_resolved
		if PhysicsData.dimension_of(target_node) != dimension:
			return Errors.invalid_params("target.node %s is not a %dD node like the ray's parent." % [str(target_node_text), dimension])
		if dimension == 2:
			var offset_2d: Vector2 = position
			var ray_global: Transform2D = (parent as CanvasItem).get_global_transform() * Transform2D(0.0, offset_2d)
			target_position = ray_global.affine_inverse() * (target_node as CanvasItem).get_global_transform().origin
		else:
			var offset_3d: Vector3 = position
			var ray_global_3d: Transform3D = (parent as Node3D).global_transform * Transform3D(Basis(), offset_3d)
			target_position = ray_global_3d.affine_inverse() * (target_node as Node3D).global_position
	else:
		target_position = _parse(target_raw, vector_type, "target")
		if target_position is Errors.McpError:
			return target_position
	var mask: int = 1
	if params.get("mask") != null:
		var bits: Variant = LayerNames.apply(params["mask"], 1, "2d_physics" if dimension == 2 else "3d_physics", "mask")
		if bits is Errors.McpError:
			return bits
		mask = bits
	var node: Node = ClassDB.instantiate(class_text)
	node.name = node_name
	node.set("position", position)
	node.set("target_position", target_position)
	node.set("collision_mask", mask)
	for key: String in ["collide_with_areas", "collide_with_bodies", "exclude_parent", "enabled"]:
		if params.get(key) != null:
			node.set(key, params[key] == true)
	if params.get("hit_from_inside") != null:
		node.set("hit_from_inside", params["hit_from_inside"] == true)
	if kind == "shape_cast":
		var shape: Variant = _cast_shape(params.get("shape"), dimension)
		if shape is Errors.McpError:
			node.free()
			return shape
		node.set("shape", shape)
	var batch: VisualBatch = VisualBatch.new(root)
	batch.add_node(parent, node)
	var fields: Variant = batch.commit("Add %s" % class_text)
	if fields is Errors.McpError:
		return fields
	var out: Dictionary = {
		"path": SceneAccess.node_path(root, node),
		"class": class_text,
		"target_position": VariantCodec.encode(node.get("target_position")),
		"mask": LayerNames.numbers(mask),
		"mask_names": LayerNames.names(mask, "2d_physics" if dimension == 2 else "3d_physics"),
		"created": true,
	}
	if kind == "shape_cast":
		var cast_shape: Resource = node.get("shape")
		out["shape"] = PhysicsData.describe_shape(cast_shape)
	return _finish(out, fields, info["flags"])


## The shape of a shape cast: a shape name, {"type", "size"?, "radius"?,
## "height"?}, or null (a small circle or sphere).
static func _cast_shape(raw: Variant, dimension: int) -> Variant:
	var spec: Dictionary = {}
	if raw == null:
		spec = {"type": "circle" if dimension == 2 else "sphere"}
	elif raw is String:
		spec = {"type": raw}
	elif raw is Dictionary:
		spec = raw
	else:
		return Errors.invalid_params("shape must be a shape name (circle, rectangle, capsule, sphere, box, cylinder) or {\"type\", \"size\"?, \"radius\"?, \"height\"?}.")
	var type_name: String = str(spec.get("type", ""))
	var allowed: Dictionary = {"circle": "CircleShape2D", "rectangle": "RectangleShape2D", "capsule": "CapsuleShape2D"} if dimension == 2 else {"sphere": "SphereShape3D", "box": "BoxShape3D", "capsule": "CapsuleShape3D", "cylinder": "CylinderShape3D"}
	if dimension == 2 and type_name == "box":
		type_name = "rectangle"
	if dimension == 2 and type_name == "sphere":
		type_name = "circle"
	if dimension == 3 and type_name == "rectangle":
		type_name = "box"
	if dimension == 3 and type_name == "circle":
		type_name = "sphere"
	if not allowed.has(type_name):
		return Errors.invalid_params("shape.type must be one of %s for a %dD shape cast." % [", ".join(PackedStringArray(allowed.keys())), dimension])
	var shape: Object = ClassDB.instantiate(str(allowed[type_name]))
	for key: String in ["radius", "height"]:
		if spec.get(key) != null:
			if not (spec[key] is float or spec[key] is int) or Params.num(spec[key]) <= 0.0:
				return Errors.invalid_params("shape.%s must be a number above 0." % key)
			if not PhysicsData.has_property(shape, key):
				return Errors.invalid_params("A %s has no %s." % [type_name, key])
			shape.set(key, Params.num(spec[key]))
	if spec.get("size") != null:
		if not PhysicsData.has_property(shape, "size"):
			return Errors.invalid_params("A %s has no size; pass radius (and height)." % type_name)
		var size: Variant = _parse(spec["size"], TYPE_VECTOR2 if dimension == 2 else TYPE_VECTOR3, "shape.size")
		if size is Errors.McpError:
			return size
		shape.set("size", size)
	return shape


# --- setup_physics_body ----------------------------------------------------------


## The body type of a node ("" when it is none of them).
static func body_type(node: Node) -> String:
	if node is AnimatableBody2D or node is AnimatableBody3D:
		return "animatable"
	if node is StaticBody2D or node is StaticBody3D:
		return "static"
	if node is RigidBody2D or node is RigidBody3D:
		return "rigid"
	if node is CharacterBody2D or node is CharacterBody3D:
		return "character"
	if node is Area2D or node is Area3D:
		return "area"
	return ""


## Returns {"path", "class", "converted_from"?, "changes", "kept"?,
## "not_kept"?, "warnings"} plus the edit fields.
func setup_physics_body(params: Dictionary) -> Variant:
	var path_param: Variant = Params.required_string(params, "path")
	if path_param is Errors.McpError:
		return path_param
	var type_param: Variant = Params.optional_enum(params, "type", "", PackedStringArray(BODY_TYPES.keys() + [""]))
	if type_param is Errors.McpError:
		return type_param
	var properties: Variant = params.get("properties")
	if properties != null and not properties is Dictionary:
		return Errors.invalid_params("properties must be an object of property names and values.")
	var target: Variant = await SceneAccess.target(params, _log_buffer)
	if target is Errors.McpError:
		return target
	var info: Dictionary = target
	var root: Node = info["root"]
	var resolved: Variant = SceneAccess.resolve(root, str(path_param), "path")
	if resolved is Errors.McpError:
		return resolved
	var node: Node = resolved
	var dimension: int = PhysicsData.dimension_of(node)
	var current_type: String = body_type(node)
	var wanted_type: String = str(type_param)
	var converting: bool = not wanted_type.is_empty() and wanted_type != current_type
	if wanted_type.is_empty() and current_type.is_empty():
		return Errors.invalid_params(
			"%s is a %s, not a physics body or area." % [SceneAccess.node_path(root, node), node.get_class()],
			"Pass type (static, rigid, character, animatable or area) to convert it.",
			{"path": SceneAccess.node_path(root, node), "class": node.get_class()}
		)
	if converting and dimension == 0:
		return Errors.invalid_params("%s is a %s; only 2D (Node2D) and 3D (Node3D) nodes can become bodies." % [SceneAccess.node_path(root, node), node.get_class()])
	var effective_type: String = wanted_type if not wanted_type.is_empty() else current_type
	var flags: Dictionary = info["flags"]
	var type_classes: Array = BODY_TYPES[effective_type]
	var new_class: String = str(type_classes[dimension - 2])
	# Check every setting against the class before anything changes.
	var settings: Array = []
	for key: Variant in params:
		var text: String = str(key)
		if text in ["path", "type", "properties", "scene", "collision"]:
			continue
		if not SETTINGS.has(text):
			return Errors.invalid_params(
				"%s is not a setting of setup_physics_body." % text,
				"Settings: %s; anything else goes in properties." % ", ".join(PackedStringArray(SETTINGS.keys())),
				{"setting": text}
			)
		var entry: Array = SETTINGS[text]
		var types: Array = entry[1]
		if not types.has(effective_type) or (text.begins_with("axis_lock") and dimension == 2):
			var holders: PackedStringArray = PackedStringArray()
			for type_name: Variant in types:
				var pair: Array = BODY_TYPES[str(type_name)]
				if dimension == 2 and text.begins_with("axis_lock"):
					continue
				holders.append(str(pair[dimension - 2]))
			return Errors.invalid_params(
				"%s is not a setting of %s." % [text, new_class],
				("Classes that have it: %s." % ", ".join(holders)) if not holders.is_empty() else "2D bodies have no axis locks; use lock_rotation on a RigidBody2D.",
				{"setting": text, "class": new_class, "classes": Array(holders)}
			)
		settings.append(text)
	if converting:
		if node == root:
			return Errors.invalid_params(
				"%s is the scene root; this tool does not convert a scene root." % str(root.name),
				"Change the root's type in the editor (right-click > Change Type), or wrap it: add a body as the new root's child and move the children there.",
				{"path": "."}
			)
		var structural: Errors.McpError = NodeRules.check_structure_edit(root, node, "convert")
		if structural != null:
			return structural
		if node is CSGShape3D and node.get_parent() is CSGShape3D:
			return Errors.invalid_params(
				"%s is part of the CSG shape %s; only the outermost CSG shape can be wrapped in a body." % [SceneAccess.node_path(root, node), SceneAccess.node_path(root, node.get_parent())],
				"Pass the path of the outermost CSG shape."
			)
		if current_type.is_empty() and is_wrappable(node, dimension):
			return _wrap(root, node, dimension, new_class, settings, params, properties, flags)
		if params.get("collision") != null:
			return Errors.invalid_params("collision applies when a visual node is wrapped in a new body; %s is a %s." % [SceneAccess.node_path(root, node), node.get_class()], "Add a shape with setup_collision after the conversion.")
		if node.scene_file_path != "" and node != root:
			return Errors.invalid_params("%s is an instanced scene; its root type is set in %s." % [SceneAccess.node_path(root, node), node.scene_file_path], "Open %s and convert its root there." % node.scene_file_path)
		return _convert(root, node, new_class, settings, params, properties, flags)
	if params.get("collision") != null:
		return Errors.invalid_params("collision applies when a visual node is wrapped in a new body (with type).", "Add a shape with setup_collision.")
	return _configure(root, node, settings, params, properties, flags)


## True for a visual node that setup_physics_body wraps in a new body
## instead of replacing: meshes, CSG, sprites, multimeshes, labels and other
## GeometryInstance3D in 3D; sprites, polygons and meshes in 2D.
static func is_wrappable(node: Node, dimension: int) -> bool:
	if dimension == 3:
		return node is GeometryInstance3D
	if dimension == 2:
		return node is Sprite2D or node is AnimatedSprite2D or node is Polygon2D or node is MeshInstance2D or node is MultiMeshInstance2D
	return false


## Wraps the visual node in a new body of new_class as one undo step (see
## Wrapper), with a fitted collision shape unless collision is none.
## References: NodePaths and animation tracks that address the node keep
## addressing its path, which is now the body's, except animation tracks of
## properties the body does not have (or scale, which stays on the visual)
## and method tracks, which follow the visual; NodePaths held by the visual
## and its children, and every reference to the visual's children, follow
## them to their new paths.
func _wrap(root: Node, node: Node, dimension: int, new_class: String, settings: Array, params: Dictionary, properties: Variant, flags: Dictionary) -> Variant:
	var collision_param: Variant = Params.optional_string(params, "collision", "auto")
	if collision_param is Errors.McpError:
		return collision_param
	var collision: String = str(collision_param)
	if collision != "auto" and collision != "none" and not PhysicsData.SHAPES.has(collision):
		return Errors.invalid_params("collision must be auto, none or a shape: %s." % ", ".join(PackedStringArray(PhysicsData.SHAPES.keys())))
	var made_object: Object = ClassDB.instantiate(new_class)
	var body: Node = made_object
	var old_path: String = SceneAccess.node_path(root, node)
	var visual_name: String = node.get_class()
	var visual_path: String = (old_path + "/" + visual_name) if old_path != "." else visual_name
	# Transforms: the body gets position and rotation, the visual keeps the
	# rest (scale, skew) relative to the body.
	var old_transform: Variant = node.get("transform")
	var visual_transform: Variant = null
	if dimension == 3:
		var node_3d: Node3D = node
		var body_transform: Transform3D = Transform3D(node_3d.transform.basis.orthonormalized(), node_3d.transform.origin)
		(body as Node3D).transform = body_transform
		visual_transform = body_transform.affine_inverse() * node_3d.transform
	else:
		var node_2d: Node2D = node
		var body_transform_2d: Transform2D = Transform2D(node_2d.rotation, node_2d.position)
		(body as Node2D).transform = body_transform_2d
		visual_transform = body_transform_2d.affine_inverse() * node_2d.transform
	var batch: VisualBatch = VisualBatch.new(root)
	for setting: Variant in settings:
		var err: Errors.McpError = _plan_setting(batch, body, false, str(setting), params[setting])
		if err != null:
			body.free()
			return err
	if properties is Dictionary:
		var values: Dictionary = properties
		for key: Variant in values:
			var err_property: Errors.McpError = batch.set_new(body, str(key), values[key], str(key), "properties.%s" % str(key))
			if err_property != null:
				body.free()
				return err_property
	# The collision shape, measured as the visual will sit under the body.
	var warnings: Array = []
	var shape_out: Variant = null
	if collision != "none":
		var shape_name: String = collision
		if shape_name == "auto":
			shape_name = "rectangle" if dimension == 2 else "box"
		var pair: Array = PhysicsData.SHAPES[shape_name]
		var shape_class: String = str(pair[dimension - 2])
		if shape_class.is_empty():
			body.free()
			return Errors.invalid_params("%s is not a %dD shape." % [shape_name, dimension])
		var measured: Variant = PhysicsData.measure(root, body, node, dimension, visual_transform, visual_path)
		if measured is Errors.McpError:
			var measure_error: Errors.McpError = measured
			warnings.append("no shape could be fitted: %s" % measure_error.message)
			measured = null
		var shape_warnings: Array = []
		var built: Variant = _build_shape({}, shape_name, shape_class, dimension, measured, shape_warnings)
		if built is Errors.McpError:
			body.free()
			return built
		warnings.append_array(shape_warnings)
		var made_shape: Dictionary = built
		var shape_node: Node = _new_shape_node(made_shape)
		shape_node.name = str(made_shape["node_class"])
		body.add_child(shape_node)
		var described: Dictionary = {"path": (old_path + "/" + str(shape_node.name)) if old_path != "." else str(shape_node.name)}
		if shape_node is CollisionPolygon2D:
			var polygon_node: CollisionPolygon2D = shape_node
			described["shape"] = {"class": "CollisionPolygon2D", "points": VariantCodec.encode(polygon_node.polygon)}
		else:
			var shape_resource: Resource = shape_node.get("shape")
			described["shape"] = PhysicsData.describe_shape(shape_resource)
		if made_shape.get("default_size", false) == true:
			described["default_size"] = true
		if measured is Dictionary:
			var measure: Dictionary = measured
			described["fitted_to"] = {"path": visual_path, "class": measure["class"], "size": VariantCodec.encode(measure["size"])}
		shape_out = described
	var wrapper: Wrapper = Wrapper.new()
	wrapper.root = root
	wrapper.parent = node.get_parent()
	wrapper.index = node.get_index()
	wrapper.visual = node
	wrapper.body = body
	wrapper.old_name = node.name
	wrapper.new_name = StringName(visual_name)
	wrapper.old_transform = old_transform
	wrapper.visual_transform = visual_transform
	var group_names: Array = []
	for group: StringName in node.get_groups():
		if node.is_in_group(group) and SceneAccess.saved_groups(root, node).has(str(group)):
			wrapper.groups.append(group)
			group_names.append(str(group))
	wrapper.unique = node.unique_name_in_owner
	var step: Undo.Step = Undo.begin("Wrap %s in %s" % [str(node.name), new_class], root)
	step.manager.add_do_method(wrapper, "wrap")
	step.manager.add_undo_method(wrapper, "unwrap")
	step.manager.add_do_reference(body)
	var references: Dictionary = _record_wrap_references(step.manager, root, node, body, visual_path)
	var fields: Dictionary = step.commit()
	var connections: int = 0
	for signal_info: Dictionary in node.get_signal_list():
		for connection: Dictionary in node.get_signal_connection_list(str(signal_info["name"])):
			var connection_flags: int = connection["flags"]
			if (connection_flags & Object.CONNECT_PERSIST) != 0:
				connections += 1
	for connection: Dictionary in node.get_incoming_connections():
		var incoming_flags: int = connection["flags"]
		if (incoming_flags & Object.CONNECT_PERSIST) != 0:
			connections += 1
	var script: Script = node.get_script()
	for problem: Variant in _body_warnings(body):
		warnings.append(str(problem))
	var out: Dictionary = {
		"path": SceneAccess.node_path(root, body),
		"class": new_class,
		"converted_from": node.get_class(),
		"wrapped": {
			"visual": SceneAccess.node_path(root, node),
			"class": node.get_class(),
			"kept": {
				"script": _path_or_null(script),
				"metadata": node.get_meta_list().size(),
				"children": node.get_child_count(),
				"connections": connections,
				"transform": VariantCodec.encode(visual_transform),
			},
		},
		"body": {
			"transform": VariantCodec.encode(body.get("transform")),
			"groups": group_names,
			"unique_name": wrapper.unique,
		},
		"collision": shape_out,
		"changes": batch.changes(),
		"updated_references": references["updated"],
		"stale_references": references["stale"],
		"warnings": warnings,
	}
	return _finish(out, fields, flags)


static func _path_or_null(resource: Resource) -> Variant:
	if resource == null:
		return null
	return resource.resource_path


## Records the reference fixes of a wrap (see _wrap). Returns {"updated",
## "stale"} like NodeReferences.record.
static func _record_wrap_references(manager: EditorUndoRedoManager, root: Node, visual: Node, body: Node, visual_path: String) -> Dictionary:
	var updated: Array = []
	var stale: Array = []
	var base: NodePath = visual.get_path()
	var new_base: String = str(base) + "/" + visual_path.get_file()
	# Every node of the visual's subtree and its path after the wrap.
	var all_renames: Dictionary = {}
	var child_renames: Dictionary = {}
	var stack: Array[Node] = [visual]
	while not stack.is_empty():
		var current: Node = stack.pop_back()
		var relative: String = NodeReferences.relative_path(base, current.get_path()) if current != visual else "."
		var moved: NodePath = NodePath(new_base + ("/" + relative if relative != "." else ""))
		all_renames[current] = moved
		if current != visual:
			child_renames[current] = moved
		stack.append_array(current.get_children())
	# NodePaths: held by the subtree, with every move; held elsewhere, only
	# paths to the visual's children follow (paths to the visual now reach the body).
	var nodes: Array[Node] = [root]
	while not nodes.is_empty():
		var holder: Node = nodes.pop_back()
		var label: String = NodeReferences._new_label(root, holder, all_renames)
		NodeReferences._fix_object(manager, holder, holder, all_renames if all_renames.has(holder) else child_renames, false, label, "", updated, stale, 0)
		if holder is AnimationMixer:
			_fix_wrap_tracks(manager, root, holder as AnimationMixer, visual, body, all_renames, label, updated, stale)
		nodes.append_array(holder.get_children())
	return {"updated": updated, "stale": stale}


## Animation tracks of mixer that point into the wrapped visual: tracks of
## its children follow them; tracks of the visual itself follow it when the
## body does not have the property (or it is scale) or for method and blend
## shape tracks.
static func _fix_wrap_tracks(manager: EditorUndoRedoManager, root: Node, mixer: AnimationMixer, visual: Node, body: Node, renames: Dictionary, label: String, updated: Array, stale: Array) -> void:
	if mixer is AnimationTree:
		var tree: AnimationTree = mixer
		if tree.get_node_or_null(tree.anim_player) is AnimationPlayer:
			return
	var anim_root: Node = mixer.get_node_or_null(mixer.root_node)
	if anim_root == null:
		return
	var root_new: NodePath = renames[anim_root] if renames.has(anim_root) else anim_root.get_path()
	for anim_name: StringName in mixer.get_animation_list():
		var anim: Animation = mixer.get_animation(anim_name)
		if anim == null:
			continue
		var read_only: String = NodeReferences._animation_read_only(root, anim)
		for i: int in anim.get_track_count():
			var track_path: NodePath = anim.track_get_path(i)
			var target: Node = anim_root.get_node_or_null(track_path)
			if target == null or not renames.has(target):
				continue
			if target == visual:
				var follows: bool = false
				var track_type: int = anim.track_get_type(i)
				if track_type == Animation.TYPE_METHOD or track_type == Animation.TYPE_BLEND_SHAPE or track_type == Animation.TYPE_SCALE_3D:
					follows = true
				elif track_path.get_subname_count() > 0:
					var property: String = str(track_path.get_subname(0))
					follows = property == "scale" or not PhysicsData.has_property(body, property)
				if not follows:
					continue
			var property_label: String = "animation %s, track %d" % [str(anim_name), i]
			if anim.track_is_imported(i) or not read_only.is_empty():
				stale.append({"node": label, "property": property_label, "reason": read_only if not read_only.is_empty() else "the track is imported"})
				continue
			var target_new: NodePath = renames[target]
			var new_text: String = NodeReferences.relative_path(root_new, target_new)
			if track_path.get_subname_count() > 0:
				new_text += ":" + str(track_path.get_concatenated_subnames())
			var new_path: NodePath = NodePath(new_text)
			if new_path == track_path:
				continue
			manager.add_do_method(anim, "track_set_path", i, new_path)
			manager.add_undo_method(anim, "track_set_path", i, track_path)
			updated.append({"node": label, "property": property_label})


## Plans one plain setting on node through the batch (live) or directly
## (new). Returns null or an error.
static func _plan_setting(batch: VisualBatch, node: Node, live: bool, setting: String, value: Variant) -> Errors.McpError:
	match setting:
		"friction", "bounce":
			if not (value is float or value is int):
				return Errors.invalid_params("%s must be a number." % setting)
			var material: Variant = node.get("physics_material_override")
			if material == null:
				var made: PhysicsMaterial = PhysicsMaterial.new()
				made.set(setting, Params.num(value))
				if live:
					batch.assign(node, "physics_material_override", made, "physics_material_override")
				else:
					node.set("physics_material_override", made)
				return null
			return batch.set_value(node, live, "physics_material_override:%s" % setting, value, "physics_material_override:%s" % setting, setting)
		"continuous_cd":
			var raw: Variant = value
			if node is RigidBody2D:
				if raw is bool:
					raw = 1 if raw == true else 0
				elif raw is String and str(raw) in ["disabled", "cast_ray", "cast_shape"]:
					raw = ["disabled", "cast_ray", "cast_shape"].find(str(raw))
			elif not raw is bool:
				return Errors.invalid_params("continuous_cd of a RigidBody3D is true or false.")
			return batch.set_value(node, live, "continuous_cd", raw, "continuous_cd", setting)
		"floor_max_angle_degrees":
			if not (value is float or value is int) or Params.num(value) < 0.0 or Params.num(value) > 180.0:
				return Errors.invalid_params("floor_max_angle_degrees must be a number of degrees from 0 to 180.")
			return batch.set_value(node, live, "floor_max_angle", deg_to_rad(Params.num(value)), "floor_max_angle", setting)
		"platform":
			if not value is Dictionary:
				return Errors.invalid_params("platform must be an object: {\"on_leave\"?: add_velocity | add_upward_velocity | do_nothing, \"floor_layers\"?: [...], \"wall_layers\"?: [...]}.")
			var platform: Dictionary = value
			for key: Variant in platform:
				if not PLATFORM_KEYS.has(str(key)):
					return Errors.invalid_params("platform takes %s; %s is not one of them." % [", ".join(PLATFORM_KEYS), str(key)])
			var kind: String = PhysicsData.physics_kind(node)
			if platform.has("on_leave"):
				var on_leave: Variant = platform["on_leave"]
				var modes: Array = ["add_velocity", "add_upward_velocity", "do_nothing"]
				if not on_leave is String or not modes.has(str(on_leave)):
					return Errors.invalid_params("platform.on_leave must be one of add_velocity, add_upward_velocity, do_nothing.")
				var err_leave: Errors.McpError = batch.set_value(node, live, "platform_on_leave", modes.find(str(on_leave)), "platform_on_leave", "platform.on_leave")
				if err_leave != null:
					return err_leave
			for pair: Array in [["floor_layers", "platform_floor_layers"], ["wall_layers", "platform_wall_layers"]]:
				if platform.has(pair[0]):
					var bits: Variant = LayerNames.apply(platform[pair[0]], Params.whole(node.get(str(pair[1]))), kind, "platform.%s" % str(pair[0]))
					if bits is Errors.McpError:
						return bits
					var err_layers: Errors.McpError = batch.set_value(node, live, str(pair[1]), bits, str(pair[1]), "platform.%s" % str(pair[0]))
					if err_layers != null:
						return err_layers
			return null
	var setting_entry: Array = SETTINGS[setting]
	var property: String = str(setting_entry[0])
	return batch.set_value(node, live, property, value, property, setting)


func _configure(root: Node, node: Node, settings: Array, params: Dictionary, properties: Variant, flags: Dictionary) -> Variant:
	var batch: VisualBatch = VisualBatch.new(root)
	for setting: Variant in settings:
		var err: Errors.McpError = _plan_setting(batch, node, true, str(setting), params[setting])
		if err != null:
			batch.discard()
			return err
	if properties is Dictionary:
		var values: Dictionary = properties
		for key: Variant in values:
			var err_property: Errors.McpError = batch.set_live(node, str(key), values[key], str(key), "properties.%s" % str(key))
			if err_property != null:
				batch.discard()
				return err_property
	var fields: Variant = batch.commit("Set up %s" % str(node.name))
	if fields is Errors.McpError:
		return fields
	var out: Dictionary = {
		"path": SceneAccess.node_path(root, node),
		"class": node.get_class(),
		"changes": batch.changes(),
		"warnings": _body_warnings(node),
	}
	return _finish(out, fields, flags)


static func _body_warnings(node: Node) -> Array:
	var out: Array = []
	for problem: Variant in PhysicsData.node_problems(node):
		out.append(str(problem))
	if (node is Area2D or node is Area3D):
		for key: String in ["linear_damp", "angular_damp"]:
			var override_name: String = key + "_space_override"
			if Params.whole(node.get(override_name)) == 0 and not is_equal_approx(Params.num(node.get(key)), 0.1):
				out.append("%s of an area only applies with %s set (it is disabled)" % [key, override_name])
	return out


## Converts node to new_class as one undo step (Swapper), applying the
## settings to the new node first.
func _convert(root: Node, node: Node, new_class: String, settings: Array, params: Dictionary, properties: Variant, flags: Dictionary) -> Variant:
	var made: Object = ClassDB.instantiate(new_class)
	var new_node: Node = made
	var kept: Array = []
	var not_kept: Array = []
	# Stored properties the two classes share (values that differ from the
	# new class's default), the script when it fits, metadata.
	var new_props: Dictionary = {}
	for prop: Dictionary in new_node.get_property_list():
		new_props[str(prop["name"])] = prop
	for prop: Dictionary in node.get_property_list():
		var usage: int = prop["usage"]
		var name: String = str(prop["name"])
		if (usage & PROPERTY_USAGE_STORAGE) == 0 or name in ["script", "scene_file_path"] or name.begins_with("metadata/"):
			continue
		var value: Variant = node.get(name)
		if new_props.has(name):
			var new_prop: Dictionary = new_props[name]
			var new_usage: int = new_prop["usage"]
			if (new_usage & PROPERTY_USAGE_STORAGE) != 0 and new_node.get(name) != value:
				new_node.set(name, value)
				kept.append(name)
		elif value != ClassDB.class_get_property_default_value(node.get_class(), name):
			not_kept.append({"property": name, "value": VariantCodec.encode(value)})
	for meta: StringName in node.get_meta_list():
		new_node.set_meta(meta, node.get_meta(meta))
	var script: Script = node.get_script()
	var script_kept: Variant = null
	if script != null:
		var base: String = str(script.get_instance_base_type())
		if ClassDB.is_parent_class(new_class, base):
			new_node.set_script(script)
			for prop: Dictionary in node.get_property_list():
				var script_usage: int = prop["usage"]
				if (script_usage & PROPERTY_USAGE_SCRIPT_VARIABLE) != 0 and (script_usage & PROPERTY_USAGE_STORAGE) != 0:
					new_node.set(str(prop["name"]), node.get(str(prop["name"])))
			script_kept = true
		else:
			script_kept = false
			not_kept.append({"property": "script", "value": script.resource_path, "reason": "the script extends %s, which %s is not" % [base, new_class]})
	# Outgoing persistent connections move to the new node now (it is not in
	# the scene yet); the old node keeps its own for the undo.
	var connections: int = 0
	var dropped: Array = []
	for signal_info: Dictionary in node.get_signal_list():
		var signal_name: String = str(signal_info["name"])
		for connection: Dictionary in node.get_signal_connection_list(signal_name):
			var connection_flags: int = connection["flags"]
			if (connection_flags & Object.CONNECT_PERSIST) == 0:
				continue
			var callable: Callable = connection["callable"]
			if new_node.has_signal(signal_name):
				new_node.connect(signal_name, callable, connection_flags)
				connections += 1
			else:
				dropped.append({"signal": signal_name, "method": str(callable.get_method()), "reason": "%s has no signal %s" % [new_class, signal_name]})
	var incoming: int = 0
	for connection: Dictionary in node.get_incoming_connections():
		var incoming_flags: int = connection["flags"]
		if (incoming_flags & Object.CONNECT_PERSIST) != 0:
			incoming += 1
	var batch: VisualBatch = VisualBatch.new(root)
	for setting: Variant in settings:
		var err: Errors.McpError = _plan_setting(batch, new_node, false, str(setting), params[setting])
		if err != null:
			new_node.free()
			return err
	if properties is Dictionary:
		var values: Dictionary = properties
		for key: Variant in values:
			var err_property: Errors.McpError = batch.set_new(new_node, str(key), values[key], str(key), "properties.%s" % str(key))
			if err_property != null:
				new_node.free()
				return err_property
	var old_class: String = node.get_class()
	var swapper: Swapper = Swapper.new()
	var step: Undo.Step = Undo.begin("Convert %s to %s" % [str(node.name), new_class], root)
	step.manager.add_do_method(swapper, "swap", node, new_node)
	step.manager.add_undo_method(swapper, "swap", new_node, node)
	step.manager.add_do_reference(new_node)
	step.manager.add_undo_reference(node)
	var fields: Dictionary = step.commit()
	var out: Dictionary = {
		"path": SceneAccess.node_path(root, new_node),
		"class": new_class,
		"converted_from": old_class,
		"changes": batch.changes(),
		"kept": {
			"name": str(new_node.name),
			"children": new_node.get_child_count(),
			"groups": SceneAccess.saved_groups(root, new_node),
			"script": script_kept,
			"properties": kept,
			"connections_from": connections,
			"connections_to": incoming,
		},
		"not_kept": not_kept + dropped,
		"warnings": _body_warnings(new_node),
	}
	return _finish(out, fields, flags)


# --- get_collision_info ----------------------------------------------------------


## Returns {"nodes", "pairs"?, "problems", "scene"} (editor) or the game's
## state with game: true.
## [collision_layer, collision_mask] of a collision object, or of a
## TileMapLayer through its tile set's physics layers.
static func _collision_bits(node: Node) -> Vector2i:
	if node is TileMapLayer:
		var tile_layer: TileMapLayer = node
		var bits: Vector2i = Vector2i.ZERO
		if tile_layer.tile_set != null and tile_layer.collision_enabled:
			for i: int in tile_layer.tile_set.get_physics_layers_count():
				bits.x |= tile_layer.tile_set.get_physics_layer_collision_layer(i)
				bits.y |= tile_layer.tile_set.get_physics_layer_collision_mask(i)
		return bits
	return Vector2i(Params.whole(node.get("collision_layer")), Params.whole(node.get("collision_mask")))


func get_collision_info(params: Dictionary) -> Variant:
	var game: Variant = Params.optional_bool(params, "game", false)
	if game is Errors.McpError:
		return game
	var path_param: Variant = Params.optional_string(params, "path", "")
	if path_param is Errors.McpError:
		return path_param
	if game == true:
		var forwarded: Dictionary = {"instance": params.get("instance")}
		if not str(path_param).is_empty():
			forwarded["path"] = path_param
		return await _game_call("get_collision_state", forwarded)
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
	var objects: Array[Node] = []
	var orphans: Array[Node] = []
	var tile_layers: Array[TileMapLayer] = []
	var stack: Array[Node] = [start]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		if node is TileMapLayer:
			var tile_layer: TileMapLayer = node
			tile_layers.append(tile_layer)
		if node is CollisionObject2D or node is CollisionObject3D or node is RayCast2D or node is RayCast3D or node is ShapeCast2D or node is ShapeCast3D:
			objects.append(node)
		elif PhysicsData.is_shape_node(node):
			var parent: Node = node.get_parent()
			if not (parent is CollisionObject2D or parent is CollisionObject3D):
				orphans.append(node)
		var children: Array[Node] = node.get_children()
		children.reverse()
		for child: Node in children:
			if child.owner != null or child == root:
				stack.append(child)
	var engine_warnings: Dictionary = await EditorUi.nodes_configuration_warnings(objects + orphans)
	var problems: Array = []
	var nodes: Array = []
	for node: Node in objects:
		var label: String = SceneAccess.node_path(root, node)
		var entry: Dictionary = {"path": label, "class": node.get_class()}
		entry.merge(PhysicsData.layers_json(node))
		var shapes: Array = []
		if node is CollisionObject2D or node is CollisionObject3D:
			for shape_node: Node in PhysicsData.shape_children(node):
				var described: Dictionary = PhysicsData.describe_shape_node(root, shape_node)
				shapes.append(described)
				for problem: Variant in PhysicsData.node_problems(shape_node):
					problems.append({"path": described["path"], "problem": str(problem)})
		elif node.get("shape") != null:
			var own_shape: Resource = node.get("shape")
			shapes.append({"path": label, "class": node.get_class(), "shape": PhysicsData.describe_shape(own_shape), "disabled": node.get("enabled") != true})
		entry["shapes"] = shapes
		entry["warnings"] = engine_warnings.get(node, null)
		for problem: Variant in PhysicsData.node_problems(node):
			problems.append({"path": label, "problem": str(problem)})
		if node is RayCast2D or node is RayCast3D or node is ShapeCast2D or node is ShapeCast3D:
			entry["target_position"] = VariantCodec.encode(node.get("target_position"))
			entry["enabled"] = node.get("enabled")
			if Params.whole(node.get("collision_mask")) == 0:
				problems.append({"path": label, "problem": "collision_mask is empty, so it hits nothing"})
		nodes.append(entry)
	for orphan: Node in orphans:
		var orphan_label: String = SceneAccess.node_path(root, orphan)
		for problem: Variant in PhysicsData.node_problems(orphan):
			problems.append({"path": orphan_label, "problem": str(problem)})
	var tile_entries: Array = []
	for tile_layer: TileMapLayer in tile_layers:
		var tile_entry: Dictionary = TilemapData.collision_json(root, tile_layer)
		for problem: Variant in tile_entry["problems"]:
			problems.append({"path": tile_entry["path"], "problem": str(problem)})
		tile_entries.append(tile_entry)
	var out: Dictionary = {"scene": SceneAccess.path_or_null(root), "nodes": nodes, "problems": problems}
	if not tile_entries.is_empty():
		out["tile_layers"] = tile_entries
	var colliders: Array[Node] = []
	for node: Node in objects:
		if node is CollisionObject2D or node is CollisionObject3D:
			colliders.append(node)
	colliders.append_array(tile_layers)
	if colliders.size() > 1:
		var pairs: Array = []
		for i: int in colliders.size():
			for j: int in range(i + 1, colliders.size()):
				var a: Node = colliders[i]
				var b: Node = colliders[j]
				if PhysicsData.dimension_of(a) != PhysicsData.dimension_of(b) or (a is TileMapLayer and b is TileMapLayer):
					continue
				var a_bits: Vector2i = _collision_bits(a)
				var b_bits: Vector2i = _collision_bits(b)
				var a_detects: bool = (a_bits.y & b_bits.x) != 0
				var b_detects: bool = (b_bits.y & a_bits.x) != 0
				if a_detects or b_detects:
					pairs.append({"a": SceneAccess.node_path(root, a), "b": SceneAccess.node_path(root, b), "a_detects_b": a_detects, "b_detects_a": b_detects})
				if pairs.size() >= MAX_PAIRS:
					break
			if pairs.size() >= MAX_PAIRS:
				out["pairs_truncated"] = true
				break
		out["pairs"] = pairs
	return _finish(out, {}, info["flags"])
