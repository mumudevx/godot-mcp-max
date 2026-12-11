extends RefCounted
## Input simulation inside the game: simulate_key, simulate_mouse_click,
## simulate_mouse_move, simulate_action and simulate_sequence, game side.
##
## Events go through Input.parse_input_event(), the path the platform's own
## events take (verified on Godot 4.7.2, headless and windowed): they update
## the Input state (is_action_pressed, is_action_just_pressed, get_vector,
## is_key_pressed, ...) and reach _input, _gui_input and _unhandled_input.
## Input buffers them (use_accumulated_input), so an event sent in frame N is
## delivered at the start of frame N + 1; every command waits for that frame
## before it answers, so what it sent has arrived when the reply does.
##
## Positions are viewport coordinates (the coordinates of Controls outside a
## CanvasLayer offset, and of get_viewport().get_mouse_position() headless).
## Events carry window coordinates, which the root window turns back into
## viewport coordinates with its stretch transform; the commands send
## root.get_final_transform() * position, so the game sees exactly the
## position asked for under every stretch mode and window size.
##
## No event moves the real mouse pointer (warp_mouse is never called). A
## windowed game's get_mouse_position() keeps reporting the real pointer;
## events carry the simulated position.
##
## Presses stay held only with hold: true (or action "press"); everything a
## command presses otherwise is released before it answers, and the timing
## runs inside the game, so a client that disconnects or a call that times
## out on the editor side still gets its release. Held inputs are released
## by release_all, when the bridge leaves the tree, and by the editor plugin
## when it is disabled or its last client disconnects.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const InputEvents := preload("res://addons/godot_mcp_max/core/input_events.gd")
const PropertyAccess := preload("res://addons/godot_mcp_max/core/property_access.gd")
const GameCapture := preload("res://addons/godot_mcp_max/runtime/game_capture.gd")

const KEY_MODES: PackedStringArray = ["tap", "press", "release"]
const CLICK_MODES: PackedStringArray = ["click", "press", "release"]
const MAX_DURATION_MS: int = 60000
const MAX_FRAMES: int = 3600
const MAX_TEXT: int = 1000
const MAX_MOVE_STEPS: int = 1000
const MAX_STEPS: int = 500
const MAX_WAIT_FOR_MS: int = 60000
const CAPTURE_DIR: String = "res://.godot/mcp_max/captures"
const STEP_KINDS: PackedStringArray = ["key", "click", "move", "wait_ms", "wait_frames", "wait_for", "screenshot", "action"]
const WHEEL_BUTTONS: Array[int] = [MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN, MOUSE_BUTTON_WHEEL_LEFT, MOUSE_BUTTON_WHEEL_RIGHT]
## Meta set on every event the tools send, so a recording can tell simulated
## events from device events.
const SIMULATED_META: StringName = &"_godot_mcp_max_simulated"

## What a command sent and pressed.
class Op:
	extends RefCounted
	var sent: int = 0
	## Held ids this operation pressed.
	var pressed: PackedStringArray = PackedStringArray()

## Node lookup and waiting live in game_commands.gd, which owns this object.
var _commands: Object = null
var _capture: GameCapture = null
## Held inputs by id ("key:W", "mouse:left", "action:jump"): {"label",
## "release": Array of events that release it}.
var _held: Dictionary = {}
## Ids in the order they were pressed.
var _held_order: PackedStringArray = PackedStringArray()
## The simulated pointer, in viewport coordinates; null until first used.
var _pointer: Variant = null
## Mouse buttons held by simulated events (MouseButtonMask bits).
var _mask: int = 0
var _counter: int = 0


func _init(commands: Object, capture: GameCapture) -> void:
	_commands = commands
	_capture = capture


static func tree() -> SceneTree:
	return Engine.get_main_loop() as SceneTree


# --- held inputs -------------------------------------------------------------


## Labels of the held inputs, in press order ("W", "Shift", "mouse left",
## "action jump").
func held_list() -> Array:
	var out: Array = []
	for id: String in _held_order:
		var entry: Dictionary = _held[id]
		out.append(entry["label"])
	return out


func _hold(op: Op, id: String, label: String, release: Array[InputEvent]) -> void:
	if not _held.has(id):
		_held_order.append(id)
	_held[id] = {"label": label, "release": release}
	if not op.pressed.has(id):
		op.pressed.append(id)


func _forget(id: String) -> void:
	_held.erase(id)
	var index: int = _held_order.find(id)
	if index >= 0:
		_held_order.remove_at(index)


## Releases one held input. Returns true when it was held.
func _release_id(op: Op, id: String) -> bool:
	if not _held.has(id):
		return false
	var entry: Dictionary = _held[id]
	_forget(id)
	var events: Array = entry["release"]
	for event: InputEvent in events:
		if event is InputEventMouseButton:
			var button: InputEventMouseButton = event
			_mask &= ~_mask_bit(button.button_index)
			button.button_mask = _mask
		_send(op, event)
	return true


## Releases everything held, newest first. Returns the released labels.
func release_all(op: Op = null) -> Array:
	var used: Op = op if op != null else Op.new()
	var released: Array = []
	var ids: PackedStringArray = _held_order.duplicate()
	ids.reverse()
	for id: String in ids:
		var entry: Dictionary = _held[id]
		released.append(entry["label"])
		_release_id(used, id)
	return released


## release_all as a command: {"released", "events_sent", "held"}.
func release_all_command(_params: Dictionary) -> Variant:
	var op: Op = Op.new()
	var released: Array = release_all(op)
	if op.sent > 0:
		await tree().process_frame
	return {"released": released, "events_sent": op.sent, "held": held_list()}


func _send(op: Op, event: InputEvent) -> void:
	event.set_meta(SIMULATED_META, true)
	Input.parse_input_event(event)
	op.sent += 1


## Sends an event on the one path every simulated input takes (replays and
## movement use it too).
func send(op: Op, event: InputEvent) -> void:
	_send(op, event)


## Moves the simulated pointer's remembered position (viewport coordinates)
## without sending anything, after a replay moved it.
func set_pointer(position: Vector2) -> void:
	_pointer = position


## Presses an input map action and keeps it held (released by release_all
## and when the game stops), or changes the strength of a held one.
func hold_action(op: Op, name: String, strength: float = 1.0) -> void:
	_send(op, _action_event(name, true, strength))
	var release: Array[InputEvent] = [_action_event(name, false, 0.0)]
	_hold(op, "action:" + name, "action " + name, release)


