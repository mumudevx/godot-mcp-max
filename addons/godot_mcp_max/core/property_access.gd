@tool
extends RefCounted
## Property paths on nodes, as used by update_property, get_node_properties
## and add_resource.
##
## A property path is a property name, optionally followed by ":"-separated
## parts: "position", "position:x", "mesh:size",
## "material_override:albedo_color:r". A part that names a property of a
## resource held by the previous part continues on that resource, so
## "mesh:size" edits the mesh in place. The remaining parts index into a
## built-in value (a vector component, a colour channel, a transform's
## origin).

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")

const STRUCTURE_USAGE: int = PROPERTY_USAGE_CATEGORY | PROPERTY_USAGE_GROUP | PROPERTY_USAGE_SUBGROUP
const MAX_SUGGESTIONS: int = 5
## Members of built-in types, for suggestions when an index does not exist.
const MEMBERS: Dictionary[int, PackedStringArray] = {
	TYPE_VECTOR2: ["x", "y"],
	TYPE_VECTOR2I: ["x", "y"],
	TYPE_VECTOR3: ["x", "y", "z"],
	TYPE_VECTOR3I: ["x", "y", "z"],
	TYPE_VECTOR4: ["x", "y", "z", "w"],
	TYPE_VECTOR4I: ["x", "y", "z", "w"],
	TYPE_COLOR: ["r", "g", "b", "a", "h", "s", "v", "r8", "g8", "b8", "a8"],
	TYPE_RECT2: ["position", "size", "end"],
	TYPE_RECT2I: ["position", "size", "end"],
	TYPE_QUATERNION: ["x", "y", "z", "w"],
	TYPE_PLANE: ["normal", "d", "x", "y", "z"],
	TYPE_AABB: ["position", "size", "end"],
	TYPE_BASIS: ["x", "y", "z"],
	TYPE_TRANSFORM2D: ["x", "y", "origin"],
	TYPE_TRANSFORM3D: ["basis", "origin"],
	TYPE_PROJECTION: ["x", "y", "z", "w"],
}


## Property info dictionaries of object by name, without the category, group
## and subgroup entries.
static func property_infos(object: Object) -> Dictionary:
	var out: Dictionary = {}
	for prop: Dictionary in object.get_property_list():
		var usage: int = prop["usage"]
		if (usage & STRUCTURE_USAGE) != 0:
			continue
		var name: String = str(prop["name"])
		if not out.has(name):
			out[name] = prop
	return out


## Resolves a property path on node (a Node, or a Resource for the resource
## tools). Returns {"object": the Object that holds
## the property (node or a resource), "property": its name on that object,
## "sub": the index into a built-in value ("" for none), "info": the property
## info of the final target (for an index, {"name", "type"} of the current
## value), "top_info": the property info of "property", "value": the current
## value of the whole path, "resource_path": the parts that led into a
## resource ("" when the property is on the node)} or an error.
static func resolve(node: Object, path: String, key: String = "property") -> Variant:
	var text: String = path.strip_edges()
	if text.is_empty():
		return Errors.invalid_params("%s must not be empty." % key)
	var parts: PackedStringArray = text.split(":")
	for part: String in parts:
		if part.is_empty():
			return Errors.invalid_params(
				"%s is not a valid property path: a part between \":\" is empty." % text,
				"Write a property name, optionally followed by :part, for example \"position:x\" or \"mesh:size\"."
			)
	var object: Object = node
	var walked: PackedStringArray = PackedStringArray()
	var i: int = 0
	while true:
		var name: String = parts[i]
		var infos: Dictionary = property_infos(object)
		if not infos.has(name):
			return unknown_property(object, node, name, walked, infos.keys())
		var info: Dictionary = infos[name]
		if i == parts.size() - 1:
			return {
				"object": object, "property": name, "sub": "", "info": info, "top_info": info,
				"value": object.get(name), "resource_path": ":".join(walked),
			}
		var value: Variant = object.get(name)
		if value is Object:
			if not value is Resource:
				return Errors.invalid_params(
					"%s holds a %s, not a resource; property paths can only continue into resources." % [_label(walked, name), _class_of(value)]
				)
			object = value
			walked.append(name)
			i += 1
			continue
		var info_type: int = info["type"]
		if value == null and info_type == TYPE_OBJECT:
			var accepted: String = str(info.get("hint_string", "")).get_slice(",", 0).strip_edges()
			if accepted.is_empty() or not ClassDB.class_exists(accepted) or not ClassDB.can_instantiate(accepted):
				accepted = "<Resource class>"
			return Errors.invalid_params(
				"%s is empty (null), so %s cannot be reached." % [_label(walked, name), text],
				"Give it a new resource first, for example {\"property\": \"%s\", \"value\": {\"$new\": \"%s\", \"properties\": {...}}}, with the values of its parts inside properties." % [_label(walked, name), accepted],
				{"property": _label(walked, name)}
			)
		var sub: String = ":".join(parts.slice(i + 1))
		var current: Variant = object.get_indexed(NodePath(name + ":" + sub))
		if current == null:
			var members: PackedStringArray = MEMBERS.get(typeof(value), PackedStringArray())
			var hint: String = "%s is a %s and has no part %s." % [_label(walked, name), type_string(typeof(value)), sub]
			if not members.is_empty():
				hint += " Its parts are %s." % ", ".join(members)
			return Errors.not_found(
				"%s has no part %s." % [_label(walked, name), sub],
				hint,
				{"property": text, "suggestions": Array(members)}
			)
		return {
			"object": object, "property": name, "sub": sub,
			"info": {"name": name + ":" + sub, "type": typeof(current), "hint": PROPERTY_HINT_NONE, "hint_string": "", "usage": info["usage"]},
			"top_info": info, "value": current, "resource_path": ":".join(walked),
		}
	return Errors.internal("Unreachable.")


