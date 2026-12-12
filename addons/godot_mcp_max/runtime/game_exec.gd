extends RefCounted
## execute_game_script, game side: compiles and runs a wrapper script the
## editor built (commands/runtime_commands.gd, the same wrapper as
## execute_editor_script) and collects what it printed and the errors it
## caused.
##
## The editor checks the code with its GDScript diagnostics first, so a
## compile error normally never reaches the game. If the game's compiler still
## refuses the code, the game reports {"compile_errors"} and the editor turns
## that into invalid_params.
##
## A runtime error in the code makes the game stop in the debugger (the engine
## does that for every script error while a debugger is attached). The editor
## sees the stop, checks that the code is on the stack, and continues the
## game; the code's function then returns null and the error is reported here
## from the game's log.
##
## The script gets no resource path: the debugger names a pathless script
## "gdscript://<instance id>.gd" in its stack, which the editor does not try
## to open when the game stops there (a res:// path that is not a file makes
## the editor log "File not found" errors as it tries to show the script).
## running_paths() lists those names for the editor's break check.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const VariantCodec := preload("res://addons/godot_mcp_max/core/variant_codec.gd")
const GameLogger := preload("res://addons/godot_mcp_max/runtime/game_logger.gd")

const MAX_OUTPUT_LINES: int = 500
const MAX_TIMEOUT_MS: int = 120000

var _logger: GameLogger = null
## Instances whose code timed out but may still run.
var _running: Array[Object] = []
## Debugger names of the scripts whose code is running now.
var _running_paths: PackedStringArray = PackedStringArray()


func _init(logger: GameLogger) -> void:
	_logger = logger


## Returns {"returned", "output", "errors", "warnings", "duration_ms"},
## {"compile_errors": [{line, message}]} (wrapper lines), or a timeout error.
func execute(params: Dictionary) -> Variant:
	var source: Variant = Params.required_string(params, "source")
	if source is Errors.McpError:
		return source
	var offset: Variant = Params.optional_int(params, "offset", 0, 0, 1000)
	if offset is Errors.McpError:
		return offset
	var timeout_ms: Variant = Params.optional_int(params, "timeout_ms", 10000, 1, MAX_TIMEOUT_MS)
	if timeout_ms is Errors.McpError:
		return timeout_ms
	var started: int = Time.get_ticks_msec()
	var script: GDScript = GDScript.new()
	script.source_code = source
	var path_text: String = "gdscript://%d.gd" % script.get_instance_id()
	var before: int = _logger.latest()
	var err: Error = script.reload()
	if err != OK:
		var errors: Array = []
		for entry: Dictionary in _logger.since(before):
			if entry["kind"] != "error":
				continue
			var message: String = str(entry["text"])
			for prefix: String in ["Parse Error: ", "Compile Error: "]:
				message = message.trim_prefix(prefix)
			errors.append({"line": entry.get("line", 0), "message": message})
		if errors.is_empty():
			errors.append({"line": Params.whole(offset) + 1, "message": "The code failed to compile in the game (%s)." % error_string(err)})
		return {"compile_errors": errors}

	var instance: Object = script.new()
	var main_loop: SceneTree = Engine.get_main_loop() as SceneTree
	instance.set("scene", main_loop.current_scene)
	instance.set("tree", main_loop)
	var since: int = _logger.latest()
	_running_paths.append(path_text)
	instance.call("__mcp_start")
	var deadline: int = started + Params.whole(timeout_ms)
	while instance.get("__mcp_done") != true and Time.get_ticks_msec() < deadline:
		await main_loop.process_frame
	if instance.get("__mcp_done") == true:
		_running_paths.erase(path_text)
	var collected: Dictionary = _collect(since, path_text, Params.whole(offset))
	var duration: int = Time.get_ticks_msec() - started
	if instance.get("__mcp_done") != true:
		# Not awaited; through the Callable so no version warns about it.
		_keep_until_done.call(instance, path_text)
		return Errors.timeout(
			"The code did not finish within %d ms. It may still be running in the game (an await that has not resumed yet)." % Params.whole(timeout_ms),
			"Raise timeout_ms (up to %d), or make the code finish sooner. Its output so far is in data." % MAX_TIMEOUT_MS,
			{"output": collected["output"], "errors": collected["errors"], "duration_ms": duration}
		)
	return {
		"returned": VariantCodec.encode(instance.get("__mcp_result")),
		"output": collected["output"],
		"errors": collected["errors"],
		"warnings": collected["warnings"],
		"duration_ms": duration,
	}


## Prints since seq as output lines, and the errors and warnings that come
## from the code (its own path, or a stack through it) with lines counted in
## the caller's code.
func _collect(since: int, path: String, offset: int) -> Dictionary:
	var output: Array = []
	var errors: Array = []
	var warnings: Array = []
	for entry: Dictionary in _logger.since(since):
		var kind: String = str(entry["kind"])
		if kind == "message":
			if output.size() < MAX_OUTPUT_LINES:
				output.append(str(entry["text"]))
			continue
		var line: int = _snippet_line(entry, path)
		if line < 0:
			continue
		var item: Dictionary = {"line": maxi(line - offset, 0), "message": str(entry["text"])}
		if kind == "error":
			errors.append(item)
		else:
			warnings.append(item)
	return {"output": output, "errors": errors, "warnings": warnings}


static func _snippet_line(entry: Dictionary, path: String) -> int:
	if str(entry.get("file", "")) == path:
		return Params.whole(entry.get("line", 0))
	var frames: Variant = entry.get("backtrace", [])
	if frames is Array:
		var list: Array = frames
		for frame: Variant in list:
			if frame is Dictionary:
				var f: Dictionary = frame
				if str(f.get("file", "")) == path:
					return Params.whole(f.get("line", 0))
	return -1


func _keep_until_done(instance: Object, path: String) -> void:
	_running.append(instance)
	var main_loop: SceneTree = Engine.get_main_loop() as SceneTree
	while is_instance_valid(instance) and instance.get("__mcp_done") != true:
		await main_loop.process_frame
	_running.erase(instance)
	_running_paths.erase(path)


## The debugger names of the scripts whose code is running.
func running_paths() -> PackedStringArray:
	return _running_paths
