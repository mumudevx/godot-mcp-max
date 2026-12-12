@tool
extends EditorDebuggerPlugin
## Follows the editor's debugger sessions, so play_scene can tell when a game
## has connected, stopped at a script error, or ended; and is the editor half
## of the game bridge (runtime/game_bridge.gd), through call_game().
##
## A game started from the editor connects back to the debugger at once; on
## Godot 4.7.2 a session starts about 0.1 s after play. A script error in the
## game does not end it: the debugger breaks and the game waits, still
## running. Registered by plugin.gd with add_debugger_plugin().
##
## Bridge behaviour verified on Godot 4.7.2 (headless editor, headless game):
## - The game's message capture runs inside the debugger's break loop too:
##   while the game is stopped at an error, a breakpoint or the editor's
##   pause button, a request whose handler needs no frame is still answered;
##   one that awaits a frame is not. call_game() therefore refuses calls into
##   a stopped game with game_paused, after asking the game for the stack of
##   the stop ("break_info", which needs no frame).
## - A paused scene tree (get_tree().paused) does not matter: the bridge
##   runs with PROCESS_MODE_ALWAYS and process_frame still fires.
## - A game that quits or is killed ends its session within about 0.3 s;
##   calls waiting on it end with game_exited.
## - Run Multiple Instances gives one session per game; calls pick a game by
##   its index among the active sessions (instance, default 0).

const EditorUi := preload("res://addons/godot_mcp_max/core/editor_ui.gd")
const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")

const CAPTURE: String = "mcp_max"
const PROTOCOL_VERSION: int = 1
const GAME_PAUSED: String = Errors.GAME_PAUSED
const GAME_EXITED: String = Errors.GAME_EXITED
## How long a call waits for a game that is starting (no session yet, or no
## hello yet).
const HELLO_WAIT_MSEC: int = 5000
const BREAK_INFO_WAIT_MSEC: int = 2000
const PAYLOAD_FILE_BYTES: int = 1 << 20
const TMP_DIR: String = "res://.godot/mcp_max/tmp"

## Increases each time a session starts, stops or breaks.
var started_count: int = 0
var stopped_count: int = 0
var breaked_count: int = 0
## The debugger's Errors tab when the latest run was requested: its entry
## count and the instance id of its first item. The editor clears the tab when
## a new game connects, but not at once; comparing the first item tells
## whether it has been cleared since.
var _errors_before: int = 0
var _first_error_id: int = 0
var _connected: Dictionary[int, bool] = {}
## Sessions that started and have not sent their stopped signal yet.
var _not_stopped: Dictionary[int, bool] = {}
## The hello of the game in each session, while it runs.
var _hello: Dictionary[int, Dictionary] = {}
## can_debug of the latest break of each session (false: a script error).
var _break_can_debug: Dictionary[int, bool] = {}
## Calls waiting for a reply, by id: {"session", "done", "ok", "body",
## "partial"}.
var _pending: Dictionary[int, Dictionary] = {}
var _next_id: int = 0
var _file_counter: int = 0
## Payload files this editor wrote (large params) and read (large replies).
var payload_files_written: int = 0
var payload_files_read: int = 0


func _setup_session(session_id: int) -> void:
	if _connected.has(session_id):
		return
	_connected[session_id] = true
	var session: EditorDebuggerSession = get_session(session_id)
	session.started.connect(_on_started.bind(session_id))
	session.stopped.connect(_on_stopped.bind(session_id))
	session.breaked.connect(_on_breaked.bind(session_id))


func _on_started(session_id: int) -> void:
	started_count += 1
	_not_stopped[session_id] = true
	# The hello may arrive before this signal; it is cleared on stop only.
	_break_can_debug.erase(session_id)


func _on_stopped(session_id: int) -> void:
	stopped_count += 1
	_not_stopped.erase(session_id)
	_hello.erase(session_id)


func _on_breaked(can_debug: bool, session_id: int) -> void:
	breaked_count += 1
	_break_can_debug[session_id] = can_debug


func _has_capture(capture: String) -> bool:
	return capture == CAPTURE


