extends SceneTree
## Main loop of the MCP server's headless runs (run_headless_scene and
## run_headless_script with code). Started as
##
##     godot --headless --path <project> -s res://addons/godot_mcp_max/headless/runner.gd [-- <user args>]
##
## with the environment variable GODOT_MCP_MAX_RUN naming a JSON file the
## server wrote outside the project. The runner reads it, removes it and
## clears the variable before any project code runs a frame. The file holds:
##
## - "token": a random string; every line the runner prints for the server
##   starts with "[godot-mcp-max:<token>] " followed by one JSON object, so a
##   print of the game cannot pass for one.
## - "mode": "scene" or "code".
## - scene mode: "scene" (res:// path), "frames" and "seconds" (0: no limit),
##   "capture" ([{"path", "property"}]), "capture_frames" ([int]),
##   "capture_end" (bool).
## - code mode: "code_file" (absolute path of the code, removed after
##   reading), "load_autoloads" (bool).
## - "watch_stdin": stop the process when standard input closes (the server
##   holds the other end of the pipe, so the run ends with the server).
##
## Events printed: {"event": "capture", "frame", "values"} per captured frame,
## {"event": "result", ...} once, {"event": "error", "message"} when the run
## cannot start, and {"event": "finalize"} just before the process exits (the
## server answers it by closing standard input, which lets the watchdog
## thread end cleanly).
##
## This script never opens the editor, never loads the plugin and never writes
## into the project.

const JsonSafe := preload("res://addons/godot_mcp_max/core/json_safe.gd")
const VariantCodec := preload("res://addons/godot_mcp_max/core/variant_codec.gd")

const CONFIG_ENV: String = "GODOT_MCP_MAX_RUN"
const SNIPPET_PATH: String = "res://.godot/mcp_max/headless/snippet.gd"
const BODY_FUNCTION: String = "__mcp_body"
const WARNING_SETTING_PREFIX: String = "debug/gdscript/warnings/"
## A result whose JSON text is longer than this is replaced by a marker.
const MAX_RESULT_CHARS: int = 4 * 1024 * 1024
## How long _finalize waits for the server to close standard input.
const FINALIZE_WAIT_MS: int = 2000
const PROBE_PRIORITY: int = 1 << 30


## Added after the scene with the highest process priority, so it runs last in
## every frame: it counts frames, captures properties and ends the run.
class Probe:
	extends Node

	var runner: Object = null
	var frames: int = 0
	var elapsed: float = 0.0

	func _process(delta: float) -> void:
		frames += 1
		elapsed += delta
		runner.call("_on_frame", frames, elapsed)


var _token: String = ""
var _config: Dictionary = {}
var _frames_run: int = 0
var _done: bool = false
var _finishing: bool = false
var _watchdog: Thread = null
var _last_capture: Array = []
var _last_capture_frame: int = 0
var _capture_frames: Array[int] = []
var _snippet: GDScript = null
var _snippet_offset: int = 0
var _code: Variant = null


func _initialize() -> void:
	var config_path: String = OS.get_environment(CONFIG_ENV)
	OS.unset_environment(CONFIG_ENV)
	if config_path.is_empty() or not FileAccess.file_exists(config_path):
		printerr("[godot-mcp-max] The headless runner needs the run file named by %s." % CONFIG_ENV)
		quit(2)
		return
	var text: String = FileAccess.get_file_as_string(config_path)
	DirAccess.remove_absolute(config_path)
	var parsed: Variant = JSON.parse_string(text)
	if not parsed is Dictionary:
		printerr("[godot-mcp-max] The run file %s is not a JSON object." % config_path)
		quit(2)
		return
	_config = parsed
	_token = str(_config.get("token", ""))
	# The code file is read and removed before the watchdog starts: a server
	# killed at once would otherwise end the process with the file still there.
	if str(_config.get("mode", "")) == "code":
		_take_code_file()
	if _flag("watch_stdin", false):
		_watchdog = Thread.new()
		_watchdog.start(_watch_stdin)
	match str(_config.get("mode", "")):
		"scene":
			_start_scene()
		"code":
			_start_code()
		_:
			_fail("Unknown run mode %s." % str(_config.get("mode", "")), 2)


