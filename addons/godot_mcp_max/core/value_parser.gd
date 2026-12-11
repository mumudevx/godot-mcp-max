@tool
extends RefCounted
## Input side of the value encoding: turns a JSON value into a typed Godot
## value for a known target type (docs/wiki/Values.md).
##
## The parser is driven by the target: the caller passes the expected
## Variant.Type and, when it has them, the property hint and hint string of a
## property-info dictionary. Untyped targets (TYPE_NIL, a Variant slot) keep
## JSON values as they are, apart from constructor strings and the "$" forms.
##
## Safety: the parser never calls str_to_var(), bytes_to_var(), Expression or
## anything else that can run code. Constructor strings ("Vector2(1, 2)") are
## read by the small tokenizer below, which accepts a type name from a fixed
## list and a flat list of numbers, nothing else. The only objects it ever
## returns are resources loaded from project files the caller named (Object
## targets and "$resource"), and new resources made with the "$new" form:
## an instantiable Resource class (an engine class or a project class_name
## extending Resource), whose properties are set one by one through this
## parser, at most MAX_NEW_DEPTH levels deep.
##
## Result: {"ok": true, "value": <typed value>} or {"ok": false, "message":
## <text naming the path, the expected type, what was received and one
## accepted example>, "expected": <type name>, "path": <path>,
## "suggestions"?: [...]}.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const Paths := preload("res://addons/godot_mcp_max/core/paths.gd")
const PropertyAccess := preload("res://addons/godot_mcp_max/core/property_access.gd")

## Containers nested deeper than this are refused.
const MAX_DEPTH: int = 64
## Strings longer than this are never read as constructors or colours.
const MAX_CONSTRUCTOR_LENGTH: int = 4096
## Largest integer a JSON number carries exactly (2^53 - 1). Written as an
## int literal: the GDScript tokenizer reads the float literal
## 9007199254740991.0 one unit low.
const MAX_SAFE_INTEGER: float = 9007199254740991
const INT32_MIN: int = -2147483648
const INT32_MAX: int = 2147483647
const INT64_MAX_DIGITS: String = "9223372036854775807"
const INT64_MIN_DIGITS: String = "9223372036854775808"
## Characters of a received value quoted in an error message.
const MAX_QUOTED: int = 60

## Constructor names the tokenizer accepts, with their component counts.
## Color takes 3 or 4; the others exactly the number given.
const CONSTRUCTOR_ARITY: Dictionary[String, int] = {
	"Vector2": 2, "Vector2i": 2, "Vector3": 3, "Vector3i": 3, "Vector4": 4, "Vector4i": 4,
	"Rect2": 4, "Rect2i": 4, "Color": 4, "Quaternion": 4, "Plane": 4, "AABB": 6,
	"Basis": 9, "Transform2D": 6, "Transform3D": 12, "Projection": 16,
}
const CONSTRUCTOR_TYPES: Dictionary[String, int] = {
	"Vector2": TYPE_VECTOR2, "Vector2i": TYPE_VECTOR2I, "Vector3": TYPE_VECTOR3, "Vector3i": TYPE_VECTOR3I,
	"Vector4": TYPE_VECTOR4, "Vector4i": TYPE_VECTOR4I, "Rect2": TYPE_RECT2, "Rect2i": TYPE_RECT2I,
	"Color": TYPE_COLOR, "Quaternion": TYPE_QUATERNION, "Plane": TYPE_PLANE, "AABB": TYPE_AABB,
	"Basis": TYPE_BASIS, "Transform2D": TYPE_TRANSFORM2D, "Transform3D": TYPE_TRANSFORM3D,
	"Projection": TYPE_PROJECTION,
}
## Vector types read from objects, with their keys in order.
const VECTOR_KEYS: Dictionary[int, PackedStringArray] = {
	TYPE_VECTOR2: ["x", "y"], TYPE_VECTOR2I: ["x", "y"],
	TYPE_VECTOR3: ["x", "y", "z"], TYPE_VECTOR3I: ["x", "y", "z"],
	TYPE_VECTOR4: ["x", "y", "z", "w"], TYPE_VECTOR4I: ["x", "y", "z", "w"],
}
## Math types whose components must be integers.
const INTEGER_COMPONENTS: Array[int] = [TYPE_VECTOR2I, TYPE_VECTOR3I, TYPE_VECTOR4I, TYPE_RECT2I]
## Element type of each packed array type.
const PACKED_ELEMENT: Dictionary[int, int] = {
	TYPE_PACKED_BYTE_ARRAY: TYPE_INT, TYPE_PACKED_INT32_ARRAY: TYPE_INT, TYPE_PACKED_INT64_ARRAY: TYPE_INT,
	TYPE_PACKED_FLOAT32_ARRAY: TYPE_FLOAT, TYPE_PACKED_FLOAT64_ARRAY: TYPE_FLOAT,
	TYPE_PACKED_STRING_ARRAY: TYPE_STRING, TYPE_PACKED_VECTOR2_ARRAY: TYPE_VECTOR2,
	TYPE_PACKED_VECTOR3_ARRAY: TYPE_VECTOR3, TYPE_PACKED_COLOR_ARRAY: TYPE_COLOR,
	TYPE_PACKED_VECTOR4_ARRAY: TYPE_VECTOR4,
}
## How deeply {"$new": ...} values may be nested in each other.
const MAX_NEW_DEPTH: int = 4
## Properties a {"$new": ...} value may not set.
const NEW_MANAGED_PROPERTIES: PackedStringArray = ["resource_path", "resource_scene_unique_id", "script"]
## Output-only forms of the encoding that cannot be used as input.
const OUTPUT_ONLY_KEYS: PackedStringArray = ["$node", "$object", "$callable", "$signal", "$rid", "$bytes", "$truncated"]

## One accepted example per target type, as JSON text.
const EXAMPLES: Dictionary[int, String] = {
	TYPE_BOOL: "true", TYPE_INT: "3", TYPE_FLOAT: "1.5", TYPE_STRING: "\"text\"",
	TYPE_STRING_NAME: "\"name\"", TYPE_NODE_PATH: "\"Player/Sprite2D\"",
	TYPE_VECTOR2: "\"Vector2(1, 2)\" or [1, 2]", TYPE_VECTOR2I: "\"Vector2i(1, 2)\" or [1, 2]",
	TYPE_VECTOR3: "\"Vector3(1, 2, 3)\" or [1, 2, 3]", TYPE_VECTOR3I: "\"Vector3i(1, 2, 3)\" or [1, 2, 3]",
	TYPE_VECTOR4: "\"Vector4(1, 2, 3, 4)\" or [1, 2, 3, 4]", TYPE_VECTOR4I: "\"Vector4i(1, 2, 3, 4)\" or [1, 2, 3, 4]",
	TYPE_RECT2: "\"Rect2(0, 0, 10, 20)\" or [0, 0, 10, 20]", TYPE_RECT2I: "\"Rect2i(0, 0, 10, 20)\" or [0, 0, 10, 20]",
	TYPE_COLOR: "\"#ff8000\", \"Color(1, 0.5, 0, 1)\" or \"red\"",
	TYPE_QUATERNION: "\"Quaternion(0, 0, 0, 1)\"", TYPE_PLANE: "\"Plane(0, 1, 0, 0)\"",
	TYPE_AABB: "\"AABB(0, 0, 0, 1, 1, 1)\"", TYPE_BASIS: "\"Basis(1, 0, 0, 0, 1, 0, 0, 0, 1)\"",
	TYPE_TRANSFORM2D: "\"Transform2D(1, 0, 0, 1, 0, 0)\"",
	TYPE_TRANSFORM3D: "\"Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0)\"",
	TYPE_PROJECTION: "\"Projection(1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1)\"",
	TYPE_ARRAY: "[1, 2, 3]", TYPE_DICTIONARY: "{\"key\": 1}",
	TYPE_PACKED_BYTE_ARRAY: "[0, 255] or {\"$base64\": \"AP8=\"}", TYPE_PACKED_INT32_ARRAY: "[1, 2]",
	TYPE_PACKED_INT64_ARRAY: "[1, 2]", TYPE_PACKED_FLOAT32_ARRAY: "[0.5, 1]", TYPE_PACKED_FLOAT64_ARRAY: "[0.5, 1]",
	TYPE_PACKED_STRING_ARRAY: "[\"a\", \"b\"]", TYPE_PACKED_VECTOR2_ARRAY: "[[1, 2], \"Vector2(3, 4)\"]",
	TYPE_PACKED_VECTOR3_ARRAY: "[[1, 2, 3]]", TYPE_PACKED_COLOR_ARRAY: "[\"#ff0000\", [0, 1, 0]]",
	TYPE_PACKED_VECTOR4_ARRAY: "[[1, 2, 3, 4]]",
	TYPE_OBJECT: "\"res://materials/red.tres\", {\"$new\": \"BoxMesh\", \"properties\": {\"size\": [1, 2, 1]}} or null",
}

