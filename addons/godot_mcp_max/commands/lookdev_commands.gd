@tool
extends RefCounted
## Look-dev tools that do not render: validate_shader, setup_light_rig and
## apply_look_preset.
##
## validate_shader compiles shader text with core/shader_check.gd (the
## check the shader tools run after every write; it works in a headless
## editor, whose dummy renderer runs the same shader compiler front end) and
## reads the rest from the text: render modes, uniforms
## (core/shader_params.gd), varyings, functions, includes and the built-ins
## that change how a material is drawn. Nothing is saved or assigned.
##
## setup_light_rig and apply_look_preset edit the scene in one undo step
## each through core/visual_batch.gd, with the light and environment code of
## setup_lighting and setup_environment (commands/lighting_commands.gd).

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const Paths := preload("res://addons/godot_mcp_max/core/paths.gd")
const SceneAccess := preload("res://addons/godot_mcp_max/core/scene_access.gd")
const LogBuffer := preload("res://addons/godot_mcp_max/core/log_buffer.gd")
const ShaderSource := preload("res://addons/godot_mcp_max/core/shader_source.gd")
const ShaderCheck := preload("res://addons/godot_mcp_max/core/shader_check.gd")
const ShaderParams := preload("res://addons/godot_mcp_max/core/shader_params.gd")
const RendererInfo := preload("res://addons/godot_mcp_max/core/renderer_info.gd")
const VisualPresets := preload("res://addons/godot_mcp_max/core/visual_presets.gd")
const VisualBatch := preload("res://addons/godot_mcp_max/core/visual_batch.gd")
const LookdevPresets := preload("res://addons/godot_mcp_max/core/lookdev_presets.gd")
const LookdevView := preload("res://addons/godot_mcp_max/core/lookdev_view.gd")
const ValueParser := preload("res://addons/godot_mcp_max/core/value_parser.gd")
const VariantCodec := preload("res://addons/godot_mcp_max/core/variant_codec.gd")
const ResourceFiles := preload("res://addons/godot_mcp_max/core/resource_files.gd")
const NodeRules := preload("res://addons/godot_mcp_max/core/node_rules.gd")
const LightingCommands := preload("res://addons/godot_mcp_max/commands/lighting_commands.gd")
const VisualSceneCommands := preload("res://addons/godot_mcp_max/commands/visual_scene_commands.gd")
const ShaderCommands := preload("res://addons/godot_mcp_max/commands/shader_commands.gd")

const CODE_FILE: String = "<code>"
## The path inline code is checked as (relative includes resolve from res://).
const CODE_PATH: String = "res://validate_shader.gdshader"
const MATERIAL_EXTENSIONS: PackedStringArray = ["tres", "res", "material"]
const PROCESSOR_FUNCTIONS: PackedStringArray = ["vertex", "fragment", "light", "start", "process", "sky", "fog"]
const MAX_CODE_LENGTH: int = 200000
const DEFAULT_RIG_NAME: String = "LightRig"
const LOOK_FEATURES: PackedStringArray = ["tonemap", "glow", "ssao", "ssil", "sdfgi", "fog", "volumetric_fog", "adjustments", "sky", "sun"]
## Light types of the rigs and their classes.
const LIGHT_CLASSES: Dictionary[String, String] = {
	"omni": "OmniLight3D", "spot": "SpotLight3D", "directional": "DirectionalLight3D",
}

var _log_buffer: LogBuffer = null
var _check: ShaderCheck = null


func _init(log_buffer: LogBuffer) -> void:
	_log_buffer = log_buffer
	_check = ShaderCheck.new(log_buffer)


func register(router: CommandRouter) -> void:
	router.register("validate_shader", validate_shader)
	router.register("setup_light_rig", setup_light_rig)
	router.register("apply_look_preset", apply_look_preset)


# --- validate_shader ------------------------------------------------------------


