extends Node
## Reports how the game bridge autoload behaves in a game started without
## the editor's debugger, then quits.


func _ready() -> void:
	var bridge: Node = get_node_or_null("/root/GodotMcpMaxBridge")
	var report: Dictionary = {
		"debugger_active": EngineDebugger.is_active(),
		"bridge_exists": bridge != null,
		"bridge_children": bridge.get_child_count() if bridge != null else -1,
		"bridge_processing": bridge.is_processing() if bridge != null else false,
		"bridge_physics_processing": bridge.is_physics_processing() if bridge != null else false,
		"capture_registered": EngineDebugger.has_capture("mcp_max"),
		"commands_loaded": ResourceLoader.has_cached("res://addons/godot_mcp_max/runtime/game_commands.gd"),
	}
	print("BRIDGE_REPORT " + JSON.stringify(report))
	get_tree().quit()