func _capture(message: String, data: Array, session_id: int) -> bool:
	match message:
		"mcp_max:hello":
			if not data.is_empty() and data[0] is Dictionary:
				var hello: Dictionary = data[0]
				_hello[session_id] = hello
		"mcp_max:progress":
			if data.size() >= 2 and data[0] is int:
				var progress_id: int = data[0]
				var chunk: Variant = read_payload(data[1])
				if _pending.has(progress_id) and chunk is Dictionary:
					var chunk_dict: Dictionary = chunk
					merge_partial(_pending[progress_id], chunk_dict)
		"mcp_max:reply":
			if data.size() >= 3 and data[0] is int:
				var id: int = data[0]
				if is_payload_file(data[2]):
					payload_files_read += 1
				if _pending.has(id):
					var pending: Dictionary = _pending[id]
					pending["ok"] = data[1] == true
					pending["body"] = read_payload(data[2])
					pending["done"] = true
				else:
					# A reply nobody waits for (the call gave up): drop its file.
					read_payload(data[2])
		_:
			return false
	return true


## True when any debugger session is connected to a game.
func any_active() -> bool:
	for session_id: int in _connected:
		var session: EditorDebuggerSession = get_session(session_id)
		if session != null and session.is_active():
			return true
	return false


## True when every session that started has also ended in the editor's
## debugger. A session is inactive as soon as its connection closes, but the
## debugger notices that in a later frame; only then does it end the session,
## and when no other session is active it ends the run as well (in the editor's
## code, EditorNode::notify_all_debug_sessions_exited calls stop_playing). A
## game started before that is stopped by it at once (seen on Godot 4.5 and
## 4.6 on loaded machines).
func all_stopped() -> bool:
	return _not_stopped.is_empty()


## True when a connected game is stopped in the debugger.
func any_breaked() -> bool:
	for session_id: int in _connected:
		var session: EditorDebuggerSession = get_session(session_id)
		if session != null and session.is_active() and session.is_breaked():
			return true
	return false


## Remembers the state of the debugger's Errors tab before a game starts.
func mark_run_start() -> void:
	var tree: Tree = EditorUi.debugger_errors_tree()
	_errors_before = 0
	_first_error_id = 0
	if tree == null or tree.get_root() == null:
		return
	var first: TreeItem = tree.get_root().get_first_child()
	if first != null:
		_first_error_id = first.get_instance_id()
		_errors_before = tree.get_root().get_child_count()


## Errors and warnings the game started after mark_run_start() reported so
## far (debugger Errors tab).
func game_errors() -> Array:
	var all: Array = EditorUi.debugger_errors()
	var tree: Tree = EditorUi.debugger_errors_tree()
	var first: TreeItem = null
	if tree != null and tree.get_root() != null:
		first = tree.get_root().get_first_child()
	var cleared: bool = _first_error_id != 0 and (first == null or first.get_instance_id() != _first_error_id)
	if cleared or _errors_before > all.size():
		return all
	return all.slice(_errors_before)


# --- game bridge -----------------------------------------------------------


## The active sessions, ordered by session id: instance n is the nth.
func active_sessions() -> Array[int]:
	var ids: Array[int] = []
	for session_id: int in _connected:
		var session: EditorDebuggerSession = get_session(session_id)
		if session != null and session.is_active():
			ids.append(session_id)
	ids.sort()
	return ids


## True when the game in every active session has sent its hello.
func all_greeted() -> bool:
	for session_id: int in active_sessions():
		if not _hello.has(session_id):
			return false
	return true


## The hello of the game in a session, or an empty Dictionary.
func hello_of(session_id: int) -> Dictionary:
	return _hello.get(session_id, {})


