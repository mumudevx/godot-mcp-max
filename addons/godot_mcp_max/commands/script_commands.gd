@tool
extends RefCounted
## Script file tools: list_scripts, read_script, create_script, edit_script.
##
## Files are read and written as exact bytes (core/script_text.gd): nothing
## outside the replaced text changes, line endings and the final newline
## stay as they were. Writes are atomic and locked per file
## (core/script_files.gd). A script open in the script editor is kept in step
## (core/script_tabs.gd): its tab shows the new text when a call returns, and
## a tab with unsaved edits is never overwritten silently.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const Paths := preload("res://addons/godot_mcp_max/core/paths.gd")
const NodeRules := preload("res://addons/godot_mcp_max/core/node_rules.gd")
const ScriptText := preload("res://addons/godot_mcp_max/core/script_text.gd")
const ScriptFiles := preload("res://addons/godot_mcp_max/core/script_files.gd")
const ScriptTabs := preload("res://addons/godot_mcp_max/core/script_tabs.gd")
const GdDiagnostics := preload("res://addons/godot_mcp_max/core/gd_diagnostics.gd")
const ReservedNames := preload("res://addons/godot_mcp_max/core/reserved_names.gd")

const MAX_LIST_LIMIT: int = 2000
const MAX_READ_LINES: int = 5000
const MAX_EDITS: int = 500
const ADDONS_DIR: String = "res://addons"
const MAX_LINE_NUMBER: int = 1 << 30

var _diagnostics: GdDiagnostics = null


func _init(diagnostics: GdDiagnostics) -> void:
	_diagnostics = diagnostics


func register(router: CommandRouter) -> void:
	router.register("list_scripts", list_scripts)
	router.register("read_script", read_script)
	router.register("create_script", create_script)
	router.register("edit_script", edit_script)


# --- list_scripts ------------------------------------------------------------


## Returns {"scripts": [{"path", "uid"?, "class_name"?, "extends", "tool",
## "lines"}], "total", "truncated"}.
func list_scripts(params: Dictionary) -> Variant:
	var path_param: Variant = Params.optional_string(params, "path", Paths.ROOT)
	if path_param is Errors.McpError:
		return path_param
	var include_addons: Variant = Params.optional_bool(params, "include_addons", false)
	if include_addons is Errors.McpError:
		return include_addons
	var limit: Variant = Params.optional_int(params, "limit", 200, 1, MAX_LIST_LIMIT)
	if limit is Errors.McpError:
		return limit
	var normalized: Variant = Paths.normalize(str(path_param))
	if normalized is Errors.McpError:
		return normalized
	var root: String = normalized
	if not Paths.dir_exists(root):
		if Paths.file_exists(root):
			return Errors.invalid_params("%s is a file; path must be a folder." % root, "Use read_script to read one script.")
		return Paths.not_found(root, "folder")
	var skip: PackedStringArray = PackedStringArray([Paths.PLUGIN_DIR])
	if include_addons != true and not Paths.is_inside(root, ADDONS_DIR):
		skip.append(ADDONS_DIR)
	var scripts: Array = []
	var total: int = 0
	var max_items: int = limit
	for file: String in Paths.collect_files(root, false, false, skip):
		if file.get_extension().to_lower() != ScriptFiles.SCRIPT_EXTENSION or Paths.is_inside(file, Paths.PLUGIN_DIR):
			continue
		total += 1
		if scripts.size() >= max_items:
			continue
		var text: String = FileAccess.get_file_as_string(file)
		var header: Dictionary = ScriptFiles.header(text)
		var entry: Dictionary = {"path": file, "extends": header["extends"], "tool": header["tool"], "lines": ScriptText.count_lines(text)}
		var uid: Variant = ScriptFiles.uid_text(file)
		if uid != null:
			entry["uid"] = uid
		if header.has("class_name"):
			entry["class_name"] = header["class_name"]
		scripts.append(entry)
	return {"scripts": scripts, "total": total, "truncated": total > scripts.size()}


