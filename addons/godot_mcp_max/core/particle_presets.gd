@tool
extends RefCounted
## Particle presets of create_particles and apply_particle_preset.
##
## One table, in 3D units (metres, seconds). Each entry has the node
## settings (amount, lifetime, one_shot, explosiveness), the friendly
## settings of core/particle_settings.gd, the colour ramp (colors and
## alpha_fade, as set_particle_color_gradient takes them) and the draw
## settings (size in metres, blend). for_dimension() turns an entry into 2D
## values (PIXELS_PER_UNIT pixels per metre, y pointing down) and applies the
## size factor and tint. Adding a preset is adding an entry; "2d" in an entry
## overrides values after the conversion.

const PIXELS_PER_UNIT: float = 40.0
## Width of the soft round texture new 2D particle systems draw.
const DOT_TEXTURE_SIZE: int = 64
## Particle shapes (draw.shape): the alpha profile of a round white
## DOT_TEXTURE_SIZE texture, from the centre (offset 0) to the edge (offset
## 1, half the texture width). "square" draws no texture in 3D (the quad
## itself) and a solid texture in 2D. The texture is a GradientTexture2D, so a
## scene stores only these few numbers, not pixels.
const SHAPES: Dictionary = {
	"soft": {"offsets": [0.0, 0.5, 1.0], "alphas": [1.0, 0.4, 0.0]},
	"glow": {"offsets": [0.0, 0.2, 1.0], "alphas": [1.0, 0.35, 0.0]},
	"round": {"offsets": [0.0, 0.8, 1.0], "alphas": [1.0, 1.0, 0.0]},
	"square": {},
}
const DEFAULT_SHAPE: String = "soft"

## The settings of a new particle system made without a preset.
const DEFAULT: Dictionary = {
	"amount": 32, "lifetime": 1.2, "one_shot": false, "explosiveness": 0.0,
	"settings": {
		"direction": [0.0, 1.0, 0.0], "spread": 25.0, "velocity": [1.5, 2.5], "gravity": [0.0, -1.0, 0.0],
		"emission_shape": {"shape": "sphere", "radius": 0.1}, "scale": [0.8, 1.2],
	},
	"colors": ["#ffffff", "#ffffff"], "alpha_fade": "out",
	"draw": {"shape": "soft", "size": 0.2, "blend": "mix"},
}

