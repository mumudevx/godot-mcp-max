@tool
extends RefCounted
## Test-support methods for the script and log tools. Registered only when
## the editor runs with GODOT_MCP_MAX_TEST=1.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const Paths := preload("res://addons/godot_mcp_max/core/paths.gd")
const ScriptTabs := preload("res://addons/godot_mcp_max/core/script_tabs.gd")
const GdDiagnostics := preload("res://addons/godot_mcp_max/core/gd_diagnostics.gd")
const EditorUi := preload("res://addons/godot_mcp_max/core/editor_ui.gd")
const SceneAccess := preload("res://addons/godot_mcp_max/core/scene_access.gd")

var _diagnostics: GdDiagnostics = null


func _init(diagnostics_in: GdDiagnostics) -> void:
	_diagnostics = diagnostics_in


func register(router: CommandRouter) -> void:
	router.register("internal.open_script", open_script)
	router.register("internal.script_tabs", script_tabs)
	router.register("internal.mark_script_unsaved", mark_script_unsaved)
	router.register("internal.diagnostics", diagnostics)
	router.register("internal.output_panel", output_panel)
	router.register("internal.script_state", script_state)
	router.register("internal.print", print_message)


## Opens a script in the script editor. {path, keep_current?} -> {open}.
func open_script(params: Dictionary) -> Variant:
	var path: Variant = Params.required_string(params, "path")
	if path is Errors.McpError:
		return path
	var keep: bool = params.get("keep_current") == true
	return {"open": ScriptTabs.open(str(path), keep), "current": ScriptTabs.current_path()}


## The script editor's tabs with their buffer text, unsaved state and the
## visible dialogs: {"tabs": [{"path", "text", "unsaved"}], "current",
## "dialogs"}.
func script_tabs(_params: Dictionary) -> Variant:
	var tabs: Array = []
	var current: String = ScriptTabs.current_path()
	for path: String in ScriptTabs.open_paths():
		tabs.append({"path": path, "text": ScriptTabs.buffer_text(path), "unsaved": ScriptTabs.is_unsaved(path)})
	ScriptTabs.focus(current)
	var dialogs: Array = []
	for window: Window in EditorUi.visible_dialogs():
		dialogs.append(EditorUi.dialog_info(window))
	return {"tabs": tabs, "current": ScriptTabs.current_path(), "dialogs": dialogs}


## Types into the open buffer of a script so it has unsaved edits.
## {path, append?} -> {unsaved}.
func mark_script_unsaved(params: Dictionary) -> Variant:
	var path: Variant = Params.required_string(params, "path")
	if path is Errors.McpError:
		return path
	var previous: String = ScriptTabs.current_path()
	var code: CodeEdit = ScriptTabs.code_edit_of(str(path))
	if code == null:
		return Errors.not_found("%s is not open in the script editor." % path)
	var append: String = str(params.get("append", "\n# unsaved edit\n"))
	code.insert_text(append, code.get_line_count() - 1, code.get_line(code.get_line_count() - 1).length())
	ScriptTabs.focus(previous)
	return {"unsaved": ScriptTabs.is_unsaved(str(path)), "text": code.text}


## Diagnostics backend control. {backend?: "", "language_server",
## "compile"} -> status. With path and text, also runs a diagnosis.
func diagnostics(params: Dictionary) -> Variant:
	if params.has("backend"):
		var backend: String = str(params["backend"])
		if not ["", GdDiagnostics.BACKEND_LSP, GdDiagnostics.BACKEND_COMPILE].has(backend):
			return Errors.invalid_params("backend must be \"\", language_server or compile.")
		_diagnostics.forced_backend = backend
	var out: Dictionary = {"status": _diagnostics.status()}
	if params.get("path") is String and params.get("text") is String:
		out["diagnosis"] = await _diagnostics.diagnose(str(params["path"]), str(params["text"]))
		out["status"] = _diagnostics.status()
	return out


## The Output panel's text: {"text"}.
func output_panel(_params: Dictionary) -> Variant:
	return {"text": EditorUi.output_panel_text()}


## State of a loaded script resource and of nodes using it in the edited
## scene: {"cached", "source", "valid"?, "nodes": [{"path", "value"}]}.
## property names a variable to read from those nodes, call a method
## without arguments to call on them.
func script_state(params: Dictionary) -> Variant:
	var path: Variant = Params.required_string(params, "path")
	if path is Errors.McpError:
		return path
	var out: Dictionary = {"cached": ResourceLoader.has_cached(str(path))}
	if out["cached"]:
		var script: Script = ResourceLoader.load(str(path)) as Script
		out["source"] = script.source_code
		out["can_instantiate"] = script.can_instantiate()
		out["global_name"] = str(script.get_global_name())
	var nodes: Array = []
	var root: Node = SceneAccess.edited_root()
	var property: String = str(params.get("property", ""))
	var method: String = str(params.get("call", ""))
	if root != null:
		var stack: Array[Node] = [root]
		while not stack.is_empty():
			var node: Node = stack.pop_back()
			var attached: Variant = node.get_script()
			var attached_path: String = ""
			if attached is Script:
				var attached_script: Script = attached
				attached_path = attached_script.resource_path
			if attached_path == str(path):
				var entry: Dictionary = {"path": SceneAccess.node_path(root, node)}
				if not property.is_empty():
					entry["value"] = var_to_str(node.get(property))
				if not method.is_empty() and node.has_method(method):
					entry["call_result"] = var_to_str(node.call(method))
				nodes.append(entry)
			stack.append_array(node.get_children())
	out["nodes"] = nodes
	var classes: Array = []
	for entry: Dictionary in ProjectSettings.get_global_class_list():
		if str(entry.get("path", "")) == str(path):
			classes.append(str(entry.get("class", "")))
	out["global_classes"] = classes
	return out


## Logs a message, warning or error through the engine, for log tool tests.
## {kind: "message" | "warning" | "error", text, repeat?: 1} -> {}.
func print_message(params: Dictionary) -> Variant:
	var text: String = str(params.get("text", ""))
	var repeat: Variant = Params.optional_int(params, "repeat", 1, 1, 10000)
	if repeat is Errors.McpError:
		return repeat
	var times: int = repeat
	var kind: String = str(params.get("kind", "message"))
	for i: int in times:
		match kind:
			"warning":
				push_warning(text)
			"error":
				push_error(text)
			_:
				print(text)
	return {}
