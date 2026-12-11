@tool
extends RefCounted
## The changes of one animation tool call, recorded as one undo step.
##
## A call first checks everything and builds its changes on work copies and
## new objects; nothing in the scene changes until commit(). The step lands
## in the history of the scene (context: the scene root), or, in file mode
## (begin_file()), in the editor's global history with the file saved after
## the do and after the undo operations, as edit_resource does for resource
## files. One call never mixes the two.
##
## UndoRedo runs the undo operations in the order they were added, so the
## helpers below add them in reverse order of their do operations where
## that matters (put_undo_first()).

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const SceneAccess := preload("res://addons/godot_mcp_max/core/scene_access.gd")
const Undo := preload("res://addons/godot_mcp_max/core/undo.gd")
const ResourceFiles := preload("res://addons/godot_mcp_max/core/resource_files.gd")
const AnimationData := preload("res://addons/godot_mcp_max/core/animation_data.gd")

var root: Node = null
var file: String = ""
var file_resource: Resource = null
## [object, method, args] in order.
var _do: Array = []
## [object, method, args]; run in reverse order of addition by commit().
var _undo: Array = []
## [object, method, args]; run after every other undo operation, in order.
var _undo_last: Array = []
var _do_references: Array[Object] = []
var _undo_references: Array[Object] = []
var _restorer: AnimationData.Restorer = AnimationData.Restorer.new()


func _init(p_root: Node) -> void:
	root = p_root


## Switches to file mode: the step edits resources saved in file and saves
## save_target there.
func begin_file(p_file: String, save_target: Resource) -> void:
	file = p_file
	file_resource = save_target


## Records a pair of operations; the undo operation runs before the undo
## operations of earlier pairs.
func pair(do_object: Object, do_method: String, do_args: Array, undo_object: Object, undo_method: String, undo_args: Array) -> void:
	_do.append([do_object, do_method, do_args])
	_undo.append([undo_object, undo_method, undo_args])


func do_only(object: Object, method: String, args: Array) -> void:
	_do.append([object, method, args])


func undo_only(object: Object, method: String, args: Array) -> void:
	_undo.append([object, method, args])


## Records an undo operation that runs after all the others, in the order
## these calls are made (to restore an order the other operations lose).
func undo_finally(object: Object, method: String, args: Array) -> void:
	_undo_last.append([object, method, args])


## Records setting a property (old value for the undo).
func property(object: Object, name: String, value: Variant, old: Variant) -> void:
	pair(object, "set", [name, value], object, "set", [name, old])


## Records changing an animation to the content of work.
func animation_content(animation: Animation, work: Animation) -> void:
	pair(_restorer, "restore", [animation, AnimationData.state(work)], _restorer, "restore", [animation, AnimationData.state(animation)])


func keep_on_do(object: Object) -> void:
	_do_references.append(object)


func keep_on_undo(object: Object) -> void:
	_undo_references.append(object)


## Records adding a node (and the nodes under it) to the scene.
func add_node(parent: Node, node: Node) -> void:
	_do.append([parent, "add_child", [node, true]])
	var made: Array[Node] = []
	_collect(node, made)
	for made_node: Node in made:
		_do.append([made_node, "set_owner", [root]])
	_undo.append([parent, "remove_child", [node]])
	_do_references.append(node)


static func _collect(node: Node, out: Array[Node]) -> void:
	out.append(node)
	for child: Node in node.get_children():
		_collect(child, out)


func is_empty() -> bool:
	return _do.is_empty()


## Records the step and runs it. Returns the edit fields: {"scene",
## "unsaved", "undo_action"} or in file mode {"resource", "saved",
## "undo_action"}; an error when the file could not be saved.
func commit(action: String) -> Variant:
	if _do.is_empty():
		if not file.is_empty():
			return {"resource": file, "saved": false, "undo_action": null}
		return {"scene": SceneAccess.path_or_null(root), "unsaved": SceneAccess.is_unsaved(root), "undo_action": null}
	var manager: EditorUndoRedoManager = EditorInterface.get_editor_undo_redo()
	var saver: ResourceFiles.Saver = null
	if not file.is_empty():
		saver = ResourceFiles.Saver.new()
		manager.create_action(action, UndoRedo.MERGE_DISABLE, file_resource)
	else:
		manager.create_action(action, UndoRedo.MERGE_DISABLE, root)
	for operation: Array in _do:
		var do_args: Array = operation[2]
		manager.add_do_method.callv([operation[0], operation[1]] + do_args)
	for i: int in range(_undo.size() - 1, -1, -1):
		var operation: Array = _undo[i]
		var undo_args: Array = operation[2]
		manager.add_undo_method.callv([operation[0], operation[1]] + undo_args)
	for operation: Array in _undo_last:
		var last_args: Array = operation[2]
		manager.add_undo_method.callv([operation[0], operation[1]] + last_args)
	# Reference-counted objects stay alive through the method arguments; only
	# nodes need the history to hold (and finally free) them. A reference to
	# a new resource would also pick the scene's history in file mode.
	for object: Object in _do_references:
		if not object is RefCounted:
			manager.add_do_reference(object)
	for object: Object in _undo_references:
		if not object is RefCounted:
			manager.add_undo_reference(object)
	if saver != null:
		manager.add_do_method(saver, "save", file_resource, file)
		manager.add_undo_method(saver, "save", file_resource, file)
	manager.commit_action(true)
	if saver != null:
		if saver.last_error != OK:
			return Errors.internal(
				"The change was made in the editor but %s could not be saved: %s." % [file, error_string(saver.last_error)],
				"Check that the file is writable; the change is on the undo history.",
				{"resource": file, "undo_action": action}
			)
		return {"resource": file, "saved": true, "undo_action": action}
	return {"scene": SceneAccess.path_or_null(root), "unsaved": true, "undo_action": action}
