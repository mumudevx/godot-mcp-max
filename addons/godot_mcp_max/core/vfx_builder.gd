@tool
extends RefCounted
## Builds a VFX recipe (vfx/recipes/<name>.json) into a tree of nodes.
##
## A recipe is layers (particle systems, lights, meshes with library
## shaders, a decal, a fog volume, 2D sprites and lights) and an optional
## animation of their properties over the effect's life. The build is a pure
## function of the recipe, the parameters and the renderer: the same input
## gives the same nodes and values, which is what set_vfx_params relies on
## to tell the values the tool wrote from values changed by hand.
##
## Parameters every recipe takes:
## - scale: sizes, distances, speeds, emission shapes, light ranges and
##   mesh scales together (a factor; default 1, or the recipe's
##   default_scale: the 2D recipes are sized for a 1280 x 720 game with it);
## - color: a new main colour; every layer's colours turn by the hue step
##   from the recipe's first palette colour to this one (greys and whites
##   stay), saturation follows in proportion;
## - colors: new palette colours in order (each layer follows its palette
##   entry);
## - intensity: light energies, shader intensities and the brightness of
##   additive particles (a factor, default 1);
## - duration: seconds the effect takes (one-shot) or the life of its
##   particles (looping); particle lifetimes and animation times stretch,
##   speeds shrink so the effect keeps its size;
## - amount: a factor on every emitter's particle count.
## Recipe parameters (bool) turn optional layers on and off, and area
## (metres) sets the width of weather and ambient emitters.
##
## One-shot emitters are saved with emitting off and lights dark: the
## controller script (templates/vfx_effect.gd) starts the effect, so the
## scene stays still in the editor (no preview that turns itself off and
## leaves the scene changed) and the capture tools can scrub it.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const VisualBatch := preload("res://addons/godot_mcp_max/core/visual_batch.gd")
const ParticlePresets := preload("res://addons/godot_mcp_max/core/particle_presets.gd")
const VfxTextures := preload("res://addons/godot_mcp_max/core/vfx_textures.gd")
const VfxCatalogue := preload("res://addons/godot_mcp_max/core/vfx_catalogue.gd")
const ParticleCommands := preload("res://addons/godot_mcp_max/commands/particle_commands.gd")

const COMMON_PARAMS: PackedStringArray = ["scale", "color", "colors", "intensity", "duration", "amount"]
const META_RECIPE: String = "vfx_recipe"
const META_PARAMS: String = "vfx_params"
const META_ROLE: String = "vfx_role"
const ANIMATION: String = "play"
const RESET: String = "RESET"
## 2D recipes are written in metres like the particle presets; this many
## pixels make a metre (ParticlePresets.PIXELS_PER_UNIT).
const PIXELS: float = 40.0
## Settings keys that are speeds (divided by the time factor) and
## accelerations (divided by its square).
const SPEED_KEYS: PackedStringArray = ["velocity", "angular_velocity"]
const ACCEL_KEYS: PackedStringArray = ["damping", "radial_accel", "tangential_accel"]


## The parameters of a recipe for results and checks: the common ones and
## the recipe's own.
static func _first_palette(recipe: Dictionary) -> String:
	var palette: Array = recipe.get("palette", ["#ffffff"])
	if palette.is_empty():
		return "#ffffff"
	return str(palette[0])


static func param_list(recipe: Dictionary) -> Array:
	var out: Array = [
		{"name": "scale", "type": "float", "default": Params.num(recipe.get("default_scale", 1.0)), "description": "Size factor of the whole effect: sizes, distances, speeds, light ranges."},
		{"name": "color", "type": "color", "default": _first_palette(recipe), "description": "Main colour; every layer turns by the same hue step (greys and whites stay)."},
		{"name": "colors", "type": "color[]", "default": recipe.get("palette", []), "description": "Palette colours in order; each layer follows its palette entry."},
		{"name": "intensity", "type": "float", "default": 1.0, "description": "Brightness factor: light energy, glow and additive particles."},
		{"name": "duration", "type": "float", "default": recipe.get("duration", 1.0), "description": "Seconds the effect lasts (one-shot) or its particles live (looping)."},
		{"name": "amount", "type": "float", "default": 1.0, "description": "Factor on the particle counts."},
	]
	var own: Array = recipe.get("params", [])
	out.append_array(own)
	return out


