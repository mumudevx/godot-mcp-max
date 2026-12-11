@tool
extends RefCounted
## Shader file tools: create_shader, read_shader, edit_shader.
##
## Shader files are text and are handled like scripts: exact bytes, atomic
## locked writes and the edit modes of edit_script (core/script_text.gd).
## Every write is checked by compiling the text (core/shader_check.gd); a
## shader that does not compile is still written, and the result lists its
## errors. A Shader (or ShaderInclude) the editor has loaded takes the new
## code when the call returns, so materials that use it in open scenes show
## the new shader at once.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const Paths := preload("res://addons/godot_mcp_max/core/paths.gd")
const EditorFiles := preload("res://addons/godot_mcp_max/core/editor_files.gd")
const ScriptText := preload("res://addons/godot_mcp_max/core/script_text.gd")
const ScriptFiles := preload("res://addons/godot_mcp_max/core/script_files.gd")
const ShaderSource := preload("res://addons/godot_mcp_max/core/shader_source.gd")
const ShaderCheck := preload("res://addons/godot_mcp_max/core/shader_check.gd")
const ShaderParams := preload("res://addons/godot_mcp_max/core/shader_params.gd")
const ShaderTemplates := preload("res://addons/godot_mcp_max/core/shader_templates.gd")
const ResourceFiles := preload("res://addons/godot_mcp_max/core/resource_files.gd")
const LogBuffer := preload("res://addons/godot_mcp_max/core/log_buffer.gd")

const SHADER_EXTENSION: String = "gdshader"
const INCLUDE_EXTENSION: String = "gdshaderinc"
const MAX_READ_LINES: int = 5000

var _log_buffer: LogBuffer = null
var _check: ShaderCheck = null


func _init(log_buffer: LogBuffer) -> void:
	_log_buffer = log_buffer
	_check = ShaderCheck.new(log_buffer)


func register(router: CommandRouter) -> void:
	router.register("create_shader", create_shader)
	router.register("read_shader", read_shader)
	router.register("edit_shader", edit_shader)


## Checks that input names a shader file (.gdshader, or .gdshaderinc when
## includes is true). Returns the res:// path or an error.
static func shader_path(input: String, writable: bool, includes: bool = true) -> Variant:
	var normalized: Variant = Paths.check_writable(input) if writable else Paths.normalize(input)
	if normalized is Errors.McpError:
		return normalized
	var path: String = normalized
	var extension: String = path.get_extension().to_lower()
	if extension == SHADER_EXTENSION or (includes and extension == INCLUDE_EXTENSION):
		return path
	if extension == "gd":
		return Errors.invalid_params("%s is a script, not a shader." % path, "Use read_script and edit_script for scripts.")
	if extension == "shader":
		return Errors.invalid_params("%s uses the Godot 3 extension .shader." % path, "Godot 4 shaders are .gdshader files.")
	if extension.is_empty():
		return Errors.invalid_params("%s has no file extension; path must name a .gdshader file." % path, "Add the extension, for example %s.gdshader." % path)
	return Errors.invalid_params(
		"%s is not a shader file (.%s); path must name a .gdshader file%s." % [path, extension, " or a .gdshaderinc include" if includes else ""],
		"Use read_resource for other resources."
	)


## The check fields of a result: {"shader_type", "valid", "checked",
## "errors", "uniforms"}.
func _check_fields(text: String, path: String) -> Dictionary:
	var checked: Dictionary = _check.check(text, path)
	var shader: Shader = checked["shader"]
	var engine_uniforms: Array = checked["engine_uniforms"]
	return {
		"shader_type": checked["shader_type"],
		"valid": checked["valid"],
		"checked": checked["checked"],
		"errors": checked["errors"],
		"uniforms": ShaderParams.describe_uniforms(text, path, engine_uniforms, shader),
	}


## Tells the editor about a written shader file and gives a loaded Shader or
## ShaderInclude the new code. Compile errors of the new code are kept out of
## the log (the result reports them). Returns true when a loaded copy was
## updated.
func _after_write(path: String, text: String) -> bool:
	await EditorFiles.file_written(path)
	if not ResourceLoader.has_cached(path):
		return false
	var loaded: Resource = ResourceLoader.load(path)
	if _log_buffer != null:
		_log_buffer.begin_capture()
	var updated: bool = false
	if loaded is Shader:
		var shader: Shader = loaded
		if shader.code != text:
			shader.code = text
			shader.get_shader_uniform_list()
			updated = true
	elif loaded is ShaderInclude:
		var include: ShaderInclude = loaded
		if include.code != text:
			include.code = text
			updated = true
	if _log_buffer != null:
		_log_buffer.end_capture()
	return updated


