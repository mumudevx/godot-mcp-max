@tool
extends RefCounted
## Shader library tools: create_shader_from_template and add_post_process.
##
## A template (core/vfx_catalogue.gd) is written into the project as a plain
## .gdshader with its library header replaced by an ordinary comment, so the
## project needs nothing from the addon at run time. Textures a template
## needs (noise, gradients, a matcap) are made by code as resources
## (NoiseTexture2D, GradientTexture2D, ...) saved next to the shader as small
## .tres files that hold only their settings; the library ships no images.
##
## Files are written first (they are not part of a scene's history, as with
## add_virtual_joystick); the scene part of a call (assigning the material,
## adding post-processing nodes) is one undo step.
##
## Post-processing (verified on Godot 4.7.2 with Forward+, Mobile and
## Compatibility): a full-screen ColorRect in a CanvasLayer with a
## canvas_item shader that reads the screen texture works on every renderer,
## and each CanvasLayer reads the screen as the layers below it left it, so
## effects in layers of increasing number chain without BackBufferCopy
## nodes. Effects that need depth or normals use a full-screen quad in 3D
## (a spatial shader that writes POSITION) drawn in the transparent pass.
## CanvasLayers draw in the editor's 2D view, so their layers are saved
## hidden and a small script (templates/vfx_post_process.gd, copied to
## res://vfx/post_process.gd) shows them when the game runs; the 3D quad
## stays visible in the editor's 3D view as a preview. CompositorEffect
## (compute shaders on the RenderingDevice) is not used: it needs a script
## with RenderingDevice code running in the editor, and Compatibility has no
## RenderingDevice.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const Paths := preload("res://addons/godot_mcp_max/core/paths.gd")
const SceneAccess := preload("res://addons/godot_mcp_max/core/scene_access.gd")
const EditorFiles := preload("res://addons/godot_mcp_max/core/editor_files.gd")
const ScriptFiles := preload("res://addons/godot_mcp_max/core/script_files.gd")
const ShaderParams := preload("res://addons/godot_mcp_max/core/shader_params.gd")
const ShaderSource := preload("res://addons/godot_mcp_max/core/shader_source.gd")
const ResourceFiles := preload("res://addons/godot_mcp_max/core/resource_files.gd")
const RendererInfo := preload("res://addons/godot_mcp_max/core/renderer_info.gd")
const VisualBatch := preload("res://addons/godot_mcp_max/core/visual_batch.gd")
const VfxCatalogue := preload("res://addons/godot_mcp_max/core/vfx_catalogue.gd")
const VfxTextures := preload("res://addons/godot_mcp_max/core/vfx_textures.gd")
const NodeRules := preload("res://addons/godot_mcp_max/core/node_rules.gd")
const LogBuffer := preload("res://addons/godot_mcp_max/core/log_buffer.gd")
const ShaderCommands := preload("res://addons/godot_mcp_max/commands/shader_commands.gd")
const VisualSceneCommands := preload("res://addons/godot_mcp_max/commands/visual_scene_commands.gd")

const SLOTS: PackedStringArray = ["override", "overlay", "next_pass"]
const SHADER_DIR: String = "res://shaders"
const VFX_DIR: String = "res://vfx"
const POST_SHADER_DIR: String = "res://vfx/post"
const POST_SCRIPT_TEMPLATE: String = "res://addons/godot_mcp_max/templates/vfx_post_process.gd"
const POST_SCRIPT_PATH: String = "res://vfx/post_process.gd"
const POST_NODE_NAME: String = "PostProcess"
const POST_META: String = "vfx_post_effect"
## The default order of the post effects: a new effect gets the CanvasLayer
## layer POST_BASE_LAYER + its index here, so it slots into this order.
const POST_ORDER: PackedStringArray = [
	"edge_outline", "underwater", "blur", "pixelate", "chromatic_aberration", "color_grade", "crt", "vignette", "film_grain",
]
const POST_BASE_LAYER: int = 100
## Margin that keeps the full-screen quad of a 3D post effect from being culled.
const SCREEN_QUAD_MARGIN: float = 16384.0

var _log_buffer: LogBuffer = null
var _shaders: ShaderCommands = null


func _init(log_buffer: LogBuffer) -> void:
	_log_buffer = log_buffer
	_shaders = ShaderCommands.new(log_buffer)


func register(router: CommandRouter) -> void:
	router.register("create_shader_from_template", create_shader_from_template)
	router.register("add_post_process", add_post_process)


# --- shared ----------------------------------------------------------------------


