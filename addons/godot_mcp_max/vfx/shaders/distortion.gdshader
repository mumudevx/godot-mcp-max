/* @template
{
	"title": "Distortion",
	"category": "fx",
	"for": "3d",
	"description": "Bends what is behind the surface: heat haze over fire and exhausts, shimmer around magic, the air ripple of a shockwave. The surface itself is invisible.",
	"needs": ["screen texture", "a noise texture (made for you)"],
	"renderers": {"forward_plus": "yes", "mobile": "yes", "compatibility": "yes"},
	"works_with": ["MeshInstance3D"],
	"textures": {"noise_texture": {"type": "noise", "noise": "simplex_smooth", "frequency": 0.03, "octaves": 2, "seamless": true}},
	"notes": ["Put it on a quad or a sphere in front of what should shimmer. Transparent objects behind it are not bent (the screen texture holds only opaque ones)."]
}
*/
shader_type spatial;
render_mode unshaded, depth_draw_never, cull_disabled, shadows_disabled;

uniform sampler2D screen_texture : hint_screen_texture, filter_linear_mipmap;
/** How far the image is pushed, as a share of the screen. */
uniform float strength : hint_range(0.0, 0.1) = 0.012;
/** Speed of the ripples. */
uniform float speed : hint_range(0.0, 4.0) = 0.6;
/** Size of the ripples (repeats over the surface). */
uniform float scale : hint_range(0.1, 8.0) = 1.5;
/** Fade at the edges of the surface's UV so it has no hard border (0 none). */
uniform float edge_fade : hint_range(0.0, 0.5) = 0.3;
/** Colour multiplied over the bent image (white leaves it as it is). */
uniform vec4 tint : source_color = vec4(1.0, 1.0, 1.0, 1.0);
/** Ripple pattern. */
uniform sampler2D noise_texture : hint_default_white, filter_linear_mipmap, repeat_enable;

void fragment() {
	vec2 flow = vec2(0.0, -TIME * speed * 0.3);
	vec2 n = vec2(
		texture(noise_texture, UV * scale + flow).r,
		texture(noise_texture, UV * scale + flow + vec2(0.43, 0.17)).r
	) * 2.0 - 1.0;
	float fade = 1.0;
	if (edge_fade > 0.0) {
		vec2 border = smoothstep(vec2(0.0), vec2(edge_fade), UV) * smoothstep(vec2(1.0), vec2(1.0 - edge_fade), UV);
		fade = border.x * border.y;
	}
	vec2 uv = SCREEN_UV + n * strength * fade;
	ALBEDO = textureLod(screen_texture, uv, 0.0).rgb * mix(vec3(1.0), tint.rgb, fade);
}
