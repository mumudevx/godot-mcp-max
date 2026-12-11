extends Node
## Script variables of many types for the property tools.

enum Mode { IDLE, PATROL, CHASE }

@export var flag: bool = true
@export var count: int = 7
@export var speed: float = 2.5
@export var label: String = "hello"
@export var tag: StringName = &"fixture"
@export var target_path: NodePath = NodePath("../Mover")
@export var offset: Vector2 = Vector2(1, 2)
@export var cell: Vector2i = Vector2i(3, 4)
@export var point: Vector3 = Vector3(1, 2, 3)
@export var tint: Color = Color(1, 0, 0, 1)
@export var area: Rect2 = Rect2(0, 0, 10, 20)
@export var xform: Transform2D = Transform2D.IDENTITY
@export var numbers: Array[int] = [1, 2, 3]
@export var settings: Dictionary = {"level": 1}
@export var points: PackedVector2Array = PackedVector2Array([Vector2(0, 0), Vector2(1, 1)])
@export var mode: Mode = Mode.IDLE
@export_flags("Fire", "Water", "Earth") var elements: int = 0
@export var res: Resource = null
@export var box: AABB = AABB(Vector3.ZERO, Vector3.ONE)
@export_custom(PROPERTY_HINT_NONE, "", PROPERTY_USAGE_DEFAULT | PROPERTY_USAGE_READ_ONLY) var locked: int = 1
var secret_counter: int = 11
