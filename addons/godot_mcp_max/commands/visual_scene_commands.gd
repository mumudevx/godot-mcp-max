@tool
extends RefCounted
## 3D scene helpers: add_mesh_instance, set_material_3d, setup_camera_3d,
## focus_node.
##
## Each edit is one undo step in the history of the edited scene, made of the
## same property plans as update_property (core/visual_batch.gd). Values the
## caller gives go through the value parser with the target property's type.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const Paths := preload("res://addons/godot_mcp_max/core/paths.gd")
const SceneAccess := preload("res://addons/godot_mcp_max/core/scene_access.gd")
const NodeRules := preload("res://addons/godot_mcp_max/core/node_rules.gd")
const ValueParser := preload("res://addons/godot_mcp_max/core/value_parser.gd")
const PropertyAccess := preload("res://addons/godot_mcp_max/core/property_access.gd")
const VariantCodec := preload("res://addons/godot_mcp_max/core/variant_codec.gd")
const ResourceFiles := preload("res://addons/godot_mcp_max/core/resource_files.gd")
const ShaderParams := preload("res://addons/godot_mcp_max/core/shader_params.gd")
const EditorFiles := preload("res://addons/godot_mcp_max/core/editor_files.gd")
const EditorUi := preload("res://addons/godot_mcp_max/core/editor_ui.gd")
const EditorCamera := preload("res://addons/godot_mcp_max/core/editor_camera.gd")
const VisualBatch := preload("res://addons/godot_mcp_max/core/visual_batch.gd")
const LogBuffer := preload("res://addons/godot_mcp_max/core/log_buffer.gd")
const EditorCommands := preload("res://addons/godot_mcp_max/commands/editor_commands.gd")

const PRIMITIVES: Dictionary[String, String] = {
	"box": "BoxMesh", "sphere": "SphereMesh", "capsule": "CapsuleMesh", "cylinder": "CylinderMesh",
	"plane": "PlaneMesh", "quad": "QuadMesh", "prism": "PrismMesh", "torus": "TorusMesh", "text": "TextMesh",
}
const COLLISIONS: PackedStringArray = ["none", "box", "sphere", "convex", "trimesh"]
## Mesh files that import as scenes, not meshes.
const SCENE_MODEL_EXTENSIONS: PackedStringArray = ["glb", "gltf", "blend", "fbx", "dae", "tscn", "scn", "escn"]
const MATERIAL_TARGET_NAMES: PackedStringArray = ["material_override", "material_overlay"]
const CREATE_MODES: PackedStringArray = ["auto", "always", "never"]
const PROJECTIONS: PackedStringArray = ["perspective", "orthogonal"]
## Friendly StandardMaterial3D keys and the property each sets.
const MATERIAL_KEYS: Dictionary[String, String] = {
	"color": "albedo_color", "texture": "albedo_texture", "metallic": "metallic", "roughness": "roughness",
	"normal_map": "normal_texture", "emission": "emission", "emission_energy": "emission_energy_multiplier",
	"transparency": "transparency", "unshaded": "shading_mode", "cull": "cull_mode", "uv_scale": "uv1_scale",
}
## depth_of_field keys and the CameraAttributesPractical properties.
const DOF_KEYS: Dictionary[String, String] = {
	"far_distance": "dof_blur_far_distance", "far_transition": "dof_blur_far_transition",
	"near_distance": "dof_blur_near_distance", "near_transition": "dof_blur_near_transition",
	"amount": "dof_blur_amount",
}
const EXPOSURE_KEYS: Dictionary[String, String] = {
	"scale": "auto_exposure_scale", "speed": "auto_exposure_speed",
	"min_sensitivity": "auto_exposure_min_sensitivity", "max_sensitivity": "auto_exposure_max_sensitivity",
}
const DEFAULT_DISTANCE_FACTOR: float = 1.0
## Share of the 2D view a framed node fills.
const FRAME_FILL_2D: float = 0.8

var _log_buffer: LogBuffer = null
var _editor_commands: EditorCommands = null


func _init(log_buffer: LogBuffer, editor_commands: EditorCommands) -> void:
	_log_buffer = log_buffer
	_editor_commands = editor_commands


func register(router: CommandRouter) -> void:
	router.register("add_mesh_instance", add_mesh_instance)
	router.register("set_material_3d", set_material_3d)
	router.register("setup_camera_3d", setup_camera_3d)
	router.register("focus_node", focus_node)


## {"root", "flags"} of the scene a call edits, or an error.
func _scene(params: Dictionary) -> Variant:
	var target: Variant = await SceneAccess.target(params, _log_buffer)
	if target is Errors.McpError:
		return target
	var info: Dictionary = target
	return {"root": info["root"], "flags": info["flags"]}


static func finish(result: Dictionary, fields_value: Variant, flags: Variant) -> Dictionary:
	var fields: Dictionary = fields_value
	result.merge(fields)
	if flags is Dictionary:
		var flag_fields: Dictionary = flags
		result.merge(flag_fields)
	return result


## summary() of a resource, or null.
static func summary_or_null(resource: Resource) -> Variant:
	if resource == null:
		return null
	return summary(resource)


static func _size(value: Variant) -> int:
	var list: Array = value
	return list.size()


static func _int(value: Variant) -> int:
	if value is int:
		var i: int = value
		return i
	return 0


static func _resource(value: Variant) -> Resource:
	var resource: Resource = value
	return resource


