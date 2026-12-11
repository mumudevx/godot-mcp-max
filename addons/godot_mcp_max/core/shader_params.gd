@tool
extends RefCounted
## Shader uniforms and the materials that hold their values, shared by the
## shader tools in the editor and the game bridge (no editor classes).
##
## A uniform is described by merging what the engine reports for a valid
## shader (the material property's type and hint) with what
## core/shader_source.gd reads from the text (hint names as written,
## defaults, groups, instance and global uniforms).
##
## Material targets on a node: "material" (CanvasItem, FogVolume),
## "material_override" and "material_overlay" (GeometryInstance3D),
## "surface_<n>" (MeshInstance3D surface override n), "process_material"
## (GPUParticles2D/3D), or any property path that holds a material
## ("mesh:material", "environment:sky:sky_material").

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const ShaderSource := preload("res://addons/godot_mcp_max/core/shader_source.gd")
const PropertyAccess := preload("res://addons/godot_mcp_max/core/property_access.gd")
const ValueParser := preload("res://addons/godot_mcp_max/core/value_parser.gd")
const VariantCodec := preload("res://addons/godot_mcp_max/core/variant_codec.gd")

const PARAM_PREFIX: String = "shader_parameter/"
const SURFACE_PREFIX: String = "surface_material_override/"
## Godot value types of shader types the engine does not list (instance and
## global uniforms, shaders that do not compile).
const VALUE_TYPES: Dictionary[String, String] = {
	"float": "float", "int": "int", "uint": "int", "bool": "bool",
	"vec2": "Vector2", "vec3": "Vector3", "vec4": "Vector4",
	"ivec2": "Vector2i", "ivec3": "Vector3i", "ivec4": "Vector4i",
	"uvec2": "Vector2i", "uvec3": "Vector3i", "uvec4": "Vector4i",
	"bvec2": "int", "bvec3": "int", "bvec4": "int",
	"mat2": "Transform2D", "mat3": "Basis", "mat4": "Projection",
	"sampler2D": "Texture2D", "isampler2D": "Texture2D", "usampler2D": "Texture2D",
	"sampler2DArray": "TextureLayered", "isampler2DArray": "TextureLayered", "usampler2DArray": "TextureLayered",
	"sampler3D": "Texture3D", "isampler3D": "Texture3D", "usampler3D": "Texture3D",
	"samplerCube": "TextureLayered", "samplerCubeArray": "TextureLayered", "samplerExternalOES": "Texture2D",
}
## Which shader type each kind of target takes.
const SHADER_TYPE_OF_TARGET: Dictionary[String, String] = {
	"material_override": "spatial",
	"material_overlay": "spatial",
	"surface": "spatial",
	"process_material": "particles",
	"sky_material": "sky",
}


# --- uniforms ----------------------------------------------------------------


## The uniforms of shader text: [{"name", "type", "value_type", "hint"?,
## "group"?, "default", "array_size"?, "instance"?, "global"?, "line",
## "file"?}]. engine_uniforms is Shader.get_shader_uniform_list(true) of a
## valid shader (or []); shader, when given, supplies defaults the text does
## not declare (only a real renderer knows them).
static func describe_uniforms(text: String, path: String, engine_uniforms: Array, shader: Shader = null) -> Array:
	var engine: Dictionary = {}
	for info: Dictionary in engine_uniforms:
		var usage: int = info.get("usage", 0)
		if (usage & (PROPERTY_USAGE_GROUP | PROPERTY_USAGE_SUBGROUP | PROPERTY_USAGE_CATEGORY)) != 0:
			continue
		engine[str(info["name"])] = info
	var out: Array = []
	for uniform: Dictionary in ShaderSource.uniforms(text, path):
		var engine_info: Dictionary = engine.get(str(uniform["name"]), {})
		out.append(describe_one(uniform, engine_info, shader))
	return out


