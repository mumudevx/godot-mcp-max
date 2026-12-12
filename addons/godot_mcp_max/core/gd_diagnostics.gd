@tool
extends RefCounted
## Parse errors and analyzer warnings of GDScript source, for a file on disk
## or for text that is not written anywhere.
##
## Two backends, chosen per call:
##
## 1. The editor's own GDScript language server (LSP), when this editor runs
##    one. The plugin connects to it like any LSP client and sends
##    textDocument/didOpen with the text, then didClose in the same packet.
##    The server answers with textDocument/publishDiagnostics: errors and
##    warnings with line and column, warnings following the project's
##    debug/gdscript/warnings/* settings (verified on Godot 4.7.2: a warning
##    set to "error" comes back as an error ending in "(Warning treated as
##    error.)", one set to "ignore" does not come back). Nothing is compiled,
##    no live script is touched, and nothing is written to the Output panel
##    except the server's own "[LSP] Connection Taken" line, once per editor
##    session because the connection is kept open. Since Godot 4.6 the server
##    keeps documents per client, so other clients (an external code editor)
##    are not affected; on 4.5 the document state is shared (not verified
##    here). The plugin never sends "initialize": in Godot 4.7.2 it makes the
##    server parse every script of the project and log an error for each one
##    that does not compile. didOpen works without it.
##
##    The server listens on the port of the editor setting
##    network/language_server/remote_port (default 6005), or the one given
##    with --lsp-port. When another editor already holds that port, this
##    editor's server does not start and the port belongs to the other
##    editor. The connection is therefore checked once: the probe text
##    preloads a file that exists only in this project (a throwaway file in
##    .godot/mcp_max/); another project's server reports it missing.
##
## 2. A throwaway GDScript compiled with reload(), when no language server of
##    this editor answers. Its path is a stand-in next to the real file
##    (SCRATCH_NAME in the same folder; never written), so relative preloads
##    resolve as for the real file. Not the real path: compiling a script
##    whose path has no script in GDScript's cache puts it in that cache, and
##    ResourceLoader.load of the real file then returned the throwaway text
##    (so a script tab opened later showed it instead of the file). The
##    class_name of the file's own global class is left out of the text,
##    since the stand-in would hide that class. It reports errors only, with
##    line numbers but no columns; analyzer warnings are not available this
##    way. The engine prints the errors to the Output panel; the plugin keeps
##    them out of its own log buffer with a capture. Static initialisers of a
##    @tool script run when it compiles, as they do when the editor loads it.
##
## Calls are serialised: one diagnosis at a time.

const LogBuffer := preload("res://addons/godot_mcp_max/core/log_buffer.gd")
const LaunchArgs := preload("res://addons/godot_mcp_max/core/launch_args.gd")

const BACKEND_LSP: String = "language_server"
const BACKEND_COMPILE: String = "compile"
## File name of the stand-in path of a compile diagnosis (see above).
const SCRATCH_NAME: String = ".godot_mcp_max_check.gd"
const DEFAULT_PORT: int = 6005
const CONNECT_TIMEOUT_MS: int = 5000
const REPLY_TIMEOUT_MS: int = 10000
## After the language server was found unavailable, try again after this.
const RETRY_AFTER_MS: int = 15000
const PROBE_DIR: String = "res://.godot/mcp_max"
const MAX_HEADER_BYTES: int = 4096

enum State { UNKNOWN, READY, UNAVAILABLE }

## Test hook: "" (automatic), BACKEND_LSP or BACKEND_COMPILE.
var forced_backend: String = ""

var _log_buffer: LogBuffer = null
var _peer: StreamPeerTCP = null
var _state: State = State.UNKNOWN
var _reason: String = ""
var _retry_at: int = 0
var _port: int = 0
var _buffer: PackedByteArray = PackedByteArray()
var _busy: bool = false
var _document_counter: int = 0
## True when the last request found the connection broken or closed.
var _connection_lost: bool = false


func _init(log_buffer: LogBuffer) -> void:
	_log_buffer = log_buffer


func close() -> void:
	if _peer != null:
		_peer.disconnect_from_host()
	_peer = null
	_state = State.UNKNOWN


## {"state", "port", "reason"} for tests and reports.
func status() -> Dictionary:
	return {
		"state": ["unknown", "ready", "unavailable"][_state],
		"port": _port,
		"reason": _reason,
		"forced_backend": forced_backend,
	}


