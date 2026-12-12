extends RefCounted
## Input recording and replay inside the game: start_recording,
## stop_recording and replay_recording, game side.
##
## What is recorded (verified on Godot 4.7.2, headless and windowed): every
## event the root window receives, from the root window's window_input
## signal, which the engine emits for each event right before the viewport
## handles it. Simulated events (Input.parse_input_event, the path of the
## input tools) and device events alike arrive there; simulated ones carry
## the meta SIMULATED_META, so a recording can keep one kind only. Motion
## events arrive accumulated (Input.use_accumulated_input merges the motions
## of one frame), so a recording has at most one motion per frame.
##
## Timing: Input delivers buffered events once per frame, at the start of
## the frame, before that frame's physics steps. Every event is stored with
## the frame, the physics tick and the milliseconds since the recording
## started, taken when it was delivered. A replay sends an event with
## Input.parse_input_event during the frame before the one it should be
## delivered in, so:
## - timing "physics_tick" sends it at the end of the physics tick after
##   which it was delivered in the recording (a node that runs last in each
##   tick, TickEnd), and delivers it at once (Input.flush_buffered_events):
##   the next physics step sees every press and release, is_action_just_
##   pressed included, on the same tick as in the recording, which is what
##   makes a physics game replay the same way. Sending in the frame instead
##   was a tick late whenever a frame ran several physics steps (a slow or
##   loaded machine, a low max_fps). Events of one tick are sent together.
##   At another speed the tick rate and Engine.time_scale change together,
##   so each tick still covers the recorded game time;
## - timing "frame" keeps the frame numbers (exact for _process, but a frame
##   is not a fixed time, so physics sees the inputs on other ticks);
## - timing "time" keeps the milliseconds (within a frame).
##
## Positions are stored in viewport coordinates (see game_input.gd) and
## turned back into window coordinates at replay, so a replay in a window of
## another size hits the same places.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const VariantCodec := preload("res://addons/godot_mcp_max/core/variant_codec.gd")
const PropertyAccess := preload("res://addons/godot_mcp_max/core/property_access.gd")
const ValueParser := preload("res://addons/godot_mcp_max/core/value_parser.gd")
const InputEvents := preload("res://addons/godot_mcp_max/core/input_events.gd")
const GameInput := preload("res://addons/godot_mcp_max/runtime/game_input.gd")

const FORMAT: String = "godot-mcp-max/input-recording"
const VERSION: int = 1
const KINDS: PackedStringArray = ["key", "mouse_button", "mouse_motion", "action", "joypad", "touch"]
const DEFAULT_KINDS: PackedStringArray = ["key", "mouse_button", "mouse_motion", "action", "joypad"]
const SOURCES: PackedStringArray = ["all", "simulated", "device"]
const TIMINGS: PackedStringArray = ["physics_tick", "frame", "time"]
const DEFAULT_MAX_EVENTS: int = 20000
const MAX_EVENTS: int = 100000
const DEFAULT_MAX_DURATION_MS: int = 600000
const MAX_DURATION_MS: int = 3600000
const MAX_CHECKPOINTS: int = 200
const MAX_SPEED: float = 10.0
const MIN_SPEED: float = 0.1
const PROGRESS_MSEC: int = 250

## Emits ended at the end of every physics tick: its _physics_process runs
## after every other node's (the highest priority number), and nothing reads
## input between it and the next tick.
class TickEnd extends Node:
	signal ended

	func _init() -> void:
		name = "GodotMcpMaxTickEnd"
		process_mode = Node.PROCESS_MODE_ALWAYS
		process_physics_priority = 1 << 30

	func _physics_process(_delta: float) -> void:
		ended.emit()


var _input: GameInput = null
var _resolve: Callable = Callable()
## The recording being made, or an empty Dictionary.
var _recording: Dictionary = {}
## True while a replay runs.
var _replaying: bool = false
var _connected: bool = false


func _init(input: GameInput, resolve: Callable) -> void:
	_input = input
	_resolve = resolve


static func tree() -> SceneTree:
	return Engine.get_main_loop() as SceneTree


func is_recording() -> bool:
	return not _recording.is_empty() and _recording.get("active") == true


func is_replaying() -> bool:
	return _replaying


func shutdown() -> void:
	_disconnect()
	_recording = {}


func _disconnect() -> void:
	if _connected:
		var root: Window = tree().root
		if root.window_input.is_connected(_on_window_input):
			root.window_input.disconnect(_on_window_input)
		_connected = false


# --- start_recording ---------------------------------------------------------


