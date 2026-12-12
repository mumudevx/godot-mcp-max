@tool
extends RefCounted
## Test-support methods for the scene tools. Registered only when the editor
## runs with GODOT_MCP_MAX_TEST=1.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const SceneAccess := preload("res://addons/godot_mcp_max/core/scene_access.gd")
const Undo := preload("res://addons/godot_mcp_max/core/undo.gd")
const VariantCodec := preload("res://addons/godot_mcp_max/core/variant_codec.gd")
const EditorUi := preload("res://addons/godot_mcp_max/core/editor_ui.gd")
const GameSession := preload("res://addons/godot_mcp_max/core/game_session.gd")
const GameProcess := preload("res://addons/godot_mcp_max/core/game_process.gd")
const LogBuffer := preload("res://addons/godot_mcp_max/core/log_buffer.gd")
const SceneCommands := preload("res://addons/godot_mcp_max/commands/scene_commands.gd")
const SceneRunCommands := preload("res://addons/godot_mcp_max/commands/scene_run_commands.gd")

var _log_buffer: LogBuffer = null
var _session: GameSession = null


func _init(log_buffer: LogBuffer, session: GameSession) -> void:
	_log_buffer = log_buffer
	_session = session


func register(router: CommandRouter) -> void:
	router.register("internal.undo", undo)
	router.register("internal.redo", redo)
	router.register("internal.scene_state", scene_state)
	router.register("internal.mark_unsaved", mark_unsaved)
	router.register("internal.close_scene", close_scene)
	router.register("internal.new_unsaved_scene", new_unsaved_scene)
	router.register("internal.raw_open_scene", raw_open_scene)
	router.register("internal.set_trash_failure", set_trash_failure)
	router.register("internal.game_state", game_state)
	router.register("internal.set_play_auto_save", set_play_auto_save)
	router.register("internal.scene_dump", scene_dump)
	router.register("internal.global_history", func(_params: Dictionary) -> Variant: return global_history())


## Undoes one step of a scene's history (default: the current scene).
## Returns {"done", "action", "history", "unsaved"}.
## With history "global", undoes a step of the editor's global history
## (edits of resource files) instead.
func undo(params: Dictionary) -> Variant:
	if params.get("history") == "global":
		return _global_step(true)
	var target: Variant = await SceneAccess.target(params, _log_buffer)
	if target is Errors.McpError:
		return target
	var root: Node = target["root"]
	var out: Dictionary = Undo.undo(root)
	out["history"] = Undo.describe(root)
	await SceneAccess.settle_unsaved()
	out["unsaved"] = SceneAccess.is_unsaved(root)
	return out


## Redoes one step of a scene's history. Returns {"done", "action",
## "history", "unsaved"}.
func redo(params: Dictionary) -> Variant:
	if params.get("history") == "global":
		return _global_step(false)
	var target: Variant = await SceneAccess.target(params, _log_buffer)
	if target is Errors.McpError:
		return target
	var root: Node = target["root"]
	var out: Dictionary = Undo.redo(root)
	out["history"] = Undo.describe(root)
	await SceneAccess.settle_unsaved()
	out["unsaved"] = SceneAccess.is_unsaved(root)
	return out


## Undoes or redoes one step of the global history. Returns {"done",
## "action", "history": {"history_count", "current_action", "has_undo",
## "has_redo"}}.
static func _global_step(undo_step: bool) -> Dictionary:
	var manager: EditorUndoRedoManager = EditorInterface.get_editor_undo_redo()
	var history: UndoRedo = manager.get_history_undo_redo(EditorUndoRedoManager.GLOBAL_HISTORY)
	var name: String = history.get_current_action_name()
	var done: bool = history.undo() if undo_step else history.redo()
	if not undo_step and done:
		name = history.get_current_action_name()
	return {"done": done, "action": name if done else "", "history": global_history()}


## {"history_count", "current_action", "has_undo", "has_redo"} of the global
## history.
static func global_history() -> Dictionary:
	var manager: EditorUndoRedoManager = EditorInterface.get_editor_undo_redo()
	var history: UndoRedo = manager.get_history_undo_redo(EditorUndoRedoManager.GLOBAL_HISTORY)
	return {
		"history_count": history.get_history_count(),
		"current_action": history.get_current_action_name(),
		"has_undo": history.has_undo(),
		"has_redo": history.has_redo(),
	}