## Releases an action held by hold_action. Returns true when it was held.
func release_action(op: Op, name: String) -> bool:
	return _release_id(op, "action:" + name)


## Releases what op pressed and still holds. Returns the released labels.
func release_pressed_by(op: Op, into: Op = null) -> Array:
	var used: Op = into if into != null else Op.new()
	var released: Array = []
	var ids: PackedStringArray = op.pressed.duplicate()
	ids.reverse()
	for id: String in ids:
		if _held.has(id):
			var entry: Dictionary = _held[id]
			released.append(entry["label"])
			_release_id(used, id)
	if into == null and used.sent > 0:
		op.sent += used.sent
	return released


## Equality for waiting and checks: floats and float vectors compare
## approximately.
static func values_equal(a: Variant, b: Variant) -> bool:
	if (a is float or a is int) and (b is float or b is int):
		return is_equal_approx(Params.num(a), Params.num(b))
	if typeof(a) != typeof(b):
		if (a is String or a is StringName) and (b is String or b is StringName):
			return str(a) == str(b)
		return false
	match typeof(a):
		TYPE_VECTOR2:
			var v2: Vector2 = a
			var w2: Vector2 = b
			return v2.is_equal_approx(w2)
		TYPE_VECTOR3:
			var v3: Vector3 = a
			var w3: Vector3 = b
			return v3.is_equal_approx(w3)
		TYPE_VECTOR4:
			var v4: Vector4 = a
			var w4: Vector4 = b
			return v4.is_equal_approx(w4)
		TYPE_COLOR:
			var c: Color = a
			var d: Color = b
			return c.is_equal_approx(d)
	return PropertyAccess.same_value(a, b)


## Waits until the events sent so far have been delivered.
static func _deliver(op: Op) -> void:
	if op.sent > 0:
		await tree().process_frame


## Waits while a tap holds its press: for frames process frames, for
## duration_ms milliseconds (at least one frame), or by default for the
## shortest hold that _process and _physics_process both see as pressed (at
## least two process frames and one physics frame after the press).
static func _hold_wait(frames: int, duration_ms: int) -> void:
	var main_loop: SceneTree = tree()
	var start_frame: int = Engine.get_process_frames()
	var start_physics: int = Engine.get_physics_frames()
	if frames > 0:
		while Engine.get_process_frames() < start_frame + frames:
			await main_loop.process_frame
		return
	if duration_ms > 0:
		var started: int = Time.get_ticks_msec()
		await main_loop.process_frame
		while Time.get_ticks_msec() - started < duration_ms:
			await main_loop.process_frame
		return
	while Engine.get_process_frames() < start_frame + 2 or Engine.get_physics_frames() <= start_physics:
		await main_loop.process_frame


## The timing of a tap: {"frames", "duration_ms"} or an error.
static func _timing(params: Dictionary) -> Variant:
	var frames: Variant = Params.optional_int(params, "frames", 0, 0, MAX_FRAMES)
	if frames is Errors.McpError:
		return frames
	var duration: Variant = Params.optional_int(params, "duration_ms", 0, 0, MAX_DURATION_MS)
	if duration is Errors.McpError:
		return duration
	if Params.whole(frames) > 0 and Params.whole(duration) > 0:
		return Errors.invalid_params("Pass frames or duration_ms, not both.")
	return {"frames": frames, "duration_ms": duration}


# --- coordinates ---------------------------------------------------------------


static func root() -> Window:
	return tree().root


## Window coordinates of a viewport position (see the top of this file).
static func to_window(position: Vector2) -> Vector2:
	return root().get_final_transform() * position


static func _rounded(v: Vector2) -> Array:
	return [snappedf(v.x, 0.01), snappedf(v.y, 0.01)]


static func viewport_size() -> Vector2:
	return root().get_visible_rect().size


func pointer() -> Vector2:
	if _pointer is Vector2:
		var known: Vector2 = _pointer
		return known
	return viewport_size() / 2.0


## A position parameter ([x, y]) as a Vector2, or an error.
static func _vector(value: Variant, key: String) -> Variant:
	if value is Array:
		var arr: Array = value
		if arr.size() == 2 and (arr[0] is float or arr[0] is int) and (arr[1] is float or arr[1] is int):
			return Vector2(Params.num(arr[0]), Params.num(arr[1]))
	if value is Dictionary:
		var dict: Dictionary = value
		if (dict.get("x") is float or dict.get("x") is int) and (dict.get("y") is float or dict.get("y") is int):
			return Vector2(Params.num(dict["x"]), Params.num(dict["y"]))
	return Errors.invalid_params("%s must be [x, y] in viewport coordinates." % key)


static func _outside(point: Vector2, key: String, extra: Dictionary = {}) -> Variant:
	var rect: Rect2 = root().get_visible_rect()
	if rect.has_point(point):
		return null
	var data: Dictionary = {"position": _rounded(point), "viewport_size": _rounded(rect.size)}
	data.merge(extra)
	return Errors.invalid_params(
		"%s %s is outside the viewport (%s x %s)." % [key, str(_rounded(point)), snappedf(rect.size.x, 0.01), snappedf(rect.size.y, 0.01)],
		"Positions are viewport coordinates from [0, 0] to the viewport size.",
		data
	)


