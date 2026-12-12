extends Node
## The game half of the bridge between the editor plugin and a game the
## editor runs. Registered by plugin.gd as the autoload GodotMcpMaxBridge.
##
## Inert unless the engine debugger is active: an exported game, or a game
## started without the editor's debugger, gets a node that does nothing (no
## child nodes, no processing, no message capture, nothing else loaded). This
## script has no preloads, so it compiles even when the rest of the addon
## folder is left out of an export.
##
## With the debugger active it registers the message capture "mcp_max" and
## sends a hello. Protocol (verified on Godot 4.7.2):
## - editor -> game "mcp_max:call" [id, method, params]: runs the command
##   (runtime/game_commands.gd) and answers "mcp_max:reply" [id, ok, body],
##   where body is the result, or the error {code, message, hint?, data?}
##   when ok is false.
## - editor -> game "mcp_max:break_info" [id]: answered at once with the
##   GDScript stack and the latest error, also while the game is stopped in
##   the debugger (the debugger's break loop still runs message captures, so
##   commands that need no frame are answered; anything that waits for a
##   frame is not).
## - game -> editor "mcp_max:progress" [id, chunk]: part of the result of a
##   long call (monitor_properties, watch_signals, simulate_sequence) while
##   it runs: chunk is {"append": {key: [items]}, "set": {key: value}}, so
##   the editor can answer with what arrived when the game stops early.
## - game -> editor "mcp_max:hello" [{protocol, pid, godot_version,
##   headless, display_server}] once, when the autoload is ready.
## A params or body Dictionary whose JSON text is over PAYLOAD_FILE_BYTES
## characters travels as a JSON file under .godot/mcp_max/tmp/ instead: the
## message then holds {"$file": absolute path}; the reader removes the file.

const CAPTURE: String = "mcp_max"
const PROTOCOL_VERSION: int = 1
const COMMANDS_PATH: String = "res://addons/godot_mcp_max/runtime/game_commands.gd"
const PAYLOAD_FILE_BYTES: int = 1 << 20
const TMP_DIR: String = "res://.godot/mcp_max/tmp"
const OWN_SCRIPT: String = "res://addons/godot_mcp_max/runtime/game_bridge.gd"

var _commands: RefCounted = null
var _file_counter: int = 0


func _ready() -> void:
	set_process(false)
	set_physics_process(false)
	set_process_input(false)
	set_process_unhandled_input(false)
	if not EngineDebugger.is_active():
		return
	var commands_script: Variant = load(COMMANDS_PATH)
	if not commands_script is GDScript:
		push_error("[godot-mcp-max] The game bridge could not load %s." % COMMANDS_PATH)
		return
	var script: GDScript = commands_script
	var created: Variant = script.new(self)
	if not created is RefCounted:
		return
	_commands = created
	process_mode = Node.PROCESS_MODE_ALWAYS
	EngineDebugger.register_message_capture(CAPTURE, _on_message)
	EngineDebugger.send_message(CAPTURE + ":hello", [{
		"protocol": PROTOCOL_VERSION,
		"pid": OS.get_process_id(),
		"godot_version": Engine.get_version_info().get("string", ""),
		"headless": DisplayServer.get_name() == "headless",
		"display_server": DisplayServer.get_name(),
	}])


func _exit_tree() -> void:
	if _commands != null and EngineDebugger.has_capture(CAPTURE):
		EngineDebugger.unregister_message_capture(CAPTURE)
	if _commands != null:
		_commands.call("shutdown")
	_commands = null


func _on_message(message: String, data: Array) -> bool:
	match message:
		"call":
			if data.size() < 3 or not data[0] is int:
				return true
			var id: int = data[0]
			var params: Variant = read_payload(data[2])
			# Not awaited; through the Callable so no version warns about it.
			_run_call.call(id, str(data[1]), params)
		"break_info":
			if data.size() < 1 or not data[0] is int:
				return true
			var info_id: int = data[0]
			_send_reply(info_id, true, _break_info())
		_:
			return false
	return true


func _run_call(id: int, method: String, params: Variant) -> void:
	if not params is Dictionary:
		_send_reply(id, false, {"code": "invalid_params", "message": "params must be an object."})
		return
	_commands.set("current_call_id", id)
	var reply: Variant = await _commands.call("dispatch", method, params)
	if not reply is Array:
		_send_reply(id, false, {"code": "internal", "message": "The game command %s failed without a result (most likely a script error in the game)." % method})
		return
	var parts: Array = reply
	var ok: bool = parts[0] == true
	_send_reply(id, ok, parts[1])


## Sends part of a long call's result (see the protocol above).
func send_progress(id: int, chunk: Dictionary) -> void:
	EngineDebugger.send_message(CAPTURE + ":progress", [id, write_payload(chunk, "progress_%d" % id)])


func _send_reply(id: int, ok: bool, body: Variant) -> void:
	EngineDebugger.send_message(CAPTURE + ":reply", [id, ok, write_payload(body, "reply_%d" % id)])


## The stack of the code the game is stopped in (the frames of this script
## that answer the request are left out) and the latest error it logged.
func _break_info() -> Dictionary:
	var frames: Array = []
	var skipping: bool = true
	for frame: Dictionary in get_stack():
		var source: String = str(frame.get("source", ""))
		if skipping and source == OWN_SCRIPT:
			continue
		skipping = false
		frames.append({"file": source, "line": frame.get("line", 0), "function": str(frame.get("function", ""))})
	var out: Dictionary = {"stack": frames}
	if _commands != null:
		var exec_paths: PackedStringArray = _commands.call("exec_paths")
		out["exec_paths"] = Array(exec_paths)
		var last: Variant = _commands.call("last_error")
		if last is Dictionary:
			out["last_error"] = last
	return out


## body, or {"$file": path} with body stored in a file when it is large.
func write_payload(body: Variant, stem: String) -> Variant:
	# Bodies are JSON-safe (parameters from the server, values encoded by
	# VariantCodec), so the file is JSON text: nothing in it can construct
	# an object when it is read back.
	var text: String = JSON.stringify(body)
	if text.length() <= PAYLOAD_FILE_BYTES:
		return body
	var dir: String = ProjectSettings.globalize_path(TMP_DIR)
	DirAccess.make_dir_recursive_absolute(dir)
	_file_counter += 1
	var path: String = dir.path_join("game_%d_%s_%d.json" % [OS.get_process_id(), stem, _file_counter])
	var file: FileAccess = FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return {"code": "internal", "message": "The reply is too large for a message and %s could not be written." % path}
	file.store_string(text)
	file.close()
	return {"$file": path}


## The value a message carries: a payload file is parsed as JSON and
## removed.
static func read_payload(value: Variant) -> Variant:
	if value is Dictionary:
		var dict: Dictionary = value
		if dict.size() == 1 and dict.get("$file") is String:
			var path: String = dict["$file"]
			var tmp: String = ProjectSettings.globalize_path(TMP_DIR)
			if not path.simplify_path().begins_with(tmp + "/"):
				return null
			var text: String = FileAccess.get_file_as_string(path)
			DirAccess.remove_absolute(path)
			return JSON.parse_string(text)
	return value
