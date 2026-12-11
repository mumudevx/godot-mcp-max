extends Node2D
## Moved by the move_* actions (get_vector, in _physics_process) and by the
## raw arrow keys (is_key_pressed, in _process). Counts jumps seen by
## is_action_just_pressed in both steps.

signal jumped
signal hit(damage: int, source: String)

const SPEED: float = 200.0

var jumps_process: int = 0
var jumps_physics: int = 0
var raw_moves: int = 0


func _process(delta: float) -> void:
	if Input.is_key_pressed(KEY_RIGHT):
		position.x += SPEED * delta
		raw_moves += 1
	if Input.is_action_just_pressed("jump"):
		jumps_process += 1


func _physics_process(delta: float) -> void:
	position += Input.get_vector("move_left", "move_right", "move_up", "move_down") * SPEED * delta
	if Input.is_action_just_pressed("jump"):
		jumps_physics += 1
		jumped.emit()
		hit.emit(jumps_physics, "jump")