# --- read_script -------------------------------------------------------------


## Returns {"path", "content", "start_line", "end_line", "total_lines",
## "truncated", "revision", "open_in_editor", "unsaved_in_editor"}.
func read_script(params: Dictionary) -> Variant:
	var path_param: Variant = Params.required_string(params, "path")
	if path_param is Errors.McpError:
		return path_param
	var start_line: Variant = Params.optional_int(params, "start_line", 1, 1, 1 << 30)
	if start_line is Errors.McpError:
		return start_line
	var max_lines: Variant = Params.optional_int(params, "max_lines", 500, 1, MAX_READ_LINES)
	if max_lines is Errors.McpError:
		return max_lines
	var path: Variant = ScriptFiles.script_path(str(path_param), false)
	if path is Errors.McpError:
		return path
	var file: Variant = ScriptFiles.read(str(path))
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
	var line_count: int = max_lines
	var slice: Dictionary = ScriptText.slice_lines(text, first, line_count)
	var result: Dictionary = {"path": path}
	result.merge(slice)
	result["revision"] = info["revision"]
	result["open_in_editor"] = ScriptTabs.is_open(str(path))
	result["unsaved_in_editor"] = ScriptTabs.is_unsaved(str(path))
	return result


# --- create_script -----------------------------------------------------------


## Returns {"path", "uid", "created", "overwritten", "valid", "errors",
## "warnings", "class_name"?, "revision", "editor_buffer"} plus the
## diagnostics fields.
func create_script(params: Dictionary) -> Variant:
	var path_param: Variant = Params.required_string(params, "path")
	if path_param is Errors.McpError:
		return path_param
	var overwrite: Variant = Params.optional_bool(params, "overwrite", false)
	if overwrite is Errors.McpError:
		return overwrite
	var discard: Variant = Params.optional_bool(params, "discard_unsaved", false)
	if discard is Errors.McpError:
		return discard
	var content_param: Variant = params.get("content")
	if content_param != null and not content_param is String:
		return Errors.invalid_params("content must be a string.")
	var extends_param: Variant = Params.optional_string(params, "extends", "")
	if extends_param is Errors.McpError:
		return extends_param
	var class_param: Variant = Params.optional_string(params, "class_name", "")
	if class_param is Errors.McpError:
		return class_param
	if content_param != null and (params.get("extends") != null or params.get("class_name") != null):
		return Errors.invalid_params(
			"Pass either content or extends/class_name, not both.",
			"content is the whole script; extends and class_name build a minimal script instead."
		)
	var path_checked: Variant = ScriptFiles.script_path(str(path_param), true)
	if path_checked is Errors.McpError:
		return path_checked
	var path: String = path_checked
	if Paths.dir_exists(path):
		return Errors.invalid_params("%s is a folder." % path, "Name a .gd file.")
	var class_text: String = class_param
	var text: String = ""
	if content_param != null:
		text = content_param
	else:
		var base: String = extends_param if not str(extends_param).is_empty() else "Node"
		var base_error: Errors.McpError = _check_base(base)
		if base_error != null:
			return base_error
		if not class_text.is_empty():
			var class_error: Errors.McpError = _check_class_name(class_text, path)
			if class_error != null:
				return class_error
		text = ("class_name %s\n" % class_text if not class_text.is_empty() else "") + "extends %s\n" % base
	if content_param != null:
		var declared: Dictionary = ScriptFiles.header(text)
		if declared.has("class_name"):
			class_text = declared["class_name"]
	await ScriptFiles.lock(path)
	var overwrite_flag: bool = overwrite
	var discard_flag: bool = discard
	var result: Variant = await _create_locked(path, text, overwrite_flag, discard_flag, class_text)
	ScriptFiles.unlock(path)
	return result


