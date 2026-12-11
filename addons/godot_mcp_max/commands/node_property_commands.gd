@tool
extends RefCounted
## Node property tools: update_property, get_node_properties, add_resource,
## set_anchor_preset.
##
## Properties are addressed by property paths (core/property_access.gd) and
## values go through the value parser with the property's type and hint.
## Edits are one undo step each, in the history of the edited scene.
## Properties of nodes inside instanced sub-scenes with editable children
## and of inherited nodes can be set (they are saved as overrides).

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const OneShotGuard := preload("res://addons/godot_mcp_max/core/one_shot_guard.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const SceneAccess := preload("res://addons/godot_mcp_max/core/scene_access.gd")
const Undo := preload("res://addons/godot_mcp_max/core/undo.gd")
const NodeRules := preload("res://addons/godot_mcp_max/core/node_rules.gd")
const PropertyAccess := preload("res://addons/godot_mcp_max/core/property_access.gd")
const ValueParser := preload("res://addons/godot_mcp_max/core/value_parser.gd")
const VariantCodec := preload("res://addons/godot_mcp_max/core/variant_codec.gd")
const LogBuffer := preload("res://addons/godot_mcp_max/core/log_buffer.gd")
const SceneReadCommands := preload("res://addons/godot_mcp_max/commands/scene_read_commands.gd")

const MAX_PROPERTIES_PER_CALL: int = 100
const LIMIT_MIN: int = 1
const LIMIT_MAX: int = 1000
const LIMIT_DEFAULT: int = 200
## Properties that other tools own.
const OWNED_ELSEWHERE: Dictionary[String, String] = {
	"name": "Rename nodes with rename_node, which checks the name and fixes NodePath references.",
	"owner": "The owner is managed by the node tools; it cannot be set.",
}
## Control.LayoutPreset names in snake case, in enum order.
const PRESETS: PackedStringArray = [
	"top_left", "top_right", "bottom_left", "bottom_right", "center_left", "center_top", "center_right",
	"center_bottom", "center", "left_wide", "top_wide", "right_wide", "bottom_wide", "vcenter_wide",
	"hcenter_wide", "full_rect",
]
const RESIZE_MODES: PackedStringArray = ["minsize", "keep_width", "keep_height", "keep_size"]
const LAYOUT_PROPERTIES: PackedStringArray = [
	"layout_mode", "anchors_preset", "anchor_left", "anchor_top", "anchor_right", "anchor_bottom",
	"offset_left", "offset_top", "offset_right", "offset_bottom", "grow_horizontal", "grow_vertical",
]

var _log_buffer: LogBuffer = null


func _init(log_buffer: LogBuffer) -> void:
	_log_buffer = log_buffer


func register(router: CommandRouter) -> void:
	router.register("update_property", update_property)
	router.register("get_node_properties", get_node_properties)
	router.register("add_resource", add_resource)
	router.register("set_anchor_preset", set_anchor_preset)


func _target_node(params: Dictionary) -> Variant:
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
	return {"root": root, "node": resolved, "flags": info["flags"]}


static func _finish(result: Dictionary, fields: Dictionary, flags: Variant) -> Dictionary:
	result.merge(fields)
	if flags is Dictionary:
		var flag_fields: Dictionary = flags
		result.merge(flag_fields)
	return result


# --- update_property ---------------------------------------------------------


## Returns {"path", "changes": [{"property", "old_value", "old_type", "value",
## "type", "unchanged"?}]} plus the edit fields (undo_action null when nothing
## changed).
func update_property(params: Dictionary) -> Variant:
	var has_single: bool = params.get("property") != null
	var has_many: bool = params.get("properties") != null
	if has_single == has_many:
		return Errors.invalid_params(
			"Pass either property and value, or properties (an object of property name to value).",
			"For example {\"path\": \"Player\", \"property\": \"position\", \"value\": [10, 20]}."
		)
	var requested: Array = []
	if has_single:
		var property_param: Variant = Params.required_string(params, "property")
		if property_param is Errors.McpError:
			return property_param
		if not params.has("value"):
			return Errors.invalid_params("value is required with property (null clears an object property).")
		requested.append([str(property_param), params["value"]])
	else:
		var raw: Variant = params["properties"]
		if not raw is Dictionary:
			return Errors.invalid_params("properties must be an object of property name to value.")
		var dict: Dictionary = raw
		if dict.is_empty():
			return Errors.invalid_params("properties must not be empty.")
		if dict.size() > MAX_PROPERTIES_PER_CALL:
			return Errors.invalid_params("properties may hold at most %d entries." % MAX_PROPERTIES_PER_CALL)
		for key: Variant in dict:
			requested.append([str(key), dict[key]])
	var resolved: Variant = await _target_node(params)
	if resolved is Errors.McpError:
		return resolved
	var info: Dictionary = resolved
	var root: Node = info["root"]
	var node: Node = info["node"]

	# Validate and parse everything before changing anything.
	var plans: Array[Dictionary] = []
	for item: Array in requested:
		var path_text: String = item[0]
		var planned: Variant = plan_property(root, node, path_text, item[1], "value" if has_single else "properties.%s" % path_text)
		if planned is Errors.McpError:
			return planned
		plans.append(planned)

	var changed: Array[Dictionary] = []
	for plan: Dictionary in plans:
		if not plan["unchanged"]:
			changed.append(plan)
		# emitting false on a one-shot system is meant, also when the editor's
		# preview already turned it off (core/one_shot_guard.gd).
		if plan["property_path"] == "emitting" and plan["new"] == false:
			OneShotGuard.forget(node)
	var fields: Dictionary = {}
	if changed.is_empty():
		fields = {"scene": SceneAccess.path_or_null(root), "unsaved": SceneAccess.is_unsaved(root), "undo_action": null}
	else:
		var label: String = str(changed[0]["property_path"]) if changed.size() == 1 else "%d properties" % changed.size()
		var step: Undo.Step = Undo.begin("Set %s on %s" % [label, SceneAccess.node_path(root, node)], root)
		for plan: Dictionary in changed:
			record_set(step.manager, plan)
		fields = step.commit()
	var changes: Array = []
	for plan: Dictionary in plans:
		var object: Object = plan["object"]
		var now: Variant = object.get_indexed(NodePath(str(plan["indexed"])))
		var entry: Dictionary = {
			"property": plan["property_path"],
			"old_value": VariantCodec.encode(plan["old"]),
			"old_type": VariantCodec.type_name(plan["old"]),
			"value": VariantCodec.encode(now),
			"type": VariantCodec.type_name(now),
		}
		if plan["unchanged"]:
			entry["unchanged"] = true
		changes.append(entry)
	return _finish({"path": SceneAccess.node_path(root, node), "changes": changes}, fields, info["flags"])


## Checks and parses one property assignment. Returns {"object", "property",
## "sub", "indexed", "property_path", "old", "old_whole", "new", "unchanged"}
## or an error.
static func plan_property(root: Node, node: Node, path_text: String, raw_value: Variant, value_label: String) -> Variant:
	var top_name: String = path_text.strip_edges().get_slice(":", 0)
	if OWNED_ELSEWHERE.has(top_name) and not path_text.contains(":"):
		return Errors.invalid_params("%s cannot be set with update_property." % top_name, OWNED_ELSEWHERE[top_name])
	var access: Variant = PropertyAccess.resolve(node, path_text)
	if access is Errors.McpError:
		return access
	var found: Dictionary = access
	var object: Object = found["object"]
	var property: String = found["property"]
	var sub: String = found["sub"]
	var top_info: Dictionary = found["top_info"]
	var reason: String = PropertyAccess.not_writable_reason(top_info, path_text.strip_edges())
	if not reason.is_empty():
		return Errors.invalid_params(
			"%s cannot be set: %s." % [path_text.strip_edges(), reason],
			"Read the node's editable properties with get_node_properties.",
			{"property": path_text.strip_edges()}
		)
	var file: String = _resource_file_on_path(root, node, found)
	if not file.is_empty():
		return Errors.invalid_params(
			"%s goes through a resource saved in its own file (%s); editing it here would change every scene that uses the file." % [path_text.strip_edges(), file],
			"Give the node its own resource with add_resource, or change the resource file with edit_resource.",
			{"property": path_text.strip_edges(), "resource": file}
		)
	var target_info: Dictionary = found["info"]
	var parsed: Dictionary = ValueParser.parse_property(raw_value, target_info, value_label)
	if not parsed["ok"]:
		return ValueParser.to_error(parsed, "the property %s" % path_text.strip_edges())
	var new_value: Variant = parsed["value"]
	var old_value: Variant = found["value"]
	var indexed: String = property if sub.is_empty() else property + ":" + sub
	return {
		"object": object,
		"property": property,
		"sub": sub,
		"indexed": indexed,
		"property_path": path_text.strip_edges(),
		"old": old_value,
		"old_whole": object.get(property),
		"new": new_value,
		"unchanged": PropertyAccess.same_value(old_value, new_value),
	}


## The file of the first resource on a property path that is saved outside
## the edited scene (its own file, or a sub-resource of another file), or "".
static func _resource_file_on_path(root: Node, node: Node, found: Dictionary) -> String:
	var walked: String = found["resource_path"]
	if walked.is_empty():
		return ""
	var object: Object = node
	for part: String in walked.split(":"):
		var value: Variant = object.get(part)
		if not value is Resource:
			return ""
		var resource: Resource = value
		var file: String = resource.resource_path.get_slice("::", 0)
		if not file.is_empty() and file != root.scene_file_path:
			return file
		object = resource
	return ""


## Adds the do and undo operations of a planned assignment.
static func record_set(manager: EditorUndoRedoManager, plan: Dictionary) -> void:
	var object: Object = plan["object"]
	var property: String = plan["property"]
	if str(plan["sub"]).is_empty():
		manager.add_do_property(object, property, plan["new"])
	else:
		manager.add_do_method(object, "set_indexed", NodePath(str(plan["indexed"])), plan["new"])
	manager.add_undo_property(object, property, plan["old_whole"])


# --- get_node_properties -----------------------------------------------------


## Returns {"path", "type", "script"?, "properties": {name: {"value", "type",
## "default"?, "changed", "category", "hint"?, "hint_string"?, "options"?,
## "read_only"?}}, "total", "truncated"}.
func get_node_properties(params: Dictionary) -> Variant:
	var names_param: Variant = Params.optional_string_array(params, "names", PackedStringArray(), 200)
	if names_param is Errors.McpError:
		return names_param
	var changed_param: Variant = Params.optional_bool(params, "changed_only", true)
	if changed_param is Errors.McpError:
		return changed_param
	var category_param: Variant = Params.optional_string(params, "category", "")
	if category_param is Errors.McpError:
		return category_param
	var limit_param: Variant = Params.optional_int(params, "limit", LIMIT_DEFAULT, LIMIT_MIN, LIMIT_MAX)
	if limit_param is Errors.McpError:
		return limit_param
	var resolved: Variant = await _target_node(params)
	if resolved is Errors.McpError:
		return resolved
	var info: Dictionary = resolved
	var root: Node = info["root"]
	var node: Node = info["node"]
	var names: PackedStringArray = names_param
	var changed_only: bool = changed_param
	var category: String = category_param
	var limit: int = limit_param
	var read: Variant = describe_properties(node, names, changed_only, category, limit)
	if read is Errors.McpError:
		return read
	var described: Dictionary = read
	var result: Dictionary = {"path": SceneAccess.node_path(root, node), "type": node.get_class()}
	result.merge(described)
	var script: Variant = NodeRules.script_path(node)
	if script != null:
		result["script"] = script
	var flags: Dictionary = info["flags"]
	result.merge(flags)
	return result


## The properties part of get_node_properties for any object (a node or a
## resource): {"properties": {name: {...}}, "total", "truncated"} or an
## error. names picks properties (property paths allowed); otherwise every
## listed property, changed ones only with changed_only, of one category
## when category is not "". Properties named in skip are not listed (they
## can still be read by name).
static func describe_properties(node: Object, names: PackedStringArray, changed_only: bool, category: String, limit: int, skip: PackedStringArray = PackedStringArray()) -> Variant:
	var listed: Array[Dictionary] = []
	for entry: Dictionary in list_properties(node):
		if not skip.has(str(entry["name"])):
			listed.append(entry)
	if not category.is_empty():
		var categories: Array = []
		for entry: Dictionary in listed:
			if not categories.has(entry["category"]):
				categories.append(entry["category"])
		if not categories.has(category):
			return Errors.invalid_params(
				"%s has no property category %s." % [node.get_class(), category],
				"Categories of this node: %s." % ", ".join(PackedStringArray(categories)),
				{"categories": categories}
			)
	var selected: Array[Dictionary] = []
	if not names.is_empty():
		var by_name: Dictionary = {}
		for entry: Dictionary in listed:
			by_name[entry["name"]] = entry
		for name: String in names:
			if by_name.has(name):
				selected.append(by_name[name])
				continue
			var access: Variant = PropertyAccess.resolve(node, name, "names")
			if access is Errors.McpError:
				return access
			var found: Dictionary = access
			selected.append(_entry_for_path(node, name, found))
	else:
		for entry: Dictionary in listed:
			if not category.is_empty() and entry["category"] != category:
				continue
			if changed_only and not entry["changed"]:
				continue
			selected.append(entry)
	var properties: Dictionary = {}
	var count: int = 0
	for entry: Dictionary in selected:
		if not category.is_empty() and not names.is_empty() and entry["category"] != category:
			continue
		if count >= limit:
			break
		properties[entry["name"]] = _describe(entry)
		count += 1
	var total: int = 0
	for entry: Dictionary in selected:
		if category.is_empty() or names.is_empty() or entry["category"] == category:
			total += 1
	return {"properties": properties, "total": total, "truncated": total > count}


## The Inspector-visible properties of node in Inspector order: [{"name",
## "info", "category", "value", "default"?, "has_default", "changed"}].
## Script variables are in category "script".
static func list_properties(node: Object) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var category: String = node.get_class()
	var attached: Variant = node.get_script()
	var script: Script = attached if attached is Script else null
	var script_defaults: Dictionary = {}
	if script != null:
		for prop: Dictionary in script.get_script_property_list():
			var prop_name: String = str(prop["name"])
			var default_value: Variant = script.get_property_default_value(prop_name)
			script_defaults[prop_name] = default_value
	for prop: Dictionary in node.get_property_list():
		var usage: int = prop["usage"]
		var name: String = str(prop["name"])
		if (usage & PROPERTY_USAGE_CATEGORY) != 0:
			category = name
			continue
		if (usage & (PROPERTY_USAGE_GROUP | PROPERTY_USAGE_SUBGROUP)) != 0:
			continue
		if (usage & PROPERTY_USAGE_EDITOR) == 0:
			continue
		# In the editor a non-tool script runs as a placeholder whose
		# properties may lack the script-variable flag; the script's own
		# property list decides.
		var is_script: bool = (usage & PROPERTY_USAGE_SCRIPT_VARIABLE) != 0 or script_defaults.has(name)
		var entry: Dictionary = {
			"name": name,
			"info": prop,
			"category": "script" if is_script else _category_name(category),
			"value": node.get(name),
		}
		var default: Array = _default_of(node, name, is_script, script_defaults)
		entry["has_default"] = not default.is_empty()
		if not default.is_empty():
			entry["default"] = default[0]
			entry["changed"] = not PropertyAccess.same_value(entry["value"], default[0])
		else:
			entry["changed"] = true
		out.append(entry)
	return out


## Category entries of script files are named after the script; engine
## categories after the class.
static func _category_name(category: String) -> String:
	if category.ends_with(".gd") or category.begins_with("res://"):
		return "script"
	return category


## [default] of a property, or [] when it has none: the script's default for
## script variables, the class default otherwise.
static func _default_of(node: Object, name: String, is_script: bool, script_defaults: Dictionary) -> Array:
	if is_script:
		if script_defaults.has(name):
			return [script_defaults[name]]
		return []
	if name == "script":
		return [null]
	var class_text: String = node.get_class()
	if not ClassDB.class_exists(class_text):
		return []
	var default: Variant = ClassDB.class_get_property_default_value(class_text, name)
	if default == null:
		var has_property: bool = false
		for prop: Dictionary in ClassDB.class_get_property_list(class_text):
			if str(prop["name"]) == name:
				has_property = true
				break
		if not has_property:
			return []
	return [default]


static func _usage_of(info: Variant) -> int:
	var dict: Dictionary = info
	var usage: int = dict.get("usage", 0)
	return usage


static func _type_of(info: Variant) -> int:
	var dict: Dictionary = info
	var type: int = dict.get("type", TYPE_NIL)
	return type


## An entry for a property path named in names (indexed or not listed).
static func _entry_for_path(node: Object, name: String, found: Dictionary) -> Dictionary:
	var info: Dictionary = found["info"]
	var entry: Dictionary = {
		"name": name,
		"info": info,
		"category": "script" if (_usage_of(found["top_info"]) & PROPERTY_USAGE_SCRIPT_VARIABLE) != 0 else node.get_class(),
		"value": found["value"],
		"has_default": false,
		"changed": true,
	}
	if str(found["sub"]).is_empty() and str(found["resource_path"]).is_empty():
		var listed: Array = _default_of(node, name, false, {})
		if not listed.is_empty():
			entry["has_default"] = true
			entry["default"] = listed[0]
			entry["changed"] = not PropertyAccess.same_value(found["value"], listed[0])
	return entry


static func _describe(entry: Dictionary) -> Dictionary:
	var info: Dictionary = entry["info"]
	var value: Variant = entry["value"]
	var out: Dictionary = {
		"value": VariantCodec.encode(value),
		"type": _type_label(info, value),
		"changed": entry["changed"],
		"category": entry["category"],
	}
	if entry["has_default"]:
		out["default"] = VariantCodec.encode(entry["default"])
	var hint: int = info.get("hint", PROPERTY_HINT_NONE)
	var hint_string: String = str(info.get("hint_string", ""))
	if hint != PROPERTY_HINT_NONE:
		out["hint"] = SceneReadCommands.HINT_NAMES.get(hint, "hint_%d" % hint)
		if not hint_string.is_empty():
			out["hint_string"] = hint_string
	var options: PackedStringArray = PackedStringArray()
	if hint == PROPERTY_HINT_ENUM or hint == PROPERTY_HINT_ENUM_SUGGESTION:
		options = ValueParser._enum_options(hint_string)
	elif hint == PROPERTY_HINT_FLAGS:
		for pair: Array in ValueParser._flag_pairs(hint_string):
			options.append(str(pair[0]))
	if not options.is_empty():
		out["options"] = Array(options)
	var usage: int = info.get("usage", 0)
	if (usage & PROPERTY_USAGE_READ_ONLY) != 0:
		out["read_only"] = true
	return out


static func _type_label(info: Dictionary, value: Variant) -> String:
	var type: int = info.get("type", TYPE_NIL)
	if type == TYPE_NIL:
		return VariantCodec.type_name(value) if value != null else "Variant"
	return SceneReadCommands._type_label(info)


# --- add_resource ------------------------------------------------------------


## Returns {"path", "property", "resource": {"class", "path"?}, "replaced"}
## plus the edit fields.
func add_resource(params: Dictionary) -> Variant:
	var property_param: Variant = Params.required_string(params, "property")
	if property_param is Errors.McpError:
		return property_param
	var type_param: Variant = Params.optional_string(params, "type", "")
	if type_param is Errors.McpError:
		return type_param
	var file_param: Variant = Params.optional_string(params, "resource", "")
	if file_param is Errors.McpError:
		return file_param
	var properties_param: Variant = params.get("properties")
	if properties_param != null and not properties_param is Dictionary:
		return Errors.invalid_params("properties must be an object of property name to value.")
	var type_text: String = type_param
	var file_text: String = file_param
	if type_text.is_empty() == file_text.is_empty():
		return Errors.invalid_params(
			"Pass exactly one of type (a Resource class to create) and resource (a resource file to load).",
			"For example {\"property\": \"shape\", \"type\": \"BoxShape3D\"} or {\"property\": \"material_override\", \"resource\": \"res://materials/red.tres\"}."
		)
	if not file_text.is_empty() and properties_param != null:
		return Errors.invalid_params("properties can only be given with type; a loaded resource file is used as it is.")
	var resolved: Variant = await _target_node(params)
	if resolved is Errors.McpError:
		return resolved
	var info: Dictionary = resolved
	var root: Node = info["root"]
	var node: Node = info["node"]
	var property_text: String = str(property_param).strip_edges()
	var access: Variant = PropertyAccess.resolve(node, property_text)
	if access is Errors.McpError:
		return access
	var found: Dictionary = access
	if not str(found["sub"]).is_empty():
		return Errors.invalid_params("%s is part of a %s value, not a resource property." % [property_text, type_string(_type_of(found["top_info"]))])
	var prop_info: Dictionary = found["info"]
	var reason: String = PropertyAccess.not_writable_reason(prop_info, property_text)
	if not reason.is_empty():
		return Errors.invalid_params("%s cannot be set: %s." % [property_text, reason])
	var accepted: PackedStringArray = accepted_classes(prop_info)
	if _type_of(prop_info) != TYPE_OBJECT or accepted.is_empty():
		return Errors.invalid_params(
			"%s is not a resource property (it holds a %s)." % [property_text, SceneReadCommands._type_label(prop_info)],
			"Use update_property for values that are not resources."
		)
	var resource: Resource = null
	if not type_text.is_empty():
		var class_result: Variant = NodeRules.resolve_class(type_text, "Resource", "type")
		if class_result is Errors.McpError:
			return class_result
		var class_info: Dictionary = class_result
		if not _fits(str(class_info["class"]), str(class_info["native"]), accepted):
			return _incompatible(property_text, type_text, accepted)
		var created: Object = NodeRules.instantiate(class_info)
		if not created is Resource:
			return Errors.internal("Could not create a %s." % type_text)
		resource = created
		var properties: Dictionary = properties_param if properties_param is Dictionary else {}
		var values: Dictionary = {}
		var infos: Dictionary = PropertyAccess.property_infos(resource)
		for key: Variant in properties:
			var name: String = str(key)
			if not infos.has(name):
				return PropertyAccess.unknown_property(resource, node, name, PackedStringArray([property_text]), infos.keys())
			var resource_info: Dictionary = infos[name]
			var parsed: Dictionary = ValueParser.parse_property(properties[key], resource_info, "properties.%s" % name)
			if not parsed["ok"]:
				return ValueParser.to_error(parsed, "the property %s of the %s" % [name, type_text])
			values[name] = parsed["value"]
		for name: String in values:
			resource.set(name, values[name])
	else:
		var parsed_file: Dictionary = ValueParser.parse_property(file_text, {"type": TYPE_OBJECT, "hint": PROPERTY_HINT_RESOURCE_TYPE, "hint_string": "Resource"}, "resource")
		if not parsed_file["ok"]:
			return ValueParser.to_error(parsed_file, "resource")
		resource = parsed_file["value"]
		var script_name: String = NodeRules.script_class_name(resource)
		if not _fits(script_name if not script_name.is_empty() else resource.get_class(), resource.get_class(), accepted):
			return _incompatible(property_text, "%s (%s)" % [resource.get_class(), resource.resource_path], accepted)
	var object: Object = found["object"]
	var property: String = found["property"]
	var old_value: Variant = object.get(property)
	var step: Undo.Step = Undo.begin("Add %s to %s:%s" % [resource.get_class(), SceneAccess.node_path(root, node), property_text], root)
	step.manager.add_do_property(object, property, resource)
	step.manager.add_undo_property(object, property, old_value)
	var fields: Dictionary = step.commit()
	var described: Dictionary = {"class": resource.get_class()}
	if not resource.resource_path.is_empty() and not resource.resource_path.contains("::"):
		described["path"] = resource.resource_path
	return _finish(
		{"path": SceneAccess.node_path(root, node), "property": property_text, "resource": described, "replaced": old_value != null},
		fields,
		info["flags"]
	)


## Classes an Object property accepts: the resource type hint's classes, or
## the property's class name.
static func accepted_classes(info: Dictionary) -> PackedStringArray:
	var out: PackedStringArray = PackedStringArray()
	var hint: int = info.get("hint", PROPERTY_HINT_NONE)
	if hint == PROPERTY_HINT_RESOURCE_TYPE:
		for part: String in str(info.get("hint_string", "")).split(","):
			if not part.strip_edges().is_empty():
				out.append(part.strip_edges())
	if out.is_empty():
		var class_text: String = str(info.get("class_name", ""))
		if not class_text.is_empty() and (ClassDB.is_parent_class(class_text, "Resource") or class_text == "Resource" or NodeRules.global_class_inherits(class_text, "Resource")):
			out.append(class_text)
	return out


## True when a class (or its native class) is one of the accepted classes or
## inherits one.
static func _fits(class_text: String, native: String, accepted: PackedStringArray) -> bool:
	for wanted: String in accepted:
		if class_text == wanted or native == wanted:
			return true
		if ClassDB.class_exists(wanted) and ClassDB.class_exists(native) and ClassDB.is_parent_class(native, wanted):
			return true
		if NodeRules.global_class_inherits(class_text, wanted):
			return true
	return false


static func _incompatible(property: String, given: String, accepted: PackedStringArray) -> Errors.McpError:
	var compatible: Array = compatible_classes(accepted)
	return Errors.invalid_params(
		"%s does not fit %s, which takes %s." % [given, property, " or ".join(accepted)],
		"Compatible classes: %s." % ", ".join(PackedStringArray(compatible.slice(0, 30))) if not compatible.is_empty() else "Pass a resource of one of those classes.",
		{"accepted": Array(accepted), "compatible": compatible}
	)


## Instantiable engine classes that fit the accepted classes, sorted.
static func compatible_classes(accepted: PackedStringArray) -> Array:
	var out: Array = []
	for wanted: String in accepted:
		if not ClassDB.class_exists(wanted):
			continue
		var candidates: PackedStringArray = PackedStringArray([wanted])
		candidates.append_array(ClassDB.get_inheriters_from_class(wanted))
		for candidate: String in candidates:
			if ClassDB.can_instantiate(candidate) and ClassDB.class_get_api_type(candidate) == ClassDB.API_CORE and not out.has(candidate):
				out.append(candidate)
	out.sort()
	return out


# --- set_anchor_preset -------------------------------------------------------


## Returns {"path", "preset", "anchors", "offsets"} plus the edit fields.
func set_anchor_preset(params: Dictionary) -> Variant:
	var preset_param: Variant = Params.optional_enum(params, "preset", "", PRESETS)
	if preset_param is Errors.McpError:
		return preset_param
	if params.get("preset") == null:
		return Errors.invalid_params("preset is required: one of %s." % ", ".join(PRESETS), "", {"allowed": Array(PRESETS)})
	var mode_param: Variant = Params.optional_enum(params, "resize_mode", "minsize", RESIZE_MODES)
	if mode_param is Errors.McpError:
		return mode_param
	var margin_raw: Variant = params.get("margin")
	var margin: int = 0
	if margin_raw != null:
		var margin_value: Variant = Params.optional_int(params, "margin", 0, -100000, 100000)
		if margin_value is Errors.McpError:
			return margin_value
		margin = margin_value
	var resolved: Variant = await _target_node(params)
	if resolved is Errors.McpError:
		return resolved
	var info: Dictionary = resolved
	var root: Node = info["root"]
	var node: Node = info["node"]
	var path: String = SceneAccess.node_path(root, node)
	if not node is Control:
		return Errors.invalid_params(
			"%s is a %s, not a Control; anchor presets only apply to Control nodes." % [path, node.get_class()],
			"Pick a Control node (Label, Button, Panel, ...)."
		)
	var control: Control = node
	if node != root and node.get_parent() is Container:
		return Errors.invalid_params(
			"%s is inside the %s %s, which controls its children's layout; anchors have no effect there." % [
				path, node.get_parent().get_class(), SceneAccess.node_path(root, node.get_parent())],
			"Use the container's own settings (size flags on the child, alignment on the container), or move the node out of the container."
		)
	var preset: int = PRESETS.find(str(preset_param))
	var resize_mode: int = RESIZE_MODES.find(str(mode_param))

	var step: Undo.Step = Undo.begin("Set anchor preset %s on %s" % [preset_param, path], root)
	# As the editor's layout menu does: anchors mode, the preset (which also
	# sets the grow directions), then the offsets for the resize mode and margin.
	step.manager.add_do_property(control, "layout_mode", 1)
	step.manager.add_do_property(control, "anchors_preset", preset)
	# Setting anchors_preset resizes the Control to its minimum size; the
	# resize modes that keep a width or height work from the size before.
	step.manager.add_do_method(control, "set_size", control.size)
	step.manager.add_do_method(control, "set_anchors_and_offsets_preset", preset, resize_mode, margin)
	for property: String in LAYOUT_PROPERTIES:
		step.manager.add_undo_property(control, property, control.get(property))
	var fields: Dictionary = step.commit()
	return _finish(
		{
			"path": path,
			"preset": preset_param,
			"anchors": {"left": control.anchor_left, "top": control.anchor_top, "right": control.anchor_right, "bottom": control.anchor_bottom},
			"offsets": {"left": control.offset_left, "top": control.offset_top, "right": control.offset_right, "bottom": control.offset_bottom},
		},
		fields,
		info["flags"]
	)
