@tool
extends RefCounted
## Textures for the shader and VFX library, made by code from a few
## settings instead of shipped as image files.
##
## Types (the "type" of a spec):
## - "noise": a NoiseTexture2D over FastNoiseLite. Keys: width, height
##   (default 256), noise ("simplex_smooth", "simplex", "perlin", "cellular",
##   "value", "value_cubic"; default simplex_smooth), frequency (default
##   0.02), octaves (default 4), seed, seamless (default true), normal_map
##   (default false: a greyscale value; true: a normal map), bump_strength.
##   Seamless noise tiles, which the scrolling shaders rely on.
## - "gradient": a GradientTexture2D. Keys: width, height (default 64),
##   fill ("linear", "radial", "square"), from, to ([x, y], 0..1), colors
##   (list of colours), offsets (0..1, default evenly spread).
## - "ramp": a GradientTexture1D. Keys: width (default 256), colors, offsets.
## - "curve": a CurveTexture. Keys: width (default 128), points ([[x, y],
##   ...] with x and y in 0..1).
## - "matcap": a lit-sphere picture for matcap shading, a radial
##   GradientTexture2D lit from the upper left. Keys: colors (dark to light),
##   width (default 256).
## Saved as .tres, each holds only these settings; Godot makes the pixels
## when it loads the resource.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")

const NOISE_TYPES: Dictionary[String, int] = {
	"simplex": FastNoiseLite.TYPE_SIMPLEX,
	"simplex_smooth": FastNoiseLite.TYPE_SIMPLEX_SMOOTH,
	"perlin": FastNoiseLite.TYPE_PERLIN,
	"cellular": FastNoiseLite.TYPE_CELLULAR,
	"value": FastNoiseLite.TYPE_VALUE,
	"value_cubic": FastNoiseLite.TYPE_VALUE_CUBIC,
}
const FILLS: Dictionary[String, int] = {
	"linear": GradientTexture2D.FILL_LINEAR,
	"radial": GradientTexture2D.FILL_RADIAL,
	"square": GradientTexture2D.FILL_SQUARE,
}


## A texture for spec, or an error for an unknown type.
static func make(spec_value: Variant) -> Variant:
	var spec: Dictionary = spec_value
	match str(spec.get("type", "")):
		"noise":
			return noise(spec)
		"gradient":
			return gradient_2d(spec)
		"ramp":
			return ramp(spec)
		"curve":
			return curve(spec)
		"matcap":
			return matcap(spec)
	return Errors.internal("Unknown texture type %s in the library." % spec.get("type", ""))


static func noise(spec: Dictionary) -> NoiseTexture2D:
	var texture: NoiseTexture2D = NoiseTexture2D.new()
	texture.width = int(Params.num(spec.get("width", 256)))
	texture.height = int(Params.num(spec.get("height", 256)))
	texture.seamless = spec.get("seamless", true) == true
	texture.as_normal_map = spec.get("normal_map", false) == true
	if spec.has("bump_strength"):
		texture.bump_strength = Params.num(spec["bump_strength"])
	texture.generate_mipmaps = true
	var source: FastNoiseLite = FastNoiseLite.new()
	source.noise_type = NOISE_TYPES.get(str(spec.get("noise", "simplex_smooth")), FastNoiseLite.TYPE_SIMPLEX_SMOOTH)
	source.frequency = Params.num(spec.get("frequency", 0.02))
	source.fractal_octaves = int(Params.num(spec.get("octaves", 4)))
	source.seed = int(Params.num(spec.get("seed", 0)))
	texture.noise = source
	return texture


static func _gradient(spec: Dictionary, default_colors: Array) -> Gradient:
	var gradient: Gradient = Gradient.new()
	var raw_colors: Array = spec.get("colors", default_colors)
	var colors: PackedColorArray = PackedColorArray()
	for raw: Variant in raw_colors:
		colors.append(Color.from_string(str(raw), Color.WHITE))
	var offsets: PackedFloat32Array = PackedFloat32Array()
	var raw_offsets: Array = spec.get("offsets", [])
	for i: int in colors.size():
		if i < raw_offsets.size():
			offsets.append(Params.num(raw_offsets[i]))
		else:
			offsets.append(0.0 if colors.size() == 1 else float(i) / float(colors.size() - 1))
	gradient.offsets = offsets
	gradient.colors = colors
	return gradient


static func gradient_2d(spec: Dictionary) -> GradientTexture2D:
	var texture: GradientTexture2D = GradientTexture2D.new()
	texture.width = int(Params.num(spec.get("width", 64)))
	texture.height = int(Params.num(spec.get("height", 64)))
	texture.fill = FILLS.get(str(spec.get("fill", "linear")), GradientTexture2D.FILL_LINEAR)
	var from: Array = spec.get("from", [0.0, 0.0])
	var to: Array = spec.get("to", [1.0, 0.0])
	texture.fill_from = Vector2(Params.num(from[0]), Params.num(from[1]))
	texture.fill_to = Vector2(Params.num(to[0]), Params.num(to[1]))
	texture.gradient = _gradient(spec, ["#ffffff", "#000000"])
	return texture


static func ramp(spec: Dictionary) -> GradientTexture1D:
	var texture: GradientTexture1D = GradientTexture1D.new()
	texture.width = int(Params.num(spec.get("width", 256)))
	texture.gradient = _gradient(spec, ["#000000", "#ffffff"])
	return texture


static func curve(spec: Dictionary) -> CurveTexture:
	var texture: CurveTexture = CurveTexture.new()
	texture.width = int(Params.num(spec.get("width", 128)))
	var made: Curve = Curve.new()
	for point: Variant in spec.get("points", [[0.0, 0.0], [1.0, 1.0]]):
		var pair: Array = point
		made.add_point(Vector2(Params.num(pair[0]), Params.num(pair[1])))
	texture.curve = made
	return texture


static func matcap(spec: Dictionary) -> GradientTexture2D:
	var texture: GradientTexture2D = GradientTexture2D.new()
	var width: int = int(Params.num(spec.get("width", 256)))
	texture.width = width
	texture.height = width
	texture.fill = GradientTexture2D.FILL_RADIAL
	# The light comes from the upper left: the bright centre sits there and
	# the falloff reaches the far edge of the sphere.
	texture.fill_from = Vector2(0.36, 0.32)
	texture.fill_to = Vector2(1.08, 1.0)
	var defaults: Array = ["#ffffff", "#c8c8c8", "#6e6e6e", "#202020"]
	var spec_with_offsets: Dictionary = spec.duplicate()
	if not spec_with_offsets.has("offsets") and not spec_with_offsets.has("colors"):
		spec_with_offsets["offsets"] = [0.0, 0.25, 0.7, 1.0]
	texture.gradient = _gradient(spec_with_offsets, defaults)
	return texture