## The screen point of a node in viewport coordinates: {"position": Vector2,
## "node": absolute path, "rect"?} or an error when it is hidden, off
## screen, in a SubViewport or has no position.
func node_point(path_text: String, key: String = "node") -> Variant:
	var resolved: Variant = _commands.call("resolve_node", path_text, key)
	if resolved is Errors.McpError:
		return resolved
	var node: Node = resolved
	var absolute: String = str(node.get_path())
	if node.get_viewport() != root():
		return Errors.invalid_params(
			"%s is inside a SubViewport (%s); its screen position is not known to the root viewport." % [absolute, str(node.get_viewport().get_path())],
			"Pass position in the root viewport's coordinates instead."
		)
	var point: Vector2 = Vector2.ZERO
	var rect: Rect2 = Rect2()
	if node is Control:
		var control: Control = node
		if not control.is_visible_in_tree():
			return Errors.invalid_params("%s is hidden (not visible in the tree)." % absolute, "Show it first, or click a position.", {"node": absolute})
		var xform: Transform2D = control.get_global_transform_with_canvas()
		rect = xform * Rect2(Vector2.ZERO, control.size)
		point = xform * (control.size / 2.0)
	elif node is CanvasItem:
		var item: CanvasItem = node
		if not item.is_visible_in_tree():
			return Errors.invalid_params("%s is hidden (not visible in the tree)." % absolute, "Show it first, or click a position.", {"node": absolute})
		point = item.get_global_transform_with_canvas().origin
		rect = Rect2(point, Vector2.ZERO)
	elif node is Node3D:
		var spatial: Node3D = node
		if not spatial.is_visible_in_tree():
			return Errors.invalid_params("%s is hidden (not visible in the tree)." % absolute, "Show it first, or click a position.", {"node": absolute})
		var camera: Camera3D = node.get_viewport().get_camera_3d()
		if camera == null:
			return Errors.invalid_params("%s is a 3D node, but the viewport has no current Camera3D to see it through." % absolute)
		if camera.is_position_behind(spatial.global_position):
			return Errors.invalid_params(
				"%s is behind the camera %s, so it is not on screen." % [absolute, str(camera.get_path())],
				"Turn the camera towards it first, or click a position.",
				{"node": absolute, "viewport_size": _rounded(viewport_size())}
			)
		point = camera.unproject_position(spatial.global_position)
		rect = Rect2(point, Vector2.ZERO)
	else:
		return Errors.invalid_params(
			"%s is a %s, which has no position on screen." % [absolute, node.get_class()],
			"Target a Control, a 2D node or a 3D node, or pass position."
		)
	var visible: Rect2 = root().get_visible_rect()
	if not visible.has_point(point):
		return Errors.invalid_params(
			"%s is off screen: its centre %s is outside the viewport (%s x %s)." % [absolute, str(_rounded(point)), snappedf(visible.size.x, 0.01), snappedf(visible.size.y, 0.01)],
			"Scroll or move the camera so it is visible, or click a position.",
			{"node": absolute, "position": _rounded(point), "rect": [snappedf(rect.position.x, 0.01), snappedf(rect.position.y, 0.01), snappedf(rect.size.x, 0.01), snappedf(rect.size.y, 0.01)], "viewport_size": _rounded(visible.size)}
		)
	return {"position": point, "node": absolute}


## The point a click or move goes to (position or node), resolved now.
func _target_point(plan: Dictionary, key: String) -> Variant:
	if plan.get("node") is String:
		return node_point(str(plan["node"]), "node")
	var point: Vector2 = plan["position"]
	var outside: Variant = _outside(point, key)
	if outside is Errors.McpError:
		return outside
	return {"position": point}


# --- events --------------------------------------------------------------------


static func _mask_bit(index: int) -> int:
	if WHEEL_BUTTONS.has(index):
		return 0
	return 1 << (index - 1)


func _motion(position: Vector2, relative: Vector2, mods: Dictionary) -> InputEventMouseMotion:
	var event: InputEventMouseMotion = InputEventMouseMotion.new()
	var window: Vector2 = to_window(position)
	event.position = window
	event.global_position = window
	var scaled: Vector2 = root().get_final_transform().basis_xform(relative)
	event.relative = scaled
	event.screen_relative = scaled
	event.velocity = scaled * 60.0
	event.screen_velocity = scaled * 60.0
	event.button_mask = _mask as MouseButtonMask
	InputEvents.apply_modifiers(event, mods)
	return event


func _button(index: int, pressed: bool, position: Vector2, mods: Dictionary, double: bool = false) -> InputEventMouseButton:
	var event: InputEventMouseButton = InputEventMouseButton.new()
	event.button_index = index as MouseButton
	event.pressed = pressed
	event.double_click = double
	event.factor = 1.0
	if pressed:
		_mask |= _mask_bit(index)
	else:
		_mask &= ~_mask_bit(index)
	event.button_mask = _mask as MouseButtonMask
	var window: Vector2 = to_window(position)
	event.position = window
	event.global_position = window
	InputEvents.apply_modifiers(event, mods)
	return event


func _move_pointer(op: Op, to: Vector2, mods: Dictionary) -> void:
	var from: Vector2 = pointer()
	_pointer = to
	_send(op, _motion(to, to - from, mods))


# --- simulate_key ---------------------------------------------------------------


## {"text"} or {"label", "keycode", "physical_keycode", "unicode",
## "modifiers", "mode", "frames", "duration_ms", "hold"}, or an error.
static func parse_key(params: Dictionary) -> Variant:
	var mode: Variant = Params.optional_enum(params, "action", "tap", KEY_MODES)
	if mode is Errors.McpError:
		return mode
	var timing: Variant = _timing(params)
	if timing is Errors.McpError:
		return timing
	var hold: Variant = Params.optional_bool(params, "hold", false)
	if hold is Errors.McpError:
		return hold
	var mods_param: Variant = InputEvents.parse_modifiers(params.get("modifiers"))
	if mods_param is Errors.McpError:
		return mods_param
	var extra: Dictionary = mods_param
	var text_param: Variant = params.get("text")
	if text_param != null:
		if not text_param is String or str(text_param).is_empty():
			return Errors.invalid_params("text must be a non-empty string.")
		if params.get("key") != null:
			return Errors.invalid_params("Pass key or text, not both.")
		var text: String = text_param
		if text.length() > MAX_TEXT:
			return Errors.invalid_params("text may be at most %d characters." % MAX_TEXT)
		return {"text": text, "modifiers": extra}
	var key_param: Variant = params.get("key")
	var plan: Dictionary = {"mode": mode, "hold": hold, "frames": timing["frames"], "duration_ms": timing["duration_ms"]}
	if key_param is String:
		var combo: Variant = InputEvents.parse_combo(str(key_param), "key")
		if combo is Errors.McpError:
			return combo
		var info: Dictionary = combo
		var code: Key = info["keycode"]
		var combo_mods: Dictionary = info["modifiers"]
		var mods: Dictionary = InputEvents.merge_modifiers(combo_mods, extra)
		var shifted: bool = mods["shift"] == true
		plan["keycode"] = code
		plan["physical_keycode"] = code
		plan["modifiers"] = mods
		plan["unicode"] = InputEvents.unicode_for(code, shifted)
		plan["label"] = InputEvents.combo_label(code, mods)
		return plan
	if key_param is Dictionary:
		var dict: Dictionary = key_param
		var codes: Dictionary = {}
		for field: String in ["keycode", "physical_keycode"]:
			var raw: Variant = dict.get(field)
			if raw == null:
				continue
			var code: Key = KEY_NONE
			if raw is int or raw is float:
				code = int(Params.num(raw)) as Key
			elif raw is String:
				code = InputEvents.keycode_of(str(raw))
			if code == KEY_NONE:
				var suggestions: Array = InputEvents.suggest_keys(str(raw))
				return Errors.invalid_params("key.%s: %s is not a key." % [field, str(raw)], "Did you mean %s?" % ", ".join(PackedStringArray(suggestions)) if not suggestions.is_empty() else "", {"suggestions": suggestions})
			codes[field] = code
		var unicode: int = 0
		var raw_unicode: Variant = dict.get("unicode")
		if raw_unicode is String and str(raw_unicode).length() == 1:
			unicode = str(raw_unicode).unicode_at(0)
		elif raw_unicode is int or raw_unicode is float:
			unicode = int(Params.num(raw_unicode))
		elif raw_unicode != null:
			return Errors.invalid_params("key.unicode must be a character or its code.")
		if codes.is_empty() and unicode == 0:
			return Errors.invalid_params("key needs keycode, physical_keycode or unicode.")
		var keycode: Key = codes.get("keycode", codes.get("physical_keycode", KEY_NONE))
		var physical: Key = codes.get("physical_keycode", codes.get("keycode", KEY_NONE))
		plan["keycode"] = keycode
		plan["physical_keycode"] = physical
		plan["modifiers"] = extra
		var extra_shift: bool = extra["shift"] == true
		plan["unicode"] = unicode if unicode != 0 else InputEvents.unicode_for(keycode, extra_shift)
		plan["label"] = InputEvents.combo_label(keycode, extra) if keycode != KEY_NONE else "U+%04X" % unicode
		return plan
	return Errors.invalid_params(
		"Pass key (a key name such as \"W\", \"Space\" or \"Shift+A\", or {\"keycode\", \"physical_keycode\", \"unicode\"}) or text.",
		"",
		{"examples": ["W", "Space", "Escape", "Shift+A"]}
	)