## The text to check and where it comes from: {"text", "path" (for includes),
## "file" (reported in errors), "source": {...}} or an error.
func _shader_source(params: Dictionary) -> Variant:
	var given: int = 0
	for key: String in ["path", "code", "node"]:
		if params.get(key) != null:
			given += 1
	if given != 1:
		return Errors.invalid_params("Pass exactly one of path (a shader or material file), code (shader text) or node (a node whose material has a shader).")
	if params.get("code") != null:
		var code: Variant = params.get("code")
		if not code is String or str(code).is_empty():
			return Errors.invalid_params("code must be non-empty shader text.")
		var text: String = code
		if text.length() > MAX_CODE_LENGTH:
			return Errors.invalid_params("code is longer than %d characters." % MAX_CODE_LENGTH)
		var type: Variant = Params.optional_enum(params, "type", "", ShaderSource.SHADER_TYPES)
		if type is Errors.McpError:
			return type
		var declared: Dictionary = ShaderSource.shader_type(text)
		var notes: Array = []
		if not str(type).is_empty():
			if str(declared["type"]).is_empty():
				# Prepended on line 1, so line numbers stay those of the code.
				text = "shader_type %s; %s" % [type, text]
				notes.append("The code has no shader_type; it was checked as shader_type %s." % type)
			elif declared["type"] != type:
				return Errors.invalid_params("type is %s but the code declares shader_type %s." % [type, declared["type"]], "Leave type out, or change the code's shader_type.")
		return {"text": text, "path": CODE_PATH, "file": CODE_FILE, "source": {"kind": "code"}, "notes": notes}
	if params.get("path") != null:
		var raw: Variant = Params.required_string(params, "path")
		if raw is Errors.McpError:
			return raw
		var normalized: Variant = Paths.normalize(str(raw))
		if normalized is Errors.McpError:
			return normalized
		var path: String = normalized
		var extension: String = path.get_extension().to_lower()
		if not FileAccess.file_exists(path):
			return Paths.not_found(path, "file")
		if extension == ShaderCommands.SHADER_EXTENSION or extension == ShaderCommands.INCLUDE_EXTENSION:
			return {"text": FileAccess.get_file_as_string(path), "path": path, "file": path, "source": {"kind": "file", "path": path}, "notes": []}
		if not MATERIAL_EXTENSIONS.has(extension):
			return Errors.invalid_params("%s is neither a shader (.gdshader, .gdshaderinc) nor a material resource (.tres, .res, .material)." % path)
		# Loading compiles the material's shader, which logs its errors;
		# they are reported by the check below, not left in the editor log.
		_log_buffer.begin_capture()
		var loaded: Resource = ResourceLoader.load(path)
		var _load_log: Array[Dictionary] = _log_buffer.end_capture()
		if loaded is ShaderMaterial or loaded is Shader:
			return _from_resource(loaded, {"kind": "material" if loaded is ShaderMaterial else "shader_resource", "path": path})
		return Errors.invalid_params(
			"%s is a %s, not a ShaderMaterial." % [path, loaded.get_class() if loaded != null else "file Godot could not load"],
			"validate_shader checks shaders; a StandardMaterial3D has none."
		)
	var node_param: Variant = Params.required_string(params, "node")
	if node_param is Errors.McpError:
		return node_param
	var target: Variant = await SceneAccess.target(params, _log_buffer)
	if target is Errors.McpError:
		return target
	var info: Dictionary = target
	var root: Node = info["root"]
	var resolved: Variant = SceneAccess.resolve(root, str(node_param), "node")
	if resolved is Errors.McpError:
		return resolved
	var node: Node = resolved
	var label: String = SceneAccess.node_path(root, node)
	var surface: Variant = params.get("surface")
	var picked: Array[Dictionary] = []
	if surface != null:
		var surface_target: String = ""
		if surface is int or surface is float:
			surface_target = "surface_%d" % Params.whole(surface)
		elif surface is String:
			surface_target = surface
		else:
			return Errors.invalid_params("surface must be a surface index or a material target such as material_override.")
		var resolved_target: Variant = ShaderParams.resolve_target(node, surface_target, label)
		if resolved_target is Errors.McpError:
			return resolved_target
		var access: Dictionary = resolved_target
		var object: Object = access["object"]
		picked.append({"target": access["target"], "material": object.get(str(access["property"]))})
	else:
		for entry: Dictionary in ShaderParams.targets_of(node):
			var material: Variant = node.get_indexed(NodePath(str(entry["property"])))
			if material is ShaderMaterial:
				picked.append({"target": entry["target"], "material": material})
				break
		if picked.is_empty() and node is MeshInstance3D and (node as MeshInstance3D).mesh != null:
			var mesh: Mesh = (node as MeshInstance3D).mesh
			for i: int in mesh.get_surface_count():
				if mesh.surface_get_material(i) is ShaderMaterial:
					picked.append({"target": "mesh surface %d" % i, "material": mesh.surface_get_material(i)})
					break
	var material_value: Variant = picked[0]["material"] if not picked.is_empty() else null
	if not material_value is ShaderMaterial:
		var targets: Array = []
		for entry: Dictionary in ShaderParams.targets_of(node):
			targets.append(entry["target"])
		return Errors.invalid_params(
			"%s has no ShaderMaterial%s." % [label, " at %s" % picked[0]["target"] if not picked.is_empty() else ""],
			"Its material targets: %s. Pass surface to pick one." % (", ".join(PackedStringArray(targets)) if not targets.is_empty() else "none"),
			{"targets": targets}
		)
	var shader_material: ShaderMaterial = material_value
	return _from_resource(shader_material, {"kind": "node", "node": label, "target": picked[0]["target"]})


## Source of a ShaderMaterial or Shader resource.
static func _from_resource(resource: Resource, source: Dictionary) -> Variant:
	var shader: Shader = resource as Shader
	if resource is ShaderMaterial:
		shader = (resource as ShaderMaterial).shader
		if shader == null:
			return Errors.invalid_params("The ShaderMaterial has no shader.", "Assign one with assign_shader_material.")
	var shader_path: String = shader.resource_path
	var built_in: bool = shader_path.is_empty() or shader_path.contains("::")
	var file: String = shader_path if not built_in else "<built-in shader>"
	# Relative includes of a built-in shader resolve from its material's file.
	var include_base: String = shader_path
	if built_in:
		include_base = str(source.get("path", CODE_PATH)).get_slice("::", 0)
		if include_base.is_empty():
			include_base = CODE_PATH
	var out_source: Dictionary = source.duplicate()
	out_source["shader"] = null
	if not built_in:
		out_source["shader"] = shader_path
	return {"text": shader.code, "path": include_base, "file": file, "source": out_source, "notes": []}


