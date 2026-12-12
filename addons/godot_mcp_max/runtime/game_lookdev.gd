extends RefCounted
## capture_time_sequence with game: true, game side: restarts the particle
## systems and AnimationPlayers of a node (default the current scene) and
## captures the frames drawn when the given times have passed since then.
##
## Times run in real time from the restart, scaled by Engine.time_scale (as
## particles and animations are), so each frame reports the time it was
## actually drawn at (actual_time), which is at or a little after the time
## asked for. Frames go through GameCapture.grab(), so a headless game or a
## window that does not draw fails as get_game_screenshot does.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const EffectTime := preload("res://addons/godot_mcp_max/core/effect_time.gd")
const GameCapture := preload("res://addons/godot_mcp_max/runtime/game_capture.gd")

const MAX_TIMES: int = 36
const MAX_SECONDS: float = 60.0

var _capture: GameCapture = null
var _resolve: Callable


func _init(capture: GameCapture, resolve: Callable) -> void:
	_capture = capture
	_resolve = resolve


## Returns {"folder", "targets": [{"path", "kind", "animation"?}], "frames":
## [{"index", "time", "actual_time", "particles_alive"?, "path",
## "absolute_path", "width", "height"}]}.
func time_capture(params: Dictionary) -> Variant:
	var raw_times: Variant = params.get("times")
	if not raw_times is Array:
		return Errors.invalid_params("times must be an array of seconds.")
	var times: Array[float] = []
	for value: Variant in raw_times:
		if not (value is float or value is int) or Params.num(value) < 0.0 or Params.num(value) > MAX_SECONDS:
			return Errors.invalid_params("times must hold seconds from 0 to %d." % int(MAX_SECONDS))
		times.append(Params.num(value))
	if times.is_empty() or times.size() > MAX_TIMES:
		return Errors.invalid_params("times must hold 1 to %d values." % MAX_TIMES)
	times.sort()
	var max_size: Variant = Params.optional_int(params, "max_size", 512, 16, 4096)
	if max_size is Errors.McpError:
		return max_size
	var animation_param: Variant = Params.optional_string(params, "animation", "")
	if animation_param is Errors.McpError:
		return animation_param
	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	var node: Node = tree.current_scene
	var target_text: Variant = Params.optional_string(params, "target", "")
	if target_text is Errors.McpError:
		return target_text
	if not str(target_text).is_empty():
		var resolved: Variant = _resolve.call(str(target_text), "target")
		if resolved is Errors.McpError:
			return resolved
		node = resolved
	if node == null:
		return Errors.not_found("The game has no current scene.", "Pass target as an absolute path such as /root/Main/Effect.")
	var targets: Array[Node] = EffectTime.collect(node)
	if targets.is_empty():
		return Errors.invalid_params(
			"%s has no particle systems or AnimationPlayers." % str(node.get_path()),
			"Pass a target that holds the effect."
		)
	var animations: Dictionary = {}
	var described: Array = []
	for target: Node in targets:
		var entry: Dictionary = {"path": str(target.get_path()), "kind": target.get_class()}
		if target is AnimationPlayer:
			var picked: Variant = EffectTime.animation_for(target as AnimationPlayer, str(animation_param), str(target.get_path()))
			if picked is Errors.McpError:
				return picked
			animations[target] = picked
			entry["animation"] = picked
		described.append(entry)
	var folder: String = "%s/time_%d_%d" % [GameCapture.CAPTURE_DIR, int(Time.get_unix_time_from_system() * 1000.0), OS.get_process_id()]
	var made: Error = DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(folder))
	if made != OK:
		return Errors.internal("Could not create %s: %s." % [folder, error_string(made)])
	for target: Node in targets:
		if EffectTime.is_particles(target):
			target.set("emitting", true)
			target.call("restart")
		elif animations.has(target):
			var player: AnimationPlayer = target
			player.play(str(animations[target]))
			player.seek(0.0, true)
	var started: int = Time.get_ticks_usec()
	var frames: Array = []
	for i: int in times.size():
		while _elapsed(started) < times[i]:
			await tree.process_frame
		var grabbed: Variant = await _capture.grab(false)
		if grabbed is Errors.McpError:
			return grabbed
		var actual: float = _elapsed(started)
		var frame_image: Image = grabbed
		var image: Image = GameCapture.scaled(frame_image, Params.whole(max_size))
		var path: String = "%s/time_%02d.png" % [folder, i]
		var absolute: String = ProjectSettings.globalize_path(path)
		var err: Error = image.save_png(absolute)
		if err != OK:
			return Errors.internal("Could not write %s: %s." % [path, error_string(err)])
		var frame: Dictionary = {
			"index": i,
			"time": times[i],
			"actual_time": snappedf(actual, 0.001),
			"path": path,
			"absolute_path": absolute,
			"width": image.get_width(),
			"height": image.get_height(),
		}
		var alive: int = 0
		var has_particles: bool = false
		for target: Node in targets:
			# A one-shot effect may free itself while it is captured.
			if is_instance_valid(target) and EffectTime.is_particles(target):
				has_particles = true
				alive += EffectTime.estimate_alive(target, actual)
		if has_particles:
			frame["particles_alive"] = alive
		frames.append(frame)
	return {"folder": folder, "targets": described, "frames": frames}


static func _elapsed(started_usec: int) -> float:
	return float(Time.get_ticks_usec() - started_usec) / 1000000.0 * Engine.time_scale