func _create_locked(path: String, text: String, overwrite: bool, discard: bool, class_text: String) -> Variant:
	var exists: bool = Paths.file_exists(path)
	if exists and not overwrite:
		return Errors.already_exists(
			"%s already exists." % path,
			"Pass overwrite: true to replace it, or use edit_script to change it.",
			{"path": path}
		)
	var bom: bool = false
	if exists:
		var old: Variant = ScriptFiles.read(path)
		if old is Dictionary:
			var old_info: Dictionary = old
			bom = old_info["bom"]
		var busy: Errors.McpError = _check_buffer(path, discard)
		if busy != null:
			return busy
	var bytes: PackedByteArray = ScriptText.encode(text, bom)
	var diagnosis: Dictionary = await _diagnostics.diagnose(path, text)
	var written: Errors.McpError = ScriptFiles.write_atomic(path, bytes)
	if written != null:
		return written
	var sync: Dictionary = await _sync_editor(path, text, discard, GdDiagnostics.compiles(diagnosis))
	var registered: bool = true
	if not class_text.is_empty():
		registered = await ScriptFiles.wait_for_class(class_text, path)
	var result: Dictionary = {
		"path": path,
		"uid": ScriptFiles.uid_text(path),
		"created": true,
		"overwritten": exists,
		"revision": ScriptText.revision(bytes),
		"editor_buffer": sync["editor_buffer"],
	}
	if not class_text.is_empty():
		result["class_name"] = class_text
		result["class_registered"] = registered
	result.merge(_diagnostics_fields(diagnosis))
	return result


static func _check_base(base: String) -> Errors.McpError:
	if ClassDB.class_exists(base) or not NodeRules.global_class(base).is_empty():
		return null
	var suggestions: Array = NodeRules.suggest_classes(base, "Object")
	var hint: String = "Use an engine class (Node, Node2D, Resource, ...) or a class_name of the project."
	if not suggestions.is_empty():
		hint = "Did you mean %s?" % ", ".join(PackedStringArray(suggestions))
	return Errors.invalid_params("extends: there is no engine class or class_name %s." % base, hint, {"extends": base, "suggestions": suggestions})


static func _check_class_name(class_text: String, path: String) -> Errors.McpError:
	if not class_text.is_valid_ascii_identifier():
		return Errors.invalid_params(
			"class_name %s is not a valid identifier." % class_text,
			"Use letters, digits and underscores, not starting with a digit, for example PlayerController."
		)
	if ClassDB.class_exists(class_text) or ReservedNames.GDSCRIPT_RESERVED.has(class_text) or ReservedNames.GLOBAL_CONSTANTS.has(class_text):
		return Errors.invalid_params(
			"class_name %s is the name of an engine class or a reserved word." % class_text,
			"Choose another name."
		)
	var existing: Dictionary = NodeRules.global_class(class_text)
	if not existing.is_empty() and str(existing.get("path", "")) != path:
		return Errors.already_exists(
			"The class_name %s is already used by %s." % [class_text, existing["path"]],
			"Choose another name, or change that script.",
			{"class_name": class_text, "path": existing["path"]}
		)
	return null


# --- edit_script -------------------------------------------------------------


## Returns {"path", "changes", "lines_before", "lines_after", "valid",
## "errors", "warnings", "revision", "editor_buffer"} plus the diagnostics
## fields.
func edit_script(params: Dictionary) -> Variant:
	var path_param: Variant = Params.required_string(params, "path")
	if path_param is Errors.McpError:
		return path_param
	var discard: Variant = Params.optional_bool(params, "discard_unsaved", false)
	if discard is Errors.McpError:
		return discard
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
	var checked: Variant = _check_edit_shape(mode, params.get(mode))
	if checked is Errors.McpError:
		return checked
	var path_checked: Variant = ScriptFiles.script_path(str(path_param), true)
	if path_checked is Errors.McpError:
		return path_checked
	var path: String = path_checked
	await ScriptFiles.lock(path)
	var discard_flag: bool = discard
	var result: Variant = await _edit_locked(path, mode, params.get(mode), str(expected), discard_flag)
	ScriptFiles.unlock(path)
	return result


