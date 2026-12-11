@tool
extends RefCounted
## Keeps one-shot particle systems that are meant to play when their scene
## starts saved with emitting = true.
##
## The editor previews a one-shot system once: it plays the shot when
## emitting turns on and turns emitting off by itself when the shot ends,
## emitting finished (verified on Godot 4.7.2; in a headless editor the shot
## ends at once). A save after that writes emitting = false, so the effect
## never plays in the game. The guard arms every one-shot system of the
## edited scene that is seen emitting (a scene opened with emitting = true, a
## system create_particles or apply_particle_preset made, emitting switched
## on in the inspector). When an armed system finishes its shot the guard
## switches emitting on again, so the editor replays the preview; a system
## whose shot ends right after it was switched on (no renderer) is not
## replayed again. Before a save (EditorPlugin._apply_changes) every armed
## system that is off is switched on. These writes bypass the undo history
## and do not mark the scene as changed.
##
## Turning emitting off on purpose disarms the system: update_property with
## emitting false (also when the preview already turned it off), or an action
## on the undo history that sets emitting of the node (the inspector names it
## "Set emitting", the property tools name the node too), done, redone or
## undone, after which emitting is off. The system then stays off and is
## saved off. It is armed again when it is seen emitting. Turning it off
## from code without the undo history (execute_editor_script) keeps it armed.

const CLASSES: PackedStringArray = ["GPUParticles3D", "GPUParticles2D", "CPUParticles3D", "CPUParticles2D"]

## A shot that ends within this time after the guard switched it on is not
## replayed again.
const INSTANT_MSEC: int = 150

## The running guard, for the particle tools' results.
static var active: RefCounted = null

## Armed systems by instance id: {"node": WeakRef, "replay": bool,
## "restored_at": msec}.
var _armed: Dictionary = {}
var _undo_redo: EditorUndoRedoManager = null
## The scene history and its version at the last scan, so an action is
## looked at once.
var _seen_history: int = -1
var _seen_version: int = -1


## Arms a system a tool just made or changed, if it is one-shot and emits.
static func note(node: Node) -> void:
	var guard: RefCounted = active
	if guard != null and node.get("one_shot") == true and node.get("emitting") == true:
		guard.call("arm", node)


## Disarms a system whose emitting a tool turned off.
static func forget(node: Node) -> void:
	var guard: RefCounted = active
	if guard != null:
		guard.call("disarm", node)


## Whether a one-shot system will play when its scene starts: it emits, or
## the guard keeps it on.
static func plays_on_start(node: Node) -> bool:
	if node.get("emitting") == true:
		return true
	var guard: RefCounted = active
	return guard != null and guard.call("is_armed", node) == true


func start() -> void:
	active = self
	_undo_redo = EditorInterface.get_editor_undo_redo()
	if _undo_redo != null and not _undo_redo.history_changed.is_connected(scan):
		_undo_redo.history_changed.connect(scan)
	scan()


func stop() -> void:
	if active == self:
		active = null
	if _undo_redo != null and _undo_redo.history_changed.is_connected(scan):
		_undo_redo.history_changed.disconnect(scan)
	_undo_redo = null
	for id: int in _armed.keys():
		var node: Node = _node_of(id)
		if node != null and node.is_connected("finished", _on_finished.bind(id)):
			node.disconnect("finished", _on_finished.bind(id))
	_armed.clear()


func armed_count() -> int:
	return _armed.size()


func is_armed(node: Node) -> bool:
	return node != null and _armed.has(node.get_instance_id())


func _node_of(id: int) -> Node:
	if not _armed.has(id):
		return null
	var entry: Dictionary = _armed[id]
	var ref: WeakRef = entry["node"]
	var node: Object = ref.get_ref()
	return node as Node


static func particle_nodes(root: Node) -> Array[Node]:
	var out: Array[Node] = []
	if root == null:
		return out
	for cls: String in CLASSES:
		if root.is_class(cls):
			out.append(root)
		for node: Node in root.find_children("*", cls, true, false):
			if not out.has(node):
				out.append(node)
	return out


## Arms the edited scene's one-shot systems that emit, and disarms the ones
## the last undo history action turned off.
func scan() -> void:
	var root: Node = EditorInterface.get_edited_scene_root()
	var action: String = _current_action(root)
	for id: int in _armed.keys():
		if _node_of(id) == null:
			_armed.erase(id)
	for node: Node in particle_nodes(root):
		var id: int = node.get_instance_id()
		if node.get("one_shot") != true:
			_armed.erase(id)
			continue
		if node.get("emitting") == true:
			arm(node)
		elif _armed.has(id) and _turns_off(action, node):
			_armed.erase(id)


## The name of the action the scene history just did, redid or undid (new
## since the last scan), else "".
func _current_action(root: Node) -> String:
	if _undo_redo == null or root == null:
		return ""
	var history_id: int = _undo_redo.get_object_history_id(root)
	var history: UndoRedo = _undo_redo.get_history_undo_redo(history_id)
	if history == null:
		return ""
	var version: int = history.get_version()
	var same_history: bool = history_id == _seen_history
	var undone: bool = same_history and version < _seen_version
	var fresh: bool = not same_history or version != _seen_version
	_seen_history = history_id
	_seen_version = version
	if not fresh:
		return ""
	if undone:
		# The undone action is the one after the current one.
		var index: int = history.get_current_action() + 1
		return history.get_action_name(index) if index < history.get_history_count() else ""
	return history.get_current_action_name() if history.has_undo() else ""


## Whether the current action set emitting of this node (an off shot that
## ended by itself cannot be told apart from one turned off otherwise). The
## inspector names its action "Set emitting"; the property tools name the
## node too.
static func _turns_off(action: String, node: Node) -> bool:
	if not action.contains("emitting"):
		return false
	if action.contains(str(node.name)):
		return true
	var inspected: Object = EditorInterface.get_inspector().get_edited_object()
	return inspected == node


func disarm(node: Node) -> void:
	_armed.erase(node.get_instance_id())


func arm(node: Node) -> void:
	var id: int = node.get_instance_id()
	if not _armed.has(id):
		_armed[id] = {"node": weakref(node), "replay": true, "restored_at": -1000000}
	var callback: Callable = _on_finished.bind(id)
	if not node.is_connected("finished", callback):
		node.connect("finished", callback)


func _on_finished(id: int) -> void:
	if not _armed.has(id):
		return
	var entry: Dictionary = _armed[id]
	var restored_at: int = entry["restored_at"]
	if Time.get_ticks_msec() - restored_at < INSTANT_MSEC:
		entry["replay"] = false
	if entry["replay"] == true:
		_restore.call_deferred(id)


func _restore(id: int) -> void:
	var node: Node = _node_of(id)
	if node == null:
		_armed.erase(id)
		return
	var entry: Dictionary = _armed[id]
	if node.get("one_shot") == true and node.get("emitting") != true and node.is_inside_tree():
		entry["restored_at"] = Time.get_ticks_msec()
		node.set("emitting", true)


## Called before the editor saves scenes.
func before_save() -> void:
	for id: int in _armed.keys():
		var node: Node = _node_of(id)
		if node == null:
			_armed.erase(id)
			continue
		# Only systems of scenes open in the tree (the edited scene); a node of
		# another scene tab is outside the tree and cannot be switched on.
		if node.get("one_shot") == true and node.get("emitting") != true and node.is_inside_tree():
			var entry: Dictionary = _armed[id]
			entry["restored_at"] = Time.get_ticks_msec()
			node.set("emitting", true)
