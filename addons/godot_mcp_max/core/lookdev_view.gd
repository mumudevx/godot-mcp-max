@tool
extends RefCounted
## Views of the look-dev capture tools: named views and {yaw, pitch,
## distance} objects, the bounds they frame, and the camera each one gives.
##
## Angles are in degrees around the framed point. yaw 0 looks at the front
## of the target (the camera sits on +Z and looks towards -Z, like the
## editor's Front view), yaw 90 at its right side (camera on +X); pitch is
## the camera's height angle, positive above the target, 90 straight above.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")

const NAMED: Dictionary[String, Vector2] = {
	"front": Vector2(0.0, 0.0),
	"right": Vector2(90.0, 0.0),
	"back": Vector2(180.0, 0.0),
	"left": Vector2(-90.0, 0.0),
	"top": Vector2(0.0, 90.0),
	"bottom": Vector2(0.0, -90.0),
	"three_quarter": Vector2(45.0, 30.0),
	"three_quarter_back": Vector2(-135.0, 30.0),
}
const DEFAULT_VIEWS: PackedStringArray = ["front", "right", "top", "three_quarter"]
const MAX_VIEWS: int = 16
## Field of view of the capture camera (vertical, degrees).
const FOV: float = 40.0
## Room around the bounds: 1 frames them edge to edge.
const MARGIN: float = 1.08
const MIN_RADIUS: float = 0.05
## A camera within this many degrees of straight up or down uses -Z as up.
const POLE_DEGREES: float = 89.0
const FAR: float = 4000.0


## Parses views (an array of names and {yaw, pitch, distance?, name?}
## objects). Returns [{"name", "yaw", "pitch", "distance" (null: fit)}] or
## an error.
static func parse_views(raw: Variant, key: String = "views") -> Variant:
	var list: Array = []
	if raw == null:
		for name: String in DEFAULT_VIEWS:
			list.append(name)
	elif raw is Array:
		list = raw
	else:
		return Errors.invalid_params("%s must be an array of view names or {yaw, pitch, distance?} objects." % key)
	if list.is_empty() or list.size() > MAX_VIEWS:
		return Errors.invalid_params("%s must hold 1 to %d views; got %d." % [key, MAX_VIEWS, list.size()])
	var out: Array = []
	for i: int in list.size():
		var parsed: Variant = parse_view(list[i], "%s[%d]" % [key, i])
		if parsed is Errors.McpError:
			return parsed
		out.append(parsed)
	return out


## One view: a name or {yaw, pitch?, distance?, name?}.
static func parse_view(item: Variant, key: String) -> Variant:
	if item is String:
		var name: String = item
		if not NAMED.has(name):
			return Errors.invalid_params(
				"%s: unknown view %s. Named views: %s; or pass {\"yaw\": 30, \"pitch\": 15}." % [key, name, ", ".join(NAMED.keys())],
				"",
				{"views": NAMED.keys()}
			)
		var angles: Vector2 = NAMED[name]
		return {"name": name, "yaw": angles.x, "pitch": angles.y, "distance": null}
	if not item is Dictionary:
		return Errors.invalid_params("%s must be a view name or an object {yaw, pitch, distance?}." % key)
	var view: Dictionary = item
	for field: Variant in view:
		if not ["yaw", "pitch", "distance", "name"].has(str(field)):
			return Errors.invalid_params("%s: unknown field %s; a view object takes yaw, pitch, distance and name." % [key, field])
	var yaw: Variant = view.get("yaw", 0.0)
	var pitch: Variant = view.get("pitch", 0.0)
	if not (yaw is float or yaw is int) or not is_finite(Params.num(yaw)):
		return Errors.invalid_params("%s.yaw must be a number of degrees." % key)
	if not (pitch is float or pitch is int) or Params.num(pitch) < -90.0 or Params.num(pitch) > 90.0:
		return Errors.invalid_params("%s.pitch must be a number of degrees from -90 to 90." % key)
	var distance: Variant = view.get("distance")
	if distance != null and (not (distance is float or distance is int) or Params.num(distance) <= 0.0 or Params.num(distance) > 100000.0):
		return Errors.invalid_params("%s.distance must be a positive number of metres." % key)
	var name_value: Variant = view.get("name")
	if name_value != null and not name_value is String:
		return Errors.invalid_params("%s.name must be a string." % key)
	var yaw_degrees: float = Params.num(yaw)
	var pitch_degrees: float = Params.num(pitch)
	var label: String = str(name_value) if name_value != null else "yaw %s pitch %s" % [_short(yaw_degrees), _short(pitch_degrees)]
	var out: Dictionary = {"name": label, "yaw": yaw_degrees, "pitch": pitch_degrees, "distance": null}
	if distance != null:
		out["distance"] = Params.num(distance)
	return out


