extends RefCounted
## Live observation and control of the running game, game side:
## monitor_properties, watch_signals and set_game_speed, plus the game's
## input map for get_input_actions and set_input_action.
##
## monitor_properties and watch_signals are long calls. They send their
## samples and events to the editor as they go (progress, through the
## bridge), so the editor can answer with what was collected when the game
## stops in the middle.
##
## watch_signals connects one handler that takes any number of arguments
## (a variadic GDScript function, Godot 4.5+) to each signal, so signals of
## any arity are watched without reading their argument lists. Arguments are
## encoded like property values at the moment the signal is emitted.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const VariantCodec := preload("res://addons/godot_mcp_max/core/variant_codec.gd")
const PropertyAccess := preload("res://addons/godot_mcp_max/core/property_access.gd")
const InputEvents := preload("res://addons/godot_mcp_max/core/input_events.gd")

const MAX_TARGETS: int = 50
const MAX_DURATION_MS: int = 60000
const MAX_FRAMES: int = 3600
const MAX_INTERVAL: int = 600
const MAX_SAMPLES: int = 20000
const DEFAULT_MONITOR_MS: int = 1000
const DEFAULT_WATCH_MS: int = 5000
const DEFAULT_MAX_EVENTS: int = 500
const MAX_EVENTS: int = 10000
const MAX_CONNECTIONS: int = 2000
const PROGRESS_MSEC: int = 250
const MAX_SPEED: float = 100.0
const MAX_TICKS: int = 1000

## One watched signal of one node.
class Watcher:
	extends RefCounted
	## Object, not Node: the node may be freed while it is watched.
	var node: Object = null
	var path: String = ""
	var signal_name: String = ""
	var sink: Callable = Callable()

	func fire(...args: Array) -> void:
		sink.call(self, args)

## Engine.time_scale, the tree's pause and the physics rate before the first
## set_game_speed, restored by reset; empty until then.
var _original_speed: Dictionary = {}
var _resolve: Callable = Callable()


func _init(resolve: Callable) -> void:
	_resolve = resolve


static func tree() -> SceneTree:
	return Engine.get_main_loop() as SceneTree


static func _time(params: Dictionary, default_ms: int) -> Variant:
	var has_duration: bool = params.get("duration_ms") != null
	var has_frames: bool = params.get("frames") != null
	if has_duration and has_frames:
		return Errors.invalid_params("Pass duration_ms or frames, not both.")
	var duration: Variant = Params.optional_int(params, "duration_ms", default_ms, 1, MAX_DURATION_MS)
	if duration is Errors.McpError:
		return duration
	var frames: Variant = Params.optional_int(params, "frames", 0, 1, MAX_FRAMES)
	if frames is Errors.McpError:
		return frames
	return {"duration_ms": 0 if has_frames else duration, "frames": frames if has_frames else 0}


static func _number(value: Variant) -> Variant:
	if value is int or value is float:
		return Params.num(value)
	return null


# --- monitor_properties ------------------------------------------------------------