func _finalize() -> void:
	if not _done and str(_config.get("mode", "")) == "scene":
		_send_result("quit")
	_finishing = true
	_send({"event": "finalize"})
	if _watchdog != null:
		var started: int = Time.get_ticks_msec()
		while _watchdog.is_alive() and Time.get_ticks_msec() - started < FINALIZE_WAIT_MS:
			OS.delay_msec(5)
		if not _watchdog.is_alive():
			_watchdog.wait_to_finish()


# --- scene -----------------------------------------------------------------------------


func _start_scene() -> void:
	var scene_path: String = str(_config.get("scene", ""))
	if not ResourceLoader.exists(scene_path, "PackedScene"):
		_fail("No scene at %s." % scene_path, 1)
		return
	var loaded: Resource = ResourceLoader.load(scene_path, "PackedScene")
	if not loaded is PackedScene:
		_fail("%s could not be loaded as a scene." % scene_path, 1)
		return
	var packed: PackedScene = loaded
	var scene: Node = packed.instantiate()
	if scene == null:
		_fail("%s could not be instantiated." % scene_path, 1)
		return
	for value: Variant in _config.get("capture_frames", []):
		_capture_frames.append(_whole(value))
	root.add_child(scene)
	current_scene = scene
	var probe: Probe = Probe.new()
	probe.name = "McpMaxHeadlessProbe"
	probe.runner = self
	probe.process_mode = Node.PROCESS_MODE_ALWAYS
	probe.process_priority = PROBE_PRIORITY
	root.add_child(probe)


func _on_frame(frame: int, elapsed: float) -> void:
	if _done:
		return
	_frames_run = frame
	var wants_end: bool = _flag("capture_end", false)
	if _capture_frames.has(frame) or wants_end:
		var values: Array = _capture()
		if _capture_frames.has(frame):
			_send({"event": "capture", "frame": frame, "values": values})
		if wants_end:
			_last_capture = values
			_last_capture_frame = frame
	var frame_limit: int = _whole(_config.get("frames", 0))
	var seconds: float = _number(_config.get("seconds", 0))
	if frame_limit > 0 and frame >= frame_limit:
		_send_result("frames")
		quit(0)
	elif seconds > 0.0 and elapsed >= seconds:
		_send_result("seconds")
		quit(0)


func _capture() -> Array:
	var out: Array = []
	for item: Variant in _config.get("capture", []):
		if not item is Dictionary:
			continue
		var entry: Dictionary = item
		var node_path: String = str(entry.get("path", "."))
		var property: String = str(entry.get("property", ""))
		var value: Dictionary = {"path": node_path, "property": property}
		var node: Node = _find_node(node_path)
		if node == null:
			value["error"] = "No node at %s." % node_path
		elif not (property.get_slice(":", 0) in node):
			value["error"] = "%s has no property %s." % [node_path, property.get_slice(":", 0)]
		else:
			value["value"] = VariantCodec.encode(node.get_indexed(NodePath(property)))
		out.append(value)
	return out


## A node by path: absolute ("/root/Game") or relative to the scene ("." is
## the scene itself). Never logs an error for a missing node.
func _find_node(node_path: String) -> Node:
	if node_path.begins_with("/"):
		return root.get_node_or_null(NodePath(node_path))
	if current_scene == null:
		return null
	if node_path.is_empty() or node_path == ".":
		return current_scene
	return current_scene.get_node_or_null(NodePath(node_path))


func _send_result(reason: String) -> void:
	if _done:
		return
	_done = true
	var result: Dictionary = {"event": "result", "reason": reason, "frames_run": _frames_run}
	if _flag("capture_end", false):
		result["end"] = {"frame": _last_capture_frame, "values": _last_capture}
	_send(result)


# --- code ------------------------------------------------------------------------------


## Reads the code file into _code and removes it; _code stays null when it
## is missing.
func _take_code_file() -> void:
	var code_file: String = str(_config.get("code_file", ""))
	if code_file.is_empty() or not FileAccess.file_exists(code_file):
		return
	_code = FileAccess.get_file_as_string(code_file)
	DirAccess.remove_absolute(code_file)