## The template entry for name, or an error listing the templates.
static func find_template(name: String, key: String = "template") -> Variant:
	var entry: Variant = VfxCatalogue.template(name)
	if entry == null:
		var names: PackedStringArray = VfxCatalogue.template_names()
		return Errors.not_found(
			"There is no shader template %s." % name,
			"Templates: %s. list_shader_templates describes them." % ", ".join(names),
			{key: name, "templates": Array(names)}
		)
	return entry


## Applies the project's renderer to a template: the entry itself, or its
## fallback template for this renderer. Returns {"entry", "fallback"?} or an
## error when the template cannot work on the renderer and has no fallback.
static func is_post(found: Variant) -> bool:
	if not found is Dictionary:
		return false
	var entry: Dictionary = found
	var meta: Dictionary = entry["meta"]
	return str(meta.get("category", "")) == "post"


## The template's renderer note when the project's renderer supports it
## only in part (an empty list otherwise).
static func partial_notes(meta: Dictionary) -> Array:
	var renderers: Dictionary = meta.get("renderers", {})
	var key: String = VfxCatalogue.renderer_key(RendererInfo.method())
	if str(renderers.get(key, "yes")) == "partial" and meta.has("renderer_notes"):
		return ["%s renderer: %s" % [RendererInfo.NAMES.get(RendererInfo.method(), RendererInfo.method()), meta["renderer_notes"]]]
	return []


static func texture_kind(param: Dictionary) -> String:
	var spec: Dictionary = param["texture"]
	return str(spec.get("type", "texture"))


static func for_renderer(entry_value: Variant) -> Variant:
	var entry: Dictionary = entry_value
	var method: String = RendererInfo.method()
	var key: String = VfxCatalogue.renderer_key(method)
	var meta: Dictionary = entry["meta"]
	var renderers: Dictionary = meta.get("renderers", {})
	if str(renderers.get(key, "yes")) != "no":
		return {"entry": entry}
	var fallbacks: Dictionary = meta.get("fallback", {})
	var renderer_name: String = RendererInfo.NAMES.get(method, method)
	if fallbacks.has(key):
		var other: Variant = VfxCatalogue.template(str(fallbacks[key]))
		if other is Dictionary:
			return {
				"entry": other,
				"fallback": {
					"requested": entry["name"],
					"used": fallbacks[key],
					"reason": "%s does not work with the %s renderer (%s); %s was used instead." % [entry["name"], renderer_name, meta.get("renderer_notes", ""), fallbacks[key]],
				},
			}
	return Errors.invalid_params(
		"The shader template %s does not work with the project's %s renderer: %s" % [entry["name"], renderer_name, meta.get("renderer_notes", "")],
		"Switch the project to a renderer that supports it, or pick another template (list_shader_templates shows renderers).",
		{"template": entry["name"], "renderer": method, "renderers": renderers}
	)


## Checks params against a template's parameters. Returns null or an error
## naming the valid ones.
static func check_param_names(entry: Dictionary, params: Dictionary, what: String) -> Errors.McpError:
	var names: PackedStringArray = PackedStringArray()
	for param: Dictionary in entry["params"]:
		names.append(str(param["name"]))
	for key: Variant in params:
		if not names.has(str(key)):
			return Errors.invalid_params(
				"%s has no parameter %s." % [what, key],
				"Its parameters: %s." % ", ".join(names),
				{"param": str(key), "params": Array(names)}
			)
	return null


## The values a template's parameters have on a material (or the shader's
## defaults when material is null): {name: value} for results.
static func effective_params(entry: Dictionary, material: ShaderMaterial) -> Dictionary:
	var out: Dictionary = {}
	for param: Dictionary in entry["params"]:
		var name: String = param["name"]
		var value: Variant = null
		if material != null:
			value = material.get_shader_parameter(name)
		out[name] = VfxCatalogue.encode(value) if value != null else param["default"]
	return out


## Writes text to path unless the same text is there. With keep_edited, a
## file with other text is kept as it is (the person may have changed it);
## otherwise it is replaced only with overwrite. Returns {"written": bool,
## "kept": bool} or an error.
func write_text_file(path: String, text: String, overwrite: bool, keep_edited: bool) -> Variant:
	if Paths.file_exists(path):
		var existing: String = FileAccess.get_file_as_string(path)
		if existing == text:
			return {"written": false, "kept": false}
		if keep_edited and not overwrite:
			return {"written": false, "kept": true}
		if not overwrite:
			return Errors.already_exists("%s already exists." % path, "Pass overwrite: true to replace it, or another path.", {"path": path})
	var dir_error: Error = DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	if dir_error != OK:
		return Errors.internal("Could not create the folder %s: %s." % [path.get_base_dir(), error_string(dir_error)])
	if path.get_extension() == "gdshader":
		var made: Variant = await _shaders.create_shader({"path": path, "content": text, "overwrite": true})
		if made is Errors.McpError:
			return made
		var made_info: Dictionary = made
		if made_info.get("valid") == false:
			return Errors.internal(
				"The shader written to %s does not compile: %s" % [path, JSON.stringify(made_info.get("errors", []))],
				"This is a fault of the template; please report it."
			)
		return {"written": true, "kept": false}
	await ScriptFiles.lock(path)
	var err: Errors.McpError = ScriptFiles.write_atomic(path, text.to_utf8_buffer())
	if err == null:
		await ScriptFiles.after_write(path, text, path.get_extension() == "gd")
	ScriptFiles.unlock(path)
	if err != null:
		return err
	return {"written": true, "kept": false}