static func _key_event(keycode: Key, physical: Key, unicode: int, pressed: bool, mods: Dictionary) -> InputEventKey:
	var event: InputEventKey = InputEventKey.new()
	event.keycode = keycode
	event.physical_keycode = physical
	event.key_label = keycode
	event.pressed = pressed
	if pressed:
		event.unicode = unicode
	InputEvents.apply_modifiers(event, mods)
	return event


## Input map actions an event matches.
static func actions_of(event: InputEvent) -> Array:
	var out: Array = []
	for action: StringName in InputMap.get_actions():
		if InputMap.event_is_action(event, action):
			out.append(str(action))
	out.sort()
	return out


func run_key(plan: Dictionary, op: Op) -> Variant:
	if plan.has("text"):
		return await _type_text(plan, op)
	var keycode: Key = plan["keycode"]
	var physical: Key = plan["physical_keycode"]
	var unicode: int = plan["unicode"]
	var mods: Dictionary = plan["modifiers"]
	var mode: String = plan["mode"]
	var label: String = plan["label"]
	var key_name: String = OS.get_keycode_string(keycode) if keycode != KEY_NONE else label
	var id: String = "key:" + key_name
	var press: InputEventKey = _key_event(keycode, physical, unicode, true, mods)
	var result: Dictionary = {"key": label, "actions_triggered": actions_of(press), "frame": Engine.get_process_frames()}
	# Modifier keys go down before the key and up after it.
	var modifier_names: Array = InputEvents.modifier_list(mods)
	if mode == "release":
		var was_held: bool = _release_id(op, id)
		if not was_held:
			_send(op, _key_event(keycode, physical, 0, false, mods))
		for i: int in range(modifier_names.size() - 1, -1, -1):
			var name: String = modifier_names[i]
			if not _release_id(op, "key:" + OS.get_keycode_string(InputEvents.MODIFIER_KEYS[name])):
				_send(op, _key_event(InputEvents.MODIFIER_KEYS[name], InputEvents.MODIFIER_KEYS[name], 0, false, {}))
		result["was_held"] = was_held
	else:
		var down: Dictionary = {"shift": false, "ctrl": false, "alt": false, "meta": false}
		var releases: Array[Array] = []
		for name: String in modifier_names:
			down[name] = true
			var mod_key: Key = InputEvents.MODIFIER_KEYS[name]
			_send(op, _key_event(mod_key, mod_key, 0, true, down))
			var up: Dictionary = down.duplicate()
			up[name] = false
			releases.append([OS.get_keycode_string(mod_key), _key_event(mod_key, mod_key, 0, false, up)])
		_send(op, press)
		var key_release: InputEventKey = _key_event(keycode, physical, 0, false, mods)
		if mode == "press" or plan["hold"] == true:
			var single: Array[InputEvent] = [key_release]
			_hold(op, id, key_name, single)
			for pair: Array in releases:
				var mod_release: Array[InputEvent] = [pair[1]]
				_hold(op, "key:" + str(pair[0]), str(pair[0]), mod_release)
		else:
			await _hold_wait(Params.whole(plan["frames"]), Params.whole(plan["duration_ms"]))
			_send(op, key_release)
			for i: int in range(releases.size() - 1, -1, -1):
				var pair: Array = releases[i]
				var mod_up: InputEvent = pair[1]
				_send(op, mod_up)
	await _deliver(op)
	result["events_sent"] = op.sent
	result["held"] = held_list()
	return result


func _type_text(plan: Dictionary, op: Op) -> Variant:
	var text: String = plan["text"]
	var extra: Dictionary = plan["modifiers"]
	var triggered: Array = []
	for i: int in text.length():
		var character: String = text[i]
		var code: int = character.unicode_at(0)
		var keycode: Key = KEY_NONE
		var upper: String = character.to_upper()
		if upper.length() == 1 and ((upper >= "A" and upper <= "Z") or (upper >= "0" and upper <= "9")):
			keycode = OS.find_keycode_from_string(upper)
		elif character == " ":
			keycode = KEY_SPACE
		elif character == "\n":
			keycode = KEY_ENTER
			code = 0
		elif character == "\t":
			keycode = KEY_TAB
			code = 0
		var mods: Dictionary = extra.duplicate()
		if character != character.to_lower():
			mods["shift"] = true
		var press: InputEventKey = _key_event(keycode, keycode, code, true, mods)
		# A typed key is a real key press: a Space also triggers the actions
		# bound to Space (jump, ui_accept), as a keyboard would.
		for action: String in actions_of(press):
			if not triggered.has(action):
				triggered.append(action)
		_send(op, press)
		_send(op, _key_event(keycode, keycode, 0, false, mods))
	await _deliver(op)
	triggered.sort()
	return {"text": text, "events_sent": op.sent, "held": held_list(), "actions_triggered": triggered, "frame": Engine.get_process_frames()}


