/* @template
{
	"title": "Dissolve",
	"category": "fx",
	"for": "3d",
	"description": "Burns the surface away along a noise pattern as progress goes from 0 to 1, with a glowing edge where it burns.",
	"needs": ["a noise texture (made for you)"],
	"renderers": {"forward_plus": "yes", "mobile": "yes", "compatibility": "yes"},
	"works_with": ["MeshInstance3D", "CSGShape3D", "MultiMeshInstance3D"],
	"textures": {"noise_texture": {"type": "noise", "noise": "simplex_smooth", "frequency": 0.035, "octaves": 4, "seamless": true}},
	"notes": ["Animate progress from 0 (whole) to 1 (gone), for example with an AnimationPlayer track or a tween on material_override:shader_parameter/progress."]
}
*/
shader_type spatial;
render_mode cull_disabled;

/** Base colour of the surface. */
uniform vec4 tint : source_color = vec4(0.8, 0.8, 0.8, 1.0);
/** Texture of the surface (multiplied by tint). */
uniform sampler2D albedo_texture : source_color, hint_default_white, filter_linear_mipmap, repeat_enable;
/** How far the surface has burnt away: 0 whole, 1 gone. */
uniform float progress : hint_range(0.0, 1.0) = 0.35;
/** Colour of the burning edge (values above 1 glow with the environment's glow). */
uniform vec4 edge_color : source_color = vec4(1.0, 0.45, 0.1, 1.0);
/** Brightness of the edge. */
uniform float intensity : hint_range(0.0, 16.0) = 4.0;
/** Width of the burning edge in noise units. */
uniform float edge_width : hint_range(0.0, 0.3) = 0.06;
/** Size of the burn pattern (larger is finer). */
uniform float scale : hint_range(0.1, 8.0) = 1.0;
/** Noise that decides where the surface burns first. */
uniform sampler2D noise_texture : hint_default_white, filter_linear_mipmap, repeat_enable;

void fragment() {
	float n = texture(noise_texture, UV * scale).r;
	// Spread progress so that 0 shows everything and 1 hides everything,
	// edge included.
	float threshold = progress * (1.0 + edge_width * 2.0) - edge_width;
	if (n < threshold) {
		discard;
	}
	float edge = 1.0 - smoothstep(threshold, threshold + edge_width, n);
	vec4 base = texture(albedo_texture, UV) * tint;
	ALBEDO = mix(base.rgb, edge_color.rgb, edge);
	EMISSION = edge_color.rgb * edge * intensity;
	ROUGHNESS = 0.8;
}