## Validates the shape of the edit parameter. Returns null or an error.
static func _check_edit_shape(mode: String, value: Variant) -> Variant:
	match mode:
		"content":
			if not value is String:
				return Errors.invalid_params("content must be a string.")
		"replacements":
			if not value is Array:
				return Errors.invalid_params("replacements must be a non-empty array of {old_text, new_text, replace_all?}.")
			var entries: Array = value
			if entries.is_empty():
				return Errors.invalid_params("replacements must be a non-empty array of {old_text, new_text, replace_all?}.")
			if entries.size() > MAX_EDITS:
				return Errors.invalid_params("replacements may hold at most %d entries." % MAX_EDITS)
			for i: int in entries.size():
				var entry: Variant = entries[i]
				if not entry is Dictionary:
					return Errors.invalid_params("replacements[%d] must be an object {old_text, new_text, replace_all?}." % i)
				var dict: Dictionary = entry
				if not dict.get("old_text") is String or str(dict.get("old_text")).is_empty():
					return Errors.invalid_params("replacements[%d].old_text must be a non-empty string." % i)
				if not dict.get("new_text") is String:
					return Errors.invalid_params("replacements[%d].new_text must be a string." % i)
				if dict.get("replace_all") != null and not dict.get("replace_all") is bool:
					return Errors.invalid_params("replacements[%d].replace_all must be true or false." % i)
		"line_edits":
			if not value is Array:
				return Errors.invalid_params("line_edits must be a non-empty array of {start_line, end_line, text}.")
			var edits: Array = value
			if edits.is_empty():
				return Errors.invalid_params("line_edits must be a non-empty array of {start_line, end_line, text}.")
			if edits.size() > MAX_EDITS:
				return Errors.invalid_params("line_edits may hold at most %d entries." % MAX_EDITS)
			for i: int in edits.size():
				var edit: Variant = edits[i]
				if not edit is Dictionary:
					return Errors.invalid_params("line_edits[%d] must be an object {start_line, end_line, text}." % i)
				var dict: Dictionary = edit
				for key: String in ["start_line", "end_line"]:
					var number: Variant = Params.optional_int(dict, key, 0, -MAX_LINE_NUMBER, MAX_LINE_NUMBER)
					if number is Errors.McpError or dict.get(key) == null:
						return Errors.invalid_params("line_edits[%d].%s must be an integer." % [i, key])
					dict[key] = number
				if not dict.get("text") is String:
					return Errors.invalid_params("line_edits[%d].text must be a string (\"\" deletes the lines)." % i)
	return null