## The parent node of a new node: parent (default the root). Refuses
## children of closed instances (SceneAccess.resolve does).
static func parent_node(root: Node, params: Dictionary) -> Variant:
	var parent_param: Variant = Params.optional_string(params, "parent", ".")
	if parent_param is Errors.McpError:
		return parent_param
	return SceneAccess.resolve(root, str(parent_param), "parent")


## The name of a new node: name, checked, or fallback; made unique under
## parent. Returns the name or an error.
static func new_name(params: Dictionary, parent: Node, fallback: String) -> Variant:
	var name_param: Variant = Params.optional_string(params, "name", "")
	if name_param is Errors.McpError:
		return name_param
	var text: String = name_param
	if params.get("name") != null:
		var bad: Errors.McpError = NodeRules.check_node_name(text)
		if bad != null:
			return bad
	if text.is_empty():
		text = fallback
	return VisualBatch.unique_name(parent, text)


## A summary of a resource for results: {"class", "path"?}.
static func summary(resource: Resource) -> Dictionary:
	var out: Dictionary = {"class": resource.get_class()}
	if not resource.resource_path.is_empty() and not resource.resource_path.contains("::"):
		out["path"] = resource.resource_path
	return out


static func parse_vector3(raw: Variant, key: String) -> Variant:
	var parsed: Dictionary = ValueParser.parse(raw, TYPE_VECTOR3, PROPERTY_HINT_NONE, "", key)
	if not parsed["ok"]:
		return ValueParser.to_error(parsed, key)
	return parsed["value"]


static func vector_json(value: Vector3) -> Array:
	return [value.x, value.y, value.z]


## Euler angles in radians (the rotation property) of a basis looking along
## direction, as JSON.
static func look_rotation(direction: Vector3) -> Array:
	var up: Vector3 = Vector3.UP
	if absf(direction.normalized().dot(Vector3.UP)) > 0.999:
		up = Vector3.FORWARD
	var basis: Basis = Basis.looking_at(direction, up)
	var euler: Vector3 = basis.get_euler()
	return [euler.x, euler.y, euler.z]


## The rotation property value (radians) of rotation_degrees input, or an
## error. Node3D saves its rotation in radians as "rotation";
## rotation_degrees is a script-only view of it that the property planner
## does not accept.
static func rotation_from_degrees(raw: Variant, key: String) -> Variant:
	var parsed: Variant = parse_vector3(raw, key)
	if parsed is Errors.McpError:
		return parsed
	var degrees: Vector3 = parsed
	return [deg_to_rad(degrees.x), deg_to_rad(degrees.y), deg_to_rad(degrees.z)]


# --- material keys -------------------------------------------------------------


## Turns friendly StandardMaterial3D keys (and real property names) into
## [[property, raw value, label]] for the batch, in a fixed order. Returns
## the list or an error.
static func material_values(properties_value: Variant, current: Object, key: String) -> Variant:
	var properties: Dictionary = properties_value
	var out: Array = []
	var has_transparency: bool = properties.has("transparency")
	for raw_key: Variant in properties:
		var name: String = str(raw_key)
		var value: Variant = properties[raw_key]
		var label: String = "%s.%s" % [key, name]
		match name:
			"normal_map":
				out.append(["normal_enabled", value != null, label])
				out.append(["normal_texture", value, label])
			"emission":
				out.append(["emission_enabled", value != null, label])
				if value != null:
					out.append(["emission", value, label])
			"transparency":
				if value is bool:
					out.append(["transparency", "alpha" if value else "disabled", label])
				else:
					out.append(["transparency", value, label])
			"unshaded":
				if not value is bool:
					return Errors.invalid_params("%s must be true or false." % label)
				out.append(["shading_mode", "unshaded" if value else "per_pixel", label])
			"cull":
				out.append(["cull_mode", value, label])
			"uv_scale":
				var scale: Variant = value
				if value is float or value is int:
					scale = [value, value, 1.0]
				elif value is Array and _size(value) == 2:
					var pair: Array = value
					scale = [pair[0], pair[1], 1.0]
				out.append(["uv1_scale", scale, label])
			"color":
				out.append(["albedo_color", value, label])
				# A colour with alpha below 1 shows only with transparency.
				if not has_transparency:
					var parsed: Dictionary = ValueParser.parse(value, TYPE_COLOR, PROPERTY_HINT_NONE, "", label)
					if parsed["ok"]:
						var color: Color = parsed["value"]
						var transparent_now: bool = current != null and _int(current.get("transparency")) != BaseMaterial3D.TRANSPARENCY_DISABLED
						if color.a < 1.0 and not transparent_now:
							out.append(["transparency", "alpha", label])
			_:
				if MATERIAL_KEYS.has(name):
					out.append([MATERIAL_KEYS[name], value, label])
				else:
					out.append([name, value, label])
	return out


## Applies material values to material (live: through the scene's history
## via path_prefix on node; new: at once). Returns null or an error.
static func apply_material_values(batch: VisualBatch, values_value: Variant, material: Resource, live: bool, node: Node, path_prefix: String) -> Errors.McpError:
	var values: Array = values_value
	for item: Array in values:
		var property: String = item[0]
		var label: String = item[2]
		var err: Errors.McpError = null
		if live:
			err = batch.set_live(node, "%s:%s" % [path_prefix, property], item[1], property, label)
		else:
			err = batch.set_new(material, property, item[1], property, label)
		if err != null:
			return err
	return null


