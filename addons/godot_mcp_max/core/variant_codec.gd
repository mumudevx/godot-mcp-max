@tool
extends RefCounted
## Output side of the value encoding: turns any Godot value into a value that
## JSON can carry, following one documented contract (docs/wiki/Values.md).
##
## - null, bool, int, float and String stay native; non-finite floats become
##   null.
## - StringName and NodePath become plain strings.
## - Arrays (typed or not) and packed arrays become arrays, elements encoded
##   recursively. A PackedByteArray longer than MAX_INLINE_BYTES becomes
##   {"$bytes": <length>}.
## - Dictionaries become objects; keys that are not strings are written in
##   their string form.
## - Math types (vectors, Rect2, Color, Basis, transforms, Plane, AABB,
##   Projection, ...) become the constructor string var_to_str() prints.
## - Resources become {"$resource": <path or null>, "class": ...}, nodes
##   {"$node": <path or null>, "class": ...}, other objects
##   {"$object": <class>}. Their properties are never visited.
## - Callable, Signal and RID become {"$callable": <method>},
##   {"$signal": <name>} and {"$rid": <id>}.
## - Containers nested deeper than the depth limit become
##   {"$truncated": "depth"}; a container that contains itself becomes
##   {"$truncated": "cycle"} where it repeats.
##
## The input side (parsing these forms back into typed values) does not exist
## yet.

## Default nesting limit for values reported by tools.
const MAX_DEPTH: int = 32
## A PackedByteArray longer than this is summarised by its length.
const MAX_INLINE_BYTES: int = 256


## Returns a JSON-compatible copy of value: only null, bool, int, float,
## String, Array and Dictionary with String keys remain.
static func encode(value: Variant, max_depth: int = MAX_DEPTH) -> Variant:
	var stack: Array = []
	return _encode(value, 0, max_depth, stack)


## The Godot type name of value: "int", "Vector2i", "Color",
## "PackedStringArray", "Array[int]", "Dictionary[String, int]", or the class
## name for objects ("Object" for a freed one).
static func type_name(value: Variant) -> String:
	match typeof(value):
		TYPE_OBJECT:
			if not is_instance_valid(value):
				return "Object"
			var obj: Object = value
			return obj.get_class()
		TYPE_ARRAY:
			var arr: Array = value
			if arr.is_typed():
				return "Array[%s]" % _element_type_name(arr.get_typed_builtin(), arr.get_typed_class_name(), arr.get_typed_script())
			return "Array"
		TYPE_DICTIONARY:
			var dict: Dictionary = value
			if dict.is_typed():
				return "Dictionary[%s, %s]" % [
					_element_type_name(dict.get_typed_key_builtin(), dict.get_typed_key_class_name(), dict.get_typed_key_script()),
					_element_type_name(dict.get_typed_value_builtin(), dict.get_typed_value_class_name(), dict.get_typed_value_script()),
				]
			return "Dictionary"
		_:
			return type_string(typeof(value))


static func _element_type_name(builtin: int, class_name_value: StringName, script: Variant) -> String:
	if builtin == TYPE_NIL:
		return "Variant"
	if builtin != TYPE_OBJECT:
		return type_string(builtin)
	if script is Script:
		var s: Script = script
		var global_name: StringName = s.get_global_name()
		if not global_name.is_empty():
			return str(global_name)
	if not class_name_value.is_empty():
		return str(class_name_value)
	return "Object"