## A script template of the addon copied into the project (kept when the
## person changed the copy). Returns {"path", "created", "kept"} or an error.
func copy_script(template_path: String, path: String) -> Variant:
	var text: String = FileAccess.get_file_as_string(template_path)
	if text.is_empty():
		return Errors.internal("The addon file %s is missing." % template_path)
	var written: Variant = await write_text_file(path, text, false, true)
	if written is Errors.McpError:
		return written
	var info: Dictionary = written
	return {"path": path, "created": info["written"], "kept": info["kept"]}


## Shader source of a template with params written as the uniforms'
## defaults. Returns the text or an error.
static func source_with_defaults(text: String, params: Dictionary, label: String) -> Variant:
	if params.is_empty():
		return text
	var shader: Shader = Shader.new()
	shader.code = text
	var material: ShaderMaterial = ShaderMaterial.new()
	material.shader = shader
	var plans: Variant = ShaderParams.plan_params(material, params, label)
	if plans is Errors.McpError:
		return plans
	var lines: PackedStringArray = text.split("\n")
	var declared: Dictionary = {}
	for uniform: Dictionary in ShaderSource.uniforms(text):
		declared[str(uniform["name"])] = uniform
	for plan: Dictionary in plans:
		var uniform: Dictionary = declared[str(plan["param"])]
		if plan["new"] == null or str(uniform["type"]).begins_with("sampler"):
			continue
		var literal: String = glsl_literal(plan["new"], str(uniform["type"]))
		var uniform_line: int = uniform["line"]
		var index: int = uniform_line - 1
		var line: String = lines[index]
		var semicolon: int = line.rfind(";")
		var equals: int = line.find("=")
		if equals >= 0 and equals < semicolon:
			lines[index] = line.substr(0, equals) + "= " + literal + line.substr(semicolon)
		elif semicolon >= 0:
			lines[index] = line.substr(0, semicolon).strip_edges(false, true) + " = " + literal + line.substr(semicolon)
	return "\n".join(lines)


## A GLSL literal of a value for a uniform of type type.
static func glsl_literal(value: Variant, type: String) -> String:
	match typeof(value):
		TYPE_BOOL:
			return "true" if value == true else "false"
		TYPE_INT:
			if type == "float":
				return _float_text(float(Params.whole(value)))
			return str(value)
		TYPE_FLOAT:
			return _float_text(Params.num(value))
		TYPE_COLOR:
			var c: Color = value
			if type == "vec3":
				return "vec3(%s, %s, %s)" % [_float_text(c.r), _float_text(c.g), _float_text(c.b)]
			return "vec4(%s, %s, %s, %s)" % [_float_text(c.r), _float_text(c.g), _float_text(c.b), _float_text(c.a)]
		TYPE_VECTOR2:
			var v2: Vector2 = value
			return "vec2(%s, %s)" % [_float_text(v2.x), _float_text(v2.y)]
		TYPE_VECTOR3:
			var v3: Vector3 = value
			return "vec3(%s, %s, %s)" % [_float_text(v3.x), _float_text(v3.y), _float_text(v3.z)]
		TYPE_VECTOR4:
			var v4: Vector4 = value
			return "vec4(%s, %s, %s, %s)" % [_float_text(v4.x), _float_text(v4.y), _float_text(v4.z), _float_text(v4.w)]
	return str(value)


static func _float_text(number: float) -> String:
	var text: String = str(snappedf(number, 0.0001))
	if not text.contains(".") and not text.contains("e"):
		text += ".0"
	return text


## Makes the textures a template needs for its sampler parameters that
## params does not set, saved next to the shader as <shader>_<uniform>.tres.
## Returns {"textures": {uniform: Texture}, "created": [paths]} or an error.
func make_textures(entry: Dictionary, shader_path: String, params: Dictionary, overwrite: bool) -> Variant:
	var textures: Dictionary = {}
	var created: Array = []
	for param: Dictionary in entry["params"]:
		var name: String = param["name"]
		if not param.has("texture") or params.has(name):
			continue
		var path: String = "%s_%s.tres" % [shader_path.get_basename(), name]
		var spec: Dictionary = param["texture"]
		if Paths.file_exists(path) and not overwrite:
			var existing: Resource = ResourceLoader.load(path)
			if existing is Texture2D:
				textures[name] = existing
				continue
		var made: Variant = VfxTextures.make(spec)
		if made is Errors.McpError:
			return made
		var made_resource: Resource = made
		var saved: Variant = await VisualSceneCommands._save_new(made_resource, path)
		if saved is Errors.McpError:
			return saved
		textures[name] = saved
		created.append(path)
	return {"textures": textures, "created": created}