## Returns {"valid", "compiled", "reason"?, "source", "errors", "warnings",
## "shader_type", "render_modes", "uniforms", "varyings", "functions",
## "constants", "includes", "uses", "notes"}.
func validate_shader(params: Dictionary) -> Variant:
	var found: Variant = await _shader_source(params)
	if found is Errors.McpError:
		return found
	var source: Dictionary = found
	var text: String = source["text"]
	var path: String = source["path"]
	var file: String = source["file"]
	var checked: Dictionary = _check.check(text, path)
	var compiled: bool = checked["checked"]
	var errors: Array = []
	for item: Variant in checked["errors"]:
		var error: Dictionary = item
		errors.append(_describe_error(error, text, file))
	var shader: Shader = checked["shader"]
	var engine_uniforms: Array = checked["engine_uniforms"]
	var uniforms: Array = []
	for uniform: Dictionary in ShaderParams.describe_uniforms(text, path, engine_uniforms, shader):
		var entry: Dictionary = {"name": uniform["name"], "type": uniform["type"], "value_type": uniform["value_type"], "line": uniform["line"]}
		for key: String in ["hint", "group", "default", "file", "array_size", "instance", "global"]:
			if uniform.has(key):
				entry[key] = uniform[key]
		uniforms.append(entry)
	var texts: Array = _texts(text, path, file)
	var structure: Dictionary = _structure(texts)
	var warnings: Array = _warnings(texts, structure, uniforms)
	var uses: Dictionary = _uses(texts)
	var shader_type: Variant = checked["shader_type"]
	var result: Dictionary = {
		"valid": checked["valid"],
		"compiled": compiled,
		"source": source["source"],
		"errors": errors,
		"warnings": warnings,
		"shader_type": shader_type,
		"render_modes": structure["render_modes"],
		"uniforms": uniforms,
		"varyings": structure["varyings"],
		"functions": structure["functions"],
		"constants": structure["constants"],
		"includes": _include_tree(text, path, 0),
		"uses": uses,
		"notes": source["notes"] + _notes(str(shader_type) if shader_type != null else "", uses, structure),
	}
	if not compiled:
		result["reason"] = "An include file (.gdshaderinc) is not a shader on its own: it is compiled as part of the shaders that include it. Validate one of those to compile it; the static part is listed here."
	return result


## An error entry: {"line", "column"?, "message", "file", "include_chain"?,
## "source_line"}.
static func _describe_error(error: Dictionary, text: String, file: String) -> Dictionary:
	var line: int = error.get("line", 0)
	var error_file: String = str(error.get("file", ""))
	var out: Dictionary = {"line": line, "message": error["message"], "file": file}
	var lines: PackedStringArray = text.split("\n")
	if not error_file.is_empty() and error_file != file:
		out["file"] = error_file
		out["include_chain"] = [{"file": file, "line": error.get("include_line", 0)}]
		lines = FileAccess.get_file_as_string(error_file).split("\n") if FileAccess.file_exists(error_file) else PackedStringArray()
	var source_line: String = lines[line - 1] if line >= 1 and line <= lines.size() else ""
	out["source_line"] = source_line.strip_edges(false, true)
	var quoted: RegEx = RegEx.create_from_string("'([^']+)'")
	for found: RegExMatch in quoted.search_all(str(error["message"])):
		var at: int = source_line.find(found.get_string(1))
		if at >= 0:
			out["column"] = at + 1
			break
	return out


## [[file label, comment-free text with preprocessor lines blanked]] of the
## shader and every file it includes.
static func _texts(text: String, path: String, file: String) -> Array:
	var out: Array = []
	var seen: Dictionary = {}
	var queue: Array = [[file, text, path, 0]]
	while not queue.is_empty():
		var item: Array = queue.pop_front()
		var body: String = item[1]
		var lines: PackedStringArray = ShaderSource.strip_comments(body).split("\n")
		for i: int in lines.size():
			if lines[i].strip_edges().begins_with("#"):
				lines[i] = " ".repeat(lines[i].length())
		out.append([item[0], "\n".join(lines)])
		var depth: int = item[3]
		if depth >= ShaderSource.MAX_INCLUDE_DEPTH:
			continue
		for entry: Dictionary in ShaderSource.includes(body, str(item[2])):
			var include_path: String = entry["path"]
			if seen.has(include_path) or not FileAccess.file_exists(include_path):
				continue
			seen[include_path] = true
			queue.append([include_path, FileAccess.get_file_as_string(include_path), include_path, depth + 1])
	return out


## The includes of text, nested: [{"include", "path", "line", "exists",
## "includes"}].
static func _include_tree(text: String, path: String, depth: int) -> Array:
	var out: Array = []
	for entry: Dictionary in ShaderSource.includes(text, path):
		var include_path: String = entry["path"]
		var exists: bool = include_path.begins_with("res://") and FileAccess.file_exists(include_path)
		var item: Dictionary = {"include": entry["include"], "path": include_path, "line": entry["line"], "exists": exists}
		if exists and depth < ShaderSource.MAX_INCLUDE_DEPTH:
			item["includes"] = _include_tree(FileAccess.get_file_as_string(include_path), include_path, depth + 1)
		out.append(item)
	return out


