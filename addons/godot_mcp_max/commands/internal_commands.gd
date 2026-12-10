@tool
extends RefCounted
## Test-support methods. Registered only when the editor runs with
## GODOT_MCP_MAX_TEST=1; otherwise they do not exist (unknown_method).

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const LogBuffer := preload("res://addons/godot_mcp_max/core/log_buffer.gd")

const MAX_SLEEP_SECONDS: float = 600.0

var _log_buffer: LogBuffer = null


func _init(log_buffer: LogBuffer) -> void:
	_log_buffer = log_buffer


func register(router: CommandRouter) -> void:
	router.register("internal.echo", echo)
	router.register("internal.sleep", sleep)
	router.register("internal.fail", fail)
	router.register("internal.get_logs", get_logs)
	router.register("internal.quit", quit_editor)


## Returns {value} unchanged.
func echo(params: Dictionary) -> Variant:
	if not params.has("value"):
		return Errors.invalid_params("internal.echo needs a value.")
	return {"value": params["value"]}


## Waits the given number of seconds, then returns {slept}.
func sleep(params: Dictionary) -> Variant:
	var raw: Variant = params.get("seconds")
	if not (raw is float or raw is int):
		return Errors.invalid_params("internal.sleep needs seconds as a number.")
	var seconds: float = _to_float(raw)
	if seconds < 0.0 or seconds > MAX_SLEEP_SECONDS:
		return Errors.invalid_params("seconds must be between 0 and %d." % int(MAX_SLEEP_SECONDS))
	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	if seconds > 0.0:
		await tree.create_timer(seconds, true, false, true).timeout
	return {"slept": seconds}


## Fails on purpose. mode: "error" returns a structured error, "bad_return"
## returns a non-Dictionary, "script_error" hits a runtime script error.
func fail(params: Dictionary) -> Variant:
	var mode: Variant = params.get("mode")
	match mode:
		"error":
			return Errors.internal("Deliberate failure requested by internal.fail.", "This method exists for tests.")
		"bad_return":
			return 42
		"script_error":
			var empty: Dictionary = {}
			var missing: Object = empty.get("missing")
			# Calling a method on null is a runtime error; the handler stops here.
			missing.call("deliberate_script_error")
			return {"unreachable": true}
		_:
			return Errors.invalid_params(
				"Unknown mode: %s" % str(mode), "Use one of: error, bad_return, script_error."
			)


## Returns log entries with a sequence number greater than since.
func get_logs(params: Dictionary) -> Variant:
	var raw: Variant = params.get("since", 0)
	if not (raw is float or raw is int):
		return Errors.invalid_params("since must be a number.")
	return _log_buffer.get_since(int(_to_float(raw)))


## Asks the editor to quit normally, after this response has been sent. Lets
## tests observe a clean shutdown; operating-system signals end the editor
## without running plugin cleanup.
func quit_editor(_params: Dictionary) -> Variant:
	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	_quit_later.call_deferred(tree)
	return {"quitting": true}


func _quit_later(tree: SceneTree) -> void:
	# Two frames, so the response frame is flushed to the socket first.
	await tree.process_frame
	await tree.process_frame
	tree.quit()


static func _to_float(value: Variant) -> float:
	if value is float:
		var f: float = value
		return f
	if value is int:
		var i: int = value
		return float(i)
	return 0.0
