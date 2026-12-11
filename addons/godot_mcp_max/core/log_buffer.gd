@tool
extends Logger
## Captures engine and script output into a ring buffer.
##
## Registered with OS.add_logger(). The engine may call the _log_* methods
## from any thread, so every access to the buffer holds the mutex. Nothing in
## this script may print, or it would call itself.
##
## Every entry has a source: "editor" for what the editor process logs, and
## "game" for lines read from the running game's log file (core/game_log.gd
## adds those with push_external()).
##
## clear() hides the entries logged so far from get_since() without deleting
## them, so the test harness (internal.get_logs) can still see every error a
## session logged. A capture diverts the entries the capturing thread logs
## into a private list instead of the buffer: the diagnostics fallback uses
## it to compile a throwaway script without leaving its errors in the log.

const CAPACITY: int = 2000
const SOURCE_EDITOR: String = "editor"
const SOURCE_GAME: String = "game"

var _mutex: Mutex = Mutex.new()
var _entries: Array[Dictionary] = []
## Index in _entries where the oldest entry lives once the buffer is full.
var _head: int = 0
## Sequence number of the most recent entry; the first entry gets 1.
var _seq: int = 0
## Highest sequence number pushed out of the ring by newer entries.
var _evicted_through: int = 0
## Entries up to this sequence number were cleared by clear().
var _cleared_through: int = 0
## Thread that captures, or -1; and the entries it logged meanwhile.
var _capture_thread: int = -1
var _captured: Array[Dictionary] = []


func _log_message(message: String, error: bool) -> void:
	var entry: Dictionary = {
		"kind": "message",
		"text": message.trim_suffix("\n"),
		"stderr": error,
	}
	_push(entry)


func _log_error(
	function: String,
	file: String,
	line: int,
	code: String,
	rationale: String,
	_editor_notify: bool,
	error_type: int,
	script_backtraces: Array[ScriptBacktrace]
) -> void:
	var text: String = rationale if not rationale.is_empty() else code
	var entry: Dictionary = {
		"kind": "warning" if error_type == ERROR_TYPE_WARNING else "error",
		"text": text,
		"code": code,
		"file": file,
		"line": line,
		"function": function,
		"error_type": _error_type_name(error_type),
	}
	if not script_backtraces.is_empty():
		var frames: Array = []
		for bt: ScriptBacktrace in script_backtraces:
			if bt == null:
				continue
			for i: int in bt.get_frame_count():
				frames.append({
					"file": bt.get_frame_file(i),
					"line": bt.get_frame_line(i),
					"function": bt.get_frame_function(i),
				})
		entry["backtrace"] = frames
	_push(entry)


## Returns every buffered entry with a sequence number greater than since,
## oldest first, plus the latest sequence number and the number of entries
## after since that were lost because the ring wrapped ("dropped"). Entries
## hidden by clear() are left out unless include_cleared is set.
func get_since(since: int, include_cleared: bool = false) -> Dictionary:
	_mutex.lock()
	var floor_seq: int = since if include_cleared else maxi(since, _cleared_through)
	var out: Array = []
	var count: int = _entries.size()
	for i: int in count:
		var entry: Dictionary = _entries[(_head + i) % count]
		var seq: int = entry["seq"]
		if seq > floor_seq:
			out.append(entry.duplicate(true))
	var latest: int = _seq
	var dropped: int = maxi(0, _evicted_through - floor_seq)
	_mutex.unlock()
	return {"entries": out, "latest": latest, "dropped": dropped}


## Hides every entry logged so far from get_since(). Returns how many visible
## entries were hidden.
func clear() -> int:
	_mutex.lock()
	var hidden: int = 0
	for entry: Dictionary in _entries:
		var seq: int = entry["seq"]
		if seq > _cleared_through:
			hidden += 1
	_cleared_through = _seq
	_mutex.unlock()
	return hidden


## Adds an entry that did not come through the engine's logger (game output).
## The entry needs "kind" and "text" and should name its "source".
func push_external(entry: Dictionary) -> void:
	_push(entry, true)


## From now on, entries the calling thread logs go to a private list instead
## of the buffer, until end_capture(). One capture at a time.
func begin_capture() -> void:
	_mutex.lock()
	_capture_thread = OS.get_thread_caller_id()
	_captured = []
	_mutex.unlock()


## Ends the capture and returns the entries it diverted.
func end_capture() -> Array[Dictionary]:
	_mutex.lock()
	var out: Array[Dictionary] = _captured
	_captured = []
	_capture_thread = -1
	_mutex.unlock()
	return out


func _push(entry: Dictionary, external: bool = false) -> void:
	_mutex.lock()
	if not external and _capture_thread != -1 and OS.get_thread_caller_id() == _capture_thread:
		_captured.append(entry)
		_mutex.unlock()
		return
	_seq += 1
	entry["seq"] = _seq
	entry["time_msec"] = Time.get_ticks_msec()
	entry["unix_msec"] = int(Time.get_unix_time_from_system() * 1000.0)
	if not entry.has("source"):
		entry["source"] = SOURCE_EDITOR
	if _entries.size() < CAPACITY:
		_entries.append(entry)
	else:
		var old_seq: int = _entries[_head]["seq"]
		_evicted_through = maxi(_evicted_through, old_seq)
		_entries[_head] = entry
		_head = (_head + 1) % CAPACITY
	_mutex.unlock()


static func _error_type_name(error_type: int) -> String:
	match error_type:
		ERROR_TYPE_WARNING:
			return "warning"
		ERROR_TYPE_SCRIPT:
			return "script"
		ERROR_TYPE_SHADER:
			return "shader"
		_:
			return "error"
