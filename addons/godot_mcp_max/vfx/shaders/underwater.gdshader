/* @template
{
	"title": "Underwater",
	"category": "post",
	"for": "post",
	"description": "Puts the camera under water: a wavy wobble, a blue-green tint that thickens towards the edges, softened detail and moving caustic light.",
	"needs": ["screen texture"],
	"renderers": {"forward_plus": "yes", "mobile": "yes", "compatibility": "yes"},
	"works_with": ["ColorRect (full screen, in a CanvasLayer)"],
	"post": {"method": "canvas_layer"}
}
*/
shader_type canvas_item;

uniform sampler2D screen_texture : hint_screen_texture, filter_linear_mipmap;
/** Colour of the water. */
uniform vec4 tint : source_color = vec4(0.1, 0.45, 0.55, 1.0);
/** How strongly the water colours the image. */
uniform float tint_strength : hint_range(0.0, 1.0) = 0.45;
/** Size of the wobble as a share of the screen. */
uniform float wobble : hint_range(0.0, 0.05) = 0.006;
/** Speed of the wobble and the caustics. */
uniform float speed : hint_range(0.0, 4.0) = 1.0;
/** Softening of detail (mip level). */
uniform float softness : hint_range(0.0, 4.0) = 1.0;
/** Brightness of the moving caustic light. */
uniform float caustics : hint_range(0.0, 1.0) = 0.15;

void fragment() {
	float t = TIME * speed;
	vec2 uv = SCREEN_UV;
	uv += vec2(sin(uv.y * 18.0 + t * 1.7), cos(uv.x * 14.0 + t * 1.3)) * wobble;
	vec3 colour = textureLod(screen_texture, uv, softness).rgb;
	float edge = clamp(length(SCREEN_UV - 0.5) * 1.6, 0.0, 1.0);
	colour = mix(colour, colour * tint.rgb * 2.0, tint_strength);
	colour = mix(colour, tint.rgb * 0.6, edge * edge * tint_strength);
	vec2 p = SCREEN_UV * vec2(9.0, 6.0);
	float light = sin(p.x + sin(p.y * 1.3 + t) * 1.5 + t) * sin(p.y * 1.1 + sin(p.x * 0.9 - t * 0.7) * 1.5 - t * 0.8);
	colour += tint.rgb * smoothstep(0.6, 1.0, light) * caustics * (1.0 - edge);
	COLOR = vec4(colour, 1.0);
}
