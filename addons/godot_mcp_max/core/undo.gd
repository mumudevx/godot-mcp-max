@tool
extends RefCounted
## One undo step per tool call, in the history of the scene it edits.
##
## Every scene edit goes through EditorUndoRedoManager, so it appears in the
## editor's history, Ctrl+Z undoes it, and the scene is marked unsaved exactly
## as if the change had been made by hand. Usage:
##
##     var step: Undo.Step = Undo.begin("Add Enemy", root)
##     step.manager.add_do_method(parent, "add_child", node, true)
##     ...
##     var fields: Dictionary = step.commit()
##
## The action is created with the scene root as its context, so it always
## lands in that scene's history, whatever objects the operations touch.

const SceneAccess := preload("res://addons/godot_mcp_max/core/scene_access.gd")


class Step:
	extends RefCounted

	var manager: EditorUndoRedoManager
	var root: Node
	var action_name: String
	var _committed: bool = false

	func _init(p_action_name: String, p_root: Node) -> void:
		action_name = p_action_name
		root = p_root
		manager = EditorInterface.get_editor_undo_redo()
		manager.create_action(action_name, UndoRedo.MERGE_DISABLE, root)

	## Runs the do operations and records the step. Returns the fields every
	## editing tool adds to its result: {"scene", "unsaved", "undo_action"}.
	func commit() -> Dictionary:
		if not _committed:
			_committed = true
			manager.commit_action(true)
		return {
			"scene": SceneAccess.path_or_null(root),
			"unsaved": true,
			"undo_action": action_name,
		}


static func begin(action_name: String, root: Node) -> Step:
	return Step.new(action_name, root)


## The UndoRedo that holds the history of the scene of root.
static func history(root: Node) -> UndoRedo:
	var manager: EditorUndoRedoManager = EditorInterface.get_editor_undo_redo()
	return manager.get_history_undo_redo(manager.get_object_history_id(root))


## {"history_count", "current_action", "current_index"} of a scene's history.
static func describe(root: Node) -> Dictionary:
	var undo_redo: UndoRedo = history(root)
	return {
		"history_count": undo_redo.get_history_count(),
		"current_action": undo_redo.get_current_action_name(),
		"current_index": undo_redo.get_current_action(),
		"has_undo": undo_redo.has_undo(),
		"has_redo": undo_redo.has_redo(),
	}


## Undoes one step of the scene's history. Returns {"done", "action"} where
## action is the name of the step that was undone.
static func undo(root: Node) -> Dictionary:
	var undo_redo: UndoRedo = history(root)
	var name: String = undo_redo.get_current_action_name()
	var done: bool = undo_redo.undo()
	return {"done": done, "action": name if done else ""}


## Redoes one step of the scene's history. Returns {"done", "action"}.
static func redo(root: Node) -> Dictionary:
	var undo_redo: UndoRedo = history(root)
	var done: bool = undo_redo.redo()
	return {"done": done, "action": undo_redo.get_current_action_name() if done else ""}
