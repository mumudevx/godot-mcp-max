/* @template
{
	"title": "Energy scroll",
	"category": "fx",
	"for": "3d",
	"description": "Glowing energy that flows along the surface: noise scrolling in one direction, bright where it bunches up, fading at the ends. For beams, lasers, sword trails, pipes, auras and portal rims.",
	"needs": ["a noise texture (made for you)"],
	"renderers": {"forward_plus": "yes", "mobile": "yes", "compatibility": "yes"},
	"works_with": ["MeshInstance3D", "MultiMeshInstance3D"],
	"textures": {"noise_texture": {"type": "noise", "noise": "simplex_smooth", "frequency": 0.03, "octaves": 3, "seamless": true}},
	"notes": ["Flows along the mesh's UV: u along a cylinder's side, v along its height; set speed to choose."]
}
*/
shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, shadows_disabled, fog_disabled;

/** Colour of the energy. */
uniform vec4 tint : source_color = vec4(0.35, 0.6, 1.0, 1.0);
/** Colour of the hottest parts. */
uniform vec4 edge_color : source_color = vec4(0.9, 0.95, 1.0, 1.0);
/** Overall brightness. */
uniform float intensity : hint_range(0.0, 8.0) = 2.0;
/** Flow in UV units per second (u, v). */
uniform vec2 speed = vec2(0.0, -0.6);
/** Repeats of the noise over the UV (u, v). */
uniform vec2 scale = vec2(1.0, 2.0);
/** Fade at both ends of v (0 none). */
uniform float end_fade : hint_range(0.0, 0.5) = 0.15;
/** How much of the surface the energy covers. */
uniform float coverage : hint_range(0.0, 1.0) = 0.55;
/** Flowing noise. */
uniform sampler2D noise_texture : hint_default_white, filter_linear_mipmap, repeat_enable;

void fragment() {
	float a = texture(noise_texture, UV * scale + TIME * speed).r;
	float b = texture(noise_texture, UV * scale * 1.7 + TIME * speed * 1.4 + vec2(0.37, 0.11)).r;
	float n = a * 0.65 + b * 0.35;
	float energy = smoothstep(1.0 - coverage, 1.0, n);
	float hot = smoothstep(0.75, 1.0, energy);
	float ends = end_fade > 0.0 ? smoothstep(0.0, end_fade, UV.y) * smoothstep(1.0, 1.0 - end_fade, UV.y) : 1.0;
	ALBEDO = mix(tint.rgb, edge_color.rgb, hot) * energy * ends * intensity;
}
