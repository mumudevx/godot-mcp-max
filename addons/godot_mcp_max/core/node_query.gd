@tool
extends RefCounted
## Matching nodes by class, script class, group, name and property values,
## for the batch tools. Works on live nodes of an open scene and on the node
## records of scene files read as text (ProjectIndex.scene_nodes()).
##
## A type is an engine class (subclasses match unless exact) or a global
## script class (class_name; scripts that extend it match unless exact).
## where is {"<property>": value} (equal) or {"<property>": {"op": "eq" |
## "ne" | "gt" | "lt" | "contains" | "is_null" | "not_null", "value"}}.
## In a file, a property that is not stored has the class's default value
## (ClassDB); a script variable that is not stored has a value the text
## does not show, so the node does not match (counted as unknown).

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const ValueParser := preload("res://addons/godot_mcp_max/core/value_parser.gd")
const VariantCodec := preload("res://addons/godot_mcp_max/core/variant_codec.gd")
const PropertyAccess := preload("res://addons/godot_mcp_max/core/property_access.gd")
const NodeRules := preload("res://addons/godot_mcp_max/core/node_rules.gd")
const Paths := preload("res://addons/godot_mcp_max/core/paths.gd")
const SceneText := preload("res://addons/godot_mcp_max/core/scene_text.gd")
const ProjectIndex := preload("res://addons/godot_mcp_max/core/project_index.gd")

const OPS: PackedStringArray = ["eq", "ne", "gt", "lt", "contains", "is_null", "not_null"]
const UNKNOWN: String = "__mcp_max_unknown__"


## Resolves a type name. Returns {"name", "script_class": bool} or an error.
static func resolve_type(type: String, classes: Dictionary, key: String = "type") -> Variant:
	if ClassDB.class_exists(type):
		return {"name": type, "script_class": false}
	if classes.has(type):
		return {"name": type, "script_class": true}
	var suggestions: Array = NodeRules.suggest_classes(type, "Object")
	return Errors.invalid_params(
		"%s %s is not an engine class or a global script class (class_name)." % [key, type],
		("Did you mean %s?" % ", ".join(PackedStringArray(suggestions))) if not suggestions.is_empty() else "Use a class name such as Label or a class_name of the project.",
		{key: type, "suggestions": suggestions}
	)


## Checks a where object. Returns null or an error.
static func check_where(where: Variant, key: String = "where") -> Errors.McpError:
	if where == null:
		return null
	if not where is Dictionary:
		return Errors.invalid_params("%s must be an object of property name to value or to {\"op\", \"value\"}." % key)
	var conditions: Dictionary = where
	if conditions.is_empty():
		return Errors.invalid_params("%s is empty." % key)
	for property: Variant in conditions:
		var condition: Variant = conditions[property]
		if _is_op(condition):
			var spec: Dictionary = condition
			var op: String = str(spec["op"])
			if not OPS.has(op):
				return Errors.invalid_params("%s.%s: op must be one of %s." % [key, str(property), ", ".join(OPS)], "", {"allowed": Array(OPS)})
			if not op in ["is_null", "not_null"] and not spec.has("value"):
				return Errors.invalid_params("%s.%s: op %s needs a value." % [key, str(property), op])
	return null


# --- live nodes ---------------------------------------------------------------------


static func live_type_matches(node: Node, type: Dictionary, exact: bool) -> bool:
	var name: String = type["name"]
	if not type["script_class"]:
		return node.get_class() == name if exact else node.is_class(name)
	var attached: Variant = node.get_script()
	var depth: int = 0
	while attached is Script and depth < 32:
		var script: Script = attached
		if str(script.get_global_name()) == name:
			return true
		if exact:
			return false
		attached = script.get_base_script()
		depth += 1
	return false


## The value of a property of a live node, or UNKNOWN when it has none.
static func live_value(node: Node, property: String) -> Variant:
	var base: String = property.get_slice(":", 0)
	if not _has_property(node, base):
		return UNKNOWN
	if property.contains(":"):
		return node.get_indexed(NodePath(property))
	return node.get(property)


