/* @template
{
	"title": "Shockwave ring",
	"category": "fx",
	"for": "3d",
	"description": "An expanding glowing ring on a flat quad: animate progress from 0 to 1 and it grows from the centre to the edge and fades. For explosions, landings, stomps and spell impacts.",
	"needs": ["a noise texture (made for you)"],
	"renderers": {"forward_plus": "yes", "mobile": "yes", "compatibility": "yes"},
	"works_with": ["MeshInstance3D (a QuadMesh or PlaneMesh)"],
	"textures": {"noise_texture": {"type": "noise", "noise": "simplex_smooth", "frequency": 0.05, "octaves": 3, "seamless": true}}
}
*/
shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, shadows_disabled, fog_disabled;

/** Colour of the ring. */
uniform vec4 tint : source_color = vec4(1.0, 0.7, 0.35, 1.0);
/** Brightness. */
uniform float intensity : hint_range(0.0, 16.0) = 2.0;
/** 0 the ring is at the centre, 1 it reaches the edge of the quad and has faded. */
uniform float progress : hint_range(0.0, 1.0) = 0.5;
/** Width of the ring as a share of the quad. */
uniform float edge_width : hint_range(0.01, 0.5) = 0.08;
/** How much the noise breaks the ring up (0 a clean ring). */
uniform float breakup : hint_range(0.0, 1.0) = 0.4;
/** Breakup pattern. */
uniform sampler2D noise_texture : hint_default_white, filter_linear_mipmap, repeat_enable;

void fragment() {
	vec2 centred = UV - 0.5;
	float radius = length(centred) * 2.0;
	float ring_radius = progress * (1.0 - edge_width);
	float width = edge_width * (0.4 + progress * 0.6);
	float ring = 1.0 - smoothstep(0.0, width, abs(radius - ring_radius));
	// The inside trails a little behind the ring.
	ring += (1.0 - smoothstep(0.0, ring_radius + 0.001, ring_radius - radius)) * step(radius, ring_radius) * 0.15;
	float angle = atan(centred.y, centred.x) / TAU + 0.5;
	float n = texture(noise_texture, vec2(angle * 3.0, radius * 0.5 + progress)).r;
	float broken = mix(1.0, smoothstep(0.25, 0.75, n), breakup);
	float fade = 1.0 - smoothstep(0.55, 1.0, progress);
	float edge = 1.0 - smoothstep(0.92, 1.0, radius);
	ALBEDO = tint.rgb * ring * broken * fade * edge * intensity;
}