## Diagnoses text as the script at path (a res:// path; the file need not
## exist). Returns {"valid": bool, "errors": [{"line", "column"?,
## "message"}], "warnings": [{"line", "column"?, "code", "message"}],
## "backend", "warnings_checked": bool, "fallback_reason"?}.
func diagnose(path: String, text: String) -> Dictionary:
	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	while _busy:
		await tree.process_frame
	_busy = true
	var result: Variant = null
	var reason: String = ""
	if forced_backend != BACKEND_COMPILE:
		var ready: bool = await _ensure_connection()
		if ready:
			result = await _lsp_diagnose(path, text)
			if result == null and _connection_lost:
				# The server dropped a connection that was ready (it restarts
				# when editor settings change, for one): connect again once.
				_state = State.UNKNOWN
				_retry_at = 0
				ready = await _ensure_connection()
				if ready:
					result = await _lsp_diagnose(path, text)
			if result == null:
				reason = _reason
		else:
			reason = _reason
	if result == null:
		result = _compile_diagnose(path, text)
		if not reason.is_empty():
			var compiled: Dictionary = result
			compiled["fallback_reason"] = reason
	_busy = false
	var out: Dictionary = result
	return out


# --- language server ---------------------------------------------------------


func _configured_port() -> int:
	var override: String = LaunchArgs.value_of("--lsp-port")
	if override.is_valid_int():
		return override.to_int()
	var settings: EditorSettings = EditorInterface.get_editor_settings()
	if settings != null and settings.has_setting("network/language_server/remote_port"):
		var value: Variant = settings.get_setting("network/language_server/remote_port")
		if value is int:
			return value
	return DEFAULT_PORT


func _mark_unavailable(reason: String) -> void:
	_state = State.UNAVAILABLE
	_reason = reason
	_retry_at = Time.get_ticks_msec() + RETRY_AFTER_MS
	if _peer != null:
		_peer.disconnect_from_host()
	_peer = null
	_buffer = PackedByteArray()


## Connects and checks the server once. Returns true when it is ready.
func _ensure_connection() -> bool:
	if _state == State.READY and _peer != null:
		_peer.poll()
		if _peer.get_status() == StreamPeerTCP.STATUS_CONNECTED:
			return true
		_state = State.UNKNOWN
	if _state == State.UNAVAILABLE and Time.get_ticks_msec() < _retry_at:
		return false
	if Engine.get_singleton_list().find("GDScriptLanguageProtocol") == -1:
		_mark_unavailable("This editor has no GDScript language server.")
		return false
	_port = _configured_port()
	_buffer = PackedByteArray()
	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	var deadline: int = Time.get_ticks_msec() + CONNECT_TIMEOUT_MS
	# A refused connection is tried again until the deadline: right after the
	# editor starts, on a slow machine, its server may not listen yet.
	while true:
		_peer = StreamPeerTCP.new()
		if _peer.connect_to_host("127.0.0.1", _port) != OK:
			_mark_unavailable("Could not connect to the GDScript language server on port %d." % _port)
			return false
		_peer.poll()
		while _peer.get_status() == StreamPeerTCP.STATUS_CONNECTING and Time.get_ticks_msec() < deadline:
			await tree.process_frame
			_peer.poll()
		if _peer.get_status() != StreamPeerTCP.STATUS_ERROR or Time.get_ticks_msec() >= deadline:
			break
		_peer.disconnect_from_host()
		await tree.create_timer(0.1).timeout
	if _peer.get_status() != StreamPeerTCP.STATUS_CONNECTED:
		_mark_unavailable("No GDScript language server is listening on port %d." % _port)
		return false
	if not await _probe_identity():
		return false
	_state = State.READY
	_reason = ""
	return true


## True when the server on the port is this editor's own: it can see a file
## that exists only in this project.
func _probe_identity() -> bool:
	var token: String = Crypto.new().generate_random_bytes(8).hex_encode()
	var marker: String = "%s/lsp_probe_%s.tres" % [PROBE_DIR, token]
	DirAccess.make_dir_recursive_absolute(PROBE_DIR)
	var file: FileAccess = FileAccess.open(marker, FileAccess.WRITE)
	if file == null:
		_mark_unavailable("Could not write the language server probe file %s." % marker)
		return false
	file.store_string("[gd_resource type=\"Resource\" format=3]\n\n[resource]\n")
	file.close()
	var probe_path: String = "%s/lsp_probe_%s.gd" % [PROBE_DIR, token]
	var reply: Variant = await _lsp_request(probe_path, "extends RefCounted\nconst _PROBE = preload(\"%s\")\n" % marker)
	DirAccess.remove_absolute(marker)
	if reply == null:
		if _state != State.UNAVAILABLE:
			_mark_unavailable("The GDScript language server on port %d did not answer." % _port)
		return false
	var diagnostics: Array = reply
	var foreign: bool = false
	for item: Variant in diagnostics:
		if item is Dictionary:
			var diag: Dictionary = item
			if str(diag.get("message", "")).contains(token):
				foreign = true
	if foreign:
		_mark_unavailable("The GDScript language server on port %d belongs to another editor (another project)." % _port)
		return false
	return true


