/* @template
{
	"title": "CRT",
	"category": "post",
	"for": "post",
	"description": "An old tube screen: curved glass, dark scan lines, an RGB shadow mask, a little bleed and dark corners.",
	"needs": ["screen texture"],
	"renderers": {"forward_plus": "yes", "mobile": "yes", "compatibility": "yes"},
	"works_with": ["ColorRect (full screen, in a CanvasLayer)"],
	"post": {"method": "canvas_layer"}
}
*/
shader_type canvas_item;

uniform sampler2D screen_texture : hint_screen_texture, filter_linear_mipmap;
/** Bend of the glass (0 flat). */
uniform float curvature : hint_range(0.0, 0.5) = 0.12;
/** Darkness of the scan lines. */
uniform float scanline_strength : hint_range(0.0, 1.0) = 0.35;
/** Screen pixels per scan line. */
uniform float scanline_size : hint_range(1.0, 8.0) = 3.0;
/** Strength of the RGB mask. */
uniform float mask_strength : hint_range(0.0, 1.0) = 0.25;
/** Colour bleed sideways, in pixels. */
uniform float bleed : hint_range(0.0, 4.0) = 1.0;
/** Darkening of the corners. */
uniform float vignette : hint_range(0.0, 1.0) = 0.35;
/** Brightness to make up for the dark lines. */
uniform float brightness : hint_range(0.5, 2.0) = 1.25;

void fragment() {
	vec2 uv = SCREEN_UV * 2.0 - 1.0;
	// Bulge: each axis stretches with the square of the other, so the
	// edges bow outwards and the corners round off.
	uv *= 1.0 + uv.yx * uv.yx * curvature;
	vec2 screen_uv = uv * 0.5 + 0.5;
	if (screen_uv.x < 0.0 || screen_uv.y < 0.0 || screen_uv.x > 1.0 || screen_uv.y > 1.0) {
		COLOR = vec4(0.0, 0.0, 0.0, 1.0);
	} else {
		vec2 bleed_offset = vec2(bleed * SCREEN_PIXEL_SIZE.x, 0.0);
		vec3 colour = vec3(
			textureLod(screen_texture, screen_uv + bleed_offset, 0.0).r,
			textureLod(screen_texture, screen_uv, 0.0).g,
			textureLod(screen_texture, screen_uv - bleed_offset, 0.0).b);
		float line = 0.5 + 0.5 * cos(screen_uv.y / SCREEN_PIXEL_SIZE.y / scanline_size * TAU);
		colour *= 1.0 - scanline_strength * (1.0 - line);
		int column = int(mod(FRAGCOORD.x, 3.0));
		vec3 mask = vec3(column == 0 ? 1.0 : 0.0, column == 1 ? 1.0 : 0.0, column == 2 ? 1.0 : 0.0);
		colour *= mix(vec3(1.0), mask * 1.5 + 0.25, mask_strength);
		float corner = 1.0 - dot(uv, uv) * 0.25 * vignette;
		COLOR = vec4(colour * brightness * corner, 1.0);
	}
}
