extends Node
## Fixture game script: prints, warns, raises an error and a script error,
## then quits, for the game output tests.


func _ready() -> void:
	print("fixture game says hello")
	push_warning("fixture game warning")
	push_error("fixture game error")
	_fail()
	get_tree().quit()


func _fail() -> void:
	var items: Array[int] = []
	print(items[3])
