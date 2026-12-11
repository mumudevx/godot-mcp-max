extends Node
## Receives method track calls in the animation tests.

var calls: Array = []


func ping(value: Variant) -> void:
	calls.append(value)


func reset_calls() -> void:
	calls.clear()