## Render modes, varyings, constants and functions declared in the texts.
static func _structure(texts: Array) -> Dictionary:
	var render_modes: Array = []
	var varyings: Array = []
	var constants: Array = []
	var functions: Array = []
	var varying_re: RegEx = RegEx.create_from_string("^varying\\s+(?:(flat|smooth)\\s+)?(?:(?:lowp|mediump|highp)\\s+)?([A-Za-z_]\\w*)\\s+([A-Za-z_]\\w*)")
	var const_re: RegEx = RegEx.create_from_string("^const\\s+(?:(?:lowp|mediump|highp)\\s+)?([A-Za-z_]\\w*)\\s+([A-Za-z_]\\w*)")
	var mode_re: RegEx = RegEx.create_from_string("^render_mode\\s+(.+)$")
	for item: Variant in texts:
		var pair: Array = item
		var label: String = pair[0]
		var body: String = pair[1]
		for statement: Dictionary in ShaderSource._top_level_statements(body):
			var line: int = statement["line"]
			var statement_text: String = str(statement["text"]).strip_edges()
			var mode: RegExMatch = mode_re.search(statement_text)
			if mode != null:
				for part: String in mode.get_string(1).split(","):
					if not part.strip_edges().is_empty():
						render_modes.append(part.strip_edges())
				continue
			var varying: RegExMatch = varying_re.search(statement_text)
			if varying != null:
				var entry: Dictionary = {"name": varying.get_string(3), "type": varying.get_string(2), "line": line}
				if not varying.get_string(1).is_empty():
					entry["interpolation"] = varying.get_string(1)
				_add_file(entry, label, texts)
				varyings.append(entry)
				continue
			var constant: RegExMatch = const_re.search(statement_text)
			if constant != null:
				var const_entry: Dictionary = {"name": constant.get_string(2), "type": constant.get_string(1), "line": line}
				_add_file(const_entry, label, texts)
				constants.append(const_entry)
		for function: Dictionary in _functions(body):
			_add_file(function, label, texts)
			functions.append(function)
	return {"render_modes": render_modes, "varyings": varyings, "constants": constants, "functions": functions}


static func _add_file(entry: Dictionary, label: String, texts: Array) -> void:
	var first: Array = texts[0]
	if label != str(first[0]):
		entry["file"] = label


## Top-level function definitions: [{"name", "returns", "arguments",
## "line"}].
static func _functions(body: String) -> Array:
	var out: Array = []
	var signature: RegEx = RegEx.create_from_string("(?:(?:lowp|mediump|highp)\\s+)?([A-Za-z_]\\w*)\\s+([A-Za-z_]\\w*)\\s*\\(([^()]*)\\)\\s*$")
	var depth: int = 0
	var start: int = 0
	for i: int in body.length():
		var c: String = body[i]
		if c == "{":
			if depth == 0:
				var head: String = body.substr(start, i - start)
				var found: RegExMatch = signature.search(head)
				if found != null and found.get_string(1) != "struct":
					var name_at: int = start + found.get_start(2)
					out.append({
						"name": found.get_string(2),
						"returns": found.get_string(1),
						"arguments": found.get_string(3).strip_edges().replace("\n", " "),
						"line": body.substr(0, name_at).count("\n") + 1,
					})
			depth += 1
		elif c == "}":
			depth = maxi(0, depth - 1)
			if depth == 0:
				start = i + 1
		elif c == ";" and depth == 0:
			start = i + 1
	return out


## How often a word appears in all texts.
static func _count(texts: Array, word: String) -> int:
	var re: RegEx = RegEx.create_from_string("\\b%s\\b" % word)
	var total: int = 0
	for item: Variant in texts:
		var pair: Array = item
		total += re.search_all(str(pair[1])).size()
	return total


## Unused declarations, as the editor's shader panel reports them.
static func _warnings(texts: Array, structure: Dictionary, uniforms: Array) -> Array:
	var out: Array = []
	for uniform: Dictionary in uniforms:
		if _count(texts, str(uniform["name"])) <= 1:
			out.append(_warning("unused_uniform", "The uniform %s is declared but never used." % uniform["name"], uniform))
	var varyings: Array = structure["varyings"]
	for varying: Dictionary in varyings:
		if _count(texts, str(varying["name"])) <= 1:
			out.append(_warning("unused_varying", "The varying %s is declared but never used." % varying["name"], varying))
	var constants: Array = structure["constants"]
	for constant: Dictionary in constants:
		if _count(texts, str(constant["name"])) <= 1:
			out.append(_warning("unused_constant", "The constant %s is declared but never used." % constant["name"], constant))
	var functions: Array = structure["functions"]
	for function: Dictionary in functions:
		var name: String = function["name"]
		if not PROCESSOR_FUNCTIONS.has(name) and _count(texts, name) <= 1:
			out.append(_warning("unused_function", "The function %s is never called." % name, function))
	return out


static func _warning(code: String, message: String, entry: Dictionary) -> Dictionary:
	var out: Dictionary = {"code": code, "message": message, "line": entry.get("line", 0)}
	if entry.has("file"):
		out["file"] = entry["file"]
	return out


## Built-ins that change how the material is drawn.
static func _uses(texts: Array) -> Dictionary:
	return {
		"screen_texture": _count(texts, "hint_screen_texture") + _count(texts, "SCREEN_TEXTURE") > 0,
		"depth_texture": _count(texts, "hint_depth_texture") + _count(texts, "DEPTH_TEXTURE") > 0,
		"normal_roughness": _count(texts, "hint_normal_roughness_texture") > 0,
		"time": _count(texts, "TIME") > 0,
		"discard": _count(texts, "discard") > 0,
		"alpha": _count(texts, "ALPHA") > 0,
	}


