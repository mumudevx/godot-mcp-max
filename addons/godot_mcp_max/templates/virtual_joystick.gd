extends Control
## An on-screen joystick for touch screens that also works with the mouse,
## so it can be tried on a desktop. It presses input map actions with a
## strength, as a gamepad stick does: Input.get_vector() and
## Input.get_action_strength() read it like any other input.
##
## Modes: fixed (the stick stays where it is placed; a press must start on
## its base), dynamic (the stick appears where a press starts inside this
## control) and following (like dynamic, and the base follows a finger that
## moves past its edge). The strength of each direction is the stick's
## offset from the centre divided by base_radius, per axis (0 to 1);
## offsets shorter than deadzone (a fraction of base_radius) give nothing.
##
## Written by the add_virtual_joystick tool; it is part of your project now,
## change it as you like.

enum Mode { FIXED, DYNAMIC, FOLLOWING }
enum Visibility { ALWAYS, TOUCHSCREEN_ONLY, WHEN_TOUCHED }

@export var mode: Mode = Mode.FIXED
@export var visibility: Visibility = Visibility.ALWAYS
## Radius of the base, in pixels.
@export var base_radius: float = 64.0
## Radius of the stick, in pixels.
@export var tip_radius: float = 28.0
## Offsets shorter than this fraction of base_radius press nothing.
@export_range(0.0, 1.0, 0.01) var deadzone: float = 0.2
## How far the stick may move from the centre, as a fraction of base_radius.
@export_range(0.1, 2.0, 0.01) var clamp_zone: float = 1.0
@export var action_left: StringName = &"ui_left"
@export var action_right: StringName = &"ui_right"
@export var action_up: StringName = &"ui_up"
@export var action_down: StringName = &"ui_down"
@export var base_color: Color = Color(1.0, 1.0, 1.0, 0.25)
@export var tip_color: Color = Color(1.0, 1.0, 1.0, 0.65)
## Drawn instead of the base circle when set (scaled to the base's size).
@export var base_texture: Texture2D
## Drawn instead of the stick circle when set.
@export var tip_texture: Texture2D

## The current direction: x from -1 (left) to 1 (right), y from -1 (up) to
## 1 (down).
var output: Vector2 = Vector2.ZERO
## True while a finger or the mouse holds the stick.
var held: bool = false

const NO_POINTER: int = -2
const MOUSE_POINTER: int = -1

var _pointer: int = NO_POINTER
var _center: Vector2 = Vector2.ZERO
var _tip: Vector2 = Vector2.ZERO


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_center = size / 2.0
	resized.connect(_on_resized)
	if visibility == Visibility.TOUCHSCREEN_ONLY and not DisplayServer.is_touchscreen_available():
		hide()


func _exit_tree() -> void:
	_release()


func _notification(what: int) -> void:
	if what == NOTIFICATION_VISIBILITY_CHANGED and not is_visible_in_tree():
		_release()


func _on_resized() -> void:
	if _pointer == NO_POINTER:
		_center = size / 2.0
		queue_redraw()


func _input(event: InputEvent) -> void:
	if not is_visible_in_tree() and visibility != Visibility.WHEN_TOUCHED:
		return
	if event is InputEventScreenTouch:
		var touch: InputEventScreenTouch = event
		if touch.pressed:
			_press(touch.index, touch.position)
		elif touch.index == _pointer:
			_release()
			get_viewport().set_input_as_handled()
	elif event is InputEventScreenDrag:
		var drag: InputEventScreenDrag = event
		if drag.index == _pointer:
			_move(drag.position)
			get_viewport().set_input_as_handled()
	elif event is InputEventMouseButton and _is_real_mouse(event):
		var button: InputEventMouseButton = event
		if button.button_index != MOUSE_BUTTON_LEFT:
			return
		if button.pressed:
			_press(MOUSE_POINTER, button.position)
		elif _pointer == MOUSE_POINTER:
			_release()
			get_viewport().set_input_as_handled()
	elif event is InputEventMouseMotion and _is_real_mouse(event) and _pointer == MOUSE_POINTER:
		var motion: InputEventMouseMotion = event
		_move(motion.position)
		get_viewport().set_input_as_handled()


## Mouse events count unless they were made from a touch, or the mouse is
## turned into touches already (they would arrive twice).
func _is_real_mouse(event: InputEvent) -> bool:
	return event.device != InputEvent.DEVICE_ID_EMULATION and not Input.emulate_touch_from_mouse


func _local(screen_position: Vector2) -> Vector2:
	return get_global_transform_with_canvas().affine_inverse() * screen_position


func _press(pointer: int, screen_position: Vector2) -> void:
	if _pointer != NO_POINTER:
		return
	var local: Vector2 = _local(screen_position)
	if not Rect2(Vector2.ZERO, size).has_point(local):
		return
	if mode == Mode.FIXED and local.distance_to(_center) > base_radius:
		return
	_pointer = pointer
	held = true
	if mode != Mode.FIXED:
		_center = local
	_move(screen_position)
	get_viewport().set_input_as_handled()


func _move(screen_position: Vector2) -> void:
	var offset: Vector2 = _local(screen_position) - _center
	if mode == Mode.FOLLOWING and offset.length() > base_radius:
		_center += offset.normalized() * (offset.length() - base_radius)
		offset = offset.normalized() * base_radius
	_tip = offset.limit_length(base_radius * clamp_zone)
	var vector: Vector2 = (offset / base_radius).limit_length(1.0)
	if vector.length() < deadzone:
		vector = Vector2.ZERO
	_set_output(vector)
	queue_redraw()


func _release() -> void:
	_pointer = NO_POINTER
	held = false
	_tip = Vector2.ZERO
	_center = size / 2.0
	_set_output(Vector2.ZERO)
	queue_redraw()


func _set_output(vector: Vector2) -> void:
	output = vector
	_press_action(action_left, maxf(-vector.x, 0.0))
	_press_action(action_right, maxf(vector.x, 0.0))
	_press_action(action_up, maxf(-vector.y, 0.0))
	_press_action(action_down, maxf(vector.y, 0.0))


func _press_action(action: StringName, strength: float) -> void:
	if action.is_empty() or not InputMap.has_action(action):
		return
	if strength > 0.0:
		Input.action_press(action, strength)
	elif Input.is_action_pressed(action):
		Input.action_release(action)


func _draw() -> void:
	if visibility == Visibility.WHEN_TOUCHED and not held:
		return
	if base_texture != null:
		draw_texture_rect(base_texture, Rect2(_center - Vector2.ONE * base_radius, Vector2.ONE * base_radius * 2.0), false)
	else:
		draw_circle(_center, base_radius, base_color)
	var tip_at: Vector2 = _center + _tip
	if tip_texture != null:
		draw_texture_rect(tip_texture, Rect2(tip_at - Vector2.ONE * tip_radius, Vector2.ONE * tip_radius * 2.0), false)
	else:
		draw_circle(tip_at, tip_radius, tip_color)
