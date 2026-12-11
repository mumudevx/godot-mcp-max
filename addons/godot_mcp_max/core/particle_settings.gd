@tool
extends RefCounted
## The friendly particle keys of the particle tools and where each lives.
##
## GPU particles (GPUParticles2D/3D) keep their motion and colour settings in
## a ParticleProcessMaterial (process_material); CPU particles
## (CPUParticles2D/3D) keep the same settings on the node, with slightly
## different names: ranges are one Vector2 (min, max) on the material and two
## floats (_min, _max) on the node, the scale is "scale" on the material and
## "scale_amount" on the node, curves are a CurveTexture on the material and
## a Curve on the node, colour ramps a GradientTexture1D on the material and a
## Gradient on the node. 2D GPU particles use the same 3D material (z is 0);
## CPUParticles2D uses Vector2 values. Turbulence exists only on the
## material.
##
## values() turns friendly keys into [property, raw JSON value, label]
## entries, which the tools set through the value parser like any property;
## read() reads the same keys back.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const ValueParser := preload("res://addons/godot_mcp_max/core/value_parser.gd")
const VariantCodec := preload("res://addons/godot_mcp_max/core/variant_codec.gd")

const CLASSES: Dictionary[String, Array] = {
	"GPUParticles3D": ["gpu", 3], "GPUParticles2D": ["gpu", 2],
	"CPUParticles3D": ["cpu", 3], "CPUParticles2D": ["cpu", 2],
}
## Friendly range keys: [material property, node property prefix].
const RANGES: Dictionary[String, Array] = {
	"velocity": ["initial_velocity", "initial_velocity"],
	"angular_velocity": ["angular_velocity", "angular_velocity"],
	"damping": ["damping", "damping"],
	"radial_accel": ["radial_accel", "radial_accel"],
	"tangential_accel": ["tangential_accel", "tangential_accel"],
	"scale": ["scale", "scale_amount"],
	"hue_variation": ["hue_variation", "hue_variation"],
}
const VECTORS: PackedStringArray = ["direction", "gravity"]
const SCALARS: PackedStringArray = ["spread", "lifetime_randomness", "color", "flatness"]
## Every friendly key, in the order they are written and read back.
const KEYS: PackedStringArray = [
	"direction", "spread", "flatness", "velocity", "gravity", "emission_shape", "scale", "scale_curve",
	"angular_velocity", "damping", "radial_accel", "tangential_accel", "turbulence", "color",
	"hue_variation", "lifetime_randomness",
]
const SHAPES: PackedStringArray = ["point", "sphere", "box", "ring"]
const SHAPE_KEYS: PackedStringArray = ["shape", "radius", "extents", "inner_radius", "height", "axis", "surface"]
const TURBULENCE_KEYS: PackedStringArray = ["enabled", "strength", "scale", "speed", "influence"]
const MAX_CURVE_POINTS: int = 64


## ["gpu" | "cpu", 2 | 3] for a particle node, or [] for other nodes.
static func kind_of(node: Node) -> Array:
	return CLASSES.get(node.get_class(), [])


static func _f(value: Variant) -> float:
	if value is float:
		var f: float = value
		return f
	if value is int:
		var i: int = value
		return float(i)
	return 0.0


static func _len(value: Variant) -> int:
	var list: Array = value
	return list.size()


static func _point_dict(value: Variant) -> bool:
	var dict: Dictionary = value
	return dict.has("offset") and dict.has("value") and _numbers([dict["offset"], dict["value"]]) != null


static func _pair(value: Variant) -> Array:
	var v: Vector2 = value
	return [v.x, v.y]


## The numbers of a JSON number or array of numbers, or null.
static func _numbers(raw: Variant) -> Variant:
	if raw is float or raw is int:
		return [_f(raw)]
	if raw is Array:
		var out: Array = []
		for item: Variant in raw:
			if not (item is float or item is int):
				return null
			out.append(_f(item))
		return out
	return null