# --- simulate_mouse_click -----------------------------------------------------------


## The position or node of a click or move: adds "position" (Vector2) or
## "node" (text) to plan; returns null or an error. required: one of them
## must be given.
static func _parse_target(params: Dictionary, plan: Dictionary, required: bool) -> Variant:
	var has_position: bool = params.get("position") != null
	var has_node: bool = params.get("node") != null
	if has_position and has_node:
		return Errors.invalid_params("Pass position or node, not both.")
	if has_position:
		var point: Variant = _vector(params["position"], "position")
		if point is Errors.McpError:
			return point
		plan["position"] = point
	elif has_node:
		if not params["node"] is String or str(params["node"]).strip_edges().is_empty():
			return Errors.invalid_params("node must be a node path.")
		plan["node"] = str(params["node"]).strip_edges()
	elif required:
		return Errors.invalid_params("Pass position ([x, y] in viewport coordinates) or node (a node path).")
	return null


static func _button_index(value: Variant, key: String) -> Variant:
	var name: String = "left"
	if value != null:
		if not value is String or not InputEvents.MOUSE_BUTTONS.has(str(value)):
			return Errors.invalid_params("%s must be one of: %s." % [key, ", ".join(PackedStringArray(InputEvents.MOUSE_BUTTONS.keys()))])
		name = value
	return name


static func parse_click(params: Dictionary) -> Variant:
	var mode: Variant = Params.optional_enum(params, "action", "click", CLICK_MODES)
	if mode is Errors.McpError:
		return mode
	var button: Variant = _button_index(params.get("button"), "button")
	if button is Errors.McpError:
		return button
	var double: Variant = Params.optional_bool(params, "double", false)
	if double is Errors.McpError:
		return double
	var mods: Variant = InputEvents.parse_modifiers(params.get("modifiers"))
	if mods is Errors.McpError:
		return mods
	var timing: Variant = _timing(params)
	if timing is Errors.McpError:
		return timing
	var hold: Variant = Params.optional_bool(params, "hold", false)
	if hold is Errors.McpError:
		return hold
	if hold == true and mode == "click":
		mode = "press"
	var plan: Dictionary = {"mode": mode, "button": button, "double": double, "modifiers": mods, "frames": timing["frames"], "duration_ms": timing["duration_ms"]}
	var needs_target: bool = mode != "release"
	var target: Variant = _parse_target(params, plan, needs_target)
	if target is Errors.McpError:
		return target
	if double == true and mode != "click":
		return Errors.invalid_params("double needs action click (and no hold).")
	return plan


func run_click(plan: Dictionary, op: Op) -> Variant:
	var point: Vector2 = pointer()
	var node_path: Variant = null
	if plan.has("position") or plan.has("node"):
		var target: Variant = _target_point(plan, "position")
		if target is Errors.McpError:
			return target
		var found: Dictionary = target
		point = found["position"]
		node_path = found.get("node")
	var name: String = plan["button"]
	var index: int = InputEvents.MOUSE_BUTTONS[name]
	var mods: Dictionary = plan["modifiers"]
	var mode: String = plan["mode"]
	var id: String = "mouse:" + name
	var has_target: bool = plan.has("position") or plan.has("node")
	if mode != "release" or (has_target and not pointer().is_equal_approx(point)):
		_move_pointer(op, point, mods)
	var result: Dictionary = {"position": _rounded(point), "button": name, "frame": Engine.get_process_frames()}
	if node_path != null:
		result["node"] = node_path
	if WHEEL_BUTTONS.has(index):
		if mode != "release":
			_send(op, _button(index, true, point, mods))
			_send(op, _button(index, false, point, mods))
	elif mode == "release":
		if not _release_id(op, id):
			_send(op, _button(index, false, point, mods))
	elif mode == "press":
		_send(op, _button(index, true, point, mods))
		var release: Array[InputEvent] = [_released_button(index, point, mods)]
		_hold(op, id, "mouse " + name, release)
	else:
		_send(op, _button(index, true, point, mods))
		await _hold_wait(Params.whole(plan["frames"]), Params.whole(plan["duration_ms"]))
		_send(op, _button(index, false, point, mods))
		if plan["double"] == true:
			await tree().process_frame
			_send(op, _button(index, true, point, mods, true))
			await _hold_wait(Params.whole(plan["frames"]), Params.whole(plan["duration_ms"]))
			_send(op, _button(index, false, point, mods))
	await _deliver(op)
	var hovered: Control = root().gui_get_hovered_control()
	if hovered != null:
		result["target"] = {"path": str(hovered.get_path()), "type": hovered.get_class()}
	result["events_sent"] = op.sent
	result["held"] = held_list()
	return result


## A release event for a held button; its mask is set when it is sent.
func _released_button(index: int, point: Vector2, mods: Dictionary) -> InputEventMouseButton:
	var event: InputEventMouseButton = InputEventMouseButton.new()
	event.button_index = index as MouseButton
	event.pressed = false
	event.factor = 1.0
	var window: Vector2 = to_window(point)
	event.position = window
	event.global_position = window
	InputEvents.apply_modifiers(event, mods)
	return event


# --- simulate_mouse_move --------------------------------------------------------------


static func parse_move(params: Dictionary) -> Variant:
	var plan: Dictionary = {}
	var target: Variant = _parse_target(params, plan, false)
	if target is Errors.McpError:
		return target
	if params.get("relative") != null:
		if plan.has("position") or plan.has("node"):
			return Errors.invalid_params("Pass one of position, node and relative.")
		var relative: Variant = _vector(params["relative"], "relative")
		if relative is Errors.McpError:
			return relative
		plan["relative"] = relative
	elif not plan.has("position") and not plan.has("node"):
		return Errors.invalid_params("Pass position or node (where to move to), or relative ([dx, dy], for mouse-look).")
	var duration: Variant = Params.optional_int(params, "duration_ms", 0, 0, MAX_DURATION_MS)
	if duration is Errors.McpError:
		return duration
	var steps: Variant = Params.optional_int(params, "steps", 0, 0, MAX_MOVE_STEPS)
	if steps is Errors.McpError:
		return steps
	var buttons: Array = []
	var raw_buttons: Variant = params.get("buttons")
	if raw_buttons != null:
		if not raw_buttons is Array:
			return Errors.invalid_params("buttons must be a list such as [\"left\"].")
		var list: Array = raw_buttons
		for item: Variant in list:
			var name: Variant = _button_index(item, "buttons")
			if name is Errors.McpError:
				return name
			if WHEEL_BUTTONS.has(InputEvents.MOUSE_BUTTONS[str(name)]):
				return Errors.invalid_params("buttons: %s cannot be held." % str(name))
			if not buttons.has(name):
				buttons.append(name)
	var mods: Variant = InputEvents.parse_modifiers(params.get("modifiers"))
	if mods is Errors.McpError:
		return mods
	var hold: Variant = Params.optional_bool(params, "hold", false)
	if hold is Errors.McpError:
		return hold
	var step_count: int = Params.whole(steps)
	if step_count == 0:
		step_count = maxi(1, roundi(Params.whole(duration) / (1000.0 / 60.0))) if Params.whole(duration) > 0 else 1
	plan["duration_ms"] = duration
	plan["steps"] = step_count
	plan["buttons"] = buttons
	plan["modifiers"] = mods
	plan["hold"] = hold
	return plan


