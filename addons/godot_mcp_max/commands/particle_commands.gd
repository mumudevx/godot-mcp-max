@tool
extends RefCounted
## Particle tools: create_particles, set_particle_material,
## set_particle_color_gradient, apply_particle_preset, get_particle_info.
##
## They work on GPUParticles3D/2D and CPUParticles3D/2D. The friendly keys
## of core/particle_settings.gd are written to the process material of GPU
## particles and to the node of CPU particles; results say which
## (written_to). A process material built into the scene is edited in the
## scene's history; one saved in its own file is edited in the editor's
## global history and saved (the file-material rules of set_shader_param),
## and then the call may change nothing else. Each call is one undo step.
##
## Making a system visible (what a new one gets): 3D particles draw a
## QuadMesh whose StandardMaterial3D uses particle billboarding, takes the
## vertex colour (the colour ramp and alpha of the process material) as
## albedo, is alpha-transparent and unshaded. 2D particles draw their
## texture tinted by the vertex colour; a new one gets a soft round
## GradientTexture2D, because without a texture each particle is one pixel.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const Paths := preload("res://addons/godot_mcp_max/core/paths.gd")
const SceneAccess := preload("res://addons/godot_mcp_max/core/scene_access.gd")
const ValueParser := preload("res://addons/godot_mcp_max/core/value_parser.gd")
const VariantCodec := preload("res://addons/godot_mcp_max/core/variant_codec.gd")
const ResourceFiles := preload("res://addons/godot_mcp_max/core/resource_files.gd")
const ShaderParams := preload("res://addons/godot_mcp_max/core/shader_params.gd")
const ShaderSource := preload("res://addons/godot_mcp_max/core/shader_source.gd")
const EditorUi := preload("res://addons/godot_mcp_max/core/editor_ui.gd")
const VisualBatch := preload("res://addons/godot_mcp_max/core/visual_batch.gd")
const ParticleSettings := preload("res://addons/godot_mcp_max/core/particle_settings.gd")
const OneShotGuard := preload("res://addons/godot_mcp_max/core/one_shot_guard.gd")
const ParticlePresets := preload("res://addons/godot_mcp_max/core/particle_presets.gd")
const LogBuffer := preload("res://addons/godot_mcp_max/core/log_buffer.gd")
const VisualSceneCommands := preload("res://addons/godot_mcp_max/commands/visual_scene_commands.gd")
const ShaderCommands := preload("res://addons/godot_mcp_max/commands/shader_commands.gd")

const DIMENSIONS: PackedStringArray = ["3d", "2d"]
const KINDS: PackedStringArray = ["gpu", "cpu"]
const BLENDS: PackedStringArray = ["mix", "add"]
const RAMP_TARGETS: Dictionary[String, String] = {"over_lifetime": "color_ramp", "initial": "color_initial_ramp"}
const ALPHA_FADES: PackedStringArray = ["in", "out", "in_out"]
const DRAW_KEYS: PackedStringArray = ["shape", "texture", "blend", "billboard", "size", "unshaded"]
const MAX_STOPS: int = 64
var _log_buffer: LogBuffer = null


func _init(log_buffer: LogBuffer) -> void:
	_log_buffer = log_buffer


func register(router: CommandRouter) -> void:
	router.register("create_particles", create_particles)
	router.register("set_particle_material", set_particle_material)
	router.register("set_particle_color_gradient", set_particle_color_gradient)
	router.register("apply_particle_preset", apply_particle_preset)
	router.register("get_particle_info", get_particle_info)


## Where a call writes: the settings target (process material or node) and
## the node. {"node", "object" (the object properties are planned on),
## "material" (the ParticleProcessMaterial or null for CPU), "live" (the
## object is in the scene), "file" (a saved material, file mode), "prefix"
## (property path prefix on the node for a live built-in material),
## "written_to"}.
class Target:
	extends RefCounted
	var node: Node
	var object: Object
	var material: Resource
	var live: bool
	var file: bool
	var prefix: String
	var written_to: String

	func put(batch: VisualBatch, property: String, raw: Variant, label: String, value_label: String) -> Errors.McpError:
		if not live:
			return batch.set_new(object, property, raw, label, value_label)
		if file:
			return batch.set_in_file(object as Resource, property, raw, label, value_label)
		return batch.set_live(node, prefix + property, raw, label, value_label)

	## The current value of a property of the settings object.
	func read(property: String) -> Variant:
		var holder: Object = node
		if material != null:
			holder = material
		return holder.get(property)


## {"root", "node", "kind", "dimension", "flags"} for a call on an existing
## particle node, or an error.
func _particle_node(params: Dictionary) -> Variant:
	var path_param: Variant = Params.required_string(params, "path")
	if path_param is Errors.McpError:
		return path_param
	var target: Variant = await SceneAccess.target(params, _log_buffer)
	if target is Errors.McpError:
		return target
	var info: Dictionary = target
	var root: Node = info["root"]
	var resolved: Variant = SceneAccess.resolve(root, str(path_param), "path")
	if resolved is Errors.McpError:
		return resolved
	var node: Node = resolved
	var kind: Array = ParticleSettings.kind_of(node)
	if kind.is_empty():
		return Errors.invalid_params(
			"%s is a %s, not a particle node." % [SceneAccess.node_path(root, node), node.get_class()],
			"The particle tools work on GPUParticles3D, GPUParticles2D, CPUParticles3D and CPUParticles2D; make one with create_particles."
		)
	return {"root": root, "node": node, "kind": kind[0], "dimension": kind[1], "flags": info["flags"]}


## The settings target of a particle node. With create, a GPU node without
## a ParticleProcessMaterial gets a new one (recorded in batch). Returns a
## Target or an error.
static func settings_target(batch: VisualBatch, node: Node, kind: String, node_live: bool, create: bool) -> Variant:
	var target: Target = Target.new()
	target.node = node
	if kind == "cpu":
		target.object = node
		target.live = node_live
		target.written_to = "node"
		return target
	target.written_to = "process_material"
	var current: Variant = node.get("process_material")
	if current is ShaderMaterial:
		var shader_material: ShaderMaterial = current
		return Errors.invalid_params(
			"The process material of %s is a ShaderMaterial (%s), so the particle settings do not apply to it." % [node.name, shader_material.shader.resource_path if shader_material.shader != null else "no shader"],
			"Set its uniforms with set_shader_param, or replace it: set_particle_material with shader, or apply_particle_preset (which puts a ParticleProcessMaterial back).",
			{"process_material": ShaderParams.summary(shader_material)}
		)
	if current is ParticleProcessMaterial:
		var material: ParticleProcessMaterial = current
		target.material = material
		var file: String = ResourceFiles.own_file(material, batch.root)
		if not node_live:
			target.object = material
			target.live = false
			return target
		if file.is_empty():
			target.object = node
			target.live = true
			target.prefix = "process_material:"
			return target
		var owner: Variant = ResourceFiles.file_owner(material, file, "process material", "give the node its own process material with add_resource")
		if owner is Errors.McpError:
			return owner
		var writable: Variant = Paths.check_writable(file)
		if writable is Errors.McpError:
			return writable
		var owner_resource: Resource = owner
		batch.begin_file(file, owner_resource)
		target.object = material
		target.live = true
		target.file = true
		return target
	if not create:
		return Errors.invalid_params(
			"%s has no ParticleProcessMaterial." % node.name,
			"set_particle_material or apply_particle_preset give it one."
		)
	var made: ParticleProcessMaterial = ParticleProcessMaterial.new()
	target.material = made
	target.object = made
	target.live = false
	if node_live:
		VisualSceneCommands._assign_object(batch, node, "process_material", made, "process_material")
	else:
		node.set("process_material", made)
	return target


