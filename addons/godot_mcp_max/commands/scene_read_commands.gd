@tool
extends RefCounted
## Read-only scene tools: get_scene_tree, get_scene_file_content,
## get_scene_exports.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const Paths := preload("res://addons/godot_mcp_max/core/paths.gd")
const SceneAccess := preload("res://addons/godot_mcp_max/core/scene_access.gd")
const VariantCodec := preload("res://addons/godot_mcp_max/core/variant_codec.gd")
const LogBuffer := preload("res://addons/godot_mcp_max/core/log_buffer.gd")

const TREE_MAX_DEPTH: int = 64
const TREE_DEFAULT_DEPTH: int = 8
const TREE_MAX_NODES: int = 5000
const TREE_DEFAULT_NODES: int = 500
const MAX_PROPERTY_NAMES: int = 100

const CONTENT_MIN_BYTES: int = 1024
const CONTENT_MAX_BYTES: int = 2 * 1024 * 1024
const CONTENT_DEFAULT_BYTES: int = 256 * 1024
const TEXT_SCENE_EXTENSIONS: PackedStringArray = ["tscn", "escn"]

## Names of the property hints, for get_scene_exports.
const HINT_NAMES: Dictionary[int, String] = {
	PROPERTY_HINT_RANGE: "range",
	PROPERTY_HINT_ENUM: "enum",
	PROPERTY_HINT_ENUM_SUGGESTION: "enum_suggestion",
	PROPERTY_HINT_EXP_EASING: "exp_easing",
	PROPERTY_HINT_LINK: "link",
	PROPERTY_HINT_FLAGS: "flags",
	PROPERTY_HINT_LAYERS_2D_RENDER: "layers_2d_render",
	PROPERTY_HINT_LAYERS_2D_PHYSICS: "layers_2d_physics",
	PROPERTY_HINT_LAYERS_2D_NAVIGATION: "layers_2d_navigation",
	PROPERTY_HINT_LAYERS_3D_RENDER: "layers_3d_render",
	PROPERTY_HINT_LAYERS_3D_PHYSICS: "layers_3d_physics",
	PROPERTY_HINT_LAYERS_3D_NAVIGATION: "layers_3d_navigation",
	PROPERTY_HINT_LAYERS_AVOIDANCE: "layers_avoidance",
	PROPERTY_HINT_FILE: "file",
	PROPERTY_HINT_DIR: "dir",
	PROPERTY_HINT_GLOBAL_FILE: "global_file",
	PROPERTY_HINT_GLOBAL_DIR: "global_dir",
	PROPERTY_HINT_RESOURCE_TYPE: "resource_type",
	PROPERTY_HINT_MULTILINE_TEXT: "multiline_text",
	PROPERTY_HINT_EXPRESSION: "expression",
	PROPERTY_HINT_PLACEHOLDER_TEXT: "placeholder_text",
	PROPERTY_HINT_COLOR_NO_ALPHA: "color_no_alpha",
	PROPERTY_HINT_OBJECT_ID: "object_id",
	PROPERTY_HINT_TYPE_STRING: "type_string",
	PROPERTY_HINT_NODE_PATH_TO_EDITED_NODE: "node_path_to_edited_node",
	PROPERTY_HINT_OBJECT_TOO_BIG: "object_too_big",
	PROPERTY_HINT_NODE_PATH_VALID_TYPES: "node_path_valid_types",
	PROPERTY_HINT_SAVE_FILE: "save_file",
	PROPERTY_HINT_GLOBAL_SAVE_FILE: "global_save_file",
	PROPERTY_HINT_INT_IS_OBJECTID: "int_is_objectid",
	PROPERTY_HINT_INT_IS_POINTER: "int_is_pointer",
	PROPERTY_HINT_ARRAY_TYPE: "array_type",
	PROPERTY_HINT_DICTIONARY_TYPE: "dictionary_type",
	PROPERTY_HINT_LOCALE_ID: "locale_id",
	PROPERTY_HINT_LOCALIZABLE_STRING: "localizable_string",
	PROPERTY_HINT_NODE_TYPE: "node_type",
	PROPERTY_HINT_HIDE_QUATERNION_EDIT: "hide_quaternion_edit",
	PROPERTY_HINT_PASSWORD: "password",
	PROPERTY_HINT_TOOL_BUTTON: "tool_button",
	PROPERTY_HINT_ONESHOT: "oneshot",
	PROPERTY_HINT_GROUP_ENABLE: "group_enable",
	PROPERTY_HINT_INPUT_NAME: "input_name",
	PROPERTY_HINT_FILE_PATH: "file_path",
}