## A vector for the target as JSON: 3 numbers (2D GPU input of 2 numbers
## gets z = 0), or 2 numbers for CPUParticles2D. Returns the array or an
## error.
static func vector_for(raw: Variant, kind: String, dimension: int, label: String) -> Variant:
	var parsed: Dictionary = ValueParser.parse(raw, TYPE_NIL, PROPERTY_HINT_NONE, "", label)
	var value: Variant = parsed.get("value")
	var numbers: Variant = null
	if value is Vector2:
		var v2: Vector2 = value
		numbers = [v2.x, v2.y]
	elif value is Vector3:
		var v3: Vector3 = value
		numbers = [v3.x, v3.y, v3.z]
	else:
		numbers = _numbers(raw)
	if not numbers is Array or _len(numbers) < 2 or _len(numbers) > 3:
		return Errors.invalid_params("%s must be a vector: [x, y, z]%s." % [label, " or [x, y]" if dimension == 2 else ""])
	var list: Array = numbers
	if dimension == 3 and list.size() != 3:
		return Errors.invalid_params("%s must be a 3D vector [x, y, z]." % label)
	if dimension == 2:
		if list.size() == 3 and absf(_f(list[2])) > 1e-9:
			return Errors.invalid_params("%s is for a 2D particle system; give [x, y] (z must be 0)." % label)
		if kind == "cpu":
			return [list[0], list[1]]
		return [list[0], list[1], 0.0]
	return list


## A [min, max] range from a number or a pair. Returns the array or an error.
static func range_for(raw: Variant, label: String) -> Variant:
	var numbers: Variant = _numbers(raw)
	if not numbers is Array:
		return Errors.invalid_params("%s must be a number or [min, max]." % label)
	var list: Array = numbers
	if list.size() == 1:
		return [list[0], list[0]]
	if list.size() == 2:
		return list
	return Errors.invalid_params("%s must be a number or [min, max]." % label)


## The JSON value of a new Curve through points: [[offset, value]],
## [{"offset", "value"}] or plain values spread evenly from 0 to 1.
static func curve_value(raw: Variant, label: String) -> Variant:
	if not raw is Array or _len(raw) == 0:
		return Errors.invalid_params("%s must be a non-empty list of points: [[offset, value], ...], [{\"offset\", \"value\"}, ...] or values spread evenly." % label)
	var items: Array = raw
	if items.size() > MAX_CURVE_POINTS:
		return Errors.invalid_params("%s may have at most %d points." % [label, MAX_CURVE_POINTS])
	var points: Array = []
	for i: int in items.size():
		var item: Variant = items[i]
		var offset: float = 0.0 if items.size() == 1 else float(i) / float(items.size() - 1)
		var value: float = 0.0
		if item is float or item is int:
			value = _f(item)
		elif item is Array and _len(item) == 2 and _numbers(item) != null:
			var pair: Array = _numbers(item)
			offset = pair[0]
			value = pair[1]
		elif item is Dictionary and _point_dict(item):
			var dict: Dictionary = item
			offset = _f(dict["offset"])
			value = _f(dict["value"])
		else:
			return Errors.invalid_params("%s[%d] must be a number, [offset, value] or {\"offset\", \"value\"}." % [label, i])
		if offset < 0.0 or offset > 1.0:
			return Errors.invalid_params("%s[%d]: offsets go from 0 to 1." % [label, i])
		points.append([offset, value])
	points.sort_custom(func(a: Array, b: Array) -> bool: return _f(a[0]) < _f(b[0]))
	var low: float = 0.0
	var high: float = 1.0
	for point: Array in points:
		low = minf(low, _f(point[1]))
		high = maxf(high, _f(point[1]))
	var properties: Dictionary = {"min_value": low, "max_value": high, "point_count": points.size()}
	# New points start at offset 0 and a Curve keeps its points sorted, so
	# setting them from the last one down keeps each at its index.
	for i: int in range(points.size() - 1, -1, -1):
		properties["point_%d/position" % i] = points[i]
	return {"$new": "Curve", "properties": properties}


