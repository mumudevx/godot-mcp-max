extends PhysicsBody3D
## A body script that fits both StaticBody3D and RigidBody3D, so converting
## the body keeps it. Counts the timeouts of the Timer connected to it.

var ticks: int = 0


func _on_timer_timeout() -> void:
	ticks += 1