## Returns {"samples": [{"frame", "time_ms", "values"}], "summary": [{"path",
## "property", "min", "max", "first", "last", "changes", "gone"?}],
## "truncated", "frames", "duration_ms", "ended_by"}.
func monitor_properties(params: Dictionary, progress: Callable = Callable()) -> Variant:
	var raw_targets: Variant = params.get("targets")
	var target_list: Array = raw_targets if raw_targets is Array else []
	if target_list.is_empty():
		return Errors.invalid_params("targets must be a non-empty list of {\"path\", \"property\"}.")
	if target_list.size() > MAX_TARGETS:
		return Errors.invalid_params("targets may hold at most %d entries; got %d." % [MAX_TARGETS, target_list.size()])
	var time: Variant = _time(params, DEFAULT_MONITOR_MS)
	if time is Errors.McpError:
		return time
	var interval: Variant = Params.optional_int(params, "interval_frames", 1, 1, MAX_INTERVAL)
	if interval is Errors.McpError:
		return interval
	var physics: Variant = Params.optional_bool(params, "physics", false)
	if physics is Errors.McpError:
		return physics
	var only_changes: Variant = Params.optional_bool(params, "only_changes", true)
	if only_changes is Errors.McpError:
		return only_changes
	var targets: Array[Dictionary] = []
	for i: int in target_list.size():
		var raw: Variant = target_list[i]
		if not raw is Dictionary:
			return Errors.invalid_params("targets[%d] must be {\"path\", \"property\"}." % i)
		var entry: Dictionary = raw
		if not entry.get("path") is String or not entry.get("property") is String:
			return Errors.invalid_params("targets[%d] needs path and property (strings)." % i)
		var resolved: Variant = _resolve.call(str(entry["path"]), "targets[%d].path" % i)
		if resolved is Errors.McpError:
			return resolved
		var node: Node = resolved
		var access: Variant = PropertyAccess.resolve(node, str(entry["property"]), "targets[%d].property" % i)
		if access is Errors.McpError:
			return access
		var property: String = str(entry["property"]).strip_edges()
		var absolute: String = str(node.get_path())
		targets.append({
			"node": node, "path": absolute, "property": property, "key": "%s:%s" % [absolute, property],
			"last": null, "has_last": false, "first": null, "min": null, "max": null, "changes": 0, "gone": null,
		})
	var main_loop: SceneTree = tree()
	# Every sample is taken at the start of a frame (the SceneTree's frame
	# signal, before the nodes' own _process or _physics_process run).
	if physics == true:
		await main_loop.physics_frame
	else:
		await main_loop.process_frame
	var started: int = Time.get_ticks_msec()
	var start_frame: int = Engine.get_physics_frames() if physics == true else Engine.get_process_frames()
	var frames_wanted: int = time["frames"]
	var duration_ms: int = time["duration_ms"]
	var samples: Array = []
	var pending: Array = []
	var truncated: bool = false
	var sampled: int = 0
	var last_progress: int = started
	var count: int = 0
	while true:
		var frame: int = Engine.get_physics_frames() if physics == true else Engine.get_process_frames()
		var elapsed: int = Time.get_ticks_msec() - started
		if count % Params.whole(interval) == 0:
			sampled += 1
			var values: Dictionary = {}
			for target: Dictionary in targets:
				if target["gone"] != null:
					continue
				var gone: bool = not is_instance_valid(target["node"])
				var node: Node = null
				if not gone:
					node = target["node"]
					gone = not node.is_inside_tree()
				if gone:
					target["gone"] = {"frame": frame, "time_ms": elapsed}
					values[target["key"]] = {"$gone": true}
					continue
				var property_path: String = target["property"]
				var value: Variant = node.get_indexed(NodePath(property_path))
				var changed: bool = not target["has_last"] or not PropertyAccess.same_value(value, target["last"])
				if changed:
					var encoded: Variant = VariantCodec.encode(value)
					if target["has_last"]:
						target["changes"] = Params.whole(target["changes"]) + 1
					else:
						target["first"] = encoded
					target["last"] = value
					target["has_last"] = true
					var number: Variant = _number(value)
					if number != null:
						var n: float = number
						if target["min"] == null or n < Params.num(target["min"]):
							target["min"] = n
						if target["max"] == null or n > Params.num(target["max"]):
							target["max"] = n
					values[target["key"]] = encoded
				elif only_changes != true:
					values[target["key"]] = VariantCodec.encode(value)
			if not values.is_empty():
				var sample: Dictionary = {"frame": frame, "time_ms": elapsed, "values": values}
				if samples.size() < MAX_SAMPLES:
					samples.append(sample)
					pending.append(sample)
				else:
					truncated = true
		count += 1
		var done: bool = false
		if frames_wanted > 0:
			done = sampled >= frames_wanted
		else:
			done = Time.get_ticks_msec() - started >= duration_ms
		if progress.is_valid() and (done or Time.get_ticks_msec() - last_progress >= PROGRESS_MSEC):
			last_progress = Time.get_ticks_msec()
			progress.call({"append": {"samples": pending}, "set": {"summary": _summary(targets), "truncated": truncated}})
			pending = []
		if done:
			break
		if physics == true:
			await main_loop.physics_frame
		else:
			await main_loop.process_frame
	var end_frame: int = Engine.get_physics_frames() if physics == true else Engine.get_process_frames()
	return {
		"samples": samples,
		"summary": _summary(targets),
		"truncated": truncated,
		"frames": end_frame - start_frame,
		"sampled": sampled,
		"duration_ms": Time.get_ticks_msec() - started,
		"ended_by": "frames" if frames_wanted > 0 else "duration",
	}


static func _summary(targets: Array[Dictionary]) -> Array:
	var out: Array = []
	for target: Dictionary in targets:
		var entry: Dictionary = {
			"path": target["path"], "property": target["property"],
			"min": target["min"], "max": target["max"], "first": target["first"],
			"last": VariantCodec.encode(target["last"]), "changes": target["changes"],
		}
		if target["gone"] != null:
			entry["gone"] = target["gone"]
		out.append(entry)
	return out