## Returns {"recording": true, "started_frame", "started_tick",
## "started_ms", "include", "sources", "max_events", "max_duration_ms",
## "restarted"?}.
func start_recording(params: Dictionary) -> Variant:
	var kinds: Variant = _kinds(params.get("include"))
	if kinds is Errors.McpError:
		return kinds
	var kind_list: PackedStringArray = kinds
	var include: Array = Array(kind_list)
	var sources: Variant = Params.optional_enum(params, "sources", "all", SOURCES)
	if sources is Errors.McpError:
		return sources
	var max_events: Variant = Params.optional_int(params, "max_events", DEFAULT_MAX_EVENTS, 1, MAX_EVENTS)
	if max_events is Errors.McpError:
		return max_events
	var max_duration: Variant = Params.optional_int(params, "max_duration_ms", DEFAULT_MAX_DURATION_MS, 1, MAX_DURATION_MS)
	if max_duration is Errors.McpError:
		return max_duration
	var restart: Variant = Params.optional_bool(params, "restart", false)
	if restart is Errors.McpError:
		return restart
	if _replaying:
		return Errors.invalid_params("A replay is running in this game; record after it has ended.")
	var restarted: bool = false
	if is_recording():
		if restart != true:
			var so_far: Array = _recording["events"]
			return Errors.invalid_params(
				"A recording is already running in this game (since frame %d, %d events so far)." % [Params.whole(_recording["start_frame"]), so_far.size()],
				"Stop it with stop_recording first, or pass restart: true to drop it and start again.",
				{"events": so_far.size()}
			)
		restarted = true
	var root: Window = tree().root
	_recording = {
		"active": true,
		"include": include,
		"sources": sources,
		"max_events": max_events,
		"max_duration_ms": max_duration,
		"start_frame": Engine.get_process_frames(),
		"start_tick": Engine.get_physics_frames(),
		"start_msec": Time.get_ticks_msec(),
		"started_at": Time.get_datetime_string_from_system(true),
		"events": [],
		"ended_by": "",
		"end": {},
		"viewport_size": GameInput.viewport_size(),
		"scene": tree().current_scene.scene_file_path if tree().current_scene != null else "",
	}
	if not _connected:
		root.window_input.connect(_on_window_input)
		_connected = true
	var out: Dictionary = {
		"recording": true,
		"started_frame": _recording["start_frame"],
		"started_tick": _recording["start_tick"],
		"started_ms": _recording["start_msec"],
		"include": _recording["include"],
		"sources": sources,
		"max_events": max_events,
		"max_duration_ms": max_duration,
	}
	if restarted:
		out["restarted"] = true
	return out


static func _kinds(value: Variant) -> Variant:
	if value == null:
		return DEFAULT_KINDS.duplicate()
	var list: Array = value if value is Array else []
	if list.is_empty():
		return Errors.invalid_params("include must be a non-empty list of: %s." % ", ".join(KINDS))
	var out: PackedStringArray = PackedStringArray()
	for item: Variant in value:
		if not item is String or not KINDS.has(str(item)):
			return Errors.invalid_params("include: %s is not an event kind; use %s." % [str(item), ", ".join(KINDS)])
		if not out.has(str(item)):
			out.append(str(item))
	return out


func _on_window_input(event: InputEvent) -> void:
	if not is_recording():
		return
	var rec: Dictionary = _recording
	var elapsed: int = Time.get_ticks_msec() - Params.whole(rec["start_msec"])
	if elapsed > Params.whole(rec["max_duration_ms"]):
		_finish("max_duration_ms")
		return
	var kind: String = kind_of(event)
	if kind.is_empty():
		return
	var include: Array = rec["include"]
	if not include.has(kind):
		return
	var simulated: bool = event.has_meta(GameInput.SIMULATED_META)
	match str(rec["sources"]):
		"simulated":
			if not simulated:
				return
		"device":
			if simulated:
				return
	var entry: Dictionary = encode_event(event)
	entry["frame"] = Engine.get_process_frames() - Params.whole(rec["start_frame"])
	entry["tick"] = Engine.get_physics_frames() - Params.whole(rec["start_tick"])
	entry["ms"] = elapsed
	if not simulated:
		entry["device_event"] = true
	var events: Array = rec["events"]
	events.append(entry)
	if events.size() >= Params.whole(rec["max_events"]):
		_finish("max_events")


## Ends capturing (the events are kept for stop_recording).
func _finish(reason: String) -> void:
	if not is_recording():
		return
	_recording["active"] = false
	_recording["ended_by"] = reason
	_recording["end"] = {
		"frame": Engine.get_process_frames() - Params.whole(_recording["start_frame"]),
		"tick": Engine.get_physics_frames() - Params.whole(_recording["start_tick"]),
		"ms": Time.get_ticks_msec() - Params.whole(_recording["start_msec"]),
	}
	_disconnect()


# --- stop_recording ----------------------------------------------------------