func _start_code() -> void:
	if _code == null:
		_fail("The code file is missing.", 2)
		return
	var code: String = str(_code)
	if not _flag("load_autoloads", true):
		# Autoloads are built (their _init ran) but have not entered the tree
		# yet: take them out before they do.
		for child: Node in root.get_children():
			root.remove_child(child)
			child.free()
	var wrapped: Dictionary = _wrap(code)
	_snippet_offset = _whole(wrapped["offset"])
	_snippet = GDScript.new()
	_snippet.source_code = str(wrapped["source"])
	_snippet.set_path_cache(SNIPPET_PATH)
	var err: Error = _snippet.reload()
	if err != OK:
		_done = true
		_send({"event": "compile_failed", "offset": _snippet_offset, "path": SNIPPET_PATH, "error": error_string(err)})
		quit(1)
		return
	process_frame.connect(_run_code, CONNECT_ONE_SHOT)


func _run_code() -> void:
	var instance: Variant = _snippet.new()
	if not instance is Object:
		_fail("The code could not be instantiated.", 1)
		return
	var target: Object = instance
	target.set("tree", self)
	target.set("args", OS.get_cmdline_user_args())
	_send({"event": "started", "offset": _snippet_offset, "path": SNIPPET_PATH})
	var value: Variant = await target.call(BODY_FUNCTION)
	_done = true
	var encoded: Variant = VariantCodec.encode(value)
	var text: String = JsonSafe.encode(encoded)
	var result: Dictionary = {"event": "result", "offset": _snippet_offset, "path": SNIPPET_PATH, "type": VariantCodec.type_name(value)}
	if text.length() > MAX_RESULT_CHARS:
		result["result"] = {"$truncated": "size"}
	else:
		result["result"] = encoded
	_send(result)
	quit(0)


## The code as the body of __mcp_body() in a RefCounted script with every
## analyzer warning switched off: {"source", "offset"}, offset being the
## number of lines before the code.
static func _wrap(code: String) -> Dictionary:
	var lines: PackedStringArray = code.replace("\r\n", "\n").replace("\r", "\n").split("\n")
	var indent: String = "\t"
	for line: String in lines:
		if line.begins_with(" "):
			indent = "    "
			break
		if line.begins_with("\t"):
			break
	var header: PackedStringArray = PackedStringArray(["extends RefCounted"])
	var warnings: PackedStringArray = _warning_names()
	if not warnings.is_empty():
		var quoted: PackedStringArray = PackedStringArray()
		for name: String in warnings:
			quoted.append("\"%s\"" % name)
		header.append("@warning_ignore_start(%s)" % ", ".join(quoted))
	header.append_array([
		"var tree: SceneTree = null",
		"var args: PackedStringArray = PackedStringArray()",
		"func %s():" % BODY_FUNCTION,
	])
	var body: PackedStringArray = PackedStringArray()
	for line: String in lines:
		body.append(indent + line if not line.strip_edges().is_empty() else "")
	body.append(indent + "pass")
	return {"source": "\n".join(header) + "\n" + "\n".join(body) + "\n", "offset": header.size()}


static func _warning_names() -> PackedStringArray:
	var out: PackedStringArray = PackedStringArray()
	for prop: Dictionary in ProjectSettings.get_property_list():
		var name: String = str(prop["name"])
		if name.begins_with(WARNING_SETTING_PREFIX) and _whole(prop["type"]) == TYPE_INT:
			out.append(name.trim_prefix(WARNING_SETTING_PREFIX))
	return out


# --- shared ----------------------------------------------------------------------------


func _send(data: Dictionary) -> void:
	print("[godot-mcp-max:%s] %s" % [_token, JsonSafe.encode(data)])


func _fail(message: String, code: int) -> void:
	_done = true
	_send({"event": "error", "message": message})
	printerr("[godot-mcp-max] %s" % message)
	quit(code)


## Runs on the watchdog thread: blocks on standard input and ends the process
## when it closes while the run is still going (the server is gone).
func _watch_stdin() -> void:
	while true:
		var chunk: PackedByteArray = OS.read_buffer_from_stdin(256)
		if chunk.is_empty():
			break
	if not _finishing:
		OS.kill(OS.get_process_id())


## A true/false entry of the run file.
func _flag(key: String, fallback: bool) -> bool:
	var value: Variant = _config.get(key, fallback)
	if value is bool:
		var b: bool = value
		return b
	return fallback


static func _whole(value: Variant) -> int:
	if value is int:
		var i: int = value
		return i
	if value is float:
		var f: float = value
		return int(f)
	return 0


static func _number(value: Variant) -> float:
	if value is float:
		var f: float = value
		return f
	if value is int:
		var i: int = value
		return float(i)
	return 0.0
