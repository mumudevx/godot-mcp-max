extends Node
## Fixture script that reports an error and ends the game within the first
## second. It waits a moment before quitting: an error sent in the last frames
## before quit() can be lost on its way to the editor (seen on Godot 4.7.2).


func _ready() -> void:
	push_error("fixture game quits early")
	await get_tree().create_timer(0.4).timeout
	get_tree().quit(3)