## The editor's scene state: {"current", "tabs": [{"path", "name",
## "unsaved"}], "history"?, "dialogs", "playing", "playing_scene"}.
func scene_state(_params: Dictionary) -> Variant:
	var tabs: Array = []
	for tab: Dictionary in SceneAccess.tabs():
		var root: Node = tab["root"]
		tabs.append({"path": tab["path"], "name": str(root.name), "unsaved": tab["unsaved"]})
	var dialogs: Array = []
	for window: Window in EditorUi.visible_dialogs():
		dialogs.append(EditorUi.dialog_info(window))
	var current: Node = SceneAccess.edited_root()
	var out: Dictionary = {
		"current": SceneAccess.path_or_null(current),
		"current_name": null if current == null else (current.name as Variant),
		"tabs": tabs,
		"dialogs": dialogs,
		"playing": EditorInterface.is_playing_scene(),
		"playing_scene": SceneRunCommands.playing_scene_path(),
	}
	if current != null:
		out["history"] = Undo.describe(current)
	return out


## Marks the current scene (or the scene given) as having unsaved changes.
func mark_unsaved(params: Dictionary) -> Variant:
	var target: Variant = await SceneAccess.target(params, _log_buffer)
	if target is Errors.McpError:
		return target
	EditorInterface.mark_scene_as_unsaved()
	var target_info: Dictionary = target
	var root: Node = target_info["root"]
	return {"scene": target_info["path"], "unsaved": SceneAccess.is_unsaved(root)}


## Closes the current scene (or the scene given) without saving.
func close_scene(params: Dictionary) -> Variant:
	var target: Variant = await SceneAccess.target(params, _log_buffer)
	if target is Errors.McpError:
		return target
	var err: Error = await SceneAccess.close_current()
	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	await tree.process_frame
	return {"closed": err == OK, "current": SceneAccess.path_or_null(SceneAccess.edited_root())}


## Closes every open scene and makes a new, never-saved scene with a root of
## the given type. Returns {"name", "type"}.
func new_unsaved_scene(params: Dictionary) -> Variant:
	var type_param: Variant = Params.optional_string(params, "type", "Node2D")
	if type_param is Errors.McpError:
		return type_param
	var name_param: Variant = Params.optional_string(params, "name", "Unsaved")
	if name_param is Errors.McpError:
		return name_param
	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	for i: int in 64:
		if SceneAccess.edited_root() == null:
			break
		await SceneAccess.close_current()
		await tree.process_frame
	var instance: Variant = ClassDB.instantiate(str(type_param))
	if not instance is Node:
		return Errors.invalid_params("Unknown node type %s." % str(type_param))
	var root: Node = instance
	root.name = str(name_param)
	if EditorInterface.has_method("add_root_node"):
		EditorInterface.call("add_root_node", root)
	else:
		# Godot 4.5 has no EditorInterface.add_root_node (4.6); it does what
		# that method does with EditorNode.set_edited_scene, which is bound.
		var editor_node: Node = EditorInterface.get_base_control().get_parent()
		if editor_node == null or not editor_node.has_method("set_edited_scene"):
			root.free()
			return Errors.internal("The editor offers no way to add a scene root (EditorInterface.add_root_node or EditorNode.set_edited_scene).")
		editor_node.call("set_edited_scene", root)
	await tree.process_frame
	EditorInterface.mark_scene_as_unsaved()
	return {"name": str(root.name), "type": root.get_class(), "tabs": SceneAccess.tabs().size()}


## Calls EditorInterface.open_scene_from_path() directly, without the
## checks the tools make, and returns the dialogs it raised (closed again).
func raw_open_scene(params: Dictionary) -> Variant:
	var path_param: Variant = Params.required_string(params, "path")
	if path_param is Errors.McpError:
		return path_param
	var before: Array[Window] = EditorUi.visible_dialogs()
	EditorInterface.open_scene_from_path(str(path_param))
	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	await tree.process_frame
	var dialogs: Array = EditorUi.close_new_dialogs(before)
	return {"dialogs": dialogs, "current": SceneAccess.path_or_null(SceneAccess.edited_root())}


## Makes delete_scene behave as if the system trash were unavailable.
func set_trash_failure(params: Dictionary) -> Variant:
	var fail_param: Variant = Params.optional_bool(params, "fail", true)
	if fail_param is Errors.McpError:
		return fail_param
	SceneCommands.simulate_trash_failure = fail_param
	return {"fail": SceneCommands.simulate_trash_failure}


## {"playing", "playing_scene", "pid", "session_active", "session_breaked",
## "errors"}.
func game_state(_params: Dictionary) -> Variant:
	return {
		"playing": EditorInterface.is_playing_scene(),
		"playing_scene": SceneRunCommands.playing_scene_path(),
		"pid": GameProcess.find_game_pid(),
		"session_active": _session.any_active() if _session != null else false,
		"session_breaked": _session.any_breaked() if _session != null else false,
		"errors": EditorUi.debugger_errors(),
	}