## Writes friendly settings (a dictionary of friendly key to value) to a
## target. Returns null or an error; warnings collects keys the target lacks.
static func write_settings(batch: VisualBatch, target: Target, kind: String, dimension: int, settings: Dictionary, warnings: Array) -> Errors.McpError:
	for key: String in ParticleSettings.KEYS:
		if not settings.has(key):
			continue
		var values: Variant = ParticleSettings.values(key, settings[key], kind, dimension, warnings)
		if values is Errors.McpError:
			return values
		for item: Array in values:
			var err: Errors.McpError = target.put(batch, str(item[0]), item[1], str(item[0]), str(item[2]))
			if err != null:
				return err
	return null


static func _res(value: Variant) -> Resource:
	var resource: Resource = value
	return resource


static func _len(value: Variant) -> int:
	var list: Array = value
	return list.size()


static func _stop_dict(value: Variant) -> bool:
	var dict: Dictionary = value
	return dict.has("offset") and dict.has("color")


static func _key(value: Variant, key: String) -> Variant:
	var dict: Dictionary = value
	return dict.get(key)


static func _read_or_null(holder: Object, kind: String, dimension: int) -> Variant:
	if holder == null:
		return null
	return ParticleSettings.read(holder, kind, dimension)


# --- draw ------------------------------------------------------------------------


## The property that holds the draw mesh of a 3D particle node.
static func mesh_property(kind: String) -> String:
	return "draw_pass_1" if kind == "gpu" else "mesh"


## A new QuadMesh with a StandardMaterial3D that shows particle colours.
static func new_draw_mesh() -> QuadMesh:
	var mesh: QuadMesh = QuadMesh.new()
	mesh.size = Vector2(0.2, 0.2)
	var material: StandardMaterial3D = StandardMaterial3D.new()
	material.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	material.vertex_color_use_as_albedo = true
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mesh.material = material
	return mesh


## A new texture for a particle shape (ParticlePresets.SHAPES): a round
## white GradientTexture2D whose alpha follows the shape's profile, or (2D
## "square") a solid white one.
static func new_shape_texture(shape: String) -> GradientTexture2D:
	var spec: Dictionary = ParticlePresets.SHAPES[shape]
	var gradient: Gradient = Gradient.new()
	var texture: GradientTexture2D = GradientTexture2D.new()
	texture.width = ParticlePresets.DOT_TEXTURE_SIZE
	texture.height = ParticlePresets.DOT_TEXTURE_SIZE
	if spec.is_empty():
		gradient.offsets = PackedFloat32Array([0.0, 1.0])
		gradient.colors = PackedColorArray([Color(1, 1, 1, 1), Color(1, 1, 1, 1)])
	else:
		var offsets: Array = spec["offsets"]
		var alphas: Array = spec["alphas"]
		var colors: PackedColorArray = PackedColorArray()
		for alpha: Variant in alphas:
			colors.append(Color(1, 1, 1, ParticlePresets._f(alpha)))
		gradient.offsets = PackedFloat32Array(offsets)
		gradient.colors = colors
		texture.fill = GradientTexture2D.FILL_RADIAL
		texture.fill_from = Vector2(0.5, 0.5)
		texture.fill_to = Vector2(1.0, 0.5)
	texture.gradient = gradient
	return texture


## The shape (a ParticlePresets.SHAPES name) a texture was made for, or ""
## for any other texture.
static func shape_of(value: Variant) -> String:
	if not value is GradientTexture2D:
		return ""
	var texture: GradientTexture2D = value
	var gradient: Gradient = texture.gradient
	if gradient == null or texture.width != ParticlePresets.DOT_TEXTURE_SIZE or texture.height != ParticlePresets.DOT_TEXTURE_SIZE:
		return ""
	for name: String in ParticlePresets.SHAPES:
		var spec: Dictionary = ParticlePresets.SHAPES[name]
		var offsets: Array = [0.0, 1.0] if spec.is_empty() else spec["offsets"]
		var alphas: Array = [1.0, 1.0] if spec.is_empty() else spec["alphas"]
		var radial: bool = not spec.is_empty()
		if (texture.fill == GradientTexture2D.FILL_RADIAL) != radial or gradient.offsets.size() != offsets.size():
			continue
		if radial and (not texture.fill_from.is_equal_approx(Vector2(0.5, 0.5)) or not texture.fill_to.is_equal_approx(Vector2(1.0, 0.5))):
			continue
		var same: bool = true
		for i: int in offsets.size():
			var colour: Color = gradient.colors[i]
			if not is_equal_approx(gradient.offsets[i], ParticlePresets._f(offsets[i])) or not is_equal_approx(colour.a, ParticlePresets._f(alphas[i])) or not Color(colour.r, colour.g, colour.b).is_equal_approx(Color(1, 1, 1)):
				same = false
				break
		if same:
			return name
	return ""


## The texture for a shape: a built-in texture of that shape already used by
## a particle node of the scene (so the scene stores it once), else a new one.
static func shape_texture(root: Node, shape: String) -> GradientTexture2D:
	var nodes: Array[Node] = [root]
	nodes.append_array(root.find_children("*", "", true, false))
	for candidate: Node in nodes:
		if candidate != root and candidate.owner != root:
			continue
		if ParticleSettings.kind_of(candidate).is_empty():
			continue
		var textures: Array = [candidate.get("texture")] if candidate is CanvasItem else []
		var kind_dim: Array = ParticleSettings.kind_of(candidate)
		var properties: Array = []
		if kind_dim[0] == "cpu" and kind_dim[1] == 3:
			properties.append("mesh")
		elif kind_dim[0] == "gpu" and kind_dim[1] == 3:
			var passes: int = candidate.get("draw_passes")
			for i: int in passes:
				properties.append("draw_pass_%d" % (i + 1))
		for property: Variant in properties:
			var mesh_value: Variant = candidate.get(str(property))
			if mesh_value is PrimitiveMesh:
				var mesh: PrimitiveMesh = mesh_value
				if mesh.material is BaseMaterial3D:
					var material: BaseMaterial3D = mesh.material
					textures.append(material.albedo_texture)
		for texture: Variant in textures:
			if shape_of(texture) == shape and ResourceFiles.own_file(_res(texture), root).is_empty():
				return texture
	return new_shape_texture(shape)


## Applies draw settings ({"shape", "texture", "blend", "billboard", "size",
## "unshaded"}) to a particle node. fresh replaces the draw setup with the
## default one first (create_particles, presets). Returns null or an error.
static func write_draw(batch: VisualBatch, node: Node, kind: String, dimension: int, node_live: bool, draw_value: Variant, fresh: bool, warnings: Array) -> Errors.McpError:
	var draw: Dictionary = draw_value
	for key: Variant in draw:
		if not DRAW_KEYS.has(str(key)):
			return Errors.invalid_params("draw has no key %s; keys: %s." % [key, ", ".join(DRAW_KEYS)])
	if draw.has("shape") and not ParticlePresets.SHAPES.has(str(draw["shape"])):
		return Errors.invalid_params("draw.shape must be one of: %s." % ", ".join(PackedStringArray(ParticlePresets.SHAPES.keys())), "Or pass draw.texture with a texture file.", {"allowed": ParticlePresets.SHAPES.keys()})
	if draw.has("shape") and draw.has("texture"):
		return Errors.invalid_params("Pass draw.shape or draw.texture, not both: a shape is a texture made for you.")
	if draw.has("blend") and not BLENDS.has(str(draw["blend"])):
		return Errors.invalid_params("draw.blend must be mix or add.", "", {"allowed": Array(BLENDS)})
	for key: String in ["billboard", "unshaded"]:
		if draw.has(key) and not draw[key] is bool:
			return Errors.invalid_params("draw.%s must be true or false." % key)
	if dimension == 2:
		return _write_draw_2d(batch, node, node_live, draw, fresh, warnings)
	return _write_draw_3d(batch, node, kind, node_live, draw, fresh, warnings)


