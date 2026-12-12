/* @template
{
	"title": "Vignette",
	"category": "post",
	"for": "post",
	"description": "Darkens the corners and edges of the screen, which pulls the eye to the centre.",
	"needs": ["screen texture"],
	"renderers": {"forward_plus": "yes", "mobile": "yes", "compatibility": "yes"},
	"works_with": ["ColorRect (full screen, in a CanvasLayer)"],
	"post": {"method": "canvas_layer"}
}
*/
shader_type canvas_item;

uniform sampler2D screen_texture : hint_screen_texture, filter_linear_mipmap;
/** How dark the corners get (0 none, 1 black). */
uniform float strength : hint_range(0.0, 1.0) = 0.45;
/** Distance from the centre where the darkening starts (0 centre, 1 corner). */
uniform float radius : hint_range(0.0, 1.5) = 0.55;
/** Width of the fade from clear to dark. */
uniform float softness : hint_range(0.01, 1.5) = 0.6;
/** Colour the corners fade to. */
uniform vec4 tint : source_color = vec4(0.0, 0.0, 0.0, 1.0);
/** Keep the vignette round on wide screens (1) or follow the screen's shape (0). */
uniform float roundness : hint_range(0.0, 1.0) = 1.0;

void fragment() {
	vec3 color = textureLod(screen_texture, SCREEN_UV, 0.0).rgb;
	vec2 centered = SCREEN_UV - 0.5;
	// Width over height: stretching x by it makes the shape round.
	float stretch = mix(1.0, SCREEN_PIXEL_SIZE.y / SCREEN_PIXEL_SIZE.x, roundness);
	centered.x *= stretch;
	// 1 at a corner of the screen.
	float distance_to_centre = length(centered) / length(vec2(0.5 * stretch, 0.5));
	float shade = smoothstep(radius, radius + softness, distance_to_centre) * strength;
	COLOR = vec4(mix(color, tint.rgb, shade), 1.0);
}