static func _short(value: float) -> String:
	if is_equal_approx(value, roundf(value)):
		return str(roundi(value))
	return str(snappedf(value, 0.1))


## A size parameter: [width, height] from 16 to 2048 each. Returns a
## Vector2i or an error.
static func parse_size(raw: Variant, default: Vector2i, key: String = "size") -> Variant:
	if raw == null:
		return default
	if raw is Array:
		var list: Array = raw
		if list.size() == 2 and (list[0] is int or list[0] is float) and (list[1] is int or list[1] is float):
			var width: int = roundi(Params.num(list[0]))
			var height: int = roundi(Params.num(list[1]))
			if width >= 16 and height >= 16 and width <= 2048 and height <= 2048:
				return Vector2i(width, height)
	return Errors.invalid_params("%s must be [width, height] in pixels, each from 16 to 2048." % key)


# --- bounds -------------------------------------------------------------------


## The world bounds of what is at and below node, for framing:
## {"aabb", "center", "radius", "found", "source", "particles"}.
## Meshes and other visible geometry (CSG, sprites, labels, multimeshes)
## come first: "source" is "geometry". Only when there is none do particle
## emitters count, by where their particles can be (the emission shape grown
## by how far a particle travels at its starting speed in its lifetime,
## never more than the visibility AABB): "source" is "emitters". The
## visibility AABB alone is the box the engine culls with and is often far
## larger than the effect. Nothing at all gives the node's position and a
## small radius: "source" "none". "particles" is true when emitters were used.
static func bounds(node: Node) -> Dictionary:
	var geometry_box: AABB = AABB()
	var geometry_found: bool = false
	var emitter_box: AABB = AABB()
	var emitter_found: bool = false
	var stack: Array[Node] = [node]
	while not stack.is_empty():
		var current: Node = stack.pop_back()
		if current is Node3D and not (current as Node3D).visible:
			continue
		if current is GPUParticles3D or current is CPUParticles3D:
			var reach: AABB = emitter_aabb(current as GeometryInstance3D)
			var world_reach: AABB = (current as Node3D).global_transform * reach
			emitter_box = world_reach if not emitter_found else emitter_box.merge(world_reach)
			emitter_found = true
		elif current is GeometryInstance3D:
			var geometry: GeometryInstance3D = current
			var local: AABB = geometry.get_aabb()
			if local.size != Vector3.ZERO or local.position != Vector3.ZERO:
				var world: AABB = geometry.global_transform * local
				geometry_box = world if not geometry_found else geometry_box.merge(world)
				geometry_found = true
		stack.append_array(current.get_children())
	if geometry_found:
		return {"aabb": geometry_box, "center": geometry_box.get_center(), "radius": maxf(geometry_box.size.length() / 2.0, MIN_RADIUS), "found": true, "source": "geometry", "particles": false}
	if emitter_found:
		return {"aabb": emitter_box, "center": emitter_box.get_center(), "radius": maxf(emitter_box.size.length() / 2.0, MIN_RADIUS), "found": true, "source": "emitters", "particles": true}
	var position: Vector3 = (node as Node3D).global_position if node is Node3D else Vector3.ZERO
	return {"aabb": AABB(position, Vector3.ZERO), "center": position, "radius": 1.0, "found": false, "source": "none", "particles": false}


