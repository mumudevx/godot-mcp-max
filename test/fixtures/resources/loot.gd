class_name FixtureLoot
extends Resource
## Fixture resource class with exported variables of many types.

enum Rarity { COMMON, RARE, EPIC }

@export var title: String = "Coin"
@export var count: int = 1
@export var weight: float = 0.5
@export var stackable: bool = true
@export var rarity: Rarity = Rarity.COMMON
@export var tint: Color = Color.WHITE
@export var offset: Vector2 = Vector2.ZERO
@export var spawn: Vector3 = Vector3.ZERO
@export var cell: Vector2i = Vector2i.ZERO
@export var bounds: Rect2 = Rect2()
@export var tags: PackedStringArray = PackedStringArray()
@export var levels: Array[int] = []
@export var extra: Dictionary = {}
@export var icon: Texture2D
@export var material: Material
@export var target: NodePath
@export_range(0, 100) var chance: int = 50
@export_flags("Fire", "Water", "Earth") var elements: int = 0
@export_file("*.tscn") var scene_file: String = ""
@export_multiline var notes: String = ""
