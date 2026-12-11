shader_type particles;

uniform float speed : hint_range(0.0, 10.0) = 2.0;
uniform vec4 tint : source_color = vec4(1.0, 0.5, 0.0, 1.0);

void start() {
	TRANSFORM[3].xyz = EMISSION_TRANSFORM[3].xyz;
	VELOCITY = vec3(0.0, speed, 0.0);
	COLOR = tint;
}

void process() {
}
