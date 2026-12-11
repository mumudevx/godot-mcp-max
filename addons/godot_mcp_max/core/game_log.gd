@tool
extends RefCounted
## Output of the game the editor runs, read from the game's own log file.
##
## A game started from the editor prints, warns and errors to its own stdout,
## and the editor shows that only in its Output panel and debugger (no public
## API exposes it, and EditorDebuggerPlugin does not receive the "output" and
## "error" messages). Desktop games write the same text to the file named by
## the project setting debug/file_logging/log_path (default
## user://logs/godot.log) when debug/file_logging/enable_file_logging.pc is
## on (the default). The editor resolves user:// to the same folder, so the
## plugin follows that file: verified on Godot 4.7.2, every print, warning,
## error and script error of the game is there, flushed line by line, with
## "at:" lines and GDScript backtraces. The game renames the previous log
## when it starts, so a new debugger session means a new file.
##
## Not covered: games started outside the editor, projects that turn file
## logging off, and output a game prints after the editor stopped following
## it. Lines are grouped into entries: an "ERROR:", "SCRIPT ERROR:" or
## "WARNING:" line takes the indented "at:" and backtrace lines after it.
##
## A parse or compile error in a script the game loads is not printed: the
## game sends it to the debugger as the reason it stopped. Those come from the
## debugger's break signals (see core/editor_ui.gd), with the script location
## from the stack dump that follows. An error that arrives both ways is
## logged once.

const LogBuffer := preload("res://addons/godot_mcp_max/core/log_buffer.gd")
const GameSession := preload("res://addons/godot_mcp_max/core/game_session.gd")
const EditorUi := preload("res://addons/godot_mcp_max/core/editor_ui.gd")

## A pending error waits this long for its continuation lines.
const PENDING_MS: int = 500
const MAX_READ_BYTES: int = 4 * 1024 * 1024

var _log_buffer: LogBuffer = null
var _session: GameSession = null
var _offset: int = 0
var _seen_started: int = 0
var _following: bool = false
var _partial: String = ""
var _pending: Dictionary = {}
var _pending_since: int = 0
var _location_re: RegEx = RegEx.create_from_string("^\\s+at: (.*) \\((.*):(\\d+)\\)\\s*$")
var _frame_re: RegEx = RegEx.create_from_string("^\\s+\\[\\d+\\] (.*) \\((.*):(\\d+)\\)\\s*$")
## Errors logged in the current run, by text, file and line, so an error that
## arrives from the log file and from the debugger is logged once.
var _run_keys: Dictionary[String, bool] = {}
## The reason of a debugger break waiting for its stack dump.
var _break_reason: String = ""
var _watched: Dictionary[int, bool] = {}


func _init(log_buffer: LogBuffer, session: GameSession) -> void:
	_log_buffer = log_buffer
	_session = session


static func log_path() -> String:
	var path: String = str(ProjectSettings.get_setting("debug/file_logging/log_path", "user://logs/godot.log"))
	return path


static func enabled() -> bool:
	var on: Variant = ProjectSettings.get_setting("debug/file_logging/enable_file_logging.pc", ProjectSettings.get_setting("debug/file_logging/enable_file_logging", false))
	return on == true


## True when game output can be read this way in this project.
func available() -> bool:
	return enabled()


## Reads what the game wrote since the last poll into the log buffer.
func poll() -> void:
	if _log_buffer == null or _session == null:
		return
	_sync_run()
	_watch_debuggers()
	if not _following:
		return
	var path: String = log_path()
	var file: FileAccess = FileAccess.open(path, FileAccess.READ)
	if file != null:
		var length: int = file.get_length()
		if length < _offset:
			_offset = 0
			_partial = ""
		if length > _offset:
			file.seek(_offset)
			var count: int = mini(length - _offset, MAX_READ_BYTES)
			var bytes: PackedByteArray = file.get_buffer(count)
			_offset += bytes.size()
			_consume(bytes.get_string_from_utf8())
		file.close()
	var running: bool = _session.any_active()
	if not _pending.is_empty() and (not running or Time.get_ticks_msec() - _pending_since > PENDING_MS):
		_flush_pending()
	if not running and not _partial.is_empty():
		_add_line(_partial)
		_partial = ""
		_flush_pending()


## Polls, and when the newest game error is still waiting for its location
## and backtrace lines, keeps polling until it has been pushed (at most a
## little over PENDING_MS). Lets a caller read an error the game printed a
## moment ago.
func settle() -> void:
	poll()
	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	var deadline: int = Time.get_ticks_msec() + PENDING_MS + 100
	while tree != null and not _pending.is_empty() and Time.get_ticks_msec() < deadline:
		await tree.process_frame
		poll()


## Starts following a new log file when a new game run has started.
func _sync_run() -> void:
	if _session == null or _session.started_count == _seen_started:
		return
	# A new game run: its log file starts from the beginning.
	_flush_pending()
	_seen_started = _session.started_count
	_offset = 0
	_partial = ""
	_following = true
	_run_keys.clear()