static func _encode(value: Variant, depth: int, max_depth: int, stack: Array) -> Variant:
	match typeof(value):
		TYPE_NIL, TYPE_BOOL, TYPE_INT, TYPE_STRING:
			return value
		TYPE_FLOAT:
			var f: float = value
			if is_nan(f) or is_inf(f):
				return null
			return f
		TYPE_STRING_NAME, TYPE_NODE_PATH:
			return str(value)
		TYPE_DICTIONARY:
			if depth >= max_depth:
				return {"$truncated": "depth"}
			if _on_stack(value, stack):
				return {"$truncated": "cycle"}
			stack.push_back(value)
			var dict: Dictionary = value
			var out_dict: Dictionary = {}
			for key: Variant in dict:
				out_dict[key_string(key)] = _encode(dict[key], depth + 1, max_depth, stack)
			stack.pop_back()
			return out_dict
		TYPE_ARRAY:
			if depth >= max_depth:
				return {"$truncated": "depth"}
			if _on_stack(value, stack):
				return {"$truncated": "cycle"}
			stack.push_back(value)
			var arr: Array = value
			var out_arr: Array = []
			out_arr.resize(arr.size())
			for i: int in arr.size():
				out_arr[i] = _encode(arr[i], depth + 1, max_depth, stack)
			stack.pop_back()
			return out_arr
		TYPE_PACKED_BYTE_ARRAY:
			if depth >= max_depth:
				return {"$truncated": "depth"}
			var bytes: PackedByteArray = value
			if bytes.size() > MAX_INLINE_BYTES:
				return {"$bytes": bytes.size()}
			return Array(bytes)
		TYPE_PACKED_INT32_ARRAY, TYPE_PACKED_INT64_ARRAY, TYPE_PACKED_STRING_ARRAY:
			if depth >= max_depth:
				return {"$truncated": "depth"}
			# Elements are already JSON types.
			var out_plain: Array = []
			for item: Variant in value:
				out_plain.append(item)
			return out_plain
		TYPE_PACKED_FLOAT32_ARRAY, TYPE_PACKED_FLOAT64_ARRAY, TYPE_PACKED_VECTOR2_ARRAY, \
		TYPE_PACKED_VECTOR3_ARRAY, TYPE_PACKED_COLOR_ARRAY, TYPE_PACKED_VECTOR4_ARRAY:
			if depth >= max_depth:
				return {"$truncated": "depth"}
			var out_packed: Array = []
			for item: Variant in value:
				out_packed.append(_encode(item, depth + 1, max_depth, stack))
			return out_packed
		TYPE_OBJECT:
			return _encode_object(value)
		TYPE_CALLABLE:
			var callable: Callable = value
			return {"$callable": str(callable.get_method())}
		TYPE_SIGNAL:
			var sig: Signal = value
			return {"$signal": str(sig.get_name())}
		TYPE_RID:
			var rid: RID = value
			return {"$rid": rid.get_id()}
		_:
			# Vector*, Rect2*, Color, Quaternion, Basis, Transform*, Plane, AABB,
			# Projection: the constructor form the engine prints.
			return var_to_str(value)


## The string a dictionary key is written as.
static func key_string(key: Variant) -> String:
	match typeof(key):
		TYPE_STRING, TYPE_STRING_NAME, TYPE_NODE_PATH, TYPE_INT, TYPE_BOOL:
			return str(key)
		TYPE_NIL:
			return "null"
		TYPE_FLOAT:
			var f: float = key
			if is_nan(f) or is_inf(f):
				return var_to_str(f)
			return str(f)
		TYPE_OBJECT:
			if not is_instance_valid(key):
				return "null"
			var obj: Object = key
			return obj.get_class()
		_:
			return var_to_str(key)


static func _on_stack(container: Variant, stack: Array) -> bool:
	for item: Variant in stack:
		if is_same(item, container):
			return true
	return false


static func _encode_object(value: Variant) -> Variant:
	if not is_instance_valid(value):
		return null
	var obj: Object = value
	if obj is Resource:
		var res: Resource = obj
		var path: String = res.resource_path
		# Built-in resources live inside another file: "res://a.tscn::Box_1".
		if path.is_empty() or path.contains("::"):
			return {"$resource": null, "class": res.get_class()}
		return {"$resource": path, "class": res.get_class()}
	if obj is Node:
		var node: Node = obj
		return {"$node": node_path_text(node), "class": node.get_class()}
	return {"$object": obj.get_class()}


## Path of node relative to the edited scene root when it is part of the
## edited scene ("." for the root itself), its absolute path when it is
## elsewhere in the tree, and null when it is not in the tree.
static func node_path_text(node: Node) -> Variant:
	if not node.is_inside_tree():
		return null
	var root: Node = _edited_scene_root()
	if root != null and (node == root or root.is_ancestor_of(node)):
		return str(root.get_path_to(node))
	return str(node.get_path())


static func _edited_scene_root() -> Node:
	# A game started from the editor runs the editor binary, where the
	# EditorInterface singleton exists but has no edited scene to give.
	if not Engine.is_editor_hint() or not Engine.has_singleton("EditorInterface"):
		return null
	var editor: Object = Engine.get_singleton("EditorInterface")
	var root: Variant = editor.call("get_edited_scene_root")
	if root is Node:
		var node: Node = root
		return node
	return null
