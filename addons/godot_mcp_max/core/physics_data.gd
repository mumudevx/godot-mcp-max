@tool
extends RefCounted
## Shapes, bodies and their problems for the physics tools.
##
## Shapes (Godot 4.7.2). A CollisionShape2D takes a Shape2D
## (RectangleShape2D, CircleShape2D, CapsuleShape2D, SegmentShape2D,
## WorldBoundaryShape2D, SeparationRayShape2D; the polygon shapes are meant
## for CollisionPolygon2D, whose build_mode solids decomposes any simple
## polygon into convex parts and segments makes a concave outline; the engine
## warns about polygon shapes edited through a CollisionShape2D). A
## CollisionShape3D takes a Shape3D (BoxShape3D, SphereShape3D,
## CapsuleShape3D, CylinderShape3D, ConvexPolygonShape3D,
## ConcavePolygonShape3D, WorldBoundaryShape3D, SeparationRayShape3D,
## HeightMapShape3D). Shapes must be direct children of a CollisionObject2D
## or CollisionObject3D (bodies, areas).
##
## Concave shapes (ConcavePolygonShape3D, WorldBoundaryShape3D) only work on
## static bodies: the engine warns when they are on a RigidBody3D that is not
## frozen in static mode, and a CharacterBody cannot rest a concave shape of
## its own on the world correctly. Non-uniform scale on a CollisionShape3D or
## a body is warned about; the tools put the scale of a measured visual into
## the shape's sizes instead and leave the shape node unscaled.
##
## Sizes are measured from a visual in the body's space: the visual's local
## bounds (Sprite2D.get_rect() with region, frames, centered and offset;
## AnimatedSprite2D's current frame; Polygon2D points with offset;
## MeshInstance2D's mesh; a Control's rect; VisualInstance3D.get_aabb() of a
## MeshInstance3D, CSG shape, Sprite3D or MultiMeshInstance3D), carried
## through the visual's transform relative to the body. The shape node gets
## the translation and rotation, the sizes get the scale.
##
## A shape made by the tools is unique to its node. Sharing one shape
## resource between nodes (or saving it as a file) is right when many nodes
## must change together; editing a shared shape changes every user.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const SceneAccess := preload("res://addons/godot_mcp_max/core/scene_access.gd")
const VariantCodec := preload("res://addons/godot_mcp_max/core/variant_codec.gd")
const LayerNames := preload("res://addons/godot_mcp_max/core/layer_names.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")

## Friendly shape name: [2D class, 3D class]; "" where the dimension has none.
## CollisionPolygon2D stands for the 2D polygon shapes.
const SHAPES: Dictionary = {
	"rectangle": ["RectangleShape2D", "BoxShape3D"],
	"box": ["RectangleShape2D", "BoxShape3D"],
	"circle": ["CircleShape2D", "SphereShape3D"],
	"sphere": ["CircleShape2D", "SphereShape3D"],
	"capsule": ["CapsuleShape2D", "CapsuleShape3D"],
	"cylinder": ["", "CylinderShape3D"],
	"polygon": ["CollisionPolygon2D", "ConvexPolygonShape3D"],
	"convex": ["CollisionPolygon2D", "ConvexPolygonShape3D"],
	"concave": ["CollisionPolygon2D", "ConcavePolygonShape3D"],
	"trimesh": ["CollisionPolygon2D", "ConcavePolygonShape3D"],
	"segment": ["SegmentShape2D", ""],
	"world_boundary": ["WorldBoundaryShape2D", "WorldBoundaryShape3D"],
	"separation_ray": ["SeparationRayShape2D", "SeparationRayShape3D"],
}
## Engine default sizes (Godot 4.7.2), used when there is nothing to measure.
const DEFAULT_2D: Dictionary = {"size": Vector2(20, 20), "radius": 10.0, "height": 30.0}
const DEFAULT_3D: Dictionary = {"size": Vector3(1, 1, 1), "radius": 0.5, "height": 2.0}
const SHAPE_NODES_2D: PackedStringArray = ["CollisionShape2D", "CollisionPolygon2D"]
const SHAPE_NODES_3D: PackedStringArray = ["CollisionShape3D", "CollisionPolygon3D"]
## Depth of the box fitted to a flat visual, as a fraction of its largest
## side.
const FLAT_DEPTH: float = 0.02