## One uniform entry; see describe_uniforms().
static func describe_one(uniform: Dictionary, engine_info: Dictionary, shader: Shader) -> Dictionary:
	var name: String = uniform["name"]
	var type: String = uniform["type"]
	var hints: PackedStringArray = uniform["hints"]
	var array_size: int = uniform["array_size"]
	var entry: Dictionary = {"name": name, "type": type}
	entry["value_type"] = value_type_name(type, hints, array_size, engine_info)
	if not hints.is_empty():
		entry["hint"] = ", ".join(hints)
	var group: String = uniform["group"]
	if not group.is_empty():
		entry["group"] = group
	if array_size >= 0:
		entry["array_size"] = array_size
	var qualifier: String = uniform["qualifier"]
	if qualifier == "instance":
		entry["instance"] = true
	elif qualifier == "global":
		entry["global"] = true
	var default: Variant = ShaderSource.default_value(uniform)
	if default == null and shader != null and qualifier.is_empty():
		default = RenderingServer.shader_get_parameter_default(shader.get_rid(), name)
	entry["default"] = VariantCodec.encode(default)
	entry["line"] = uniform["line"]
	var file: String = uniform["file"]
	if not file.is_empty():
		entry["file"] = file
	return entry


## The Godot type a uniform's value has on a material.
static func value_type_name(type: String, hints: PackedStringArray, array_size: int, engine_info: Dictionary) -> String:
	if not engine_info.is_empty():
		var engine_type: int = engine_info.get("type", TYPE_NIL)
		if engine_type == TYPE_OBJECT:
			var hint_string: String = str(engine_info.get("hint_string", ""))
			return hint_string if not hint_string.is_empty() else "Resource"
		return type_string(engine_type)
	if array_size >= 0:
		return "Array"
	if ShaderSource.has_color_hint(hints) and (type == "vec3" or type == "vec4"):
		return "Color"
	return VALUE_TYPES.get(type, "Variant")


# --- materials on nodes --------------------------------------------------------


## The material targets of a node: [{"target", "property"}], property being
## the property path. MeshInstance3D surfaces appear as surface_<n>.
static func targets_of(node: Node) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for info: Dictionary in node.get_property_list():
		if not _holds_material(info):
			continue
		var name: String = str(info["name"])
		var target: String = name
		if name.begins_with(SURFACE_PREFIX):
			target = "surface_" + name.trim_prefix(SURFACE_PREFIX)
		out.append({"target": target, "property": name})
	return out


static func _holds_material(info: Dictionary) -> bool:
	var type: int = info.get("type", TYPE_NIL)
	if type != TYPE_OBJECT:
		return false
	var usage: int = info.get("usage", 0)
	if (usage & PROPERTY_USAGE_EDITOR) == 0:
		return false
	var hint: int = info.get("hint", PROPERTY_HINT_NONE)
	if hint != PROPERTY_HINT_RESOURCE_TYPE:
		return false
	for part: String in str(info.get("hint_string", "")).split(","):
		var cls: String = part.strip_edges()
		if cls == "Material" or cls == "ShaderMaterial" or (ClassDB.class_exists(cls) and ClassDB.is_parent_class(cls, "Material")):
			return true
	return false


## The default target for a shader type on a node, or "" when there is none.
static func default_target(node: Node, shader_type: String) -> String:
	match shader_type:
		"particles":
			return "process_material" if _has_property(node, "process_material") else ""
		"spatial":
			return "material_override" if node is GeometryInstance3D else ""
		"canvas_item", "fog":
			return "material" if _has_property(node, "material") else ""
	return ""


static func _has_property(object: Object, name: String) -> bool:
	for info: Dictionary in object.get_property_list():
		if str(info["name"]) == name:
			return true
	return false


