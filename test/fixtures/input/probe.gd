extends Node
## Autoload of the input fixture (InputProbe): records every input event the
## game receives in _input, _unhandled_input and the controls' _gui_input,
## and the input state the game reads by polling in _process and
## _physics_process, each with the engine's process and physics frame
## numbers. Tests read events, polls and the counters through the runtime
## tools.

const MAX_ENTRIES: int = 5000

var events: Array[Dictionary] = []
var polls: Array[Dictionary] = []
var button_presses: Dictionary = {}
## Setting this to true makes the game hit a script error on the next frame.
var explode: bool = false:
	set(value):
		explode = value
		if value:
			_explode.call_deferred()
var _last_state: Dictionary = {"process": {}, "physics": {}}


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	process_priority = -1000
	process_physics_priority = -1000


func clear() -> void:
	events.clear()
	polls.clear()
	button_presses.clear()
	_last_state = {"process": {}, "physics": {}}


func _input(event: InputEvent) -> void:
	_record("input", event)


func _unhandled_input(event: InputEvent) -> void:
	_record("unhandled", event)


## Connected to gui_input of the fixture's controls, with the control's name.
func record_gui(event: InputEvent, control_name: String) -> void:
	_record("gui:" + control_name, event)


func record_button(button_name: String) -> void:
	button_presses[button_name] = int(button_presses.get(button_name, 0)) + 1


func _record(where: String, event: InputEvent) -> void:
	if events.size() >= MAX_ENTRIES:
		return
	var entry: Dictionary = {
		"where": where,
		"class": event.get_class(),
		"text": event.as_text(),
		"frame": Engine.get_process_frames(),
		"physics_frame": Engine.get_physics_frames(),
		"msec": Time.get_ticks_msec(),
	}
	if event is InputEventKey:
		var key: InputEventKey = event
		entry["pressed"] = key.pressed
		entry["echo"] = key.echo
		entry["keycode"] = key.keycode
		entry["physical_keycode"] = key.physical_keycode
		entry["unicode"] = key.unicode
		entry["shift"] = key.shift_pressed
		entry["ctrl"] = key.ctrl_pressed
	elif event is InputEventMouseButton:
		var button: InputEventMouseButton = event
		entry["pressed"] = button.pressed
		entry["button"] = button.button_index
		entry["double_click"] = button.double_click
		entry["position"] = [button.position.x, button.position.y]
		entry["global_position"] = [button.global_position.x, button.global_position.y]
		entry["mask"] = button.button_mask
		entry["shift"] = button.shift_pressed
		entry["ctrl"] = button.ctrl_pressed
	elif event is InputEventMouseMotion:
		var motion: InputEventMouseMotion = event
		entry["position"] = [motion.position.x, motion.position.y]
		entry["global_position"] = [motion.global_position.x, motion.global_position.y]
		entry["relative"] = [motion.relative.x, motion.relative.y]
		entry["mask"] = motion.button_mask
	elif event is InputEventAction:
		var action: InputEventAction = event
		entry["pressed"] = action.pressed
		entry["action"] = str(action.action)
		entry["strength"] = action.strength
	elif event is InputEventJoypadButton:
		var joy_button: InputEventJoypadButton = event
		entry["pressed"] = joy_button.pressed
		entry["button"] = joy_button.button_index
	elif event is InputEventJoypadMotion:
		var joy_motion: InputEventJoypadMotion = event
		entry["axis"] = joy_motion.axis
		entry["axis_value"] = joy_motion.axis_value
	elif event is InputEventScreenTouch:
		var touch: InputEventScreenTouch = event
		entry["pressed"] = touch.pressed
		entry["position"] = [touch.position.x, touch.position.y]
	events.append(entry)


func _process(_delta: float) -> void:
	_poll("process")


func _physics_process(_delta: float) -> void:
	_poll("physics")


## The input state a game reads by polling.
func state() -> Dictionary:
	var viewport: Viewport = get_viewport()
	var mouse: Vector2 = viewport.get_mouse_position()
	var global_mouse: Vector2 = viewport.get_canvas_transform().affine_inverse() * mouse
	var vector: Vector2 = Input.get_vector("move_left", "move_right", "move_up", "move_down")
	return {
		"jump": Input.is_action_pressed("jump"),
		"jump_just_pressed": Input.is_action_just_pressed("jump"),
		"jump_just_released": Input.is_action_just_released("jump"),
		"jump_strength": Input.get_action_strength("jump"),
		"fire": Input.is_action_pressed("fire"),
		"axis": Input.get_axis("move_left", "move_right"),
		"vector": [vector.x, vector.y],
		"key_w": Input.is_key_pressed(KEY_W),
		"physical_w": Input.is_physical_key_pressed(KEY_W),
		"key_shift": Input.is_key_pressed(KEY_SHIFT),
		"mouse_left": Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT),
		"mouse_mask": Input.get_mouse_button_mask(),
		"joy_a": Input.is_joy_button_pressed(0, JOY_BUTTON_A),
		"joy_left_x": Input.get_joy_axis(0, JOY_AXIS_LEFT_X),
		"mouse": [mouse.x, mouse.y],
		"global_mouse": [global_mouse.x, global_mouse.y],
	}


func _poll(step: String) -> void:
	if polls.size() >= MAX_ENTRIES:
		return
	var current: Dictionary = state()
	var last: Dictionary = _last_state[step]
	var interesting: bool = current["jump_just_pressed"] or current["jump_just_released"]
	if current == last and not interesting:
		return
	_last_state[step] = current
	polls.append({
		"step": step,
		"frame": Engine.get_process_frames(),
		"physics_frame": Engine.get_physics_frames(),
		"state": current,
	})


func _explode() -> void:
	var values: Array = []
	var index: int = 3
	print(values[index])
