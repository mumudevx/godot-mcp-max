extends Node2D
## The 2D level: keeps the score shown by the HUD, opens the pause popup on
## the pause action, and fails on purpose in explode().

var score: int = 0


func _ready() -> void:
	$HUD/PausePopup/Box/ResumeButton.pressed.connect(_on_resume)


func add_score(amount: int) -> void:
	score += amount
	$HUD/ScoreLabel.text = "Score: %d" % score


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("pause"):
		$HUD/PausePopup.popup(Rect2i(400, 200, 300, 140))


func _on_resume() -> void:
	$HUD/PausePopup.hide()


func explode() -> int:
	var values: Array = [1, 2, 3]
	return values[3]
