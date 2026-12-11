extends CharacterBody3D
## Walks to target along the path of its NavigationAgent3D child (added by
## the tests with setup_navigation_agent). Records how far it strayed from
## the straight line (|z|), which shows that it went around the wall.

@export var target: Vector3 = Vector3(6, 0, 0)
@export var speed: float = 4.0

var max_offset: float = 0.0
var arrived: bool = false


func _physics_process(_delta: float) -> void:
	var agent: NavigationAgent3D = get_node_or_null("NavigationAgent3D") as NavigationAgent3D
	if agent == null or Engine.get_physics_frames() < 3:
		return
	if agent.target_position != target:
		agent.target_position = target
	max_offset = maxf(max_offset, absf(global_position.z))
	if agent.is_navigation_finished():
		arrived = global_position.distance_to(Vector3(target.x, global_position.y, target.z)) < 1.0
		velocity = Vector3.ZERO
		return
	var next: Vector3 = agent.get_next_path_position()
	next.y = global_position.y
	velocity = global_position.direction_to(next) * speed
	move_and_slide()
