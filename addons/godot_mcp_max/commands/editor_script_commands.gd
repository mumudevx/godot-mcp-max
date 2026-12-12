@tool
extends RefCounted
## execute_editor_script: runs caller-supplied GDScript in the editor process.
##
## The code is the body of a function. It is wrapped into a throwaway @tool
## script (see _wrap()) that is never written to disk:
##
##     @tool
##     extends RefCounted
##     @warning_ignore_start(<every warning the engine knows>)
##     var scene: Node        # the edited scene root, or null
##     var tree: SceneTree    # the editor's SceneTree
##     ...runner...
##     func __mcp_body():
##     	<the code, indented one level>
##
## Every analyzer warning is switched off for the wrapper, so a project that
## turns warnings into errors does not refuse a quick snippet. The script's
## path is set (set_path_cache, nothing is written) to a unique name under
## EXEC_PATH_PREFIX, which is how runtime errors are told apart from other
## log entries and mapped back to the caller's lines.
##
## Compile errors are found by the GDScript diagnostics first (the editor's
## language server, which logs nothing); only code that passes is compiled
## with reload(), inside a log capture. Prints, warnings and errors logged by
## the editor while the code runs are collected from the log buffer by
## sequence number, so output of other work the editor does at the same time
## can appear among them.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const LogBuffer := preload("res://addons/godot_mcp_max/core/log_buffer.gd")
const VariantCodec := preload("res://addons/godot_mcp_max/core/variant_codec.gd")
const GdDiagnostics := preload("res://addons/godot_mcp_max/core/gd_diagnostics.gd")

const DEFAULT_TIMEOUT_MS: int = 10000
const MAX_TIMEOUT_MS: int = 120000
const MAX_CODE_BYTES: int = 1 << 20
const MAX_OUTPUT_LINES: int = 500
const EXEC_PATH_PREFIX: String = "res://.godot/mcp_max/exec/snippet_"
const WARNING_SETTING_PREFIX: String = "debug/gdscript/warnings/"
const BODY_FUNCTION: String = "__mcp_body"

var _log_buffer: LogBuffer = null
var _diagnostics: GdDiagnostics = null
var _counter: int = 0
## Instances whose code timed out but may still be running; kept referenced
## so a later resume finds its instance.
var _running: Array[Object] = []


func _init(log_buffer: LogBuffer, diagnostics: GdDiagnostics) -> void:
	_log_buffer = log_buffer
	_diagnostics = diagnostics


func register(router: CommandRouter) -> void:
	router.register("execute_editor_script", execute_editor_script)