static var _number_re: RegEx = _compile("^[+-]?(?:[0-9]+\\.?[0-9]*|\\.[0-9]+)(?:[eE][+-]?[0-9]+)?$")
static var _integer_re: RegEx = _compile("^([+-]?)([0-9]+)$")
static var _constructor_re: RegEx = _compile("^\\s*([A-Za-z][A-Za-z0-9]*)\\s*\\(([^()]*)\\)\\s*$")
static var _constructor_start_re: RegEx = _compile("^\\s*([A-Za-z][A-Za-z0-9]*)\\s*\\(")
static var _hex_re: RegEx = _compile("^(#?)([0-9a-fA-F]+)$")
static var _color_name_re: RegEx = _compile("^[A-Za-z][A-Za-z0-9_ ]*$")
static var _base64_re: RegEx = _compile("^[A-Za-z0-9+/]*={0,2}$")
static var _element_hint_re: RegEx = _compile("^([0-9]+)(?:/([0-9]+))?:(.*)$")
## How many {"$new": ...} values the parser is inside right now.
static var _new_level: int = 0


static func _compile(pattern: String) -> RegEx:
	var re: RegEx = RegEx.new()
	re.compile(pattern)
	return re


# --- public entry points ---------------------------------------------------


## Parses value for a target of the given Variant.Type. hint and hint_string
## are the property hint and hint string, when known. path names the value in
## error messages, for example "value" or "value[2].x".
static func parse(value: Variant, type: int, hint: int = PROPERTY_HINT_NONE, hint_string: String = "", path: String = "value") -> Dictionary:
	return _parse(value, type, hint, hint_string, "", path, 0)


## Parses value for a property described by a property-info dictionary
## ({"type", "hint", "hint_string", "class_name", ...}).
static func parse_property(value: Variant, property: Dictionary, path: String = "value") -> Dictionary:
	var type: int = property.get("type", TYPE_NIL)
	var hint: int = property.get("hint", PROPERTY_HINT_NONE)
	var hint_string: String = str(property.get("hint_string", ""))
	var class_text: String = str(property.get("class_name", ""))
	return _parse(value, type, hint, hint_string, class_text, path, 0)


## The invalid_params error a tool returns for a failed parse. what names the
## target in the message, for example "the setting display/window/size/mode".
static func to_error(result: Dictionary, what: String) -> Errors.McpError:
	var expected: String = str(result.get("expected", ""))
	var message: String = str(result.get("message", "Invalid value."))
	var data: Dictionary = {"path": result.get("path", "value"), "expected": expected}
	if result.has("suggestions"):
		data["suggestions"] = result["suggestions"]
	return Errors.invalid_params(
		"The value for %s is not a valid %s." % [what, expected],
		message,
		data
	)


## Godot's name of a type, as used in messages ("Vector2i", "Variant" for
## TYPE_NIL).
static func type_label(type: int) -> String:
	if type == TYPE_NIL:
		return "Variant"
	return type_string(type)


## The Variant.Type for a type name ("int", "Vector2i", "PackedStringArray";
## "Variant", "Nil" or "" for untyped), or -1 when unknown.
static func type_from_name(name: String) -> int:
	if name.is_empty() or name == "Variant" or name == "Nil" or name == "null":
		return TYPE_NIL
	for t: int in TYPE_MAX:
		if type_string(t) == name:
			return t
	return -1


# --- dispatcher ------------------------------------------------------------


static func _parse(value: Variant, type: int, hint: int, hint_string: String, class_text: String, path: String, depth: int) -> Dictionary:
	if depth > MAX_DEPTH:
		return _fail(path, type_label(type), value, "Values may be nested at most %d levels deep." % MAX_DEPTH)
	match type:
		TYPE_NIL:
			return _parse_untyped(value, path, depth)
		TYPE_BOOL:
			return _parse_bool(value, path)
		TYPE_INT:
			return _parse_int(value, hint, hint_string, path)
		TYPE_FLOAT:
			return _parse_float(value, path)
		TYPE_STRING, TYPE_STRING_NAME, TYPE_NODE_PATH:
			return _parse_string(value, type, hint, hint_string, path)
		TYPE_VECTOR2, TYPE_VECTOR2I, TYPE_VECTOR3, TYPE_VECTOR3I, TYPE_VECTOR4, TYPE_VECTOR4I:
			return _parse_vector(value, type, path)
		TYPE_COLOR:
			return _parse_color(value, path)
		TYPE_RECT2, TYPE_RECT2I, TYPE_QUATERNION, TYPE_PLANE, TYPE_AABB, TYPE_BASIS, \
		TYPE_TRANSFORM2D, TYPE_TRANSFORM3D, TYPE_PROJECTION:
			return _parse_math(value, type, path, depth)
		TYPE_ARRAY:
			return _parse_array(value, hint, hint_string, path, depth)
		TYPE_DICTIONARY:
			return _parse_dictionary(value, hint, hint_string, path, depth)
		TYPE_OBJECT:
			return _parse_object(value, hint, hint_string, class_text, path)
		_:
			if PACKED_ELEMENT.has(type):
				return _parse_packed(value, type, path, depth)
			return {
				"ok": false,
				"message": "%s: values of type %s cannot be set from JSON." % [path, type_label(type)],
				"expected": type_label(type),
				"path": path,
			}


# --- scalars ---------------------------------------------------------------


static func _parse_bool(value: Variant, path: String) -> Dictionary:
	if value is bool:
		return _ok(value)
	if value is String:
		var text: String = value
		var lowered: String = text.strip_edges().to_lower()
		if lowered == "true":
			return _ok(true)
		if lowered == "false":
			return _ok(false)
	var detail: String = "Numbers are not booleans." if value is float or value is int else ""
	return _fail(path, "bool", value, detail)


static func _parse_int(value: Variant, hint: int, hint_string: String, path: String) -> Dictionary:
	if hint == PROPERTY_HINT_ENUM and not hint_string.is_empty():
		return _parse_enum_int(value, hint_string, path)
	if hint == PROPERTY_HINT_FLAGS and not hint_string.is_empty():
		return _parse_flags(value, hint_string, path)
	return _plain_int(value, path, "int")


## An integer from an integral JSON number or a string of digits.
static func _plain_int(value: Variant, path: String, expected: String, example: String = "") -> Dictionary:
	if value is int:
		return _ok(value)
	if value is float:
		var f: float = value
		if not is_finite(f) or f != floorf(f):
			return _fail(path, expected, value, "The number must be a whole number.", example)
		if absf(f) > MAX_SAFE_INTEGER:
			return _fail(path, expected, value, "Integers beyond 2^53 lose precision in JSON; pass them as a string such as \"9007199254740993\".", example)
		return _ok(int(f))
	if value is String:
		var text: String = value
		var parsed: Variant = _int_from_text(text.strip_edges())
		if parsed is int:
			return _ok(parsed)
		return _fail(path, expected, value, str(parsed), example)
	if value is bool:
		return _fail(path, expected, value, "Booleans are not integers.", example)
	return _fail(path, expected, value, "", example)


## int for a string of decimal digits with an optional sign, otherwise the
## reason as a String. Never calls to_int() on a value that would overflow.
static func _int_from_text(text: String) -> Variant:
	var m: RegExMatch = _integer_re.search(text)
	if m == null:
		return "The string is not a whole number."
	var negative: bool = m.get_string(1) == "-"
	var digits: String = m.get_string(2).lstrip("0")
	if digits.is_empty():
		return 0
	var limit: String = INT64_MIN_DIGITS if negative else INT64_MAX_DIGITS
	if digits.length() > limit.length() or (digits.length() == limit.length() and digits > limit):
		return "The number does not fit in a 64-bit integer."
	return text.to_int()