static func _notes(shader_type: String, uses: Dictionary, structure: Dictionary) -> Array:
	var notes: Array = []
	var modes: Array = structure["render_modes"]
	if uses["screen_texture"]:
		notes.append("Reads the screen texture: the material is drawn in the transparent pass, after opaque objects, and sees only what was drawn before it (not other transparent objects).")
	if uses["depth_texture"]:
		notes.append("Reads the depth texture: drawn in the transparent pass; the depth holds opaque objects only.")
	if uses["normal_roughness"]:
		notes.append("Reads the normal-roughness buffer, which only the Forward+ renderer has%s." % ("; this project uses %s" % RendererInfo.describe()["name"] if RendererInfo.method() != "forward_plus" else ""))
	if uses["alpha"] and shader_type == "spatial" and not modes.has("depth_prepass_alpha"):
		notes.append("Writes ALPHA: the material is drawn in the transparent pass (sorted per object, no shadows received by default). For cut-outs prefer ALPHA_SCISSOR_THRESHOLD, which stays opaque.")
	if uses["discard"] and shader_type == "spatial":
		notes.append("Uses discard: the material stays opaque but loses some early depth testing; ALPHA_SCISSOR_THRESHOLD is the usual alternative for cut-outs.")
	if uses["time"]:
		notes.append("Animates with TIME: captures taken at different moments differ.")
	if modes.has("unshaded"):
		notes.append("render_mode unshaded: lights, shadows and the environment's ambient light do not change its colour.")
	return notes


# --- setup_light_rig ------------------------------------------------------------


