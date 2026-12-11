@tool
extends RefCounted
## Script editor and attachment tools: get_open_scripts, close_script,
## reload_open_scripts, attach_script.
##
## The script editor is used through public API only (core/script_tabs.gd).
## attach_script is a scene edit: one undo step that restores the previous
## script and the values its variables had.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const Paths := preload("res://addons/godot_mcp_max/core/paths.gd")
const SceneAccess := preload("res://addons/godot_mcp_max/core/scene_access.gd")
const Undo := preload("res://addons/godot_mcp_max/core/undo.gd")
const NodeRules := preload("res://addons/godot_mcp_max/core/node_rules.gd")
const ScriptFiles := preload("res://addons/godot_mcp_max/core/script_files.gd")
const ScriptTabs := preload("res://addons/godot_mcp_max/core/script_tabs.gd")
const GdDiagnostics := preload("res://addons/godot_mcp_max/core/gd_diagnostics.gd")
const LogBuffer := preload("res://addons/godot_mcp_max/core/log_buffer.gd")
const NodeCommands := preload("res://addons/godot_mcp_max/commands/node_commands.gd")

var _log_buffer: LogBuffer = null
var _diagnostics: GdDiagnostics = null


func _init(log_buffer: LogBuffer, diagnostics: GdDiagnostics) -> void:
	_log_buffer = log_buffer
	_diagnostics = diagnostics


func register(router: CommandRouter) -> void:
	router.register("get_open_scripts", get_open_scripts)
	router.register("close_script", close_script)
	router.register("reload_open_scripts", reload_open_scripts)
	router.register("attach_script", attach_script)


static func _needs_tab_api(tool: String) -> Errors.McpError:
	if ScriptTabs.has_tab_api():
		return null
	return Errors.make(
		Errors.UNSUPPORTED_VERSION,
		"%s needs Godot %s or newer (ScriptEditor.close_file and get_unsaved_files)." % [tool, ScriptTabs.MIN_TAB_API],
		"Update Godot to %s or newer." % ScriptTabs.MIN_TAB_API,
		{"needed": ScriptTabs.MIN_TAB_API}
	)


# --- get_open_scripts --------------------------------------------------------


## Returns {"scripts": [{"path", "current", "unsaved"}]}. unsaved is null on
## Godot versions before 4.7.
func get_open_scripts(_params: Dictionary) -> Variant:
	var current: String = ScriptTabs.current_path()
	var unsaved: Variant = ScriptTabs.unsaved_paths()
	var scripts: Array = []
	for path: String in ScriptTabs.open_paths():
		var entry: Dictionary = {"path": path, "current": path == current}
		if unsaved == null:
			entry["unsaved"] = null
		else:
			var list: PackedStringArray = unsaved
			entry["unsaved"] = list.has(path)
		scripts.append(entry)
	return {"scripts": scripts}


# --- close_script ------------------------------------------------------------


## Returns {"path", "closed", "discarded_unsaved"}.
func close_script(params: Dictionary) -> Variant:
	var unsupported: Errors.McpError = _needs_tab_api("close_script")
	if unsupported != null:
		return unsupported
	var path_param: Variant = Params.required_string(params, "path")
	if path_param is Errors.McpError:
		return path_param
	var discard: Variant = Params.optional_bool(params, "discard_unsaved", false)
	if discard is Errors.McpError:
		return discard
	var path: String = _tab_path(str(path_param))
	var open: PackedStringArray = ScriptTabs.open_paths()
	if not open.has(path):
		return Errors.not_found(
			"%s is not open in the script editor." % path,
			"get_open_scripts lists the open scripts." if not open.is_empty() else "No script is open in the script editor.",
			{"path": path, "open": Array(open)}
		)
	var unsaved: bool = ScriptTabs.is_unsaved(path) == true
	if unsaved and discard != true:
		return Errors.editor_busy(
			"%s has unsaved edits in the script editor." % path,
			"Save it in the editor first, or pass discard_unsaved: true to close it without saving.",
			{"path": path}
		)
	var err: Error = ScriptTabs.close(path)
	if err != OK:
		return Errors.internal("The script editor could not close %s: %s." % [path, error_string(err)])
	return {"path": path, "closed": true, "discarded_unsaved": unsaved}


## A tab path: res:// paths are normalised, built-in script paths
## ("scene.tscn::GDScript_x") are taken as given.
static func _tab_path(text: String) -> String:
	if text.contains("::"):
		return text
	var normalized: Variant = Paths.normalize(text)
	return str(normalized) if normalized is String else text


# --- reload_open_scripts -----------------------------------------------------