# --- create_shader -------------------------------------------------------------


## Returns {"path", "uid", "created", "overwritten", "template"?,
## "revision"} plus the check fields.
func create_shader(params: Dictionary) -> Variant:
	var path_param: Variant = Params.required_string(params, "path")
	if path_param is Errors.McpError:
		return path_param
	var overwrite: Variant = Params.optional_bool(params, "overwrite", false)
	if overwrite is Errors.McpError:
		return overwrite
	var content_param: Variant = params.get("content")
	if content_param != null and not content_param is String:
		return Errors.invalid_params("content must be a string.")
	var type_param: Variant = Params.optional_string(params, "shader_type", "spatial")
	if type_param is Errors.McpError:
		return type_param
	var template_param: Variant = Params.optional_string(params, "template", ShaderTemplates.DEFAULT_TEMPLATE)
	if template_param is Errors.McpError:
		return template_param
	if content_param != null and (params.get("shader_type") != null or params.get("template") != null):
		return Errors.invalid_params(
			"Pass either content or shader_type/template, not both.",
			"content is the whole shader; shader_type and template start from a template instead."
		)
	var checked_path: Variant = shader_path(str(path_param), true)
	if checked_path is Errors.McpError:
		return checked_path
	var path: String = checked_path
	if Paths.dir_exists(path):
		return Errors.invalid_params("%s is a folder." % path, "Name a .gdshader file.")
	var text: String = ""
	var template: String = ""
	if content_param != null:
		text = content_param
	else:
		if path.get_extension().to_lower() == INCLUDE_EXTENSION:
			return Errors.invalid_params(
				"Templates are whole shaders; a .gdshaderinc include needs content.",
				"Pass content with the include's code, or use a .gdshader path."
			)
		var type: String = type_param
		var templates: Dictionary[String, String] = ShaderTemplates.of_type(type)
		if templates.is_empty():
			return Errors.invalid_params(
				"shader_type %s is not a shader type." % type,
				"Use one of: %s." % ", ".join(ShaderSource.SHADER_TYPES),
				{"shader_types": Array(ShaderSource.SHADER_TYPES)}
			)
		template = template_param
		if not templates.has(template):
			return Errors.invalid_params(
				"There is no %s template for %s shaders." % [template, type],
				"Templates for %s: %s." % [type, ", ".join(PackedStringArray(templates.keys()))],
				{"templates": ShaderTemplates.catalogue()}
			)
		text = templates[template]
	await ScriptFiles.lock(path)
	var overwrite_flag: bool = overwrite == true
	var result: Variant = await _create_locked(path, text, overwrite_flag)
	ScriptFiles.unlock(path)
	if result is Dictionary and not template.is_empty():
		var out: Dictionary = result
		out["template"] = template
	return result


func _create_locked(path: String, text: String, overwrite: bool) -> Variant:
	var exists: bool = Paths.file_exists(path)
	if exists and not overwrite:
		return Errors.already_exists(
			"%s already exists." % path,
			"Pass overwrite: true to replace it, or use edit_shader to change it.",
			{"path": path}
		)
	var bom: bool = false
	if exists:
		var old: Variant = ScriptFiles.read(path, "shader")
		if old is Dictionary:
			var old_info: Dictionary = old
			bom = old_info["bom"]
	var bytes: PackedByteArray = ScriptText.encode(text, bom)
	var written: Errors.McpError = ScriptFiles.write_atomic(path, bytes)
	if written != null:
		return written
	await _after_write(path, text)
	var result: Dictionary = {
		"path": path,
		"uid": ResourceFiles.uid_text(path),
		"created": true,
		"overwritten": exists,
		"revision": ScriptText.revision(bytes),
	}
	result.merge(_check_fields(text, path))
	return result


# --- read_shader ---------------------------------------------------------------