## Checks and completes the parameters of a call: {name: value} with every
## parameter present. Returns the dictionary or an error.
static func normalize(recipe: Dictionary, raw: Dictionary) -> Variant:
	var allowed: PackedStringArray = PackedStringArray()
	var own: Dictionary = {}
	for param: Dictionary in param_list(recipe):
		allowed.append(str(param["name"]))
		own[str(param["name"])] = param
	for key: Variant in raw:
		if not allowed.has(str(key)):
			return Errors.invalid_params(
				"The recipe %s has no parameter %s." % [recipe["name"], key],
				"Its parameters: %s." % ", ".join(allowed),
				{"param": str(key), "params": Array(allowed)}
			)
	var out: Dictionary = {}
	for name: String in allowed:
		var spec: Dictionary = own[name]
		var value: Variant = raw.get(name, spec["default"])
		if value == null:
			value = spec["default"]
		match str(spec["type"]):
			"float":
				if not (value is float or value is int):
					return Errors.invalid_params("%s must be a number." % name)
				var number: float = Params.num(value)
				var low: float = 0.05 if name != "intensity" else 0.0
				if number < low or number > 100.0:
					return Errors.invalid_params("%s must be from %s to 100; got %s." % [name, low, number])
				out[name] = number
			"bool":
				if not value is bool:
					return Errors.invalid_params("%s must be true or false." % name)
				out[name] = value
			"color":
				var color: Variant = _color(value)
				if color == null:
					return Errors.invalid_params("%s must be a colour such as \"#ff8800\", \"orange\" or [1, 0.5, 0]." % name)
				var typed_color: Color = color
				out[name] = "#" + typed_color.to_html(true)
			"color[]":
				if not value is Array or str(value) == "[]":
					return Errors.invalid_params("colors must be a list of colours.")
				var list: Array = []
				for item: Variant in value:
					var parsed: Variant = _color(item)
					if parsed == null:
						return Errors.invalid_params("colors holds %s, which is not a colour." % JSON.stringify(item))
					var typed_parsed: Color = parsed
					list.append("#" + typed_parsed.to_html(true))
				out[name] = list
	if raw.has("color") and raw.has("colors"):
		return Errors.invalid_params("Pass color (one main colour) or colors (the palette), not both.")
	return out


static func _color(value: Variant) -> Variant:
	if value is Color:
		return value
	if value is String:
		var text: String = value
		if Color.html_is_valid(text):
			return Color.html(text)
		var named: Color = Color.from_string(text, Color(-1, -1, -1))
		if named.r < 0.0:
			return null
		return named
	if value is Array:
		var list: Array = value
		if list.size() < 3 or list.size() > 4:
			return null
		for item: Variant in list:
			if not (item is float or item is int):
				return null
		return Color(Params.num(list[0]), Params.num(list[1]), Params.num(list[2]), Params.num(list[3]) if list.size() == 4 else 1.0)
	return null


# --- colours -----------------------------------------------------------------------


## The palette a call asks for: the recipe's palette with color or colors
## applied. Returns [base colours, new colours].
static func palettes(recipe: Dictionary, params: Dictionary, user_params: Dictionary) -> Array:
	var base: Array = []
	for raw: Variant in recipe.get("palette", ["#ffffff"]):
		base.append(Color.html(str(raw)))
	var wanted: Array = base.duplicate()
	if user_params.has("colors"):
		var list: Array = params["colors"]
		for i: int in mini(list.size(), wanted.size()):
			wanted[i] = Color.html(str(list[i]))
	elif user_params.has("color"):
		var first: Color = Color.html(str(params["color"]))
		var from: Color = base[0]
		for i: int in wanted.size():
			var base_color: Color = base[i]
			wanted[i] = shifted(base_color, from, first)
	return [base, wanted]


## color moved the way from turned into to: the hue rotates by the hue step
## and the saturation and value scale in proportion. Greys stay grey.
static func shifted(color: Color, from: Color, to: Color) -> Color:
	if from.is_equal_approx(to):
		return color
	var hue: float = fposmod(color.h + (to.h - from.h), 1.0)
	var saturation: float = color.s
	if from.s > 0.001:
		saturation = clampf(color.s * to.s / from.s, 0.0, 1.0)
	var value: float = color.v
	if from.v > 0.001:
		value = clampf(color.v * to.v / from.v, 0.0, 1.0)
	return Color.from_hsv(hue, saturation, value, color.a)


## A colour of a layer recoloured for its palette entry.
static func recolor(color: Color, layer: Dictionary, colours: Variant) -> Color:
	var pair: Array = colours
	var base: Array = pair[0]
	var wanted: Array = pair[1]
	var index: int = clampi(int(Params.num(layer.get("palette", 0))), 0, base.size() - 1)
	var from: Color = base[index]
	var to: Color = wanted[index]
	return shifted(color, from, to)


static func _parse_color(raw: Variant) -> Color:
	var parsed: Variant = _color(raw)
	if parsed == null:
		return Color.WHITE
	return parsed


# --- build -------------------------------------------------------------------------