const PRESETS: Dictionary = {
	"fire": {
		"amount": 48, "lifetime": 1.0, "one_shot": false, "explosiveness": 0.0,
		"settings": {
			"direction": [0.0, 1.0, 0.0], "spread": 12.0, "velocity": [1.0, 1.8], "gravity": [0.0, 1.5, 0.0],
			"emission_shape": {"shape": "sphere", "radius": 0.25}, "scale": [0.6, 1.0],
			"scale_curve": [[0.0, 0.4], [0.3, 1.0], [1.0, 0.0]], "damping": [0.5, 1.0],
			"angular_velocity": [-40.0, 40.0],
		},
		"colors": ["#fff2a8", "#ffa030", "#e84a1c", "#40181a"], "alpha_fade": "out",
		"draw": {"shape": "soft", "size": 0.5, "blend": "add"},
	},
	"smoke": {
		"amount": 24, "lifetime": 3.0, "one_shot": false, "explosiveness": 0.0,
		"settings": {
			"direction": [0.0, 1.0, 0.0], "spread": 15.0, "velocity": [0.5, 0.9], "gravity": [0.0, 0.3, 0.0],
			"emission_shape": {"shape": "sphere", "radius": 0.3}, "scale": [0.8, 1.2],
			"scale_curve": [[0.0, 0.5], [1.0, 2.0]], "angular_velocity": [-30.0, 30.0],
			"turbulence": {"strength": 0.6, "scale": 2.0, "speed": 0.5},
		},
		"colors": ["#5c5c5c", "#8c8c8c", "#b8b8b8"], "alpha_fade": "in_out",
		"draw": {"shape": "soft", "size": 1.0, "blend": "mix"},
	},
	"sparks": {
		"amount": 40, "lifetime": 0.6, "one_shot": false, "explosiveness": 0.1,
		"settings": {
			"direction": [0.0, 1.0, 0.0], "spread": 60.0, "velocity": [4.0, 7.0], "gravity": [0.0, -9.8, 0.0],
			"emission_shape": "point", "scale": [0.5, 1.0],
		},
		"colors": ["#fffbe0", "#ffc23a", "#ff6a00"], "alpha_fade": "out",
		"draw": {"shape": "glow", "size": 0.15, "blend": "add"},
	},
	"explosion": {
		"amount": 80, "lifetime": 0.9, "one_shot": true, "explosiveness": 1.0,
		"settings": {
			"direction": [0.0, 1.0, 0.0], "spread": 180.0, "velocity": [3.0, 6.0], "gravity": [0.0, -2.0, 0.0],
			"emission_shape": {"shape": "sphere", "radius": 0.3}, "scale": [0.6, 1.2],
			"scale_curve": [[0.0, 1.0], [1.0, 0.2]], "damping": [2.0, 3.0],
		},
		"colors": ["#ffffff", "#ffd060", "#ff5a1f", "#402020"], "alpha_fade": "out",
		"draw": {"shape": "soft", "size": 0.8, "blend": "add"},
	},
	"rain": {
		"amount": 200, "lifetime": 1.2, "one_shot": false, "explosiveness": 0.0,
		"settings": {
			"direction": [0.0, -1.0, 0.0], "spread": 3.0, "velocity": [12.0, 15.0], "gravity": [0.0, -9.8, 0.0],
			"emission_shape": {"shape": "box", "extents": [6.0, 0.1, 6.0]}, "scale": [0.8, 1.2],
		},
		"colors": ["#a8c8ff", "#a8c8ff"], "alpha_fade": "in_out",
		"draw": {"shape": "round", "size": [0.03, 0.4], "blend": "mix"},
		"2d": {"draw": {"size": 0.1}},
	},
	"snow": {
		"amount": 150, "lifetime": 6.0, "one_shot": false, "explosiveness": 0.0,
		"settings": {
			"direction": [0.0, -1.0, 0.0], "spread": 10.0, "velocity": [0.4, 0.8], "gravity": [0.0, -0.4, 0.0],
			"emission_shape": {"shape": "box", "extents": [6.0, 0.1, 6.0]}, "scale": [0.6, 1.2],
			"turbulence": {"strength": 0.3, "scale": 3.0, "speed": 0.3},
		},
		"colors": ["#ffffff", "#ffffff"], "alpha_fade": "in_out",
		"draw": {"shape": "soft", "size": 0.15, "blend": "mix"},
	},
	"magic": {
		"amount": 60, "lifetime": 1.6, "one_shot": false, "explosiveness": 0.0,
		"settings": {
			"direction": [0.0, 1.0, 0.0], "spread": 10.0, "velocity": [0.3, 0.8], "gravity": [0.0, 0.6, 0.0],
			"emission_shape": {"shape": "ring", "radius": 0.8, "inner_radius": 0.6, "height": 0.05, "axis": [0.0, 1.0, 0.0]},
			"scale": [0.6, 1.0], "tangential_accel": [1.0, 2.0], "hue_variation": [-0.05, 0.05],
		},
		"colors": ["#8ef6ff", "#b06bff", "#ff6bd6"], "alpha_fade": "in_out",
		"draw": {"shape": "glow", "size": 0.2, "blend": "add"},
		"2d": {"settings": {"emission_shape": {"shape": "sphere", "radius": 0.7, "surface": true}}},
	},
	"dust": {
		"amount": 40, "lifetime": 4.0, "one_shot": false, "explosiveness": 0.0,
		"settings": {
			"direction": [0.0, 1.0, 0.0], "spread": 180.0, "velocity": [0.05, 0.15], "gravity": [0.0, -0.02, 0.0],
			"emission_shape": {"shape": "box", "extents": [2.0, 0.5, 2.0]}, "scale": [0.5, 1.0],
			"turbulence": {"strength": 0.2, "scale": 1.5, "speed": 0.2},
		},
		"colors": ["#d9c9a380", "#d9c9a380"], "alpha_fade": "in_out",
		"draw": {"shape": "soft", "size": 0.1, "blend": "mix"},
	},
	"embers": {
		"amount": 30, "lifetime": 2.5, "one_shot": false, "explosiveness": 0.0,
		"settings": {
			"direction": [0.0, 1.0, 0.0], "spread": 30.0, "velocity": [0.6, 1.2], "gravity": [0.0, 0.8, 0.0],
			"emission_shape": {"shape": "sphere", "radius": 0.4}, "scale": [0.5, 1.0],
			"turbulence": {"strength": 0.8, "scale": 1.2, "speed": 0.6},
		},
		"colors": ["#ffd27a", "#ff7a1a", "#b3200d"], "alpha_fade": "out",
		"draw": {"shape": "glow", "size": 0.12, "blend": "add"},
	},
	"fountain": {
		"amount": 120, "lifetime": 2.0, "one_shot": false, "explosiveness": 0.0,
		"settings": {
			"direction": [0.0, 1.0, 0.0], "spread": 12.0, "velocity": [5.0, 6.5], "gravity": [0.0, -9.8, 0.0],
			"emission_shape": {"shape": "sphere", "radius": 0.05}, "scale": [0.6, 1.0],
		},
		"colors": ["#e8f6ff", "#8cc8ff"], "alpha_fade": "out",
		"draw": {"shape": "round", "size": 0.15, "blend": "mix"},
	},
}