## 2 for a 2D node (CanvasItem), 3 for a 3D one (Node3D), 0 for neither.
static func dimension_of(node: Node) -> int:
	if node is CanvasItem:
		return 2
	if node is Node3D:
		return 3
	return 0


static func is_shape_node(node: Node) -> bool:
	return node is CollisionShape2D or node is CollisionPolygon2D or node is CollisionShape3D or node is CollisionPolygon3D


## The shape children (CollisionShape*/CollisionPolygon*) of a node.
static func shape_children(node: Node) -> Array[Node]:
	var out: Array[Node] = []
	for child: Node in node.get_children():
		if is_shape_node(child):
			out.append(child)
	return out


## The layer-name kind of a node's physics layers.
static func physics_kind(node: Node) -> String:
	return "3d_physics" if dimension_of(node) == 3 or node is GridMap else "2d_physics"


static func has_property(object: Object, name: String) -> bool:
	for info: Dictionary in object.get_property_list():
		if str(info["name"]) == name:
			return true
	return false


# --- describing shapes -------------------------------------------------------------


## {"class", <sizes>} of a shape resource (null for none).
static func describe_shape(shape: Resource) -> Variant:
	if shape == null:
		return null
	var out: Dictionary = {"class": shape.get_class()}
	if shape is RectangleShape2D:
		out["size"] = VariantCodec.encode((shape as RectangleShape2D).size)
	elif shape is CircleShape2D:
		out["radius"] = (shape as CircleShape2D).radius
	elif shape is CapsuleShape2D:
		var capsule: CapsuleShape2D = shape
		out["radius"] = capsule.radius
		out["height"] = capsule.height
	elif shape is SegmentShape2D:
		var segment: SegmentShape2D = shape
		out["a"] = VariantCodec.encode(segment.a)
		out["b"] = VariantCodec.encode(segment.b)
	elif shape is WorldBoundaryShape2D:
		var boundary: WorldBoundaryShape2D = shape
		out["normal"] = VariantCodec.encode(boundary.normal)
		out["distance"] = boundary.distance
	elif shape is SeparationRayShape2D:
		out["length"] = (shape as SeparationRayShape2D).length
	elif shape is ConvexPolygonShape2D:
		out["points"] = (shape as ConvexPolygonShape2D).points.size()
	elif shape is ConcavePolygonShape2D:
		out["segments"] = (shape as ConcavePolygonShape2D).segments.size() >> 1
	elif shape is BoxShape3D:
		out["size"] = VariantCodec.encode((shape as BoxShape3D).size)
	elif shape is SphereShape3D:
		out["radius"] = (shape as SphereShape3D).radius
	elif shape is CapsuleShape3D:
		var capsule3: CapsuleShape3D = shape
		out["radius"] = capsule3.radius
		out["height"] = capsule3.height
	elif shape is CylinderShape3D:
		var cylinder: CylinderShape3D = shape
		out["radius"] = cylinder.radius
		out["height"] = cylinder.height
	elif shape is WorldBoundaryShape3D:
		out["plane"] = VariantCodec.encode((shape as WorldBoundaryShape3D).plane)
	elif shape is SeparationRayShape3D:
		out["length"] = (shape as SeparationRayShape3D).length
	elif shape is ConvexPolygonShape3D:
		out["points"] = (shape as ConvexPolygonShape3D).points.size()
	elif shape is ConcavePolygonShape3D:
		var concave: ConcavePolygonShape3D = shape
		out["faces"] = floori(concave.get_faces().size() / 3.0)
		out["backface_collision"] = concave.backface_collision
	elif shape is HeightMapShape3D:
		var height_map: HeightMapShape3D = shape
		out["map_width"] = height_map.map_width
		out["map_depth"] = height_map.map_depth
	if shape is Shape3D:
		out["margin"] = (shape as Shape3D).margin
	if not shape.resource_path.is_empty() and not shape.resource_path.contains("::"):
		out["file"] = shape.resource_path
	return out