## A new ShaderMaterial with shader, the generated textures and params set.
## Returns the material or an error.
static func new_material(shader: Shader, textures_value: Variant, params: Dictionary, label: String, warnings: Array) -> Variant:
	var textures: Dictionary = textures_value
	var material: ShaderMaterial = ShaderMaterial.new()
	material.shader = shader
	for name: Variant in textures:
		material.set_shader_parameter(str(name), textures[name])
	if params.is_empty():
		return material
	var plans: Variant = ShaderParams.plan_params(material, params, label)
	if plans is Errors.McpError:
		return plans
	for plan: Dictionary in plans:
		material.set(str(plan["property"]), plan["new"])
	var plan_list: Array = plans
	warnings.append_array(ShaderParams.warnings_of(plan_list))
	return material


# --- create_shader_from_template -------------------------------------------------


## Returns {"template", "shader", "material"?, "assigned"?, "params",
## "created", "renderer", "fallback"?, "notes", "warnings"} plus the edit
## fields.
func create_shader_from_template(params: Dictionary) -> Variant:
	var name_param: Variant = Params.required_string(params, "template")
	if name_param is Errors.McpError:
		return name_param
	var overwrite: Variant = Params.optional_bool(params, "overwrite", false)
	if overwrite is Errors.McpError:
		return overwrite
	var overwrite_files: bool = overwrite == true
	var values_raw: Variant = params.get("params", {})
	if values_raw == null:
		values_raw = {}
	if not values_raw is Dictionary:
		return Errors.invalid_params("params must be an object of parameter name to value.")
	var values: Dictionary = values_raw
	var found: Variant = find_template(str(name_param))
	if found is Errors.McpError:
		return found
	var adapted: Variant = for_renderer(found)
	if adapted is Errors.McpError:
		return adapted
	var adapted_info: Dictionary = adapted
	var entry: Dictionary = adapted_info["entry"]
	var template_name: String = entry["name"]
	var meta: Dictionary = entry["meta"]
	var checked: Errors.McpError = check_param_names(entry, values, "The template %s" % template_name)
	if checked != null:
		return checked
	var path_param: Variant = Params.optional_string(params, "path", "%s/%s.gdshader" % [SHADER_DIR, template_name])
	if path_param is Errors.McpError:
		return path_param
	var shader_path_checked: Variant = ShaderCommands.shader_path(str(path_param), true, false)
	if shader_path_checked is Errors.McpError:
		return shader_path_checked
	var shader_path: String = shader_path_checked
	var material_path: String = ""
	if params.get("material_path") != null:
		var material_param: Variant = Params.required_string(params, "material_path")
		if material_param is Errors.McpError:
			return material_param
		var material_checked: Variant = Paths.check_writable(str(material_param))
		if material_checked is Errors.McpError:
			return material_checked
		material_path = material_checked
		if not ["tres", "material", "res"].has(material_path.get_extension().to_lower()):
			return Errors.invalid_params("material_path must name a .tres file; got %s." % material_path)
	# Where the material goes, checked before anything is written.
	var assign: Variant = null
	var root: Node = null
	var flags: Variant = {}
	if params.get("assign_to") != null:
		var target: Variant = await _assign_target(params, meta)
		if target is Errors.McpError:
			return target
		assign = target
		var assign_info: Dictionary = target
		root = assign_info["root"]
		flags = assign_info["flags"]
	else:
		root = SceneAccess.edited_root()
	for file: String in [shader_path, material_path]:
		if not file.is_empty() and Paths.file_exists(file) and overwrite != true:
			return Errors.already_exists(
				"%s already exists." % file,
				"Pass overwrite: true to replace it, or another path.",
				{"path": file}
			)
	var makes_material: bool = not material_path.is_empty() or assign != null
	var source: String = VfxCatalogue.project_source(entry)
	var warnings: Array = []
	if not makes_material and not values.is_empty():
		var with_defaults: Variant = source_with_defaults(source, values, "the template %s" % template_name)
		if with_defaults is Errors.McpError:
			return with_defaults
		source = with_defaults
	elif makes_material and not values.is_empty():
		# Parse the values before writing anything, so a bad value changes nothing.
		var probe: Variant = source_with_defaults(source, values, "the template %s" % template_name)
		if probe is Errors.McpError:
			return probe
	var written: Variant = await write_text_file(shader_path, source, true, false)
	if written is Errors.McpError:
		return written
	var created: Array = [shader_path]
	var notes: Array = []
	var result: Dictionary = {
		"template": template_name,
		"shader": shader_path,
		"renderer": RendererInfo.describe(),
	}
	if adapted_info.has("fallback"):
		result["fallback"] = adapted_info["fallback"]
	var shader: Shader = ResourceLoader.load(shader_path, "Shader")
	if shader == null:
		return Errors.internal("%s was written but does not load as a shader." % shader_path)
	var material: ShaderMaterial = null
	if makes_material:
		var made_textures: Variant = await make_textures(entry, shader_path, values, overwrite_files)
		if made_textures is Errors.McpError:
			return made_textures
		var textures_info: Dictionary = made_textures
		var texture_files: Array = textures_info["created"]
		created.append_array(texture_files)
		var made: Variant = new_material(shader, textures_info["textures"], values, "the template %s" % template_name, warnings)
		if made is Errors.McpError:
			return made
		material = made
		if not material_path.is_empty():
			var saved: Variant = await VisualSceneCommands._save_new(material, material_path)
			if saved is Errors.McpError:
				return saved
			material = saved
			created.append(material_path)
			result["material"] = material_path
	else:
		for param: Dictionary in entry["params"]:
			if param.has("texture"):
				notes.append("%s takes a texture; pass material_path or assign_to and one is made for you (%s)." % [param["name"], texture_kind(param)])
	var fields: Dictionary = {"scene": SceneAccess.path_or_null(root) if root != null else null, "unsaved": SceneAccess.is_unsaved(root) if root != null else false, "undo_action": null}
	if assign != null:
		var assigned: Variant = _assign(assign, material, template_name, notes)
		if assigned is Errors.McpError:
			return assigned
		var assigned_info: Dictionary = assigned
		fields = assigned_info["fields"]
		result["assigned"] = assigned_info["assigned"]
	result["params"] = effective_params(entry, material)
	result["created"] = created
	var meta_notes: Array = meta.get("notes", [])
	notes.append_array(meta_notes)
	notes.append_array(partial_notes(meta))
	result["notes"] = notes
	result["warnings"] = warnings
	return VisualSceneCommands.finish(result, fields, flags)


