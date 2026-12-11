@tool
extends Node
## Fixture tool script: records in the file named by GODOT_MCP_MAX_TOOL_REPORT
## whenever an instance of it is created, so tests can tell that reading the
## scene did not instance it.

@export var power: int = 3


func _init() -> void:
	var report: String = OS.get_environment("GODOT_MCP_MAX_TOOL_REPORT")
	if report.is_empty():
		return
	var file: FileAccess = FileAccess.open(report, FileAccess.WRITE)
	if file != null:
		file.store_string("instanced")
		file.close()