static func _write_draw_3d(batch: VisualBatch, node: Node, kind: String, node_live: bool, draw: Dictionary, fresh: bool, warnings: Array) -> Errors.McpError:
	var property: String = mesh_property(kind)
	var mesh: Mesh = node.get(property)
	var material: Material = null
	if mesh is PrimitiveMesh:
		material = (mesh as PrimitiveMesh).material
	var mesh_file: String = ResourceFiles.own_file(mesh, batch.root) if mesh != null else ""
	var material_file: String = ResourceFiles.own_file(material, batch.root) if material != null else ""
	var editable: bool = mesh is PrimitiveMesh and mesh_file.is_empty() and material is BaseMaterial3D and material_file.is_empty()
	if not fresh and not draw.is_empty() and (not mesh_file.is_empty() or not material_file.is_empty()):
		var file: String = mesh_file if not mesh_file.is_empty() else material_file
		return Errors.invalid_params(
			"The draw mesh of %s (or its material) is saved in its own file (%s); changing it here would change every scene that uses the file." % [node.name, file],
			"Change the file with edit_resource, or leave draw out.",
			{"resource": file}
		)
	var values: Array = []
	if draw.has("size"):
		var size: Variant = draw["size"]
		if size is float or size is int:
			values.append(["size", [size, size], "draw.size"])
		else:
			values.append(["size", size, "draw.size"])
	if draw.has("texture"):
		values.append(["material:albedo_texture", draw["texture"], "draw.texture"])
	if draw.has("blend"):
		values.append(["material:blend_mode", draw["blend"], "draw.blend"])
	if draw.has("billboard"):
		values.append(["material:billboard_mode", "particle_billboard" if draw["billboard"] == true else "disabled", "draw.billboard"])
	if draw.has("unshaded"):
		values.append(["material:shading_mode", "unshaded" if draw["unshaded"] == true else "per_pixel", "draw.unshaded"])
	# The texture of a shape ("square" is none); a fresh draw setup without
	# a texture gets the default shape.
	var shape: String = str(draw.get("shape", ""))
	if shape.is_empty() and fresh and not draw.has("texture"):
		shape = ParticlePresets.DEFAULT_SHAPE
	var shape_tex: GradientTexture2D = null
	if not shape.is_empty() and shape != "square":
		shape_tex = shape_texture(batch.root, shape)
	if fresh or not editable:
		if not fresh and mesh != null and draw.is_empty():
			return null
		var made: QuadMesh = new_draw_mesh()
		(made.material as StandardMaterial3D).albedo_texture = shape_tex
		for item: Array in values:
			var err: Errors.McpError = batch.set_new(made, str(item[0]), item[1], "%s:%s" % [property, item[0]], str(item[2]))
			if err != null:
				return err
		if mesh != null and not fresh:
			warnings.append("The draw mesh of %s was a %s without a StandardMaterial3D; it was replaced by a QuadMesh with a particle material." % [node.name, mesh.get_class()])
		if node_live:
			VisualSceneCommands._assign_object(batch, node, property, made, property)
		else:
			node.set(property, made)
		return null
	if draw.has("size") and not mesh is QuadMesh:
		warnings.append("draw.size sets the size of a QuadMesh; the draw mesh is a %s, so it was not set." % mesh.get_class())
		values = values.filter(func(item: Array) -> bool: return item[0] != "size")
	for item: Array in values:
		var err: Errors.McpError = null
		if node_live:
			err = batch.set_live(node, "%s:%s" % [property, item[0]], item[1], "%s:%s" % [property, item[0]], str(item[2]))
		else:
			err = batch.set_new(mesh, str(item[0]), item[1], "%s:%s" % [property, item[0]], str(item[2]))
		if err != null:
			return err
	if not shape.is_empty():
		var label: String = "%s:material:albedo_texture" % property
		if node_live:
			batch.assign(material, "albedo_texture", shape_tex, label)
		else:
			(material as BaseMaterial3D).albedo_texture = shape_tex
	return null


static func _write_draw_2d(batch: VisualBatch, node: Node, node_live: bool, draw: Dictionary, fresh: bool, warnings: Array) -> Errors.McpError:
	for key: String in ["billboard", "size"]:
		if draw.has(key):
			warnings.append("draw.%s applies to 3D particles; 2D particles draw their texture (scale them with the scale setting)." % key)
	var put: Callable = func(property: String, raw: Variant, label: String) -> Errors.McpError:
		if node_live:
			return batch.set_live(node, property, raw, property, label)
		return batch.set_new(node, property, raw, property, label)
	var err: Errors.McpError = null
	var shape: String = str(draw.get("shape", ""))
	if shape.is_empty() and fresh and not draw.has("texture") and node.get("texture") == null:
		shape = ParticlePresets.DEFAULT_SHAPE
	if draw.has("texture"):
		err = put.call("texture", draw["texture"], "draw.texture")
	elif not shape.is_empty():
		var texture: GradientTexture2D = shape_texture(batch.root, shape)
		if node_live:
			batch.assign(node, "texture", texture, "texture")
		else:
			node.set("texture", texture)
	if err != null:
		return err
	var wants_material: bool = draw.has("blend") or draw.has("unshaded")
	if not wants_material:
		return null
	var material: Variant = node.get("material")
	var material_values: Array = []
	if draw.has("blend"):
		material_values.append(["blend_mode", draw["blend"], "draw.blend"])
	if draw.has("unshaded"):
		material_values.append(["light_mode", "unshaded" if draw["unshaded"] == true else "normal", "draw.unshaded"])
	if material is CanvasItemMaterial and ResourceFiles.own_file(_res(material), batch.root).is_empty():
		for item: Array in material_values:
			err = put.call("material:%s" % item[0], item[1], str(item[2]))
			if err != null:
				return err
		return null
	if material != null and not fresh:
		var held: Resource = material
		var file: String = ResourceFiles.own_file(held, batch.root)
		if not file.is_empty():
			return Errors.invalid_params(
				"The material of %s is saved in its own file (%s)." % [node.name, file],
				"Change the file with edit_resource.",
				{"resource": file}
			)
		return Errors.invalid_params(
			"The material of %s is a %s; draw.blend and draw.unshaded set a CanvasItemMaterial." % [node.name, held.get_class()],
			"Clear the material with update_property first, or leave blend and unshaded out."
		)
	var made: CanvasItemMaterial = CanvasItemMaterial.new()
	for item: Array in material_values:
		err = batch.set_new(made, str(item[0]), item[1], "material:%s" % item[0], str(item[2]))
		if err != null:
			return err
	if node_live:
		VisualSceneCommands._assign_object(batch, node, "material", made, "material")
	else:
		node.set("material", made)
	return null


## A summary of how a particle node draws: one entry per draw pass (3D) or
## the texture and material (2D).
static func draw_summary(node: Node, kind: String, dimension: int) -> Array:
	var out: Array = []
	if dimension == 2:
		var entry: Dictionary = {"texture": null, "material": null}
		var texture: Variant = node.get("texture")
		if texture is Texture2D:
			entry["texture"] = VisualSceneCommands.summary(_res(texture))
		entry["shape"] = _shape_name(texture, 2)
		var material: Variant = node.get("material")
		if material is Material:
			entry["material"] = VisualSceneCommands.summary(_res(material))
			if material is CanvasItemMaterial:
				var canvas: CanvasItemMaterial = material
				entry["blend"] = ["mix", "add", "subtract", "multiply", "premultiplied_alpha"][canvas.blend_mode]
				entry["unshaded"] = canvas.light_mode == CanvasItemMaterial.LIGHT_MODE_UNSHADED
		else:
			entry["blend"] = "mix"
		out.append(entry)
		return out
	var meshes: Array = []
	if kind == "gpu":
		var passes: int = node.get("draw_passes")
		for i: int in passes:
			meshes.append(["draw_pass_%d" % (i + 1), node.get("draw_pass_%d" % (i + 1))])
	else:
		meshes.append(["mesh", node.get("mesh")])
	for pair: Array in meshes:
		var entry: Dictionary = {"pass": pair[0], "mesh": null}
		var mesh_value: Variant = pair[1]
		if mesh_value is Mesh:
			var mesh: Mesh = mesh_value
			entry["mesh"] = VisualSceneCommands.summary(mesh)
			if mesh is QuadMesh:
				entry["size"] = VariantCodec.encode(mesh.get("size"))
			var material: Material = null
			if mesh is PrimitiveMesh:
				material = mesh.get("material")
			elif mesh.get_surface_count() > 0:
				material = mesh.surface_get_material(0)
			if material == null and node is GeometryInstance3D:
				material = (node as GeometryInstance3D).material_override
			entry["material"] = VisualSceneCommands.summary_or_null(material)
			if material is BaseMaterial3D:
				var base: BaseMaterial3D = material
				entry["billboard"] = base.billboard_mode == BaseMaterial3D.BILLBOARD_PARTICLES
				entry["vertex_color"] = base.vertex_color_use_as_albedo
				entry["transparency"] = base.transparency != BaseMaterial3D.TRANSPARENCY_DISABLED
				entry["unshaded"] = base.shading_mode == BaseMaterial3D.SHADING_MODE_UNSHADED
				entry["blend"] = ["mix", "add", "subtract", "multiply", "premultiplied_alpha"][base.blend_mode]
				if base.albedo_texture != null:
					entry["texture"] = VisualSceneCommands.summary(base.albedo_texture)
				entry["shape"] = _shape_name(base.albedo_texture, 3)
		out.append(entry)
	return out