static func _parse_float(value: Variant, path: String) -> Dictionary:
	if value is float:
		var f: float = value
		if not is_finite(f):
			return _fail(path, "float", value, "Pass non-finite numbers as the strings \"inf\", \"-inf\" or \"nan\".")
		return _ok(f)
	if value is int:
		var i: int = value
		return _ok(float(i))
	if value is String:
		var text: String = value
		var parsed: Variant = _float_from_text(text.strip_edges())
		if parsed is float:
			return _ok(parsed)
		return _fail(path, "float", value, "The string is not a number.")
	if value is bool:
		return _fail(path, "float", value, "Booleans are not numbers.")
	return _fail(path, "float", value)


## float for a decimal number, "inf", "+inf", "-inf", "inf_neg" or "nan"
## (case-insensitive), otherwise null.
static func _float_from_text(text: String) -> Variant:
	var lowered: String = text.to_lower()
	match lowered:
		"inf", "+inf":
			return INF
		"-inf", "inf_neg":
			return -INF
		"nan", "+nan", "-nan":
			return NAN
	if _number_re.search(text) == null:
		return null
	return text.to_float()


static func _parse_string(value: Variant, type: int, hint: int, hint_string: String, path: String) -> Dictionary:
	if not value is String:
		var detail: String = ""
		if value is float or value is int or value is bool:
			detail = "Numbers and booleans are not converted to text; send a JSON string."
		return _fail(path, type_label(type), value, detail)
	var text: String = value
	if hint == PROPERTY_HINT_ENUM and not hint_string.is_empty():
		var options: PackedStringArray = _enum_options(hint_string)
		var wanted: String = _normalize_name(text)
		var found: String = ""
		for option: String in options:
			if _normalize_name(option) == wanted:
				found = option
				break
		if found.is_empty():
			return _fail(path, "%s (one of: %s)" % [type_label(type), ", ".join(options)], value,
				"", "\"%s\"" % (options[0] if not options.is_empty() else ""))
		text = found
	match type:
		TYPE_STRING_NAME:
			return _ok(StringName(text))
		TYPE_NODE_PATH:
			return _ok(NodePath(text))
	return _ok(text)


# --- enums and flags -------------------------------------------------------


## Option names of an enum hint string ("A,B:5,C" -> ["A", "B", "C"]).
static func _enum_options(hint_string: String) -> PackedStringArray:
	var out: PackedStringArray = PackedStringArray()
	for item: String in hint_string.split(","):
		var colon: int = item.rfind(":")
		var name: String = item.substr(0, colon) if colon >= 0 and item.substr(colon + 1).strip_edges().is_valid_int() else item
		out.append(name.strip_edges())
	return out


## [name, value] pairs of an int enum hint string. Values count up from the
## last explicit one, as the inspector does.
static func _enum_pairs(hint_string: String) -> Array:
	var out: Array = []
	var current: int = 0
	for item: String in hint_string.split(","):
		var name: String = item
		var colon: int = item.rfind(":")
		if colon >= 0 and item.substr(colon + 1).strip_edges().is_valid_int():
			name = item.substr(0, colon)
			current = item.substr(colon + 1).strip_edges().to_int()
		out.append([name.strip_edges(), current])
		current += 1
	return out


## [name, value] pairs of a flags hint string: bit i unless an explicit value
## is given.
static func _flag_pairs(hint_string: String) -> Array:
	var out: Array = []
	var items: PackedStringArray = hint_string.split(",")
	for i: int in items.size():
		var item: String = items[i]
		var name: String = item
		var bit: int = 1 << i
		var colon: int = item.rfind(":")
		if colon >= 0 and item.substr(colon + 1).strip_edges().is_valid_int():
			name = item.substr(0, colon)
			bit = item.substr(colon + 1).strip_edges().to_int()
		out.append([name.strip_edges(), bit])
	return out


## Lower case, with spaces and hyphens read as underscores, so "Canvas Items",
## "canvas_items" and "CANVAS-ITEMS" are the same name.
static func _normalize_name(text: String) -> String:
	return text.strip_edges().to_lower().replace(" ", "_").replace("-", "_")


static func _pair_names(pairs: Array) -> PackedStringArray:
	var out: PackedStringArray = PackedStringArray()
	for pair: Array in pairs:
		var name: String = pair[0]
		var v: int = pair[1]
		out.append("%s (%d)" % [name, v])
	return out


static func _parse_enum_int(value: Variant, hint_string: String, path: String) -> Dictionary:
	var pairs: Array = _enum_pairs(hint_string)
	var names: PackedStringArray = _pair_names(pairs)
	var expected: String = "int (enum: %s)" % ", ".join(names)
	var first_name: String = ""
	if not pairs.is_empty():
		var first: Array = pairs[0]
		first_name = first[0]
	var example: String = "\"%s\"" % first_name
	if value is String:
		var text: String = value
		var wanted: String = _normalize_name(text)
		for pair: Array in pairs:
			var name: String = pair[0]
			if _normalize_name(name) == wanted:
				return _ok(pair[1])
		var as_int: Variant = _int_from_text(text.strip_edges())
		if not as_int is int:
			return _fail(path, expected, value, "Use one of the names or its number.", example)
		value = as_int
	var number: Dictionary = _plain_int(value, path, expected, example)
	if not number["ok"]:
		return number
	var n: int = number["value"]
	for pair: Array in pairs:
		var v: int = pair[1]
		if v == n:
			return _ok(n)
	return _fail(path, expected, value, "%d is not one of the enum values." % n, example)


static func _parse_flags(value: Variant, hint_string: String, path: String) -> Dictionary:
	var pairs: Array = _flag_pairs(hint_string)
	var names: PackedStringArray = _pair_names(pairs)
	var expected: String = "int (flags: %s)" % ", ".join(names)
	var mask: int = 0
	for pair: Array in pairs:
		var bit: int = pair[1]
		mask |= bit
	var first_name: String = ""
	if not pairs.is_empty():
		var first: Array = pairs[0]
		first_name = first[0]
	var example: String = "[\"%s\"] or 0" % first_name
	if value is Array:
		var items: Array = value
		var out: int = 0
		for i: int in items.size():
			var item: Variant = items[i]
			if not item is String:
				return _fail("%s[%d]" % [path, i], "flag name (one of: %s)" % ", ".join(names), item, "", "\"%s\"" % first_name)
			var text: String = item
			var wanted: String = _normalize_name(text)
			var matched: bool = false
			for pair: Array in pairs:
				var name: String = pair[0]
				if _normalize_name(name) == wanted:
					var bit: int = pair[1]
					out |= bit
					matched = true
					break
			if not matched:
				return _fail("%s[%d]" % [path, i], "flag name (one of: %s)" % ", ".join(names), item, "", "\"%s\"" % first_name)
		return _ok(out)
	var number: Dictionary = _plain_int(value, path, expected, example)
	if not number["ok"]:
		return number
	var n: int = number["value"]
	if n < 0 or (n & ~mask) != 0:
		return _fail(path, expected, value, "%d sets bits that are not among the flags." % n, example)
	return _ok(n)


# --- constructor strings ---------------------------------------------------


## Reads "TypeName(n, n, ...)". Returns {"ok": true, "name", "args":
## PackedFloat64Array} or {"ok": false, "reason"}. Only names in
## CONSTRUCTOR_ARITY and plain numbers are accepted.
static func _read_constructor(text: String) -> Dictionary:
	if text.length() > MAX_CONSTRUCTOR_LENGTH:
		return {"ok": false, "reason": "The string is too long to be a constructor (%d characters at most)." % MAX_CONSTRUCTOR_LENGTH}
	var m: RegExMatch = _constructor_re.search(text)
	if m == null:
		return {"ok": false, "reason": "Constructor strings look like TypeName(1, 2): a type name and plain numbers, without nested calls or names."}
	var name: String = m.get_string(1)
	if not CONSTRUCTOR_ARITY.has(name):
		return {"ok": false, "reason": "%s is not a type that can be written as a constructor string." % name, "name": name}
	var body: String = m.get_string(2).strip_edges()
	var args: PackedFloat64Array = PackedFloat64Array()
	if not body.is_empty():
		var parts: PackedStringArray = body.split(",")
		for i: int in parts.size():
			var part: String = parts[i].strip_edges()
			var number: Variant = _float_from_text(part)
			if number == null:
				return {"ok": false, "reason": "Argument %d of %s is \"%s\", which is not a number." % [i + 1, name, _clip(part)], "name": name}
			var f: float = number
			args.append(f)
	return {"ok": true, "name": name, "args": args}