static func _has_property(object: Object, name: String) -> bool:
	if name in object:
		return true
	for info: Dictionary in object.get_property_list():
		if str(info["name"]) == name:
			return true
	return false


## {"ok": bool, "matched": {property: encoded value}} for a live node.
static func live_where(node: Node, where: Variant) -> Dictionary:
	var matched: Dictionary = {}
	if where == null:
		return {"ok": true, "matched": matched}
	var conditions: Dictionary = where
	for property: Variant in conditions:
		var actual: Variant = live_value(node, str(property))
		if actual is String and str(actual) == UNKNOWN:
			return {"ok": false, "matched": matched}
		if not evaluate(actual, conditions[property]):
			return {"ok": false, "matched": matched}
		matched[str(property)] = VariantCodec.encode(actual)
	return {"ok": true, "matched": matched}


# --- file records ---------------------------------------------------------------------


static func record_type_matches(index: ProjectIndex, record: Dictionary, type: Dictionary, exact: bool, classes: Dictionary) -> bool:
	var name: String = type["name"]
	var node_type: String = record["type"]
	if not type["script_class"]:
		if node_type.is_empty():
			return false
		if node_type == name:
			return true
		return not exact and ClassDB.class_exists(node_type) and ClassDB.is_parent_class(node_type, name)
	var script_path: String = record["script"]
	if script_path.is_empty() or script_path.contains("::"):
		return false
	var class_text: String = index.class_of_script(script_path, classes)
	if class_text == name:
		return true
	if exact:
		return false
	for chained: String in index.script_chain(script_path, classes):
		if index.class_of_script(chained, classes) == name:
			return true
	return false


## The value of a property in a file record: the stored value, else the
## class default; UNKNOWN when neither is known. ext and sub references
## come back as {"$ext": id} / {"$sub": id}.
static func record_value(record: Dictionary, property: String) -> Variant:
	var props: Dictionary = record["props"]
	if props.has(property):
		var read: Dictionary = SceneText.read_value(str(props[property]))
		return read["value"] if read["ok"] else UNKNOWN
	var type: String = record["type"]
	if not type.is_empty() and ClassDB.class_exists(type) and class_has_property(type, property):
		return ClassDB.class_get_property_default_value(type, property)
	return UNKNOWN


static var _class_properties: Dictionary = {}


## True when an engine class has a property (cached per class).
static func class_has_property(type: String, property: String) -> bool:
	return class_property(type, property).size() > 0


## The property info of an engine class's property, or {}.
static func class_property(type: String, property: String) -> Dictionary:
	if not _class_properties.has(type):
		var infos: Dictionary = {}
		for info: Dictionary in ClassDB.class_get_property_list(type):
			infos[str(info["name"])] = info
		_class_properties[type] = infos
	var known: Dictionary = _class_properties[type]
	return known.get(property, {})


## {"ok": bool, "unknown": bool, "matched": {property: encoded}}.
static func record_where(record: Dictionary, where: Variant) -> Dictionary:
	var matched: Dictionary = {}
	if where == null:
		return {"ok": true, "unknown": false, "matched": matched}
	var conditions: Dictionary = where
	for property: Variant in conditions:
		var actual: Variant = record_value(record, str(property))
		if actual is String and str(actual) == UNKNOWN:
			return {"ok": false, "unknown": true, "matched": matched}
		if not evaluate(actual, conditions[property]):
			return {"ok": false, "unknown": false, "matched": matched}
		matched[str(property)] = VariantCodec.encode(actual)
	return {"ok": true, "unknown": false, "matched": matched}


# --- comparisons --------------------------------------------------------------------


