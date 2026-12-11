extends Node
## Signals of every arity, emitted on demand, and a counter that changes
## every physics frame, for watch_signals and monitor_properties.

signal zero
signal one(value: int)
signal two(name: String, position: Vector2)
signal five(a: int, b: float, c: String, d: Vector3, e: Dictionary)

var counter: int = 0
var label: String = "start"
## Setting this to n emits every signal n times, one round per frame.
var emit_rounds: int = 0:
	set(value):
		emit_rounds = value
		_emit_rounds.call_deferred(value)
## Setting this to true frees the node on the next frame.
var vanish: bool = false:
	set(value):
		vanish = value
		if value:
			queue_free.call_deferred()


func _physics_process(_delta: float) -> void:
	counter += 1


func _emit_rounds(rounds: int) -> void:
	for i: int in rounds:
		zero.emit()
		one.emit(i)
		two.emit("round", Vector2(i, -i))
		five.emit(i, 0.5, "five", Vector3(1, 2, 3), {"i": i})
		label = "round %d" % i
		await get_tree().process_frame