## Returns the edit fields plus {"rig", "path", "lights": [{"path", "type",
## "role", "energy", "color"}], "target", "bounds", "replaced", "notes"}.
func setup_light_rig(params: Dictionary) -> Variant:
	var rig: Variant = Params.optional_enum(params, "rig", "", PackedStringArray(LookdevPresets.RIGS.keys()))
	if rig is Errors.McpError or str(rig).is_empty():
		return Errors.invalid_params("rig must be one of: %s." % ", ".join(PackedStringArray(LookdevPresets.RIGS.keys())), "", {"allowed": LookdevPresets.RIGS.keys()})
	var name_param: Variant = Params.optional_string(params, "name", DEFAULT_RIG_NAME)
	if name_param is Errors.McpError:
		return name_param
	var bad_name: Errors.McpError = NodeRules.check_node_name(str(name_param), "name")
	if bad_name != null:
		return bad_name
	var replace: Variant = Params.optional_bool(params, "replace", false)
	if replace is Errors.McpError:
		return replace
	var shadows: Variant = Params.optional_bool(params, "shadows", true)
	if shadows is Errors.McpError:
		return shadows
	var intensity: float = 1.0
	if params.get("intensity") != null:
		var raw_intensity: Variant = params.get("intensity")
		if not (raw_intensity is float or raw_intensity is int) or Params.num(raw_intensity) <= 0.0 or Params.num(raw_intensity) > 100.0:
			return Errors.invalid_params("intensity must be a number above 0 and at most 100 (1 is the rig's own energy).")
		intensity = Params.num(raw_intensity)
	var key_color: Variant = null
	if params.get("key_color") != null:
		var parsed: Dictionary = ValueParser.parse(params.get("key_color"), TYPE_COLOR, PROPERTY_HINT_NONE, "", "key_color")
		if not parsed["ok"]:
			return ValueParser.to_error(parsed, "key_color")
		key_color = parsed["value"]
	var target_info: Variant = await SceneAccess.target(params, _log_buffer)
	if target_info is Errors.McpError:
		return target_info
	var info: Dictionary = target_info
	var root: Node = info["root"]
	var parent_result: Variant = VisualSceneCommands.parent_node(root, params)
	if parent_result is Errors.McpError:
		return parent_result
	var parent: Node = parent_result
	var target_node: Node = root
	var target_label: String = "."
	if params.get("target") != null:
		var target_text: Variant = Params.required_string(params, "target")
		if target_text is Errors.McpError:
			return target_text
		var resolved: Variant = SceneAccess.resolve(root, str(target_text), "target")
		if resolved is Errors.McpError:
			return resolved
		if not resolved is Node3D:
			var other: Node = resolved
			return Errors.invalid_params("target must be a 3D node; %s is a %s." % [str(target_text), other.get_class()])
		target_node = resolved
		target_label = SceneAccess.node_path(root, target_node)
	var bounds: Dictionary = LookdevView.bounds(target_node)
	var existing: Node = parent.get_node_or_null(NodePath(str(name_param)))
	if existing != null and replace != true:
		return Errors.already_exists(
			"%s already has a child named %s." % [SceneAccess.node_path(root, parent), name_param],
			"Pass replace: true to replace that rig, or another name.",
			{"path": SceneAccess.node_path(root, existing)}
		)
	if existing != null and existing.owner != root and existing != root:
		return Errors.invalid_params("%s is not part of this scene and cannot be replaced." % SceneAccess.node_path(root, existing))
	var batch: VisualBatch = VisualBatch.new(root)
	if existing != null:
		batch.remove_node(existing)
	var holder: Node3D = Node3D.new()
	holder.name = str(name_param)
	var parent_global: Transform3D = (parent as Node3D).global_transform if parent is Node3D else Transform3D.IDENTITY
	var center: Vector3 = bounds["center"]
	var radius: float = bounds["radius"]
	var lights: Array = []
	var names: Dictionary = {}
	var specs: Array = LookdevPresets.RIGS[rig]
	for spec_value: Variant in specs:
		var spec: Dictionary = spec_value
		var type_name: String = spec["type"]
		var light: Light3D = ClassDB.instantiate(LIGHT_CLASSES[type_name])
		var light_name: String = spec["name"]
		while names.has(light_name):
			light_name += "2"
		names[light_name] = true
		light.name = light_name
		var direction: Vector3 = LookdevView.direction(Params.num(spec["yaw"]), Params.num(spec["pitch"]))
		var energy: float = Params.num(spec["energy"]) * intensity
		var world: Transform3D = Transform3D.IDENTITY
		if type_name == "directional":
			world = Transform3D(Basis.looking_at(-direction, Vector3.UP if absf(direction.y) < 0.999 else Vector3.FORWARD), center)
		else:
			var distance: float = radius * Params.num(spec["distance"])
			var position: Vector3 = center + direction * distance
			world = Transform3D(Basis.looking_at(center - position, Vector3.UP if absf(direction.y) < 0.999 else Vector3.FORWARD), position)
			var attenuation: float = Params.num(light.get("omni_attenuation" if type_name == "omni" else "spot_attenuation"))
			energy *= pow(maxf(distance, 0.01) / LookdevPresets.REFERENCE_DISTANCE, attenuation)
			var light_range: float = distance * 2.5 + radius
			if type_name == "omni":
				light.set("omni_range", light_range)
			else:
				light.set("spot_range", light_range)
				light.set("spot_angle", clampf(rad_to_deg(atan(radius * 1.5 / distance)), 15.0, 60.0))
		light.transform = parent_global.affine_inverse() * world
		var color: Color = Color.html(str(spec["color"]))
		var role: String = spec["role"]
		if key_color != null and (role == "key" or role == "sun"):
			color = key_color
		light.light_color = color
		light.light_energy = energy
		light.shadow_enabled = spec["shadows"] == true and shadows == true
		if spec.has("size"):
			light.light_size = Params.num(spec["size"]) * radius
		holder.add_child(light)
		lights.append({"node": light, "type": type_name, "role": role, "energy": snappedf(energy, 0.0001), "color": "#" + color.to_html(false)})
	batch.add_node(parent, holder)
	var fields: Variant = batch.commit("Set up light rig (%s)" % rig)
	if fields is Errors.McpError:
		return fields
	var out_lights: Array = []
	for entry: Dictionary in lights:
		var light_node: Node = entry["node"]
		out_lights.append({"path": SceneAccess.node_path(root, light_node), "type": entry["type"], "role": entry["role"], "energy": entry["energy"], "color": entry["color"]})
	var notes: Array = []
	var others: int = 0
	var other_suns: int = 0
	for light: Node in root.find_children("*", "Light3D", true, false):
		if holder.is_ancestor_of(light) or light.owner != root:
			continue
		others += 1
		if light is DirectionalLight3D and (light as Node3D).visible:
			other_suns += 1
	if others > 0:
		notes.append("The scene has %d other light%s, which still light it too." % [others, "s" if others != 1 else ""])
	var has_sun: bool = false
	for spec_value: Variant in specs:
		var spec: Dictionary = spec_value
		if spec["type"] == "directional":
			has_sun = true
	if has_sun and other_suns > 0:
		notes.append("With this rig's directional light the scene has more than one sun.")
	if not has_sun and other_suns == 0:
		notes.append("The scene has no DirectionalLight3D, so the editor's 3D view still adds its preview sun (the game has none); the look-dev captures leave it out.")
	if not bounds["found"]:
		notes.append("%s has no visible geometry; the rig is placed around its position with a radius of 1 m." % target_label)
	if RendererInfo.method() == "gl_compatibility":
		notes.append("The Compatibility renderer ignores light_size (soft shadows of omni and spot lights).")
	var result: Dictionary = {
		"rig": rig,
		"path": SceneAccess.node_path(root, holder),
		"lights": out_lights,
		"target": target_label,
		"bounds": LookdevView.bounds_json(bounds),
		"replaced": existing != null,
		"renderer": RendererInfo.describe(),
		"notes": notes,
	}
	return VisualSceneCommands.finish(result, fields, info["flags"])


# --- apply_look_preset ----------------------------------------------------------


