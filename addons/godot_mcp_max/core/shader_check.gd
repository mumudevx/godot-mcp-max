@tool
extends RefCounted
## Compile check and uniform listing for shader text, in the editor.
##
## The renderer compiles a Shader's code when it is first used (here: when
## its uniforms are listed), in a headless editor too:
## the dummy renderer runs the same shader front end (preprocessor, parser,
## type checks) as a real one, and the messages match those of a windowed
## editor (verified on Godot 4.7.2 with a table of broken shaders). The
## engine reports an error through the logger in two parts: a listing of the
## lines around it with the failing line marked "E  <n>->" (under a header
## "--Main Shader--" or "--<include path>--"), then the message itself, whose
## file is the include file when the error is in one. These are diverted
## from the log buffer while the check runs, so a check does not add errors
## to get_editor_errors.
##
## Gaps of the engine filled here: a missing or unknown shader_type is not
## reported at all by a real renderer (the dummy one names it without a
## line), and a preprocessor error (a missing include, an unterminated #if)
## is reported only as "Unknown character '#'" on the directive line. Both
## are checked from the text first.

const LogBuffer := preload("res://addons/godot_mcp_max/core/log_buffer.gd")
const ShaderSource := preload("res://addons/godot_mcp_max/core/shader_source.gd")

const FAILED_MESSAGE: String = "Shader compilation failed."
const SHADER_EXTENSIONS: PackedStringArray = ["gdshader", "gdshaderinc"]

var _log_buffer: LogBuffer = null


func _init(log_buffer: LogBuffer) -> void:
	_log_buffer = log_buffer


## Checks shader text that would live at path (for relative includes).
## Returns {"valid": bool or null, "checked": bool, "errors": [{"line",
## "message", "file"?}], "shader_type": String or null, "engine_uniforms":
## the engine's uniform list (empty unless valid), "shader": the compiled
## Shader or null (for defaults; never put it in a result)}. An include file
## (.gdshaderinc) cannot be compiled alone: valid null, checked false.
func check(text: String, path: String) -> Dictionary:
	var declared: Dictionary = ShaderSource.shader_type(text)
	var type: String = declared["type"]
	var out: Dictionary = {
		"valid": null,
		"checked": false,
		"errors": [],
		"shader_type": null,
		"engine_uniforms": [],
		"shader": null,
	}
	if not type.is_empty():
		out["shader_type"] = type
	if path.get_extension().to_lower() == "gdshaderinc":
		return out
	out["checked"] = true
	var errors: Array = []
	if type.is_empty():
		errors.append({
			"line": maxi(1, _first_code_line(text)),
			"message": "Expected 'shader_type' at the beginning of the shader. Valid types are: %s." % ", ".join(ShaderSource.SHADER_TYPES),
		})
	elif not ShaderSource.SHADER_TYPES.has(type):
		errors.append({
			"line": declared["line"],
			"message": "Invalid shader type '%s'. Valid types are: %s." % [type, ", ".join(ShaderSource.SHADER_TYPES)],
		})
	for problem: Dictionary in ShaderSource.preprocessor_problems(text, path):
		errors.append(problem)
	if not errors.is_empty():
		out["valid"] = false
		out["errors"] = errors
		return out
	var compiled: Dictionary = compile(ShaderSource.absolute_includes(text, path))
	var compile_errors: Array = compiled["errors"]
	out["errors"] = compile_errors
	out["valid"] = compile_errors.is_empty()
	out["engine_uniforms"] = compiled["uniforms"]
	out["shader"] = compiled["shader"]
	return out


## Compiles text in a new Shader with the log diverted. Returns {"errors",
## "uniforms" (get_shader_uniform_list(true): groups included), "shader"}.
func compile(text: String) -> Dictionary:
	var shader: Shader = Shader.new()
	if _log_buffer != null:
		_log_buffer.begin_capture()
	shader.code = text
	# The renderer compiles the code when it is first used, not when it is
	# set: asking for the uniforms makes it compile inside the capture.
	var listed: Array = shader.get_shader_uniform_list(true)
	var captured: Array[Dictionary] = _log_buffer.end_capture() if _log_buffer != null else ([] as Array[Dictionary])
	var errors: Array = errors_from_log(captured)
	var uniforms: Array = listed if errors.is_empty() else []
	return {"errors": errors, "uniforms": uniforms, "shader": shader}


## Turns the log entries of one compile into [{"line", "message", "file"?}].
static func errors_from_log(entries: Array[Dictionary]) -> Array:
	var marker: RegEx = RegEx.create_from_string("^E\\s+(\\d+)->")
	var header: RegEx = RegEx.create_from_string("^--(.*)--$")
	var main_line: int = 0
	var section: String = ""
	var marked: Dictionary[String, int] = {}
	var errors: Array = []
	for entry: Dictionary in entries:
		var text: String = str(entry.get("text", ""))
		if entry.get("kind") == "message":
			var head: RegExMatch = header.search(text.strip_edges())
			if head != null:
				section = head.get_string(1)
				continue
			var mark: RegExMatch = marker.search(text)
			if mark != null:
				var number: int = mark.get_string(1).to_int()
				if section == "Main Shader" or section.is_empty():
					main_line = number
				else:
					marked[section] = number
			continue
		if entry.get("kind") != "error":
			continue
		if text == FAILED_MESSAGE:
			continue
		var file: String = str(entry.get("file", ""))
		var error: Dictionary = {"message": _clean_message(text)}
		if SHADER_EXTENSIONS.has(file.get_extension().to_lower()) and file.begins_with("res://"):
			var line: int = entry.get("line", 0)
			error["file"] = file
			error["line"] = line if line > 0 else marked.get(file, 0)
			error["include_line"] = main_line
		else:
			error["line"] = main_line
		errors.append(error)
	return errors


## The preprocessor's failure shows as the tokenizer meeting a "#".
static func _clean_message(text: String) -> String:
	if text.begins_with("Tokenizer: Unknown character #35: '#'"):
		return "Preprocessor error in this directive (the shader preprocessor could not process it)."
	return text


static func _first_code_line(text: String) -> int:
	var lines: PackedStringArray = ShaderSource.strip_comments(text).split("\n")
	for i: int in lines.size():
		if not lines[i].strip_edges().is_empty():
			return i + 1
	return 1