## The build of a recipe: {"root", "duration", "notes", "fallback": [...],
## "warnings"} or an error. shaders maps a template name to {"shader":
## Shader, "textures": {uniform: Texture}} for the mesh layers (written
## by the caller). renderer is a renderers key.
static func build(recipe: Dictionary, params: Dictionary, user_params: Dictionary, batch: VisualBatch, controller: Script, shaders: Dictionary, renderer: String) -> Variant:
	var dimension: int = 2 if str(recipe.get("dimension", "3d")) == "2d" else 3
	var root: Node = null
	if dimension == 2:
		root = Node2D.new()
	else:
		root = Node3D.new()
	root.name = str(recipe["name"]).to_pascal_case()
	var one_shot: bool = recipe.get("one_shot", false) == true
	var context: Dictionary = {
		"dimension": dimension,
		"scale": Params.num(params["scale"]),
		"time": Params.num(params["duration"]) / maxf(Params.num(recipe.get("duration", 1.0)), 0.001),
		"intensity": Params.num(params["intensity"]),
		"amount": Params.num(params["amount"]),
		"colours": palettes(recipe, params, user_params),
		"params": params,
		"one_shot": one_shot,
		"renderer": renderer,
		"shaders": shaders,
		"batch": batch,
		"warnings": [],
		"notes": [],
		"fallback": [],
	}
	var alternatives: Dictionary = recipe.get("alternatives", {})
	for raw_layer: Variant in recipe.get("layers", []):
		var layer: Dictionary = raw_layer
		if layer.has("if") and params.get(str(layer["if"])) != true:
			continue
		var choice: Variant = _for_renderer(layer, alternatives, renderer, context)
		if choice == null:
			continue
		var chosen: Dictionary = choice
		var made: Variant = _layer(chosen, context)
		if made is Errors.McpError:
			_free(root)
			return made
		var node: Node = made
		node.name = str(chosen["name"])
		node.set_meta(META_ROLE, str(chosen.get("role", chosen.get("kind", ""))))
		root.add_child(node)
	if recipe.has("animation"):
		var player: Variant = _animation(recipe["animation"], root, context)
		if player is Errors.McpError:
			_free(root)
			return player
		var player_node: Node = player
		root.add_child(player_node)
	var duration: float = total_duration(root, recipe, context)
	if controller != null:
		root.set_script(controller)
		root.set("one_shot", one_shot)
		root.set("autoplay", true)
		root.set("auto_free", one_shot)
		root.set("duration", duration)
	root.set_meta(META_RECIPE, str(recipe["name"]))
	root.set_meta(META_PARAMS, user_params.duplicate(true))
	return {"root": root, "duration": duration, "notes": context["notes"], "fallback": context["fallback"], "warnings": context["warnings"]}


static func _free(root: Node) -> void:
	if is_instance_valid(root) and not root.is_inside_tree():
		root.free()


## The layer to build on this renderer: the layer, an alternative layer
## (recipe "alternatives"), or null to leave it out.
static func _for_renderer(layer: Dictionary, alternatives: Dictionary, renderer: String, context: Dictionary) -> Variant:
	var rules: Dictionary = layer.get("renderers", {})
	if not rules.has(renderer):
		return layer
	var rule: String = str(rules[renderer])
	var fallback: Array = context["fallback"]
	if rule == "skip":
		fallback.append({"layer": layer["name"], "renderer": renderer, "change": "left out", "reason": str(layer.get("renderer_reason", ""))})
		return null
	if alternatives.has(rule):
		var alternative_source: Dictionary = alternatives[rule]
		var alternative: Dictionary = alternative_source.duplicate(true)
		alternative["name"] = layer["name"]
		if not alternative.has("role"):
			alternative["role"] = layer.get("role", "")
		fallback.append({"layer": layer["name"], "renderer": renderer, "change": "built as %s" % rule, "reason": str(layer.get("renderer_reason", ""))})
		return alternative
	return layer


static func _layer(layer: Dictionary, context: Dictionary) -> Variant:
	var kind: String = str(layer.get("kind", ""))
	var node: Variant = null
	match kind:
		"particles":
			node = _particles(layer, context)
		"light":
			node = _light(layer, context)
		"mesh":
			node = _mesh(layer, context)
		"decal":
			node = _decal(layer, context)
		"fog_volume":
			node = _fog_volume(layer, context)
		"sprite":
			node = _sprite(layer, context)
		_:
			return Errors.internal("The recipe has a layer of unknown kind %s." % kind)
	if node is Errors.McpError:
		return node
	var made: Node = node
	_place(made, layer, context)
	# Other node properties, as the property tools take them.
	var raw_node: Dictionary = layer.get("node", {})
	var batch: VisualBatch = context["batch"]
	for key: Variant in raw_node:
		var err: Errors.McpError = batch.set_new(made, str(key), raw_node[key], str(key))
		if err != null:
			made.free()
			return err
	return made


## Position and rotation of a layer node, scaled.
static func _place(node: Node, layer: Dictionary, context: Dictionary) -> void:
	var s: float = context["scale"]
	if context["dimension"] == 3:
		var spatial: Node3D = node
		if layer.has("position"):
			spatial.position = _vec3(layer["position"]) * s
		if layer.has("rotation"):
			spatial.rotation_degrees = _vec3(layer["rotation"])
	else:
		var flat: Node2D = node
		if layer.has("position"):
			var p: Array = layer["position"]
			# Metres, y up, like the 3D recipes.
			flat.position = Vector2(Params.num(p[0]), -Params.num(p[1])) * PIXELS * s
		if layer.has("rotation"):
			flat.rotation_degrees = Params.num(layer["rotation"])


static func _vec3(raw: Variant) -> Vector3:
	var list: Array = raw
	return Vector3(Params.num(list[0]), Params.num(list[1]), Params.num(list[2]))