## The draw.shape of a texture as get_particle_info reports it: a shape
## name, "square" for no texture in 3D, "custom" for any other texture,
## "none" for a 2D node without a texture.
static func _shape_name(texture: Variant, dimension: int) -> String:
	if texture == null:
		return "square" if dimension == 3 else "none"
	var shape: String = shape_of(texture)
	if shape == "square" and dimension == 3:
		return "custom"
	return shape if not shape.is_empty() else "custom"


## Warnings when the draw setup of a 3D particle node would not show the
## colours of the colour ramp (or their alpha).
static func colour_warnings(node: Node, kind: String, dimension: int, needs_alpha: bool) -> Array:
	var out: Array = []
	if dimension == 2:
		return out
	var summary: Array = draw_summary(node, kind, dimension)
	if summary.is_empty():
		return out
	var first: Dictionary = summary[0]
	if first["mesh"] == null:
		out.append("%s has no draw mesh, so nothing is drawn; set_particle_material with draw gives it one." % node.name)
	elif first.get("material") == null:
		out.append("The draw mesh of %s has no material; the default material ignores vertex colours, so the colour ramp does not show." % node.name)
	elif first.has("vertex_color") and first["vertex_color"] == false:
		out.append("The draw material of %s does not use vertex colours as albedo (vertex_color_use_as_albedo), so the colour ramp does not show." % node.name)
	elif not first.has("vertex_color"):
		out.append("The draw material of %s is not a StandardMaterial3D; the colour ramp shows only if its shader uses COLOR." % node.name)
	if needs_alpha and first.has("transparency") and first["transparency"] == false:
		out.append("The draw material of %s is not transparent, so the alpha of the colour ramp does not show." % node.name)
	return out


# --- colour ramps ----------------------------------------------------------------


## Parses colors (a list of colours, or of {"offset", "color"}) into stops
## [[offset, Color]] sorted by offset, with alpha_fade applied. Returns the
## stops or an error.
static func parse_stops(raw: Variant, alpha_fade: String) -> Variant:
	if not raw is Array or _len(raw) == 0:
		return Errors.invalid_params("colors must be a non-empty list of colours, or of {\"offset\", \"color\"}.")
	var items: Array = raw
	if items.size() > MAX_STOPS:
		return Errors.invalid_params("colors may hold at most %d stops." % MAX_STOPS)
	var with_offsets: bool = items[0] is Dictionary
	var stops: Array = []
	for i: int in items.size():
		var item: Variant = items[i]
		var color_raw: Variant = item
		var offset: float = 0.0 if items.size() == 1 else float(i) / float(items.size() - 1)
		if with_offsets:
			if not item is Dictionary or not _stop_dict(item):
				return Errors.invalid_params("colors[%d] must be {\"offset\", \"color\"} like the first stop." % i)
			var dict: Dictionary = item
			if not (dict["offset"] is float or dict["offset"] is int):
				return Errors.invalid_params("colors[%d].offset must be a number from 0 to 1." % i)
			offset = Params.num(dict["offset"])
			if offset < 0.0 or offset > 1.0:
				return Errors.invalid_params("colors[%d].offset must be from 0 to 1." % i)
			color_raw = dict["color"]
		elif item is Dictionary:
			return Errors.invalid_params("colors[%d]: give every stop as a colour, or every stop as {\"offset\", \"color\"}." % i)
		var parsed: Dictionary = ValueParser.parse(color_raw, TYPE_COLOR, PROPERTY_HINT_NONE, "", "colors[%d]" % i)
		if not parsed["ok"]:
			return ValueParser.to_error(parsed, "colors[%d]" % i)
		stops.append([offset, parsed["value"]])
	stops.sort_custom(func(a: Array, b: Array) -> bool: return Params.num(a[0]) < Params.num(b[0]))
	if alpha_fade.is_empty():
		return stops
	if stops.size() < 2:
		return Errors.invalid_params("alpha_fade needs at least two colours.")
	if alpha_fade == "in_out" and stops.size() == 2:
		var a: Color = stops[0][1]
		var b: Color = stops[1][1]
		var middle: float = (Params.num(stops[0][0]) + Params.num(stops[1][0])) / 2.0
		stops.insert(1, [middle, a.lerp(b, 0.5)])
	if alpha_fade == "in" or alpha_fade == "in_out":
		var first: Color = stops[0][1]
		stops[0] = [stops[0][0], Color(first.r, first.g, first.b, 0.0)]
	if alpha_fade == "out" or alpha_fade == "in_out":
		var last: Color = stops[stops.size() - 1][1]
		stops[stops.size() - 1] = [stops[stops.size() - 1][0], Color(last.r, last.g, last.b, 0.0)]
	return stops


## Writes a colour ramp (stops from parse_stops) to property (color_ramp or
## color_initial_ramp) of a target. Returns {"replaced"} or an error.
static func write_ramp(batch: VisualBatch, target: Target, kind: String, property: String, stops_value: Variant, warnings: Array) -> Variant:
	var stops: Array = stops_value
	var offsets: Array = []
	var colors: Array = []
	for stop: Array in stops:
		offsets.append(stop[0])
		var color: Color = stop[1]
		colors.append(VariantCodec.encode(color))
	var gradient_raw: Dictionary = {"$new": "Gradient", "properties": {"offsets": offsets, "colors": colors}}
	var current: Variant = target.read(property)
	var replaced: bool = current != null
	var gradient: Gradient = null
	var path_to_gradient: String = ""
	if kind == "gpu" and current is GradientTexture1D:
		var texture: GradientTexture1D = current
		gradient = texture.gradient
		path_to_gradient = "%s:gradient" % property
		if ResourceFiles.own_file(texture, batch.root) != "":
			gradient = null
	elif kind == "cpu" and current is Gradient:
		gradient = current
		path_to_gradient = property
	if gradient != null and ResourceFiles.own_file(gradient, batch.root).is_empty():
		var err: Errors.McpError = target.put(batch, "%s:offsets" % path_to_gradient, offsets, "%s:offsets" % path_to_gradient, "colors")
		if err == null:
			err = target.put(batch, "%s:colors" % path_to_gradient, colors, "%s:colors" % path_to_gradient, "colors")
		if err != null:
			return err
		return {"replaced": replaced}
	if current is Resource and not ResourceFiles.own_file(_res(current), batch.root).is_empty():
		warnings.append("The old colour ramp was saved in its own file (%s); it was replaced by a new one built into the scene, and the file was not changed." % _res(current).resource_path)
	var raw: Variant = gradient_raw
	if kind == "gpu":
		raw = {"$new": "GradientTexture1D", "properties": {"gradient": gradient_raw}}
	var put_err: Errors.McpError = target.put(batch, property, raw, property, "colors")
	if put_err != null:
		return put_err
	return {"replaced": replaced}