## Resolves assign_to: {"root", "flags", "node", "slot", "surface"}, or an
## error when the node cannot take the template.
func _assign_target(params: Dictionary, meta: Dictionary) -> Variant:
	var raw: Variant = params.get("assign_to")
	if raw is String:
		raw = {"node": raw}
	if not raw is Dictionary:
		return Errors.invalid_params("assign_to must be {\"node\", \"surface\"?, \"slot\"?}.")
	var spec: Dictionary = raw
	for key: Variant in spec:
		if not ["node", "surface", "slot"].has(str(key)):
			return Errors.invalid_params("assign_to has no key %s; keys: node, surface, slot." % key)
	var node_param: Variant = Params.required_string(spec, "node")
	if node_param is Errors.McpError:
		return Errors.invalid_params("assign_to.node is required: the node to give the material to.")
	var slot: Variant = Params.optional_enum(spec, "slot", str(meta.get("slot", "override")), SLOTS)
	if slot is Errors.McpError:
		return Errors.invalid_params("assign_to.slot must be one of: %s." % ", ".join(SLOTS), "", {"allowed": Array(SLOTS)})
	var surface: Variant = Params.optional_int(spec, "surface", -1, -1, 255)
	if surface is Errors.McpError:
		return Errors.invalid_params("assign_to.surface must be a surface index from 0.")
	var target: Variant = await SceneAccess.target(params, _log_buffer)
	if target is Errors.McpError:
		return target
	var info: Dictionary = target
	var root: Node = info["root"]
	var resolved: Variant = SceneAccess.resolve(root, str(node_param), "assign_to.node")
	if resolved is Errors.McpError:
		return resolved
	var node: Node = resolved
	var label: String = SceneAccess.node_path(root, node)
	var kind: String = str(meta.get("for", "3d"))
	if kind == "3d" and not node is GeometryInstance3D:
		return Errors.invalid_params(
			"%s is a %s; the template %s is a spatial shader for 3D geometry (MeshInstance3D, CSG shapes, MultiMeshInstance3D)." % [label, node.get_class(), meta.get("title", "")],
			"Pick a 3D mesh node, or a canvas_2d template for 2D nodes."
		)
	if kind != "3d" and not node is CanvasItem:
		return Errors.invalid_params(
			"%s is a %s; this template is a canvas_item shader for 2D nodes and Controls." % [label, node.get_class()],
			"Pick a Sprite2D, a Control or another CanvasItem, or a 3D template."
		)
	if kind != "3d" and slot != "override":
		return Errors.invalid_params("assign_to.slot %s is for 3D geometry; a 2D node takes its material in the override slot (material)." % slot)
	if Params.whole(surface) >= 0:
		if not node is MeshInstance3D:
			return Errors.invalid_params("assign_to.surface is for MeshInstance3D nodes; %s is a %s." % [label, node.get_class()])
		var mesh_node: MeshInstance3D = node
		var count: int = mesh_node.get_surface_override_material_count()
		if Params.whole(surface) >= count:
			return Errors.invalid_params("%s has %d surfaces; assign_to.surface must be below that." % [label, count], "", {"surfaces": count})
		if slot == "overlay":
			return Errors.invalid_params("The overlay slot covers the whole mesh; leave assign_to.surface out.")
	return {"root": root, "flags": info["flags"], "node": node, "slot": slot, "surface": Params.whole(surface), "label": label}


