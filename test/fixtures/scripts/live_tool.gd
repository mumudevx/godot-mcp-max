@tool
extends Node
## Fixture tool script instanced by live.tscn, for the live reload tests.

@export var counter: int = 1


func answer() -> int:
	return 1