## True when actual meets condition (a value, or {"op", "value"}).
static func evaluate(actual: Variant, condition: Variant) -> bool:
	var op: String = "eq"
	var expected: Variant = condition
	if _is_op(condition):
		var spec: Dictionary = condition
		op = str(spec["op"])
		expected = spec.get("value")
	match op:
		"is_null":
			return _is_null(actual)
		"not_null":
			return not _is_null(actual)
		"eq":
			return _equal(actual, expected)
		"ne":
			return not _equal(actual, expected)
		"gt", "lt":
			if not (actual is int or actual is float) or not (expected is int or expected is float):
				return false
			var a: float = actual
			var b: float = expected
			return a > b if op == "gt" else a < b
		"contains":
			if actual is String or actual is StringName or actual is NodePath:
				return str(actual).contains(str(expected))
			if actual is Array:
				var list: Array = actual
				for item: Variant in list:
					if _equal(item, expected):
						return true
				return false
			if actual is PackedStringArray:
				var strings: PackedStringArray = actual
				return strings.has(str(expected))
			return false
	return false


static func _is_op(condition: Variant) -> bool:
	if condition is Dictionary:
		var spec: Dictionary = condition
		return spec.has("op")
	return false


static func _is_null(value: Variant) -> bool:
	if value == null:
		return true
	if value is NodePath:
		var path: NodePath = value
		return path.is_empty()
	if value is Object:
		return not is_instance_valid(value)
	return false


static func _equal(actual: Variant, expected: Variant) -> bool:
	if actual == null or expected == null:
		return actual == null and expected == null
	if actual is Dictionary:
		var ref_value: Dictionary = actual
		if ref_value.has("$ext") or ref_value.has("$sub"):
			return false
	var parsed: Dictionary = ValueParser.parse(expected, typeof(actual))
	if not parsed["ok"]:
		return false
	var value: Variant = parsed["value"]
	if actual is float or actual is int:
		var a: float = actual
		var b: float = value
		return is_equal_approx(a, b)
	return PropertyAccess.same_value(actual, value) or actual == value


# --- selectors ------------------------------------------------------------------------


## Checks and prepares a selector {"type"?, "group"?, "name_pattern"?,
## "root"?, "where"?, "exact"?}. Returns {"type": resolved or null, "group",
## "name_re": RegEx or null, "root", "where", "exact"} or an error.
static func prepare_selector(raw: Variant, classes: Dictionary, key: String = "targets") -> Variant:
	if not raw is Dictionary:
		return Errors.invalid_params("%s must be a list of node paths or a selector object." % key)
	var selector: Dictionary = raw
	var known: PackedStringArray = ["type", "group", "name_pattern", "root", "where", "exact"]
	for name: Variant in selector:
		if not known.has(str(name)):
			return Errors.invalid_params("The selector has no key %s." % str(name), "Its keys: %s." % ", ".join(known))
	var out: Dictionary = {"type": null, "group": "", "name_re": null, "root": "", "where": selector.get("where"), "exact": selector.get("exact") == true}
	if selector.get("type") != null:
		var resolved: Variant = resolve_type(str(selector["type"]), classes, "%s.type" % key)
		if resolved is Errors.McpError:
			return resolved
		out["type"] = resolved
	if selector.get("group") != null:
		out["group"] = str(selector["group"])
	if selector.get("name_pattern") != null:
		var re: RegEx = Paths.glob_to_regex(str(selector["name_pattern"]))
		if re == null:
			return Errors.invalid_params("%s.name_pattern is not a valid glob." % key)
		out["name_re"] = re
	if selector.get("root") != null:
		out["root"] = str(selector["root"])
	var bad_where: Errors.McpError = check_where(out["where"], "%s.where" % key)
	if bad_where != null:
		return bad_where
	if out["type"] == null and str(out["group"]).is_empty() and out["name_re"] == null and out["where"] == null:
		return Errors.invalid_params("The selector selects every node; give it a type, group, name_pattern or where.")
	return out


## True when the subtree path is root_path or below it.
static func under(path: String, root_path: String) -> bool:
	if root_path.is_empty() or root_path == ".":
		return true
	return path == root_path or path.begins_with(root_path + "/")
