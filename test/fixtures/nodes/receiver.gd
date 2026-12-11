extends Node
## Fixture script for the node tests: methods for signal connections, an
## own signal, exported NodePath variables that point at other nodes, and
## exports of several kinds.

signal fired(amount: int)

enum Mode { IDLE, PATROL, CHASE }

@export var speed: float = 2.5
@export var target_path: NodePath
@export var targets: Array[NodePath] = []
@export var mode: Mode = Mode.IDLE
@export_flags("Fire", "Water", "Earth") var elements: int = 0
@export var settings: Dictionary = {}
@export var stats: FixtureStats

var internal_counter: int = 0


func _on_timeout() -> void:
	pass


func _on_fired(_amount: int) -> void:
	pass


func _on_pressed(_extra: String) -> void:
	pass


func _on_toggled(_on: bool, _first: String, _second: int) -> void:
	pass