## Returns {"events", "duration_ms", "frames", "physics_ticks", "ended_by",
## "recording": the recording document, or "discarded": true}.
func stop_recording(params: Dictionary) -> Variant:
	var discard: Variant = Params.optional_bool(params, "discard", false)
	if discard is Errors.McpError:
		return discard
	if _recording.is_empty():
		return Errors.invalid_params("No recording is running in this game.", "Start one with start_recording.")
	if is_recording():
		_finish("stop")
	var rec: Dictionary = _recording
	_recording = {}
	var rec_viewport: Vector2 = rec["viewport_size"]
	var end: Dictionary = rec["end"]
	var events: Array = rec["events"]
	var out: Dictionary = {
		"events": events.size(),
		"duration_ms": end["ms"],
		"frames": end["frame"],
		"physics_ticks": end["tick"],
		"ended_by": rec["ended_by"],
	}
	if discard == true:
		out["discarded"] = true
		return out
	out["recording"] = {
		"format": FORMAT,
		"version": VERSION,
		"godot_version": Engine.get_version_info().get("string", ""),
		"recorded_at": rec["started_at"],
		"scene": rec["scene"],
		"physics_ticks_per_second": Engine.physics_ticks_per_second,
		"time_scale": Engine.time_scale,
		"viewport_size": _pair(rec_viewport),
		"include": rec["include"],
		"sources": rec["sources"],
		"duration_ms": end["ms"],
		"frames": end["frame"],
		"physics_ticks": end["tick"],
		"ended_by": rec["ended_by"],
		"truncated": rec["ended_by"] == "max_events" or rec["ended_by"] == "max_duration_ms",
		"events": events,
	}
	return out


# --- event encoding ----------------------------------------------------------


## The include kind of an event, or "" for kinds that are never recorded.
static func kind_of(event: InputEvent) -> String:
	if event is InputEventKey:
		return "key"
	if event is InputEventMouseButton:
		return "mouse_button"
	if event is InputEventMouseMotion:
		return "mouse_motion"
	if event is InputEventAction:
		return "action"
	if event is InputEventJoypadButton or event is InputEventJoypadMotion:
		return "joypad"
	if event is InputEventScreenTouch or event is InputEventScreenDrag:
		return "touch"
	return ""


## value rounded to digits decimals (the nearest double, so JSON prints it
## short).
static func _round(value: float, digits: int) -> float:
	var factor: float = pow(10.0, digits)
	return roundf(value * factor) / factor


static func _v2(value: Variant) -> Vector2:
	var v: Vector2 = value
	return v


static func _pair(v: Vector2) -> Array:
	return [_round(v.x, 2), _round(v.y, 2)]


static func _key_name(code: int) -> Variant:
	if code == KEY_NONE:
		return null
	var text: String = OS.get_keycode_string(code as Key)
	if text.is_empty():
		return code
	return text


static func _viewport_point(window_point: Vector2) -> Vector2:
	return GameInput.root().get_final_transform().affine_inverse() * window_point


static func _viewport_vector(window_vector: Vector2) -> Vector2:
	return GameInput.root().get_final_transform().affine_inverse().basis_xform(window_vector)


static func _buttons_of(mask: int) -> Array:
	var out: Array = []
	for name: String in InputEvents.MOUSE_BUTTONS:
		var index: int = InputEvents.MOUSE_BUTTONS[name]
		if index <= 0 or index > 9:
			continue
		if (mask & (1 << (index - 1))) != 0 and not out.has(name):
			out.append(name)
	return out


## An event as a recording entry (without its timing).
static func encode_event(event: InputEvent) -> Dictionary:
	var out: Dictionary = {}
	if event is InputEventKey:
		var key: InputEventKey = event
		out = {
			"type": "key", "pressed": key.pressed, "echo": key.echo,
			"keycode": _key_name(key.keycode), "physical_keycode": _key_name(key.physical_keycode),
			"key_label": _key_name(key.key_label), "unicode": key.unicode,
		}
	elif event is InputEventMouseButton:
		var button: InputEventMouseButton = event
		out = {
			"type": "mouse_button", "button": InputEvents.button_name(button.button_index), "pressed": button.pressed,
			"double_click": button.double_click, "position": _pair(_viewport_point(button.position)),
			"factor": _round(button.factor, 3), "buttons": _buttons_of(button.button_mask),
		}
	elif event is InputEventMouseMotion:
		var motion: InputEventMouseMotion = event
		out = {
			"type": "mouse_motion", "position": _pair(_viewport_point(motion.position)),
			"relative": _pair(_viewport_vector(motion.relative)), "velocity": _pair(_viewport_vector(motion.velocity)),
			"buttons": _buttons_of(motion.button_mask), "pressure": _round(motion.pressure, 3),
		}
	elif event is InputEventAction:
		var action: InputEventAction = event
		out = {"type": "action", "action": str(action.action), "pressed": action.pressed, "strength": _round(action.strength, 4)}
	elif event is InputEventJoypadButton:
		var joy_button: InputEventJoypadButton = event
		out = {"type": "joypad_button", "button": InputEvents.joy_button_name(joy_button.button_index), "pressed": joy_button.pressed, "pressure": _round(joy_button.pressure, 3)}
	elif event is InputEventJoypadMotion:
		var joy_motion: InputEventJoypadMotion = event
		out = {"type": "joypad_motion", "axis": InputEvents.joy_axis_name(joy_motion.axis), "value": _round(joy_motion.axis_value, 4)}
	elif event is InputEventScreenTouch:
		var touch: InputEventScreenTouch = event
		out = {"type": "touch", "index": touch.index, "pressed": touch.pressed, "double_tap": touch.double_tap, "position": _pair(_viewport_point(touch.position))}
	elif event is InputEventScreenDrag:
		var drag: InputEventScreenDrag = event
		out = {"type": "drag", "index": drag.index, "position": _pair(_viewport_point(drag.position)), "relative": _pair(_viewport_vector(drag.relative)), "velocity": _pair(_viewport_vector(drag.velocity))}
	if event is InputEventWithModifiers:
		var with_mods: InputEventWithModifiers = event
		out["modifiers"] = InputEvents.modifiers_of(with_mods)
	out["device"] = event.device
	return out