## Resolves a target on a node. Returns {"object" (holder of the property),
## "property" (its name on object), "path" (the property path on the node),
## "target" (as reported), "kind" (a key of SHADER_TYPE_OF_TARGET, "material"
## or "")} or an error listing the node's targets.
static func resolve_target(node: Node, target: String, node_label: String) -> Variant:
	var text: String = target.strip_edges()
	var path: String = text
	if text.begins_with("surface_") and text.trim_prefix("surface_").is_valid_int():
		path = SURFACE_PREFIX + text.trim_prefix("surface_")
	var access: Variant = PropertyAccess.resolve(node, path, "target")
	if access is Errors.McpError:
		return _no_target(node, text, node_label)
	var found: Dictionary = access
	if not str(found.get("sub", "")).is_empty():
		return _no_target(node, text, node_label)
	var info: Dictionary = found["info"]
	if not _holds_material(info):
		return _no_target(node, text, node_label)
	var property: String = found["property"]
	var kind: String = ""
	if property.begins_with(SURFACE_PREFIX):
		kind = "surface"
	elif SHADER_TYPE_OF_TARGET.has(property):
		kind = property
	elif found["object"] is Mesh:
		kind = "surface"
	elif property == "material":
		kind = "material"
	return {"object": found["object"], "property": property, "path": path, "target": text, "kind": kind}


static func _no_target(node: Node, text: String, node_label: String) -> Errors.McpError:
	var names: Array = []
	for entry: Dictionary in targets_of(node):
		names.append(entry["target"])
	return Errors.invalid_params(
		"%s (a %s) has no material target %s." % [node_label, node.get_class(), text],
		"Targets of this node: %s. A property path to a material also works, for example \"mesh:material\"." % (", ".join(PackedStringArray(names)) if not names.is_empty() else "none"),
		{"target": text, "targets": names}
	)


## The shader type a target takes, or "" when any may do.
static func expected_shader_type(node: Node, resolved: Dictionary) -> String:
	var kind: String = resolved["kind"]
	if SHADER_TYPE_OF_TARGET.has(kind):
		return SHADER_TYPE_OF_TARGET[kind]
	if kind == "material":
		if node is FogVolume:
			return "fog"
		if node is CanvasItem and resolved["object"] == node:
			return "canvas_item"
	return ""


## The first ShaderMaterial on a node: in the node's material properties,
## then in the materials of its mesh. Returns the resolved target (see
## resolve_target) with "material", or null.
static func first_shader_material(node: Node) -> Variant:
	var candidates: Array[String] = []
	for entry: Dictionary in targets_of(node):
		candidates.append(str(entry["target"]))
	if node is MeshInstance3D:
		var mesh: Mesh = (node as MeshInstance3D).mesh
		if mesh != null:
			for info: Dictionary in mesh.get_property_list():
				var name: String = str(info["name"])
				if name == "material" or (name.begins_with("surface_") and name.ends_with("/material")):
					candidates.append("mesh:" + name)
	for candidate: String in candidates:
		var resolved: Variant = resolve_target(node, candidate, "")
		if not resolved is Dictionary:
			continue
		var target: Dictionary = resolved
		var holder: Object = target["object"]
		var value: Variant = holder.get(str(target["property"]))
		if value is ShaderMaterial:
			target["material"] = value
			return target
	return null


# --- parameters ----------------------------------------------------------------


## The parameters of a material: [{"name", "type", "value_type", "hint"?,
## "group"?, "value", "default", "changed", "array_size"?}]. Instance and
## global uniforms are not material parameters and are left out.
static func material_params(material: ShaderMaterial) -> Array:
	var shader: Shader = material.shader
	if shader == null:
		return []
	var out: Array = []
	for entry: Dictionary in describe_uniforms(shader.code, shader.resource_path.get_slice("::", 0), shader.get_shader_uniform_list(true), shader):
		if entry.has("instance") or entry.has("global"):
			continue
		var name: String = entry["name"]
		var raw: Variant = material.get_shader_parameter(name)
		var encoded_default: Variant = entry["default"]
		var value: Variant = VariantCodec.encode(raw) if raw != null else encoded_default
		entry["value"] = value
		entry["changed"] = raw != null and value != encoded_default
		out.append(entry)
	return out


