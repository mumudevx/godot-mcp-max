@tool
extends RefCounted
## Puts particle systems and AnimationPlayers at a known time, for
## capture_time_sequence. Used by the editor and by the game bridge, so it
## uses no editor classes.
##
## Particles (GPU and CPU, 3D and 2D; verified on Godot 4.7.2 in a windowed
## editor): restart(true) keeps the random seed, speed_scale 0 stops the
## system from advancing with the frames, and request_particles_process(t)
## simulates t seconds in the next drawn frame, so the frame shows the
## system t seconds after it started (a burst at 0.6 s has spread 0.6 s
## worth). An AnimationPlayer is put at a time with seek(t, true), which
## applies its tracks at once.
##
## Both change the edited scene while they act (emitting and speed_scale of
## particles; every property an animation track sets), so the editor takes
## a snapshot of those values first and puts them back after the capture
## (snapshot() and restore()): the scene's stored values, its unsaved state
## and its undo history are then as they were. A running particle preview is
## restarted, since its simulation time cannot be put back.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")

const PARTICLE_CLASSES: PackedStringArray = ["GPUParticles3D", "CPUParticles3D", "GPUParticles2D", "CPUParticles2D"]
## Particle node properties a time capture changes.
const PARTICLE_PROPERTIES: PackedStringArray = ["emitting", "speed_scale"]
## AnimationPlayer properties a time capture changes.
const PLAYER_PROPERTIES: PackedStringArray = ["assigned_animation", "active"]
const RESET_ANIMATION: String = "RESET"


static func is_particles(node: Node) -> bool:
	for name: String in PARTICLE_CLASSES:
		if node.is_class(name):
			return true
	return false


## The particle systems and AnimationPlayers at and below node, in tree
## order (node itself first when it is one).
static func collect(node: Node) -> Array[Node]:
	var out: Array[Node] = []
	var stack: Array[Node] = [node]
	while not stack.is_empty():
		var current: Node = stack.pop_front()
		if is_particles(current) or current is AnimationPlayer:
			out.append(current)
		var children: Array[Node] = current.get_children()
		for i: int in range(children.size() - 1, -1, -1):
			stack.push_front(children[i])
	return out


## The animation a player shows: requested (must exist), else its assigned
## or autoplay animation, else its first animation other than RESET.
## Returns the name or an error.
static func animation_for(player: AnimationPlayer, requested: String, label: String) -> Variant:
	var names: PackedStringArray = player.get_animation_list()
	if not requested.is_empty():
		if player.has_animation(requested):
			return requested
		return Errors.not_found(
			"%s has no animation %s." % [label, requested],
			"Its animations: %s." % ", ".join(names),
			{"animations": Array(names)}
		)
	for candidate: String in [str(player.assigned_animation), str(player.autoplay)]:
		if not candidate.is_empty() and player.has_animation(candidate):
			return candidate
	for name: String in names:
		if name != RESET_ANIMATION:
			return name
	return Errors.invalid_params("%s has no animation to play." % label, "Add one with create_animation, or leave it out of target.")


## The longest time of the targets: particle lifetime plus preprocess, or
## the animation's length. Used for duration defaults.
static func natural_length(node: Node, animation: String) -> float:
	if is_particles(node):
		return Params.num(node.get("lifetime"))
	if node is AnimationPlayer and not animation.is_empty():
		var player: AnimationPlayer = node
		return player.get_animation(animation).length
	return 0.0


## An estimate of the particles alive t seconds after a system starts:
## particle i is emitted at i / amount * lifetime * (1 - explosiveness)
## (the engine spreads emissions over the lifetime) and lives lifetime
## seconds; a looping system emits each particle again when it dies. The
## engine does not report live particle counts, so this ignores
## lifetime_randomness, collisions and sub-emitters.
static func estimate_alive(node: Node, t: float) -> int:
	var amount: int = Params.whole(node.get("amount"))
	var ratio: Variant = node.get("amount_ratio")
	if ratio is float:
		amount = roundi(amount * clampf(Params.num(ratio), 0.0, 1.0))
	var lifetime: float = maxf(Params.num(node.get("lifetime")), 0.0001)
	var explosiveness: float = clampf(Params.num(node.get("explosiveness")), 0.0, 1.0)
	var one_shot: bool = node.get("one_shot") == true
	var time: float = t + maxf(Params.num(node.get("preprocess")), 0.0)
	var alive: int = 0
	for i: int in amount:
		var emitted_at: float = float(i) / float(maxi(amount, 1)) * lifetime * (1.0 - explosiveness)
		if time < emitted_at:
			continue
		if one_shot and time >= emitted_at + lifetime:
			continue
		alive += 1
	return alive