## True when text starts like a constructor of a known type ("Vector2(").
static func _looks_like_constructor(text: String) -> bool:
	if text.length() > MAX_CONSTRUCTOR_LENGTH:
		return false
	var m: RegExMatch = _constructor_start_re.search(text)
	return m != null and CONSTRUCTOR_ARITY.has(m.get_string(1))


## Parses a constructor string for type. Returns the result dictionary.
static func _constructor_for(text: String, type: int, path: String) -> Dictionary:
	var read: Dictionary = _read_constructor(text)
	var label: String = type_label(type)
	if not read["ok"]:
		return _fail(path, label, text, str(read["reason"]))
	var name: String = read["name"]
	if CONSTRUCTOR_TYPES[name] != type:
		return _fail(path, label, text, "The string constructs a %s, not a %s." % [name, label])
	var args: PackedFloat64Array = read["args"]
	return _from_components(args, type, path, text, "%s takes %s numbers" % [label, _arity_text(type)])


static func _arity_text(type: int) -> String:
	if type == TYPE_COLOR:
		return "3 or 4"
	return str(CONSTRUCTOR_ARITY[type_label(type)])


## Builds a math value from its flat components in var_to_str order, after
## checking the count and, for integer types, that each is a whole int32.
static func _from_components(c: PackedFloat64Array, type: int, path: String, received: Variant, count_message: String) -> Dictionary:
	var label: String = type_label(type)
	var want: int = CONSTRUCTOR_ARITY[label]
	var count_ok: bool = c.size() == want or (type == TYPE_COLOR and c.size() == 3)
	if not count_ok:
		return _fail(path, label, received, "%s; got %d." % [count_message, c.size()])
	if INTEGER_COMPONENTS.has(type):
		for i: int in c.size():
			var f: float = c[i]
			if not is_finite(f) or f != floorf(f):
				return _fail(path, label, received, "%s needs whole numbers; component %d is %s." % [label, i + 1, _number_text(f)])
			if f < INT32_MIN or f > INT32_MAX:
				return _fail(path, label, received, "Component %d of %s does not fit in a 32-bit integer." % [i + 1, label])
	return _ok(_build(type, c))


static func _build(type: int, c: PackedFloat64Array) -> Variant:
	match type:
		TYPE_VECTOR2:
			return Vector2(c[0], c[1])
		TYPE_VECTOR2I:
			return Vector2i(int(c[0]), int(c[1]))
		TYPE_VECTOR3:
			return Vector3(c[0], c[1], c[2])
		TYPE_VECTOR3I:
			return Vector3i(int(c[0]), int(c[1]), int(c[2]))
		TYPE_VECTOR4:
			return Vector4(c[0], c[1], c[2], c[3])
		TYPE_VECTOR4I:
			return Vector4i(int(c[0]), int(c[1]), int(c[2]), int(c[3]))
		TYPE_RECT2:
			return Rect2(c[0], c[1], c[2], c[3])
		TYPE_RECT2I:
			return Rect2i(int(c[0]), int(c[1]), int(c[2]), int(c[3]))
		TYPE_COLOR:
			return Color(c[0], c[1], c[2], c[3] if c.size() == 4 else 1.0)
		TYPE_QUATERNION:
			return Quaternion(c[0], c[1], c[2], c[3])
		TYPE_PLANE:
			return Plane(c[0], c[1], c[2], c[3])
		TYPE_AABB:
			return AABB(Vector3(c[0], c[1], c[2]), Vector3(c[3], c[4], c[5]))
		TYPE_BASIS:
			return _basis_from_rows(c, 0)
		TYPE_TRANSFORM2D:
			return Transform2D(Vector2(c[0], c[1]), Vector2(c[2], c[3]), Vector2(c[4], c[5]))
		TYPE_TRANSFORM3D:
			return Transform3D(_basis_from_rows(c, 0), Vector3(c[9], c[10], c[11]))
		TYPE_PROJECTION:
			return Projection(
				Vector4(c[0], c[1], c[2], c[3]), Vector4(c[4], c[5], c[6], c[7]),
				Vector4(c[8], c[9], c[10], c[11]), Vector4(c[12], c[13], c[14], c[15])
			)
	return null


## var_to_str writes a Basis row by row; the constructor takes columns.
static func _basis_from_rows(c: PackedFloat64Array, offset: int) -> Basis:
	return Basis(
		Vector3(c[offset + 0], c[offset + 3], c[offset + 6]),
		Vector3(c[offset + 1], c[offset + 4], c[offset + 7]),
		Vector3(c[offset + 2], c[offset + 5], c[offset + 8])
	)


## Components of a JSON array of numbers (or numeric strings); a failed
## result names the index.
static func _components_from_array(items: Array, path: String) -> Dictionary:
	var out: PackedFloat64Array = PackedFloat64Array()
	for i: int in items.size():
		var r: Dictionary = _parse_float(items[i], "%s[%d]" % [path, i])
		if not r["ok"]:
			return r
		var f: float = r["value"]
		out.append(f)
	return {"ok": true, "value": out}


# --- vectors, colours and other math types ---------------------------------


static func _parse_vector(value: Variant, type: int, path: String) -> Dictionary:
	var label: String = type_label(type)
	if value is String:
		var text: String = value
		return _constructor_for(text, type, path)
	if value is Array:
		var items: Array = value
		var comps: Dictionary = _components_from_array(items, path)
		if not comps["ok"]:
			comps["expected"] = label
			return comps
		var c: PackedFloat64Array = comps["value"]
		return _from_components(c, type, path, value, "%s takes %s numbers" % [label, _arity_text(type)])
	if value is Dictionary:
		var dict: Dictionary = value
		var keys: PackedStringArray = VECTOR_KEYS[type]
		var keyed: Dictionary = _components_from_keys(dict, keys, PackedStringArray(), path, label)
		if not keyed["ok"]:
			return keyed
		var c2: PackedFloat64Array = keyed["value"]
		return _from_components(c2, type, path, value, "%s takes %s numbers" % [label, _arity_text(type)])
	return _fail(path, label, value)


## Components from an object with the given keys (optional ones may be
## left out); unknown keys are refused.
static func _components_from_keys(dict: Dictionary, keys: PackedStringArray, optional: PackedStringArray, path: String, label: String) -> Dictionary:
	for key: Variant in dict:
		var key_text: String = str(key)
		if not keys.has(key_text):
			return _fail(path, label, dict, "Unknown key \"%s\"; the keys are %s." % [_clip(key_text), ", ".join(keys)])
	var out: PackedFloat64Array = PackedFloat64Array()
	for key: String in keys:
		if not dict.has(key):
			if optional.has(key):
				continue
			return _fail(path, label, dict, "The key \"%s\" is missing; the keys are %s." % [key, ", ".join(keys)])
		var r: Dictionary = _parse_float(dict[key], "%s.%s" % [path, key])
		if not r["ok"]:
			return r
		var f: float = r["value"]
		out.append(f)
	return {"ok": true, "value": out}


static func _parse_color(value: Variant, path: String) -> Dictionary:
	if value is String:
		var text: String = value
		var stripped: String = text.strip_edges()
		if _looks_like_constructor(stripped) or stripped.contains("("):
			return _constructor_for(stripped, TYPE_COLOR, path)
		var hex: Variant = _hex_color(stripped)
		if hex is Color:
			return _ok(hex)
		if hex is String:
			return _fail(path, "Color", value, str(hex))
		var named: Variant = _named_color(stripped)
		if named is Color:
			return _ok(named)
		return _fail(path, "Color", value, "It is not a hex colour, a constructor string or a Godot colour name.")
	if value is Array:
		var items: Array = value
		var comps: Dictionary = _components_from_array(items, path)
		if not comps["ok"]:
			comps["expected"] = "Color"
			return comps
		var c: PackedFloat64Array = comps["value"]
		return _from_components(c, TYPE_COLOR, path, value, "Color takes 3 or 4 numbers")
	if value is Dictionary:
		var dict: Dictionary = value
		var keyed: Dictionary = _components_from_keys(dict, ["r", "g", "b", "a"], ["a"], path, "Color")
		if not keyed["ok"]:
			return keyed
		var c2: PackedFloat64Array = keyed["value"]
		return _from_components(c2, TYPE_COLOR, path, value, "Color takes 3 or 4 numbers")
	return _fail(path, "Color", value)