func _edit_locked(path: String, mode: String, value: Variant, expected: String, discard: bool) -> Variant:
	var file: Variant = ScriptFiles.read(path)
	if file is Errors.McpError:
		return file
	var info: Dictionary = file
	var text: String = info["text"]
	var revision: String = info["revision"]
	if not expected.is_empty() and expected != revision:
		return Errors.invalid_params(
			"%s changed since revision %s; its current revision is %s." % [path, expected, revision],
			"Read the script again (read_script) and redo the edit on the current text.",
			{"current_revision": revision, "expected_revision": expected}
		)
	var busy: Errors.McpError = _check_buffer(path, discard)
	if busy != null:
		return busy
	var new_text: String = text
	var changes: int = 0
	match mode:
		"replacements":
			var replacements: Array = value
			var applied: Variant = ScriptText.apply_replacements(text, replacements)
			if applied is Errors.McpError:
				return applied
			var replaced: Dictionary = applied
			new_text = replaced["text"]
			changes = replaced["changes"]
		"line_edits":
			var line_edits: Array = value
			var bad: Errors.McpError = ScriptText.check_line_edits(line_edits, ScriptText.count_lines(text))
			if bad != null:
				return bad
			var edited: Dictionary = ScriptText.apply_line_edits(text, line_edits)
			new_text = edited["text"]
			changes = edited["changes"]
		"content":
			new_text = ScriptText.apply_content(text, str(value))
			changes = 1 if new_text != text else 0
	var result: Dictionary = {
		"path": path,
		"changes": changes,
		"lines_before": ScriptText.count_lines(text),
		"lines_after": ScriptText.count_lines(new_text),
	}
	var bom: bool = info["bom"]
	var new_bytes: PackedByteArray = ScriptText.encode(new_text, bom)
	var diagnosis: Dictionary = await _diagnostics.diagnose(path, new_text)
	if new_bytes == info["bytes"]:
		result["unchanged"] = true
		result["revision"] = revision
		# Nothing to write. An unsaved tab the caller asked to discard is still
		# reverted to the file.
		if not ScriptTabs.is_open(path):
			result["editor_buffer"] = "not_open"
		elif discard and ScriptTabs.is_unsaved(path) == true and ScriptTabs.reopen(path) == OK:
			result["editor_buffer"] = "discarded"
		else:
			result["editor_buffer"] = "unchanged"
	else:
		var written: Errors.McpError = ScriptFiles.write_atomic(path, new_bytes)
		if written != null:
			return written
		var sync: Dictionary = await _sync_editor(path, new_text, discard, GdDiagnostics.compiles(diagnosis))
		result["revision"] = ScriptText.revision(new_bytes)
		result["editor_buffer"] = sync["editor_buffer"]
	result.merge(_diagnostics_fields(diagnosis))
	return result


## editor_busy when the script is open with unsaved edits and discard is
## false; unsupported_version when this Godot cannot tell (before 4.7) and
## the script is open.
static func _check_buffer(path: String, discard: bool) -> Errors.McpError:
	if not ScriptTabs.is_open(path):
		return null
	var unsaved: Variant = ScriptTabs.is_unsaved(path)
	if unsaved == null:
		return Errors.make(
			Errors.UNSUPPORTED_VERSION,
			"%s is open in the script editor, and this Godot version cannot tell whether it has unsaved edits." % path,
			"Close the script's tab first, or use Godot %s or newer." % ScriptTabs.MIN_TAB_API,
			{"needed": ScriptTabs.MIN_TAB_API}
		)
	if unsaved == true and not discard:
		return Errors.editor_busy(
			"%s is open in the script editor with unsaved edits." % path,
			"Save or close it in the editor, or pass discard_unsaved: true to drop the unsaved edits.",
			{"path": path}
		)
	return null


## Makes the editor show the written file: refreshes the loaded script and,
## when the script is open, its tab. Returns {"editor_buffer": "not_open" |
## "reloaded" | "discarded"}. A loaded copy of the script is recompiled only
## when the new text compiles (reload is true): recompiling broken text
## would log its errors to the Output panel and break live instances, while
## the previous version keeps working until the script is fixed.
static func _sync_editor(path: String, text: String, discard: bool, reload: bool) -> Dictionary:
	var was_unsaved: bool = ScriptTabs.is_unsaved(path) == true
	await ScriptFiles.after_write(path, text, reload)
	if not ScriptTabs.is_open(path):
		return {"editor_buffer": "not_open"}
	var err: Error = ScriptTabs.reopen(path)
	if err != OK:
		return {"editor_buffer": "not_reloaded"}
	return {"editor_buffer": "discarded" if discard and was_unsaved else "reloaded"}


## The valid, errors and warnings fields of a diagnosis, plus where they
## came from.
static func _diagnostics_fields(diagnosis: Dictionary) -> Dictionary:
	var out: Dictionary = {
		"valid": diagnosis["valid"],
		"errors": diagnosis["errors"],
		"warnings": diagnosis["warnings"],
		"diagnostics": diagnosis["backend"],
	}
	if diagnosis.get("warnings_checked") != true:
		out["warnings_checked"] = false
	return out
