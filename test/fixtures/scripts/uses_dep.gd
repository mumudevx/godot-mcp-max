extends Node
## Fixture script that preloads a neighbour by a relative path.

const Dep := preload("dep.gd")


func value() -> int:
	return Dep.VALUE