## Forgets what was read so far; later polls start at the current end.
func skip_to_end() -> void:
	poll()
	_flush_pending()


func _consume(text: String) -> void:
	var combined: String = _partial + text
	var lines: PackedStringArray = combined.split("\n")
	_partial = lines[lines.size() - 1]
	for i: int in lines.size() - 1:
		_add_line(lines[i].trim_suffix("\r"))


func _add_line(line: String) -> void:
	if not _pending.is_empty():
		var location: RegExMatch = _location_re.search(line)
		if location != null:
			if not _pending.has("file"):
				_pending["function"] = location.get_string(1)
				_pending["file"] = location.get_string(2)
				_pending["line"] = location.get_string(3).to_int()
			return
		if line.strip_edges() == "GDScript backtrace (most recent call first):":
			return
		var frame: RegExMatch = _frame_re.search(line)
		if frame != null:
			var frames: Array = _pending.get("backtrace", [])
			frames.append({"function": frame.get_string(1), "file": frame.get_string(2), "line": frame.get_string(3).to_int()})
			_pending["backtrace"] = frames
			return
		_flush_pending()
	if line.strip_edges().is_empty() or line.begins_with("Godot Engine v"):
		return
	var kind: String = ""
	var text: String = line
	for prefix: String in ["USER SCRIPT ERROR: ", "USER ERROR: ", "SCRIPT ERROR: ", "ERROR: "]:
		if line.begins_with(prefix):
			kind = "error"
			text = line.substr(prefix.length())
			break
	if kind.is_empty():
		for prefix: String in ["USER SCRIPT WARNING: ", "USER WARNING: ", "SCRIPT WARNING: ", "WARNING: "]:
			if line.begins_with(prefix):
				kind = "warning"
				text = line.substr(prefix.length())
				break
	if kind.is_empty():
		_log_buffer.push_external({"kind": "message", "text": line, "source": LogBuffer.SOURCE_GAME})
		return
	_pending = {"kind": kind, "text": text, "source": LogBuffer.SOURCE_GAME}
	_pending_since = Time.get_ticks_msec()


func _flush_pending() -> void:
	if _pending.is_empty():
		return
	var entry: Dictionary = _pending
	_pending = {}
	# A script location in the backtrace is more useful than the engine's C++
	# location of push_error() and friends.
	var frames: Array = entry.get("backtrace", [])
	if not frames.is_empty() and not str(entry.get("file", "")).begins_with("res://"):
		var top: Dictionary = frames[0]
		entry["function"] = top["function"]
		entry["file"] = top["file"]
		entry["line"] = top["line"]
	if _seen_before(entry):
		return
	_log_buffer.push_external(entry)


static func _key(entry: Dictionary) -> String:
	return "%s|%s|%s" % [entry.get("text", ""), entry.get("file", ""), entry.get("line", 0)]


## True when an error with the same text and location was logged in this
## run; otherwise remembers it.
func _seen_before(entry: Dictionary) -> bool:
	if entry.get("kind") != "error":
		return false
	var key: String = _key(entry)
	if _run_keys.has(key):
		return true
	_run_keys[key] = true
	return false


func _watch_debuggers() -> void:
	for debugger: Node in EditorUi.script_debuggers():
		var id: int = debugger.get_instance_id()
		if _watched.has(id):
			continue
		_watched[id] = true
		if debugger.has_signal("breaked") and debugger.has_signal("stack_dump"):
			debugger.connect("breaked", _on_breaked)
			debugger.connect("stack_dump", _on_stack_dump)


func _on_breaked(really_did: bool, _can_debug: bool, reason: String, has_stack_dump: bool) -> void:
	if not really_did or reason.strip_edges().is_empty():
		return
	_sync_run()
	if has_stack_dump:
		_break_reason = reason
	else:
		_push_break(reason, [])


func _on_stack_dump(frames: Array) -> void:
	if _break_reason.is_empty():
		return
	var reason: String = _break_reason
	_break_reason = ""
	_push_break(reason, frames)


func _push_break(reason: String, frames: Array) -> void:
	# What the log file already holds is read first, so a runtime error the
	# game also printed is not logged twice.
	poll()
	_flush_pending()
	var entry: Dictionary = {"kind": "error", "text": reason, "source": LogBuffer.SOURCE_GAME}
	var backtrace: Array = []
	for item: Variant in frames:
		if item is Dictionary:
			var frame: Dictionary = item
			backtrace.append({"function": str(frame.get("function", "")), "file": str(frame.get("file", "")), "line": frame.get("line", 0)})
	if not backtrace.is_empty():
		var top: Dictionary = backtrace[0]
		entry["file"] = top["file"]
		entry["line"] = top["line"]
		entry["function"] = top["function"]
		entry["backtrace"] = backtrace
	if _seen_before(entry):
		return
	_log_buffer.push_external(entry)