## The stored values a time capture changes on targets: [[object, {property:
## value}]], plus the values every animation track of the given animations
## writes ({player: animation}).
static func snapshot(targets: Array[Node], animations: Dictionary) -> Array:
	var out: Array = []
	for node: Node in targets:
		var values: Dictionary = {}
		var names: PackedStringArray = PARTICLE_PROPERTIES if is_particles(node) else PLAYER_PROPERTIES
		for name: String in names:
			values[name] = node.get(name)
		if node is AnimationPlayer:
			var player: AnimationPlayer = node
			values["$position"] = player.current_animation_position if not str(player.assigned_animation).is_empty() else 0.0
			values["$playing"] = player.is_playing()
		out.append([node, values])
		if node is AnimationPlayer and animations.has(node):
			var animated: AnimationPlayer = node
			out.append_array(_track_snapshot(animated, str(animations[node])))
	return out


## [[object, {property path: value}]] for the tracks of animation.
static func _track_snapshot(player: AnimationPlayer, animation_name: String) -> Array:
	var out: Array = []
	var animation: Animation = player.get_animation(animation_name)
	var base: Node = player.get_node_or_null(player.root_node)
	if animation == null or base == null:
		return out
	for track: int in animation.get_track_count():
		var path: NodePath = animation.track_get_path(track)
		var target: Node = base.get_node_or_null(NodePath(str(path.get_concatenated_names())))
		if target == null:
			continue
		var values: Dictionary = {}
		match animation.track_get_type(track):
			Animation.TYPE_VALUE, Animation.TYPE_BEZIER:
				var property: String = str(path.get_concatenated_subnames())
				if not property.is_empty():
					values[property] = target.get_indexed(NodePath(property))
			Animation.TYPE_POSITION_3D, Animation.TYPE_ROTATION_3D, Animation.TYPE_SCALE_3D:
				if target is Node3D:
					values["transform"] = (target as Node3D).transform
			Animation.TYPE_BLEND_SHAPE:
				if target is MeshInstance3D:
					var blend: String = "blend_shapes/%s" % str(path.get_concatenated_subnames())
					values[blend] = target.get_indexed(NodePath(blend))
		if not values.is_empty():
			out.append([target, values])
	return out


## Puts the snapshot's values back, then restarts particle systems that
## were emitting and players that were playing.
static func restore(state: Array) -> void:
	for i: int in range(state.size() - 1, -1, -1):
		var entry: Array = state[i]
		var object: Object = entry[0]
		if not is_instance_valid(object):
			continue
		var values: Dictionary = entry[1]
		if object is AnimationPlayer and values.has("$position"):
			var player: AnimationPlayer = object
			player.active = values["active"] == true
			var assigned: String = str(values["assigned_animation"])
			if not assigned.is_empty() and player.has_animation(assigned):
				player.assigned_animation = assigned
				player.seek(Params.num(values["$position"]), false)
				if values["$playing"] == true:
					player.play(assigned)
			continue
		for key: Variant in values:
			var name: String = str(key)
			if name.contains("/") or name.contains(":"):
				object.set_indexed(NodePath(name), values[key])
			else:
				object.set(name, values[key])
		if object is Node and is_particles(object as Node) and values.get("emitting") == true:
			object.call("restart")


## Puts every target at time t: particles restarted with their seed kept,
## held still and simulated t seconds in the next drawn frame; players at t
## of their animation.
static func seek_all(targets: Array[Node], animations: Dictionary, t: float) -> void:
	for node: Node in targets:
		if is_particles(node):
			node.set("speed_scale", 0.0)
			node.set("emitting", true)
			node.call("restart", true)
			if t > 0.0 and node.has_method("request_particles_process"):
				node.call("request_particles_process", t)
		elif node is AnimationPlayer and animations.has(node):
			var player: AnimationPlayer = node
			player.active = true
			player.assigned_animation = str(animations[node])
			player.seek(t, true)