## Turns one friendly key into [[property, raw, label]] for the target of a
## particle node of kind and dimension. Warnings for keys the target does not
## have go into warnings. Returns the list or an error.
static func values(key: String, raw: Variant, kind: String, dimension: int, warnings: Array) -> Variant:
	var gpu: bool = kind == "gpu"
	if RANGES.has(key):
		var pair: Variant = range_for(raw, key)
		if pair is Errors.McpError:
			return pair
		var names: Array = RANGES[key]
		if gpu:
			return [[names[0], pair, key]]
		var list: Array = pair
		return [["%s_min" % names[1], list[0], key], ["%s_max" % names[1], list[1], key]]
	if VECTORS.has(key):
		var vector: Variant = vector_for(raw, kind, dimension, key)
		if vector is Errors.McpError:
			return vector
		return [[key, vector, key]]
	if SCALARS.has(key):
		if key == "flatness" and dimension == 2 and not gpu:
			warnings.append("flatness has no effect on CPUParticles2D; it was not set.")
			return []
		return [[key, raw, key]]
	match key:
		"emission_shape":
			return _shape_values(raw, kind, dimension)
		"scale_curve":
			if raw == null:
				return [["scale_curve" if gpu else "scale_amount_curve", null, key]]
			var curve: Variant = curve_value(raw, key)
			if curve is Errors.McpError:
				return curve
			if gpu:
				return [["scale_curve", {"$new": "CurveTexture", "properties": {"curve": curve}}, key]]
			return [["scale_amount_curve", curve, key]]
		"turbulence":
			if not gpu:
				warnings.append("turbulence exists only for GPU particles (ParticleProcessMaterial); it was not set on the %s." % ("CPUParticles3D" if dimension == 3 else "CPUParticles2D"))
				return []
			return _turbulence_values(raw)
	return Errors.invalid_params(
		"%s is not a particle setting." % key,
		"Friendly keys: %s. Set other properties with properties." % ", ".join(KEYS)
	)


static func _shape_values(raw: Variant, kind: String, dimension: int) -> Variant:
	var spec: Dictionary = {}
	if raw is String:
		spec = {"shape": raw}
	elif raw is Dictionary:
		spec = raw
	else:
		return Errors.invalid_params("emission_shape must be a shape name (%s) or an object such as {\"shape\": \"sphere\", \"radius\": 1}." % ", ".join(SHAPES))
	for key: Variant in spec:
		if not SHAPE_KEYS.has(str(key)):
			return Errors.invalid_params("emission_shape has no key %s; keys: %s." % [key, ", ".join(SHAPE_KEYS)])
	var shape: String = str(spec.get("shape", ""))
	if not SHAPES.has(shape):
		return Errors.invalid_params("emission_shape.shape must be one of: %s." % ", ".join(SHAPES), "", {"allowed": Array(SHAPES)})
	var out: Array = []
	var cpu_2d: bool = kind == "cpu" and dimension == 2
	match shape:
		"point":
			out.append(["emission_shape", "point", "emission_shape"])
		"sphere":
			out.append(["emission_shape", "sphere_surface" if spec.get("surface") == true else "sphere", "emission_shape"])
			if spec.has("radius"):
				out.append(["emission_sphere_radius", spec["radius"], "emission_shape.radius"])
		"box":
			out.append(["emission_shape", "rectangle" if cpu_2d else "box", "emission_shape"])
			if spec.has("extents"):
				var extents: Variant = vector_for(spec["extents"], kind, dimension, "emission_shape.extents")
				if extents is Errors.McpError:
					return extents
				out.append(["emission_rect_extents" if cpu_2d else "emission_box_extents", extents, "emission_shape.extents"])
		"ring":
			out.append(["emission_shape", "ring", "emission_shape"])
			for key: String in ["radius", "inner_radius", "height"]:
				if spec.has(key):
					out.append(["emission_ring_%s" % key, spec[key], "emission_shape.%s" % key])
			if spec.has("axis"):
				var axis: Variant = vector_for(spec["axis"], "gpu", 3, "emission_shape.axis")
				if axis is Errors.McpError:
					return axis
				out.append(["emission_ring_axis", axis, "emission_shape.axis"])
	return out


static func _turbulence_values(raw: Variant) -> Variant:
	if raw is bool:
		return [["turbulence_enabled", raw, "turbulence"]]
	if not raw is Dictionary:
		return Errors.invalid_params("turbulence must be true/false or an object {strength, scale, speed, influence?}.")
	var spec: Dictionary = raw
	for key: Variant in spec:
		if not TURBULENCE_KEYS.has(str(key)):
			return Errors.invalid_params("turbulence has no key %s; keys: %s." % [key, ", ".join(TURBULENCE_KEYS)])
	var out: Array = [["turbulence_enabled", spec.get("enabled", true) != false, "turbulence.enabled"]]
	if spec.has("strength"):
		out.append(["turbulence_noise_strength", spec["strength"], "turbulence.strength"])
	if spec.has("scale"):
		out.append(["turbulence_noise_scale", spec["scale"], "turbulence.scale"])
	if spec.has("speed"):
		var speed: Variant = spec["speed"]
		if speed is float or speed is int:
			out.append(["turbulence_noise_speed_random", speed, "turbulence.speed"])
		else:
			out.append(["turbulence_noise_speed", speed, "turbulence.speed"])
	if spec.has("influence"):
		var pair: Variant = range_for(spec["influence"], "turbulence.influence")
		if pair is Errors.McpError:
			return pair
		out.append(["turbulence_influence", pair, "turbulence.influence"])
	return out


