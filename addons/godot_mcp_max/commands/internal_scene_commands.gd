@tool
extends RefCounted
## Test-support methods for the scene tools. Registered only when the editor
## runs with GODOT_MCP_MAX_TEST=1.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const SceneAccess := preload("res://addons/godot_mcp_max/core/scene_access.gd")
const Undo := preload("res://addons/godot_mcp_max/core/undo.gd")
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


## Undoes one step of a scene's history (default: the current scene).
## Returns {"done", "action", "history", "unsaved"}.
func undo(params: Dictionary) -> Variant:
	var target: Variant = await SceneAccess.target(params, _log_buffer)
	if target is Errors.McpError:
		return target
	var root: Node = target["root"]
	var out: Dictionary = Undo.undo(root)
	out["history"] = Undo.describe(root)
	out["unsaved"] = SceneAccess.is_unsaved(root)
	return out


## Redoes one step of a scene's history. Returns {"done", "action",
## "history", "unsaved"}.
func redo(params: Dictionary) -> Variant:
	var target: Variant = await SceneAccess.target(params, _log_buffer)
	if target is Errors.McpError:
		return target
	var root: Node = target["root"]
	var out: Dictionary = Undo.redo(root)
	out["history"] = Undo.describe(root)
	out["unsaved"] = SceneAccess.is_unsaved(root)
	return out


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
	var err: Error = EditorInterface.close_scene()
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
		EditorInterface.close_scene()
		await tree.process_frame
	var instance: Variant = ClassDB.instantiate(str(type_param))
	if not instance is Node:
		return Errors.invalid_params("Unknown node type %s." % str(type_param))
	var root: Node = instance
	root.name = str(name_param)
	EditorInterface.add_root_node(root)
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