## {"path", "class", "shape", "disabled", "position", ...} of a shape node.
static func describe_shape_node(root: Node, node: Node) -> Dictionary:
	var out: Dictionary = {"path": SceneAccess.node_path(root, node), "class": node.get_class()}
	if node is CollisionShape2D:
		var shape_2d: CollisionShape2D = node
		out["shape"] = describe_shape(shape_2d.shape)
		out["disabled"] = shape_2d.disabled
		out["one_way"] = shape_2d.one_way_collision
		out["position"] = VariantCodec.encode(shape_2d.position)
	elif node is CollisionPolygon2D:
		var polygon_2d: CollisionPolygon2D = node
		out["shape"] = {
			"class": "CollisionPolygon2D",
			"build_mode": "segments" if polygon_2d.build_mode == CollisionPolygon2D.BUILD_SEGMENTS else "solids",
			"points": polygon_2d.polygon.size(),
			"bounds": VariantCodec.encode(polygon_rect(polygon_2d.polygon)),
		}
		out["disabled"] = polygon_2d.disabled
		out["one_way"] = polygon_2d.one_way_collision
		out["position"] = VariantCodec.encode(polygon_2d.position)
	elif node is CollisionShape3D:
		var shape_3d: CollisionShape3D = node
		out["shape"] = describe_shape(shape_3d.shape)
		out["disabled"] = shape_3d.disabled
		out["position"] = VariantCodec.encode(shape_3d.position)
	elif node is CollisionPolygon3D:
		var polygon_3d: CollisionPolygon3D = node
		out["shape"] = {"class": "CollisionPolygon3D", "points": polygon_3d.polygon.size(), "depth": polygon_3d.depth, "margin": polygon_3d.margin}
		out["disabled"] = polygon_3d.disabled
		out["position"] = VariantCodec.encode(polygon_3d.position)
	return out


static func polygon_rect(points: PackedVector2Array) -> Rect2:
	if points.is_empty():
		return Rect2()
	var rect: Rect2 = Rect2(points[0], Vector2.ZERO)
	for point: Vector2 in points:
		rect = rect.expand(point)
	return rect


## True when a shape node has no usable shape: none set, or a zero size.
static func shape_problem(node: Node) -> String:
	var shape: Resource = null
	if node is CollisionShape2D:
		shape = (node as CollisionShape2D).shape
	elif node is CollisionShape3D:
		shape = (node as CollisionShape3D).shape
	elif node is CollisionPolygon2D:
		return "the polygon has fewer than 3 points" if (node as CollisionPolygon2D).polygon.size() < 3 else ""
	elif node is CollisionPolygon3D:
		return "the polygon has fewer than 3 points" if (node as CollisionPolygon3D).polygon.size() < 3 else ""
	if shape == null:
		return "no shape resource is set"
	if shape is RectangleShape2D:
		var size_2d: Vector2 = (shape as RectangleShape2D).size
		if size_2d.x <= 0.0 or size_2d.y <= 0.0:
			return "the rectangle has a zero size"
	elif shape is BoxShape3D:
		var size_3d: Vector3 = (shape as BoxShape3D).size
		if size_3d.x <= 0.0 or size_3d.y <= 0.0 or size_3d.z <= 0.0:
			return "the box has a zero size"
	elif shape is CircleShape2D and (shape as CircleShape2D).radius <= 0.0:
		return "the circle has a zero radius"
	elif shape is SphereShape3D and (shape as SphereShape3D).radius <= 0.0:
		return "the sphere has a zero radius"
	elif shape is CapsuleShape2D and (shape as CapsuleShape2D).radius <= 0.0:
		return "the capsule has a zero radius"
	elif shape is CapsuleShape3D and (shape as CapsuleShape3D).radius <= 0.0:
		return "the capsule has a zero radius"
	elif shape is CylinderShape3D and ((shape as CylinderShape3D).radius <= 0.0 or (shape as CylinderShape3D).height <= 0.0):
		return "the cylinder has a zero size"
	elif shape is ConvexPolygonShape3D and (shape as ConvexPolygonShape3D).points.size() < 4:
		return "the convex shape has fewer than 4 points"
	elif shape is ConcavePolygonShape3D and (shape as ConcavePolygonShape3D).get_faces().is_empty():
		return "the concave shape has no faces"
	return ""


static func is_concave(shape: Resource) -> bool:
	return shape is ConcavePolygonShape3D or shape is WorldBoundaryShape3D or shape is ConcavePolygonShape2D or shape is WorldBoundaryShape2D


static func node_shape(node: Node) -> Resource:
	if node is CollisionShape2D:
		return (node as CollisionShape2D).shape
	if node is CollisionShape3D:
		return (node as CollisionShape3D).shape
	return null


