@tool
extends RefCounted
## Maps method names to handlers and turns their outcome into a response body.
##
## A handler takes the params Dictionary and returns (or awaits, then
## returns) a Dictionary result or an Errors.McpError. Anything else, including
## the null a handler yields when it hits a script error, becomes `internal`.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")

var _handlers: Dictionary[String, Callable] = {}


func register(method: String, handler: Callable) -> void:
	if _handlers.has(method):
		push_error("[godot-mcp-max] Method registered twice: %s" % method)
		return
	_handlers[method] = handler


func has_handler(method: String) -> bool:
	return _handlers.has(method)


func method_names() -> PackedStringArray:
	var names: PackedStringArray = PackedStringArray(_handlers.keys())
	names.sort()
	return names


## Runs the handler for method. Returns {"ok": true, "result": {...}} or
## {"ok": false, "error": {...}}. Never fails to return.
func dispatch(method: String, params: Dictionary) -> Dictionary:
	if not _handlers.has(method):
		return _fail(Errors.unknown_method(
			"Unknown method: %s" % method,
			"Check the method name; the editor plugin and the server may be different versions."
		))
	var handler: Callable = _handlers[method]
	if not handler.is_valid():
		return _fail(Errors.internal("Handler for %s is no longer valid." % method))
	var result: Variant = await handler.call(params)
	if result is Errors.McpError:
		var err: Errors.McpError = result
		return _fail(err)
	if result is Dictionary:
		return {"ok": true, "result": result}
	if result == null:
		return _fail(Errors.internal(
			"The handler for %s failed without a result (most likely a script error)." % method,
			"Read the editor log for the script error."
		))
	return _fail(Errors.internal(
		"The handler for %s returned %s instead of a Dictionary." % [method, type_string(typeof(result))]
	))


func _fail(err: Errors.McpError) -> Dictionary:
	return {"ok": false, "error": err.to_dict()}