static var _format_re: RegEx = _compile("^\\[gd_scene\\b[^\\]]*\\bformat=(\\d+)")
static var _uid_re: RegEx = _compile("^\\[gd_scene\\b[^\\]]*\\buid=\"(uid://[^\"]+)\"")

var _log_buffer: LogBuffer = null


static func _compile(pattern: String) -> RegEx:
	var re: RegEx = RegEx.new()
	re.compile(pattern)
	return re


func _init(log_buffer: LogBuffer) -> void:
	_log_buffer = log_buffer


func register(router: CommandRouter) -> void:
	router.register("get_scene_tree", get_scene_tree)
	router.register("get_scene_file_content", get_scene_file_content)
	router.register("get_scene_exports", get_scene_exports)


# --- get_scene_tree --------------------------------------------------------


## Returns {"scene", "unsaved", "root": <node>, "total_nodes",
## "returned_nodes", "truncated"} plus the scene targeting flags. See
## docs/wiki/Scene.md for the node shape.
func get_scene_tree(params: Dictionary) -> Variant:
	var root_param: Variant = Params.optional_string(params, "root", ".")
	if root_param is Errors.McpError:
		return root_param
	var max_depth: Variant = Params.optional_int(params, "max_depth", TREE_DEFAULT_DEPTH, 1, TREE_MAX_DEPTH)
	if max_depth is Errors.McpError:
		return max_depth
	var max_nodes: Variant = Params.optional_int(params, "max_nodes", TREE_DEFAULT_NODES, 1, TREE_MAX_NODES)
	if max_nodes is Errors.McpError:
		return max_nodes
	var properties: Variant = Params.optional_string_array(params, "include_properties", PackedStringArray(), MAX_PROPERTY_NAMES)
	if properties is Errors.McpError:
		return properties
	var target: Variant = await SceneAccess.target(params, _log_buffer)
	if target is Errors.McpError:
		return target
	var target_info: Dictionary = target
	var scene_root: Node = target_info["root"]
	var root_text: String = root_param
	var resolved: Variant = SceneAccess.resolve(scene_root, root_text, "root")
	if resolved is Errors.McpError:
		return resolved
	var start: Node = resolved

	var walk: NodeWalk = NodeWalk.new()
	walk.scene_root = scene_root
	walk.max_depth = max_depth
	walk.max_nodes = max_nodes
	walk.properties = properties
	var tree: Dictionary = walk.run(start)
	var result: Dictionary = {
		"scene": SceneAccess.path_or_null(scene_root),
		"unsaved": SceneAccess.is_unsaved(scene_root),
		"root": tree,
		"total_nodes": walk.total,
		"returned_nodes": walk.emitted,
		"truncated": walk.total > walk.emitted,
	}
	var flags: Dictionary = target_info["flags"]
	result.merge(flags)
	return result


