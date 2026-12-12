@tool
extends RefCounted
## JSON encoding that always produces valid JSON.
##
## Godot's JSON.stringify() is not safe for strict parsers such as Node's
## JSON.parse: it writes control characters like ESC (U+001B) raw into string
## literals, escapes U+000B as `\v` (not a JSON escape), and writes infinities
## as 1e99999 (Godot 4.7) or inf (Godot 4.5, not JSON at all). This encoder
## writes JSON itself:
## - every character below U+0020 and U+007F is escaped,
## - non-finite floats become null,
## - every other engine type is first converted by variant_codec.gd, the
##   documented value encoding (docs/wiki/Values.md).
##
## Godot 4.7 strings cannot hold U+0000 or unpaired surrogates (the engine
## turns both into U+FFFD when a string is built). Godot 4.5 strings can hold
## U+0000; it is escaped as \u0000 like the other control characters.

const VariantCodec := preload("res://addons/godot_mcp_max/core/variant_codec.gd")

## Nesting limit for whole messages. Tools apply the stricter
## VariantCodec.MAX_DEPTH to the engine values they report.
const MAX_DEPTH: int = 128

const _SHORT_ESCAPES: Dictionary[int, String] = {
	0x08: "\\b",
	0x09: "\\t",
	0x0a: "\\n",
	0x0c: "\\f",
	0x0d: "\\r",
}

static var _control_chars: RegEx = _compile("[\\x{00}-\\x{1f}\\x{7f}]")


static func _compile(pattern: String) -> RegEx:
	var re: RegEx = RegEx.new()
	re.compile(pattern)
	return re


## Encodes any Variant as JSON text that strict parsers accept.
static func encode(value: Variant) -> String:
	var parts: PackedStringArray = PackedStringArray()
	_write(VariantCodec.encode(value, MAX_DEPTH), parts, 0)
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
		if _control_chars.search(out) != null:
			# U+0000, which only Godot 4.5 strings can hold. Not through
			# char(0): later versions log a Unicode error for it.
			var parts: PackedStringArray = PackedStringArray()
			for i: int in out.length():
				parts.append("\\u0000" if out.unicode_at(i) == 0 else out[i])
			out = "".join(parts)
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


## Writes a value that VariantCodec.encode() produced: null, bool, int,
## float, String, Array, or Dictionary with String keys.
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
				# Finite floats: the shortest text that reads back as the same
				# double, valid JSON. Not JSON.stringify: before Godot 4.6 its
				# full precision is fixed-point and writes 1e-300 as 0.0.
				parts.append(String.num_scientific(f))
		TYPE_STRING:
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
		TYPE_ARRAY:
			var arr: Array = value
			parts.append("[")
			var first_item: bool = true
			for item: Variant in arr:
				if not first_item:
					parts.append(",")
				first_item = false
				_write(item, parts, depth + 1)
			parts.append("]")
		_:
			# Unreachable after VariantCodec.encode(); kept so output stays JSON.
			parts.append(quote(var_to_str(value)))
