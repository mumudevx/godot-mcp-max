@tool
extends RefCounted
## Reads and validates request parameters.
##
## The MCP server validates every tool input against its schema, but the
## plugin is reachable by any authenticated client, so handlers check again.
## Each reader returns the value, or an Errors.McpError the handler returns
## as is. A missing key or JSON null means "use the default".

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")


static func optional_int(params: Dictionary, key: String, default: int, min_value: int, max_value: int) -> Variant:
	var raw: Variant = params.get(key)
	if raw == null:
		return default
	var value: int = 0
	if raw is int:
		value = raw
	elif raw is float:
		var f: float = raw
		if not is_finite(f) or f != floorf(f) or absf(f) > float(9007199254740991):
			return Errors.invalid_params("%s must be an integer." % key)
		value = int(f)
	else:
		return Errors.invalid_params("%s must be an integer." % key)
	if value < min_value or value > max_value:
		return Errors.invalid_params(
			"%s must be between %d and %d; got %d." % [key, min_value, max_value, value],
			"Use a value from %d to %d." % [min_value, max_value]
		)
	return value


static func optional_bool(params: Dictionary, key: String, default: bool) -> Variant:
	var raw: Variant = params.get(key)
	if raw == null:
		return default
	if raw is bool:
		return raw
	return Errors.invalid_params("%s must be true or false." % key)


static func optional_string(params: Dictionary, key: String, default: String) -> Variant:
	var raw: Variant = params.get(key)
	if raw == null:
		return default
	if raw is String:
		return raw
	return Errors.invalid_params("%s must be a string." % key)


static func required_string(params: Dictionary, key: String) -> Variant:
	var raw: Variant = params.get(key)
	if raw is String:
		var text: String = raw
		if not text.is_empty():
			return text
	return Errors.invalid_params("%s is required and must be a non-empty string." % key)


static func optional_enum(params: Dictionary, key: String, default: String, allowed: PackedStringArray) -> Variant:
	var raw: Variant = params.get(key)
	if raw == null:
		return default
	if raw is String:
		var text: String = raw
		if allowed.has(text):
			return text
	return Errors.invalid_params(
		"%s must be one of: %s." % [key, ", ".join(allowed)], "", {"allowed": Array(allowed)}
	)


## An array of strings. Returns default when the key is missing or null.
static func optional_string_array(params: Dictionary, key: String, default: PackedStringArray, max_items: int = 1000) -> Variant:
	var raw: Variant = params.get(key)
	if raw == null:
		return default
	if not raw is Array:
		return Errors.invalid_params("%s must be an array of strings." % key)
	var arr: Array = raw
	if arr.size() > max_items:
		return Errors.invalid_params("%s may hold at most %d items." % [key, max_items])
	var out: PackedStringArray = PackedStringArray()
	for item: Variant in arr:
		if not item is String:
			return Errors.invalid_params("%s must be an array of strings." % key)
		var text: String = item
		out.append(text)
	return out