## Where an emitter's particles can be, in its own space: the emission
## shape (point, sphere, box, ring; other shapes count as a point) grown by
## the starting speed times the lifetime, plus half the drawn size, and
## clipped to the visibility AABB of GPU particles.
static func emitter_aabb(emitter: GeometryInstance3D) -> AABB:
	var source: Object = emitter
	var lifetime: float = Params.num(emitter.get("lifetime"))
	if emitter is GPUParticles3D:
		source = (emitter as GPUParticles3D).process_material
	var half: Vector3 = Vector3.ZERO
	var offset: Vector3 = Vector3.ZERO
	var speed: float = 0.0
	if source is ParticleProcessMaterial or source is CPUParticles3D:
		var shape: int = Params.whole(source.get("emission_shape"))
		if source is ParticleProcessMaterial:
			offset = source.get("emission_shape_offset")
		match shape:
			ParticleProcessMaterial.EMISSION_SHAPE_SPHERE, ParticleProcessMaterial.EMISSION_SHAPE_SPHERE_SURFACE:
				var radius: float = Params.num(source.get("emission_sphere_radius"))
				half = Vector3(radius, radius, radius)
			ParticleProcessMaterial.EMISSION_SHAPE_BOX:
				half = source.get("emission_box_extents")
			ParticleProcessMaterial.EMISSION_SHAPE_RING:
				var ring: float = Params.num(source.get("emission_ring_radius"))
				var height: float = Params.num(source.get("emission_ring_height")) / 2.0
				half = Vector3(ring, maxf(ring, height), ring)
		var velocity: Variant = source.get("initial_velocity_max")
		speed = Params.num(velocity) if velocity != null else 0.0
	var travel: float = speed * lifetime
	var size: float = 0.0
	if emitter is GPUParticles3D:
		var mesh: Mesh = (emitter as GPUParticles3D).draw_pass_1
		if mesh != null:
			size = mesh.get_aabb().size.length() / 2.0
	var grow: float = travel + size
	var reach: AABB = AABB(offset - half - Vector3(grow, grow, grow), (half + Vector3(grow, grow, grow)) * 2.0)
	if emitter is GPUParticles3D:
		var culled: AABB = (emitter as GPUParticles3D).visibility_aabb
		if culled.size != Vector3.ZERO:
			var clipped: AABB = reach.intersection(culled)
			if clipped.size != Vector3.ZERO:
				reach = clipped
	return reach


## The centre of a bounds() result.
static func center_of(info: Dictionary) -> Vector3:
	var center: Vector3 = info["center"]
	return center


## The radius of a bounds() result.
static func radius_of(info: Dictionary) -> float:
	return Params.num(info["radius"])


## bounds() as JSON for results.
static func bounds_json(info: Dictionary) -> Dictionary:
	var box: AABB = info["aabb"]
	var center: Vector3 = info["center"]
	return {
		"center": [center.x, center.y, center.z],
		"size": [box.size.x, box.size.y, box.size.z],
		"radius": info["radius"],
		"found": info["found"],
		"source": info.get("source", "geometry"),
	}


# --- cameras ------------------------------------------------------------------


## The unit vector from the framed point towards the camera.
static func direction(yaw_degrees: float, pitch_degrees: float) -> Vector3:
	var yaw: float = deg_to_rad(yaw_degrees)
	var pitch: float = deg_to_rad(pitch_degrees)
	return Vector3(sin(yaw) * cos(pitch), sin(pitch), cos(yaw) * cos(pitch))


## The distance at which a sphere of radius fills the camera's narrower
## field of view (aspect is width / height).
static func fit_distance(radius: float, aspect: float, fov_degrees: float = FOV) -> float:
	var vertical: float = deg_to_rad(fov_degrees)
	var horizontal: float = 2.0 * atan(tan(vertical / 2.0) * aspect)
	return radius * MARGIN / sin(minf(vertical, horizontal) / 2.0)


## The orthogonal view height that holds a sphere of radius.
static func fit_ortho_size(radius: float, aspect: float) -> float:
	return 2.0 * radius * MARGIN * maxf(1.0, 1.0 / aspect)


## Sets up camera for a view of a sphere (center, radius): position,
## orientation, projection, fov or size, near and far. Returns the distance
## used.
static func place(camera: Camera3D, center: Vector3, radius: float, yaw: float, pitch: float, distance: Variant, orthogonal: bool, aspect: float) -> float:
	var used: float = Params.num(distance) if distance != null else fit_distance(radius, aspect)
	var eye: Vector3 = center + direction(yaw, pitch) * used
	var up: Vector3 = Vector3.UP if absf(pitch) < POLE_DEGREES else Vector3.FORWARD
	camera.global_transform = Transform3D(Basis.looking_at(center - eye, up), eye)
	camera.fov = FOV
	camera.far = maxf(FAR, used + radius * 4.0)
	camera.near = clampf((used - radius) * 0.25, 0.001, 0.05)
	if orthogonal:
		camera.projection = Camera3D.PROJECTION_ORTHOGONAL
		camera.size = fit_ortho_size(radius, aspect) if distance == null else fit_ortho_size(radius, aspect) * used / fit_distance(radius, aspect)
	else:
		camera.projection = Camera3D.PROJECTION_PERSPECTIVE
	return used