# --- reading back ----------------------------------------------------------------


## The friendly settings of a target (the process material for GPU
## particles, the node for CPU particles), as JSON.
static func read(target: Object, kind: String, dimension: int) -> Dictionary:
	var gpu: bool = kind == "gpu"
	var out: Dictionary = {}
	for key: String in KEYS:
		if RANGES.has(key):
			var names: Array = RANGES[key]
			var material_name: String = names[0]
			if gpu:
				var pair: Vector2 = target.get(material_name)
				out[key] = [pair.x, pair.y]
			else:
				out[key] = [target.get("%s_min" % names[1]), target.get("%s_max" % names[1])]
		elif VECTORS.has(key):
			out[key] = _vector_json(target.get(key), kind, dimension)
		elif key == "flatness":
			if gpu or dimension == 3:
				out[key] = target.get(key)
		elif key == "color":
			out[key] = VariantCodec.encode(target.get(key))
		elif SCALARS.has(key):
			out[key] = target.get(key)
		elif key == "emission_shape":
			out[key] = _read_shape(target, kind, dimension)
		elif key == "scale_curve":
			out[key] = _read_curve(target.get("scale_curve" if gpu else "scale_amount_curve"))
		elif key == "turbulence":
			if gpu:
				out[key] = {
					"enabled": target.get("turbulence_enabled"),
					"strength": target.get("turbulence_noise_strength"),
					"scale": target.get("turbulence_noise_scale"),
					"speed": target.get("turbulence_noise_speed_random"),
					"influence": _pair(target.get("turbulence_influence")),
				}
	return out


static func _vector_json(value: Variant, kind: String, dimension: int) -> Array:
	if value is Vector2:
		var v2: Vector2 = value
		return [v2.x, v2.y]
	var v3: Vector3 = value
	if dimension == 2 and kind == "gpu":
		return [v3.x, v3.y]
	return [v3.x, v3.y, v3.z]


static func _read_shape(target: Object, kind: String, dimension: int) -> Dictionary:
	var cpu_2d: bool = kind == "cpu" and dimension == 2
	var index: int = target.get("emission_shape")
	match index:
		0:
			return {"shape": "point"}
		1, 2:
			var sphere: Dictionary = {"shape": "sphere", "radius": target.get("emission_sphere_radius")}
			if index == 2:
				sphere["surface"] = true
			return sphere
		3:
			return {"shape": "box", "extents": _vector_json(target.get("emission_rect_extents" if cpu_2d else "emission_box_extents"), kind, dimension)}
		6:
			var ring: Dictionary = {
				"shape": "ring",
				"radius": target.get("emission_ring_radius"),
				"inner_radius": target.get("emission_ring_inner_radius"),
				"height": target.get("emission_ring_height"),
			}
			var axis: Variant = target.get("emission_ring_axis")
			if axis is Vector3:
				ring["axis"] = _vector_json(axis, "gpu", 3)
			return ring
	return {"shape": "points" if index == 4 else "directed_points"}


## The points of a Curve (or of a CurveTexture's curve) as [[offset,
## value]], or null.
static func _read_curve(value: Variant) -> Variant:
	var curve: Curve = null
	if value is CurveTexture:
		var texture: CurveTexture = value
		curve = texture.curve
	elif value is Curve:
		curve = value
	if curve == null:
		return null
	var out: Array = []
	for i: int in curve.point_count:
		var point: Vector2 = curve.get_point_position(i)
		out.append([point.x, point.y])
	return out


## The stops of a colour ramp (a GradientTexture1D on the material or a
## Gradient on the node): [{"offset", "color"}], or null.
static func read_ramp(value: Variant) -> Variant:
	var gradient: Gradient = null
	if value is GradientTexture1D:
		var texture: GradientTexture1D = value
		gradient = texture.gradient
	elif value is Gradient:
		gradient = value
	if gradient == null:
		return null
	var out: Array = []
	for i: int in gradient.get_point_count():
		out.append({"offset": gradient.get_offset(i), "color": VariantCodec.encode(gradient.get_color(i))})
	return out