func run_move(plan: Dictionary, op: Op) -> Variant:
	var from: Vector2 = pointer()
	var to: Vector2 = from
	var node_path: Variant = null
	if plan.has("relative"):
		var relative: Vector2 = plan["relative"]
		to = from + relative
	else:
		var target: Variant = _target_point(plan, "position")
		if target is Errors.McpError:
			return target
		var found: Dictionary = target
		to = found["position"]
		node_path = found.get("node")
	var mods: Dictionary = plan["modifiers"]
	var buttons: Array = plan["buttons"]
	var pressed_here: Array = []
	for name: String in buttons:
		var index: int = InputEvents.MOUSE_BUTTONS[name]
		if not _held.has("mouse:" + name):
			_send(op, _button(index, true, from, mods))
			pressed_here.append(name)
	var steps: int = plan["steps"]
	var duration: int = plan["duration_ms"]
	var started: int = Time.get_ticks_msec()
	var previous: Vector2 = from
	for i: int in range(1, steps + 1):
		var point: Vector2 = from.lerp(to, float(i) / steps)
		_send(op, _motion(point, point - previous, mods))
		previous = point
		_pointer = point
		if i < steps:
			if duration > 0:
				var due: int = started + roundi(duration * float(i) / steps)
				while Time.get_ticks_msec() < due:
					await tree().process_frame
			else:
				await tree().process_frame
	_pointer = to
	for name: String in pressed_here:
		var index: int = InputEvents.MOUSE_BUTTONS[name]
		if plan["hold"] == true:
			var release: Array[InputEvent] = [_released_button(index, to, mods)]
			_hold(op, "mouse:" + name, "mouse " + name, release)
		else:
			_send(op, _button(index, false, to, mods))
	await _deliver(op)
	var result: Dictionary = {"from": _rounded(from), "to": _rounded(to), "events_sent": op.sent, "held": held_list(), "frame": Engine.get_process_frames()}
	if node_path != null:
		result["node"] = node_path
	return result


# --- simulate_action ------------------------------------------------------------------


static func parse_action(params: Dictionary) -> Variant:
	var name: Variant = Params.required_string(params, "action")
	if name is Errors.McpError:
		return name
	var raw_strength: Variant = params.get("strength")
	var strength: float = 1.0
	if raw_strength != null:
		if not (raw_strength is float or raw_strength is int):
			return Errors.invalid_params("strength must be a number from 0 to 1.")
		strength = Params.num(raw_strength)
		if strength < 0.0 or strength > 1.0:
			return Errors.invalid_params("strength must be from 0 to 1; got %s." % str(raw_strength))
	var mode: Variant = Params.optional_enum(params, "mode", "tap", KEY_MODES)
	if mode is Errors.McpError:
		return mode
	var timing: Variant = _timing(params)
	if timing is Errors.McpError:
		return timing
	var hold: Variant = Params.optional_bool(params, "hold", false)
	if hold is Errors.McpError:
		return hold
	# Checked here too, so a sequence refuses an unknown action before it runs.
	var missing: Errors.McpError = check_action(str(name).strip_edges())
	if missing != null:
		return missing
	return {"action": str(name).strip_edges(), "strength": strength, "mode": mode, "hold": hold, "frames": timing["frames"], "duration_ms": timing["duration_ms"]}


## not_found with suggestions when the game's InputMap has no such action.
static func check_action(name: String, key: String = "action") -> Errors.McpError:
	if InputMap.has_action(StringName(name)):
		return null
	var names: Array = []
	for action: StringName in InputMap.get_actions():
		names.append(str(action))
	var suggestions: Array = InputEvents.suggest(name, names)
	var hint: String = "List the actions with get_input_actions {\"game\": true}."
	if not suggestions.is_empty():
		hint = "Did you mean %s?" % ", ".join(PackedStringArray(suggestions))
	return Errors.not_found("The game's input map has no action %s (%s)." % [name, key], hint, {"action": name, "suggestions": suggestions})


static func _action_event(name: String, pressed: bool, strength: float) -> InputEventAction:
	var event: InputEventAction = InputEventAction.new()
	event.action = StringName(name)
	event.pressed = pressed
	event.strength = strength if pressed else 0.0
	return event


func run_action(plan: Dictionary, op: Op) -> Variant:
	var name: String = plan["action"]
	var missing: Errors.McpError = check_action(name)
	if missing != null:
		return missing
	var strength: float = plan["strength"]
	var mode: String = plan["mode"]
	var id: String = "action:" + name
	var result: Dictionary = {"action": name, "strength": strength, "frame": Engine.get_process_frames()}
	if mode == "release":
		var was_held: bool = _release_id(op, id)
		if not was_held:
			_send(op, _action_event(name, false, 0.0))
		result["was_held"] = was_held
	else:
		_send(op, _action_event(name, true, strength))
		if mode == "press" or plan["hold"] == true:
			var release: Array[InputEvent] = [_action_event(name, false, 0.0)]
			_hold(op, id, "action " + name, release)
		else:
			await _hold_wait(Params.whole(plan["frames"]), Params.whole(plan["duration_ms"]))
			_send(op, _action_event(name, false, 0.0))
	await _deliver(op)
	result["events_sent"] = op.sent
	result["held"] = held_list()
	return result


# --- single commands ------------------------------------------------------------------


## Handles release_all: true. Returns the released labels, or null when the
## command has nothing else to do and should answer at once.
func _pre_release(params: Dictionary, op: Op) -> Array:
	if params.get("release_all") != true:
		return []
	return release_all(op)