static func stops_json(stops_value: Variant) -> Array:
	var stops: Array = stops_value
	var out: Array = []
	for stop: Array in stops:
		var color: Color = stop[1]
		out.append({"offset": stop[0], "color": VariantCodec.encode(color)})
	return out


# --- visibility ------------------------------------------------------------------


## Sets the visibility bounds of a GPU particle node to a box of half extent
## around the emitter. Returns the encoded bounds, or null for CPU particles.
static func write_visibility(batch: VisualBatch, node: Node, kind: String, dimension: int, node_live: bool, extent: float) -> Variant:
	if kind != "gpu":
		return null
	# 10% room over the estimate, rounded up to centimetres (or pixels / 100).
	var e: float = ceilf(maxf(extent, 0.1) * 110.0) / 100.0
	var property: String = "visibility_aabb" if dimension == 3 else "visibility_rect"
	var raw: String = "AABB(%s, %s, %s, %s, %s, %s)" % [-e, -e, -e, 2.0 * e, 2.0 * e, 2.0 * e] if dimension == 3 else "Rect2(%s, %s, %s, %s)" % [-e, -e, 2.0 * e, 2.0 * e]
	var err: Errors.McpError = batch.set_value(node, node_live, property, raw, property, "visibility")
	if err != null:
		return err
	return raw


## The half extent the particles of a node move through, from its current
## settings (null for a ShaderMaterial process material).
static func current_extent(node: Node, kind: String, dimension: int) -> Variant:
	var holder: Object = node
	if kind == "gpu":
		var material: Variant = node.get("process_material")
		if not material is ParticleProcessMaterial:
			return null
		holder = material
	var settings: Dictionary = ParticleSettings.read(holder, kind, dimension)
	var lifetime: float = Params.num(node.get("lifetime"))
	var scale_range: Array = settings.get("scale", [1.0, 1.0])
	var scale: float = maxf(Params.num(scale_range[0]), Params.num(scale_range[1]))
	var size: float = scale
	if dimension == 3:
		var mesh: Variant = node.get(mesh_property(kind))
		if mesh is Mesh:
			var draw_mesh: Mesh = mesh
			var box: AABB = draw_mesh.get_aabb()
			size = scale * box.size.length() / 2.0
	else:
		var texture: Variant = node.get("texture")
		if texture is Texture2D:
			var draw_texture: Texture2D = texture
			size = scale * draw_texture.get_size().length() / 2.0
	return ParticlePresets.motion_extent(settings, lifetime, size)


static func visibility_value(node: Node, kind: String, dimension: int) -> Variant:
	if kind != "gpu":
		return null
	return VariantCodec.encode(node.get("visibility_aabb" if dimension == 3 else "visibility_rect"))


## Grows the visibility bounds of a GPU particle node so they hold the
## motion of its current settings (with the room write_visibility leaves),
## keeping any part of the old bounds. Does nothing (returns null) when the
## bounds already hold it or the motion cannot be estimated; returns the new
## encoded bounds, or an error.
static func fit_visibility(batch: VisualBatch, node: Node, kind: String, dimension: int) -> Variant:
	if kind != "gpu" or visibility_warning(node, kind, dimension).is_empty():
		return null
	var e: float = ceilf(maxf(Params.num(current_extent(node, kind, dimension)), 0.1) * 110.0) / 100.0
	var raw: String = ""
	var property: String = "visibility_aabb" if dimension == 3 else "visibility_rect"
	if dimension == 3:
		var old_box: AABB = node.get(property)
		var box: AABB = old_box.merge(AABB(Vector3(-e, -e, -e), Vector3(2.0 * e, 2.0 * e, 2.0 * e)))
		raw = "AABB(%s, %s, %s, %s, %s, %s)" % [box.position.x, box.position.y, box.position.z, box.size.x, box.size.y, box.size.z]
	else:
		var old_rect: Rect2 = node.get(property)
		var rect: Rect2 = old_rect.merge(Rect2(-e, -e, 2.0 * e, 2.0 * e))
		raw = "Rect2(%s, %s, %s, %s)" % [rect.position.x, rect.position.y, rect.size.x, rect.size.y]
	var err: Errors.McpError = batch.set_value(node, true, property, raw, property, "visibility")
	if err != null:
		return err
	return raw


## A warning when the particles may move beyond the visibility bounds (they
## would vanish when the bounds leave the view).
static func visibility_warning(node: Node, kind: String, dimension: int) -> String:
	if kind != "gpu":
		return ""
	var extent: Variant = current_extent(node, kind, dimension)
	if extent == null:
		return ""
	var needed: float = Params.num(extent)
	var half: float = 0.0
	if dimension == 3:
		var box: AABB = node.get("visibility_aabb")
		half = minf(minf(-box.position.x, box.end.x), minf(minf(-box.position.y, box.end.y), minf(-box.position.z, box.end.z)))
	else:
		var rect: Rect2 = node.get("visibility_rect")
		half = minf(minf(-rect.position.x, rect.end.x), minf(-rect.position.y, rect.end.y))
	if needed > half * 1.05:
		return "The particles of %s may travel about %s from the emitter, beyond the visibility bounds (%s); they disappear when the bounds leave the view. apply_particle_preset and create_particles size the bounds; update_property sets them." % [node.name, snappedf(needed, 0.01), half]
	return ""


## What a one-shot system does when its scene starts, for results; null
## for other systems. The plugin keeps a one-shot system that emits saved
## with emitting = true (core/one_shot_guard.gd): the editor replays the shot
## while the scene is open instead of leaving emitting off.
static func one_shot_info(node: Node) -> Variant:
	if node.get("one_shot") != true:
		return null
	if OneShotGuard.plays_on_start(node):
		return {
			"plays_on_start": true,
			"note": "%s plays its shot once when the scene starts. The editor replays the shot while the scene is open and the scene is saved with emitting = true. To fire it from code instead, set emitting to false and call restart() on the node when it should play." % node.name,
		}
	return {
		"plays_on_start": false,
		"note": "%s is off: it plays only when code starts it, with restart() on the node (or emitting = true)." % node.name,
	}


# --- create_particles ------------------------------------------------------------