## Settings keys whose values are distances or speeds (scaled to pixels in
## 2D and by the size factor).
const LENGTH_RANGES: PackedStringArray = ["velocity", "damping", "radial_accel", "tangential_accel"]


static func names() -> PackedStringArray:
	return PackedStringArray(PRESETS.keys())


## A preset entry for a dimension (3 or 2), scaled by size and tinted:
## {"amount", "lifetime", "one_shot", "explosiveness", "settings", "colors",
## "alpha_fade", "draw"}. entry is a PRESETS value or DEFAULT.
static func for_dimension(entry: Dictionary, dimension: int, size: float, tint: Variant) -> Dictionary:
	var out: Dictionary = entry.duplicate(true)
	out.erase("2d")
	var unit: float = size * (PIXELS_PER_UNIT if dimension == 2 else 1.0)
	var settings: Dictionary = out["settings"]
	for key: String in ["direction", "gravity"]:
		if settings.has(key):
			var v: Array = settings[key]
			if dimension == 2:
				settings[key] = [_f(v[0]) * (unit if key == "gravity" else 1.0), -_f(v[1]) * (unit if key == "gravity" else 1.0)]
			elif key == "gravity":
				settings[key] = [_f(v[0]) * unit, _f(v[1]) * unit, _f(v[2]) * unit]
	for key: String in LENGTH_RANGES:
		if settings.has(key):
			var pair: Array = settings[key]
			settings[key] = [_f(pair[0]) * unit, _f(pair[1]) * unit]
	if settings.has("emission_shape") and settings["emission_shape"] is Dictionary:
		var shape: Dictionary = settings["emission_shape"]
		for key: String in ["radius", "inner_radius", "height"]:
			if shape.has(key):
				shape[key] = _f(shape[key]) * unit
		if shape.has("extents"):
			var e: Array = shape["extents"]
			shape["extents"] = [_f(e[0]) * unit, _f(e[1]) * unit] if dimension == 2 else [_f(e[0]) * unit, _f(e[1]) * unit, _f(e[2]) * unit]
		if dimension == 2:
			shape.erase("axis")
			shape.erase("height")
	var draw: Dictionary = out["draw"]
	var draw_size: Variant = draw.get("size", 0.2)
	if dimension == 3:
		if draw_size is Array:
			var wh: Array = draw_size
			draw["size"] = [_f(wh[0]) * size, _f(wh[1]) * size]
		else:
			draw["size"] = _f(draw_size) * size
	else:
		# 2D particles draw a DOT_TEXTURE_SIZE texture: its scale gives the size.
		var metres: float = _largest(draw_size)
		var factor: float = metres * unit / float(DOT_TEXTURE_SIZE)
		var scale: Array = settings.get("scale", [1.0, 1.0])
		settings["scale"] = [_f(scale[0]) * factor, _f(scale[1]) * factor]
		draw.erase("size")
	if entry.has("2d") and dimension == 2:
		var override: Dictionary = entry["2d"]
		if override.has("settings"):
			var over_settings: Dictionary = override["settings"]
			for key: Variant in over_settings:
				var value: Variant = over_settings[key]
				if key == "emission_shape" and value is Dictionary:
					var shape_value: Dictionary = value
					var shape_over: Dictionary = shape_value.duplicate(true)
					for length_key: String in ["radius", "inner_radius"]:
						if shape_over.has(length_key):
							shape_over[length_key] = _f(shape_over[length_key]) * unit
					value = shape_over
				settings[key] = value
		if override.has("draw"):
			var over_draw: Dictionary = override["draw"]
			if over_draw.has("size"):
				var factor_over: float = _f(over_draw["size"]) * unit / float(DOT_TEXTURE_SIZE)
				var entry_settings: Dictionary = entry["settings"]
				var base_scale: Array = entry_settings.get("scale", [1.0, 1.0])
				settings["scale"] = [_f(base_scale[0]) * factor_over, _f(base_scale[1]) * factor_over]
	if tint != null:
		var tint_color: Color = tint
		var colors: Array = []
		for raw: Variant in out["colors"]:
			var color: Color = Color.from_string(str(raw), Color.WHITE)
			colors.append(VariantCodecLite.color_text(Color(color.r * tint_color.r, color.g * tint_color.g, color.b * tint_color.b, color.a)))
		out["colors"] = colors
	return out