## Color for "#rgb", "#rgba", "#rrggbb", "#rrggbbaa" (the "#" optional for 6
## and 8 digits); a String reason when it is hex but malformed; null when it
## is not hex at all.
static func _hex_color(text: String) -> Variant:
	var m: RegExMatch = _hex_re.search(text)
	if m == null:
		return null
	var has_hash: bool = not m.get_string(1).is_empty()
	var digits: String = m.get_string(2)
	match digits.length():
		3, 4:
			# No Godot colour name is made of hex digits only.
			if not has_hash:
				return "Hex colours with 3 or 4 digits need a leading #, for example \"#%s\"." % digits
		6, 8:
			pass
		_:
			if has_hash:
				return "Hex colours have 3, 4, 6 or 8 digits; got %d." % digits.length()
			return null
	return Color.html(digits)


## Color for a Godot colour name ("red", "cornflower_blue", "Cornflower
## Blue"), case-insensitive; null when there is no such name.
static func _named_color(text: String) -> Variant:
	if _color_name_re.search(text) == null:
		return null
	# Color.from_string() would also read hex digits; those were handled.
	if _hex_re.search(text) != null:
		return null
	var a: Color = Color.from_string(text, Color(0, 0, 0, 0))
	var b: Color = Color.from_string(text, Color(1, 1, 1, 0.5))
	if a != b:
		return null
	return a


static func _parse_math(value: Variant, type: int, path: String, depth: int) -> Dictionary:
	var label: String = type_label(type)
	if value is String:
		var text: String = value
		return _constructor_for(text, type, path)
	if value is Array:
		var items: Array = value
		var comps: Dictionary = _components_from_array(items, path)
		if not comps["ok"]:
			comps["expected"] = label
			return comps
		var c: PackedFloat64Array = comps["value"]
		return _from_components(c, type, path, value, "%s takes %s numbers as a flat array" % [label, _arity_text(type)])
	if value is Dictionary:
		var dict: Dictionary = value
		match type:
			TYPE_RECT2, TYPE_RECT2I, TYPE_AABB:
				var part_type: int = TYPE_VECTOR2
				if type == TYPE_RECT2I:
					part_type = TYPE_VECTOR2I
				elif type == TYPE_AABB:
					part_type = TYPE_VECTOR3
				var parts: Dictionary = _object_parts(dict, ["position", "size"], [part_type, part_type], path, label, depth)
				if not parts["ok"]:
					return parts
				var values: Array = parts["value"]
				match type:
					TYPE_RECT2:
						var p: Vector2 = values[0]
						var s: Vector2 = values[1]
						return _ok(Rect2(p, s))
					TYPE_RECT2I:
						var pi: Vector2i = values[0]
						var si: Vector2i = values[1]
						return _ok(Rect2i(pi, si))
					_:
						var p3: Vector3 = values[0]
						var s3: Vector3 = values[1]
						return _ok(AABB(p3, s3))
			TYPE_TRANSFORM3D:
				var tparts: Dictionary = _object_parts(dict, ["basis", "origin"], [TYPE_BASIS, TYPE_VECTOR3], path, label, depth)
				if not tparts["ok"]:
					return tparts
				var tvalues: Array = tparts["value"]
				var basis: Basis = tvalues[0]
				var origin: Vector3 = tvalues[1]
				return _ok(Transform3D(basis, origin))
	return _fail(path, label, value, "Send the constructor string or a flat array of %s numbers." % _arity_text(type))


## Parses named parts of an object, each with its own type; every key is
## required and no other key is allowed.
static func _object_parts(dict: Dictionary, keys: PackedStringArray, types: Array[int], path: String, label: String, depth: int) -> Dictionary:
	for key: Variant in dict:
		var key_text: String = str(key)
		if not keys.has(key_text):
			return _fail(path, label, dict, "Unknown key \"%s\"; the keys are %s." % [_clip(key_text), ", ".join(keys)])
	var out: Array = []
	for i: int in keys.size():
		var key: String = keys[i]
		if not dict.has(key):
			return _fail(path, label, dict, "The key \"%s\" is missing; the keys are %s." % [key, ", ".join(keys)])
		var r: Dictionary = _parse(dict[key], types[i], PROPERTY_HINT_NONE, "", "", "%s.%s" % [path, key], depth + 1)
		if not r["ok"]:
			return r
		out.append(r["value"])
	return {"ok": true, "value": out}


# --- containers ------------------------------------------------------------


## Element type of a typed container, decoded from a hint string such as
## "int", "Texture2D", "24/17:Texture2D" or "2/2:A,B".
## Returns {"type", "hint", "hint_string", "class_name"} or {"error"}.
static func _element_info(text: String) -> Dictionary:
	var spec: String = text.strip_edges()
	if spec.is_empty():
		return {"type": TYPE_NIL, "hint": PROPERTY_HINT_NONE, "hint_string": "", "class_name": ""}
	var m: RegExMatch = _element_hint_re.search(spec)
	if m != null:
		var t: int = m.get_string(1).to_int()
		var h: int = m.get_string(2).to_int() if not m.get_string(2).is_empty() else PROPERTY_HINT_NONE
		var hs: String = m.get_string(3)
		if t < 0 or t >= TYPE_MAX:
			return {"error": "Unknown element type %d." % t}
		var cls: String = hs if t == TYPE_OBJECT else ""
		return {"type": t, "hint": h, "hint_string": hs, "class_name": cls}
	var builtin: int = type_from_name(spec)
	if builtin >= 0:
		return {"type": builtin, "hint": PROPERTY_HINT_NONE, "hint_string": "", "class_name": ""}
	if ClassDB.class_exists(spec):
		var hint: int = PROPERTY_HINT_RESOURCE_TYPE if ClassDB.is_parent_class(spec, "Resource") else PROPERTY_HINT_NONE
		return {"type": TYPE_OBJECT, "hint": hint, "hint_string": spec, "class_name": spec}
	return {"error": "Unknown element type \"%s\"." % _clip(spec)}


static func _parse_array(value: Variant, hint: int, hint_string: String, path: String, depth: int) -> Dictionary:
	if not value is Array:
		return _fail(path, "Array", value)
	var items: Array = value
	var element: Dictionary = {"type": TYPE_NIL, "hint": PROPERTY_HINT_NONE, "hint_string": "", "class_name": ""}
	# Typed arrays: PROPERTY_HINT_ARRAY_TYPE ("int"), or for exported script
	# variables PROPERTY_HINT_TYPE_STRING ("2:", "24/17:Texture2D"), as a
	# running game reports them (Godot 4.7.2).
	if hint == PROPERTY_HINT_ARRAY_TYPE or (hint == PROPERTY_HINT_TYPE_STRING and not hint_string.is_empty()):
		element = _element_info(hint_string)
		if element.has("error"):
			return _fail(path, "Array", value, str(element["error"]))
	var et: int = element["type"]
	var eh: int = element["hint"]
	var ehs: String = element["hint_string"]
	var ecls: String = element["class_name"]
	var out: Array = []
	out.resize(items.size())
	for i: int in items.size():
		var r: Dictionary = _parse(items[i], et, eh, ehs, ecls, "%s[%d]" % [path, i], depth + 1)
		if not r["ok"]:
			return r
		out[i] = r["value"]
	if et == TYPE_NIL:
		return _ok(out)
	var native: StringName = &""
	if et == TYPE_OBJECT:
		native = StringName(ecls) if ClassDB.class_exists(ecls) else &"Object"
	return _ok(Array(out, et, native, null))