## Calls method in a running game and returns its result Dictionary or an
## Errors.McpError:
## - game_not_running: no game is running (or it never loaded the bridge);
## - invalid_params: instance names no running game;
## - game_paused: the game is stopped in the debugger (data: reason, stack);
## - game_exited: the game ended during the call;
## - timeout: the game did not answer within timeout_ms.
## on_break, when valid, is awaited with (session_id, break_info) when the
## game stops in the debugger during the call; it returns true after it has
## let the game continue, so the call keeps waiting.
## With keep_partial, a long call that ends early (game_exited, game_paused,
## timeout) returns {"$partial": true, "ended_by", "body": what the game
## sent as progress, "error": Errors.McpError} instead of the error.
func call_game(method: String, params: Dictionary, timeout_ms: int, instance: int = 0, on_break: Callable = Callable(), keep_partial: bool = false) -> Variant:
	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	var started: int = Time.get_ticks_msec()
	var wait_until: int = started + mini(timeout_ms, HELLO_WAIT_MSEC)
	var session_id: int = -1
	while true:
		var ids: Array[int] = active_sessions()
		if instance < ids.size():
			session_id = ids[instance]
			break
		if not ids.is_empty() and instance >= ids.size():
			return Errors.invalid_params(
				"instance %d does not exist: %d game%s running." % [instance, ids.size(), "" if ids.size() == 1 else "s are"],
				"Use an instance from 0 to %d." % (ids.size() - 1),
				{"instances": ids.size()}
			)
		if not EditorInterface.is_playing_scene() or Time.get_ticks_msec() >= wait_until:
			return Errors.make(
				Errors.GAME_NOT_RUNNING,
				"No game is running.",
				"Start one with play_scene, then call this tool again."
			)
		await tree.process_frame
	var session: EditorDebuggerSession = get_session(session_id)
	while not _hello.has(session_id):
		if not session.is_active():
			return _exited_error(method)
		if session.is_breaked():
			return await paused_error(session_id)
		if Time.get_ticks_msec() >= wait_until:
			return Errors.make(
				Errors.GAME_NOT_RUNNING,
				"A game is running, but its bridge did not answer: the autoload GodotMcpMaxBridge is not part of this game.",
				"Register it by calling reload_plugin (or disable and enable the plugin in Project Settings > Plugins), then restart the game with play_scene {\"restart\": true}.",
				{"session_active": true, "bridge": false}
			)
		await tree.process_frame
	var hello: Dictionary = _hello[session_id]
	if hello.get("protocol") != PROTOCOL_VERSION:
		return Errors.make(
			Errors.UNSUPPORTED_VERSION,
			"The game's bridge speaks protocol %s; the editor plugin speaks %d." % [str(hello.get("protocol")), PROTOCOL_VERSION],
			"Restart the game so it loads the addon version the editor runs."
		)
	if session.is_breaked():
		return await paused_error(session_id)
	_next_id += 1
	var id: int = _next_id
	var pending: Dictionary = {"session": session_id, "done": false, "ok": false, "body": null, "partial": {}}
	_pending[id] = pending
	session.send_message(CAPTURE + ":call", [id, method, write_payload(params, "call_%d" % id)])
	var deadline: int = started + timeout_ms
	while not pending["done"]:
		if not session.is_active():
			_pending.erase(id)
			if keep_partial:
				return _partial(pending, "game_exited", _exited_error(method))
			return _exited_error(method)
		if session.is_breaked():
			var resumed: bool = false
			if on_break.is_valid():
				var info: Dictionary = await break_info(session_id)
				resumed = await on_break.call(session_id, info) == true
			if not resumed:
				_pending.erase(id)
				if keep_partial:
					return _partial(pending, "game_paused", await paused_error(session_id))
				return await paused_error(session_id)
			# Wait for the game to leave the break before checking again.
			var resume_until: int = Time.get_ticks_msec() + BREAK_INFO_WAIT_MSEC
			while session.is_active() and session.is_breaked() and Time.get_ticks_msec() < resume_until:
				await tree.process_frame
			continue
		if Time.get_ticks_msec() >= deadline:
			_pending.erase(id)
			var timed_out: Errors.McpError = Errors.timeout(
				"The game did not answer %s within %d ms." % [method, timeout_ms],
				"The game may be busy (a long frame or a blocking script); try again, or raise the timeout where the tool has one.",
				{"method": method}
			)
			if keep_partial:
				return _partial(pending, "timeout", timed_out)
			return timed_out
		await tree.process_frame
	_pending.erase(id)
	var body: Variant = pending["body"]
	if pending["ok"] == true and body is Dictionary:
		return body
	if body is Dictionary:
		var err: Dictionary = body
		return Errors.make(str(err.get("code", Errors.INTERNAL)), str(err.get("message", "The game reported an error.")), str(err.get("hint", "")), err.get("data"))
	return Errors.internal("The game sent a malformed reply to %s." % method)


static func _partial(pending: Dictionary, ended_by: String, error: Errors.McpError) -> Dictionary:
	return {"$partial": true, "ended_by": ended_by, "body": pending.get("partial", {}), "error": error}