# --- add_mesh_instance -----------------------------------------------------------


## Returns {"path", "mesh": {"class", "path"?, "aabb"}, "material"?,
## "collision"?: {"body", "shape"}} plus the edit fields.
func add_mesh_instance(params: Dictionary) -> Variant:
	var primitive: Variant = Params.optional_string(params, "primitive", "")
	if primitive is Errors.McpError:
		return primitive
	var mesh_param: Variant = Params.optional_string(params, "mesh", "")
	if mesh_param is Errors.McpError:
		return mesh_param
	var primitive_text: String = primitive
	var mesh_text: String = mesh_param
	if primitive_text.is_empty() == mesh_text.is_empty():
		return Errors.invalid_params(
			"Pass exactly one of primitive (%s) and mesh (a mesh resource file)." % ", ".join(PRIMITIVES.keys()),
			"For example {\"primitive\": \"box\", \"mesh_properties\": {\"size\": [2, 1, 2]}}."
		)
	if not primitive_text.is_empty() and not PRIMITIVES.has(primitive_text):
		return Errors.invalid_params("primitive must be one of: %s." % ", ".join(PRIMITIVES.keys()), "", {"allowed": PRIMITIVES.keys()})
	var mesh_properties: Variant = params.get("mesh_properties")
	if mesh_properties != null and not mesh_properties is Dictionary:
		return Errors.invalid_params("mesh_properties must be an object of property name to value.")
	if mesh_properties != null and primitive_text.is_empty():
		return Errors.invalid_params("mesh_properties can only be given with primitive; a mesh file is used as it is.")
	var collision: Variant = Params.optional_enum(params, "collision", "none", COLLISIONS)
	if collision is Errors.McpError:
		return collision
	var material_param: Variant = params.get("material")
	if material_param != null and not (material_param is String or material_param is Dictionary):
		return Errors.invalid_params("material must be a material file (res:// path) or an object such as {\"color\": \"red\", \"roughness\": 0.4}.")
	var mesh_file: String = ""
	if not mesh_text.is_empty():
		var normalized: Variant = Paths.normalize(mesh_text)
		if normalized is Errors.McpError:
			return normalized
		mesh_file = normalized
		if SCENE_MODEL_EXTENSIONS.has(mesh_file.get_extension().to_lower()):
			return Errors.invalid_params(
				"%s is a scene (a model file imports as a scene), not a mesh resource." % mesh_file,
				"Add it with add_scene_instance, or pass a mesh resource file (.tres, .res, .mesh, .obj).",
				{"mesh": mesh_file}
			)
		if not Paths.file_exists(mesh_file):
			return Paths.not_found(mesh_file, "mesh file")
	var scene: Variant = await _scene(params)
	if scene is Errors.McpError:
		return scene
	var info: Dictionary = scene
	var root: Node = info["root"]
	var parent_result: Variant = parent_node(root, params)
	if parent_result is Errors.McpError:
		return parent_result
	var parent: Node = parent_result
	var fallback: String = primitive_text.capitalize() if not primitive_text.is_empty() else mesh_file.get_file().get_basename().capitalize().replace(" ", "")
	var name_result: Variant = new_name(params, parent, fallback if not fallback.is_empty() else "MeshInstance3D")
	if name_result is Errors.McpError:
		return name_result
	var batch: VisualBatch = VisualBatch.new(root)
	var node: MeshInstance3D = MeshInstance3D.new()
	node.name = str(name_result)
	batch.add_node(parent, node)
	var err: Errors.McpError = _build_mesh_instance(batch, node, params, primitive_text, mesh_file, str(collision))
	if err != null:
		batch.discard()
		return err
	var fields: Variant = batch.commit("Add mesh instance %s" % node.name)
	if fields is Errors.McpError:
		return fields
	var mesh: Mesh = node.mesh
	var result: Dictionary = {
		"path": SceneAccess.node_path(root, node),
		"mesh": summary(mesh),
	}
	var mesh_summary: Dictionary = result["mesh"]
	mesh_summary["aabb"] = VariantCodec.encode(mesh.get_aabb())
	if node.material_override != null:
		result["material"] = summary(node.material_override)
	if collision != "none":
		var body: Node = node.get_node_or_null(NodePath("StaticBody3D"))
		var shape_node: CollisionShape3D = body.get_child(0) as CollisionShape3D if body != null else null
		result["collision"] = {
			"body": SceneAccess.node_path(root, body) if body != null else "",
			"shape": shape_node.shape.get_class() if shape_node != null and shape_node.shape != null else "",
		}
	return finish(result, fields, info["flags"])


