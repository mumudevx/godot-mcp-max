/* @template
{
	"title": "Portal swirl",
	"category": "fx",
	"for": "3d",
	"description": "A swirling vortex on a disc: twisted noise turning around the centre, a bright rim and a dark heart. For portals, black holes, summoning circles and teleporters.",
	"needs": ["a noise texture (made for you)"],
	"renderers": {"forward_plus": "yes", "mobile": "yes", "compatibility": "yes"},
	"works_with": ["MeshInstance3D (a QuadMesh)"],
	"textures": {"noise_texture": {"type": "noise", "noise": "simplex_smooth", "frequency": 0.025, "octaves": 4, "seamless": true}}
}
*/
shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled, shadows_disabled;

/** Colour of the swirl. */
uniform vec4 tint : source_color = vec4(0.55, 0.25, 1.0, 1.0);
/** Colour of the rim and the brightest streaks. */
uniform vec4 edge_color : source_color = vec4(0.85, 0.7, 1.0, 1.0);
/** Colour of the centre. */
uniform vec4 core_color : source_color = vec4(0.04, 0.0, 0.08, 1.0);
/** Brightness. */
uniform float intensity : hint_range(0.0, 8.0) = 1.6;
/** Turns per second. */
uniform float speed : hint_range(-4.0, 4.0) = 0.25;
/** How tightly the swirl winds. */
uniform float twist : hint_range(0.0, 10.0) = 3.0;
/** Width of the rim as a share of the radius. */
uniform float edge_width : hint_range(0.0, 0.5) = 0.12;
/** Swirl pattern. */
uniform sampler2D noise_texture : hint_default_white, filter_linear_mipmap, repeat_enable;

void fragment() {
	vec2 centred = UV - 0.5;
	float radius = length(centred) * 2.0;
	float angle = atan(centred.y, centred.x) / TAU;
	float swirl_angle = angle + twist * (1.0 - radius) * 0.3 + TIME * speed;
	float n = texture(noise_texture, vec2(swirl_angle * 2.0, radius * 0.6 - TIME * speed * 0.5)).r;
	float n2 = texture(noise_texture, vec2(swirl_angle * 4.0 + 0.3, radius * 1.3 - TIME * speed)).r;
	float streaks = smoothstep(0.35, 0.9, n * 0.6 + n2 * 0.4);
	float disc = 1.0 - smoothstep(0.96, 1.0, radius);
	float rim = edge_width > 0.0 ? smoothstep(1.0 - edge_width * 2.0, 1.0 - edge_width * 0.5, radius) * disc : 0.0;
	float depth = smoothstep(0.0, 0.85, radius);
	vec3 colour = mix(core_color.rgb, tint.rgb * intensity, depth * (0.35 + streaks * 0.65));
	colour = mix(colour, edge_color.rgb * intensity, clamp(rim + streaks * depth * depth * 0.4, 0.0, 1.0));
	ALBEDO = colour;
	ALPHA = disc;
}