## Plans setting params ({name: raw value}) on a material: [{"param",
## "property", "old", "new", "unchanged"}] or an error. The values are parsed
## for the uniform's type as the material reports it; null resets a
## parameter to the shader's default.
static func plan_params(material: ShaderMaterial, params: Dictionary, label: String) -> Variant:
	var shader: Shader = material.shader
	if shader == null:
		return Errors.invalid_params("%s has no shader, so it has no parameters." % label, "Assign a shader first, for example with assign_shader_material.")
	var infos: Dictionary = {}
	for info: Dictionary in material.get_property_list():
		var prop: String = str(info["name"])
		if prop.begins_with(PARAM_PREFIX):
			infos[prop.trim_prefix(PARAM_PREFIX)] = info
	var declared: Dictionary = {}
	for uniform: Dictionary in ShaderSource.uniforms(shader.code, shader.resource_path.get_slice("::", 0)):
		declared[str(uniform["name"])] = uniform
	var plans: Array = []
	for key: Variant in params:
		var name: String = str(key)
		if not infos.has(name):
			if declared.has(name):
				var uniform: Dictionary = declared[name]
				var qualifier: String = uniform["qualifier"]
				if not qualifier.is_empty():
					return Errors.invalid_params(
						"%s is a %s uniform, not a parameter of the material." % [name, qualifier],
						"Instance uniforms are set per node (the node's instance_shader_parameters/%s property, with update_property); global uniforms in Project Settings > Shader Globals." % name if qualifier == "instance" else "Global uniforms are set in Project Settings > Shader Globals.",
						{"param": name}
					)
				if infos.is_empty():
					return Errors.invalid_params(
						"The shader of %s does not compile, so its parameters cannot be set." % label,
						"Fix the shader first; read_shader or edit_shader report its errors.",
						{"param": name, "shader": shader.resource_path}
					)
			var suggestions: Array = PropertyAccess.suggest(name, infos.keys())
			return Errors.not_found(
				"The shader of %s has no uniform %s." % [label, name],
				"Did you mean %s?" % ", ".join(PackedStringArray(suggestions)) if not suggestions.is_empty() else "List the uniforms with get_shader_params.",
				{"param": name, "suggestions": suggestions, "params": infos.keys()}
			)
		var info: Dictionary = infos[name]
		var new_value: Variant = null
		if params[key] != null:
			var parsed: Dictionary = ValueParser.parse_property(params[key], info, "params.%s" % name)
			if not parsed["ok"]:
				return ValueParser.to_error(parsed, "the shader parameter %s" % name)
			new_value = parsed["value"]
		var old: Variant = material.get_shader_parameter(name)
		plans.append({
			"param": name,
			"property": PARAM_PREFIX + name,
			"old": old,
			"new": new_value,
			"unchanged": PropertyAccess.same_value(old, new_value),
			"warning": range_warning(name, new_value, info),
		})
	return plans


## A warning when a number is outside the uniform's hint_range ("" when it
## is inside, or the uniform has no range). The engine keeps such values, so
## they are set anyway.
static func range_warning(name: String, value: Variant, info: Dictionary) -> String:
	if not (value is float or value is int):
		return ""
	var hint: int = info.get("hint", PROPERTY_HINT_NONE)
	if hint != PROPERTY_HINT_RANGE:
		return ""
	var parts: PackedStringArray = str(info.get("hint_string", "")).split(",")
	if parts.size() < 2 or not parts[0].strip_edges().is_valid_float() or not parts[1].strip_edges().is_valid_float():
		return ""
	var low: float = parts[0].strip_edges().to_float()
	var high: float = parts[1].strip_edges().to_float()
	var number: float = value
	if number >= low and number <= high:
		return ""
	return "%s is %s, outside its hint_range(%s, %s); the value was set as given (the engine does not clamp it)." % [name, _number_text(number), _number_text(low), _number_text(high)]


static func _number_text(number: float) -> String:
	if number == floorf(number) and absf(number) < 1e15:
		return str(int(number))
	return str(snappedf(number, 0.0001))


## The warnings of applied plans (see range_warning), in order.
static func warnings_of(plans: Array) -> Array:
	var out: Array = []
	for plan: Dictionary in plans:
		var warning: String = plan.get("warning", "")
		if not warning.is_empty():
			out.append(warning)
	return out