static func _class_of(value: Variant) -> String:
	var object: Object = value
	return object.get_class()


static func _label(walked: PackedStringArray, name: String) -> String:
	if walked.is_empty():
		return name
	return ":".join(walked) + ":" + name


## not_found for a property name, with close names from names.
static func unknown_property(object: Object, node: Object, name: String, walked: PackedStringArray, names: Array) -> Errors.McpError:
	var suggestions: Array = suggest(name, names)
	var owner_text: String = node.get_class() if object == node else "%s (the %s in %s)" % [object.get_class(), object.get_class(), ":".join(walked)]
	var hint: String = "List the properties with get_node_properties."
	if not suggestions.is_empty():
		hint = "Did you mean %s?" % ", ".join(PackedStringArray(suggestions))
	return Errors.not_found(
		"%s has no property %s." % [owner_text, name],
		hint,
		{"property": _label(walked, name), "suggestions": suggestions}
	)


## Up to five names from names that look like name.
static func suggest(name: String, names: Array) -> Array:
	var scored: Array = []
	var wanted: String = name.to_lower()
	for candidate: Variant in names:
		var text: String = str(candidate)
		var score: float = wanted.similarity(text.to_lower())
		if text.to_lower().contains(wanted) and wanted.length() >= 3:
			score = maxf(score, 0.5)
		if score > 0.3:
			scored.append([score, text])
	scored.sort_custom(func(a: Array, b: Array) -> bool:
		var sa: float = a[0]
		var sb: float = b[0]
		return sa > sb if sa != sb else str(a[1]) < str(b[1]))
	var out: Array = []
	for item: Array in scored.slice(0, MAX_SUGGESTIONS):
		out.append(item[1])
	return out


## Why a property cannot be set ("" when it can).
static func not_writable_reason(info: Dictionary, name: String) -> String:
	var usage: int = info.get("usage", 0)
	if (usage & PROPERTY_USAGE_READ_ONLY) != 0:
		return "%s is read-only" % name
	if (usage & (PROPERTY_USAGE_EDITOR | PROPERTY_USAGE_STORAGE)) == 0:
		return "%s is not an editable property (the Inspector does not show it and scenes do not save it)" % name
	return ""


## True when value and other are the same value (same object for objects).
static func same_value(value: Variant, other: Variant) -> bool:
	if typeof(value) != typeof(other):
		return false
	if value is Object or other is Object:
		return is_same(value, other)
	if value is float:
		# Many engine properties store 32-bit floats: 1.2 reads back as
		# 1.2000000476837158. A value that rounds to the stored one is the same.
		var a: float = value
		var b: float = other
		if a == b:
			return true
		var rounded: PackedFloat32Array = PackedFloat32Array([a, b])
		return rounded[0] == a and rounded[1] == a
	return value == other