## Returns {"returned", "output", "errors", "warnings", "duration_ms"}.
func execute_editor_script(params: Dictionary) -> Variant:
	var code_param: Variant = params.get("code")
	if not code_param is String:
		return Errors.invalid_params("code is required: the body of a GDScript function, as a string.")
	var code: String = code_param
	if code.strip_edges().is_empty():
		return Errors.invalid_params("code is empty: pass the body of a GDScript function.")
	if code.to_utf8_buffer().size() > MAX_CODE_BYTES:
		return Errors.invalid_params("code is larger than %d bytes." % MAX_CODE_BYTES)
	var timeout_param: Variant = Params.optional_int(params, "timeout_ms", DEFAULT_TIMEOUT_MS, 1, MAX_TIMEOUT_MS)
	if timeout_param is Errors.McpError:
		return timeout_param
	var timeout_ms: int = timeout_param
	var started: int = Time.get_ticks_msec()

	_counter += 1
	var path: String = "%s%d_%d.gd" % [EXEC_PATH_PREFIX, Time.get_ticks_usec(), _counter]
	var wrapped: Dictionary = _wrap(code)
	var source: String = wrapped["source"]
	var offset: int = wrapped["offset"]
	var line_count: int = wrapped["line_count"]
	var indent: int = wrapped["indent"]

	var diagnosis: Dictionary = await _diagnostics.diagnose(path, source)
	if diagnosis.get("valid") == false:
		var diagnosed: Array = diagnosis.get("errors", [])
		return _compile_error(diagnosed, offset, line_count, indent)

	var script: GDScript = GDScript.new()
	script.source_code = source
	script.set_path_cache(path)
	_log_buffer.begin_capture()
	var err: Error = script.reload()
	var captured: Array[Dictionary] = _log_buffer.end_capture()
	if err != OK:
		var errors: Array = []
		for entry: Dictionary in captured:
			if entry.get("kind") == "error":
				var message: String = str(entry.get("text", ""))
				for prefix: String in ["Parse Error: ", "Compile Error: "]:
					message = message.trim_prefix(prefix)
				errors.append({"line": entry.get("line", 0), "message": message})
		if errors.is_empty():
			errors.append({"line": offset + 1, "message": "The code failed to compile (%s)." % error_string(err)})
		return _compile_error(errors, offset, line_count, indent)

	var instance: Object = script.new()
	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	instance.set("scene", EditorInterface.get_edited_scene_root())
	instance.set("tree", tree)
	var since: int = _log_buffer.get_since(1 << 62, true)["latest"]
	# Not awaited: the runner finishes on its own; this call polls its flag so
	# it can give up after the timeout.
	instance.call("__mcp_start")
	var deadline: int = started + timeout_ms
	while instance.get("__mcp_done") != true and Time.get_ticks_msec() < deadline:
		await tree.process_frame
	var collected: Dictionary = _collect(since, path, offset)
	var duration: int = Time.get_ticks_msec() - started
	if instance.get("__mcp_done") != true:
		# Not awaited; through the Callable so no version warns about it.
		_keep_until_done.call(instance)
		return Errors.timeout(
			"The code did not finish within %d ms. It may still be running in the editor (an await that has not resumed yet)." % timeout_ms,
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


## Builds the wrapper script. Returns {"source", "offset" (lines before the
## caller's first line), "line_count" (the caller's line count), "indent"
## (characters added in front of each line)}. Code indented with spaces is
## indented with four more spaces, other code with a tab, so the wrapper
## never mixes the two.
static func _wrap(code: String) -> Dictionary:
	var lines: PackedStringArray = code.replace("\r\n", "\n").replace("\r", "\n").split("\n")
	var indent: String = "\t"
	for line: String in lines:
		if line.begins_with(" "):
			indent = "    "
			break
		if line.begins_with("\t"):
			break
	var header: PackedStringArray = PackedStringArray([
		"@tool",
		"extends RefCounted",
	])
	var warnings: PackedStringArray = warning_names()
	if not warnings.is_empty():
		var quoted: PackedStringArray = PackedStringArray()
		for name: String in warnings:
			quoted.append("\"%s\"" % name)
		header.append("@warning_ignore_start(%s)" % ", ".join(quoted))
	header.append_array([
		"var scene: Node = null",
		"var tree: SceneTree = null",
		"var __mcp_done: bool = false",
		"var __mcp_result: Variant = null",
		"func __mcp_start() -> void:",
		"%s__mcp_result = await %s()" % [indent, BODY_FUNCTION],
		"%s__mcp_done = true" % indent,
		"func %s():" % BODY_FUNCTION,
	])
	var body: PackedStringArray = PackedStringArray()
	for line: String in lines:
		body.append(indent + line if not line.strip_edges().is_empty() else "")
	body.append(indent + "pass")
	return {
		"source": "\n".join(header) + "\n" + "\n".join(body) + "\n",
		"offset": header.size(),
		"line_count": lines.size(),
		"indent": indent.length(),
	}


## The names of every analyzer warning this engine knows: the integer
## settings under debug/gdscript/warnings/ (the others are switches).
static func warning_names() -> PackedStringArray:
	var out: PackedStringArray = PackedStringArray()
	for prop: Dictionary in ProjectSettings.get_property_list():
		var name: String = str(prop["name"])
		if name.begins_with(WARNING_SETTING_PREFIX) and Params.whole(prop["type"]) == TYPE_INT:
			out.append(name.trim_prefix(WARNING_SETTING_PREFIX))
	return out


## invalid_params for compile errors, with lines relative to the caller's
## code. An error in the wrapper itself (line outside the code) is reported
## at the nearest line of the code.
static func _compile_error(raw_errors: Array, offset: int, line_count: int, indent: int) -> Errors.McpError:
	var errors: Array = []
	for raw: Variant in raw_errors:
		if not raw is Dictionary:
			continue
		var entry: Dictionary = raw
		var line: int = Params.whole(entry.get("line", 0)) - offset
		var mapped: Dictionary = {"line": clampi(line, 1, maxi(line_count, 1)), "message": str(entry.get("message", ""))}
		if entry.has("column"):
			var column: int = entry["column"]
			# The wrapper indents every line of the code by one level.
			mapped["column"] = maxi(1, column - indent)
		errors.append(mapped)
	var first: String = ""
	if not errors.is_empty():
		var top: Dictionary = errors[0]
		first = " Line %d: %s" % [top["line"], top["message"]]
	return Errors.invalid_params(
		"The code does not compile.%s" % first,
		"Lines are counted from the first line of code. The code is the body of a function: indent blocks inside it, and use return to hand back a value.",
		{"errors": errors}
	)


## Log entries since seq: prints as output lines, and errors and warnings
## that come from the snippet (its own path, or a stack through it) with
## lines mapped to the caller's code. Other errors logged meanwhile are left
## out.
func _collect(since: int, path: String, offset: int) -> Dictionary:
	var output: Array = []
	var errors: Array = []
	var warnings: Array = []
	for entry: Dictionary in _log_buffer.get_since(since, true)["entries"]:
		if entry.get("source", LogBuffer.SOURCE_EDITOR) != LogBuffer.SOURCE_EDITOR:
			continue
		var kind: String = str(entry.get("kind", "message"))
		if kind == "message":
			if output.size() < MAX_OUTPUT_LINES:
				output.append(str(entry.get("text", "")))
			continue
		var line: int = _snippet_line(entry, path)
		if line < 0:
			continue
		var item: Dictionary = {"line": maxi(line - offset, 0), "message": str(entry.get("text", ""))}
		if kind == "error":
			errors.append(item)
		else:
			warnings.append(item)
	return {"output": output, "errors": errors, "warnings": warnings}


## The snippet line an entry points at, or -1 when it does not come from the
## snippet.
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


func _keep_until_done(instance: Object) -> void:
	_running.append(instance)
	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	while is_instance_valid(instance) and instance.get("__mcp_done") != true:
		await tree.process_frame
	_running.erase(instance)
