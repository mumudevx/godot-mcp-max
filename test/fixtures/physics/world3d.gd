extends Node3D
## Records that Box emitted ready (an outgoing connection of Box).

var box_ready: bool = false


func _on_box_ready() -> void:
	box_ready = true
