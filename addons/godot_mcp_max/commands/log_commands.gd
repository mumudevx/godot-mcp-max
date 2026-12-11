@tool
extends RefCounted
## Log tools: get_output_log, get_editor_errors, clear_output.
##
## They read the plugin's log buffer (core/log_buffer.gd): everything the
## editor process logs through the engine's logger, plus the running game's
## output read from its log file (core/game_log.gd), which is polled first.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const LogBuffer := preload("res://addons/godot_mcp_max/core/log_buffer.gd")
const GameLog := preload("res://addons/godot_mcp_max/core/game_log.gd")
const EditorUi := preload("res://addons/godot_mcp_max/core/editor_ui.gd")

const KINDS: PackedStringArray = ["message", "warning", "error"]
const SOURCES: PackedStringArray = ["editor", "game", "all"]
const MAX_LIMIT: int = 2000
const MAX_STACK_FRAMES: int = 32

var _log_buffer: LogBuffer = null
var _game_log: GameLog = null
var _ansi_re: RegEx = RegEx.create_from_string("\\x1b\\[[0-9;?]*[ -/]*[@-~]")


func _init(log_buffer: LogBuffer, game_log: GameLog) -> void:
	_log_buffer = log_buffer
	_game_log = game_log


func register(router: CommandRouter) -> void:
	router.register("get_output_log", get_output_log)
	router.register("get_editor_errors", get_editor_errors)
	router.register("clear_output", clear_output)


static func _since(params: Dictionary) -> Variant:
	return Params.optional_int(params, "since", 0, 0, 1 << 52)


func _clean(text: String) -> String:
	return _ansi_re.sub(text, "", true)


func _entry(raw: Dictionary) -> Dictionary:
	var out: Dictionary = {
		"seq": raw["seq"],
		"time": raw.get("unix_msec", 0),
		"kind": raw.get("kind", "message"),
		"source": raw.get("source", LogBuffer.SOURCE_EDITOR),
		"text": _clean(str(raw.get("text", ""))),
	}
	var file: String = str(raw.get("file", ""))
	var line: int = raw.get("line", 0)
	var function: String = str(raw.get("function", ""))
	# push_error() and engine errors raised by a script carry the C++
	# location; the script frame that caused them is what a caller needs.
	if not file.begins_with("res://"):
		var frames: Array = raw.get("backtrace", [])
		if not frames.is_empty() and frames[0] is Dictionary:
			var top: Dictionary = frames[0]
			if str(top.get("file", "")).begins_with("res://"):
				if not file.is_empty():
					out["engine_location"] = "%s:%d" % [file, line]
				file = str(top["file"])
				line = top.get("line", 0)
				function = str(top.get("function", ""))
	if not file.is_empty():
		out["file"] = file
		out["line"] = line
	if not function.is_empty():
		out["function"] = function
	return out


# --- get_output_log ----------------------------------------------------------


