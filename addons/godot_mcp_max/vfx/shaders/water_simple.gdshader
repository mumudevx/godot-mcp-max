/* @template
{
	"title": "Simple water",
	"category": "water",
	"for": "3d",
	"description": "Light, cheap water that does not read the screen or depth: colour that deepens with the viewing angle, rolling waves, moving ripples and sun glints. For mobile, distant water, pools and toy-like scenes.",
	"needs": ["two ripple normal maps (made for you)"],
	"renderers": {"forward_plus": "yes", "mobile": "yes", "compatibility": "yes"},
	"works_with": ["MeshInstance3D (a PlaneMesh with subdivisions for waves)"],
	"textures": {
		"normal_texture": {"type": "noise", "noise": "simplex_smooth", "frequency": 0.02, "octaves": 3, "seamless": true, "normal_map": true, "bump_strength": 6.0, "seed": 1},
		"normal_texture_2": {"type": "noise", "noise": "simplex_smooth", "frequency": 0.035, "octaves": 2, "seamless": true, "normal_map": true, "bump_strength": 4.0, "seed": 2}
	}
}
*/
shader_type spatial;
render_mode blend_mix, depth_draw_always, cull_back;

/** Colour seen from above. */
uniform vec4 shallow_color : source_color = vec4(0.2, 0.62, 0.7, 1.0);
/** Colour seen at a low angle. */
uniform vec4 deep_color : source_color = vec4(0.05, 0.22, 0.38, 1.0);
/** Opacity seen from above (lower shows what is under the water). */
uniform float alpha : hint_range(0.0, 1.0) = 0.8;
/** Height of the waves in metres. */
uniform float wave_height : hint_range(0.0, 2.0) = 0.08;
/** Length of the waves in metres. */
uniform float wave_scale : hint_range(0.5, 50.0) = 6.0;
/** Speed of the waves and ripples. */
uniform float speed : hint_range(0.0, 4.0) = 0.6;
/** Repeats of the ripples per metre. */
uniform float ripple_scale : hint_range(0.01, 4.0) = 0.15;
/** Strength of the ripples. */
uniform float ripple_strength : hint_range(0.0, 2.0) = 0.6;
/** Roughness of the surface (low gives sharp sun glints). */
uniform float roughness : hint_range(0.0, 1.0) = 0.06;
/** Ripples. */
uniform sampler2D normal_texture : hint_normal, filter_linear_mipmap, repeat_enable;
/** More ripples, moving another way. */
uniform sampler2D normal_texture_2 : hint_normal, filter_linear_mipmap, repeat_enable;

varying vec3 world_position;

float wave(vec2 p) {
	float t = TIME * speed;
	return sin(dot(p, vec2(0.8, 0.6)) / wave_scale * TAU + t) * 0.6
		+ sin(dot(p, vec2(-0.5, 0.9)) / (wave_scale * 0.63) * TAU + t * 1.3) * 0.4;
}

void vertex() {
	world_position = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	float h = wave(world_position.xz);
	VERTEX.y += h * wave_height;
	float e = 0.1;
	float dx = (wave(world_position.xz + vec2(e, 0.0)) - h) / e * wave_height;
	float dz = (wave(world_position.xz + vec2(0.0, e)) - h) / e * wave_height;
	NORMAL = normalize(vec3(-dx, 1.0, -dz));
}

void fragment() {
	vec2 flow = vec2(TIME * speed * 0.05);
	vec3 n1 = texture(normal_texture, world_position.xz * ripple_scale + flow).rgb;
	vec3 n2 = texture(normal_texture_2, world_position.xz * ripple_scale * 1.6 - flow * 1.3).rgb;
	NORMAL_MAP = normalize(mix(vec3(0.5, 0.5, 1.0), (n1 + n2) * 0.5, ripple_strength));
	float facing = clamp(dot(NORMAL, VIEW), 0.0, 1.0);
	float grazing = pow(1.0 - facing, 3.0);
	ALBEDO = mix(shallow_color.rgb, deep_color.rgb, grazing);
	ALPHA = mix(alpha, 1.0, grazing);
	ROUGHNESS = roughness;
	SPECULAR = 0.6;
}
