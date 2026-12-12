/* @template
{
	"title": "Light shaft",
	"category": "fx",
	"for": "3d",
	"description": "A soft beam of light with dust drifting in it, for god rays through windows and tree canopies, spotlights and holy beams. Put it on a quad or an open cylinder along the beam.",
	"needs": ["a noise texture (made for you)"],
	"renderers": {"forward_plus": "yes", "mobile": "yes", "compatibility": "yes"},
	"works_with": ["MeshInstance3D (a QuadMesh or a CylinderMesh without caps)"],
	"textures": {"noise_texture": {"type": "noise", "noise": "simplex_smooth", "frequency": 0.04, "octaves": 3, "seamless": true}},
	"notes": ["UV v runs along the beam (v = 0 at the source); it fades out towards v = 1 and at the sides."]
}
*/
shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, shadows_disabled, fog_disabled;

/** Colour of the light. */
uniform vec4 tint : source_color = vec4(1.0, 0.92, 0.7, 1.0);
/** Brightness. */
uniform float intensity : hint_range(0.0, 8.0) = 0.6;
/** Speed the dust drifts. */
uniform float speed : hint_range(0.0, 2.0) = 0.08;
/** Softness of the sides (share of the width). */
uniform float edge_softness : hint_range(0.0, 0.5) = 0.35;
/** Where along the beam it has faded out (1 at the far end). */
uniform float length_fade : hint_range(0.1, 1.0) = 1.0;
/** How much the beam fades when seen edge-on. */
uniform float view_fade : hint_range(0.0, 1.0) = 0.6;
/** Dust and streak pattern. */
uniform sampler2D noise_texture : hint_default_white, filter_linear_mipmap, repeat_enable;

void fragment() {
	float sides = smoothstep(0.0, edge_softness, UV.x) * smoothstep(1.0, 1.0 - edge_softness, UV.x);
	float along = 1.0 - smoothstep(0.0, length_fade, UV.y);
	float source = smoothstep(0.0, 0.08, UV.y);
	float streaks = texture(noise_texture, vec2(UV.x * 3.0 + TIME * speed, UV.y * 0.3)).r;
	float dust = texture(noise_texture, UV * vec2(4.0, 2.0) + vec2(TIME * speed, -TIME * speed * 0.5)).r;
	float facing = mix(1.0, abs(dot(NORMAL, VIEW)), view_fade);
	float level = sides * along * source * facing * (0.55 + streaks * 0.35 + smoothstep(0.7, 0.9, dust) * 0.4);
	ALBEDO = tint.rgb * level * intensity;
}
