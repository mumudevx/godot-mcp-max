@tool
extends Node
## Local WebSocket server for MCP clients.
##
## Listens on 127.0.0.1 only. Every connection must authenticate with a
## `hello` frame carrying the token from the endpoint file within
## HELLO_TIMEOUT_MSEC; until then no request is dispatched. After that, each
## text frame is one JSON request, answered by one JSON response with the same
## id. Requests run as coroutines, so several may be in flight at once.

const JsonSafe := preload("res://addons/godot_mcp_max/core/json_safe.gd")
const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")

const PROTOCOL: int = 1
const BIND_ADDRESS: String = "127.0.0.1"
const AUTO_PORT_FIRST: int = 6570
const AUTO_PORT_LAST: int = 6589
const HELLO_TIMEOUT_SECONDS: int = 3
const HELLO_TIMEOUT_MSEC: int = HELLO_TIMEOUT_SECONDS * 1000
const CLOSE_GRACE_MSEC: int = 2000
## Largest frame accepted or sent, in bytes.
const BUFFER_SIZE: int = 1 << 24

const CLOSE_GOING_AWAY: int = 1001
const CLOSE_UNAUTHORIZED: int = 4001
const CLOSE_PROTOCOL_MISMATCH: int = 4002


## Emitted when an authenticated client's connection ends, with the number
## of authenticated clients still connected.
signal client_closed(remaining: int)


class Connection:
	extends RefCounted

	var id: int = 0
	var ws: WebSocketPeer = null
	var accepted_msec: int = 0
	var authenticated: bool = false
	var closing: bool = false
	var closing_since_msec: int = 0
	var client_name: String = ""

	func is_open() -> bool:
		return not closing and ws.get_ready_state() == WebSocketPeer.STATE_OPEN


var router: CommandRouter = null
var token: String = ""
## Fields sent in hello_ok next to type and protocol.
var hello_info: Dictionary = {}
var port: int = 0

var _server: TCPServer = TCPServer.new()
var _connections: Array[Connection] = []
var _next_connection_id: int = 1


## Starts listening. requested_port 0 means: try AUTO_PORT_FIRST up to
## AUTO_PORT_LAST. A fixed port that is busy is an error, not a fallback.
func start(requested_port: int) -> Error:
	if requested_port > 0:
		var err: Error = _server.listen(requested_port, BIND_ADDRESS)
		if err != OK:
			push_error("[godot-mcp-max] Cannot listen on %s:%d (%s). The port set in godot_mcp_max/port is busy or invalid." % [BIND_ADDRESS, requested_port, error_string(err)])
			return err
		port = requested_port
	else:
		for candidate: int in range(AUTO_PORT_FIRST, AUTO_PORT_LAST + 1):
			if _server.listen(candidate, BIND_ADDRESS) == OK:
				port = candidate
				break
		if port == 0:
			push_error("[godot-mcp-max] No free port between %d and %d on %s. Set godot_mcp_max/port to a free port." % [AUTO_PORT_FIRST, AUTO_PORT_LAST, BIND_ADDRESS])
			return ERR_CANT_CREATE
	set_process(true)
	return OK


## Closes every connection and stops listening.
func stop() -> void:
	set_process(false)
	for conn: Connection in _connections:
		if conn.ws.get_ready_state() == WebSocketPeer.STATE_OPEN:
			conn.ws.close(CLOSE_GOING_AWAY, "Editor is closing")
	# Give the close frames a moment to leave.
	var deadline: int = Time.get_ticks_msec() + 200
	while Time.get_ticks_msec() < deadline and not _connections.is_empty():
		for conn: Connection in _connections.duplicate():
			conn.ws.poll()
			if conn.ws.get_ready_state() == WebSocketPeer.STATE_CLOSED:
				_connections.erase(conn)
		OS.delay_msec(5)
	_connections.clear()
	_server.stop()
	port = 0


func connection_count() -> int:
	return _connections.size()


