extends CharacterBody2D
## Falls with gravity and stops on whatever it lands on.

const GRAVITY: float = 980.0


func _physics_process(delta: float) -> void:
	velocity.y += GRAVITY * delta
	move_and_slide()
