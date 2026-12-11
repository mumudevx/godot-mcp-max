extends Node
## Fixture script that hits a runtime error as soon as the game starts.


func _ready() -> void:
	var empty: Dictionary = {}
	var missing: Object = empty.get("missing")
	missing.call("fixture_startup_error")
