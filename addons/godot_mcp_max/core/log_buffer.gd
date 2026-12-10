@tool
extends Logger
## Captures engine and script output into a ring buffer.
##
## Registered with OS.add_logger(). The engine may call the _log_* methods
## from any thread, so every access to the buffer holds the mutex. Nothing in
## this script may print, or it would call itself.

const CAPACITY: int = 2000

var _mutex: Mutex = Mutex.new()
var _entries: Array[Dictionary] = []
## Index in _entries where the oldest entry lives once the buffer is full.
var _head: int = 0
## Sequence number of the most recent entry; the first entry gets 1.
var _seq: int = 0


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
## oldest first, plus the latest sequence number.
func get_since(since: int) -> Dictionary:
	_mutex.lock()
	var out: Array = []
	var count: int = _entries.size()
	for i: int in count:
		var entry: Dictionary = _entries[(_head + i) % count]
		var seq: int = entry["seq"]
		if seq > since:
			out.append(entry.duplicate())
	var latest: int = _seq
	_mutex.unlock()
	return {"entries": out, "latest": latest}


func _push(entry: Dictionary) -> void:
	_mutex.lock()
	_seq += 1
	entry["seq"] = _seq
	entry["time_msec"] = Time.get_ticks_msec()
	if _entries.size() < CAPACITY:
		_entries.append(entry)
	else:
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