## Merges a progress chunk ({"append": {key: [items]}, "set": {key: value}})
## into a pending call's partial result.
static func merge_partial(pending: Dictionary, chunk: Dictionary) -> void:
	var partial: Dictionary = pending.get("partial", {})
	var append: Variant = chunk.get("append")
	if append is Dictionary:
		var lists: Dictionary = append
		for key: Variant in lists:
			if not lists[key] is Array:
				continue
			var items: Array = lists[key]
			var current: Variant = partial.get(key)
			if not current is Array:
				current = []
				partial[key] = current
			var list: Array = current
			list.append_array(items)
	var values: Variant = chunk.get("set")
	if values is Dictionary:
		var dict: Dictionary = values
		for key: Variant in dict:
			partial[key] = dict[key]
	pending["partial"] = partial


## Sends a call to every running game without waiting for the replies (the
## replies are dropped). For releasing simulated input when the plugin goes
## away or its clients disconnect.
func notify_all(method: String, params: Dictionary) -> int:
	var sent: int = 0
	for session_id: int in active_sessions():
		if not _hello.has(session_id):
			continue
		var session: EditorDebuggerSession = get_session(session_id)
		if session == null:
			continue
		# A game stopped in the debugger still runs message captures: the
		# release is parsed at once and delivered when the game continues.
		_next_id += 1
		session.send_message(CAPTURE + ":call", [_next_id, method, params])
		sent += 1
	return sent


func _exited_error(method: String) -> Errors.McpError:
	return Errors.make(
		GAME_EXITED,
		"The game ended during the call (%s): it quit, crashed or was stopped." % method,
		"Read its last errors with get_editor_errors, and start it again with play_scene.",
		{"method": method}
	)


## Asks a game stopped in the debugger for its stack and latest error.
## Returns {"stack": [{file, line, function}], "last_error"?, "can_continue"},
## with an empty stack when the game does not answer.
func break_info(session_id: int) -> Dictionary:
	var session: EditorDebuggerSession = get_session(session_id)
	var out: Dictionary = {"stack": []}
	if session == null or not session.is_active():
		return out
	_next_id += 1
	var id: int = _next_id
	var pending: Dictionary = {"session": session_id, "done": false, "ok": false, "body": null}
	_pending[id] = pending
	session.send_message(CAPTURE + ":break_info", [id])
	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	var deadline: int = Time.get_ticks_msec() + BREAK_INFO_WAIT_MSEC
	while not pending["done"] and session.is_active() and Time.get_ticks_msec() < deadline:
		await tree.process_frame
	_pending.erase(id)
	if pending["done"] and pending["body"] is Dictionary:
		out = pending["body"]
	out["can_continue"] = _break_can_debug.get(session_id, true)
	return out


## game_paused, with what the game says about the stop.
func paused_error(session_id: int) -> Errors.McpError:
	var info: Dictionary = await break_info(session_id)
	var at_error: bool = info.get("can_continue") == false
	var data: Dictionary = {"reason": "error" if at_error else "breakpoint", "stack": info.get("stack", [])}
	var where: String = ""
	var stack: Array = data["stack"]
	if not stack.is_empty():
		var top: Dictionary = stack[0]
		where = " at %s:%s" % [top.get("file", ""), str(top.get("line", ""))]
	var message: String = "The game is stopped in the debugger%s (a breakpoint or the editor's pause), so it cannot answer." % where
	if at_error:
		message = "The game is stopped in the debugger at a script error%s, so it cannot answer." % where
		if info.get("last_error") is Dictionary:
			var last: Dictionary = info["last_error"]
			data["error"] = last
			message = "The game is stopped in the debugger at a script error%s: %s" % [where, str(last.get("message", ""))]
	return Errors.make(
		GAME_PAUSED,
		message,
		"Continue the game from the editor's debugger (Continue, F12), or end it with stop_scene and fix the error first.",
		data
	)


## Lets a game that is stopped in the debugger continue.
static func continue_game(session: EditorDebuggerSession) -> void:
	EditorUi.debugger_continue(session)


## params, or {"$file": path} with params stored in a file when large.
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
	var path: String = dir.path_join("editor_%d_%s_%d.json" % [OS.get_process_id(), stem, _file_counter])
	var file: FileAccess = FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return body
	file.store_string(text)
	file.close()
	payload_files_written += 1
	return {"$file": path}


## True when a message value is a payload file reference.
static func is_payload_file(value: Variant) -> bool:
	if not value is Dictionary:
		return false
	var dict: Dictionary = value
	return dict.size() == 1 and dict.get("$file") is String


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