static func _parse_dictionary(value: Variant, hint: int, hint_string: String, path: String, depth: int) -> Dictionary:
	if not value is Dictionary:
		return _fail(path, "Dictionary", value)
	var dict: Dictionary = value
	var key_info: Dictionary = {"type": TYPE_NIL, "hint": PROPERTY_HINT_NONE, "hint_string": "", "class_name": ""}
	var value_info: Dictionary = key_info.duplicate()
	if hint == PROPERTY_HINT_DICTIONARY_TYPE:
		var halves: PackedStringArray = hint_string.split(";")
		if halves.size() != 2:
			return _fail(path, "Dictionary", value, "The dictionary type \"%s\" is not \"KeyType;ValueType\"." % _clip(hint_string))
		key_info = _element_info(halves[0])
		value_info = _element_info(halves[1])
		for info: Dictionary in [key_info, value_info]:
			if info.has("error"):
				return _fail(path, "Dictionary", value, str(info["error"]))
	var kt: int = key_info["type"]
	var kh: int = key_info["hint"]
	var khs: String = key_info["hint_string"]
	var kcls: String = key_info["class_name"]
	var vt: int = value_info["type"]
	var vh: int = value_info["hint"]
	var vhs: String = value_info["hint_string"]
	var vcls: String = value_info["class_name"]
	var out: Dictionary = {}
	for key: Variant in dict:
		var key_text: String = str(key)
		var key_path: String = "%s[%s]" % [path, JSON.stringify(_clip(key_text))]
		var parsed_key: Variant = key_text
		if kt != TYPE_NIL:
			var kr: Dictionary = _parse(key_text, kt, kh, khs, kcls, key_path + " (key)", depth + 1)
			if not kr["ok"]:
				return kr
			parsed_key = kr["value"]
		var vr: Dictionary = _parse(dict[key], vt, vh, vhs, vcls, key_path, depth + 1)
		if not vr["ok"]:
			return vr
		out[parsed_key] = vr["value"]
	if kt == TYPE_NIL and vt == TYPE_NIL:
		return _ok(out)
	var key_native: StringName = &""
	var value_native: StringName = &""
	if kt == TYPE_OBJECT:
		key_native = StringName(kcls) if ClassDB.class_exists(kcls) else &"Object"
	if vt == TYPE_OBJECT:
		value_native = StringName(vcls) if ClassDB.class_exists(vcls) else &"Object"
	return _ok(Dictionary(out, kt, key_native, null, vt, value_native, null))


static func _parse_packed(value: Variant, type: int, path: String, depth: int) -> Dictionary:
	var label: String = type_label(type)
	if type == TYPE_PACKED_BYTE_ARRAY and value is Dictionary:
		return _parse_base64(value, path)
	if not value is Array:
		return _fail(path, label, value)
	var items: Array = value
	var element: int = PACKED_ELEMENT[type]
	var parsed: Array = []
	parsed.resize(items.size())
	for i: int in items.size():
		var item_path: String = "%s[%d]" % [path, i]
		var r: Dictionary = _parse(items[i], element, PROPERTY_HINT_NONE, "", "", item_path, depth + 1)
		if not r["ok"]:
			return r
		if type == TYPE_PACKED_BYTE_ARRAY or type == TYPE_PACKED_INT32_ARRAY:
			var n: int = r["value"]
			var low: int = 0 if type == TYPE_PACKED_BYTE_ARRAY else INT32_MIN
			var high: int = 255 if type == TYPE_PACKED_BYTE_ARRAY else INT32_MAX
			if n < low or n > high:
				return _fail(item_path, "int from %d to %d" % [low, high], items[i], "", str(high))
		parsed[i] = r["value"]
	match type:
		TYPE_PACKED_BYTE_ARRAY:
			return _ok(PackedByteArray(parsed))
		TYPE_PACKED_INT32_ARRAY:
			return _ok(PackedInt32Array(parsed))
		TYPE_PACKED_INT64_ARRAY:
			return _ok(PackedInt64Array(parsed))
		TYPE_PACKED_FLOAT32_ARRAY:
			return _ok(PackedFloat32Array(parsed))
		TYPE_PACKED_FLOAT64_ARRAY:
			return _ok(PackedFloat64Array(parsed))
		TYPE_PACKED_STRING_ARRAY:
			return _ok(PackedStringArray(parsed))
		TYPE_PACKED_VECTOR2_ARRAY:
			return _ok(PackedVector2Array(parsed))
		TYPE_PACKED_VECTOR3_ARRAY:
			return _ok(PackedVector3Array(parsed))
		TYPE_PACKED_COLOR_ARRAY:
			return _ok(PackedColorArray(parsed))
		_:
			return _ok(PackedVector4Array(parsed))


static func _parse_base64(value: Variant, path: String) -> Dictionary:
	var dict: Dictionary = value
	if dict.size() != 1 or not dict.has("$base64") or not dict["$base64"] is String:
		return _fail(path, "PackedByteArray", value, "Bytes are an array of numbers from 0 to 255, or {\"$base64\": \"...\"}.")
	var text: String = dict["$base64"]
	var compact: String = text.strip_edges()
	if compact.length() % 4 != 0 or _base64_re.search(compact) == null:
		return _fail(path + ".$base64", "base64 text", text, "Base64 uses A-Z, a-z, 0-9, + and /, padded with = to a multiple of 4 characters.", "\"AP8=\"")
	if compact.is_empty():
		return _ok(PackedByteArray())
	return _ok(Marshalls.base64_to_raw(compact))


# --- untyped targets -------------------------------------------------------


static func _parse_untyped(value: Variant, path: String, depth: int) -> Dictionary:
	match typeof(value):
		TYPE_NIL, TYPE_BOOL, TYPE_INT:
			return _ok(value)
		TYPE_FLOAT:
			var f: float = value
			# JSON does not tell 3 from 3.0; whole numbers become int.
			if is_finite(f) and f == floorf(f) and absf(f) <= MAX_SAFE_INTEGER:
				return _ok(int(f))
			return _ok(f)
		TYPE_STRING:
			var text: String = value
			if text.length() <= MAX_CONSTRUCTOR_LENGTH:
				var stripped: String = text.strip_edges()
				if _looks_like_constructor(stripped):
					var read: Dictionary = _read_constructor(stripped)
					if not read["ok"]:
						return _fail(path, "Variant", value,
							str(read["reason"]) + " To store the text as it is, send {\"$string\": \"...\"}.",
							"\"Vector2(1, 2)\" or {\"$string\": \"Vector2(1, 2)\"}")
					var name: String = read["name"]
					return _constructor_for(stripped, CONSTRUCTOR_TYPES[name], path)
				if stripped.begins_with("#"):
					var hex: Variant = _hex_color(stripped)
					if hex is Color:
						return _ok(hex)
			return _ok(text)
		TYPE_ARRAY:
			return _parse_array(value, PROPERTY_HINT_NONE, "", path, depth)
		TYPE_DICTIONARY:
			var dict: Dictionary = value
			if dict.size() == 1 and dict.has("$string"):
				if dict["$string"] is String:
					return _ok(dict["$string"])
				return _fail(path + ".$string", "String", dict["$string"])
			if dict.has("$resource") or dict.has("$new"):
				return _parse_object(value, PROPERTY_HINT_NONE, "", "", path)
			if dict.size() == 1 and dict.has("$base64"):
				return _parse_base64(value, path)
			for key: Variant in dict:
				var key_text: String = str(key)
				if OUTPUT_ONLY_KEYS.has(key_text):
					return _fail(path, "Variant", value,
						"{\"%s\": ...} is an output form of the value encoding and cannot be used as input." % key_text)
			return _parse_dictionary(value, PROPERTY_HINT_NONE, "", path, depth)
	return _fail(path, "Variant", value)


# --- resources -------------------------------------------------------------