static func _vec(value: Variant, key: String) -> Variant:
	if value is Array:
		var arr: Array = value
		if arr.size() == 2 and (arr[0] is float or arr[0] is int) and (arr[1] is float or arr[1] is int):
			return Vector2(Params.num(arr[0]), Params.num(arr[1]))
	return Errors.invalid_params("%s must be [x, y]." % key)


static func _key_code(value: Variant, key: String) -> Variant:
	if value == null:
		return KEY_NONE
	if value is int or value is float:
		return int(Params.num(value))
	if value is String:
		var code: Key = InputEvents.keycode_of(str(value))
		if code == KEY_NONE:
			return Errors.invalid_params("%s: %s is not a key name." % [key, str(value)])
		return int(code)
	return Errors.invalid_params("%s must be a key name or code." % key)


static func _named_index(value: Variant, names: Dictionary[String, int], key: String) -> Variant:
	if value is int or value is float:
		return int(Params.num(value))
	if value is String and names.has(str(value)):
		return names[str(value)]
	return Errors.invalid_params("%s: %s is not known; use one of %s or a number." % [key, str(value), ", ".join(PackedStringArray(names.keys()))])


static func _mask_of(value: Variant) -> int:
	var mask: int = 0
	if value is Array:
		for item: Variant in value:
			if item is String and InputEvents.MOUSE_BUTTONS.has(str(item)):
				var index: int = InputEvents.MOUSE_BUTTONS[str(item)]
				if index > 0 and index <= 9:
					mask |= 1 << (index - 1)
	return mask