# --- watch_signals -------------------------------------------------------------------


## Returns {"events": [{"frame", "time_ms", "path", "signal", "args"}],
## "counts": {"path:signal": n}, "ended_by", "truncated", "watched",
## "duration_ms"}.
func watch_signals(params: Dictionary, progress: Callable = Callable()) -> Variant:
	var raw_targets: Variant = params.get("targets")
	var target_list: Array = raw_targets if raw_targets is Array else []
	if target_list.is_empty():
		return Errors.invalid_params("targets must be a non-empty list of {\"path\", \"signal\"?} or {\"group\", \"signal\"?}.")
	if target_list.size() > MAX_TARGETS:
		return Errors.invalid_params("targets may hold at most %d entries; got %d." % [MAX_TARGETS, target_list.size()])
	var max_events: Variant = Params.optional_int(params, "max_events", DEFAULT_MAX_EVENTS, 1, MAX_EVENTS)
	if max_events is Errors.McpError:
		return max_events
	var duration: Variant = Params.optional_int(params, "duration_ms", DEFAULT_WATCH_MS, 1, MAX_DURATION_MS)
	if duration is Errors.McpError:
		return duration
	var until_count: int = 0
	var until_node: Node = null
	var until_signal: String = ""
	var until: Variant = params.get("until")
	if until != null:
		if not until is Dictionary:
			return Errors.invalid_params("until must be {\"signal_count\": n} or {\"path\", \"signal\"}.")
		var spec: Dictionary = until
		if spec.has("signal_count"):
			var n: Variant = Params.optional_int(spec, "signal_count", 1, 1, MAX_EVENTS)
			if n is Errors.McpError:
				return n
			until_count = n
		elif spec.get("path") is String and spec.get("signal") is String:
			var resolved: Variant = _resolve.call(str(spec["path"]), "until.path")
			if resolved is Errors.McpError:
				return resolved
			until_node = resolved
			until_signal = str(spec["signal"])
			var missing: Errors.McpError = _check_signal(until_node, until_signal, "until.signal")
			if missing != null:
				return missing
		else:
			return Errors.invalid_params("until must be {\"signal_count\": n} or {\"path\", \"signal\"}.")
	# Expand the targets to (node, signal) pairs.
	var pairs: Array = []
	var seen: Dictionary = {}
	var warnings: Array = []
	for i: int in target_list.size():
		var raw: Variant = target_list[i]
		if not raw is Dictionary:
			return Errors.invalid_params("targets[%d] must be {\"path\", \"signal\"?} or {\"group\", \"signal\"?}." % i)
		var entry: Dictionary = raw
		var nodes: Array[Node] = []
		if entry.get("path") is String:
			var resolved: Variant = _resolve.call(str(entry["path"]), "targets[%d].path" % i)
			if resolved is Errors.McpError:
				return resolved
			var node: Node = resolved
			nodes.append(node)
		elif entry.get("group") is String:
			for member: Node in tree().get_nodes_in_group(StringName(str(entry["group"]))):
				nodes.append(member)
			if nodes.is_empty():
				warnings.append("The group %s has no nodes." % str(entry["group"]))
		else:
			return Errors.invalid_params("targets[%d] needs path or group." % i)
		var wanted: Variant = entry.get("signal")
		if wanted != null and not wanted is String:
			return Errors.invalid_params("targets[%d].signal must be a signal name." % i)
		for node: Node in nodes:
			var names: Array = []
			if wanted is String:
				if entry.get("path") is String:
					var missing: Errors.McpError = _check_signal(node, str(wanted), "targets[%d].signal" % i)
					if missing != null:
						return missing
				elif not node.has_signal(StringName(str(wanted))):
					continue
				names.append(str(wanted))
			else:
				for info: Dictionary in node.get_signal_list():
					names.append(str(info["name"]))
			for name: String in names:
				var key: String = "%s:%s" % [str(node.get_path()), name]
				if seen.has(key):
					continue
				seen[key] = true
				pairs.append([node, name])
				if pairs.size() > MAX_CONNECTIONS:
					return Errors.invalid_params("The targets expand to more than %d signals." % MAX_CONNECTIONS, "Name the signals to watch.")
	if until_node != null:
		var until_key: String = "%s:%s" % [str(until_node.get_path()), until_signal]
		if not seen.has(until_key):
			pairs.append([until_node, until_signal])
			seen[until_key] = true
	var state: Dictionary = {
		"events": [], "pending": [], "counts": {}, "total": 0, "ended_by": "", "truncated": false,
		"started": Time.get_ticks_msec(), "until_key": "" if until_node == null else "%s:%s" % [str(until_node.get_path()), until_signal],
		"until_count": until_count, "max_events": max_events,
	}
	var watchers: Array[Watcher] = []
	var sink: Callable = _on_signal.bind(state)
	for pair: Array in pairs:
		var watcher: Watcher = Watcher.new()
		var watched: Node = pair[0]
		watcher.node = watched
		watcher.path = str(watched.get_path())
		watcher.signal_name = pair[1]
		watcher.sink = sink
		watcher.node.connect(StringName(watcher.signal_name), watcher.fire)
		watchers.append(watcher)
	var main_loop: SceneTree = tree()
	var started: int = state["started"]
	var last_progress: int = started
	while str(state["ended_by"]).is_empty():
		await main_loop.process_frame
		if Time.get_ticks_msec() - started >= Params.whole(duration) and str(state["ended_by"]).is_empty():
			state["ended_by"] = "duration"
		if progress.is_valid() and (not str(state["ended_by"]).is_empty() or Time.get_ticks_msec() - last_progress >= PROGRESS_MSEC):
			last_progress = Time.get_ticks_msec()
			var counts: Dictionary = state["counts"]
			progress.call({"append": {"events": state["pending"]}, "set": {"counts": counts.duplicate(), "truncated": state["truncated"], "watched": pairs.size()}})
			state["pending"] = []
	for watcher: Watcher in watchers:
		if is_instance_valid(watcher.node) and watcher.node.is_connected(StringName(watcher.signal_name), watcher.fire):
			watcher.node.disconnect(StringName(watcher.signal_name), watcher.fire)
	var out: Dictionary = {
		"events": state["events"],
		"counts": state["counts"],
		"ended_by": state["ended_by"],
		"truncated": state["truncated"],
		"watched": pairs.size(),
		"duration_ms": Time.get_ticks_msec() - started,
	}
	if not warnings.is_empty():
		out["warnings"] = warnings
	return out