## Breadth-first walk of the nodes of a scene, so a small max_nodes keeps the
## shallow nodes. Every node below the start is counted in total, also those
## past max_depth or max_nodes.
class NodeWalk:
	extends RefCounted

	var scene_root: Node
	var max_depth: int = 8
	var max_nodes: int = 500
	var properties: PackedStringArray = PackedStringArray()
	var total: int = 0
	var emitted: int = 0

	func run(start: Node) -> Dictionary:
		var root: Dictionary = describe(start)
		total = 1
		emitted = 1
		# Each item: [node, Dictionary of the node, depth].
		var queue: Array = [[start, root, 1]]
		var head: int = 0
		while head < queue.size():
			var item: Array = queue[head]
			head += 1
			var node: Node = item[0]
			var out: Dictionary = item[1]
			var depth: int = item[2]
			_visit(node, out, depth, queue)
		return root

	func _visit(node: Node, out: Dictionary, depth: int, queue: Array) -> void:
		var children: Array[Node] = SceneAccess.scene_children(scene_root, node)
		var listed: Array = []
		out["children"] = listed
		if SceneAccess.is_instance_root(scene_root, node) and not scene_root.is_editable_instance(node):
			out["instance_children"] = node.get_child_count()
			return
		var omitted: int = 0
		for child: Node in children:
			if depth < max_depth and emitted < max_nodes:
				emitted += 1
				total += 1
				var child_out: Dictionary = describe(child)
				listed.append(child_out)
				queue.append([child, child_out, depth + 1])
			else:
				omitted += 1
				total += SceneAccess.count_nodes(scene_root, child)
		if omitted > 0:
			out["children_omitted"] = omitted

	func describe(node: Node) -> Dictionary:
		var out: Dictionary = {
			"name": str(node.name),
			"type": node.get_class(),
			"path": SceneAccess.node_path(scene_root, node),
		}
		var script_value: Variant = node.get_script()
		if script_value is Script:
			var script: Script = script_value
			out["script"] = script.resource_path
		if SceneAccess.is_instance_root(scene_root, node):
			out["instance"] = node.scene_file_path
		elif node == scene_root:
			var inherited: Variant = _inherited_scene(node)
			if inherited != null:
				out["inherits"] = inherited
		var groups: Array = SceneAccess.saved_groups(scene_root, node)
		if not groups.is_empty():
			out["groups"] = groups
		if node.unique_name_in_owner:
			out["unique_name"] = true
		if not properties.is_empty():
			var values: Dictionary = {}
			for name: String in properties:
				if _has_property(node, name):
					values[name] = VariantCodec.encode(node.get(name))
			if not values.is_empty():
				out["properties"] = values
		return out

	static func _has_property(node: Node, name: String) -> bool:
		for prop: Dictionary in node.get_property_list():
			if str(prop["name"]) == name:
				var usage: int = prop["usage"]
				return (usage & (PROPERTY_USAGE_CATEGORY | PROPERTY_USAGE_GROUP | PROPERTY_USAGE_SUBGROUP)) == 0
		return false

	## The scene the edited scene inherits from, read from its file, or null.
	static func _inherited_scene(root: Node) -> Variant:
		if root.scene_file_path.is_empty() or not ResourceLoader.exists(root.scene_file_path):
			return null
		var packed: PackedScene = ResourceLoader.load(root.scene_file_path) as PackedScene
		if packed == null:
			return null
		var base: SceneState = packed.get_state().get_base_scene_state()
		if base == null or base.get_path().is_empty():
			return null
		return base.get_path()


# --- get_scene_file_content ------------------------------------------------