## Returns {"path", "class", "process_material"?, "draw", "preset"?,
## "visibility_aabb" | "visibility_rect"?, "warnings"} plus the edit fields.
func create_particles(params: Dictionary) -> Variant:
	var kind: Variant = Params.optional_enum(params, "kind", "gpu", KINDS)
	if kind is Errors.McpError:
		return kind
	var dimension_param: Variant = Params.optional_enum(params, "dimension", "", DIMENSIONS)
	if dimension_param is Errors.McpError:
		return dimension_param
	var preset: Variant = Params.optional_enum(params, "preset", "", ParticlePresets.names())
	if preset is Errors.McpError:
		return preset
	var emitting: Variant = Params.optional_bool(params, "emitting", true)
	if emitting is Errors.McpError:
		return emitting
	var target: Variant = await SceneAccess.target(params, _log_buffer)
	if target is Errors.McpError:
		return target
	var info: Dictionary = target
	var root: Node = info["root"]
	var parent_result: Variant = VisualSceneCommands.parent_node(root, params)
	if parent_result is Errors.McpError:
		return parent_result
	var parent: Node = parent_result
	var dimension: int = 3
	if dimension_param == "2d":
		dimension = 2
	elif dimension_param == "" and (parent is CanvasItem or (not parent is Node3D and root is CanvasItem)):
		dimension = 2
	var cls: String = ("GPUParticles%dD" if kind == "gpu" else "CPUParticles%dD") % dimension
	var fallback: String = str(preset).capitalize().replace(" ", "") if not str(preset).is_empty() else cls
	var name_result: Variant = VisualSceneCommands.new_name(params, parent, fallback)
	if name_result is Errors.McpError:
		return name_result
	var entry: Dictionary = ParticlePresets.PRESETS[preset] if not str(preset).is_empty() else ParticlePresets.DEFAULT
	var data: Dictionary = ParticlePresets.for_dimension(entry, dimension, 1.0, null)
	var node: Node = ClassDB.instantiate(cls)
	node.name = str(name_result)
	var batch: VisualBatch = VisualBatch.new(root)
	batch.add_node(parent, node)
	var warnings: Array = []
	var err: Errors.McpError = _build_system(batch, node, str(kind), dimension, false, data, true, warnings)
	if err == null:
		for key: String in ["amount", "lifetime", "one_shot", "explosiveness", "position", "local_coords"]:
			if params.get(key) != null:
				err = batch.set_new(node, key, params[key], key)
				if err != null:
					break
	if err == null:
		err = batch.set_new(node, "emitting", emitting, "emitting")
	if err == null and params.get("texture") != null:
		err = write_draw(batch, node, str(kind), dimension, false, {"texture": params["texture"]}, false, warnings)
	if err == null:
		var vis: Variant = write_visibility(batch, node, str(kind), dimension, false, Params.num(current_extent(node, str(kind), dimension)))
		if vis is Errors.McpError:
			err = vis
	if err != null:
		batch.discard()
		return err
	var fields: Variant = batch.commit("Add particles %s" % node.name)
	if fields is Errors.McpError:
		return fields
	OneShotGuard.note(node)
	var config: Variant = await EditorUi.node_configuration_warnings(node)
	if config is Array:
		var config_list: Array = config
		warnings.append_array(config_list)
	var result: Dictionary = {
		"path": SceneAccess.node_path(root, node),
		"class": cls,
		"draw": draw_summary(node, str(kind), dimension),
		"warnings": warnings,
	}
	if kind == "gpu":
		result["process_material"] = VisualSceneCommands.summary_or_null(_res(node.get("process_material")))
		result["visibility_aabb" if dimension == 3 else "visibility_rect"] = visibility_value(node, str(kind), dimension)
	if not str(preset).is_empty():
		result["preset"] = preset
	var shot: Variant = one_shot_info(node)
	if shot != null:
		result["one_shot"] = shot
	return VisualSceneCommands.finish(result, fields, info["flags"])


## Friendly settings a preset sets back to these values when it does not
## use them, so a preset gives the same system whatever was there before.
const PRESET_RESETS: Dictionary = {
	"angular_velocity": [0.0, 0.0], "damping": [0.0, 0.0], "radial_accel": [0.0, 0.0],
	"tangential_accel": [0.0, 0.0], "hue_variation": [0.0, 0.0], "lifetime_randomness": 0.0,
	"flatness": 0.0, "color": [1.0, 1.0, 1.0, 1.0],
}


## True when a setting read back by ParticleSettings.read (encoded) already
## has its PRESET_RESETS value.
static func _is_reset(current: Variant, wanted: Variant) -> bool:
	if current is String:
		# Colours are read back as constructor strings.
		return str(current) == "Color(1, 1, 1, 1)"
	if current is Array and wanted is Array:
		var a: Array = current
		var b: Array = wanted
		if a.size() != b.size():
			return false
		for i: int in a.size():
			if not is_equal_approx(_num(a[i]), _num(b[i])):
				return false
		return true
	if (current is float or current is int) and (wanted is float or wanted is int):
		return is_equal_approx(_num(current), _num(wanted))
	return false


static func _num(value: Variant) -> float:
	if value is float:
		var f: float = value
		return f
	if value is int:
		var i: int = value
		return float(i)
	return NAN


## Writes a whole preset (data from ParticlePresets.for_dimension) to a node:
## node settings, friendly settings, colour ramp and (with fresh_draw) the
## draw setup; the callers size the visibility bounds after the draw.
## Returns null or an error.
static func _build_system(batch: VisualBatch, node: Node, kind: String, dimension: int, node_live: bool, data: Dictionary, fresh_draw: bool, warnings: Array) -> Errors.McpError:
	for key: String in ["amount", "lifetime", "one_shot", "explosiveness"]:
		if data.has(key):
			var err: Errors.McpError = batch.set_value(node, node_live, key, data[key], key, "preset.%s" % key)
			if err != null:
				return err
	var target_result: Variant = settings_target(batch, node, kind, node_live, true)
	if target_result is Errors.McpError:
		var refused: Errors.McpError = target_result
		if node.get("process_material") is ShaderMaterial and node_live:
			# A preset puts a ParticleProcessMaterial back in place of a shader.
			var made: ParticleProcessMaterial = ParticleProcessMaterial.new()
			VisualSceneCommands._assign_object(batch, node, "process_material", made, "process_material")
			var replaced: Target = Target.new()
			replaced.node = node
			replaced.object = made
			replaced.material = made
			replaced.live = false
			replaced.written_to = "process_material"
			warnings.append("The ShaderMaterial process material of %s was replaced by a ParticleProcessMaterial." % node.name)
			target_result = replaced
		else:
			return refused
	var target: Target = target_result
	if target.file:
		return Errors.invalid_params(
			"The process material of %s is saved in its own file (%s); a preset also changes the node and its draw setup, which live in the scene." % [node.name, (target.material as Resource).resource_path],
			"Give the node its own process material first (add_resource with type ParticleProcessMaterial), or change the file with set_particle_material."
		)
	var settings: Dictionary = data["settings"]
	var full: Dictionary = settings.duplicate(true)
	if not full.has("scale_curve") and target.read("scale_curve" if kind == "gpu" else "scale_amount_curve") != null:
		full["scale_curve"] = null
	if kind == "gpu" and not full.has("turbulence") and target.read("turbulence_enabled") == true:
		full["turbulence"] = false
	var holder: Object = node
	if target.material != null:
		holder = target.material
	var current: Dictionary = ParticleSettings.read(holder, kind, dimension)
	for reset_key: String in PRESET_RESETS:
		if not full.has(reset_key) and current.has(reset_key) and not _is_reset(current[reset_key], PRESET_RESETS[reset_key]):
			full[reset_key] = PRESET_RESETS[reset_key]
	var err_settings: Errors.McpError = write_settings(batch, target, kind, dimension, full, warnings)
	if err_settings != null:
		return err_settings
	var stops: Variant = parse_stops(data["colors"], str(data.get("alpha_fade", "")))
	if stops is Errors.McpError:
		return stops
	var ramp: Variant = write_ramp(batch, target, kind, "color_ramp", stops, warnings)
	if ramp is Errors.McpError:
		return ramp
	if fresh_draw:
		var draw: Dictionary = data["draw"]
		var err_draw: Errors.McpError = write_draw(batch, node, kind, dimension, node_live, draw, true, warnings)
		if err_draw != null:
			return err_draw
	return null


# --- set_particle_material -------------------------------------------------------


