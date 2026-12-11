extends Node2D
## Fixture game for the runtime tools: spawns a node later, can stop at a
## script error or a breakpoint on demand, and registers a custom monitor.

## Milliseconds after start when LateNode is added (0 or less: never).
@export var spawn_after_ms: int = 1500
var spawned_count: int = 0
var crowd_size: int = 0:
	set(value):
		crowd_size = value
		_build_crowd(value)
## Setting this to true makes the game hit a script error on the next frame.
var explode: bool = false:
	set(value):
		explode = value
		if value:
			_explode.call_deferred()
## Setting this to true makes the game stop at a breakpoint on the next frame.
var pause_here: bool = false:
	set(value):
		pause_here = value
		if value:
			_pause.call_deferred()
## Setting this to a number of milliseconds makes the game quit after that.
var quit_after_ms: int = 0:
	set(value):
		quit_after_ms = value
		if value > 0:
			get_tree().create_timer(value / 1000.0).timeout.connect(get_tree().quit)
var ticks: int = 0


func _ready() -> void:
	Performance.add_custom_monitor("fixture/spawned", func() -> int: return spawned_count)
	if spawn_after_ms > 0:
		get_tree().create_timer(spawn_after_ms / 1000.0).timeout.connect(_spawn_late)


func _process(_delta: float) -> void:
	ticks += 1


func _spawn_late() -> void:
	var late: Node2D = Node2D.new()
	late.name = "LateNode"
	late.add_to_group("late")
	add_child(late)
	spawned_count += 1


func _build_crowd(count: int) -> void:
	var holder: Node = get_node_or_null("Crowd")
	if holder != null:
		holder.free()
	holder = Node.new()
	holder.name = "Crowd"
	add_child(holder)
	for i: int in count:
		var item: Node2D = Node2D.new()
		item.name = "Item%d" % i
		holder.add_child(item)


func _explode() -> void:
	var values: Array = []
	var index: int = 3
	print("fixture: about to fail")
	print(values[index])


func _pause() -> void:
	breakpoint
