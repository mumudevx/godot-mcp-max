extends Node2D
## Moves right at speed pixels per second.

@export var speed: float = 60.0


func _process(delta: float) -> void:
	position.x += speed * delta