## Puts material on the node of an assign target, as one undo step. Returns
## {"fields", "assigned": {"node", "slot", "target"}} or an error.
func _assign(target_value: Variant, material: ShaderMaterial, template_name: String, notes: Array) -> Variant:
	var target: Dictionary = target_value
	var root: Node = target["root"]
	var node: Node = target["node"]
	var slot: String = target["slot"]
	var surface: int = target["surface"]
	var label: String = target["label"]
	var batch: VisualBatch = VisualBatch.new(root)
	var property: String = ""
	if node is CanvasItem:
		property = "material"
	elif slot == "overlay":
		property = "material_overlay"
	elif slot == "override":
		property = "material_override" if surface < 0 else "surface_material_override/%d" % surface
	else:
		var base: Variant = _next_pass_base(node, surface)
		if base is Dictionary:
			var base_info: Dictionary = base
			var base_material: Material = base_info["material"]
			var file: String = ResourceFiles.own_file(base_material, root)
			if not file.is_empty():
				return Errors.invalid_params(
					"The material of %s (%s) is saved in its own file %s; adding a next pass there would change every user of the file." % [label, base_info["where"], file],
					"Use slot overlay instead (the same look, drawn over the mesh), or give the node its own material first.",
					{"resource": file}
				)
			batch.assign(base_material, "next_pass", material, "%s:next_pass" % base_info["where"])
			var fields_next: Variant = batch.commit("Apply shader template %s to %s" % [template_name, node.name])
			if fields_next is Errors.McpError:
				return fields_next
			return {"fields": fields_next, "assigned": {"node": label, "slot": "next_pass", "target": "%s:next_pass" % base_info["where"]}}
		notes.append("%s has no material of its own to add a next pass to, so the shader was put in material_overlay, which draws the same way over the mesh." % label)
		slot = "overlay"
		property = "material_overlay"
	VisualSceneCommands._assign_object(batch, node, property, material, property)
	var fields: Variant = batch.commit("Apply shader template %s to %s" % [template_name, node.name])
	if fields is Errors.McpError:
		return fields
	return {"fields": fields, "assigned": {"node": label, "slot": slot, "target": property}}


## The material a next pass is added to: the override, the surface override
## or the mesh's surface material, as {"material", "where"}; null when the
## node has none.
static func _next_pass_base(node: Node, surface: int) -> Variant:
	var geometry: GeometryInstance3D = node
	if geometry.material_override != null:
		return {"material": geometry.material_override, "where": "material_override"}
	if not node is MeshInstance3D:
		return null
	var mesh_node: MeshInstance3D = node
	var index: int = maxi(surface, 0)
	if index < mesh_node.get_surface_override_material_count():
		var override: Material = mesh_node.get_surface_override_material(index)
		if override != null:
			return {"material": override, "where": "surface_material_override/%d" % index}
		if mesh_node.mesh != null:
			var surface_material: Material = mesh_node.mesh.surface_get_material(index)
			if surface_material != null:
				return {"material": surface_material, "where": "mesh:surface_%d/material" % index}
	return null


# --- add_post_process ------------------------------------------------------------