## True for a body that moves on its own (a rigid body that is not frozen
## static, a character body).
static func moves(body: Node) -> bool:
	if body is RigidBody2D:
		var rigid_2d: RigidBody2D = body
		return not (rigid_2d.freeze and rigid_2d.freeze_mode == RigidBody2D.FREEZE_MODE_STATIC)
	if body is RigidBody3D:
		var rigid_3d: RigidBody3D = body
		return not (rigid_3d.freeze and rigid_3d.freeze_mode == RigidBody3D.FREEZE_MODE_STATIC)
	return body is CharacterBody2D or body is CharacterBody3D


static func is_uniform(scale: Vector3) -> bool:
	return is_equal_approx(absf(scale.x), absf(scale.y)) and is_equal_approx(absf(scale.y), absf(scale.z))


## The problems of one collision object or shape node, as text: what the
## engine warns about and what keeps it from colliding.
static func node_problems(node: Node) -> Array:
	var out: Array = []
	if node is CollisionObject2D or node is CollisionObject3D:
		var shapes: Array[Node] = shape_children(node)
		var enabled: int = 0
		for shape_node: Node in shapes:
			if shape_node.get("disabled") != true:
				enabled += 1
		if shapes.is_empty():
			out.append("it has no collision shape child, so it collides with nothing")
		elif enabled == 0:
			out.append("every collision shape child is disabled")
		var layer: int = Params.whole(node.get("collision_layer"))
		var mask: int = Params.whole(node.get("collision_mask"))
		if layer == 0 and mask == 0:
			out.append("collision_layer and collision_mask are both empty, so it neither detects nor is detected")
		elif mask == 0 and (node is Area2D or node is Area3D or node is CharacterBody2D or node is CharacterBody3D or node is RigidBody2D or node is RigidBody3D):
			out.append("collision_mask is empty, so it detects nothing")
		if node is RigidBody3D and not is_uniform((node as Node3D).scale):
			out.append("a RigidBody3D with a non-uniform scale does not collide correctly; scale the shapes instead")
		for shape_node: Node in shapes:
			var shape: Resource = node_shape(shape_node)
			if shape != null and is_concave(shape) and moves(node):
				out.append("%s has a %s, which only works on static bodies; use a convex shape on a moving body" % [str(shape_node.name), shape.get_class()])
			if shape_node is CollisionShape2D and (node is Area2D) and (shape_node as CollisionShape2D).one_way_collision:
				out.append("%s is one-way, which has no effect under an Area2D" % str(shape_node.name))
	elif is_shape_node(node):
		var parent: Node = node.get_parent()
		if parent == null or not (parent is CollisionObject2D or parent is CollisionObject3D):
			out.append("it is not a direct child of a body or area, so it does nothing")
		var problem: String = shape_problem(node)
		if not problem.is_empty():
			out.append(problem)
		if node is CollisionShape3D and not is_uniform((node as Node3D).scale):
			out.append("the shape node has a non-uniform scale; put the size in the shape instead")
		var shape_resource: Resource = node_shape(node)
		if shape_resource != null and (shape_resource is ConvexPolygonShape2D or shape_resource is ConcavePolygonShape2D):
			out.append("polygon shapes in a CollisionShape2D are meant for CollisionPolygon2D")
	return out


# --- measuring visuals -------------------------------------------------------------


static func is_visual(node: Node, dimension: int) -> bool:
	if dimension == 2:
		return node is Sprite2D or node is AnimatedSprite2D or node is Polygon2D or node is MeshInstance2D or node is TextureRect or node is ColorRect or node is Panel
	if node is CSGShape3D:
		return not (node.get_parent() is CSGShape3D)
	return node is MeshInstance3D or node is SpriteBase3D or node is MultiMeshInstance3D


## The visual a shape of body is measured from by default: the first visual
## child of body (or of its first child that is not a shape), else body's
## parent when that is a visual, else the first visual sibling. null when
## there is none.
static func default_visual(body: Node, dimension: int) -> Node:
	for child: Node in body.get_children():
		if is_visual(child, dimension):
			return child
	var parent: Node = body.get_parent()
	if parent != null and is_visual(parent, dimension):
		return parent
	if parent != null:
		for sibling: Node in parent.get_children():
			if sibling != body and is_visual(sibling, dimension):
				return sibling
	return null