## An InputEvent from a recording entry (positions turned into window
## coordinates), or an error naming the entry.
static func decode_event(entry: Dictionary, key: String) -> Variant:
	var type: String = str(entry.get("type", ""))
	var event: InputEvent = null
	match type:
		"key":
			var key_event: InputEventKey = InputEventKey.new()
			var codes: Array = []
			for field: String in ["keycode", "physical_keycode", "key_label"]:
				var code: Variant = _key_code(entry.get(field), "%s.%s" % [key, field])
				if code is Errors.McpError:
					return code
				codes.append(code)
			if codes[0] == KEY_NONE and codes[1] == KEY_NONE and Params.whole(entry.get("unicode", 0)) == 0:
				return Errors.invalid_params("%s: a key event needs keycode, physical_keycode or unicode." % key)
			key_event.keycode = Params.whole(codes[0]) as Key
			key_event.physical_keycode = Params.whole(codes[1]) as Key
			key_event.key_label = Params.whole(codes[2]) as Key
			key_event.unicode = Params.whole(entry.get("unicode", 0))
			key_event.pressed = entry.get("pressed") == true
			key_event.echo = entry.get("echo") == true
			event = key_event
		"mouse_button":
			var button: InputEventMouseButton = InputEventMouseButton.new()
			var index: Variant = _named_index(entry.get("button"), InputEvents.MOUSE_BUTTONS, key + ".button")
			if index is Errors.McpError:
				return index
			var point: Variant = _vec(entry.get("position"), key + ".position")
			if point is Errors.McpError:
				return point
			button.button_index = Params.whole(index) as MouseButton
			button.pressed = entry.get("pressed") == true
			button.double_click = entry.get("double_click") == true
			button.factor = Params.num(entry.get("factor", 1.0))
			button.button_mask = _mask_of(entry.get("buttons")) as MouseButtonMask
			var window: Vector2 = GameInput.to_window(_v2(point))
			button.position = window
			button.global_position = window
			event = button
		"mouse_motion":
			var motion: InputEventMouseMotion = InputEventMouseMotion.new()
			var at: Variant = _vec(entry.get("position"), key + ".position")
			if at is Errors.McpError:
				return at
			var basis: Transform2D = GameInput.root().get_final_transform()
			var window_at: Vector2 = GameInput.to_window(_v2(at))
			motion.position = window_at
			motion.global_position = window_at
			if entry.get("relative") != null:
				var relative: Variant = _vec(entry["relative"], key + ".relative")
				if relative is Errors.McpError:
					return relative
				motion.relative = basis.basis_xform(_v2(relative))
				motion.screen_relative = motion.relative
			if entry.get("velocity") != null:
				var velocity: Variant = _vec(entry["velocity"], key + ".velocity")
				if velocity is Errors.McpError:
					return velocity
				motion.velocity = basis.basis_xform(_v2(velocity))
				motion.screen_velocity = motion.velocity
			motion.button_mask = _mask_of(entry.get("buttons")) as MouseButtonMask
			motion.pressure = Params.num(entry.get("pressure", 0.0))
			event = motion
		"action":
			var action: InputEventAction = InputEventAction.new()
			if not entry.get("action") is String or str(entry["action"]).is_empty():
				return Errors.invalid_params("%s.action must be an action name." % key)
			action.action = StringName(str(entry["action"]))
			action.pressed = entry.get("pressed") == true
			action.strength = Params.num(entry.get("strength", 1.0 if action.pressed else 0.0))
			event = action
		"joypad_button":
			var joy_button: InputEventJoypadButton = InputEventJoypadButton.new()
			var joy_index: Variant = _named_index(entry.get("button"), InputEvents.JOY_BUTTONS, key + ".button")
			if joy_index is Errors.McpError:
				return joy_index
			joy_button.button_index = Params.whole(joy_index) as JoyButton
			joy_button.pressed = entry.get("pressed") == true
			joy_button.pressure = Params.num(entry.get("pressure", 0.0))
			event = joy_button
		"joypad_motion":
			var joy_motion: InputEventJoypadMotion = InputEventJoypadMotion.new()
			var axis: Variant = _named_index(entry.get("axis"), InputEvents.JOY_AXES, key + ".axis")
			if axis is Errors.McpError:
				return axis
			joy_motion.axis = Params.whole(axis) as JoyAxis
			joy_motion.axis_value = Params.num(entry.get("value", 0.0))
			event = joy_motion
		"touch":
			var touch: InputEventScreenTouch = InputEventScreenTouch.new()
			var touch_at: Variant = _vec(entry.get("position"), key + ".position")
			if touch_at is Errors.McpError:
				return touch_at
			touch.index = Params.whole(entry.get("index", 0))
			touch.pressed = entry.get("pressed") == true
			touch.double_tap = entry.get("double_tap") == true
			touch.position = GameInput.to_window(_v2(touch_at))
			event = touch
		"drag":
			var drag: InputEventScreenDrag = InputEventScreenDrag.new()
			var drag_at: Variant = _vec(entry.get("position"), key + ".position")
			if drag_at is Errors.McpError:
				return drag_at
			var drag_basis: Transform2D = GameInput.root().get_final_transform()
			drag.index = Params.whole(entry.get("index", 0))
			drag.position = GameInput.to_window(_v2(drag_at))
			if entry.get("relative") != null:
				var drag_relative: Variant = _vec(entry["relative"], key + ".relative")
				if drag_relative is Errors.McpError:
					return drag_relative
				drag.relative = drag_basis.basis_xform(_v2(drag_relative))
			event = drag
		_:
			return Errors.invalid_params("%s.type: %s is not an event type of a recording (key, mouse_button, mouse_motion, action, joypad_button, joypad_motion, touch, drag)." % [key, type])
	if event is InputEventWithModifiers and entry.get("modifiers") != null:
		var mods: Variant = InputEvents.parse_modifiers(entry["modifiers"], key + ".modifiers")
		if mods is Errors.McpError:
			return mods
		var with_mods: InputEventWithModifiers = event
		var mod_spec: Dictionary = mods
		InputEvents.apply_modifiers(with_mods, mod_spec)
	if entry.get("device") is int or entry.get("device") is float:
		event.device = Params.whole(entry["device"])
	return event


# --- replay_recording ----------------------------------------------------------


## Checks a recording document. Returns the decoded events as
## [[InputEvent, entry], ...] or an error.
static func check_recording(recording: Variant) -> Variant:
	if not recording is Dictionary:
		return Errors.invalid_params("recording must be a recording object as stop_recording returns it.")
	var doc: Dictionary = recording
	if doc.get("format") != FORMAT:
		return Errors.invalid_params("recording.format must be \"%s\"; got %s." % [FORMAT, JSON.stringify(doc.get("format"))], "Pass a recording made by stop_recording.")
	var version: int = Params.whole(doc.get("version", 0))
	if version < 1 or version > VERSION:
		return Errors.invalid_params("recording.version %s is not supported (this addon reads version %d)." % [str(doc.get("version")), VERSION])
	if not doc.get("events") is Array:
		return Errors.invalid_params("recording.events must be a list.")
	var events: Array = doc["events"]
	var out: Array = []
	var last: Array = [0, 0, 0]
	for i: int in events.size():
		if not events[i] is Dictionary:
			return Errors.invalid_params("recording.events[%d] must be an object." % i)
		var entry: Dictionary = events[i]
		for field: String in ["frame", "tick", "ms"]:
			if not (entry.get(field) is int or entry.get(field) is float) or Params.num(entry[field]) < 0:
				return Errors.invalid_params("recording.events[%d].%s must be a number of 0 or more." % [i, field])
		var timing: Array = [Params.whole(entry["frame"]), Params.whole(entry["tick"]), Params.whole(entry["ms"])]
		for t: int in 3:
			if timing[t] < last[t]:
				return Errors.invalid_params("recording.events[%d] is earlier than the event before it; events must be in time order." % i)
		last = timing
		var decoded: Variant = decode_event(entry, "recording.events[%d]" % i)
		if decoded is Errors.McpError:
			return decoded
		out.append([decoded, entry])
	return out


