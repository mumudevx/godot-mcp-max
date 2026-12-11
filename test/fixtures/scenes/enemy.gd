extends Node2D
## Fixture enemy with exported variables of several kinds.

enum Kind { GRUNT, ARCHER, BRUTE }

@export var health: int = 10
@export var kind: Kind = Kind.GRUNT
@export_category("Combat")
@export_range(0.0, 5.0, 0.5) var attack_speed: float = 1.5
@export_group("Looks", "look_")
@export var look_tint: Color = Color(1, 1, 1, 1)
@export var look_texture: Texture2D
@export_subgroup("Extra")
@export var look_scale: float = 1.0

var hidden_counter: int = 0
