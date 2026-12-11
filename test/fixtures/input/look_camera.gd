extends Camera3D
## Mouse-look camera: turns by the relative motion of mouse events.

const SENSITIVITY: float = 0.005

var yaw: float = 0.0
var pitch: float = 0.0


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion:
		var motion: InputEventMouseMotion = event
		yaw -= motion.relative.x * SENSITIVITY
		pitch = clampf(pitch - motion.relative.y * SENSITIVITY, -1.4, 1.4)
		rotation = Vector3(pitch, yaw, 0.0)