## Returns {"path", "content", "size", "lines", "truncated", "format_version",
## "uid"?, "open_with_unsaved_changes"?}.
func get_scene_file_content(params: Dictionary) -> Variant:
	var path_param: Variant = Params.required_string(params, "path")
	if path_param is Errors.McpError:
		return path_param
	var max_bytes: Variant = Params.optional_int(params, "max_bytes", CONTENT_DEFAULT_BYTES, CONTENT_MIN_BYTES, CONTENT_MAX_BYTES)
	if max_bytes is Errors.McpError:
		return max_bytes
	var path_text: String = path_param
	var normalized: Variant = Paths.normalize(path_text)
	if normalized is Errors.McpError:
		return normalized
	var path: String = normalized
	var extension: String = path.get_extension().to_lower()
	if extension == "scn":
		return Errors.invalid_params(
			"%s is a binary scene; only text scenes (.tscn, .escn) can be read as text." % path,
			"Use get_scene_tree {\"scene\": \"%s\"} to read its nodes." % path
		)
	if not TEXT_SCENE_EXTENSIONS.has(extension):
		return Errors.invalid_params(
			"%s is not a text scene file (.tscn or .escn)." % path,
			"Find scenes with search_files {\"query\": \"*.tscn\", \"match\": \"glob\"}."
		)
	if not Paths.file_exists(path):
		return Paths.not_found(path, "scene")
	var bytes: PackedByteArray = FileAccess.get_file_as_bytes(path)
	var size: int = bytes.size()
	var limit: int = max_bytes
	var truncated: bool = size > limit
	if truncated:
		var cut: int = limit
		# Cut after the last line break that fits, so no line is split.
		while cut > 0 and bytes[cut - 1] != 0x0a:
			cut -= 1
		bytes = bytes.slice(0, cut)
	var content: String = bytes.get_string_from_utf8()
	var result: Dictionary = {
		"path": path,
		"content": content,
		"size": size,
		"lines": _line_count(content),
		"truncated": truncated,
		"format_version": null,
	}
	var header: String = content.substr(0, content.find("\n")) if content.contains("\n") else content
	var format_match: RegExMatch = _format_re.search(header)
	if format_match != null:
		result["format_version"] = format_match.get_string(1).to_int()
	var uid_match: RegExMatch = _uid_re.search(header)
	if uid_match != null:
		result["uid"] = uid_match.get_string(1)
	var open_root: Node = SceneAccess.find_open_root(path)
	if open_root != null and SceneAccess.is_unsaved(open_root):
		result["open_with_unsaved_changes"] = true
	return result


static func _line_count(text: String) -> int:
	if text.is_empty():
		return 0
	var count: int = text.count("\n")
	if not text.ends_with("\n"):
		count += 1
	return count


# --- get_scene_exports -----------------------------------------------------


## Returns {"path", "nodes": [{"path", "type", "script", "exports": [...]}]}.
## Reads the scene through its SceneState and the scripts' property lists;
## nothing is instanced and no script runs.
func get_scene_exports(params: Dictionary) -> Variant:
	var path_param: Variant = Params.required_string(params, "path")
	if path_param is Errors.McpError:
		return path_param
	var path_text: String = path_param
	var checked: Variant = SceneAccess.existing_scene_path(path_text)
	if checked is Errors.McpError:
		return checked
	var path: String = checked
	var loaded: Variant = SceneAccess.load_packed_scene(path, _log_buffer)
	if loaded is Errors.McpError:
		return loaded
	var packed: PackedScene = loaded
	var nodes: Dictionary = {}
	_collect_state(packed.get_state(), nodes, true, 0)
	var out: Array = []
	for node_path: String in nodes:
		var entry: Dictionary = nodes[node_path]
		var script_value: Variant = entry["script"]
		if not script_value is Script:
			continue
		var script: Script = script_value
		var values: Dictionary = entry["values"]
		var overrides: Dictionary = entry["overrides"]
		var exports: Array = _exports(script, values, overrides)
		if exports.is_empty():
			continue
		out.append({"path": node_path, "type": entry["type"], "script": script.resource_path, "exports": exports})
	return {"path": path, "nodes": out}


