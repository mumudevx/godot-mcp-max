/* @template
{
	"title": "Chromatic aberration",
	"category": "post",
	"for": "post",
	"description": "Splits red and blue apart towards the screen edges like a cheap lens: for impacts, damage, dream sequences and a camera feel.",
	"needs": ["screen texture"],
	"renderers": {"forward_plus": "yes", "mobile": "yes", "compatibility": "yes"},
	"works_with": ["ColorRect (full screen, in a CanvasLayer)"],
	"post": {"method": "canvas_layer"}
}
*/
shader_type canvas_item;

uniform sampler2D screen_texture : hint_screen_texture, filter_linear_mipmap;
/** Split at the screen corners, in pixels. */
uniform float strength : hint_range(0.0, 40.0) = 10.0;
/** 0 splits evenly everywhere; 1 splits only towards the edges. */
uniform float edge_only : hint_range(0.0, 1.0) = 0.5;

void fragment() {
	vec2 from_centre = SCREEN_UV - 0.5;
	float falloff = mix(1.0, clamp(length(from_centre) * 2.0, 0.0, 1.0), edge_only);
	vec2 direction = length(from_centre) > 0.0001 ? normalize(from_centre) : vec2(1.0, 0.0);
	vec2 shift = direction * strength * falloff * SCREEN_PIXEL_SIZE;
	float r = textureLod(screen_texture, SCREEN_UV + shift, 0.0).r;
	float g = textureLod(screen_texture, SCREEN_UV, 0.0).g;
	float b = textureLod(screen_texture, SCREEN_UV - shift, 0.0).b;
	COLOR = vec4(r, g, b, 1.0);
}