# --- particles ---------------------------------------------------------------------


## The preset entry of a particle layer: a particle preset (when named)
## with the layer's values over it, in 3D units.
static func particle_entry(layer: Dictionary) -> Dictionary:
	var base: Dictionary = ParticlePresets.DEFAULT
	if layer.has("preset"):
		base = ParticlePresets.PRESETS[str(layer["preset"])]
	var entry: Dictionary = base.duplicate(true)
	entry.erase("2d")
	for key: String in ["amount", "lifetime", "explosiveness", "alpha_fade"]:
		if layer.has(key):
			entry[key] = layer[key]
	if layer.has("colors"):
		entry["colors"] = layer["colors"]
	var settings: Dictionary = entry["settings"]
	# Deep copies: building scales and retimes these values in place, and the
	# recipe is built more than once (set_vfx_params builds it twice).
	var layer_settings_value: Dictionary = layer.get("settings", {})
	var layer_settings: Dictionary = layer_settings_value.duplicate(true)
	for key: Variant in layer_settings:
		settings[key] = layer_settings[key]
	var draw: Dictionary = entry["draw"]
	var layer_draw_value: Dictionary = layer.get("draw", {})
	var layer_draw: Dictionary = layer_draw_value.duplicate(true)
	for key: Variant in layer_draw:
		draw[key] = layer_draw[key]
	return entry


static func _particles(layer: Dictionary, context: Dictionary) -> Variant:
	var dimension: int = context["dimension"]
	var batch: VisualBatch = context["batch"]
	var entry: Dictionary = particle_entry(layer)
	var t: float = context["time"]
	var s: float = context["scale"]
	entry["lifetime"] = Params.num(entry["lifetime"]) * t
	entry["one_shot"] = layer.get("one_shot", context["one_shot"]) == true
	entry["amount"] = maxi(1, roundi(Params.num(entry["amount"]) * Params.num(context["amount"])))
	var settings: Dictionary = entry["settings"]
	for key: String in SPEED_KEYS:
		if settings.has(key):
			var pair: Array = settings[key]
			settings[key] = [Params.num(pair[0]) / t, Params.num(pair[1]) / t]
	for key: String in ACCEL_KEYS:
		if settings.has(key):
			var pair_a: Array = settings[key]
			settings[key] = [Params.num(pair_a[0]) / (t * t), Params.num(pair_a[1]) / (t * t)]
	if settings.has("gravity"):
		var g: Array = settings["gravity"]
		settings["gravity"] = [Params.num(g[0]) / (t * t), Params.num(g[1]) / (t * t), Params.num(g[2]) / (t * t)]
	if settings.has("turbulence") and settings["turbulence"] is Dictionary:
		var turbulence: Dictionary = settings["turbulence"]
		if turbulence.has("speed"):
			turbulence["speed"] = Params.num(turbulence["speed"]) / t
		# The size of the noise pattern grows with the effect in 3D (in 2D
		# the engine's scale is not a length in pixels; 2D recipes use no
		# turbulence, since it bleeds speed into the disabled Z axis).
		if turbulence.has("scale") and dimension == 3:
			turbulence["scale"] = Params.num(turbulence["scale"]) * s
	if layer.get("area", false) == true and settings.get("emission_shape") is Dictionary:
		var shape: Dictionary = settings["emission_shape"]
		var call_params: Dictionary = context["params"]
		var area: float = Params.num(call_params.get("area", 0.0))
		if area > 0.0 and shape.has("extents"):
			var extents: Array = shape["extents"]
			# The area is not scaled with the effect: it is metres on the ground.
			shape["extents"] = [area / 2.0 / s, Params.num(extents[1]), area / 2.0 / s] if dimension == 3 else [area / 2.0 / s, Params.num(extents[1]), Params.num(extents[2])]
	# Colours: recoloured for the palette, brighter for additive layers.
	var colours: Array = context["colours"]
	var recoloured: Array = []
	for raw: Variant in entry["colors"]:
		var color: Color = recolor(_parse_color(raw), layer, colours)
		recoloured.append("#" + color.to_html(true))
	entry["colors"] = recoloured
	var intensity: float = context["intensity"]
	var draw: Dictionary = entry["draw"]
	if str(draw.get("blend", "mix")) == "add" and not is_equal_approx(intensity, 1.0):
		settings["color"] = [intensity, intensity, intensity, 1.0]
	var streak: bool = draw.get("streak", false) == true
	draw.erase("streak")
	# "rect": a 2:1 paper strip (confetti); built as a square, then given its texture.
	var rect: bool = str(draw.get("shape", "")) == "rect"
	if rect:
		draw["shape"] = "square"
	var data: Dictionary = ParticlePresets.for_dimension(entry, dimension, s, null)
	var node: Node = null
	if dimension == 2:
		node = GPUParticles2D.new()
	else:
		node = GPUParticles3D.new()
	var warnings: Array = context["warnings"]
	var err: Errors.McpError = ParticleCommands._build_system(batch, node, "gpu", dimension, false, data, true, warnings)
	if err != null:
		node.free()
		return err
	node.set("emitting", not entry["one_shot"])
	node.set("use_fixed_seed", true)
	node.set("seed", int(Params.num(layer.get("seed", 1))))
	for key: String in ["randomness", "preprocess", "fixed_fps"]:
		if layer.has(key):
			node.set(key, layer[key])
	if layer.has("preprocess"):
		node.set("preprocess", Params.num(layer["preprocess"]) * t)
	var material: ParticleProcessMaterial = node.get("process_material")
	if streak:
		material.particle_flag_align_y = true
		if dimension == 3:
			var mesh: QuadMesh = node.get("draw_pass_1")
			(mesh.material as StandardMaterial3D).billboard_mode = BaseMaterial3D.BILLBOARD_FIXED_Y
		else:
			node.set("texture", streak_texture())
	if rect and dimension == 2:
		node.set("texture", rect_texture())
	var raw_material: Dictionary = layer.get("material", {})
	for key: Variant in raw_material:
		var raw_value: Variant = raw_material[key]
		var made_err: Errors.McpError = batch.set_new(material, str(key), raw_value, "process_material:%s" % key)
		if made_err != null:
			node.free()
			return made_err
	if dimension == 3:
		var draw_mesh: Mesh = node.get("draw_pass_1")
		if draw_mesh is PrimitiveMesh and (draw_mesh as PrimitiveMesh).material is StandardMaterial3D:
			var draw_material: StandardMaterial3D = (draw_mesh as PrimitiveMesh).material
			if layer.get("soft", false) == true:
				draw_material.proximity_fade_enabled = true
				draw_material.proximity_fade_distance = 0.5 * s
			if layer.get("lit", false) == true:
				draw_material.shading_mode = BaseMaterial3D.SHADING_MODE_PER_PIXEL
			if draw_material.blend_mode == BaseMaterial3D.BLEND_MODE_ADD:
				# Fog on an additive quad adds the fog colour over its whole
				# square, which shows as a box in a foggy scene.
				draw_material.disable_fog = true
	var extent: float = Params.num(ParticleCommands.current_extent(node, "gpu", dimension))
	extent = maxf(extent, Params.num(layer.get("bounds", 0.0)) * s * (PIXELS if dimension == 2 else 1.0))
	var e: float = ceilf(maxf(extent, 0.1) * 110.0) / 100.0
	if dimension == 3:
		node.set("visibility_aabb", AABB(Vector3(-e, -e, -e), Vector3(2.0 * e, 2.0 * e, 2.0 * e)))
	else:
		node.set("visibility_rect", Rect2(-e, -e, 2.0 * e, 2.0 * e))
	return node