static func _check_signal(node: Node, name: String, key: String) -> Errors.McpError:
	if node.has_signal(StringName(name)):
		return null
	var names: Array = []
	for info: Dictionary in node.get_signal_list():
		names.append(str(info["name"]))
	var suggestions: Array = PropertyAccess.suggest(name, names)
	var hint: String = "Its signals: %s." % ", ".join(PackedStringArray(names.slice(0, 30)))
	if not suggestions.is_empty():
		hint = "Did you mean %s?" % ", ".join(PackedStringArray(suggestions))
	return Errors.not_found("%s has no signal %s (%s)." % [str(node.get_path()), name, key], hint, {"suggestions": suggestions})


func _on_signal(watcher: Watcher, args: Array, state: Dictionary) -> void:
	if not str(state["ended_by"]).is_empty():
		return
	var key: String = "%s:%s" % [watcher.path, watcher.signal_name]
	var counts: Dictionary = state["counts"]
	counts[key] = Params.whole(counts.get(key, 0)) + 1
	var total: int = Params.whole(state["total"]) + 1
	state["total"] = total
	var events: Array = state["events"]
	var event: Dictionary = {
		"frame": Engine.get_process_frames(),
		"time_ms": Time.get_ticks_msec() - Params.whole(state["started"]),
		"path": watcher.path,
		"signal": watcher.signal_name,
		"args": VariantCodec.encode(args),
	}
	events.append(event)
	var pending: Array = state["pending"]
	pending.append(event)
	if key == str(state["until_key"]):
		state["ended_by"] = "until"
	elif Params.whole(state["until_count"]) > 0 and total >= Params.whole(state["until_count"]):
		state["ended_by"] = "until"
	elif events.size() >= Params.whole(state["max_events"]):
		state["ended_by"] = "max_events"
		state["truncated"] = true


# --- set_game_speed ------------------------------------------------------------------


func _speed_state() -> Dictionary:
	return {
		"speed": Engine.time_scale,
		"paused": tree().paused,
		"physics_ticks_per_second": Engine.physics_ticks_per_second,
	}