static func _parse_object(value: Variant, hint: int, hint_string: String, class_text: String, path: String) -> Dictionary:
	var classes: PackedStringArray = PackedStringArray()
	if hint == PROPERTY_HINT_RESOURCE_TYPE and not hint_string.is_empty():
		for c: String in hint_string.split(","):
			if not c.strip_edges().is_empty():
				classes.append(c.strip_edges())
	elif not class_text.is_empty():
		classes.append(class_text)
	var label: String = "Object (%s)" % " or ".join(classes) if not classes.is_empty() else "Object (a resource)"
	for c: String in classes:
		if ClassDB.class_exists(c) and not ClassDB.is_parent_class(c, "Resource"):
			return _fail(path, label, value, "Only resources can be set from JSON; %s is not a Resource class." % c, "null")
	if value == null:
		return _ok(null)
	var source: String = ""
	var wanted_class: String = ""
	if value is String:
		source = value
	elif value is Dictionary:
		var dict: Dictionary = value
		if dict.has("$new"):
			return _parse_new(dict, classes, label, path)
		for key: Variant in dict:
			var key_text: String = str(key)
			if key_text != "$resource" and key_text != "class":
				return _fail(path, label, value, "Resources are a res:// or uid:// path, {\"$resource\": \"res://...\"}, {\"$new\": \"Class\", \"properties\": {...}} or null.")
		if not dict.has("$resource") or not dict["$resource"] is String:
			return _fail(path, label, value, "Resources are a res:// or uid:// path, {\"$resource\": \"res://...\"} or null. Resources without a file cannot be referenced.")
		source = dict["$resource"]
		if dict.has("class"):
			if not dict["class"] is String:
				return _fail(path + ".class", "String", dict["class"])
			wanted_class = dict["class"]
	else:
		return _fail(path, label, value, "Reference a resource file by path, or create a resource with {\"$new\": \"Class\", \"properties\": {...}}.")
	var resolved: Variant = _resource_path(source)
	if resolved is Dictionary:
		var reason: Dictionary = resolved
		return _fail(path, label, value, str(reason["reason"]))
	var res_path: String = resolved
	var loaded: Resource = ResourceLoader.load(res_path)
	if loaded == null:
		return _fail(path, label, value, "%s could not be loaded as a resource." % res_path)
	if not wanted_class.is_empty() and not loaded.is_class(wanted_class):
		return _fail(path, label, value, "%s is a %s, not a %s." % [res_path, loaded.get_class(), wanted_class])
	if not classes.is_empty():
		var fits: bool = false
		for c: String in classes:
			if loaded.is_class(c) or _script_class_matches(loaded, c):
				fits = true
				break
		if not fits:
			return _fail(path, label, value, "%s is a %s, which is not a %s." % [res_path, loaded.get_class(), " or ".join(classes)])
	return _ok(loaded)


# --- new resources ({"$new": ...}) -------------------------------------------


## Creates a resource from {"$new": "<class>", "properties": {...}}. classes
## are the classes the target accepts (empty: any resource). The class is
## checked first, then the resource is made and each property is parsed for
## its own type and set, in the order given (so a property that adds others,
## such as Curve.point_count, can come before them). Nothing outside the new
## resource is touched; a failure returns before the resource is used.
static func _parse_new(dict: Dictionary, classes: PackedStringArray, label: String, path: String) -> Dictionary:
	for key: Variant in dict:
		var key_text: String = str(key)
		if key_text != "$new" and key_text != "properties":
			return _fail(path, label, dict, "A new resource is {\"$new\": \"Class\", \"properties\": {...}}; %s is not allowed there." % JSON.stringify(_clip(key_text, 30)), _new_example(classes))
	var class_value: Variant = dict["$new"]
	if not class_value is String or str(class_value).strip_edges().is_empty():
		return _fail(path + ".$new", "a Resource class name", class_value, "", _new_example(classes))
	var properties_value: Variant = dict.get("properties", {})
	if properties_value == null:
		properties_value = {}
	if not properties_value is Dictionary:
		return _fail(path + ".properties", "an object of property name to value", properties_value, "", _new_example(classes))
	if _new_level >= MAX_NEW_DEPTH:
		return _fail(path, label, dict, "New resources may be nested at most %d levels deep." % MAX_NEW_DEPTH)
	var class_text: String = str(class_value).strip_edges()
	var resolved: Dictionary = _new_class(class_text)
	if resolved.has("error"):
		var candidates: Array = _suggest_new_classes(class_text, classes)
		var reason: String = str(resolved["error"])
		if not candidates.is_empty():
			reason += " Did you mean %s?" % ", ".join(PackedStringArray(candidates))
		var unknown: Dictionary = _fail(path + ".$new", label, class_value, reason)
		if not candidates.is_empty():
			unknown["suggestions"] = candidates
		return unknown
	var native: String = resolved["native"]
	if not classes.is_empty() and not _new_class_fits(class_text, native, classes):
		var fitting: Array = _fitting_new_classes(classes)
		var wrong_reason: String = "A %s is not a %s." % [class_text, " or ".join(classes)]
		if not fitting.is_empty():
			wrong_reason += " Classes that fit: %s." % ", ".join(PackedStringArray(fitting))
		var wrong: Dictionary = _fail(path + ".$new", label, class_value, wrong_reason)
		if not fitting.is_empty():
			wrong["suggestions"] = fitting
		return wrong
	var created: Object = ClassDB.instantiate(native)
	if not created is Resource:
		return _fail(path + ".$new", label, class_value, "A %s could not be created." % class_text)
	var resource: Resource = created
	var script: Variant = resolved["script"]
	if script is Script:
		resource.set_script(script)
	var properties: Dictionary = properties_value
	_new_level += 1
	var result: Dictionary = _set_new_properties(resource, properties, path + ".properties")
	_new_level -= 1
	if not result["ok"]:
		return result
	return _ok(resource)


static func _set_new_properties(resource: Resource, properties: Dictionary, path: String) -> Dictionary:
	for key: Variant in properties:
		var name: String = str(key)
		var key_path: String = "%s.%s" % [path, name]
		var infos: Dictionary = {}
		for info: Dictionary in resource.get_property_list():
			var structure: int = info["usage"]
			if (structure & (PROPERTY_USAGE_CATEGORY | PROPERTY_USAGE_GROUP | PROPERTY_USAGE_SUBGROUP)) == 0 and not infos.has(str(info["name"])):
				infos[str(info["name"])] = info
		if NEW_MANAGED_PROPERTIES.has(name):
			return _fail(key_path, "a property of %s" % resource.get_class(), properties[key], "%s cannot be set on a new resource." % name)
		if not infos.has(name):
			var names: Array = []
			for candidate: String in infos:
				var candidate_info: Dictionary = infos[candidate]
				var candidate_usage: int = candidate_info["usage"]
				if (candidate_usage & (PROPERTY_USAGE_EDITOR | PROPERTY_USAGE_STORAGE)) != 0 and not NEW_MANAGED_PROPERTIES.has(candidate):
					names.append(candidate)
			var unknown: Dictionary = {
				"ok": false,
				"message": "%s: %s has no property %s." % [key_path, resource.get_class(), name],
				"expected": "a property of %s" % resource.get_class(),
				"path": key_path,
			}
			var suggestions: Array = PropertyAccess.suggest(name, names)
			if not suggestions.is_empty():
				unknown["message"] = str(unknown["message"]) + " Did you mean %s?" % ", ".join(PackedStringArray(suggestions))
				unknown["suggestions"] = suggestions
			return unknown
		var info: Dictionary = infos[name]
		var usage: int = info["usage"]
		if (usage & PROPERTY_USAGE_READ_ONLY) != 0 or (usage & (PROPERTY_USAGE_EDITOR | PROPERTY_USAGE_STORAGE)) == 0:
			return _fail(key_path, "a property of %s" % resource.get_class(), properties[key], "%s cannot be set: it is read-only or not an editable property." % name)
		var type: int = info.get("type", TYPE_NIL)
		var hint: int = info.get("hint", PROPERTY_HINT_NONE)
		var hint_string: String = str(info.get("hint_string", ""))
		var class_name_text: String = str(info.get("class_name", ""))
		var parsed: Dictionary = _parse(properties[key], type, hint, hint_string, class_name_text, key_path, 0)
		if not parsed["ok"]:
			return parsed
		resource.set(name, parsed["value"])
	return _ok(resource)


