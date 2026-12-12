/* @template
{
	"title": "Pixelate",
	"category": "post",
	"for": "post",
	"description": "Turns the image into big square pixels, with optional colour steps: retro looks, transitions, censoring and low-resolution menus.",
	"needs": ["screen texture"],
	"renderers": {"forward_plus": "yes", "mobile": "yes", "compatibility": "yes"},
	"works_with": ["ColorRect (full screen, in a CanvasLayer)"],
	"post": {"method": "canvas_layer"}
}
*/
shader_type canvas_item;

uniform sampler2D screen_texture : hint_screen_texture, filter_nearest;
/** Size of a pixel block in screen pixels. */
uniform float pixel_size : hint_range(1.0, 64.0) = 6.0;
/** Colour steps per channel (0 keeps all colours). */
uniform float color_levels : hint_range(0.0, 32.0, 1.0) = 0.0;

void fragment() {
	vec2 screen = 1.0 / SCREEN_PIXEL_SIZE;
	vec2 block = floor(SCREEN_UV * screen / pixel_size) * pixel_size + pixel_size * 0.5;
	vec3 colour = textureLod(screen_texture, block / screen, 0.0).rgb;
	if (color_levels > 1.0) {
		colour = floor(colour * (color_levels - 1.0) + 0.5) / (color_levels - 1.0);
	}
	COLOR = vec4(colour, 1.0);
}