## A soft elongated dot for 2D streaks (sparks, rain): white, fading to the
## edges, twice as long as wide along y.
static func streak_texture() -> GradientTexture2D:
	var texture: GradientTexture2D = GradientTexture2D.new()
	texture.width = 16
	texture.height = 64
	texture.fill = GradientTexture2D.FILL_RADIAL
	texture.fill_from = Vector2(0.5, 0.5)
	texture.fill_to = Vector2(1.0, 0.5)
	var gradient: Gradient = Gradient.new()
	gradient.offsets = PackedFloat32Array([0.0, 0.45, 1.0])
	gradient.colors = PackedColorArray([Color(1, 1, 1, 1), Color(1, 1, 1, 0.5), Color(1, 1, 1, 0)])
	texture.gradient = gradient
	return texture


## A solid white strip twice as wide as high, for 2D confetti ("rect").
static func rect_texture() -> GradientTexture2D:
	var texture: GradientTexture2D = GradientTexture2D.new()
	texture.width = 64
	texture.height = 32
	var gradient: Gradient = Gradient.new()
	gradient.offsets = PackedFloat32Array([0.0, 1.0])
	gradient.colors = PackedColorArray([Color(1, 1, 1, 1), Color(1, 1, 1, 1)])
	texture.gradient = gradient
	return texture


# --- lights, meshes and the rest -----------------------------------------------------


static func _light(layer: Dictionary, context: Dictionary) -> Node:
	var s: float = context["scale"]
	var colour: Color = recolor(_parse_color(layer.get("color", "#ffffff")), layer, context["colours"])
	var energy: float = Params.num(layer.get("energy", 1.0)) * Params.num(context["intensity"])
	if context["one_shot"] and layer.get("rest_energy") != null:
		energy = Params.num(layer["rest_energy"])
	if context["dimension"] == 2:
		var light2d: PointLight2D = PointLight2D.new()
		light2d.texture = VfxTextures.gradient_2d({"fill": "radial", "from": [0.5, 0.5], "to": [1.0, 0.5], "width": 128, "height": 128, "colors": ["#ffffffff", "#ffffff60", "#ffffff00"], "offsets": [0.0, 0.35, 1.0]})
		light2d.color = colour
		light2d.energy = energy
		light2d.texture_scale = Params.num(layer.get("range", 2.0)) * PIXELS * s / 64.0
		light2d.blend_mode = Light2D.BLEND_MODE_ADD
		return light2d
	var light: OmniLight3D = OmniLight3D.new()
	light.light_color = colour
	light.light_energy = energy
	light.omni_range = Params.num(layer.get("range", 4.0)) * s
	light.omni_attenuation = Params.num(layer.get("attenuation", 1.0))
	light.shadow_enabled = layer.get("shadows", false) == true
	light.light_specular = Params.num(layer.get("specular", 0.5))
	return light


