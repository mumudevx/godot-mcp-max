class_name ScriptFixtureHelper
extends Node
## Fixture script class with every kind of member, for list_scripts and
## get_class_reference.

signal fired(power: int, target: Node)

enum Mode { IDLE, RUNNING = 4 }

const LIMIT: int = 10

@export var power: int = 3
var mode: Mode = Mode.IDLE


class Inner:
	var depth: int = 1


func fire(target: Node, times: int = 2) -> bool:
	fired.emit(power * times, target)
	return true


static func make() -> ScriptFixtureHelper:
	return ScriptFixtureHelper.new()