## Merges the nodes of a SceneState (its base scene first) into nodes, keyed
## by path: {"type", "script", "values": {name: value}, "overrides": {name:
## value set in the scene itself}}. own is true for the requested scene.
static func _collect_state(state: SceneState, nodes: Dictionary, own: bool, depth: int) -> void:
	if depth > 32:
		return
	var base: SceneState = state.get_base_scene_state()
	if base != null:
		_collect_state(base, nodes, false, depth + 1)
	for i: int in state.get_node_count():
		var node_path: String = SceneAccess.state_path(state.get_node_path(i))
		if not nodes.has(node_path):
			nodes[node_path] = {"type": "", "script": null, "values": {}, "overrides": {}}
		var entry: Dictionary = nodes[node_path]
		var instance: PackedScene = state.get_node_instance(i)
		if instance != null:
			# The instanced (or inherited) scene's root supplies type, script
			# and values; this scene's properties override them.
			var inner: Dictionary = {}
			_collect_state(instance.get_state(), inner, false, depth + 1)
			if inner.has("."):
				var inner_root: Dictionary = inner["."]
				if not str(inner_root["type"]).is_empty():
					entry["type"] = inner_root["type"]
				if inner_root["script"] != null:
					entry["script"] = inner_root["script"]
				var inner_values: Dictionary = inner_root["values"]
				var values_so_far: Dictionary = entry["values"]
				values_so_far.merge(inner_values, false)
		var type: String = str(state.get_node_type(i))
		if not type.is_empty():
			entry["type"] = type
		var values: Dictionary = entry["values"]
		var overrides: Dictionary = entry["overrides"]
		for p: int in state.get_node_property_count(i):
			var name: String = str(state.get_node_property_name(i, p))
			var value: Variant = state.get_node_property_value(i, p)
			if name == "script":
				entry["script"] = value
				continue
			values[name] = value
			if own:
				overrides[name] = value


## The exported variables of a script, in declaration order, with their
## group, value in the scene, default and whether the scene overrides them.
static func _exports(script: Script, values: Dictionary, overrides: Dictionary) -> Array:
	var out: Array = []
	var category: String = ""
	var group: String = ""
	var group_prefix: String = ""
	var subgroup: String = ""
	var subgroup_prefix: String = ""
	for prop: Dictionary in script.get_script_property_list():
		var name: String = str(prop["name"])
		var usage: int = prop["usage"]
		var hint_string: String = str(prop.get("hint_string", ""))
		if usage & PROPERTY_USAGE_CATEGORY:
			# Each script starts with an implicit category named after its
			# file; its hint string is the script path.
			category = "" if hint_string.begins_with("res://") or name.ends_with(".gd") else name
			group = ""
			subgroup = ""
			continue
		if usage & PROPERTY_USAGE_GROUP:
			group = name
			group_prefix = hint_string
			subgroup = ""
			continue
		if usage & PROPERTY_USAGE_SUBGROUP:
			subgroup = name
			subgroup_prefix = hint_string
			continue
		if (usage & PROPERTY_USAGE_SCRIPT_VARIABLE) == 0 or (usage & PROPERTY_USAGE_EDITOR) == 0:
			continue
		var parts: PackedStringArray = PackedStringArray()
		if not category.is_empty():
			parts.append(category)
		if not group.is_empty() and (group_prefix.is_empty() or name.begins_with(group_prefix)):
			parts.append(group)
			if not subgroup.is_empty() and (subgroup_prefix.is_empty() or name.begins_with(subgroup_prefix)):
				parts.append(subgroup)
		var default_value: Variant = script.get_property_default_value(name)
		var value: Variant = values.get(name, default_value)
		var entry: Dictionary = {
			"name": name,
			"type": _type_label(prop),
			"value": VariantCodec.encode(value),
			"default": VariantCodec.encode(default_value),
			"overridden": overrides.has(name),
		}
		var hint: int = prop.get("hint", PROPERTY_HINT_NONE)
		if hint != PROPERTY_HINT_NONE:
			entry["hint"] = HINT_NAMES.get(hint, "hint_%d" % hint)
		if not hint_string.is_empty():
			entry["hint_string"] = hint_string
		if not parts.is_empty():
			entry["group"] = "/".join(parts)
		out.append(entry)
	return out


## Type name of a property: the class for objects ("Texture2D"), the Godot
## type name otherwise ("float", "Color", "Array[int]" is reported as "Array").
static func _type_label(prop: Dictionary) -> String:
	var type: int = prop.get("type", TYPE_NIL)
	if type == TYPE_OBJECT:
		var class_text: String = str(prop.get("class_name", ""))
		if not class_text.is_empty():
			return class_text
		return "Object"
	if type == TYPE_NIL:
		return "Variant"
	return type_string(type)
