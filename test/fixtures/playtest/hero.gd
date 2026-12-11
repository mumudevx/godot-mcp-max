extends CharacterBody3D
## A 3D character: move_* actions on the world axes (move_up is -Z, which is
## forward for the fixture's camera), with gravity.

const SPEED: float = 5.0
const GRAVITY: float = 20.0


func _physics_process(delta: float) -> void:
	var input: Vector2 = Input.get_vector("move_left", "move_right", "move_up", "move_down")
	velocity.x = input.x * SPEED
	velocity.z = input.y * SPEED
	if not is_on_floor():
		velocity.y -= GRAVITY * delta
	else:
		velocity.y = 0.0
	move_and_slide()