## Returns {"entries", "next", "truncated", "dropped", "game_log"}.
func get_output_log(params: Dictionary) -> Variant:
	var since: Variant = _since(params)
	if since is Errors.McpError:
		return since
	var kinds: Variant = Params.optional_string_array(params, "kinds", KINDS, KINDS.size())
	if kinds is Errors.McpError:
		return kinds
	var kind_list: PackedStringArray = kinds
	if kind_list.is_empty():
		return Errors.invalid_params("kinds must name at least one of %s; leave it out for all." % ", ".join(KINDS))
	for kind: String in kind_list:
		if not KINDS.has(kind):
			return Errors.invalid_params("Unknown kind %s; kinds are %s." % [kind, ", ".join(KINDS)], "", {"allowed": Array(KINDS)})
	var source: Variant = Params.optional_enum(params, "source", "all", SOURCES)
	if source is Errors.McpError:
		return source
	var contains: Variant = Params.optional_string(params, "contains", "")
	if contains is Errors.McpError:
		return contains
	var limit: Variant = Params.optional_int(params, "limit", 200, 1, MAX_LIMIT)
	if limit is Errors.McpError:
		return limit
	var tail: Variant = Params.optional_bool(params, "tail", true)
	if tail is Errors.McpError:
		return tail
	if _game_log != null:
		await _game_log.settle()
	var since_seq: int = since
	var data: Dictionary = _log_buffer.get_since(since_seq)
	var wanted_kinds: PackedStringArray = kinds
	var needle: String = str(contains).to_lower()
	var matching: Array = []
	for raw: Dictionary in data["entries"]:
		if not wanted_kinds.has(str(raw.get("kind", "message"))):
			continue
		if source != "all" and str(raw.get("source", LogBuffer.SOURCE_EDITOR)) != source:
			continue
		var entry: Dictionary = _entry(raw)
		if not needle.is_empty() and not str(entry["text"]).to_lower().contains(needle):
			continue
		matching.append(entry)
	var max_items: int = limit
	var truncated: bool = matching.size() > max_items
	var latest: int = data["latest"]
	var next: int = latest
	var entries: Array = matching
	if truncated:
		if tail == true:
			entries = matching.slice(matching.size() - max_items)
		else:
			entries = matching.slice(0, max_items)
			next = entries[entries.size() - 1]["seq"]
	return {
		"entries": entries,
		"next": next,
		"truncated": truncated,
		"dropped": data["dropped"],
		"game_log": _game_log_state(),
	}


func _game_log_state() -> String:
	if _game_log == null or not _game_log.available():
		return "unavailable"
	return "file"


# --- get_editor_errors -------------------------------------------------------


## Returns {"errors": [{"seq", "time", "kind", "source", "text", "file"?,
## "line"?, "function"?, "stack"?, "count"}], "next", "truncated",
## "dropped"}.
func get_editor_errors(params: Dictionary) -> Variant:
	var since: Variant = _since(params)
	if since is Errors.McpError:
		return since
	var warnings: Variant = Params.optional_bool(params, "include_warnings", true)
	if warnings is Errors.McpError:
		return warnings
	var limit: Variant = Params.optional_int(params, "limit", 100, 1, MAX_LIMIT)
	if limit is Errors.McpError:
		return limit
	if _game_log != null:
		await _game_log.settle()
	var since_seq: int = since
	var data: Dictionary = _log_buffer.get_since(since_seq)
	var folded: Array = []
	for raw: Dictionary in data["entries"]:
		var kind: String = str(raw.get("kind", "message"))
		if kind != "error" and not (kind == "warning" and warnings == true):
			continue
		var entry: Dictionary = _entry(raw)
		var frames: Array = raw.get("backtrace", [])
		if not frames.is_empty():
			entry["stack"] = frames.slice(0, MAX_STACK_FRAMES)
		if not folded.is_empty():
			var last: Dictionary = folded[folded.size() - 1]
			if _same(last, entry):
				var count: int = last["count"]
				last["count"] = count + 1
				last["last_seq"] = entry["seq"]
				continue
		entry["count"] = 1
		folded.append(entry)
	var max_items: int = limit
	var truncated: bool = folded.size() > max_items
	var errors: Array = folded.slice(folded.size() - max_items) if truncated else folded
	return {"errors": errors, "next": data["latest"], "truncated": truncated, "dropped": data["dropped"]}


static func _same(a: Dictionary, b: Dictionary) -> bool:
	for key: String in ["kind", "source", "text", "file", "line", "function"]:
		if a.get(key) != b.get(key):
			return false
	return true


# --- clear_output ------------------------------------------------------------


## Returns {"cleared_entries", "panel_cleared", "next"}.
func clear_output(_params: Dictionary) -> Variant:
	if _game_log != null:
		_game_log.skip_to_end()
	var cleared: int = _log_buffer.clear()
	var panel: bool = EditorUi.clear_output_panel()
	return {"cleared_entries": cleared, "panel_cleared": panel, "next": _log_buffer.get_since(1 << 62)["latest"]}