## Returns {"effect", "path", "method", "shader", "params", "stack", "notes",
## "created"} plus the edit fields.
func add_post_process(params: Dictionary) -> Variant:
	var effect_param: Variant = Params.required_string(params, "effect")
	if effect_param is Errors.McpError:
		return effect_param
	var effect: String = effect_param
	var found: Variant = VfxCatalogue.template(effect)
	if not is_post(found):
		var post_names: PackedStringArray = PackedStringArray()
		for name: String in VfxCatalogue.template_names():
			var candidate: Variant = VfxCatalogue.template(name)
			if is_post(candidate):
				post_names.append(name)
		return Errors.invalid_params("There is no post effect %s." % effect, "Effects: %s." % ", ".join(post_names), {"effects": Array(post_names)})
	var adapted: Variant = for_renderer(found)
	if adapted is Errors.McpError:
		return adapted
	var adapted_info: Dictionary = adapted
	var entry: Dictionary = adapted_info["entry"]
	var meta: Dictionary = entry["meta"]
	var post_meta: Dictionary = meta.get("post", {})
	var method: String = str(post_meta.get("method", "canvas_layer"))
	var values_raw: Variant = params.get("params", {})
	if values_raw == null:
		values_raw = {}
	if not values_raw is Dictionary:
		return Errors.invalid_params("params must be an object of parameter name to value.")
	var values: Dictionary = values_raw
	var checked: Errors.McpError = check_param_names(entry, values, "The post effect %s" % effect)
	if checked != null:
		return checked
	var enabled: Variant = Params.optional_bool(params, "enabled", true)
	if enabled is Errors.McpError:
		return enabled
	var enabled_flag: bool = enabled == true
	var replace: Variant = Params.optional_bool(params, "replace", false)
	if replace is Errors.McpError:
		return replace
	var order: Variant = Params.optional_int(params, "order", POST_BASE_LAYER + maxi(POST_ORDER.find(effect), 0), -128, 128)
	if order is Errors.McpError:
		return order
	var target: Variant = await SceneAccess.target(params, _log_buffer)
	if target is Errors.McpError:
		return target
	var info: Dictionary = target
	var root: Node = info["root"]
	var parent_result: Variant = VisualSceneCommands.parent_node(root, params)
	if parent_result is Errors.McpError:
		return parent_result
	var parent: Node = parent_result
	var stack_node: Node = parent.get_node_or_null(POST_NODE_NAME)
	var existing: Node = null
	if stack_node != null:
		for child: Node in stack_node.get_children():
			if str(child.get_meta(POST_META, "")) == effect:
				existing = child
	if existing != null and replace != true:
		return Errors.already_exists(
			"The post-processing stack already has %s (%s)." % [effect, SceneAccess.node_path(root, existing)],
			"Pass replace: true to replace it, or change its values with set_shader_param.",
			{"path": SceneAccess.node_path(root, existing)}
		)
	var default_name: String = effect.capitalize().replace(" ", "")
	var name_text: String = default_name
	if params.get("name") != null:
		var name_param: Variant = Params.required_string(params, "name")
		if name_param is Errors.McpError:
			return name_param
		var bad: Errors.McpError = NodeRules.check_node_name(str(name_param))
		if bad != null:
			return bad
		name_text = name_param
	var probe: Variant = source_with_defaults(VfxCatalogue.project_source(entry), values, "the post effect %s" % effect)
	if probe is Errors.McpError:
		return probe
	# Files: the shader and the script that shows the layers in the game.
	var notes: Array = []
	var created: Array = []
	var shader_path: String = "%s/%s.gdshader" % [POST_SHADER_DIR, entry["name"]]
	var written: Variant = await write_text_file(shader_path, VfxCatalogue.project_source(entry), false, true)
	if written is Errors.McpError:
		return written
	var written_info: Dictionary = written
	if written_info["written"]:
		created.append(shader_path)
	if written_info["kept"]:
		notes.append("%s was already there with other code (changed by hand?); it was kept and used as it is." % shader_path)
	var script_info: Variant = null
	if stack_node == null:
		script_info = await copy_script(POST_SCRIPT_TEMPLATE, POST_SCRIPT_PATH)
		if script_info is Errors.McpError:
			return script_info
		var copied: Dictionary = script_info
		if copied["created"]:
			created.append(POST_SCRIPT_PATH)
	var shader: Shader = ResourceLoader.load(shader_path, "Shader")
	if shader == null:
		return Errors.internal("%s does not load as a shader." % shader_path)
	var made_textures: Variant = await make_textures(entry, shader_path, values, false)
	if made_textures is Errors.McpError:
		return made_textures
	var textures_info: Dictionary = made_textures
	var texture_files: Array = textures_info["created"]
	created.append_array(texture_files)
	var warnings: Array = []
	var made: Variant = new_material(shader, textures_info["textures"], values, "the post effect %s" % effect, warnings)
	if made is Errors.McpError:
		return made
	var material: ShaderMaterial = made
	# Nodes, as one undo step.
	var batch: VisualBatch = VisualBatch.new(root)
	var stack_parent: Node = stack_node
	if stack_node == null:
		var made_stack: Node = Node.new()
		made_stack.name = POST_NODE_NAME
		made_stack.set_script(ResourceLoader.load(POST_SCRIPT_PATH, "Script"))
		stack_parent = made_stack
	var effect_node: Node = null
	if method == "screen_quad":
		effect_node = _screen_quad(material, enabled_flag)
	else:
		effect_node = _canvas_effect(material, enabled_flag, Params.whole(order))
	effect_node.set_meta(POST_META, effect)
	if existing != null:
		# The old node leaves before the new one enters (VisualBatch removes
		# first), so the new one can take its name.
		batch.remove_node(existing)
		if params.get("order") == null and existing is CanvasLayer and effect_node is CanvasLayer:
			(effect_node as CanvasLayer).layer = (existing as CanvasLayer).layer
		effect_node.name = name_text if params.get("name") != null else str(existing.name)
	else:
		effect_node.name = VisualBatch.unique_name(stack_parent, name_text)
	if stack_node == null:
		stack_parent.add_child(effect_node)
		batch.add_node(parent, stack_parent)
	else:
		batch.add_node(stack_parent, effect_node)
	var fields: Variant = batch.commit("Add post effect %s" % effect)
	if fields is Errors.McpError:
		return fields
	if method == "canvas_layer":
		notes.append("The effect's CanvasLayer is saved hidden so it does not cover the editor's 2D view; res://vfx/post_process.gd on %s shows it when the game runs. Hide its ColorRect to turn the effect off." % POST_NODE_NAME)
	else:
		notes.append("The effect is a full-screen quad in 3D that reads the depth buffer; it also shows in the editor's 3D view. Hide the node to turn it off.")
	var meta_notes: Array = meta.get("notes", [])
	notes.append_array(meta_notes)
	notes.append_array(partial_notes(meta))
	var shader_material_holder: Node = effect_node.get_child(0) if method == "canvas_layer" else effect_node
	var result: Dictionary = {
		"effect": effect,
		"path": SceneAccess.node_path(root, effect_node),
		"material_node": SceneAccess.node_path(root, shader_material_holder),
		"method": method,
		"shader": shader_path,
		"params": effective_params(entry, material),
		"enabled": enabled,
		"stack": post_stack(root, effect_node.get_parent()),
		"created": created,
		"renderer": RendererInfo.describe(),
		"notes": notes,
		"warnings": warnings,
	}
	if existing != null:
		result["replaced"] = true
	if adapted_info.has("fallback"):
		result["fallback"] = adapted_info["fallback"]
	return VisualSceneCommands.finish(result, fields, info["flags"])