## A ShaderMaterial for a library template with the layer's parameters:
## colours recoloured, intensities scaled.
static func shader_material(layer: Dictionary, context: Dictionary) -> Variant:
	var template_name: String = str(layer.get("shader", ""))
	var shaders: Dictionary = context["shaders"]
	if not shaders.has(template_name):
		return Errors.internal("The recipe layer %s needs the shader %s, which was not prepared." % [layer["name"], template_name])
	var prepared: Dictionary = shaders[template_name]
	var material: ShaderMaterial = ShaderMaterial.new()
	material.shader = prepared["shader"]
	var textures: Dictionary = prepared["textures"]
	for uniform: Variant in textures:
		material.set_shader_parameter(str(uniform), textures[uniform])
	var colour_params: Array = layer.get("color_params", [])
	var intensity_params: Array = layer.get("intensity_params", [])
	var params: Dictionary = layer.get("params", {})
	for key: Variant in params:
		var name: String = str(key)
		var raw: Variant = params[key]
		var value: Variant = raw
		if colour_params.has(name):
			value = recolor(_parse_color(raw), layer, context["colours"])
		elif raw is Array:
			var list: Array = raw
			if list.size() == 2:
				value = Vector2(Params.num(list[0]), Params.num(list[1]))
			elif list.size() == 3:
				value = Vector3(Params.num(list[0]), Params.num(list[1]), Params.num(list[2]))
			else:
				value = Vector4(Params.num(list[0]), Params.num(list[1]), Params.num(list[2]), Params.num(list[3]))
		elif raw is float or raw is int:
			value = Params.num(raw)
			if intensity_params.has(name):
				value = Params.num(raw) * Params.num(context["intensity"])
		material.set_shader_parameter(name, value)
	return material


static func _mesh(layer: Dictionary, context: Dictionary) -> Variant:
	var spec: Dictionary = layer.get("mesh", {"type": "quad"})
	var mesh: PrimitiveMesh = null
	match str(spec.get("type", "quad")):
		"quad":
			var quad: QuadMesh = QuadMesh.new()
			var size: Array = spec.get("size", [1.0, 1.0])
			quad.size = Vector2(Params.num(size[0]), Params.num(size[1]))
			if spec.has("orientation"):
				quad.orientation = {"x": PlaneMesh.FACE_X, "y": PlaneMesh.FACE_Y, "z": PlaneMesh.FACE_Z}.get(str(spec["orientation"]), PlaneMesh.FACE_Z)
			mesh = quad
		"sphere":
			var sphere: SphereMesh = SphereMesh.new()
			sphere.radius = Params.num(spec.get("radius", 0.5))
			sphere.height = sphere.radius * 2.0
			sphere.radial_segments = int(Params.num(spec.get("segments", 32)))
			sphere.rings = int(Params.num(spec.get("rings", 16)))
			mesh = sphere
		"cylinder":
			var cylinder: CylinderMesh = CylinderMesh.new()
			cylinder.top_radius = Params.num(spec.get("top_radius", 0.5))
			cylinder.bottom_radius = Params.num(spec.get("bottom_radius", 0.5))
			cylinder.height = Params.num(spec.get("height", 1.0))
			cylinder.cap_top = spec.get("caps", false) == true
			cylinder.cap_bottom = spec.get("caps", false) == true
			cylinder.radial_segments = int(Params.num(spec.get("segments", 32)))
			cylinder.rings = 1
			mesh = cylinder
		"torus":
			var torus: TorusMesh = TorusMesh.new()
			torus.inner_radius = Params.num(spec.get("inner_radius", 0.4))
			torus.outer_radius = Params.num(spec.get("outer_radius", 0.5))
			mesh = torus
		_:
			return Errors.internal("Unknown mesh type %s in a recipe." % spec.get("type", ""))
	var node: MeshInstance3D = MeshInstance3D.new()
	node.mesh = mesh
	node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var material: Variant = shader_material(layer, context)
	if material is Errors.McpError:
		node.free()
		return material
	node.material_override = material
	node.scale = Vector3.ONE * Params.num(layer.get("scale", 1.0)) * Params.num(context["scale"])
	if layer.has("visible"):
		node.visible = layer["visible"] == true
	# Shaders that move vertices or grow with an animation need room.
	node.extra_cull_margin = Params.num(layer.get("cull_margin", 0.0)) * Params.num(context["scale"])
	return node