static func _checkpoints(value: Variant, event_count: int) -> Variant:
	if value == null:
		return []
	if not value is Array:
		return Errors.invalid_params("checkpoints must be a list of {\"at_ms\" or \"at_event\", \"node\", \"property\", \"equals\"?}.")
	var list: Array = value
	if list.size() > MAX_CHECKPOINTS:
		return Errors.invalid_params("checkpoints may hold at most %d entries." % MAX_CHECKPOINTS)
	var out: Array = []
	for i: int in list.size():
		if not list[i] is Dictionary:
			return Errors.invalid_params("checkpoints[%d] must be an object." % i)
		var spec: Dictionary = list[i]
		var has_ms: bool = spec.get("at_ms") is int or spec.get("at_ms") is float
		var has_event: bool = spec.get("at_event") is int or spec.get("at_event") is float
		if has_ms == has_event:
			return Errors.invalid_params("checkpoints[%d] needs at_ms or at_event (one of them)." % i)
		if not spec.get("node") is String or str(spec["node"]).strip_edges().is_empty():
			return Errors.invalid_params("checkpoints[%d].node must be a node path." % i)
		if not spec.get("property") is String or str(spec["property"]).strip_edges().is_empty():
			return Errors.invalid_params("checkpoints[%d].property must be a property name." % i)
		if has_event and (Params.whole(spec["at_event"]) < 0 or Params.whole(spec["at_event"]) >= maxi(event_count, 1)):
			return Errors.invalid_params("checkpoints[%d].at_event must be from 0 to %d (the events replayed)." % [i, maxi(event_count - 1, 0)])
		if has_ms and (Params.num(spec["at_ms"]) < 0 or Params.num(spec["at_ms"]) > MAX_DURATION_MS):
			return Errors.invalid_params("checkpoints[%d].at_ms must be from 0 to %d." % [i, MAX_DURATION_MS])
		var entry: Dictionary = {"index": i, "node": str(spec["node"]).strip_edges(), "property": str(spec["property"]).strip_edges(), "done": false}
		if has_ms:
			entry["at_ms"] = Params.whole(spec["at_ms"])
		else:
			entry["at_event"] = Params.whole(spec["at_event"])
		if spec.has("equals"):
			entry["equals"] = spec["equals"]
		out.append(entry)
	return out


## Returns {"events_replayed", "duration_ms", "frames", "physics_ticks",
## "completed", "timing", "speed", "checkpoints", "released", "held"}, or
## {"replaying": true, ...} at once with wait: false.
func replay_recording(params: Dictionary, progress: Callable = Callable()) -> Variant:
	var timing: Variant = Params.optional_enum(params, "timing", "physics_tick", TIMINGS)
	if timing is Errors.McpError:
		return timing
	var raw_speed: Variant = params.get("speed")
	var speed: float = 1.0
	if raw_speed != null:
		if not (raw_speed is float or raw_speed is int) or Params.num(raw_speed) < MIN_SPEED or Params.num(raw_speed) > MAX_SPEED:
			return Errors.invalid_params("speed must be a number from %s to %s (1 is the recorded pace)." % [str(MIN_SPEED), str(MAX_SPEED)])
		speed = Params.num(raw_speed)
	var wait: Variant = Params.optional_bool(params, "wait", true)
	if wait is Errors.McpError:
		return wait
	if is_recording():
		return Errors.invalid_params("A recording is running in this game; a replay would be recorded into it.", "Stop the recording with stop_recording first.")
	if _replaying:
		return Errors.invalid_params("A replay is already running in this game.", "Wait for it to end.")
	var checked: Variant = check_recording(params.get("recording"))
	if checked is Errors.McpError:
		return checked
	var all_events: Array = checked
	var doc: Dictionary = params["recording"]
	var count: int = all_events.size()
	var from: Variant = Params.optional_int(params, "from", 0, 0, maxi(count - 1, 0))
	if from is Errors.McpError:
		return from
	var to: Variant = Params.optional_int(params, "to", maxi(count - 1, 0), 0, maxi(count - 1, 0))
	if to is Errors.McpError:
		return to
	if Params.whole(to) < Params.whole(from):
		return Errors.invalid_params("to (%d) must not be before from (%d)." % [Params.whole(to), Params.whole(from)])
	var events: Array = all_events.slice(Params.whole(from), Params.whole(to) + 1) if count > 0 else []
	var checkpoints: Variant = _checkpoints(params.get("checkpoints"), events.size())
	if checkpoints is Errors.McpError:
		return checkpoints
	var whole: bool = Params.whole(from) == 0 and (count == 0 or Params.whole(to) == count - 1)
	var setup: Dictionary = {
		"timing": timing, "speed": speed, "events": events, "checkpoints": checkpoints,
		"base": [0, 0, 0] if Params.whole(from) == 0 or events.is_empty() else _timing_of(_entry_at(events, 0)),
		"end": [Params.whole(doc.get("frames", 0)), Params.whole(doc.get("physics_ticks", 0)), Params.whole(doc.get("duration_ms", 0))] if whole else [],
	}
	_replaying = true
	if wait != true:
		# Not awaited; through the Callable so no version warns about it.
		_run_replay.call(setup, Callable())
		return {"replaying": true, "events": events.size(), "timing": timing, "speed": speed}
	return await _run_replay(setup, progress)


