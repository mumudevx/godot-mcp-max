@tool
extends RefCounted
## Editor selection tools: get_editor_selection, select_nodes,
## clear_editor_selection.
##
## They use EditorInterface.get_selection() (EditorSelection) and
## EditorInterface.edit_node(), which work in a headless editor too (verified
## on Godot 4.7.2: nodes added to the selection are reported back, and the
## Inspector reports the node given to edit_node() as its edited object).
## Selection changes are not undo steps and do not mark the scene unsaved.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const SceneAccess := preload("res://addons/godot_mcp_max/core/scene_access.gd")
const LogBuffer := preload("res://addons/godot_mcp_max/core/log_buffer.gd")

const MAX_PATHS: int = 200

var _log_buffer: LogBuffer = null


func _init(log_buffer: LogBuffer) -> void:
	_log_buffer = log_buffer


func register(router: CommandRouter) -> void:
	router.register("get_editor_selection", get_editor_selection)
	router.register("select_nodes", select_nodes)
	router.register("clear_editor_selection", clear_editor_selection)


## The selected nodes of the edited scene, in selection order.
static func selected_nodes(root: Node) -> Array[Node]:
	var out: Array[Node] = []
	if root == null:
		return out
	for node: Node in EditorInterface.get_selection().get_selected_nodes():
		if node == root or root.is_ancestor_of(node):
			out.append(node)
	return out


static func describe(root: Node, node: Node) -> Dictionary:
	return {"path": SceneAccess.node_path(root, node), "name": str(node.name), "type": node.get_class()}


## Returns {"scene", "nodes": [{"path", "name", "type"}]}.
func get_editor_selection(_params: Dictionary) -> Variant:
	var root: Node = SceneAccess.edited_root()
	var nodes: Array = []
	for node: Node in selected_nodes(root):
		nodes.append(describe(root, node))
	return {"scene": SceneAccess.path_or_null(root), "nodes": nodes}


## Returns {"selected": [paths], "inspected": path or null} plus the scene
## targeting flags.
func select_nodes(params: Dictionary) -> Variant:
	var raw: Variant = params.get("paths")
	if not raw is Array:
		return Errors.invalid_params("paths is required: an array of 1 to %d node paths." % MAX_PATHS)
	var paths_value: Variant = Params.optional_string_array(params, "paths", PackedStringArray(), MAX_PATHS)
	if paths_value is Errors.McpError:
		return paths_value
	var paths: PackedStringArray = paths_value
	if paths.is_empty():
		return Errors.invalid_params("paths must hold at least one node path.", "Use clear_editor_selection to clear the selection.")
	var inspect_param: Variant = Params.optional_bool(params, "inspect", true)
	if inspect_param is Errors.McpError:
		return inspect_param
	var add_param: Variant = Params.optional_bool(params, "add", false)
	if add_param is Errors.McpError:
		return add_param
	var target: Variant = await SceneAccess.target(params, _log_buffer)
	if target is Errors.McpError:
		return target
	var info: Dictionary = target
	var root: Node = info["root"]
	var nodes: Array[Node] = []
	for path: String in paths:
		var resolved: Variant = SceneAccess.resolve(root, path, "paths")
		if resolved is Errors.McpError:
			return resolved
		var node: Node = resolved
		if not nodes.has(node):
			nodes.append(node)
	var selection: EditorSelection = EditorInterface.get_selection()
	var add: bool = add_param
	var inspect: bool = inspect_param
	var keep: Array[Node] = selected_nodes(root) if add else ([] as Array[Node])
	var inspected: Variant = null
	if inspect:
		# edit_node() makes the node the only selected one, so it goes first
		# and the selection is built afterwards.
		EditorInterface.edit_node(nodes[0])
		var edited: Object = EditorInterface.get_inspector().get_edited_object()
		if edited is Node:
			var edited_node: Node = edited
			if edited_node == root or root.is_ancestor_of(edited_node):
				inspected = SceneAccess.node_path(root, edited_node)
	selection.clear()
	for node: Node in keep:
		selection.add_node(node)
	for node: Node in nodes:
		if not keep.has(node):
			selection.add_node(node)
	var selected: Array = []
	for node: Node in selected_nodes(root):
		selected.append(SceneAccess.node_path(root, node))
	var result: Dictionary = {"selected": selected, "inspected": inspected}
	var flags: Dictionary = info["flags"]
	result.merge(flags)
	return result


## Returns {"cleared": <number of nodes that were selected>}.
func clear_editor_selection(_params: Dictionary) -> Variant:
	var selection: EditorSelection = EditorInterface.get_selection()
	var count: int = selection.get_selected_nodes().size()
	selection.clear()
	return {"cleared": count}