static func _decal(layer: Dictionary, context: Dictionary) -> Node:
	var s: float = context["scale"]
	var decal: Decal = Decal.new()
	var size: Array = layer.get("size", [2.0, 1.0, 2.0])
	decal.size = Vector3(Params.num(size[0]), Params.num(size[1]), Params.num(size[2])) * s
	decal.texture_albedo = VfxTextures.make(layer.get("texture", {"type": "gradient", "fill": "radial", "from": [0.5, 0.5], "to": [1.0, 0.5], "colors": ["#000000e6", "#00000000"]}))
	decal.modulate = recolor(_parse_color(layer.get("color", "#ffffff")), layer, context["colours"])
	decal.albedo_mix = Params.num(layer.get("albedo_mix", 1.0))
	decal.upper_fade = Params.num(layer.get("upper_fade", 0.3))
	decal.lower_fade = Params.num(layer.get("lower_fade", 0.3))
	decal.cull_mask = 0xFFFFF
	return decal


static func _fog_volume(layer: Dictionary, context: Dictionary) -> Node:
	var s: float = context["scale"]
	var fog: FogVolume = FogVolume.new()
	var size: Array = layer.get("size", [4.0, 1.5, 4.0])
	fog.size = Vector3(Params.num(size[0]), Params.num(size[1]), Params.num(size[2])) * s
	fog.shape = RenderingServer.FOG_VOLUME_SHAPE_ELLIPSOID if str(layer.get("shape", "box")) == "ellipsoid" else RenderingServer.FOG_VOLUME_SHAPE_BOX
	var material: FogMaterial = FogMaterial.new()
	material.density = Params.num(layer.get("density", 1.0))
	material.albedo = recolor(_parse_color(layer.get("color", "#ffffff")), layer, context["colours"])
	material.emission = recolor(_parse_color(layer.get("emission", "#000000")), layer, context["colours"]) * Params.num(context["intensity"])
	material.height_falloff = Params.num(layer.get("height_falloff", 0.0))
	material.edge_fade = Params.num(layer.get("edge_fade", 0.3))
	if layer.has("noise"):
		material.density_texture = _noise_3d(layer["noise"])
	fog.material = material
	return fog


static func _noise_3d(spec_value: Variant) -> NoiseTexture3D:
	var spec: Dictionary = spec_value
	var texture: NoiseTexture3D = NoiseTexture3D.new()
	texture.width = int(Params.num(spec.get("size", 64)))
	texture.height = texture.width
	texture.depth = texture.width
	texture.seamless = true
	var source: FastNoiseLite = FastNoiseLite.new()
	source.frequency = Params.num(spec.get("frequency", 0.05))
	source.fractal_octaves = int(Params.num(spec.get("octaves", 3)))
	texture.noise = source
	return texture


static func _sprite(layer: Dictionary, context: Dictionary) -> Variant:
	var s: float = context["scale"]
	var sprite: Sprite2D = Sprite2D.new()
	var made: Variant = VfxTextures.make(layer.get("texture", {"type": "gradient", "fill": "radial", "from": [0.5, 0.5], "to": [1.0, 0.5], "colors": ["#ffffffff", "#ffffff00"]}))
	if made is Errors.McpError:
		sprite.free()
		return made
	sprite.texture = made
	var size_metres: float = Params.num(layer.get("size", 1.0))
	var made_texture: Texture2D = made
	var texture_size: Vector2 = made_texture.get_size()
	sprite.scale = Vector2.ONE * size_metres * PIXELS * s / maxf(texture_size.x, 1.0)
	sprite.self_modulate = recolor(_parse_color(layer.get("color", "#ffffff")), layer, context["colours"])
	if layer.has("shader"):
		var material: Variant = shader_material(layer, context)
		if material is Errors.McpError:
			sprite.free()
			return material
		sprite.material = material
	elif str(layer.get("blend", "mix")) == "add":
		var canvas_material: CanvasItemMaterial = CanvasItemMaterial.new()
		canvas_material.blend_mode = CanvasItemMaterial.BLEND_MODE_ADD
		sprite.material = canvas_material
	if layer.has("visible"):
		sprite.visible = layer["visible"] == true
	return sprite


# --- animation -----------------------------------------------------------------------


