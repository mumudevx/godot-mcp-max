@tool
extends RefCounted
## Test-only runtime methods (registered with GODOT_MCP_MAX_TEST=1):
## the state of the game bridge, and the debugger's pause and continue.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const GameSession := preload("res://addons/godot_mcp_max/core/game_session.gd")
const EditorUi := preload("res://addons/godot_mcp_max/core/editor_ui.gd")
const OneShotGuard := preload("res://addons/godot_mcp_max/core/one_shot_guard.gd")

var _session: GameSession = null
var _guard: OneShotGuard = null


func _init(session: GameSession, guard: OneShotGuard) -> void:
	_session = session
	_guard = guard


func register(router: CommandRouter) -> void:
	router.register("internal.bridge_state", bridge_state)
	router.register("internal.debugger_break", debugger_break)
	router.register("internal.debugger_continue", debugger_continue)
	router.register("internal.input_map_tab", input_map_tab)
	router.register("internal.one_shot_guard", one_shot_guard)
	router.register("internal.release_inputs_everywhere", release_inputs_everywhere)


## The actions the Project Settings dialog's Input Map tab lists.
func input_map_tab(_params: Dictionary) -> Variant:
	return {"actions": EditorUi.input_map_tab_actions()}


## {"armed": n, "armed_paths": [...]} for the edited scene.
func one_shot_guard(_params: Dictionary) -> Variant:
	var paths: Array = []
	var root: Node = EditorInterface.get_edited_scene_root()
	for node: Node in OneShotGuard.particle_nodes(root):
		if _guard != null and _guard.is_armed(node):
			paths.append(str(root.get_path_to(node)))
	return {"armed": _guard.armed_count() if _guard != null else 0, "armed_paths": paths}


## What the plugin does when it is disabled or its last client leaves.
func release_inputs_everywhere(_params: Dictionary) -> Variant:
	return {"sent": _session.notify_all("release_inputs", {})}


## Returns {"sessions": [{"id", "breaked", "hello"}], "playing",
## "payload_files": {"written", "read"}} for the active sessions, in
## instance order.
func bridge_state(_params: Dictionary) -> Variant:
	var sessions: Array = []
	for id: int in _session.active_sessions():
		var session: EditorDebuggerSession = _session.get_session(id)
		var hello: Dictionary = _session.hello_of(id)
		var entry: Dictionary = {"id": id, "breaked": session.is_breaked(), "hello": null}
		if not hello.is_empty():
			entry["hello"] = hello
		sessions.append(entry)
	return {
		"sessions": sessions,
		"playing": EditorInterface.is_playing_scene(),
		"payload_files": {"written": _session.payload_files_written, "read": _session.payload_files_read},
	}


func _picked(params: Dictionary) -> Variant:
	var instance: Variant = Params.optional_int(params, "instance", 0, 0, 63)
	if instance is Errors.McpError:
		return instance
	var ids: Array[int] = _session.active_sessions()
	if Params.whole(instance) >= ids.size():
		return Errors.make(Errors.GAME_NOT_RUNNING, "No game with that instance is running.")
	return _session.get_session(ids[Params.whole(instance)])


## Pauses the game in the debugger, as the editor's Break button does, and
## waits until the session reports the break.
func debugger_break(params: Dictionary) -> Variant:
	var picked: Variant = _picked(params)
	if picked is Errors.McpError:
		return picked
	var session: EditorDebuggerSession = picked
	EditorUi.debugger_break(session)
	return await _wait_breaked(session, true)


func debugger_continue(params: Dictionary) -> Variant:
	var picked: Variant = _picked(params)
	if picked is Errors.McpError:
		return picked
	var session: EditorDebuggerSession = picked
	EditorUi.debugger_continue(session)
	return await _wait_breaked(session, false)


func _wait_breaked(session: EditorDebuggerSession, wanted: bool) -> Dictionary:
	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	var deadline: int = Time.get_ticks_msec() + 5000
	while session.is_active() and session.is_breaked() != wanted and Time.get_ticks_msec() < deadline:
		await tree.process_frame
	return {"breaked": session.is_breaked()}