func _build_mesh_instance(batch: VisualBatch, node: MeshInstance3D, params: Dictionary, primitive: String, mesh_file: String, collision: String) -> Errors.McpError:
	var mesh: Mesh = null
	if not primitive.is_empty():
		var created: Object = ClassDB.instantiate(PRIMITIVES[primitive])
		mesh = created as Mesh
		if mesh is TextMesh:
			(mesh as TextMesh).text = "Text"
		var mesh_properties: Variant = params.get("mesh_properties")
		if mesh_properties is Dictionary:
			var values: Dictionary = mesh_properties
			for key: Variant in values:
				var err: Errors.McpError = batch.set_new(mesh, str(key), values[key], "mesh:%s" % key, "mesh_properties.%s" % key)
				if err != null:
					return err
		node.mesh = mesh
	else:
		var loaded: Resource = ResourceLoader.load(mesh_file)
		if loaded is PackedScene:
			return Errors.invalid_params(
				"%s is a scene, not a mesh resource." % mesh_file,
				"Add it with add_scene_instance.",
				{"mesh": mesh_file}
			)
		if not loaded is Mesh:
			return Errors.invalid_params(
				"%s is a %s, not a mesh." % [mesh_file, loaded.get_class() if loaded != null else "file Godot cannot load"],
				"Pass a Mesh resource file, or use primitive.",
				{"mesh": mesh_file}
			)
		var err: Errors.McpError = batch.set_new(node, "mesh", mesh_file, "mesh")
		if err != null:
			return err
		mesh = node.mesh
	for key: String in ["position", "rotation_degrees", "scale"]:
		if params.get(key) != null:
			var property: String = key
			var raw: Variant = params[key]
			if key == "rotation_degrees":
				property = "rotation"
				raw = rotation_from_degrees(raw, key)
				if raw is Errors.McpError:
					return raw
			var err: Errors.McpError = batch.set_new(node, property, raw, property, key)
			if err != null:
				return err
	var material_param: Variant = params.get("material")
	if material_param is String:
		var err: Errors.McpError = batch.set_new(node, "material_override", material_param, "material_override", "material")
		if err != null:
			return err
	elif material_param is Dictionary:
		var material: StandardMaterial3D = StandardMaterial3D.new()
		var values: Variant = material_values(material_param, material, "material")
		if values is Errors.McpError:
			return values
		var err: Errors.McpError = apply_material_values(batch, values, material, false, node, "")
		if err != null:
			return err
		node.material_override = material
	if collision != "none":
		var shape: Shape3D = _collision_shape(mesh, collision)
		if shape == null:
			return Errors.invalid_params("A %s collision shape could not be made from the mesh (it has no faces)." % collision, "Use collision \"box\" or \"sphere\", which only need the mesh's bounds.")
		var body: StaticBody3D = StaticBody3D.new()
		body.name = "StaticBody3D"
		var shape_node: CollisionShape3D = CollisionShape3D.new()
		shape_node.name = "CollisionShape3D"
		shape_node.shape = shape
		if collision == "box" or collision == "sphere":
			shape_node.position = mesh.get_aabb().get_center()
		body.add_child(shape_node)
		node.add_child(body)
	return null


## A collision shape matching mesh: a box or sphere around its bounds, or a
## convex or concave shape from its faces. null when there are no faces.
static func _collision_shape(mesh: Mesh, kind: String) -> Shape3D:
	var box: AABB = mesh.get_aabb()
	match kind:
		"box":
			var shape: BoxShape3D = BoxShape3D.new()
			shape.size = Vector3(maxf(box.size.x, 0.001), maxf(box.size.y, 0.001), maxf(box.size.z, 0.001))
			return shape
		"sphere":
			var sphere: SphereShape3D = SphereShape3D.new()
			sphere.radius = maxf(maxf(box.size.x, box.size.y), box.size.z) / 2.0
			return sphere
		"convex":
			return mesh.create_convex_shape()
		_:
			return mesh.create_trimesh_shape()


# --- set_material_3d -------------------------------------------------------------