## Returns {"path", "written_to", "changes", "draw_changes", "warnings"}
## plus the edit fields.
func set_particle_material(params: Dictionary) -> Variant:
	var properties_param: Variant = params.get("properties")
	if properties_param != null and not properties_param is Dictionary:
		return Errors.invalid_params("properties must be an object of property name to value.")
	var draw_param: Variant = params.get("draw")
	if draw_param != null and not draw_param is Dictionary:
		return Errors.invalid_params("draw must be an object {texture, blend, billboard, size, unshaded}.")
	var shader_param: Variant = Params.optional_string(params, "shader", "")
	if shader_param is Errors.McpError:
		return shader_param
	var fit_bounds: Variant = Params.optional_bool(params, "fit_bounds", true)
	if fit_bounds is Errors.McpError:
		return fit_bounds
	var shader_params: Variant = params.get("params")
	if shader_params != null and not shader_params is Dictionary:
		return Errors.invalid_params("params must be an object of uniform name to value.")
	if shader_params != null and str(shader_param).is_empty():
		return Errors.invalid_params("params goes with shader (uniform values of the new shader process material); for an existing one use set_shader_param.")
	var friendly: Dictionary = {}
	for key: String in ParticleSettings.KEYS:
		if params.has(key):
			friendly[key] = params[key]
	if friendly.is_empty() and properties_param == null and draw_param == null and str(shader_param).is_empty():
		return Errors.invalid_params(
			"Nothing to change: pass friendly keys (%s), properties, draw or shader." % ", ".join(ParticleSettings.KEYS),
			"For example {\"path\": \"Fire\", \"velocity\": [1, 2], \"gravity\": [0, 2, 0]}."
		)
	var addressed: Variant = await _particle_node(params)
	if addressed is Errors.McpError:
		return addressed
	var info: Dictionary = addressed
	var root: Node = info["root"]
	var node: Node = info["node"]
	var kind: String = info["kind"]
	var dimension: int = info["dimension"]
	var node_label: String = SceneAccess.node_path(root, node)
	if not str(shader_param).is_empty() and kind == "cpu":
		return Errors.invalid_params("CPU particles have no process material, so they cannot run a particles shader.", "Use GPU particles (create_particles with kind gpu) for a particles shader.")
	if not str(shader_param).is_empty() and not friendly.is_empty():
		return Errors.invalid_params("The friendly particle keys set a ParticleProcessMaterial; with shader the process material is a ShaderMaterial. Pass one or the other.")
	var batch: VisualBatch = VisualBatch.new(root)
	var warnings: Array = []
	var written_to: String = "node" if kind == "cpu" else "process_material"
	var err: Errors.McpError = null
	if not str(shader_param).is_empty():
		err = _write_shader(batch, node, str(shader_param), shader_params, warnings)
	elif not friendly.is_empty() or properties_param != null:
		var target_result: Variant = settings_target(batch, node, kind, true, true)
		if target_result is Errors.McpError:
			batch.discard()
			return target_result
		var target: Target = target_result
		err = write_settings(batch, target, kind, dimension, friendly, warnings)
		if err == null and properties_param is Dictionary:
			err = _write_properties(batch, target, properties_param)
		if err == null and target.file and draw_param != null:
			err = Errors.invalid_params(
				"The process material of %s is saved in its own file (%s); its edit is saved there, while draw changes the scene. Make two calls." % [node_label, batch.file],
				"Call set_particle_material once with the settings and once with draw."
			)
	var settings_count: int = batch.plans.size()
	if err == null and draw_param is Dictionary:
		err = write_draw(batch, node, kind, dimension, true, draw_param, false, warnings)
	var draw_end: int = batch.plans.size()
	# Grow the visibility bounds in the same step, unless the caller set them
	# or asked not to. A process material file is saved on its own, so the
	# node's bounds cannot change in that step: then only the warning is left.
	var fitted: Variant = null
	var sets_bounds: bool = false
	if properties_param is Dictionary:
		var given: Dictionary = properties_param
		sets_bounds = given.has("visibility_aabb") or given.has("visibility_rect")
	if err == null and fit_bounds == true and not sets_bounds and batch.file.is_empty():
		fitted = fit_visibility(batch, node, kind, dimension)
		if fitted is Errors.McpError:
			err = fitted
	if err != null:
		batch.discard()
		return err
	var fields: Variant = batch.commit("Set particle material of %s" % node_label)
	if fields is Errors.McpError:
		return fields
	var all_changes: Array = batch.changes()
	var visibility: String = visibility_warning(node, kind, dimension)
	if not visibility.is_empty():
		warnings.append(visibility)
	var result: Dictionary = {
		"path": node_label,
		"written_to": written_to,
		"changes": all_changes.slice(0, settings_count) + all_changes.slice(draw_end),
		"draw_changes": all_changes.slice(settings_count, draw_end),
		"bounds_fitted": fitted != null,
		"warnings": warnings,
	}
	return VisualSceneCommands.finish(result, fields, info["flags"])


## Sets real property names: on the process material first (GPU), else on
## the node.
static func _write_properties(batch: VisualBatch, target: Target, properties_value: Variant) -> Errors.McpError:
	var properties: Dictionary = properties_value
	for key: Variant in properties:
		var name: String = str(key)
		var top: String = name.get_slice(":", 0)
		var err: Errors.McpError = null
		var on_material: bool = target.material != null and _has_property(target.material, top)
		if on_material or target.material == null:
			err = target.put(batch, name, properties[key], name, "properties.%s" % name)
		elif target.file:
			err = Errors.invalid_params("properties.%s is a property of the node, but this call edits the process material file %s; set it in another call." % [name, batch.file])
		else:
			err = batch.set_live(target.node, name, properties[key], name, "properties.%s" % name)
		if err != null:
			return err
	return null


static func _has_property(object: Object, name: String) -> bool:
	for info: Dictionary in object.get_property_list():
		if str(info["name"]) == name:
			return true
	return false


## Puts a new ShaderMaterial with a particles shader on process_material.
func _write_shader(batch: VisualBatch, node: Node, shader_text: String, values_value: Variant, warnings: Array) -> Errors.McpError:
	var values: Dictionary = values_value if values_value is Dictionary else {}
	var shader_path: Variant = ShaderCommands.shader_path(shader_text, false, false)
	if shader_path is Errors.McpError:
		return shader_path
	var file: String = shader_path
	if not FileAccess.file_exists(file):
		return Paths.not_found(file, "shader")
	var loaded: Resource = ResourceLoader.load(file)
	if not loaded is Shader:
		return Errors.invalid_params("%s could not be loaded as a shader." % file, "Check it with read_shader.")
	var shader: Shader = loaded
	var shader_type: String = ShaderSource.shader_type(shader.code)["type"]
	if shader_type != "particles":
		return Errors.invalid_params(
			"%s is a %s shader; a process material needs a particles shader (shader_type particles)." % [file, shader_type if not shader_type.is_empty() else "invalid"],
			"Create one with create_shader {\"shader_type\": \"particles\"}."
		)
	var material: ShaderMaterial = ShaderMaterial.new()
	material.shader = shader
	if not values.is_empty():
		var planned: Variant = ShaderParams.plan_params(material, values, "the new process material")
		if planned is Errors.McpError:
			return planned
		var plans: Array = planned
		for plan: Dictionary in plans:
			material.set_shader_parameter(str(plan["param"]), plan["new"])
		warnings.append_array(ShaderParams.warnings_of(plans))
	var current: Variant = node.get("process_material")
	if current is ParticleProcessMaterial:
		warnings.append("The ParticleProcessMaterial of %s was replaced by the shader; its settings are gone (undo brings them back)." % node.name)
	VisualSceneCommands._assign_object(batch, node, "process_material", material, "process_material")
	return null


# --- set_particle_color_gradient -------------------------------------------------


## Returns {"path", "target", "written_to", "stops", "replaced", "warnings"}
## plus the edit fields.
func set_particle_color_gradient(params: Dictionary) -> Variant:
	var target_param: Variant = Params.optional_enum(params, "target", "over_lifetime", PackedStringArray(RAMP_TARGETS.keys()))
	if target_param is Errors.McpError:
		return target_param
	var fade: Variant = Params.optional_enum(params, "alpha_fade", "", ALPHA_FADES)
	if fade is Errors.McpError:
		return fade
	if params.get("colors") == null:
		return Errors.invalid_params("colors is required: a list of colours (spread evenly) or of {\"offset\", \"color\"}.")
	var stops: Variant = parse_stops(params["colors"], str(fade))
	if stops is Errors.McpError:
		return stops
	var addressed: Variant = await _particle_node(params)
	if addressed is Errors.McpError:
		return addressed
	var info: Dictionary = addressed
	var root: Node = info["root"]
	var node: Node = info["node"]
	var kind: String = info["kind"]
	var dimension: int = info["dimension"]
	var node_label: String = SceneAccess.node_path(root, node)
	var batch: VisualBatch = VisualBatch.new(root)
	var target_result: Variant = settings_target(batch, node, kind, true, true)
	if target_result is Errors.McpError:
		batch.discard()
		return target_result
	var target: Target = target_result
	var warnings: Array = []
	var property: String = RAMP_TARGETS[target_param]
	var written: Variant = write_ramp(batch, target, kind, property, stops, warnings)
	if written is Errors.McpError:
		batch.discard()
		return written
	var fields: Variant = batch.commit("Set %s of %s" % [property, node_label])
	if fields is Errors.McpError:
		return fields
	var needs_alpha: bool = false
	for stop: Array in stops:
		var color: Color = stop[1]
		if color.a < 1.0:
			needs_alpha = true
	warnings.append_array(colour_warnings(node, kind, dimension, needs_alpha))
	var result: Dictionary = {
		"path": node_label,
		"target": target_param,
		"written_to": target.written_to,
		"stops": stops_json(stops),
		"replaced": _key(written, "replaced"),
		"changes": batch.changes(),
		"warnings": warnings,
	}
	return VisualSceneCommands.finish(result, fields, info["flags"])


