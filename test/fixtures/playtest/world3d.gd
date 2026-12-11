extends Node3D
## Bakes the navigation mesh from the static colliders below Nav at start.

var baked: bool = false


func _ready() -> void:
	$Nav.bake_navigation_mesh(false)
	baked = true