func _lsp_diagnose(path: String, text: String) -> Variant:
	var reply: Variant = await _lsp_request(path, text)
	if reply == null:
		if _state != State.UNAVAILABLE:
			_mark_unavailable("The GDScript language server did not answer within %d ms." % REPLY_TIMEOUT_MS)
		return null
	var errors: Array = []
	var warnings: Array = []
	var diagnostics: Array = reply
	for item: Variant in diagnostics:
		if not item is Dictionary:
			continue
		var diag: Dictionary = item
		var message: String = str(diag.get("message", ""))
		var line: int = 0
		var column: int = 0
		var range_value: Variant = diag.get("range")
		if range_value is Dictionary:
			var range_dict: Dictionary = range_value
			var start_value: Variant = range_dict.get("start")
			if start_value is Dictionary:
				var start: Dictionary = start_value
				var start_line: float = start.get("line", 0)
				var start_column: float = start.get("character", 0)
				line = int(start_line) + 1
				column = int(start_column) + 1
		var severity_value: float = diag.get("severity", 1)
		var severity: int = int(severity_value)
		if severity == 1:
			var error: Dictionary = {"line": line, "column": column, "message": message}
			# The analyzer reports some errors twice at the same place.
			if not errors.has(error):
				errors.append(error)
		else:
			var code: String = ""
			if message.begins_with("("):
				var close_at: int = message.find("): ")
				if close_at != -1:
					code = message.substr(1, close_at - 1).to_lower()
					message = message.substr(close_at + 3)
			var warning: Dictionary = {"line": line, "column": column, "code": code, "message": message}
			if not warnings.has(warning):
				warnings.append(warning)
	return {
		"valid": errors.is_empty(),
		"errors": errors,
		"warnings": warnings,
		"backend": BACKEND_LSP,
		"warnings_checked": true,
	}


## Sends didOpen and didClose for path with text and returns the diagnostics
## array the server publishes for it, or null on a timeout or a broken
## connection.
func _lsp_request(path: String, text: String) -> Variant:
	_document_counter += 1
	var uri: String = file_uri(path)
	var open_message: Dictionary = {
		"jsonrpc": "2.0",
		"method": "textDocument/didOpen",
		"params": {"textDocument": {"uri": uri, "languageId": "gdscript", "version": _document_counter, "text": text}},
	}
	var close_message: Dictionary = {
		"jsonrpc": "2.0",
		"method": "textDocument/didClose",
		"params": {"textDocument": {"uri": uri}},
	}
	var packet: PackedByteArray = _frame(open_message)
	packet.append_array(_frame(close_message))
	_connection_lost = false
	if _peer.put_data(packet) != OK:
		_connection_lost = true
		_mark_unavailable("The connection to the GDScript language server broke.")
		return null
	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	var deadline: int = Time.get_ticks_msec() + REPLY_TIMEOUT_MS
	var wanted: String = uri.uri_decode()
	while Time.get_ticks_msec() < deadline:
		await tree.process_frame
		_peer.poll()
		if _peer.get_status() != StreamPeerTCP.STATUS_CONNECTED:
			_connection_lost = true
			_mark_unavailable("The GDScript language server closed the connection.")
			return null
		for message: Variant in _read_messages():
			if not message is Dictionary:
				continue
			var dict: Dictionary = message
			if dict.get("method") != "textDocument/publishDiagnostics":
				continue
			var params: Variant = dict.get("params")
			if not params is Dictionary:
				continue
			var params_dict: Dictionary = params
			if str(params_dict.get("uri", "")).uri_decode() != wanted:
				continue
			var diagnostics: Variant = params_dict.get("diagnostics")
			return diagnostics if diagnostics is Array else []
	return null