func _process(_delta: float) -> void:
	_accept_new()
	for conn: Connection in _connections.duplicate():
		_poll(conn)


func _accept_new() -> void:
	while _server.is_connection_available():
		var tcp: StreamPeerTCP = _server.take_connection()
		if tcp == null:
			return
		var ws: WebSocketPeer = WebSocketPeer.new()
		ws.inbound_buffer_size = BUFFER_SIZE
		ws.outbound_buffer_size = BUFFER_SIZE
		var err: Error = ws.accept_stream(tcp)
		if err != OK:
			push_warning("[godot-mcp-max] Could not accept a connection: %s" % error_string(err))
			continue
		var conn: Connection = Connection.new()
		conn.id = _next_connection_id
		_next_connection_id += 1
		conn.ws = ws
		conn.accepted_msec = Time.get_ticks_msec()
		_connections.append(conn)


func _poll(conn: Connection) -> void:
	conn.ws.poll()
	var state: WebSocketPeer.State = conn.ws.get_ready_state()
	if state == WebSocketPeer.STATE_CLOSED:
		_drop(conn)
		return
	var now: int = Time.get_ticks_msec()
	if conn.closing:
		if now - conn.closing_since_msec > CLOSE_GRACE_MSEC:
			_drop(conn)
		return
	if not conn.authenticated and now - conn.accepted_msec > HELLO_TIMEOUT_MSEC:
		_reject(conn, "unauthorized", "No hello frame within %d seconds." % HELLO_TIMEOUT_SECONDS, CLOSE_UNAUTHORIZED)
		return
	if state != WebSocketPeer.STATE_OPEN:
		return
	while conn.ws.get_available_packet_count() > 0 and not conn.closing:
		var packet: PackedByteArray = conn.ws.get_packet()
		var is_text: bool = conn.ws.was_string_packet()
		if not conn.authenticated:
			if not is_text:
				_reject(conn, "unauthorized", "The first frame must be a hello text frame.", CLOSE_UNAUTHORIZED)
				return
			_handle_hello(conn, packet.get_string_from_utf8())
		elif not is_text:
			_send(conn, _error_response(null, Errors.invalid_params("Binary frames are not supported; send JSON text frames.")))
		else:
			_handle_request_text(conn, packet.get_string_from_utf8())


func _handle_hello(conn: Connection, text: String) -> void:
	var parsed: Dictionary = JsonSafe.decode(text)
	var msg: Variant = parsed.get("value")
	if not parsed.get("ok", false) or not msg is Dictionary:
		_reject(conn, "unauthorized", "The first frame must be a hello object.", CLOSE_UNAUTHORIZED)
		return
	var hello: Dictionary = msg
	if hello.get("type") != "hello":
		_reject(conn, "unauthorized", "The first frame must be hello; nothing is processed before authentication.", CLOSE_UNAUTHORIZED)
		return
	var given_token: Variant = hello.get("token")
	var given: String = given_token if given_token is String else ""
	if not _token_matches(given):
		_reject(conn, "unauthorized", "Invalid token.", CLOSE_UNAUTHORIZED)
		return
	var protocol: Variant = hello.get("protocol")
	var protocol_number: float = -1.0
	if protocol is float or protocol is int:
		protocol_number = protocol
	if protocol_number != float(PROTOCOL):
		_reject(conn, "protocol_mismatch", "Protocol %s is not supported; this plugin speaks protocol %d." % [str(protocol), PROTOCOL], CLOSE_PROTOCOL_MISMATCH)
		return
	conn.authenticated = true
	conn.client_name = "%s %s" % [str(hello.get("client", "?")), str(hello.get("client_version", "?"))]
	var reply: Dictionary = {"type": "hello_ok", "protocol": PROTOCOL}
	reply.merge(hello_info)
	_send(conn, reply)