## Returns {"speed", "paused", "physics_ticks_per_second", "previous",
## "reset"?}.
func set_game_speed(params: Dictionary) -> Variant:
	var reset: Variant = Params.optional_bool(params, "reset", false)
	if reset is Errors.McpError:
		return reset
	var speed: Variant = params.get("speed")
	if speed != null:
		if not (speed is float or speed is int) or Params.num(speed) < 0.0 or Params.num(speed) > MAX_SPEED:
			return Errors.invalid_params("speed must be a number from 0 to %d (Engine.time_scale; 1 is normal)." % int(MAX_SPEED))
	var paused: Variant = params.get("paused")
	if paused != null and not paused is bool:
		return Errors.invalid_params("paused must be true or false.")
	var ticks: Variant = Params.optional_int(params, "physics_ticks", 0, 1, MAX_TICKS)
	if ticks is Errors.McpError:
		return ticks
	var changes: bool = speed != null or paused != null or params.get("physics_ticks") != null
	if reset == true and changes:
		return Errors.invalid_params("reset cannot be combined with speed, paused or physics_ticks.")
	if reset != true and not changes:
		return Errors.invalid_params("Pass speed, paused, physics_ticks or reset: true.", "", {"current": _speed_state()})
	var previous: Dictionary = _speed_state()
	if reset == true:
		if not _original_speed.is_empty():
			Engine.time_scale = Params.num(_original_speed["speed"])
			tree().paused = _original_speed["paused"] == true
			Engine.physics_ticks_per_second = Params.whole(_original_speed["physics_ticks_per_second"])
			_original_speed = {}
	else:
		if _original_speed.is_empty():
			_original_speed = previous.duplicate()
		if speed != null:
			Engine.time_scale = Params.num(speed)
		if paused != null:
			tree().paused = paused == true
		if params.get("physics_ticks") != null:
			Engine.physics_ticks_per_second = Params.whole(ticks)
	var out: Dictionary = _speed_state()
	out["previous"] = previous
	if reset == true:
		out["reset"] = true
	return out


# --- input map -----------------------------------------------------------------------


## Returns {"actions": [{"name", "deadzone", "builtin", "overridden",
## "events"}], "total"} from the game's InputMap.
func get_input_actions(params: Dictionary) -> Variant:
	var filter: Variant = Params.optional_string(params, "filter", "")
	if filter is Errors.McpError:
		return filter
	var include_builtin: Variant = Params.optional_bool(params, "include_builtin", false)
	if include_builtin is Errors.McpError:
		return include_builtin
	var actions: Array = []
	var names: Array = []
	for action: StringName in InputMap.get_actions():
		names.append(str(action))
	names.sort()
	for name: String in names:
		var setting: String = "input/" + name
		var builtin: bool = ProjectSettings.property_can_revert(setting) and ProjectSettings.property_get_revert(setting) != null
		var overridden: bool = builtin and str(ProjectSettings.get_setting(setting)) != str(ProjectSettings.property_get_revert(setting))
		if builtin and not overridden and include_builtin != true:
			continue
		if not str(filter).is_empty() and not name.to_lower().contains(str(filter).to_lower()):
			continue
		var events: Array = []
		for event: InputEvent in InputMap.action_get_events(StringName(name)):
			events.append(InputEvents.encode(event))
		actions.append({
			"name": name,
			"deadzone": snappedf(InputMap.action_get_deadzone(StringName(name)), 0.0001),
			"builtin": builtin,
			"overridden": overridden,
			"events": events,
		})
	return {"actions": actions, "total": actions.size(), "game": true}


## Applies one action to the game's InputMap: params {"action", "events"
## (encoded), "deadzone", "remove"}. Returns {"action", "applied": true}.
func apply_input_action(params: Dictionary) -> Variant:
	var name: Variant = Params.required_string(params, "action")
	if name is Errors.McpError:
		return name
	var action: StringName = StringName(str(name))
	if params.get("remove") == true:
		if InputMap.has_action(action):
			InputMap.erase_action(action)
		return {"action": str(name), "applied": true, "removed": true}
	var deadzone: float = Params.num(params.get("deadzone", 0.2))
	if not InputMap.has_action(action):
		InputMap.add_action(action, deadzone)
	else:
		InputMap.action_set_deadzone(action, deadzone)
	InputMap.action_erase_events(action)
	var events: Array = params.get("events", [])
	for i: int in events.size():
		var decoded: Variant = InputEvents.decode(events[i], "events[%d]" % i)
		if decoded is Errors.McpError:
			return decoded
		var event: InputEvent = decoded
		InputMap.action_add_event(action, event)
	return {"action": str(name), "applied": true, "events": InputMap.action_get_events(action).size()}