static func _entry_at(events: Array, index: int) -> Dictionary:
	var pair: Array = events[index]
	return pair[1]


static func _timing_of(entry: Dictionary) -> Array:
	return [Params.whole(entry["frame"]), Params.whole(entry["tick"]), Params.whole(entry["ms"])]


func _run_replay(setup: Dictionary, progress: Callable) -> Dictionary:
	var timing: String = setup["timing"]
	var speed: float = setup["speed"]
	var events: Array = setup["events"]
	var checkpoints: Array = setup["checkpoints"]
	var base: Array = setup["base"]
	var end: Array = setup["end"]
	var main_loop: SceneTree = tree()
	# A faster or slower physics_tick replay runs more or fewer physics ticks
	# per second, each covering the same game time (time_scale scales the
	# step, physics_ticks_per_second the rate), so every tick sees what it
	# saw in the recording.
	var original_scale: float = Engine.time_scale
	var original_ticks: int = Engine.physics_ticks_per_second
	if timing == "physics_tick" and speed != 1.0:
		Engine.time_scale = original_scale * speed
		Engine.physics_ticks_per_second = maxi(1, roundi(original_ticks * speed))
	var op: GameInput.Op = GameInput.Op.new()
	var pressed: Dictionary = {}
	var start_frame: int = Engine.get_process_frames()
	var start_tick: int = Engine.get_physics_frames()
	var start_ms: int = Time.get_ticks_msec()
	var last_progress: int = start_ms
	var sent: int = 0
	var sent_frame: Array[int] = []
	var pending_checks: Array = []
	var results: Array = []
	var tick_end: TickEnd = null
	if timing == "physics_tick":
		tick_end = TickEnd.new()
		var bridge: Node = GameInput.root().get_node_or_null("GodotMcpMaxBridge")
		(bridge if bridge != null else GameInput.root()).add_child(tick_end)
	while true:
		var rel_frame: int = Engine.get_process_frames() - start_frame
		var rel_tick: int = Engine.get_physics_frames() - start_tick
		var rel_ms: float = (Time.get_ticks_msec() - start_ms) * (speed if timing == "time" else 1.0)
		while sent < events.size():
			var entry: Dictionary = events[sent][1]
			var due: Array = _timing_of(entry)
			var ready: bool = false
			match timing:
				"physics_tick":
					ready = rel_tick >= due[1] - base[1]
				"frame":
					ready = rel_frame >= due[0] - base[0] - 1
				_:
					ready = rel_ms >= due[2] - base[2]
			if not ready:
				break
			var event: InputEvent = events[sent][0]
			_track(pressed, event)
			var copy: InputEvent = event.duplicate()
			_input.send(op, copy)
			if event is InputEventMouseMotion or event is InputEventMouseButton:
				var mouse: InputEventMouse = event
				_input.set_pointer(GameInput.root().get_final_transform().affine_inverse() * mouse.position)
			sent_frame.append(Engine.get_process_frames())
			sent += 1
		if tick_end != null:
			Input.flush_buffered_events()
		# Checkpoints: at_event once the event has been delivered, at_ms by
		# the replay's clock.
		for check: Dictionary in checkpoints:
			if check["done"] == true:
				continue
			var reached: bool = false
			if check.has("at_event"):
				var index: int = check["at_event"]
				reached = index < sent and Engine.get_process_frames() > sent_frame[index]
			else:
				reached = rel_ms >= Params.num(check["at_ms"])
			if reached:
				check["done"] = true
				var sample: Dictionary = _sample(check, sent, rel_ms)
				results.append(sample)
				pending_checks.append(sample)
		var done_events: bool = sent >= events.size()
		var checks_left: bool = false
		for check: Dictionary in checkpoints:
			if check["done"] != true:
				checks_left = true
		var end_reached: bool = true
		if done_events and not end.is_empty():
			match timing:
				"physics_tick":
					end_reached = rel_tick >= end[1]
				"frame":
					end_reached = rel_frame >= end[0]
				_:
					end_reached = rel_ms >= end[2]
		if progress.is_valid() and (Time.get_ticks_msec() - last_progress >= PROGRESS_MSEC):
			last_progress = Time.get_ticks_msec()
			progress.call({"append": {"checkpoints": pending_checks}, "set": {"events_replayed": sent}})
			pending_checks = []
		if done_events and end_reached and not checks_left:
			break
		# A checkpoint past the end of the recording is waited for only up to
		# its own time.
		if tick_end != null:
			await tick_end.ended
		else:
			await main_loop.process_frame
	if tick_end != null:
		tick_end.queue_free()
	# Release what the replay left pressed, then let it arrive.
	var released: Array = _release_pressed(pressed, op)
	if op.sent > 0:
		await main_loop.process_frame
	if timing == "physics_tick" and speed != 1.0:
		Engine.time_scale = original_scale
		Engine.physics_ticks_per_second = original_ticks
	_replaying = false
	results.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return Params.whole(a["index"]) < Params.whole(b["index"]))
	return {
		"events_replayed": sent,
		"duration_ms": Time.get_ticks_msec() - start_ms,
		"frames": Engine.get_process_frames() - start_frame,
		"physics_ticks": Engine.get_physics_frames() - start_tick,
		"completed": sent == events.size(),
		"timing": timing,
		"speed": speed,
		"checkpoints": results,
		"released": released,
		"held": _input.held_list(),
	}


