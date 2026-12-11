extends MeshInstance3D
## A visual with a script, used to check what stays on a visual that
## setup_physics_body wraps in a body.

@export var buddy: NodePath

var ticks: int = 0


func _on_tick() -> void:
	ticks += 1
