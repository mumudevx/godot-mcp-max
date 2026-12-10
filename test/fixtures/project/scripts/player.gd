extends Node2D
## Player script used by the fixture's search tests.

const MAX_HEALTH: int = 100

var health: int = MAX_HEALTH


func take_damage(amount: int) -> void:
	health -= amount
	if health <= 0:
		queue_free()
