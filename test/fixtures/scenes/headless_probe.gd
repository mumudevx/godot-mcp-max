extends Node
## Fixture script that records which display server the game runs with, in
## the file named by GODOT_MCP_MAX_GAME_REPORT, then keeps running.


func _ready() -> void:
	var report: String = OS.get_environment("GODOT_MCP_MAX_GAME_REPORT")
	if report.is_empty():
		return
	var file: FileAccess = FileAccess.open(report, FileAccess.WRITE)
	if file != null:
		file.store_string(DisplayServer.get_name())
		file.close()