## Returns {"path", "target", "material": {"class", "path"?}, "created",
## "replaced"?, "changes"} plus the edit fields.
func set_material_3d(params: Dictionary) -> Variant:
	var path_param: Variant = Params.required_string(params, "path")
	if path_param is Errors.McpError:
		return path_param
	var target_param: Variant = Params.optional_string(params, "target", "material_override")
	if target_param is Errors.McpError:
		return target_param
	var create: Variant = Params.optional_enum(params, "create", "auto", CREATE_MODES)
	if create is Errors.McpError:
		return create
	var save_as_param: Variant = Params.optional_string(params, "save_as", "")
	if save_as_param is Errors.McpError:
		return save_as_param
	var material_param: Variant = Params.optional_string(params, "material", "")
	if material_param is Errors.McpError:
		return material_param
	var properties_param: Variant = params.get("properties")
	if properties_param != null and not properties_param is Dictionary:
		return Errors.invalid_params("properties must be an object of material property to value.")
	var material_text: String = material_param
	if material_text.is_empty() == (properties_param == null):
		return Errors.invalid_params(
			"Pass either material (a material file) or properties (values for a StandardMaterial3D).",
			"For example {\"path\": \"Box\", \"properties\": {\"color\": \"red\", \"roughness\": 0.3}}."
		)
	if not material_text.is_empty() and not str(save_as_param).is_empty():
		return Errors.invalid_params("save_as only goes with properties; a material file is already saved.")
	var save_as: String = ""
	if not str(save_as_param).is_empty():
		var writable: Variant = Paths.check_writable(str(save_as_param))
		if writable is Errors.McpError:
			return writable
		save_as = writable
		if save_as.get_extension().is_empty():
			save_as += ".tres"
		if not ["tres", "res", "material"].has(save_as.get_extension().to_lower()):
			return Errors.invalid_params("save_as must name a .tres, .res or .material file.")
		if Paths.file_exists(save_as):
			return Errors.already_exists("%s already exists." % save_as, "Pick another save_as path, or change that file with edit_resource.", {"path": save_as})
	var scene: Variant = await _scene(params)
	if scene is Errors.McpError:
		return scene
	var info: Dictionary = scene
	var root: Node = info["root"]
	var resolved: Variant = SceneAccess.resolve(root, str(path_param), "path")
	if resolved is Errors.McpError:
		return resolved
	var node: Node = resolved
	var node_label: String = SceneAccess.node_path(root, node)
	if not node is GeometryInstance3D:
		return Errors.invalid_params(
			"%s is a %s, not a 3D geometry node (GeometryInstance3D)." % [node_label, node.get_class()],
			"set_material_3d works on MeshInstance3D, CSG shapes, MultiMeshInstance3D and other GeometryInstance3D nodes; for 2D nodes use update_property on material."
		)
	var target_text: String = str(target_param).strip_edges()
	if not MATERIAL_TARGET_NAMES.has(target_text) and not (target_text.begins_with("surface_") and target_text.trim_prefix("surface_").is_valid_int()):
		return Errors.invalid_params("target must be material_override, material_overlay or surface_<n>; got %s." % target_text, "", {"allowed": ["material_override", "material_overlay", "surface_<n>"]})
	var target_found: Variant = ShaderParams.resolve_target(node, target_text, node_label)
	if target_found is Errors.McpError:
		return target_found
	var target: Dictionary = target_found
	var property: String = target["property"]
	var current_value: Variant = node.get(property)
	var current: Material = current_value
	var batch: VisualBatch = VisualBatch.new(root)
	var created: bool = false
	var replaced: Variant = null
	var material_out: Material = null
	var action: String = "Set material of %s" % node_label
	if not material_text.is_empty():
		var err: Errors.McpError = batch.set_live(node, property, material_text, target_text, "material")
		if err != null:
			return err
	else:
		var properties: Dictionary = properties_param
		var current_file: String = ResourceFiles.own_file(current, root) if current != null else ""
		var editable: bool = current is BaseMaterial3D and current_file.is_empty()
		if create == "never" and not editable:
			if current != null and not current_file.is_empty():
				return _file_material_error(node_label, target_text, current_file)
			return Errors.invalid_params(
				"%s has no StandardMaterial3D built into the scene at %s to edit (create is never)." % [node_label, target_text],
				"Pass create: \"auto\" to make one.",
				{"target": target_text, "current": summary_or_null(current)}
			)
		if create == "auto" and current != null and not current_file.is_empty():
			return _file_material_error(node_label, target_text, current_file)
		var values: Variant = material_values(properties, current if editable and create != "always" else null, "properties")
		if values is Errors.McpError:
			return values
		if editable and create != "always" and save_as.is_empty():
			var err: Errors.McpError = apply_material_values(batch, values, current, true, node, property)
			if err != null:
				batch.discard()
				return err
		else:
			var material: BaseMaterial3D = null
			if editable and create != "always":
				material = current.duplicate(true) as BaseMaterial3D
			else:
				material = StandardMaterial3D.new()
				created = true
			var err: Errors.McpError = apply_material_values(batch, values, material, false, node, "")
			if err != null:
				return err
			var final_material: Resource = material
			if not save_as.is_empty():
				var saved: Variant = await _save_new(material, save_as)
				if saved is Errors.McpError:
					return saved
				final_material = saved
			if current != null:
				replaced = summary(current)
			var assign: Errors.McpError = _assign_object(batch, node, property, final_material, target_text)
			if assign != null:
				return assign
	var fields: Variant = batch.commit(action)
	if fields is Errors.McpError:
		return fields
	material_out = node.get(property)
	var result: Dictionary = {
		"path": node_label,
		"target": target_text,
		"material": summary_or_null(material_out),
		"created": created,
		"changes": batch.changes(),
	}
	if replaced != null:
		result["replaced"] = replaced
	return finish(result, fields, info["flags"])


static func _file_material_error(node_label: String, target: String, file: String) -> Errors.McpError:
	return Errors.invalid_params(
		"The material at %s of %s is saved in its own file (%s); editing it here would change every scene that uses the file." % [target, node_label, file],
		"Change the file with edit_resource, or pass create: \"always\" to give the node its own new material.",
		{"target": target, "resource": file}
	)


## Records setting an object property of a live node to a value the call
## made (a new resource or one loaded from a file it wrote).
static func _assign_object(batch: VisualBatch, node: Node, property: String, value: Resource, label: String) -> Errors.McpError:
	var old: Variant = node.get(property)
	var unchanged: bool = PropertyAccess.same_value(old, value)
	if not unchanged:
		batch._snapshot(node)
		node.set(property, value)
	batch.plans.append({
		"object": node,
		"property": property,
		"sub": "",
		"indexed": property,
		"property_path": property,
		"old": old,
		"old_whole": old,
		"new": value,
		"unchanged": unchanged,
		"label": label,
		"live": true,
	})
	return null


## Saves a new resource to path and returns the resource loaded from there
## (the one scenes will reference), or an error.
static func _save_new(resource: Resource, path: String) -> Variant:
	var dir_error: Error = DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	if dir_error != OK:
		return Errors.internal("Could not create the folder %s: %s." % [path.get_base_dir(), error_string(dir_error)])
	var err: Error = ResourceSaver.save(resource, path)
	if err != OK:
		return Errors.internal("Could not save %s: %s." % [path, error_string(err)])
	await EditorFiles.file_written(path)
	var loaded: Resource = ResourceLoader.load(path)
	if loaded == null:
		return Errors.internal("%s was saved but could not be loaded back." % path)
	return loaded


# --- setup_camera_3d -------------------------------------------------------------


