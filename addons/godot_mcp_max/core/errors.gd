@tool
extends RefCounted
## Error codes and constructors for structured command errors.
##
## Command handlers return either a Dictionary (the result) or a McpError.
## The router turns a McpError into an error response on the wire.

const INVALID_PARAMS: String = "invalid_params"
const UNKNOWN_METHOD: String = "unknown_method"
const NOT_FOUND: String = "not_found"
const INTERNAL: String = "internal"
const TIMEOUT: String = "timeout"
const UNSUPPORTED_VERSION: String = "unsupported_version"
const EDITOR_BUSY: String = "editor_busy"
const GAME_NOT_RUNNING: String = "game_not_running"
const ALREADY_EXISTS: String = "already_exists"
const NO_SCENE_OPEN: String = "no_scene_open"
const ALREADY_PLAYING: String = "already_playing"
const HEADLESS_EDITOR: String = "headless_editor"
const GAME_PAUSED: String = "game_paused"
const GAME_EXITED: String = "game_exited"
const HEADLESS_GAME: String = "headless_game"
const GAME_NOT_DRAWING: String = "game_not_drawing"


class McpError:
	extends RefCounted

	var code: String
	var message: String
	var hint: String
	var data: Variant

	func _init(p_code: String, p_message: String, p_hint: String = "", p_data: Variant = null) -> void:
		code = p_code
		message = p_message
		hint = p_hint
		data = p_data

	## Returns the wire form: {code, message, hint?, data?}.
	func to_dict() -> Dictionary:
		var out: Dictionary = {"code": code, "message": message}
		if not hint.is_empty():
			out["hint"] = hint
		if data != null:
			out["data"] = data
		return out


static func make(p_code: String, p_message: String, p_hint: String = "", p_data: Variant = null) -> McpError:
	return McpError.new(p_code, p_message, p_hint, p_data)


static func invalid_params(p_message: String, p_hint: String = "", p_data: Variant = null) -> McpError:
	return McpError.new(INVALID_PARAMS, p_message, p_hint, p_data)


static func unknown_method(p_message: String, p_hint: String = "", p_data: Variant = null) -> McpError:
	return McpError.new(UNKNOWN_METHOD, p_message, p_hint, p_data)


static func not_found(p_message: String, p_hint: String = "", p_data: Variant = null) -> McpError:
	return McpError.new(NOT_FOUND, p_message, p_hint, p_data)


static func already_exists(p_message: String, p_hint: String = "", p_data: Variant = null) -> McpError:
	return McpError.new(ALREADY_EXISTS, p_message, p_hint, p_data)


static func internal(p_message: String, p_hint: String = "", p_data: Variant = null) -> McpError:
	return McpError.new(INTERNAL, p_message, p_hint, p_data)


static func editor_busy(p_message: String, p_hint: String = "", p_data: Variant = null) -> McpError:
	return McpError.new(EDITOR_BUSY, p_message, p_hint, p_data)


static func no_scene_open(p_message: String, p_hint: String = "", p_data: Variant = null) -> McpError:
	return McpError.new(NO_SCENE_OPEN, p_message, p_hint, p_data)


static func already_playing(p_message: String, p_hint: String = "", p_data: Variant = null) -> McpError:
	return McpError.new(ALREADY_PLAYING, p_message, p_hint, p_data)


static func timeout(p_message: String, p_hint: String = "", p_data: Variant = null) -> McpError:
	return McpError.new(TIMEOUT, p_message, p_hint, p_data)


static func unsupported_version(p_message: String, p_hint: String = "", p_data: Variant = null) -> McpError:
	return McpError.new(UNSUPPORTED_VERSION, p_message, p_hint, p_data)