## Returns {"path", "content", "start_line", "end_line", "total_lines",
## "truncated", "revision", "includes"} plus the check fields.
func read_shader(params: Dictionary) -> Variant:
	var path_param: Variant = Params.required_string(params, "path")
	if path_param is Errors.McpError:
		return path_param
	var start_line: Variant = Params.optional_int(params, "start_line", 1, 1, 1 << 30)
	if start_line is Errors.McpError:
		return start_line
	var max_lines: Variant = Params.optional_int(params, "max_lines", 500, 1, MAX_READ_LINES)
	if max_lines is Errors.McpError:
		return max_lines
	var checked_path: Variant = shader_path(str(path_param), false)
	if checked_path is Errors.McpError:
		return checked_path
	var path: String = checked_path
	var file: Variant = ScriptFiles.read(path, "shader")
	if file is Errors.McpError:
		return file
	var info: Dictionary = file
	var text: String = info["text"]
	var total: int = ScriptText.count_lines(text)
	var first: int = start_line
	if first > maxi(total, 1):
		return Errors.invalid_params(
			"start_line %d is past the end of %s (%d lines)." % [first, path, total],
			"Use a start_line from 1 to %d." % maxi(total, 1),
			{"total_lines": total}
		)
	var count: int = max_lines
	var result: Dictionary = {"path": path}
	result.merge(ScriptText.slice_lines(text, first, count))
	result["revision"] = info["revision"]
	var includes: Array = []
	for entry: Dictionary in ShaderSource.includes(text, path):
		var item: Dictionary = {"include": entry["include"], "path": entry["path"], "line": entry["line"]}
		item["exists"] = not str(entry["path"]).is_empty() and FileAccess.file_exists(str(entry["path"]))
		includes.append(item)
	result["includes"] = includes
	result.merge(_check_fields(text, path))
	return result


# --- edit_shader ---------------------------------------------------------------


## Returns {"path", "changes", "lines_before", "lines_after", "revision",
## "unchanged"?, "loaded_shader_updated"} plus the check fields.
func edit_shader(params: Dictionary) -> Variant:
	var path_param: Variant = Params.required_string(params, "path")
	if path_param is Errors.McpError:
		return path_param
	var expected: Variant = Params.optional_string(params, "expected_revision", "")
	if expected is Errors.McpError:
		return expected
	var modes: Array = []
	for key: String in ["replacements", "line_edits", "content"]:
		if params.get(key) != null:
			modes.append(key)
	if modes.size() != 1:
		return Errors.invalid_params(
			"Pass exactly one of replacements, line_edits and content (got %s)." % ("none" if modes.is_empty() else ", ".join(PackedStringArray(modes))),
			"replacements swaps exact text, line_edits replaces line ranges, content replaces the whole file."
		)
	var mode: String = modes[0]
	var shape: Variant = ScriptText.check_edit_shape(mode, params.get(mode))
	if shape is Errors.McpError:
		return shape
	var checked_path: Variant = shader_path(str(path_param), true)
	if checked_path is Errors.McpError:
		return checked_path
	var path: String = checked_path
	await ScriptFiles.lock(path)
	var result: Variant = await _edit_locked(path, mode, params.get(mode), str(expected))
	ScriptFiles.unlock(path)
	return result


func _edit_locked(path: String, mode: String, value: Variant, expected: String) -> Variant:
	var file: Variant = ScriptFiles.read(path, "shader")
	if file is Errors.McpError:
		return file
	var info: Dictionary = file
	var text: String = info["text"]
	var revision: String = info["revision"]
	if not expected.is_empty() and expected != revision:
		return Errors.invalid_params(
			"%s changed since revision %s; its current revision is %s." % [path, expected, revision],
			"Read the shader again (read_shader) and redo the edit on the current text.",
			{"current_revision": revision, "expected_revision": expected}
		)
	var edit: Variant = ScriptText.apply_edit(text, mode, value)
	if edit is Errors.McpError:
		# The shared edit code words its errors for scripts.
		var failed: Errors.McpError = edit
		failed.message = _shader_wording(failed.message)
		failed.hint = _shader_wording(failed.hint)
		return failed
	var edited: Dictionary = edit
	var new_text: String = edited["text"]
	var changes: int = edited["changes"]
	var result: Dictionary = {
		"path": path,
		"changes": changes,
		"lines_before": ScriptText.count_lines(text),
		"lines_after": ScriptText.count_lines(new_text),
	}
	var bom: bool = info["bom"]
	var new_bytes: PackedByteArray = ScriptText.encode(new_text, bom)
	if new_bytes == info["bytes"]:
		result["unchanged"] = true
		result["revision"] = revision
		result["loaded_shader_updated"] = false
	else:
		var written: Errors.McpError = ScriptFiles.write_atomic(path, new_bytes)
		if written != null:
			return written
		result["loaded_shader_updated"] = await _after_write(path, new_text)
		result["revision"] = ScriptText.revision(new_bytes)
	result.merge(_check_fields(new_text, path))
	return result


static func _shader_wording(text: String) -> String:
	return text.replace("read_script", "read_shader").replace("the script", "the shader").replace("The script", "The shader")
