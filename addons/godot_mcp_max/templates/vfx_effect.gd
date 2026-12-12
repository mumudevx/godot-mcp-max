extends Node
## Plays a visual effect made of particle systems, lights, meshes and an
## AnimationPlayer (for lights, sizes and shader values over the effect's
## life), all children of this node.
##
## A one-shot effect (an explosion, a hit) starts its particle systems and
## its "play" animation in play(), emits finished when duration seconds have
## passed, and frees itself then when auto_free is on. A looping effect (a
## campfire, rain) starts in play() and runs until stop(). With autoplay the
## effect plays as soon as it enters the scene tree, so spawning one is:
##
##     var effect := preload("res://vfx/explosion.tscn").instantiate()
##     add_child(effect)
##     effect.global_position = where
##
## In the saved scene the one-shot particle systems are off and the lights
## are dark, so the effect is still in the editor and in a scene that holds
## it until play() runs.
##
## Written by the create_vfx tool of godot-mcp-max; it is part of your
## project now, change it as you like.

## Emitted when a one-shot effect has finished playing.
signal finished

## Plays once and finishes (true), or loops until stop() (false).
@export var one_shot: bool = true
## Plays when the node enters the scene tree.
@export var autoplay: bool = true
## Frees the effect after a one-shot play has finished.
@export var auto_free: bool = true
## Seconds from play() until the effect has finished; 0 works it out from
## the particle systems and the animation.
@export var duration: float = 0.0
## The animation of the AnimationPlayer child that play() starts.
@export var animation: StringName = &"play"

var _play_count: int = 0
var _playing: bool = false


func _ready() -> void:
	if autoplay:
		play()


## Starts the effect from the beginning (also while it plays).
func play() -> void:
	_play_count += 1
	_playing = true
	for emitter: Node in _emitters():
		emitter.call("restart")
	var player: AnimationPlayer = _player()
	if player != null and player.has_animation(animation):
		player.stop()
		player.play(animation)
	if one_shot:
		var count: int = _play_count
		get_tree().create_timer(total_duration(), false).timeout.connect(_on_done.bind(count))


## Stops the effect: emitters stop emitting (particles in the air finish
## their life) and the animation goes back to its rest values.
func stop() -> void:
	_play_count += 1
	_playing = false
	for emitter: Node in _emitters():
		emitter.set("emitting", false)
	var player: AnimationPlayer = _player()
	if player != null:
		player.stop()
		if player.has_animation(&"RESET"):
			player.play(&"RESET")
			player.seek(0.0, true)
			player.stop()


func is_playing() -> bool:
	return _playing


## Seconds a one-shot play lasts: duration, or the longest of the emitters'
## spawn time plus lifetime and the animation's length.
func total_duration() -> float:
	if duration > 0.0:
		return duration
	var longest: float = 0.0
	for emitter: Node in _emitters():
		var lifetime: float = emitter.get("lifetime")
		var explosiveness: float = emitter.get("explosiveness")
		var speed_scale: float = emitter.get("speed_scale")
		var speed: float = maxf(speed_scale, 0.001)
		longest = maxf(longest, (lifetime * (1.0 - explosiveness) + lifetime) / speed)
	var player: AnimationPlayer = _player()
	if player != null and player.has_animation(animation):
		longest = maxf(longest, player.get_animation(animation).length)
	return longest


func _on_done(count: int) -> void:
	if count != _play_count:
		return
	_playing = false
	finished.emit()
	if auto_free:
		queue_free()


## The particle systems of the effect (children at any depth).
func _emitters() -> Array[Node]:
	var out: Array[Node] = []
	for cls: String in ["GPUParticles3D", "GPUParticles2D", "CPUParticles3D", "CPUParticles2D"]:
		out.append_array(find_children("*", cls, true, false))
	return out


func _player() -> AnimationPlayer:
	for child: Node in get_children():
		if child is AnimationPlayer:
			var player: AnimationPlayer = child
			return player
	return null
