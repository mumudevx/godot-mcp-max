extends Logger
## Keeps the newest log entries of the game for the runtime commands:
## execute_game_script collects the prints and errors of its code, and a
## stop in the debugger is reported with the latest error.
##
## Added with OS.add_logger() by runtime/game_commands.gd only while the
## bridge is active. The engine may call a logger from any thread, so the
## buffer is guarded by a mutex.

const MAX_ENTRIES: int = 1000

var _mutex: Mutex = Mutex.new()
var _entries: Array[Dictionary] = []
var _seq: int = 0


func _log_message(message: String, error: bool) -> void:
	var text: String = message.trim_suffix("\n")
	_add({"kind": "message", "text": text, "stderr": error})


func _log_error(function: String, file: String, line: int, code: String, rationale: String, _editor_notify: bool, error_type: int, script_backtraces: Array[ScriptBacktrace]) -> void:
	var text: String = rationale if not rationale.is_empty() else code
	var frames: Array = []
	for backtrace: ScriptBacktrace in script_backtraces:
		for i: int in backtrace.get_frame_count():
			frames.append({
				"file": backtrace.get_frame_file(i),
				"line": backtrace.get_frame_line(i),
				"function": backtrace.get_frame_function(i),
			})
	_add({
		"kind": "warning" if error_type == ERROR_TYPE_WARNING else "error",
		"text": text,
		"file": file,
		"line": line,
		"function": function,
		"backtrace": frames,
	})


func _add(entry: Dictionary) -> void:
	_mutex.lock()
	_seq += 1
	entry["seq"] = _seq
	_entries.append(entry)
	if _entries.size() > MAX_ENTRIES:
		_entries = _entries.slice(_entries.size() - MAX_ENTRIES)
	_mutex.unlock()


## The sequence number of the newest entry (0 before the first).
func latest() -> int:
	_mutex.lock()
	var value: int = _seq
	_mutex.unlock()
	return value


## Entries newer than seq, oldest first.
func since(seq: int) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	_mutex.lock()
	for entry: Dictionary in _entries:
		var entry_seq: int = entry["seq"]
		if entry_seq > seq:
			out.append(entry.duplicate(true))
	_mutex.unlock()
	return out


## The newest error entry as {"message", "file", "line", "function"}, or
## null.
func last_error() -> Variant:
	_mutex.lock()
	var found: Variant = null
	for i: int in range(_entries.size() - 1, -1, -1):
		var entry: Dictionary = _entries[i]
		if entry["kind"] == "error" and entry.has("file"):
			found = {"message": entry["text"], "file": entry["file"], "line": entry["line"], "function": entry["function"]}
			break
	_mutex.unlock()
	return found
