@tool
extends RefCounted
## JSON encoding that always produces valid JSON.
##
## Godot's JSON.stringify() is not safe for strict parsers such as Node's
## JSON.parse: it writes control characters like ESC (U+001B) raw into string
## literals, escapes U+000B as `\v` (not a JSON escape), and writes infinities
## as 1e99999. This encoder writes JSON itself:
## - every character below U+0020 and U+007F is escaped,
## - non-finite floats become null,
## - StringName and NodePath become strings, packed arrays become arrays,
##   dictionary keys become strings, other engine types use var_to_str().
##
## Godot strings cannot hold U+0000 or unpaired surrogates (the engine turns
## both into U+FFFD when a string is built), so neither can reach the output.

const MAX_DEPTH: int = 128

const _SHORT_ESCAPES: Dictionary[int, String] = {
	0x08: "\\b",
	0x09: "\\t",
	0x0a: "\\n",
	0x0c: "\\f",
	0x0d: "\\r",
}

static var _control_chars: RegEx = _compile("[\\x{01}-\\x{1f}\\x{7f}]")


static func _compile(pattern: String) -> RegEx:
	var re: RegEx = RegEx.new()
	re.compile(pattern)
	return re


## Encodes any Variant as JSON text that strict parsers accept.
static func encode(value: Variant) -> String:
	var parts: PackedStringArray = PackedStringArray()
	_write(value, parts, 0)
	return "".join(parts)


## Returns s as a JSON string literal, quotes included.
static func quote(s: String) -> String:
	var out: String = s
	if out.contains("\\"):
		out = out.replace("\\", "\\\\")
	if out.contains("\""):
		out = out.replace("\"", "\\\"")
	if _control_chars.search(out) != null:
		for c: int in range(1, 0x20):
			var ch: String = char(c)
			if out.contains(ch):
				var escaped: String = _SHORT_ESCAPES[c] if _SHORT_ESCAPES.has(c) else "\\u%04x" % c
				out = out.replace(ch, escaped)
		out = out.replace(char(0x7f), "\\u007f")
	return "\"" + out + "\""


## Parses JSON text. Returns {"ok": true, "value": ...} or
## {"ok": false, "message": "...", "line": n} with a 1-based line.
static func decode(text: String) -> Dictionary:
	var parser: JSON = JSON.new()
	var err: Error = parser.parse(text)
	if err != OK:
		return {
			"ok": false,
			"message": parser.get_error_message(),
			"line": parser.get_error_line() + 1,
		}
	return {"ok": true, "value": parser.data}


static func _write(value: Variant, parts: PackedStringArray, depth: int) -> void:
	if depth > MAX_DEPTH:
		parts.append("null")
		return
	match typeof(value):
		TYPE_NIL:
			parts.append("null")
		TYPE_BOOL:
			parts.append("true" if value else "false")
		TYPE_INT:
			parts.append(str(value))
		TYPE_FLOAT:
			var f: float = value
			if is_nan(f) or is_inf(f):
				parts.append("null")
			else:
				# Finite floats: the engine's number formatting is valid JSON.
				parts.append(JSON.stringify(f, "", false, true))
		TYPE_STRING, TYPE_STRING_NAME, TYPE_NODE_PATH:
			parts.append(quote(str(value)))
		TYPE_DICTIONARY:
			var dict: Dictionary = value
			parts.append("{")
			var first: bool = true
			for key: Variant in dict:
				if not first:
					parts.append(",")
				first = false
				parts.append(quote(str(key)))
				parts.append(":")
				_write(dict[key], parts, depth + 1)
			parts.append("}")
		TYPE_ARRAY, TYPE_PACKED_BYTE_ARRAY, TYPE_PACKED_INT32_ARRAY, TYPE_PACKED_INT64_ARRAY, \
		TYPE_PACKED_FLOAT32_ARRAY, TYPE_PACKED_FLOAT64_ARRAY, TYPE_PACKED_STRING_ARRAY, \
		TYPE_PACKED_VECTOR2_ARRAY, TYPE_PACKED_VECTOR3_ARRAY, TYPE_PACKED_COLOR_ARRAY, \
		TYPE_PACKED_VECTOR4_ARRAY:
			parts.append("[")
			var first_item: bool = true
			for item: Variant in value:
				if not first_item:
					parts.append(",")
				first_item = false
				_write(item, parts, depth + 1)
			parts.append("]")
		TYPE_OBJECT:
			if not is_instance_valid(value):
				parts.append("null")
			else:
				parts.append(quote(str(value)))
		_:
			# Math and engine types. A structured value format arrives with the
			# value parser in a later milestone; until then use Godot's text form.
			parts.append(quote(var_to_str(value)))