func _handle_request_text(conn: Connection, text: String) -> void:
	var parsed: Dictionary = JsonSafe.decode(text)
	if not parsed.get("ok", false):
		var line: int = parsed.get("line", 0)
		_send(conn, _error_response(null, Errors.invalid_params(
			"Malformed JSON (line %d): %s" % [line, str(parsed.get("message", ""))]
		)))
		return
	var msg: Variant = parsed.get("value")
	if not msg is Dictionary:
		_send(conn, _error_response(null, Errors.invalid_params("A request must be a JSON object with id, method and params.")))
		return
	var request: Dictionary = msg
	var id: Variant = _normalize_id(request.get("id"))
	if id == null:
		_send(conn, _error_response(null, Errors.invalid_params("The request has no usable id (a number or a string).")))
		return
	var raw_method: Variant = request.get("method")
	var method: String = raw_method if raw_method is String else ""
	if method.is_empty():
		_send(conn, _error_response(id, Errors.invalid_params("The request has no method.")))
		return
	var raw_params: Variant = request.get("params", {})
	if raw_params == null:
		raw_params = {}
	if not raw_params is Dictionary:
		_send(conn, _error_response(id, Errors.invalid_params("params must be a JSON object.")))
		return
	var params: Dictionary = raw_params
	# Deliberately not awaited: the request finishes on its own while this
	# connection keeps reading frames.
	# Called through the Callable so no Godot version warns about the missing
	# await (Godot 4.5 has no missing_await warning to ignore).
	_run_request.call(conn, id, method, params)


## Runs one request to completion. Not awaited by the caller, so other frames
## keep flowing while a handler waits.
func _run_request(conn: Connection, id: Variant, method: String, params: Dictionary) -> void:
	var body: Dictionary = await router.dispatch(method, params)
	var response: Dictionary = {"id": id}
	response.merge(body)
	_send(conn, response)


func _send(conn: Connection, message: Dictionary) -> void:
	if not conn.is_open():
		return
	var text: String = JsonSafe.encode(message)
	var err: Error = conn.ws.send_text(text)
	if err != OK and message.has("id"):
		var fallback: Dictionary = _error_response(message.get("id"), Errors.internal(
			"Could not send the response (%s). It is %d bytes; the limit is %d." % [error_string(err), text.to_utf8_buffer().size(), BUFFER_SIZE]
		))
		conn.ws.send_text(JsonSafe.encode(fallback))


func _reject(conn: Connection, code: String, message: String, close_code: int) -> void:
	if conn.ws.get_ready_state() == WebSocketPeer.STATE_OPEN:
		conn.ws.send_text(JsonSafe.encode({"type": "hello_error", "code": code, "message": message}))
		conn.ws.close(close_code, code)
	else:
		conn.ws.close()
	conn.closing = true
	conn.closing_since_msec = Time.get_ticks_msec()


func _drop(conn: Connection) -> void:
	_connections.erase(conn)
	if conn.authenticated:
		var remaining: int = 0
		for other: Connection in _connections:
			if other.authenticated and not other.closing:
				remaining += 1
		client_closed.emit(remaining)


func _error_response(id: Variant, err: Errors.McpError) -> Dictionary:
	return {"id": id, "ok": false, "error": err.to_dict()}


## Accepts integer-valued numbers and non-empty strings. JSON numbers arrive
## as floats; integral ones are echoed back as integers.
static func _normalize_id(raw: Variant) -> Variant:
	if raw is float:
		var f: float = raw
		if is_finite(f) and f == floorf(f) and absf(f) <= 9007199254740991.0:
			return int(f)
		return null
	if raw is int:
		return raw
	if raw is String:
		var text: String = raw
		if not text.is_empty():
			return text
	return null


## Compares the given token with ours in time independent of where they differ.
func _token_matches(given: String) -> bool:
	var expected: PackedByteArray = token.to_utf8_buffer()
	var actual: PackedByteArray = given.to_utf8_buffer()
	var diff: int = expected.size() ^ actual.size()
	for i: int in expected.size():
		var b: int = actual[i] if i < actual.size() else 0
		diff |= expected[i] ^ b
	return diff == 0 and not expected.is_empty()