## The local bounds of a 2D visual (Rect2) or null when it has none.
static func local_rect(node: Node) -> Variant:
	if node is Sprite2D:
		var sprite: Sprite2D = node
		if sprite.texture == null:
			return null
		return sprite.get_rect()
	if node is AnimatedSprite2D:
		var animated: AnimatedSprite2D = node
		if animated.sprite_frames == null or not animated.sprite_frames.has_animation(animated.animation):
			return null
		var texture: Texture2D = animated.sprite_frames.get_frame_texture(animated.animation, animated.frame)
		if texture == null:
			return null
		var size: Vector2 = texture.get_size()
		var origin: Vector2 = animated.offset - (size / 2.0 if animated.centered else Vector2.ZERO)
		return Rect2(origin, size)
	if node is Polygon2D:
		var polygon: Polygon2D = node
		if polygon.polygon.size() < 3:
			return null
		var rect: Rect2 = polygon_rect(polygon.polygon)
		rect.position += polygon.offset
		return rect
	if node is MeshInstance2D:
		var mesh_2d: MeshInstance2D = node
		if mesh_2d.mesh == null:
			return null
		var box: AABB = mesh_2d.mesh.get_aabb()
		return Rect2(Vector2(box.position.x, box.position.y), Vector2(box.size.x, box.size.y))
	if node is Control:
		var control: Control = node
		return Rect2(Vector2.ZERO, control.size)
	return null


## Points of a 2D visual's outline in its local space (Polygon2D points, or
## the four corners of the bounds).
static func local_outline(node: Node, rect: Rect2) -> PackedVector2Array:
	if node is Polygon2D:
		var polygon: Polygon2D = node
		var out: PackedVector2Array = PackedVector2Array()
		for point: Vector2 in polygon.polygon:
			out.append(point + polygon.offset)
		return out
	return PackedVector2Array([rect.position, Vector2(rect.end.x, rect.position.y), rect.end, Vector2(rect.position.x, rect.end.y)])


## The mesh of a 3D visual (for convex and concave shapes), or null.
static func visual_mesh(node: Node) -> Mesh:
	if node is MeshInstance3D:
		return (node as MeshInstance3D).mesh
	if node is CSGShape3D:
		var csg: CSGShape3D = node
		if csg.has_method("bake_static_mesh"):
			var baked: Variant = csg.call("bake_static_mesh")
			if baked is Mesh:
				return baked
		var meshes: Array = csg.get_meshes()
		if meshes.size() >= 2 and meshes[1] is Mesh:
			return meshes[1]
	return null


## The transform of node relative to body (from body's space to node's).
static func relative_2d(body: Node, node: Node) -> Transform2D:
	var body_item: CanvasItem = body
	var item: CanvasItem = node
	return body_item.get_global_transform().affine_inverse() * item.get_global_transform()


static func relative_3d(body: Node, node: Node) -> Transform3D:
	var body_3d: Node3D = body
	var node_3d: Node3D = node
	return body_3d.global_transform.affine_inverse() * node_3d.global_transform


## Measures visual for a shape under body. Returns {"from", "class",
## "center", "rotation", "size"} (2D: Vector2s and radians; 3D: Vector3s and
## a Basis), plus "points" (2D outline in body space) or "mesh" and
## "transform" (3D), or an error. relative (a Transform2D or Transform3D),
## when given, is the visual's transform in body space instead of the one
## read from the tree (for a body that is not in the scene yet), and label
## the visual's path to report.
static func measure(root: Node, body: Node, visual: Node, dimension: int, relative: Variant = null, label_override: String = "") -> Variant:
	var label: String = SceneAccess.node_path(root, visual) if label_override.is_empty() else label_override
	if dimension_of(visual) != dimension:
		return Errors.invalid_params(
			"fit_to %s is a %dD node (%s) and the body is %dD; a shape is measured from a visual of its own dimension." % [label, dimension_of(visual), visual.get_class(), dimension],
			"Pass a %s visual as fit_to." % ("Sprite2D, Polygon2D or other 2D" if dimension == 2 else "MeshInstance3D, CSG or other 3D"),
			{"fit_to": label}
		)
	if dimension == 2:
		var rect_value: Variant = local_rect(visual)
		if rect_value == null:
			return Errors.invalid_params(
				"%s (%s) has nothing to measure: no texture, mesh, polygon or size." % [label, visual.get_class()],
				"Give it a texture or polygon first, or pass the size yourself (size, radius, points).",
				{"fit_to": label}
			)
		var rect: Rect2 = rect_value
		var rel: Transform2D = relative if relative is Transform2D else relative_2d(body, visual)
		var scale: Vector2 = rel.get_scale().abs()
		var outline: PackedVector2Array = PackedVector2Array()
		for point: Vector2 in local_outline(visual, rect):
			outline.append(rel * point)
		return {
			"from": label, "class": visual.get_class(),
			"center": rel * rect.get_center(), "rotation": rel.get_rotation(),
			"size": rect.size * scale, "points": outline,
		}
	var box: AABB = local_aabb(visual)
	if box.size == Vector3.ZERO:
		return Errors.invalid_params(
			"%s (%s) has nothing to measure: its bounds are empty." % [label, visual.get_class()],
			"Give it a mesh first, or pass the size yourself (size, radius, height).",
			{"fit_to": label}
		)
	# A flat visual (a Sprite3D, a plane) gets a thin box instead of a zero
	# size, which the physics engine cannot use.
	var thin: float = maxf(maxf(box.size.x, box.size.y), box.size.z) * FLAT_DEPTH
	for axis: int in 3:
		if is_zero_approx(box.size[axis]):
			box.position[axis] -= thin / 2.0
			box.size[axis] = thin
	var rel_3d: Transform3D = relative if relative is Transform3D else relative_3d(body, visual)
	return {
		"from": label, "class": visual.get_class(),
		"center": rel_3d * box.get_center(), "rotation": rel_3d.basis.orthonormalized(),
		"size": box.size * rel_3d.basis.get_scale().abs(),
		"mesh": visual_mesh(visual), "transform": rel_3d,
	}