# --- apply_particle_preset -------------------------------------------------------


## Returns {"path", "preset", "written_to", "changes", "draw_changes",
## "warnings"} plus the edit fields.
func apply_particle_preset(params: Dictionary) -> Variant:
	if params.get("preset") == null:
		return Errors.invalid_params("preset is required: one of %s." % ", ".join(ParticlePresets.names()), "", {"presets": Array(ParticlePresets.names())})
	var preset: Variant = Params.optional_enum(params, "preset", "", ParticlePresets.names())
	if preset is Errors.McpError:
		var refused: Errors.McpError = preset
		refused.data = {"presets": Array(ParticlePresets.names())}
		return refused
	var keep_draw: Variant = Params.optional_bool(params, "keep_draw", false)
	if keep_draw is Errors.McpError:
		return keep_draw
	var size: float = 1.0
	if params.get("scale") != null:
		if not (params["scale"] is float or params["scale"] is int) or Params.num(params["scale"]) <= 0.0 or Params.num(params["scale"]) > 100.0:
			return Errors.invalid_params("scale must be a number above 0 and at most 100 (1 is the preset's own size).")
		size = Params.num(params["scale"])
	var tint: Variant = null
	if params.get("color") != null:
		var parsed: Dictionary = ValueParser.parse(params["color"], TYPE_COLOR, PROPERTY_HINT_NONE, "", "color")
		if not parsed["ok"]:
			return ValueParser.to_error(parsed, "color")
		tint = parsed["value"]
	var addressed: Variant = await _particle_node(params)
	if addressed is Errors.McpError:
		return addressed
	var info: Dictionary = addressed
	var root: Node = info["root"]
	var node: Node = info["node"]
	var kind: String = info["kind"]
	var dimension: int = info["dimension"]
	var node_label: String = SceneAccess.node_path(root, node)
	var preset_entry: Dictionary = ParticlePresets.PRESETS[preset]
	var data: Dictionary = ParticlePresets.for_dimension(preset_entry, dimension, size, tint)
	var batch: VisualBatch = VisualBatch.new(root)
	var warnings: Array = []
	var err: Errors.McpError = _build_system(batch, node, kind, dimension, true, data, false, warnings)
	var settings_count: int = batch.plans.size()
	if err == null and keep_draw != true:
		err = write_draw(batch, node, kind, dimension, true, data["draw"], _needs_fresh_draw(node, kind, dimension), warnings)
	var draw_end: int = batch.plans.size()
	if err == null:
		var vis: Variant = write_visibility(batch, node, kind, dimension, true, Params.num(current_extent(node, kind, dimension)))
		if vis is Errors.McpError:
			err = vis
	if err != null:
		batch.discard()
		return err
	var fields: Variant = batch.commit("Apply particle preset %s to %s" % [preset, node_label])
	if fields is Errors.McpError:
		return fields
	OneShotGuard.note(node)
	var all_changes: Array = batch.changes()
	if keep_draw == true:
		warnings.append_array(colour_warnings(node, kind, dimension, true))
	var result: Dictionary = {
		"path": node_label,
		"preset": preset,
		"written_to": "node" if kind == "cpu" else "process_material",
		"changes": all_changes.slice(0, settings_count) + all_changes.slice(draw_end),
		"draw_changes": all_changes.slice(settings_count, draw_end),
		"warnings": warnings,
	}
	var shot: Variant = one_shot_info(node)
	if shot != null:
		result["one_shot"] = shot
	return VisualSceneCommands.finish(result, fields, info["flags"])


## True when the node's draw setup cannot show particle colours and should be
## replaced by the default one (no mesh, or a mesh without an editable
## StandardMaterial3D; for 2D, no texture).
static func _needs_fresh_draw(node: Node, kind: String, dimension: int) -> bool:
	if dimension == 2:
		return node.get("texture") == null
	var mesh: Variant = node.get(mesh_property(kind))
	if not mesh is PrimitiveMesh:
		return true
	var primitive: PrimitiveMesh = mesh
	var material: Material = primitive.material
	return not material is BaseMaterial3D


# --- get_particle_info -----------------------------------------------------------


## Returns {"path", "class", "emitting", "amount", "lifetime", "one_shot",
## "explosiveness", "local_coords", "settings", "color_ramp",
## "color_initial_ramp", "process_material", "draw", "visibility_aabb" |
## "visibility_rect", "estimated_max_particles", "configuration_warnings",
## "warnings"}.
func get_particle_info(params: Dictionary) -> Variant:
	var addressed: Variant = await _particle_node(params)
	if addressed is Errors.McpError:
		return addressed
	var info: Dictionary = addressed
	var root: Node = info["root"]
	var node: Node = info["node"]
	var kind: String = info["kind"]
	var dimension: int = info["dimension"]
	var holder: Object = node
	var process: Variant = null
	var warnings: Array = []
	if kind == "gpu":
		var material: Variant = node.get("process_material")
		if material is Material:
			var process_material: Material = material
			process = ShaderParams.summary(process_material)
		holder = material if material is ParticleProcessMaterial else null
		if material == null:
			warnings.append("%s has no process material; set_particle_material or apply_particle_preset give it one." % node.name)
		elif material is ShaderMaterial:
			warnings.append("The process material is a ShaderMaterial: settings and colour ramps come from its shader (read its uniforms with get_shader_params).")
	var amount: int = node.get("amount")
	var estimated: int = amount
	if kind == "gpu":
		estimated = roundi(float(amount) * Params.num(node.get("amount_ratio")))
	var result: Dictionary = {
		"path": SceneAccess.node_path(root, node),
		"class": node.get_class(),
		"emitting": node.get("emitting"),
		"amount": amount,
		"lifetime": node.get("lifetime"),
		"one_shot": node.get("one_shot"),
		"explosiveness": node.get("explosiveness"),
		"local_coords": node.get("local_coords"),
		"settings": _read_or_null(holder, kind, dimension),
		"color_ramp": ParticleSettings.read_ramp(holder.get("color_ramp")) if holder != null else null,
		"color_initial_ramp": ParticleSettings.read_ramp(holder.get("color_initial_ramp")) if holder != null else null,
		"process_material": process,
		"draw": draw_summary(node, kind, dimension),
		"estimated_max_particles": estimated,
	}
	if kind == "gpu":
		result["visibility_aabb" if dimension == 3 else "visibility_rect"] = visibility_value(node, kind, dimension)
	if result["color_ramp"] != null:
		var ramp: Array = result["color_ramp"]
		var needs_alpha: bool = false
		for stop: Dictionary in ramp:
			if str(stop["color"]).ends_with(", 0)") or not str(stop["color"]).ends_with(", 1)"):
				needs_alpha = true
		warnings.append_array(colour_warnings(node, kind, dimension, needs_alpha))
	var visibility: String = visibility_warning(node, kind, dimension)
	if not visibility.is_empty():
		warnings.append(visibility)
	var config: Variant = await EditorUi.node_configuration_warnings(node)
	result["configuration_warnings"] = config
	if config is Array:
		var config_array: Array = config
		var all: Array = config_array.duplicate()
		all.append_array(warnings)
		result["warnings"] = all
	else:
		warnings.append("The node's configuration warnings could not be read (the Scene dock was not found).")
		result["warnings"] = warnings
	var flags: Dictionary = info["flags"]
	result.merge(flags)
	return result