## Returns {"path", "created", "transform", "fov", "projection", "current",
## "other_current_cameras", "changes"} plus the edit fields.
func setup_camera_3d(params: Dictionary) -> Variant:
	var path_param: Variant = Params.optional_string(params, "path", "")
	if path_param is Errors.McpError:
		return path_param
	var from_editor: Variant = Params.optional_bool(params, "from_editor_view", false)
	if from_editor is Errors.McpError:
		return from_editor
	var projection: Variant = Params.optional_enum(params, "projection", "", PROJECTIONS)
	if projection is Errors.McpError:
		return projection
	var current_param: Variant = params.get("current")
	if current_param != null and not current_param is bool:
		return Errors.invalid_params("current must be true or false.")
	if params.get("look_at") != null and params.get("rotation_degrees") != null:
		return Errors.invalid_params("Pass look_at or rotation_degrees, not both.")
	if from_editor == true:
		for key: String in ["position", "look_at", "rotation_degrees", "fov"]:
			if params.get(key) != null:
				return Errors.invalid_params("from_editor_view copies the editor view's position, rotation and fov; do not combine it with %s." % key)
	var position: Variant = null
	if params.get("position") != null:
		position = parse_vector3(params["position"], "position")
		if position is Errors.McpError:
			return position
	var look_at: Variant = null
	if params.get("look_at") != null:
		look_at = parse_vector3(params["look_at"], "look_at")
		if look_at is Errors.McpError:
			return look_at
	for key: String in ["depth_of_field", "auto_exposure"]:
		var group: Variant = params.get(key)
		if group != null and not group is Dictionary and not (key == "auto_exposure" and group is bool) and not (key == "depth_of_field" and group is bool):
			return Errors.invalid_params("%s must be an object (or true/false)." % key)
	var scene: Variant = await _scene(params)
	if scene is Errors.McpError:
		return scene
	var info: Dictionary = scene
	var root: Node = info["root"]
	var batch: VisualBatch = VisualBatch.new(root)
	var camera: Camera3D = null
	var created: bool = false
	if not str(path_param).is_empty():
		var resolved: Variant = SceneAccess.resolve(root, str(path_param), "path")
		if resolved is Errors.McpError:
			return resolved
		if not resolved is Camera3D:
			var other: Node = resolved
			return Errors.invalid_params("%s is a %s, not a Camera3D." % [SceneAccess.node_path(root, other), other.get_class()], "Leave path out to create a camera.")
		camera = resolved
	else:
		var parent_result: Variant = parent_node(root, params)
		if parent_result is Errors.McpError:
			return parent_result
		var parent: Node = parent_result
		var name_param: Variant = Params.optional_string(params, "name", "Camera3D")
		if name_param is Errors.McpError:
			return name_param
		var bad: Errors.McpError = NodeRules.check_node_name(str(name_param))
		if bad != null:
			return bad
		# A camera of that name under the parent is updated, so a repeated
		# call does not add a second camera.
		var existing: Node = parent.get_node_or_null(NodePath(str(name_param)))
		if existing != null and existing is Camera3D:
			camera = existing
		elif existing != null:
			return Errors.invalid_params(
				"%s already has a child %s that is a %s, not a Camera3D." % [SceneAccess.node_path(root, parent), name_param, existing.get_class()],
				"Pass another name, or path for an existing camera."
			)
		else:
			camera = Camera3D.new()
			camera.name = str(name_param)
			created = true
			batch.add_node(parent, camera)
	var live: bool = not created
	var from_editor_flag: bool = from_editor is bool and from_editor == true
	var err: Errors.McpError = _plan_camera(batch, camera, live, params, position, look_at, from_editor_flag, str(projection))
	if err != null:
		batch.discard()
		return err
	var label: String = str(camera.name) if created else SceneAccess.node_path(root, camera)
	var fields: Variant = batch.commit(("Add camera %s" if created else "Set up camera %s") % label)
	if fields is Errors.McpError:
		return fields
	var others: Array = []
	for other: Node in root.find_children("*", "Camera3D", true, false):
		if other != camera and (other.owner == root or other == root) and (other as Camera3D).current:
			others.append(SceneAccess.node_path(root, other))
	var result: Dictionary = {
		"path": SceneAccess.node_path(root, camera),
		"created": created,
		"transform": VariantCodec.encode(camera.transform),
		"position": VariantCodec.encode(camera.position),
		"rotation_degrees": VariantCodec.encode(camera.rotation_degrees),
		"fov": camera.fov,
		"projection": "orthogonal" if camera.projection == Camera3D.PROJECTION_ORTHOGONAL else ("frustum" if camera.projection == Camera3D.PROJECTION_FRUSTUM else "perspective"),
		"current": camera.current,
		"other_current_cameras": others,
		"changes": batch.changes(),
	}
	if camera.projection == Camera3D.PROJECTION_ORTHOGONAL:
		result["size"] = camera.size
	return finish(result, fields, info["flags"])