## The file:// URI of a res:// path, encoded the way the Godot language server
## encodes the URIs it publishes.
static func file_uri(path: String) -> String:
	var absolute: String = ProjectSettings.globalize_path(path).lstrip("/")
	var parts: PackedStringArray = PackedStringArray()
	for part: String in absolute.split("/"):
		parts.append(part.uri_encode())
	return "file:///" + "/".join(parts)


static func _frame(message: Dictionary) -> PackedByteArray:
	var body: PackedByteArray = JSON.stringify(message).to_utf8_buffer()
	var out: PackedByteArray = ("Content-Length: %d\r\n\r\n" % body.size()).to_ascii_buffer()
	out.append_array(body)
	return out


## Reads what arrived and returns the complete messages in it.
func _read_messages() -> Array:
	var available: int = _peer.get_available_bytes()
	if available > 0:
		var chunk: Array = _peer.get_data(available)
		var read_error: int = chunk[0]
		if read_error == OK:
			var data: PackedByteArray = chunk[1]
			_buffer.append_array(data)
	var out: Array = []
	while true:
		var header_end: int = _find_header_end()
		if header_end == -1:
			if _buffer.size() > MAX_HEADER_BYTES and _find_header_end() == -1:
				_buffer = PackedByteArray()
			break
		var header: String = _buffer.slice(0, header_end).get_string_from_ascii()
		var length: int = -1
		for line: String in header.split("\r\n"):
			if line.to_lower().begins_with("content-length:"):
				length = line.substr(15).strip_edges().to_int()
		if length < 0:
			_buffer = _buffer.slice(header_end + 4)
			continue
		if _buffer.size() < header_end + 4 + length:
			break
		var body: String = _buffer.slice(header_end + 4, header_end + 4 + length).get_string_from_utf8()
		_buffer = _buffer.slice(header_end + 4 + length)
		var json: JSON = JSON.new()
		if json.parse(body) == OK:
			out.append(json.data)
	return out


func _find_header_end() -> int:
	var size: int = _buffer.size()
	for i: int in range(0, size - 3):
		if _buffer[i] == 13 and _buffer[i + 1] == 10 and _buffer[i + 2] == 13 and _buffer[i + 3] == 10:
			return i
	return -1


# --- compile fallback --------------------------------------------------------


func _compile_diagnose(path: String, text: String) -> Dictionary:
	var script: GDScript = GDScript.new()
	script.source_code = _without_own_class_name(path, text)
	script.set_path_cache(path.get_base_dir().path_join(SCRATCH_NAME))
	if _log_buffer != null:
		_log_buffer.begin_capture()
	var err: Error = script.reload()
	var captured: Array[Dictionary] = _log_buffer.end_capture() if _log_buffer != null else ([] as Array[Dictionary])
	var errors: Array = []
	for entry: Dictionary in captured:
		if entry.get("kind") != "error":
			continue
		var message: String = str(entry.get("text", ""))
		for prefix: String in ["Parse Error: ", "Compile Error: "]:
			message = message.trim_prefix(prefix)
		var line: int = entry.get("line", 0)
		errors.append({"line": line, "message": message})
	if err != OK and errors.is_empty():
		errors.append({"line": 0, "message": "The script failed to compile (%s)." % error_string(err)})
	return {
		"valid": err == OK and errors.is_empty(),
		"errors": errors,
		"warnings": [],
		"backend": BACKEND_COMPILE,
		"warnings_checked": false,
	}


## The analyzer takes the class_name of the file's own global class as
## hiding that class, since the throwaway script's path is not the file's.
## So the class_name of a text whose path is that class's file is left out
## (the lines stay; this backend reports no columns); names of the class then
## resolve to the global class, the same file.
static func _without_own_class_name(path: String, text: String) -> String:
	var own: Array[String] = []
	for entry: Dictionary in ProjectSettings.get_global_class_list():
		if str(entry.get("path", "")) == path:
			own.append(str(entry.get("class", "")))
	if own.is_empty():
		return text
	var re: RegEx = RegEx.new()
	re.compile("(?m)^[^#\\n\"']*?\\b(class_name[ \\t]+([A-Za-z_][A-Za-z0-9_]*)[ \\t]*)")
	var found: RegExMatch = re.search(text)
	if found == null or not own.has(found.get_string(2)):
		return text
	return text.substr(0, found.get_start(1)) + text.substr(found.get_end(1))


## False only when a diagnosis found errors (valid is false); true when the
## text compiles or the check could not decide.
static func compiles(diagnosis: Dictionary) -> bool:
	var valid: Variant = diagnosis.get("valid")
	return not (valid is bool and valid == false)
