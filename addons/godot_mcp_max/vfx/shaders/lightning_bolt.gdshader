/* @template
{
	"title": "Lightning bolt",
	"category": "fx",
	"for": "3d",
	"description": "A jagged electric bolt drawn on a quad along its height, with a white-hot core and a coloured glow. It re-forks over time; animate seed for a new shape on each strike.",
	"needs": [],
	"renderers": {"forward_plus": "yes", "mobile": "yes", "compatibility": "yes"},
	"works_with": ["MeshInstance3D (a tall QuadMesh)"],
	"notes": ["Turn the quad to face the camera (billboard true) or lay several at angles for a bolt that reads from every side."]
}
*/
shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, shadows_disabled, fog_disabled;

/** Colour of the glow. */
uniform vec4 tint : source_color = vec4(0.55, 0.7, 1.0, 1.0);
/** Brightness. */
uniform float intensity : hint_range(0.0, 16.0) = 3.0;
/** Width of the core as a share of the quad. */
uniform float width : hint_range(0.001, 0.2) = 0.02;
/** How far the bolt wanders sideways (share of the quad). */
uniform float jaggedness : hint_range(0.0, 0.5) = 0.18;
/** New bolt shapes per second (0 keeps one shape; animate seed instead). */
uniform float speed : hint_range(0.0, 30.0) = 12.0;
/** Shape number: each whole value is another bolt. */
uniform float seed = 0.0;
/** Turn the quad around its vertical axis to face the camera. */
uniform bool billboard = true;

void vertex() {
	if (billboard) {
		vec3 up = normalize(MODEL_MATRIX[1].xyz);
		vec3 to_camera = normalize(INV_VIEW_MATRIX[3].xyz - MODEL_MATRIX[3].xyz);
		vec3 right = normalize(cross(up, to_camera));
		vec3 forward = cross(right, up);
		mat4 facing = mat4(
			vec4(right * length(MODEL_MATRIX[0].xyz), 0.0),
			vec4(up * length(MODEL_MATRIX[1].xyz), 0.0),
			vec4(forward * length(MODEL_MATRIX[2].xyz), 0.0),
			MODEL_MATRIX[3]);
		MODELVIEW_MATRIX = VIEW_MATRIX * facing;
	}
}

float hash(float n) {
	return fract(sin(n * 127.1) * 43758.5453);
}

// Smooth random wander along the bolt: a sum of interpolated random steps.
float wander(float y, float shape) {
	float total = 0.0;
	float amplitude = 0.5;
	float frequency = 4.0;
	for (int i = 0; i < 4; i++) {
		float p = y * frequency;
		float cell = floor(p);
		float t = fract(p);
		float a = hash(cell + shape * 17.0 + float(i) * 31.0) * 2.0 - 1.0;
		float b = hash(cell + 1.0 + shape * 17.0 + float(i) * 31.0) * 2.0 - 1.0;
		total += mix(a, b, t) * amplitude;
		amplitude *= 0.5;
		frequency *= 2.3;
	}
	return total;
}

void fragment() {
	float shape = seed + floor(TIME * speed);
	// Pinned at both ends, free in the middle.
	float pin = sin(UV.y * PI);
	float centre = 0.5 + wander(UV.y, shape) * jaggedness * pin;
	float d = abs(UV.x - centre);
	float core = 1.0 - smoothstep(width * 0.3, width, d);
	float glow = exp(-d / (width * 4.0)) * 0.6;
	float ends = smoothstep(0.0, 0.03, UV.y) * smoothstep(1.0, 0.97, UV.y);
	ALBEDO = (vec3(core) + tint.rgb * glow) * intensity * ends;
}