static func _only_release(params: Dictionary, keys: PackedStringArray) -> bool:
	if params.get("release_all") != true:
		return false
	for key: String in keys:
		if params.get(key) != null:
			return false
	return true


func _single(params: Dictionary, main_keys: PackedStringArray, parse: Callable, run: Callable) -> Variant:
	if params.get("release_all") != null and not params.get("release_all") is bool:
		return Errors.invalid_params("release_all must be true or false.")
	if _only_release(params, main_keys):
		return await release_all_command(params)
	var plan: Variant = parse.call(params)
	if plan is Errors.McpError:
		return plan
	var op: Op = Op.new()
	var released: Array = _pre_release(params, op)
	var result: Variant = await run.call(plan, op)
	if result is Dictionary and params.get("release_all") == true:
		var out: Dictionary = result
		out["released"] = released
	return result


func simulate_key(params: Dictionary) -> Variant:
	return await _single(params, ["key", "text"], parse_key, run_key)


func simulate_mouse_click(params: Dictionary) -> Variant:
	# action "click" and button are defaults, not an input of their own.
	var main_keys: PackedStringArray = ["position", "node"]
	if params.get("action") != null and params.get("action") != "click":
		main_keys.append("action")
	return await _single(params, main_keys, parse_click, run_click)


func simulate_mouse_move(params: Dictionary) -> Variant:
	return await _single(params, ["position", "node", "relative"], parse_move, run_move)


func simulate_action(params: Dictionary) -> Variant:
	return await _single(params, ["action"], parse_action, run_action)


# --- simulate_sequence ----------------------------------------------------------------


## Validates every step before anything runs. Returns the list of
## [kind, plan] or an error naming the step.
func parse_steps(params: Dictionary) -> Variant:
	var raw: Variant = params.get("steps")
	if not raw is Array:
		return Errors.invalid_params("steps must be a list of steps.")
	var steps: Array = raw
	if steps.is_empty():
		return Errors.invalid_params("steps must not be empty.")
	if steps.size() > MAX_STEPS:
		return Errors.invalid_params("A sequence may have at most %d steps; got %d." % [MAX_STEPS, steps.size()])
	var plans: Array = []
	for i: int in steps.size():
		var parsed: Variant = _parse_step(steps[i])
		if parsed is Errors.McpError:
			var err: Errors.McpError = parsed
			var data: Dictionary = err.data if err.data is Dictionary else {}
			data["step"] = i
			return Errors.make(err.code, "Step %d: %s" % [i, err.message], err.hint, data)
		plans.append(parsed)
	return plans


func _parse_step(raw: Variant) -> Variant:
	if not raw is Dictionary:
		return Errors.invalid_params("a step must be an object such as {\"key\": \"W\"} or {\"wait_ms\": 100}.")
	var step: Dictionary = raw
	var kind: String = ""
	var kinds: PackedStringArray = PackedStringArray()
	for candidate: String in STEP_KINDS:
		# "action" is also a field of a key step (tap, press, release).
		if step.has(candidate) and not (candidate == "action" and step.has("key")):
			kinds.append(candidate)
	if kinds.size() > 1:
		return Errors.invalid_params("a step does one thing; this one has %s." % ", ".join(kinds), "Split it into one step per kind.")
	if kinds.size() == 1:
		kind = kinds[0]
	match kind:
		"key":
			var plan: Variant = parse_key(step)
			return plan if plan is Errors.McpError else ["key", plan]
		"action":
			var plan: Variant = parse_action(step)
			return plan if plan is Errors.McpError else ["action", plan]
		"click", "move":
			var fields: Variant = step[kind]
			var params: Dictionary = {}
			if fields is Dictionary:
				var given: Dictionary = fields
				params = given.duplicate()
			elif fields is Array:
				params = {"position": fields}
			elif fields is String:
				params = {"node": fields}
			else:
				return Errors.invalid_params("%s must be an object with the fields of simulate_mouse_%s, [x, y] or a node path." % [kind, kind])
			var plan: Variant = parse_click(params) if kind == "click" else parse_move(params)
			return plan if plan is Errors.McpError else [kind, plan]
		"wait_ms":
			var ms: Variant = Params.optional_int(step, "wait_ms", 0, 0, MAX_DURATION_MS)
			return ms if ms is Errors.McpError else ["wait_ms", {"ms": ms}]
		"wait_frames":
			var frames: Variant = Params.optional_int(step, "wait_frames", 0, 0, MAX_FRAMES)
			return frames if frames is Errors.McpError else ["wait_frames", {"frames": frames}]
		"wait_for":
			if not step["wait_for"] is Dictionary:
				return Errors.invalid_params("wait_for must be {\"node\", \"property\"?, \"equals\"?, \"gone\"?, \"timeout_ms\"}.")
			var spec: Dictionary = step["wait_for"]
			var node: Variant = spec.get("node")
			if not node is String or str(node).strip_edges().is_empty():
				return Errors.invalid_params("wait_for.node is required: the node path to wait for.")
			var timeout: Variant = Params.optional_int(spec, "timeout_ms", 5000, 0, MAX_WAIT_FOR_MS)
			if timeout is Errors.McpError:
				return timeout
			var query: Dictionary = {"path": node, "timeout_ms": timeout}
			for field: String in ["property", "equals", "gone"]:
				if spec.has(field):
					query[field] = spec[field]
			return ["wait_for", query]
		"screenshot":
			if step["screenshot"] != true:
				return Errors.invalid_params("screenshot must be true.")
			return ["screenshot", {}]
	return Errors.invalid_params(
		"a step needs one of %s." % ", ".join(STEP_KINDS),
		"For example {\"key\": \"W\", \"frames\": 10}, {\"action\": \"jump\"}, {\"click\": {\"node\": \"UI/Start\"}}, {\"wait_frames\": 30}."
	)


## Upper bound of a sequence's run time in milliseconds, for the editor's
## timeout (frames counted at 15 fps).
static func estimate_ms(plans: Array) -> int:
	var total: int = 0
	for entry: Array in plans:
		var plan: Dictionary = entry[1]
		match str(entry[0]):
			"wait_ms":
				total += Params.whole(plan["ms"])
			"wait_frames":
				total += Params.whole(plan["frames"]) * 67
			"wait_for":
				total += Params.whole(plan["timeout_ms"])
			_:
				total += 200 + Params.whole(plan.get("duration_ms", 0)) + Params.whole(plan.get("frames", 0)) * 67
	return total


