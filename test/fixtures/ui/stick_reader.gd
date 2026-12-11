extends Label
## Shows what the joystick presses: the ui_* vector (no extra dead zone) and
## the right and up strengths.

var vector: Vector2 = Vector2.ZERO
var right: float = 0.0
var up: float = 0.0


func _process(_delta: float) -> void:
	vector = Input.get_vector("ui_left", "ui_right", "ui_up", "ui_down", 0.0)
	right = Input.get_action_strength("ui_right")
	up = Input.get_action_strength("ui_up")
	text = "%.2f %.2f" % [vector.x, vector.y]