func _plan_camera(batch: VisualBatch, camera: Camera3D, live: bool, params: Dictionary, position: Variant, look_at: Variant, from_editor: bool, projection: String) -> Errors.McpError:
	var err: Errors.McpError = null
	if from_editor:
		var editor_camera: Camera3D = EditorCamera.camera_3d()
		if editor_camera == null:
			return Errors.internal("The 3D editor camera was not found.")
		var state: Dictionary = EditorCamera.read_3d()
		var eye: Vector3 = state["position"]
		var angles: Vector3 = editor_camera.global_rotation_degrees
		err = batch.set_value(camera, live, "position", vector_json(eye), "position", "from_editor_view")
		if err == null:
			err = batch.set_value(camera, live, "rotation", vector_json(angles * (PI / 180.0)), "rotation", "from_editor_view")
		if err == null:
			err = batch.set_value(camera, live, "fov", editor_camera.fov, "fov", "from_editor_view")
		if err != null:
			return err
	if position != null:
		err = batch.set_value(camera, live, "position", params["position"], "position")
		if err != null:
			return err
	if look_at != null:
		var eye: Vector3 = position if position != null else camera.position
		var target: Vector3 = look_at
		var direction: Vector3 = target - eye
		if direction.length() < 1e-6:
			return Errors.invalid_params("look_at is where the camera is; give a point away from the camera position.")
		err = batch.set_value(camera, live, "rotation", look_rotation(direction), "rotation", "look_at")
		if err != null:
			return err
	elif params.get("rotation_degrees") != null:
		var rotation: Variant = rotation_from_degrees(params["rotation_degrees"], "rotation_degrees")
		if rotation is Errors.McpError:
			return rotation
		err = batch.set_value(camera, live, "rotation", rotation, "rotation", "rotation_degrees")
		if err != null:
			return err
	if not projection.is_empty():
		err = batch.set_value(camera, live, "projection", projection, "projection")
		if err != null:
			return err
	for key: String in ["fov", "size", "near", "far", "current"]:
		if params.get(key) != null:
			err = batch.set_value(camera, live, key, params[key], key)
			if err != null:
				return err
	var attributes: Array = []
	var dof: Variant = params.get("depth_of_field")
	if dof is bool:
		attributes.append(["dof_blur_far_enabled", dof, "depth_of_field"])
		attributes.append(["dof_blur_near_enabled", dof, "depth_of_field"])
	elif dof is Dictionary:
		var group: Dictionary = dof
		if group.get("enabled") == false:
			attributes.append(["dof_blur_far_enabled", false, "depth_of_field.enabled"])
			attributes.append(["dof_blur_near_enabled", false, "depth_of_field.enabled"])
		if group.has("far_distance") or group.has("far_transition"):
			attributes.append(["dof_blur_far_enabled", true, "depth_of_field"])
		if group.has("near_distance") or group.has("near_transition"):
			attributes.append(["dof_blur_near_enabled", true, "depth_of_field"])
		for key: Variant in group:
			var name: String = str(key)
			if name == "enabled":
				continue
			if not DOF_KEYS.has(name):
				return Errors.invalid_params("depth_of_field has no key %s; keys: enabled, %s." % [name, ", ".join(DOF_KEYS.keys())])
			attributes.append([DOF_KEYS[name], group[key], "depth_of_field.%s" % name])
	var exposure: Variant = params.get("auto_exposure")
	if exposure is bool:
		attributes.append(["auto_exposure_enabled", exposure, "auto_exposure"])
	elif exposure is Dictionary:
		var group: Dictionary = exposure
		attributes.append(["auto_exposure_enabled", group.get("enabled", true) != false, "auto_exposure"])
		for key: Variant in group:
			var name: String = str(key)
			if name == "enabled":
				continue
			if not EXPOSURE_KEYS.has(name):
				return Errors.invalid_params("auto_exposure has no key %s; keys: enabled, %s." % [name, ", ".join(EXPOSURE_KEYS.keys())])
			attributes.append([EXPOSURE_KEYS[name], group[key], "auto_exposure.%s" % name])
	if not attributes.is_empty():
		var held: Variant = camera.attributes
		var editable: bool = held is CameraAttributesPractical and ResourceFiles.own_file(_resource(held), batch.root).is_empty()
		if held != null and not editable:
			var held_resource: Resource = held
			var file: String = ResourceFiles.own_file(held_resource, batch.root)
			if not file.is_empty():
				return Errors.invalid_params(
					"The camera's attributes are saved in their own file (%s); changing them here would change every camera that uses the file." % file,
					"Change the file with edit_resource.",
					{"resource": file}
				)
			return Errors.invalid_params(
				"The camera's attributes are a %s; depth_of_field and auto_exposure set a CameraAttributesPractical." % held_resource.get_class(),
				"Change them with update_property, or clear attributes first."
			)
		if editable:
			for item: Array in attributes:
				err = batch.set_value(camera, live, "attributes:%s" % item[0], item[1], str(item[0]), str(item[2]))
				if err != null:
					return err
		else:
			var made: CameraAttributesPractical = CameraAttributesPractical.new()
			for item: Array in attributes:
				err = batch.set_new(made, str(item[0]), item[1], str(item[0]), str(item[2]))
				if err != null:
					return err
			if live:
				_assign_object(batch, camera, "attributes", made, "attributes")
			else:
				camera.attributes = made
	return null


# --- focus_node ------------------------------------------------------------------


