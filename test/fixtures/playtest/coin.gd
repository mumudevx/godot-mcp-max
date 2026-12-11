extends Area2D
## A pickup: the player touching it adds its value to the level's score.

@export var value: int = 10


func _ready() -> void:
	body_entered.connect(_on_body_entered)


func _on_body_entered(body: Node2D) -> void:
	if body.name == "Player":
		get_tree().current_scene.call("add_score", value)
		queue_free()
