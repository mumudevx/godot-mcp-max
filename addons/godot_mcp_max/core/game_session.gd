@tool
extends EditorDebuggerPlugin
## Follows the editor's debugger sessions, so play_scene can tell when a game
## has connected, stopped at a script error, or ended.
##
## A game started from the editor connects back to the debugger at once; on
## Godot 4.7.2 a session starts about 0.1 s after play. A script error in the
## game does not end it: the debugger breaks and the game waits, still
## running. Registered by plugin.gd with add_debugger_plugin().

const EditorUi := preload("res://addons/godot_mcp_max/core/editor_ui.gd")

## Increases each time a session starts, stops or breaks.
var started_count: int = 0
var stopped_count: int = 0
var breaked_count: int = 0
## The debugger's Errors tab when the latest run was requested: its entry
## count and the instance id of its first item. The editor clears the tab when
## a new game connects, but not at once; comparing the first item tells
## whether it has been cleared since.
var _errors_before: int = 0
var _first_error_id: int = 0
var _connected: Dictionary[int, bool] = {}


func _setup_session(session_id: int) -> void:
	if _connected.has(session_id):
		return
	_connected[session_id] = true
	var session: EditorDebuggerSession = get_session(session_id)
	session.started.connect(_on_started)
	session.stopped.connect(_on_stopped)
	session.breaked.connect(_on_breaked)


func _on_started() -> void:
	started_count += 1


func _on_stopped() -> void:
	stopped_count += 1


func _on_breaked(_can_debug: bool) -> void:
	breaked_count += 1


## True when any debugger session is connected to a game.
func any_active() -> bool:
	for session_id: int in _connected:
		var session: EditorDebuggerSession = get_session(session_id)
		if session != null and session.is_active():
			return true
	return false


## True when a connected game is stopped in the debugger.
func any_breaked() -> bool:
	for session_id: int in _connected:
		var session: EditorDebuggerSession = get_session(session_id)
		if session != null and session.is_active() and session.is_breaked():
			return true
	return false


## Remembers the state of the debugger's Errors tab before a game starts.
func mark_run_start() -> void:
	var tree: Tree = EditorUi.debugger_errors_tree()
	_errors_before = 0
	_first_error_id = 0
	if tree == null or tree.get_root() == null:
		return
	var first: TreeItem = tree.get_root().get_first_child()
	if first != null:
		_first_error_id = first.get_instance_id()
		_errors_before = tree.get_root().get_child_count()


## Errors and warnings the game started after mark_run_start() reported so
## far (debugger Errors tab).
func game_errors() -> Array:
	var all: Array = EditorUi.debugger_errors()
	var tree: Tree = EditorUi.debugger_errors_tree()
	var first: TreeItem = null
	if tree != null and tree.get_root() != null:
		first = tree.get_root().get_first_child()
	var cleared: bool = _first_error_id != 0 and (first == null or first.get_instance_id() != _first_error_id)
	if cleared or _errors_before > all.size():
		return all
	return all.slice(_errors_before)