## Returns the edit fields plus {"preset", "strength", "world_environment",
## "sun"?, "applied": {<setting>: {"old", "new"}}, "skipped": [{"feature",
## "reason"}], "renderer", "warnings"}.
func apply_look_preset(params: Dictionary) -> Variant:
	var preset: Variant = Params.optional_enum(params, "preset", "", PackedStringArray(LookdevPresets.LOOKS.keys()))
	if preset is Errors.McpError or str(preset).is_empty():
		return Errors.invalid_params("preset must be one of: %s." % ", ".join(PackedStringArray(LookdevPresets.LOOKS.keys())), "", {"allowed": LookdevPresets.LOOKS.keys()})
	var strength: float = 1.0
	if params.get("strength") != null:
		var raw_strength: Variant = params.get("strength")
		if not (raw_strength is float or raw_strength is int) or Params.num(raw_strength) < 0.0 or Params.num(raw_strength) > 1.0:
			return Errors.invalid_params("strength must be a number from 0 to 1.")
		strength = Params.num(raw_strength)
	var features: Variant = Params.optional_string_array(params, "features", LOOK_FEATURES, 20)
	if features is Errors.McpError:
		return features
	var feature_list: PackedStringArray = features
	for feature: String in feature_list:
		if not LOOK_FEATURES.has(feature):
			return Errors.invalid_params("Unknown feature %s; features are: %s." % [feature, ", ".join(LOOK_FEATURES)], "", {"allowed": Array(LOOK_FEATURES)})
	if feature_list.is_empty():
		return Errors.invalid_params("features must name at least one feature.")
	var renderer_check: Variant = Params.optional_bool(params, "renderer_check", true)
	if renderer_check is Errors.McpError:
		return renderer_check
	var look: Dictionary = LookdevPresets.LOOKS[preset]
	var preset_groups: Dictionary = VisualPresets.ENVIRONMENT[str(look["environment"])]
	var skipped: Array = []
	var warnings: Array = []
	var groups: Dictionary = {}
	var ignored: Array = RendererInfo.IGNORED_GROUPS.get(RendererInfo.method(), [])
	for feature: String in feature_list:
		var feature_groups: Array = LookdevPresets.FEATURE_GROUPS[feature]
		for group_value: Variant in feature_groups:
			var group: String = group_value
			var wanted: Dictionary = {}
			if preset_groups.has(group):
				var preset_group: Dictionary = preset_groups[group]
				wanted = preset_group.duplicate(true)
			elif VisualPresets.ENVIRONMENT_GROUPS_OFF.has(group):
				var off: Dictionary = VisualPresets.ENVIRONMENT_GROUPS_OFF[group]
				wanted = off.duplicate(true)
			else:
				continue
			if wanted.get("enabled") == true and ignored.has(group):
				var reason: String = "The %s renderer does not draw %s; it shows only with Forward+." % [RendererInfo.describe()["name"], group]
				if renderer_check == true:
					skipped.append({"feature": feature, "reason": reason})
					continue
				warnings.append(reason)
			groups[group] = wanted
	var sun_input: Variant = look["sun"]
	var wants_sun: bool = feature_list.has("sun")
	if wants_sun and sun_input == null:
		skipped.append({"feature": "sun", "reason": "The %s look has no sun." % preset})
		wants_sun = false
	if groups.is_empty() and not wants_sun:
		return Errors.invalid_params(
			"Nothing to apply: every feature asked for was skipped.",
			"See data.skipped; pass renderer_check: false to apply them anyway.",
			{"skipped": skipped}
		)
	var target_info: Variant = await SceneAccess.target(params, _log_buffer)
	if target_info is Errors.McpError:
		return target_info
	var info: Dictionary = target_info
	var root: Node = info["root"]
	var batch: VisualBatch = VisualBatch.new(root)
	var environment_path: Variant = null
	var created: Array = []
	if not groups.is_empty():
		var planned: Variant = _plan_look_environment(batch, root, groups, strength)
		if planned is Errors.McpError:
			batch.discard()
			return planned
		var planned_info: Dictionary = planned
		environment_path = planned_info["path"]
		if planned_info["created"]:
			created.append(planned_info["path"])
	var sun_path: Variant = null
	if wants_sun:
		var sun_data: Dictionary = sun_input
		var sun_planned: Variant = _plan_look_sun(batch, root, sun_data, strength)
		if sun_planned is Errors.McpError:
			batch.discard()
			return sun_planned
		var sun_info: Dictionary = sun_planned
		sun_path = sun_info["path"]
		var sun_created: Array = sun_info["created"]
		created.append_array(sun_created)
	var fields: Variant = batch.commit("Apply look preset (%s)" % preset)
	if fields is Errors.McpError:
		return fields
	var applied: Dictionary = {}
	for change: Dictionary in batch.changes():
		if change.get("unchanged") == true:
			continue
		applied[str(change["property"])] = {"old": change["old_value"], "new": change["value"]}
	var result: Dictionary = {
		"preset": preset,
		"strength": strength,
		"world_environment": environment_path,
		"applied": applied,
		"skipped": skipped,
		"created": created,
		"renderer": RendererInfo.describe(),
		"warnings": warnings,
	}
	if sun_path != null:
		result["sun"] = sun_path
	return VisualSceneCommands.finish(result, fields, info["flags"])


## Plans the environment groups on the scene's WorldEnvironment (made when
## missing). Values move strength of the way from the current ones.
## Returns {"path", "created"} or an error.
static func _plan_look_environment(batch: VisualBatch, root: Node, groups: Dictionary, strength: float) -> Variant:
	var all: Array[Node] = []
	for found: Node in [root] + root.find_children("*", "WorldEnvironment", true, false):
		if found is WorldEnvironment and (found == root or found.owner == root) and not all.has(found):
			all.append(found)
	if all.size() > 1:
		return Errors.invalid_params(
			"The scene has %d WorldEnvironment nodes; only one is used at a time." % all.size(),
			"Delete the extra ones with delete_node, or set the one you want with setup_environment path."
		)
	var holder: WorldEnvironment = null
	var created: bool = false
	if all.size() == 1:
		holder = all[0] as WorldEnvironment
	else:
		holder = WorldEnvironment.new()
		holder.name = VisualBatch.unique_name(root, "WorldEnvironment")
		created = true
		batch.add_node(root, holder)
	var environment: Environment = holder.environment
	if environment != null and not ResourceFiles.own_file(environment, root).is_empty():
		return Errors.invalid_params(
			"The environment of %s is saved in its own file (%s); changing it here would change every scene that uses it." % [SceneAccess.node_path(root, holder), ResourceFiles.own_file(environment, root)],
			"Give the scene its own copy with setup_environment save_as, or change the file with edit_resource.",
			{"resource": ResourceFiles.own_file(environment, root)}
		)
	var values: Variant = LightingCommands._environment_values(groups)
	if values is Errors.McpError:
		return values
	var value_list: Array = values
	var live: bool = environment != null and not created
	if live and strength < 1.0:
		value_list = _blend_values(value_list, environment, strength)
	var err: Errors.McpError = null
	if live:
		err = LightingCommands._plan_environment(batch, holder, environment, true, value_list)
	else:
		var working: Environment = Environment.new()
		err = LightingCommands._plan_environment(batch, holder, working, false, value_list)
		if err == null:
			if created:
				holder.environment = working
			else:
				VisualSceneCommands._assign_object(batch, holder, "environment", working, "environment")
	if err != null:
		return err
	return {"path": SceneAccess.node_path(root, holder) if not created else str(holder.name), "created": created}


