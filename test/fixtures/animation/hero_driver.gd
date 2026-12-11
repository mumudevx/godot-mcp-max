extends Node
## Drives the hero's AnimationTree from input: holding move_right sets the
## moving condition, releasing it sets stopped, and jump sets jumping for one
## frame. The tree itself is built by the animation tools in the tests.

@export var tree_path: NodePath = ^"../AnimationTree"


func _physics_process(_delta: float) -> void:
	var tree: AnimationTree = get_node_or_null(tree_path) as AnimationTree
	if tree == null:
		return
	var moving: bool = Input.is_action_pressed("move_right")
	tree.set("parameters/conditions/moving", moving)
	tree.set("parameters/conditions/stopped", not moving)
	tree.set("parameters/conditions/jumping", Input.is_action_just_pressed("jump"))
