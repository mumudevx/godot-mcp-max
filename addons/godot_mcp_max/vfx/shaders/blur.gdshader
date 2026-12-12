/* @template
{
	"title": "Blur",
	"category": "post",
	"for": "post",
	"description": "Blurs the whole image: behind pause menus and dialogs, for being dazed or underwater, and for focus pulls.",
	"needs": ["screen texture"],
	"renderers": {"forward_plus": "yes", "mobile": "yes", "compatibility": "yes"},
	"works_with": ["ColorRect (full screen, in a CanvasLayer)"],
	"post": {"method": "canvas_layer"}
}
*/
shader_type canvas_item;

uniform sampler2D screen_texture : hint_screen_texture, filter_linear_mipmap;
/** Blur radius in pixels. */
uniform float radius : hint_range(0.0, 32.0) = 6.0;
/** Colour multiplied over the blurred image (white leaves it), for a dimmed menu background. */
uniform vec4 tint : source_color = vec4(1.0, 1.0, 1.0, 1.0);

void fragment() {
	// A ring of taps on a lower mip level: the mip does most of the blur.
	float lod = log2(max(radius, 1.0)) * 0.75;
	vec3 total = textureLod(screen_texture, SCREEN_UV, lod).rgb;
	float weight = 1.0;
	for (int i = 0; i < 12; i++) {
		float angle = float(i) / 12.0 * TAU + 0.3;
		for (int r = 1; r <= 2; r++) {
			vec2 offset = vec2(cos(angle), sin(angle)) * radius * float(r) * 0.5 * SCREEN_PIXEL_SIZE;
			float w = 1.0 / float(r);
			total += textureLod(screen_texture, SCREEN_UV + offset, lod).rgb * w;
			weight += w;
		}
	}
	COLOR = vec4(total / weight * tint.rgb, 1.0);
}