## The environment values with numbers and colours moved strength of the way
## from object's current values (switches and modes are kept as they are).
static func _blend_values(values: Array, object: Object, strength: float) -> Array:
	var info_by_name: Dictionary = {}
	for property: Dictionary in object.get_property_list():
		info_by_name[str(property["name"])] = property
	var out: Array = []
	for item: Variant in values:
		var entry: Array = item
		var property_name: String = entry[0]
		if not info_by_name.has(property_name):
			out.append(entry)
			continue
		var property_info: Dictionary = info_by_name[property_name]
		out.append([property_name, blend(object.get(property_name), entry[1], property_info, strength), entry[2]])
	return out


## raw parsed for the property, moved strength of the way from current when
## both are numbers or colours; raw as it is otherwise.
static func blend(current: Variant, raw: Variant, property: Dictionary, strength: float) -> Variant:
	var parsed: Dictionary = ValueParser.parse_property(raw, property, "value")
	if not parsed.get("ok", false):
		return raw
	var wanted: Variant = parsed["value"]
	if wanted is float and (current is float or current is int):
		return lerpf(Params.num(current), Params.num(wanted), strength)
	if wanted is Color and current is Color:
		var from: Color = current
		var to: Color = wanted
		return "#" + from.lerp(to, strength).to_html(true)
	return raw


## Plans the sun of a look: the scene's first DirectionalLight3D (visible
## ones first), or a new one named Sun under a Lighting node (where
## setup_lighting keeps it). Returns {"path", "created": [paths]} or an
## error.
static func _plan_look_sun(batch: VisualBatch, root: Node, sun_input: Dictionary, strength: float) -> Variant:
	var sun: DirectionalLight3D = null
	for found: Node in root.find_children("*", "DirectionalLight3D", true, false):
		if found.owner != root:
			continue
		if sun == null or (not sun.visible and (found as Node3D).visible):
			sun = found
	var input: Dictionary = sun_input.duplicate(true)
	input["type"] = "directional"
	input["name"] = LightingCommands.SUN_NAME
	if sun != null:
		input["name"] = str(sun.name)
		if strength < 1.0:
			for key: String in ["energy", "color"]:
				if not input.has(key):
					continue
				var property: String = LightingCommands.LIGHT_KEYS[key]
				for info: Dictionary in sun.get_property_list():
					if str(info["name"]) == property:
						input[key] = blend(sun.get(property), input[key], info, strength)
		# Degrees turned to radians and back do not always give the same
		# float; a sun already at the look's angle keeps its rotation, so a
		# second call changes nothing.
		var wanted_rotation: Array = input.get("rotation_degrees", [])
		if wanted_rotation.size() == 3:
			var wanted_vector: Vector3 = Vector3(Params.num(wanted_rotation[0]), Params.num(wanted_rotation[1]), Params.num(wanted_rotation[2]))
			if sun.rotation_degrees.is_equal_approx(wanted_vector) or (sun.rotation_degrees - wanted_vector).length() < 0.001:
				input.erase("rotation_degrees")
		var err: Errors.McpError = LightingCommands._plan_light(batch, sun, true, input)
		if err != null:
			return err
		return {"path": SceneAccess.node_path(root, sun), "created": []}
	var created: Array = []
	var holder: Node = root.get_node_or_null(NodePath(LightingCommands.LIGHTING_NODE))
	var holder_live: bool = holder != null
	if holder != null and not holder is Node3D:
		return Errors.invalid_params("The scene root has a child %s that is not a Node3D; the new sun cannot go there." % LightingCommands.LIGHTING_NODE)
	if holder == null:
		holder = Node3D.new()
		holder.name = LightingCommands.LIGHTING_NODE
		batch.add_node(root, holder)
		created.append(LightingCommands.LIGHTING_NODE)
	var light: DirectionalLight3D = DirectionalLight3D.new()
	light.name = VisualBatch.unique_name(holder, LightingCommands.SUN_NAME) if holder_live else LightingCommands.SUN_NAME
	if holder_live:
		batch.add_node(holder, light)
	else:
		holder.add_child(light)
	var plan_err: Errors.McpError = LightingCommands._plan_light(batch, light, false, input)
	if plan_err != null:
		return plan_err
	var path: String = "%s/%s" % [LightingCommands.LIGHTING_NODE, light.name]
	created.append(path)
	return {"path": path, "created": created}