## Makes play_scene act as if the editor setting
## run/auto_save/save_before_running had the given value (null: read the
## real setting), without changing the editor settings.
func set_play_auto_save(params: Dictionary) -> Variant:
	var raw: Variant = params.get("value")
	if raw == null:
		SceneRunCommands.auto_save_override = -1
	elif raw is bool:
		SceneRunCommands.auto_save_override = 1 if raw else 0
	else:
		return Errors.invalid_params("value must be true, false or null.")
	return {"override": SceneRunCommands.auto_save_override}


## A full dump of the edited scene (default: the current one) for exact
## before/after comparisons: every node below the root in tree order (nodes
## of instanced sub-scenes included) with its class, owner, index, instance
## file, editable-children flag, script, groups, stored properties (built-in
## resources expanded) and outgoing signal connections; plus the undo history
## of the scene. Returns {"scene", "nodes": [...], "history"}.
func scene_dump(params: Dictionary) -> Variant:
	var target: Variant = await SceneAccess.target(params, _log_buffer)
	if target is Errors.McpError:
		return target
	var info: Dictionary = target
	var root: Node = info["root"]
	var nodes: Array = []
	_dump_node(root, root, nodes)
	return {"scene": SceneAccess.path_or_null(root), "nodes": nodes, "history": Undo.describe(root), "unsaved": SceneAccess.is_unsaved(root)}


static func _dump_node(root: Node, node: Node, out: Array) -> void:
	var groups: Array = []
	for group: StringName in node.get_groups():
		if not str(group).begins_with("_"):
			groups.append(str(group))
	groups.sort()
	var properties: Dictionary = {}
	for prop: Dictionary in node.get_property_list():
		var usage: int = prop["usage"]
		if (usage & PROPERTY_USAGE_STORAGE) == 0:
			continue
		var name: String = str(prop["name"])
		properties[name] = _dump_value(node.get(name), 0)
	var connections: Array = []
	for sig: Dictionary in node.get_signal_list():
		for connection: Dictionary in node.get_signal_connection_list(str(sig["name"])):
			var callable: Callable = connection["callable"]
			var target_object: Object = callable.get_object()
			if not target_object is Node:
				continue
			var target_node: Node = target_object
			# Connections the editor itself makes to scene nodes (scene tree
			# dock, inspector) are not part of the scene.
			if target_node != root and not root.is_ancestor_of(target_node):
				continue
			# Nor are connections to nodes without an owner, such as the
			# internal PhysicalBoneSimulator3D a Skeleton3D makes for itself
			# (its generated name differs in every editor).
			if target_node != root and target_node.owner == null:
				continue
			connections.append({
				"signal": str(sig["name"]),
				"target": SceneAccess.node_path(root, target_node),
				"method": str(callable.get_method()),
				"flags": connection["flags"],
				"binds": _dump_value(callable.get_bound_arguments(), 0),
				"unbinds": callable.get_unbound_arguments_count(),
			})
	connections.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return JSON.stringify(a) < JSON.stringify(b))
	out.append({
		"path": SceneAccess.node_path(root, node),
		"class": node.get_class(),
		"owner": _owner_path(root, node),
		"index": node.get_index(),
		"instance": node.scene_file_path if node != root else "",
		"editable": node != root and root.is_editable_instance(node),
		"groups": groups,
		"properties": properties,
		"connections": connections,
	})
	for child: Node in node.get_children():
		_dump_node(root, child, out)


static func _owner_path(root: Node, node: Node) -> Variant:
	if node.owner != null and (node.owner == root or root.is_ancestor_of(node.owner)):
		return SceneAccess.node_path(root, node.owner)
	return null


## JSON form of a value for scene_dump: built-in resources are expanded into
## {"$builtin": class, "properties": {...}}, files are {"$file": path}.
static func _dump_value(value: Variant, depth: int) -> Variant:
	if depth > 8:
		return "<depth>"
	if value is Resource:
		var resource: Resource = value
		var path: String = resource.resource_path
		if not path.is_empty() and not path.contains("::"):
			return {"$file": path}
		var properties: Dictionary = {}
		for prop: Dictionary in resource.get_property_list():
			var usage: int = prop["usage"]
			var name: String = str(prop["name"])
			if (usage & PROPERTY_USAGE_STORAGE) == 0 or name == "resource_path":
				continue
			properties[name] = _dump_value(resource.get(name), depth + 1)
		return {"$builtin": resource.get_class(), "properties": properties}
	if value is Array:
		var arr: Array = value
		var out: Array = []
		for item: Variant in arr:
			out.append(_dump_value(item, depth + 1))
		return out
	if value is Dictionary:
		var dict: Dictionary = value
		var out_dict: Dictionary = {}
		for key: Variant in dict:
			out_dict[VariantCodec.key_string(key)] = _dump_value(dict[key], depth + 1)
		return out_dict
	return VariantCodec.encode(value)