## Returns {"path", "view", "selected", "camera", "bounds"?, "main_screen"?}.
func focus_node(params: Dictionary) -> Variant:
	var path_param: Variant = Params.required_string(params, "path")
	if path_param is Errors.McpError:
		return path_param
	var select: Variant = Params.optional_bool(params, "select", true)
	if select is Errors.McpError:
		return select
	var factor_raw: Variant = params.get("distance_factor")
	var factor: float = DEFAULT_DISTANCE_FACTOR
	if factor_raw != null:
		if not (factor_raw is float or factor_raw is int) or Params.num(factor_raw) < 0.1 or Params.num(factor_raw) > 100.0:
			return Errors.invalid_params("distance_factor must be a number from 0.1 to 100 (1 frames the node edge to edge).")
		factor = Params.num(factor_raw)
	var scene: Variant = await _scene(params)
	if scene is Errors.McpError:
		return scene
	var info: Dictionary = scene
	var root: Node = info["root"]
	var resolved: Variant = SceneAccess.resolve(root, str(path_param), "path")
	if resolved is Errors.McpError:
		return resolved
	var node: Node = resolved
	var node_label: String = SceneAccess.node_path(root, node)
	if not node is Node3D and not node is CanvasItem:
		return Errors.invalid_params(
			"%s is a %s, which has no position to frame (it is neither a 3D node nor a 2D node or Control)." % [node_label, node.get_class()],
			"Focus one of its 3D or 2D children instead."
		)
	var result: Dictionary = {"path": node_label}
	if node is Node3D:
		var node_3d: Node3D = node
		var bounds: Dictionary = EditorCommands._focus_bounds(node_3d)
		var center: Vector3 = bounds["center"]
		var radius: float = bounds["radius"]
		var camera: Camera3D = EditorCamera.camera_3d()
		if camera == null:
			return Errors.internal("The 3D editor viewport was not found.")
		var limits: Vector2 = EditorCamera.distance_limits()
		var distance: float = clampf(radius / sin(deg_to_rad(camera.fov) / 2.0) * factor, limits.x, limits.y)
		var moved: Variant = await _editor_commands.set_editor_camera({"focus": node_label, "distance": distance})
		if moved is Errors.McpError:
			return moved
		var state: Dictionary = moved
		result["view"] = "3d"
		var camera_state: Dictionary = state.duplicate()
		var switched: Variant = camera_state.get("main_screen")
		camera_state.erase("main_screen")
		result["camera"] = camera_state
		result["bounds"] = {"center": VariantCodec.encode(center), "radius": radius, "extent": bounds.get("found", true)}
		if switched != null:
			result["main_screen"] = switched
	else:
		var framed: Variant = await _frame_2d(node as CanvasItem, factor)
		if framed is Errors.McpError:
			return framed
		var framed_info: Dictionary = framed
		result["view"] = "2d"
		result["camera"] = framed_info["camera"]
		result["bounds"] = framed_info["bounds"]
		if framed_info.has("main_screen"):
			result["main_screen"] = framed_info["main_screen"]
	result["selected"] = false
	if select == true:
		var selection: EditorSelection = EditorInterface.get_selection()
		selection.clear()
		selection.add_node(node)
		result["selected"] = selection.get_selected_nodes().has(node)
	return result


## Centres the 2D view on a CanvasItem and zooms so its bounds fill
## FRAME_FILL_2D of the view (divided by factor). A node without a size is
## centred at the current zoom.
func _frame_2d(item: CanvasItem, factor: float) -> Variant:
	var rect: Rect2 = _canvas_bounds(item)
	var switched: bool = EditorUi.current_main_screen() != "2D"
	if not await EditorCommands.switch_main_screen("2D"):
		return Errors.internal("The editor did not switch to the 2D main screen.")
	await EditorCamera.settle()
	var editor: Control = EditorUi.canvas_item_editor()
	if editor == null or not editor.has_method("center_at"):
		return Errors.internal("The 2D editor was not found.")
	var view: Vector2 = EditorCamera._view_size()
	if rect.size.x > 0.0 and rect.size.y > 0.0 and view.x > 0.0 and view.y > 0.0:
		var zoom: float = minf(view.x / rect.size.x, view.y / rect.size.y) * FRAME_FILL_2D / factor
		await EditorCamera.set_zoom_2d(clampf(zoom, EditorCommands.MIN_ZOOM, EditorCommands.MAX_ZOOM))
	editor.call("center_at", rect.get_center())
	await EditorCamera.settle()
	var out: Dictionary = {
		"camera": EditorCommands._encode(EditorCamera.read_2d()),
		"bounds": {"rect": VariantCodec.encode(rect), "extent": rect.size != Vector2.ZERO},
	}
	if switched:
		out["main_screen"] = "2D"
	return out


## The canvas bounds of a CanvasItem with its CanvasItem children: Control
## rects, the rects of nodes with get_rect() (sprites), or the position.
static func _canvas_bounds(item: CanvasItem) -> Rect2:
	var found: bool = false
	var box: Rect2 = Rect2()
	var stack: Array[Node] = [item]
	while not stack.is_empty():
		var current: Node = stack.pop_back()
		var rect: Rect2 = Rect2()
		var has_rect: bool = false
		if current is Control:
			rect = (current as Control).get_global_rect()
			has_rect = true
		elif current is Node2D and current.has_method("get_rect"):
			var local: Variant = current.call("get_rect")
			if local is Rect2:
				var local_rect: Rect2 = local
				rect = (current as Node2D).global_transform * local_rect
				has_rect = true
		if has_rect:
			box = rect if not found else box.merge(rect)
			found = true
		for child: Node in current.get_children():
			if child is CanvasItem:
				stack.append(child)
	if found:
		return box
	if item is Node2D:
		return Rect2((item as Node2D).global_position, Vector2.ZERO)
	return Rect2()