## {"native", "script"} for a class a new resource can be made of, or
## {"error"}.
static func _new_class(class_text: String) -> Dictionary:
	if ClassDB.class_exists(class_text):
		if class_text != "Resource" and not ClassDB.is_parent_class(class_text, "Resource"):
			return {"error": "%s is not a Resource class; only resources can be created in a value." % class_text}
		if not ClassDB.can_instantiate(class_text):
			return {"error": "%s is abstract and cannot be created." % class_text}
		if ClassDB.class_get_api_type(class_text) != ClassDB.API_CORE:
			return {"error": "%s is an editor class and cannot be created in a value." % class_text}
		return {"native": class_text, "script": null}
	for entry: Dictionary in ProjectSettings.get_global_class_list():
		if str(entry.get("class", "")) != class_text:
			continue
		var script: Script = ResourceLoader.load(str(entry.get("path", ""))) as Script
		if script == null:
			return {"error": "The script of the class %s could not be loaded." % class_text}
		var native: String = str(script.get_instance_base_type())
		if native != "Resource" and not ClassDB.is_parent_class(native, "Resource"):
			return {"error": "%s extends %s, which is not a Resource class." % [class_text, native]}
		if not ClassDB.can_instantiate(native):
			return {"error": "%s extends the abstract class %s." % [class_text, native]}
		return {"native": native, "script": script}
	return {"error": "There is no Resource class named %s." % class_text}


## True when a class (engine or script) is one of classes or inherits one.
static func _new_class_fits(class_text: String, native: String, classes: PackedStringArray) -> bool:
	for wanted: String in classes:
		if wanted == class_text or wanted == native or wanted == "Resource":
			return true
		if ClassDB.class_exists(wanted) and ClassDB.is_parent_class(native, wanted):
			return true
		if _global_class_inherits(class_text, wanted, 0):
			return true
	return false


static func _global_class_inherits(class_text: String, wanted: String, depth: int) -> bool:
	if depth > 32:
		return false
	if class_text == wanted:
		return true
	if ClassDB.class_exists(class_text):
		return ClassDB.is_parent_class(class_text, wanted)
	for entry: Dictionary in ProjectSettings.get_global_class_list():
		if str(entry.get("class", "")) == class_text:
			return _global_class_inherits(str(entry.get("base", "")), wanted, depth + 1)
	return false


## Up to five creatable resource classes that fit classes (any resource when
## empty) and look like class_text.
## Up to eight classes that fit, in name order (the start of the list), for
## a class that exists but is of the wrong kind.
static func _fitting_new_classes(classes: PackedStringArray) -> Array:
	var all: Array = _new_candidates(classes)
	all.sort()
	return all.slice(0, 8)


static func _new_candidates(classes: PackedStringArray) -> Array:
	var bases: PackedStringArray = classes if not classes.is_empty() else PackedStringArray(["Resource"])
	var candidates: Array = []
	for base: String in bases:
		if not ClassDB.class_exists(base):
			continue
		var names: PackedStringArray = PackedStringArray([base])
		names.append_array(ClassDB.get_inheriters_from_class(base))
		for name: String in names:
			# Placeholder classes stand in for classes of missing modules; never useful here.
			if ClassDB.can_instantiate(name) and ClassDB.class_get_api_type(name) == ClassDB.API_CORE and not name.begins_with("Placeholder") and not candidates.has(name):
				candidates.append(name)
	for entry: Dictionary in ProjectSettings.get_global_class_list():
		var global_name: String = str(entry.get("class", ""))
		for base: String in bases:
			if _global_class_inherits(global_name, base, 0) and not candidates.has(global_name):
				candidates.append(global_name)
	return candidates


static func _suggest_new_classes(class_text: String, classes: PackedStringArray) -> Array:
	var candidates: Array = _new_candidates(classes)
	if not classes.is_empty() and candidates.size() <= 5:
		candidates.sort()
		return candidates
	var scored: Array = []
	var wanted: String = class_text.to_lower()
	for candidate: String in candidates:
		var score: float = wanted.similarity(candidate.to_lower())
		if candidate.to_lower().contains(wanted) and wanted.length() >= 3:
			score = maxf(score, 0.5)
		if score > 0.2:
			scored.append([score, candidate])
	scored.sort_custom(func(a: Array, b: Array) -> bool:
		var sa: float = a[0]
		var sb: float = b[0]
		return sa > sb if sa != sb else str(a[1]) < str(b[1]))
	var out: Array = []
	for item: Array in scored.slice(0, 5):
		out.append(item[1])
	return out


static func _new_example(classes: PackedStringArray) -> String:
	var class_text: String = "Gradient"
	if not classes.is_empty() and ClassDB.class_exists(classes[0]) and ClassDB.can_instantiate(classes[0]):
		class_text = classes[0]
	return "{\"$new\": \"%s\", \"properties\": {}}" % class_text


## True when resource has a script whose global class (or a base of it) is
## class_text.
static func _script_class_matches(resource: Resource, class_text: String) -> bool:
	var attached: Variant = resource.get_script()
	var script: Script = null
	if attached is Script:
		script = attached
	while script != null:
		if str(script.get_global_name()) == class_text:
			return true
		script = script.get_base_script()
	return false


## The res:// path of an existing file named by a res:// or uid:// string,
## or {"reason": ...}.
static func _resource_path(source: String) -> Variant:
	var text: String = source.strip_edges()
	if text.begins_with("uid://"):
		var id: int = ResourceUID.text_to_id(text)
		if id == ResourceUID.INVALID_ID or not ResourceUID.has_id(id):
			return {"reason": "No file has the UID %s." % _clip(text)}
		text = ResourceUID.get_id_path(id)
	elif not text.begins_with(Paths.ROOT):
		return {"reason": "Resource paths start with res:// or uid://."}
	var normalized: Variant = Paths.normalize(text)
	if normalized is Errors.McpError:
		var err: Errors.McpError = normalized
		return {"reason": err.message}
	var res_path: String = normalized
	if not Paths.file_exists(res_path):
		return {"reason": "There is no file at %s." % res_path}
	if not ResourceLoader.exists(res_path):
		return {"reason": "%s is not a resource Godot can load." % res_path}
	return res_path


# --- results and messages --------------------------------------------------


static func _ok(value: Variant) -> Dictionary:
	return {"ok": true, "value": value}


## A failure naming path, the expected type, what was received and one
## accepted example (the type's default example unless one is given).
static func _fail(path: String, expected: String, received: Variant, detail: String = "", example: String = "") -> Dictionary:
	var example_text: String = example
	if example_text.is_empty():
		# "Object (Texture2D)" and "int (enum: ...)" use their base type's example.
		var t: int = type_from_name(expected.get_slice(" ", 0))
		if EXAMPLES.has(t):
			example_text = EXAMPLES[t]
	var message: String = "%s: expected %s, got %s." % [path, expected, describe(received)]
	if not detail.is_empty():
		message += " " + detail
	if not example_text.is_empty():
		message += " Example: %s" % example_text
	return {"ok": false, "message": message, "expected": expected, "path": path}


## Short description of a JSON value for messages: the string "abc", the
## number 1.5, true, null, an array of 3 items, an object with keys a, b.
static func describe(value: Variant) -> String:
	match typeof(value):
		TYPE_NIL:
			return "null"
		TYPE_BOOL:
			return "true" if value else "false"
		TYPE_INT, TYPE_FLOAT:
			return "the number %s" % _number_text(value)
		TYPE_STRING, TYPE_STRING_NAME:
			return "the string %s" % JSON.stringify(_clip(str(value)))
		TYPE_ARRAY:
			var arr: Array = value
			return "an array of %d item%s" % [arr.size(), "" if arr.size() == 1 else "s"]
		TYPE_DICTIONARY:
			var dict: Dictionary = value
			if dict.is_empty():
				return "an empty object"
			var keys: PackedStringArray = PackedStringArray()
			for key: Variant in dict:
				if keys.size() >= 5:
					keys.append("...")
					break
				keys.append(_clip(str(key), 20))
			return "an object with keys %s" % ", ".join(keys)
	return "a %s" % type_string(typeof(value))


static func _number_text(value: Variant) -> String:
	if value is int:
		return str(value)
	var f: float = value
	if is_nan(f):
		return "nan"
	if is_inf(f):
		return "inf" if f > 0 else "-inf"
	if f == floorf(f) and absf(f) < 1e15:
		return str(int(f))
	return str(f)


static func _clip(text: String, limit: int = MAX_QUOTED) -> String:
	if text.length() <= limit:
		return text
	return text.substr(0, limit) + "..."