## An AnimationPlayer with the recipe's "play" animation and a RESET
## animation holding the rest values (which the saved scene also has).
static func _animation(spec_value: Variant, root: Node, context: Dictionary) -> Variant:
	var spec: Dictionary = spec_value
	var t: float = context["time"]
	var s: float = context["scale"]
	var intensity: float = context["intensity"]
	var play: Animation = Animation.new()
	var reset: Animation = Animation.new()
	var loop: bool = spec.get("loop", false) == true
	play.length = Params.num(spec.get("length", 1.0)) * t
	play.loop_mode = Animation.LOOP_LINEAR if loop else Animation.LOOP_NONE
	reset.length = 0.001
	for raw_track: Variant in spec.get("tracks", []):
		var track: Dictionary = raw_track
		var layer_name: String = str(track["layer"])
		var node: Node = root.get_node_or_null(NodePath(layer_name))
		if node == null:
			# A layer left out (an optional part or a renderer fallback).
			continue
		var property: String = str(track["property"])
		var path: String = "%s:%s" % [layer_name, _track_property(node, property)]
		var mode: String = str(track.get("scale", "none"))
		var keys: Array = track.get("keys", [])
		var index: int = play.add_track(Animation.TYPE_VALUE)
		play.track_set_path(index, NodePath(path))
		play.track_set_interpolation_type(index, Animation.INTERPOLATION_CUBIC if track.get("smooth", false) == true else Animation.INTERPOLATION_LINEAR)
		var rest: Variant = null
		var base_scale: Variant = null
		if property == "scale" and node is Node2D:
			# Scale keys are factors of the size the layer has.
			var flat: Node2D = node
			base_scale = flat.scale
		elif property == "scale" and node is Node3D:
			var spatial: Node3D = node
			base_scale = spatial.scale
		for raw_key: Variant in keys:
			var key: Array = raw_key
			var value: Variant = _track_value(key[1], mode, s, intensity, node, track, context)
			if base_scale != null:
				value = _scaled(value, base_scale)
			play.track_insert_key(index, Params.num(key[0]) * t, value)
		var rest_key: Array = keys[0] if loop else keys[keys.size() - 1]
		var rest_raw: Variant = track.get("rest", rest_key[1])
		rest = _track_value(rest_raw, mode, s, intensity, node, track, context)
		if base_scale != null:
			rest = _scaled(rest, base_scale)
		var reset_index: int = reset.add_track(Animation.TYPE_VALUE)
		reset.track_set_path(reset_index, NodePath(path))
		reset.track_insert_key(reset_index, 0.0, rest)
		# The saved scene holds the rest value.
		node.set_indexed(NodePath(_track_property(node, property)), rest)
	var library: AnimationLibrary = AnimationLibrary.new()
	library.add_animation(ANIMATION, play)
	library.add_animation(RESET, reset)
	var player: AnimationPlayer = AnimationPlayer.new()
	player.name = "AnimationPlayer"
	player.add_animation_library("", library)
	player.set_meta(META_ROLE, "animation")
	return player


static func _scaled(value: Variant, base: Variant) -> Variant:
	if base is Vector3:
		var base_3d: Vector3 = base
		if value is Vector3:
			var vector_3d: Vector3 = value
			return vector_3d * base_3d
		return base_3d * Params.num(value)
	var base_vector: Vector2 = base
	if value is Vector2:
		var vector: Vector2 = value
		return vector * base_vector
	return base_vector * Params.num(value)


## The node property a track names: "shader:<uniform>" is the uniform of the
## node's material.
static func _track_property(node: Node, property: String) -> String:
	if property.begins_with("shader:"):
		var uniform: String = property.trim_prefix("shader:")
		if node is CanvasItem:
			return "material:shader_parameter/%s" % uniform
		return "material_override:shader_parameter/%s" % uniform
	return property


## A key value: numbers, [x, y(, z)] vectors (2D positions in metres, y up)
## and colours, scaled by the track's mode (length, intensity, none).
static func _track_value(raw: Variant, mode: String, s: float, intensity: float, node: Node, track: Dictionary, context: Dictionary) -> Variant:
	var factor: float = 1.0
	if mode == "length":
		factor = s
	elif mode == "intensity":
		factor = intensity
	if raw is String:
		return recolor(_parse_color(raw), track, context["colours"])
	if raw is Array:
		var list: Array = raw
		if list.size() == 4:
			return Color(Params.num(list[0]), Params.num(list[1]), Params.num(list[2]), Params.num(list[3]))
		if node is Node2D:
			var pixels: float = PIXELS if str(track["property"]) == "position" else 1.0
			var y_sign: float = -1.0 if str(track["property"]) == "position" else 1.0
			return Vector2(Params.num(list[0]), y_sign * Params.num(list[1])) * factor * pixels
		return Vector3(Params.num(list[0]), Params.num(list[1]), Params.num(list[2])) * factor
	if raw is bool:
		return raw
	return Params.num(raw) * factor


## The seconds a one-shot effect lasts (the controller's duration), or the
## longest particle life of a looping one.
static func total_duration(root: Node, recipe: Dictionary, context: Dictionary) -> float:
	var longest: float = 0.0
	for node: Node in root.get_children():
		if node is GPUParticles3D or node is GPUParticles2D:
			var lifetime: float = node.get("lifetime")
			var explosiveness: float = node.get("explosiveness")
			if context["one_shot"]:
				# The last particle is born lifetime * (1 - explosiveness) in.
				longest = maxf(longest, lifetime * (1.0 - explosiveness) + lifetime)
			else:
				longest = maxf(longest, lifetime)
	if recipe.has("animation"):
		var spec: Dictionary = recipe["animation"]
		longest = maxf(longest, Params.num(spec.get("length", 0.0)) * Params.num(context["time"]))
	if longest <= 0.0:
		# Nothing that ends (a FogVolume alone): the recipe's own cycle.
		longest = Params.num(recipe.get("duration", 1.0)) * Params.num(context["time"])
	return snappedf(longest, 0.01)
