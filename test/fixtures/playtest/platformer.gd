extends CharacterBody2D
## A platformer character: gravity, move_left / move_right, jump on the floor.
## Keeps its position of every physics tick in trail, and each change of the
## input it reads in the frame (inputs), for replay tests.

const SPEED: float = 300.0
const JUMP_VELOCITY: float = -520.0
const GRAVITY: float = 1400.0
const MAX_TRAIL: int = 3000

var jumps: int = 0
var trail: Array = []
## [process frame, move axis, jump just pressed] whenever the last two change.
var inputs: Array = []
var _last_input: Array = []


func _process(_delta: float) -> void:
	var state: Array = [Input.get_axis("move_left", "move_right"), Input.is_action_just_pressed("jump")]
	if state != _last_input:
		_last_input = state
		inputs.append([Engine.get_process_frames(), state[0], state[1]])
		if inputs.size() > MAX_TRAIL:
			inputs.pop_front()


func _physics_process(delta: float) -> void:
	if not is_on_floor():
		velocity.y += GRAVITY * delta
	if Input.is_action_just_pressed("jump") and is_on_floor():
		velocity.y = JUMP_VELOCITY
		jumps += 1
	velocity.x = Input.get_axis("move_left", "move_right") * SPEED
	move_and_slide()
	trail.append([Engine.get_physics_frames(), snappedf(position.x, 0.01), snappedf(position.y, 0.01)])
	if trail.size() > MAX_TRAIL:
		trail.pop_front()
