extends Node
## Records the states an AnimationTree's root state machine goes through, so
## the animation tests can read them in the running game.

@export var tree_path: NodePath = ^"../Tree"

## State names in the order they were current (one entry per change).
var visited: Array[String] = []


func _physics_process(_delta: float) -> void:
	var tree: AnimationTree = get_node_or_null(tree_path) as AnimationTree
	if tree == null:
		return
	var playback: AnimationNodeStateMachinePlayback = tree.get("parameters/playback") as AnimationNodeStateMachinePlayback
	if playback == null:
		return
	var current: String = str(playback.get_current_node())
	if visited.is_empty() or visited[visited.size() - 1] != current:
		visited.append(current)


func current_state() -> String:
	return visited[visited.size() - 1] if not visited.is_empty() else ""
