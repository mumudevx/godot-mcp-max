extends Node2D
## Windowed pixel-test game: a green background and a red square that moves
## right by SPEED pixels per drawn frame, so frames taken at different times
## differ in a known way.

const SPEED: float = 4.0

@onready var _square: ColorRect = $Square


func _process(_delta: float) -> void:
	_square.position.x = fmod(float(Engine.get_process_frames()) * SPEED, 800.0)
