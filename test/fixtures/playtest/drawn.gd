extends Control
## Draws its text itself, which the UI walk cannot find.


func _draw() -> void:
	draw_string(get_theme_default_font(), Vector2(0, 20), "Drawn Text")