func _sample(check: Dictionary, sent: int, rel_ms: float) -> Dictionary:
	var out: Dictionary = {
		"index": check["index"], "node": check["node"], "property": check["property"],
		"frame": Engine.get_process_frames(), "replay_ms": roundi(rel_ms), "events_replayed": sent,
	}
	if check.has("at_ms"):
		out["at_ms"] = check["at_ms"]
	else:
		out["at_event"] = check["at_event"]
	var resolved: Variant = _resolve.call(str(check["node"]), "checkpoints[%d].node" % Params.whole(check["index"]))
	if resolved is Errors.McpError:
		var err: Errors.McpError = resolved
		out["error"] = err.message
		out["value"] = null
		if check.has("equals"):
			out["passed"] = false
		return out
	var node: Node = resolved
	var access: Variant = PropertyAccess.resolve(node, str(check["property"]), "checkpoints[%d].property" % Params.whole(check["index"]))
	if access is Errors.McpError:
		var access_err: Errors.McpError = access
		out["error"] = access_err.message
		out["value"] = null
		if check.has("equals"):
			out["passed"] = false
		return out
	var found: Dictionary = access
	var value: Variant = found["value"]
	out["value"] = VariantCodec.encode(value)
	if check.has("equals"):
		out["equals"] = check["equals"]
		var info: Dictionary = found["info"]
		var parsed: Dictionary = ValueParser.parse_property(check["equals"], info, "equals")
		if parsed.get("ok") != true:
			out["passed"] = false
			out["error"] = ValueParser.to_error(parsed, str(check["property"])).message
		else:
			out["passed"] = GameInput.values_equal(value, parsed["value"])
	return out


## Remembers what an event presses or releases, so the replay can release
## what is still down at its end.
static func _track(pressed: Dictionary, event: InputEvent) -> void:
	var id: String = ""
	if event is InputEventKey:
		var key: InputEventKey = event
		id = "key:%d:%d" % [key.keycode, key.physical_keycode]
	elif event is InputEventMouseButton:
		var button: InputEventMouseButton = event
		if button.button_index >= MOUSE_BUTTON_WHEEL_UP and button.button_index <= MOUSE_BUTTON_WHEEL_RIGHT:
			return
		id = "mouse:%d" % button.button_index
	elif event is InputEventAction:
		var action: InputEventAction = event
		id = "action:%s" % str(action.action)
	elif event is InputEventJoypadButton:
		var joy: InputEventJoypadButton = event
		id = "joy:%d:%d" % [joy.device, joy.button_index]
	elif event is InputEventScreenTouch:
		var touch: InputEventScreenTouch = event
		id = "touch:%d" % touch.index
	else:
		return
	if event.is_pressed():
		pressed[id] = event
	else:
		pressed.erase(id)


func _release_pressed(pressed: Dictionary, op: GameInput.Op) -> Array:
	var released: Array = []
	for id: String in pressed:
		var down: InputEvent = pressed[id]
		var up: InputEvent = down.duplicate()
		if up is InputEventKey:
			var key: InputEventKey = up
			key.pressed = false
			key.unicode = 0
			key.echo = false
			released.append(OS.get_keycode_string(key.keycode) if key.keycode != KEY_NONE else OS.get_keycode_string(key.physical_keycode))
		elif up is InputEventMouseButton:
			var button: InputEventMouseButton = up
			button.pressed = false
			button.double_click = false
			var no_buttons: int = 0
			button.button_mask = no_buttons as MouseButtonMask
			released.append("mouse %s" % str(InputEvents.button_name(button.button_index)))
		elif up is InputEventAction:
			var action: InputEventAction = up
			action.pressed = false
			action.strength = 0.0
			released.append("action %s" % str(action.action))
		elif up is InputEventJoypadButton:
			var joy: InputEventJoypadButton = up
			joy.pressed = false
			joy.pressure = 0.0
			released.append("joypad %s" % str(InputEvents.joy_button_name(joy.button_index)))
		elif up is InputEventScreenTouch:
			var touch: InputEventScreenTouch = up
			touch.pressed = false
			released.append("touch %d" % touch.index)
		_input.send(op, up)
	pressed.clear()
	return released