## Runs the steps; progress (when valid) is called with each finished step.
func simulate_sequence(params: Dictionary, progress: Callable = Callable()) -> Variant:
	var stop_on_error: Variant = Params.optional_bool(params, "stop_on_error", true)
	if stop_on_error is Errors.McpError:
		return stop_on_error
	var parsed: Variant = parse_steps(params)
	if parsed is Errors.McpError:
		return parsed
	var plans: Array = parsed
	var op: Op = Op.new()
	var released_first: Array = _pre_release(params, op)
	var started: int = Time.get_ticks_msec()
	var start_frame: int = Engine.get_process_frames()
	var results: Array = []
	var screenshots: Array = []
	var completed: bool = true
	for i: int in plans.size():
		var entry: Array = plans[i]
		var kind: String = entry[0]
		var plan: Dictionary = entry[1]
		var step_result: Dictionary = {"index": i, "kind": kind, "at_ms": Time.get_ticks_msec() - started, "frame": Engine.get_process_frames()}
		var outcome: Variant = await _run_step(kind, plan, op)
		if outcome is Errors.McpError:
			var err: Errors.McpError = outcome
			step_result["ok"] = false
			step_result["error"] = err.to_dict()
			completed = false
		else:
			step_result["ok"] = true
			step_result["result"] = outcome
			if kind == "screenshot":
				screenshots.append(outcome)
		results.append(step_result)
		if progress.is_valid():
			progress.call({"append": {"steps": [step_result]}})
		if step_result["ok"] == false and stop_on_error == true:
			break
	# Everything the sequence pressed is released, also after a failure.
	var final_op: Op = Op.new()
	var released: Array = []
	var ids: PackedStringArray = op.pressed.duplicate()
	ids.reverse()
	for id: String in ids:
		if _held.has(id):
			var entry: Dictionary = _held[id]
			released.append(entry["label"])
			_release_id(final_op, id)
	await _deliver(final_op)
	var out: Dictionary = {
		"steps": results,
		"completed": completed and results.size() == plans.size(),
		"held": held_list(),
		"released_at_end": released,
		"duration_ms": Time.get_ticks_msec() - started,
		"frames": Engine.get_process_frames() - start_frame,
		"screenshots": screenshots,
	}
	if params.get("release_all") == true:
		out["released"] = released_first
	return out


func _run_step(kind: String, plan: Dictionary, op: Op) -> Variant:
	var step_op: Op = Op.new()
	var outcome: Variant = null
	match kind:
		"key":
			outcome = await run_key(plan, step_op)
		"action":
			outcome = await run_action(plan, step_op)
		"click":
			outcome = await run_click(plan, step_op)
		"move":
			outcome = await run_move(plan, step_op)
		"wait_ms":
			var until: int = Time.get_ticks_msec() + Params.whole(plan["ms"])
			var frame: int = Engine.get_process_frames()
			while Time.get_ticks_msec() < until:
				await tree().process_frame
			outcome = {"waited_ms": Params.whole(plan["ms"]), "frames": Engine.get_process_frames() - frame}
		"wait_frames":
			var target: int = Engine.get_process_frames() + Params.whole(plan["frames"])
			while Engine.get_process_frames() < target:
				await tree().process_frame
			outcome = {"frames": Params.whole(plan["frames"])}
		"wait_for":
			var waited: Variant = await _commands.call("wait_for_node", plan)
			if waited is Errors.McpError:
				outcome = waited
			else:
				var found: Dictionary = waited
				if found.get("found") != true:
					outcome = Errors.timeout(wait_for_message(plan, found), "", found)
				else:
					outcome = found
		"screenshot":
			outcome = await _screenshot()
	for id: String in step_op.pressed:
		if not op.pressed.has(id):
			op.pressed.append(id)
	op.sent += step_op.sent
	return outcome


## The message of a wait_for step that timed out: what was waited for and
## what was seen ("Hero.jumps did not become 7 within 300 ms (last value
## 1).").
static func wait_for_message(plan: Dictionary, found: Dictionary) -> String:
	var node: String = str(plan["path"])
	var ms: int = Params.whole(plan["timeout_ms"])
	if plan.get("gone") == true:
		return "%s was still there after %d ms." % [node, ms]
	var property: String = str(plan.get("property", "")).strip_edges()
	if property.is_empty():
		return "%s did not appear within %d ms." % [node, ms]
	var wanted: String = show_value(plan.get("equals"))
	if not found.has("path"):
		return "%s.%s did not become %s within %d ms (the node %s does not exist)." % [node, property, wanted, ms, node]
	return "%s.%s did not become %s within %d ms (last value %s)." % [node, property, wanted, ms, show_value(found.get("value"))]


## A short text for a value in a message: whole numbers without ".0",
## strings quoted, anything else as JSON.
static func show_value(value: Variant) -> String:
	if value is float:
		var number: float = value
		if is_finite(number) and number == floorf(number) and absf(number) < 1e15:
			return str(int(number))
		return str(number)
	if value is int:
		return str(value)
	if value is String:
		var text: String = value
		# Encoded vectors and colours ("Vector2(1, 2)") read better unquoted.
		var opening: int = text.find("(")
		if opening > 0 and text.ends_with(")") and text.substr(0, opening).is_valid_ascii_identifier():
			return text
		return JSON.stringify(text)
	return JSON.stringify(value)


## A screenshot step: the frame as a PNG under .godot/mcp_max/captures/.
func _screenshot() -> Variant:
	var grabbed: Variant = await _capture.grab()
	if grabbed is Errors.McpError:
		return grabbed
	var image: Image = grabbed
	var folder: String = ProjectSettings.globalize_path(CAPTURE_DIR).path_join("sequences")
	var made: Error = DirAccess.make_dir_recursive_absolute(folder)
	if made != OK:
		return Errors.internal("Could not create %s: %s." % [folder, error_string(made)])
	_counter += 1
	var name: String = "step_%d_%d_%d.png" % [int(Time.get_unix_time_from_system() * 1000.0), OS.get_process_id(), _counter]
	var absolute: String = folder.path_join(name)
	var scaled: Image = GameCapture.scaled(image, 1280)
	var err: Error = scaled.save_png(absolute)
	if err != OK:
		return Errors.internal("Could not write %s: %s." % [absolute, error_string(err)])
	return {"path": CAPTURE_DIR + "/sequences/" + name, "absolute_path": absolute, "width": scaled.get_width(), "height": scaled.get_height(), "frame": Engine.get_process_frames()}