## A size in metres: a number, or the larger side of [width, height].
static func _largest(value: Variant) -> float:
	if value is Array:
		var pair: Array = value
		return maxf(_f(pair[0]), _f(pair[1]))
	return _f(value)


static func _f(value: Variant) -> float:
	if value is float:
		var f: float = value
		return f
	if value is int:
		var i: int = value
		return float(i)
	return 0.0


## Colour text for a JSON value ("Color(r, g, b, a)").
class VariantCodecLite:
	static func color_text(color: Color) -> String:
		return "Color(%s, %s, %s, %s)" % [color.r, color.g, color.b, color.a]


## A conservative half extent of the space the particles move through in
## lifetime: travel from the fastest start and the strongest acceleration,
## plus the emission shape and the particle size.
static func motion_extent(settings: Dictionary, lifetime: float, particle_size: float) -> float:
	var speed: float = 0.0
	if settings.has("velocity"):
		var v: Array = settings["velocity"]
		speed = maxf(absf(_f(v[0])), absf(_f(v[1])))
	var accel: float = 0.0
	if settings.has("gravity"):
		var g: Array = settings["gravity"]
		var sum: float = 0.0
		for c: Variant in g:
			sum += _f(c) * _f(c)
		accel += sqrt(sum)
	for key: String in ["radial_accel", "tangential_accel"]:
		if settings.has(key):
			var pair: Array = settings[key]
			accel += maxf(absf(_f(pair[0])), absf(_f(pair[1])))
	var emit: float = 0.0
	var shape: Variant = settings.get("emission_shape")
	if shape is Dictionary:
		var spec: Dictionary = shape
		emit = maxf(_f(spec.get("radius", 0.0)), _f(spec.get("height", 0.0)))
		if spec.has("extents"):
			var e: Array = spec["extents"]
			var sum_e: float = 0.0
			for c: Variant in e:
				sum_e += _f(c) * _f(c)
			emit = maxf(emit, sqrt(sum_e))
	var turbulence: float = 0.0
	if settings.get("turbulence") is Dictionary:
		var turbulence_spec: Dictionary = settings["turbulence"]
		turbulence = _f(turbulence_spec.get("strength", 0.0)) * lifetime
	return speed * lifetime + 0.5 * accel * lifetime * lifetime + emit + particle_size + turbulence