## Returns {"reloaded": [...], "kept_unsaved": [...], "changed": [...]}.
func reload_open_scripts(params: Dictionary) -> Variant:
	var unsupported: Errors.McpError = _needs_tab_api("reload_open_scripts")
	if unsupported != null:
		return unsupported
	var paths_param: Variant = Params.optional_string_array(params, "paths", PackedStringArray(), 500)
	if paths_param is Errors.McpError:
		return paths_param
	var open: PackedStringArray = ScriptTabs.open_paths()
	var wanted: PackedStringArray = PackedStringArray()
	if params.get("paths") == null:
		wanted = open
	else:
		var requested: PackedStringArray = paths_param
		for text: String in requested:
			var path: String = _tab_path(text)
			if not open.has(path):
				return Errors.not_found(
					"%s is not open in the script editor." % path,
					"get_open_scripts lists the open scripts.",
					{"path": path, "open": Array(open)}
				)
			if not wanted.has(path):
				wanted.append(path)
	var reloaded: Array = []
	var kept: Array = []
	var changed: Array = []
	for path: String in wanted:
		if path.contains("::"):
			# Built-in scripts live in their scene, not in a file of their own.
			continue
		if ScriptTabs.is_unsaved(path) == true:
			kept.append(path)
			continue
		var disk: String = FileAccess.get_file_as_string(path)
		var buffer: Variant = ScriptTabs.buffer_text(path)
		if buffer is String and str(buffer).replace("\r", "") != disk.replace("\r", ""):
			# Like edit_script: a loaded copy is recompiled only when the file
			# compiles, so a broken file logs nothing and live instances keep
			# working.
			var diagnosis: Dictionary = await _diagnostics.diagnose(path, disk)
			await ScriptFiles.after_write(path, disk, GdDiagnostics.compiles(diagnosis))
			var err: Error = ScriptTabs.reopen(path)
			if err != OK:
				return Errors.internal("The script editor could not reload %s: %s." % [path, error_string(err)])
			changed.append(path)
		reloaded.append(path)
	return {"reloaded": reloaded, "kept_unsaved": kept, "changed": changed}


# --- attach_script -----------------------------------------------------------


## Returns {"path", "script", "previous_script"} plus the edit fields.
func attach_script(params: Dictionary) -> Variant:
	var path_param: Variant = Params.required_string(params, "path")
	if path_param is Errors.McpError:
		return path_param
	if not params.has("script"):
		return Errors.invalid_params("script is required: a res:// path of a .gd file, or null to detach the script.")
	var script_param: Variant = params.get("script")
	if script_param != null and (not script_param is String or str(script_param).is_empty()):
		return Errors.invalid_params("script must be a res:// path of a .gd file, or null to detach.")
	var target: Variant = await SceneAccess.target(params, _log_buffer)
	if target is Errors.McpError:
		return target
	var info: Dictionary = target
	var root: Node = info["root"]
	var resolved: Variant = SceneAccess.resolve(root, str(path_param), "path")
	if resolved is Errors.McpError:
		return resolved
	var node: Node = resolved
	var node_path: String = SceneAccess.node_path(root, node)
	var attached: Variant = node.get_script()
	var old_script: Script = attached if attached is Script else null
	var previous: Variant = null
	if old_script != null:
		previous = old_script.resource_path
	var new_script: Script = null
	if script_param != null:
		var checked: Variant = ScriptFiles.script_path(str(script_param), false, "script")
		if checked is Errors.McpError:
			return checked
		var script_path: String = checked
		if not Paths.file_exists(script_path):
			return Paths.not_found(script_path, "script")
		var file: Variant = ScriptFiles.read(script_path)
		if file is Errors.McpError:
			return file
		var file_info: Dictionary = file
		var diagnosis: Dictionary = await _diagnostics.diagnose(script_path, str(file_info["text"]))
		if diagnosis["valid"] != true:
			return Errors.invalid_params(
				"%s does not compile, so it cannot be attached." % script_path,
				"Fix the errors (edit_script) and attach it again.",
				{"script": script_path, "errors": diagnosis["errors"]}
			)
		var loaded: Variant = NodeCommands.load_script(script_path, node.get_class())
		if loaded is Errors.McpError:
			var refused: Errors.McpError = loaded
			if refused.code == Errors.INVALID_PARAMS and refused.data is Dictionary:
				var refused_data: Dictionary = refused.data
				refused.message = "The script %s extends %s, so it cannot be attached to %s (a %s)." % [script_path, refused_data.get("script_base", "?"), node_path, node.get_class()]
			return refused
		new_script = loaded
	var result: Dictionary = {"path": node_path, "script": null, "previous_script": previous}
	if new_script != null:
		result["script"] = new_script.resource_path
	if new_script == old_script:
		result["unchanged"] = true
		return _finish(result, {"scene": SceneAccess.path_or_null(root), "unsaved": SceneAccess.is_unsaved(root), "undo_action": null}, info["flags"])
	var old_values: Dictionary = script_values(node, old_script)
	var action: String = ("Attach Script %s to %s" % [new_script.resource_path.get_file(), node_path]) if new_script != null else "Detach Script from %s" % node_path
	var step: Undo.Step = Undo.begin(action, root)
	step.manager.add_do_method(node, "set_script", new_script)
	step.manager.add_undo_method(node, "set_script", old_script)
	for name: String in old_values:
		step.manager.add_undo_property(node, name, old_values[name])
	var fields: Dictionary = step.commit()
	return _finish(result, fields, info["flags"])


## The stored values of the variables a script gives node: {name: value}.
## Read through the script's property list, because in the editor a script
## runs as a placeholder whose property list may lack the script-variable
## flag.
static func script_values(node: Node, script: Script) -> Dictionary:
	var out: Dictionary = {}
	if script == null:
		return out
	for prop: Dictionary in script.get_script_property_list():
		var usage: int = prop["usage"]
		if usage & PROPERTY_USAGE_STORAGE == 0:
			continue
		var name: String = str(prop["name"])
		out[name] = node.get(name)
	return out


static func _finish(result: Dictionary, fields: Dictionary, flags: Variant) -> Dictionary:
	result.merge(fields)
	if flags is Dictionary:
		var flag_fields: Dictionary = flags
		result.merge(flag_fields)
	return result
