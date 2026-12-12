/* @template
{
	"title": "Stylized water",
	"category": "water",
	"for": "3d",
	"description": "Water that reads the scene under it: clear and light in the shallows, deep colour further down, a band of foam where it touches the shore and objects, rolling waves, moving ripples and a slight bend of what is under the surface.",
	"needs": ["depth texture", "screen texture", "two ripple normal maps (made for you)"],
	"renderers": {"forward_plus": "yes", "mobile": "yes", "compatibility": "yes"},
	"renderer_notes": "Works on all three; Compatibility reads the depth buffer in another range, which the shader handles.",
	"works_with": ["MeshInstance3D (a PlaneMesh with subdivisions for waves)"],
	"textures": {
		"normal_texture": {"type": "noise", "noise": "simplex_smooth", "frequency": 0.02, "octaves": 3, "seamless": true, "normal_map": true, "bump_strength": 6.0, "seed": 1},
		"normal_texture_2": {"type": "noise", "noise": "simplex_smooth", "frequency": 0.035, "octaves": 2, "seamless": true, "normal_map": true, "bump_strength": 4.0, "seed": 2}
	},
	"notes": ["Give the PlaneMesh subdivisions (16 or more per side) for the waves to show.", "The water is drawn after opaque objects; transparent objects under it are not bent."]
}
*/
shader_type spatial;
render_mode blend_mix, depth_draw_always, cull_back, specular_schlick_ggx;

uniform sampler2D depth_texture : hint_depth_texture, filter_nearest;
uniform sampler2D screen_texture : hint_screen_texture, filter_linear_mipmap;
/** Colour in the shallows. */
uniform vec4 shallow_color : source_color = vec4(0.25, 0.75, 0.75, 1.0);
/** Colour in deep water. */
uniform vec4 deep_color : source_color = vec4(0.04, 0.2, 0.35, 1.0);
/** Depth in metres where the water reaches its deep colour. */
uniform float depth_distance : hint_range(0.1, 20.0) = 3.0;
/** How clear the shallows are (1 shows the bottom fully). */
uniform float clarity : hint_range(0.0, 1.0) = 0.7;
/** Colour of the foam. */
uniform vec4 edge_color : source_color = vec4(0.95, 0.98, 1.0, 1.0);
/** Width of the foam where the water meets the shore, in metres. */
uniform float edge_width : hint_range(0.0, 2.0) = 0.35;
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
/** How much the water bends what is under it. */
uniform float refraction : hint_range(0.0, 0.2) = 0.03;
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

float view_distance(sampler2D depth_buffer, vec2 screen_uv, mat4 inverse_projection) {
	float raw_depth = texture(depth_buffer, screen_uv).r;
#if CURRENT_RENDERER == RENDERER_COMPATIBILITY
	vec3 ndc = vec3(screen_uv, raw_depth) * 2.0 - 1.0;
#else
	vec3 ndc = vec3(screen_uv * 2.0 - 1.0, raw_depth);
#endif
	vec4 view = inverse_projection * vec4(ndc, 1.0);
	return -view.z / view.w;
}

void vertex() {
	world_position = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	float h = wave(world_position.xz);
	VERTEX.y += h * wave_height;
	// Normal of the wave surface from its slope.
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
	float surface_distance = -VERTEX.z;
	// Bend the view of the bottom; keep the bend only where the bottom is
	// behind the water, or objects in front would smear into it.
	vec2 bend = (NORMAL_MAP.xy - 0.5) * refraction;
	vec2 bent_uv = SCREEN_UV + bend;
	float bent_bottom = view_distance(depth_texture, bent_uv, INV_PROJECTION_MATRIX);
	if (bent_bottom < surface_distance) {
		bent_uv = SCREEN_UV;
		bent_bottom = view_distance(depth_texture, SCREEN_UV, INV_PROJECTION_MATRIX);
	}
	float straight_bottom = view_distance(depth_texture, SCREEN_UV, INV_PROJECTION_MATRIX);
	float water_depth = max(bent_bottom - surface_distance, 0.0);
	float depth_mix = clamp(water_depth / depth_distance, 0.0, 1.0);
	vec3 bottom = textureLod(screen_texture, bent_uv, 0.0).rgb;
	vec3 water = mix(shallow_color.rgb, deep_color.rgb, depth_mix);
	vec3 colour = mix(water, bottom * shallow_color.rgb * 1.2, clarity * (1.0 - depth_mix));
	float foam = 0.0;
	if (edge_width > 0.0) {
		float contact = max(straight_bottom - surface_distance, 0.0);
		float band = 1.0 - smoothstep(0.0, edge_width, contact);
		float breakup = n1.r * 0.6 + n2.g * 0.4;
		foam = smoothstep(0.35, 0.6, band * (0.6 + breakup));
	}
	ALBEDO = mix(colour, edge_color.rgb, foam);
	ROUGHNESS = mix(roughness, 0.9, foam);
	SPECULAR = 0.6;
	METALLIC = 0.0;
}