## The changes entry of a set parameter after it was applied.
static func change_entry(material: ShaderMaterial, plan: Dictionary) -> Dictionary:
	var name: String = plan["param"]
	var now: Variant = material.get_shader_parameter(name)
	var entry: Dictionary = {
		"param": name,
		"old_value": VariantCodec.encode(plan["old"]),
		"value": VariantCodec.encode(now),
		"type": VariantCodec.type_name(now),
	}
	if plan["new"] == null:
		entry["reset"] = true
	if plan["unchanged"]:
		entry["unchanged"] = true
	return entry


## {"class", "path"?, "shader"?} of a material, for results.
static func summary(material: Material) -> Dictionary:
	var out: Dictionary = {"class": material.get_class()}
	if not material.resource_path.is_empty():
		out["path"] = material.resource_path
	if material is ShaderMaterial:
		var shader: Shader = (material as ShaderMaterial).shader
		out["shader"] = null
		if shader != null and not shader.resource_path.is_empty():
			out["shader"] = shader.resource_path
	return out


# --- addressing --------------------------------------------------------------


const MAX_PARAMS_PER_CALL: int = 100


## The ShaderMaterial a call addresses on a node: at target when given, else
## the first one on the node. Returns the resolved target (see
## resolve_target) with "material" or an error.
static func find_material(node: Node, target: String, node_label: String) -> Variant:
	if target.strip_edges().is_empty():
		var first: Variant = first_shader_material(node)
		if first == null:
			var names: Array = []
			for entry: Dictionary in targets_of(node):
				names.append(entry["target"])
			return Errors.not_found(
				"%s (a %s) has no ShaderMaterial." % [node_label, node.get_class()],
				"Give it one with assign_shader_material, or name the material with target (targets of this node: %s)." % (", ".join(PackedStringArray(names)) if not names.is_empty() else "none"),
				{"targets": names}
			)
		return first
	var resolved: Variant = resolve_target(node, target, node_label)
	if resolved is Errors.McpError:
		return resolved
	var found: Dictionary = resolved
	var holder: Object = found["object"]
	var value: Variant = holder.get(str(found["property"]))
	if value == null:
		return Errors.not_found(
			"%s has no material at %s." % [node_label, target],
			"Give it one with assign_shader_material.",
			{"target": target}
		)
	if not value is ShaderMaterial:
		var material: Object = value
		return Errors.invalid_params(
			"The material at %s of %s is a %s, not a ShaderMaterial." % [target, node_label, material.get_class()],
			"Replace it with a shader material with assign_shader_material, or change its properties with update_property.",
			{"target": target, "class": material.get_class()}
		)
	found["material"] = value
	return found


## The values a call sets: param plus value, or params. Returns {name: raw
## value} or an error.
static func requested_params(params: Dictionary) -> Variant:
	var has_single: bool = params.get("param") != null
	var has_many: bool = params.get("params") != null
	if has_single == has_many:
		return Errors.invalid_params(
			"Pass either param and value, or params (an object of uniform name to value).",
			"For example {\"path\": \"Player\", \"param\": \"tint\", \"value\": \"#ff0000\"}."
		)
	var out: Dictionary = {}
	if has_single:
		var name: Variant = params["param"]
		if not name is String or str(name).strip_edges().is_empty():
			return Errors.invalid_params("param must be a non-empty string.")
		if not params.has("value"):
			return Errors.invalid_params("value is required with param (null resets the parameter to the shader's default).")
		out[str(name).strip_edges()] = params["value"]
		return out
	var raw: Variant = params["params"]
	if not raw is Dictionary:
		return Errors.invalid_params("params must be an object of uniform name to value.")
	var dict: Dictionary = raw
	if dict.is_empty():
		return Errors.invalid_params("params must not be empty.")
	if dict.size() > MAX_PARAMS_PER_CALL:
		return Errors.invalid_params("params may hold at most %d entries." % MAX_PARAMS_PER_CALL)
	for key: Variant in dict:
		out[str(key)] = dict[key]
	return out