## The local bounds of a 3D visual. A MultiMeshInstance3D is measured from
## its instances (its own AABB is not ready before it is drawn).
static func local_aabb(visual: Node) -> AABB:
	if visual is MultiMeshInstance3D:
		var multimesh: MultiMesh = (visual as MultiMeshInstance3D).multimesh
		if multimesh == null or multimesh.mesh == null or multimesh.transform_format != MultiMesh.TRANSFORM_3D:
			return AABB()
		var mesh_box: AABB = multimesh.mesh.get_aabb()
		var count: int = multimesh.instance_count if multimesh.visible_instance_count < 0 else mini(multimesh.visible_instance_count, multimesh.instance_count)
		# The instance transforms are read from the stored buffer (12 floats
		# per instance: three rows of basis and origin, then 4 per colour and
		# custom data when used); get_instance_transform() returns identity
		# with the headless rendering server.
		var buffer: PackedFloat32Array = multimesh.buffer
		var stride: int = 12 + (4 if multimesh.use_colors else 0) + (4 if multimesh.use_custom_data else 0)
		var out: AABB = AABB()
		for i: int in count:
			var transform: Transform3D = multimesh.get_instance_transform(i)
			var at: int = i * stride
			if buffer.size() >= at + 12:
				transform = Transform3D(
					Vector3(buffer[at], buffer[at + 4], buffer[at + 8]),
					Vector3(buffer[at + 1], buffer[at + 5], buffer[at + 9]),
					Vector3(buffer[at + 2], buffer[at + 6], buffer[at + 10]),
					Vector3(buffer[at + 3], buffer[at + 7], buffer[at + 11])
				)
			var placed: AABB = transform * mesh_box
			out = placed if i == 0 else out.merge(placed)
		return out
	if visual is VisualInstance3D:
		return (visual as VisualInstance3D).get_aabb()
	return AABB()


static func vector_text(value: Variant) -> Variant:
	return VariantCodec.encode(value)


## The layer-name kinds and the properties a node has: {"layer": bool,
## "mask": bool, "kind": String}.
static func layer_support(node: Node) -> Dictionary:
	return {
		"layer": has_property(node, "collision_layer"),
		"mask": has_property(node, "collision_mask"),
		"kind": physics_kind(node),
	}


## {"layer", "layer_names", "mask", "mask_names"} of a node (numbers and
## names; absent properties are left out).
static func layers_json(node: Node) -> Dictionary:
	var out: Dictionary = {}
	var kind: String = physics_kind(node)
	if has_property(node, "collision_layer"):
		var layer: int = Params.whole(node.get("collision_layer"))
		out["layer"] = LayerNames.numbers(layer)
		out["layer_names"] = LayerNames.names(layer, kind)
	if has_property(node, "collision_mask"):
		var mask: int = Params.whole(node.get("collision_mask"))
		out["mask"] = LayerNames.numbers(mask)
		out["mask_names"] = LayerNames.names(mask, kind)
	return out
