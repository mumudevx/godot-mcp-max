extends CharacterBody2D
## Walks to target along the path of its NavigationAgent2D child (added by
## the tests with setup_navigation_agent). Records how far it strayed from
## the straight line (|y|), which shows that it went around the wall.

@export var target: Vector2 = Vector2(200, 0)
@export var speed: float = 300.0

var max_offset: float = 0.0
var arrived: bool = false


func _physics_process(_delta: float) -> void:
	var agent: NavigationAgent2D = get_node_or_null("NavigationAgent2D") as NavigationAgent2D
	if agent == null or Engine.get_physics_frames() < 3:
		return
	if agent.target_position != target:
		agent.target_position = target
	max_offset = maxf(max_offset, absf(global_position.y))
	if agent.is_navigation_finished():
		arrived = global_position.distance_to(target) < 16.0
		velocity = Vector2.ZERO
		return
	velocity = global_position.direction_to(agent.get_next_path_position()) * speed
	move_and_slide()