## A CanvasLayer (saved hidden) holding a full-screen ColorRect with material.
static func _canvas_effect(material: ShaderMaterial, enabled: bool, layer_number: int) -> CanvasLayer:
	var layer: CanvasLayer = CanvasLayer.new()
	layer.layer = layer_number
	layer.visible = false
	var rect: ColorRect = ColorRect.new()
	rect.name = "Effect"
	rect.set_anchors_preset(Control.PRESET_FULL_RECT)
	rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	rect.material = material
	rect.visible = enabled
	layer.add_child(rect)
	return layer


## A 2x2 quad whose shader draws it over the whole screen.
static func _screen_quad(material: ShaderMaterial, enabled: bool) -> MeshInstance3D:
	var quad: MeshInstance3D = MeshInstance3D.new()
	var mesh: QuadMesh = QuadMesh.new()
	mesh.size = Vector2(2.0, 2.0)
	quad.mesh = mesh
	quad.material_override = material
	quad.extra_cull_margin = SCREEN_QUAD_MARGIN
	quad.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	quad.ignore_occlusion_culling = true
	quad.visible = enabled
	return quad


## The post effects under a stack node, in the order they draw: 3D quads
## first (they draw with the scene), then canvas layers by layer number.
static func _by_layer(a: Dictionary, b: Dictionary) -> bool:
	var first: int = a["layer"]
	var second: int = b["layer"]
	return first < second


static func post_stack(root: Node, stack_node: Node) -> Array:
	var quads: Array = []
	var layers: Array = []
	for child: Node in stack_node.get_children():
		if not child.has_meta(POST_META):
			continue
		var item: Dictionary = {"name": str(child.name), "path": SceneAccess.node_path(root, child), "effect": child.get_meta(POST_META)}
		if child is CanvasLayer:
			var layer: CanvasLayer = child
			item["method"] = "canvas_layer"
			item["layer"] = layer.layer
			item["enabled"] = layer.get_child_count() > 0 and (layer.get_child(0) as CanvasItem).visible
			layers.append(item)
		else:
			item["method"] = "screen_quad"
			item["enabled"] = (child as Node3D).visible if child is Node3D else true
			quads.append(item)
	layers.sort_custom(_by_layer)
	return quads + layers
