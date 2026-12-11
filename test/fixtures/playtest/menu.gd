extends Control
## The start menu: Start Game opens the 2D level, Enter 3D World the 3D one.

var starts: int = 0


func _ready() -> void:
	$StartButton.pressed.connect(_on_start)
	$WorldButton.pressed.connect(_on_world)


func _on_start() -> void:
	starts += 1
	get_tree().change_scene_to_file.call_deferred("res://playtest_fixture/level.tscn")


func _on_world() -> void:
	get_tree().change_scene_to_file.call_deferred("res://playtest_fixture/world3d.tscn")
