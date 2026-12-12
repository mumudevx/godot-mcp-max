/* @template
{
	"title": "Dissolve 2D",
	"category": "canvas_2d",
	"for": "2d",
	"description": "Burns a sprite away along a noise pattern as progress goes from 0 to 1, with a glowing edge. For deaths, teleports and things fading out of existence.",
	"needs": ["a noise texture (made for you)"],
	"renderers": {"forward_plus": "yes", "mobile": "yes", "compatibility": "yes"},
	"works_with": ["Sprite2D", "AnimatedSprite2D", "TextureRect", "any CanvasItem"],
	"textures": {"noise_texture": {"type": "noise", "noise": "simplex_smooth", "frequency": 0.04, "octaves": 4, "seamless": true}}
}
*/
shader_type canvas_item;

// The node's colour (vertex colour and modulate). In fragment(), COLOR
// already holds the texture times this, so it is kept apart here.
varying vec4 vertex_color;

/** How far the sprite has burnt away: 0 whole, 1 gone. */
uniform float progress : hint_range(0.0, 1.0) = 0.35;
/** Colour of the burning edge. */
uniform vec4 edge_color : source_color = vec4(1.0, 0.5, 0.1, 1.0);
/** Width of the burning edge in noise units. */
uniform float edge_width : hint_range(0.0, 0.3) = 0.08;
/** Brightness of the edge (above 1 glows with HDR 2D or a glow environment). */
uniform float intensity : hint_range(0.0, 8.0) = 1.5;
/** Size of the pattern (larger is finer). */
uniform float scale : hint_range(0.1, 8.0) = 1.0;
/** Noise that decides where the sprite burns first. */
uniform sampler2D noise_texture : hint_default_white, filter_linear_mipmap, repeat_enable;

void vertex() {
	vertex_color = COLOR;
}

void fragment() {
	vec4 sprite = texture(TEXTURE, UV) * vertex_color;
	float n = texture(noise_texture, UV * scale).r;
	float threshold = progress * (1.0 + edge_width * 2.0) - edge_width;
	float keep = step(threshold, n);
	float edge = (1.0 - smoothstep(threshold, threshold + edge_width, n)) * keep;
	COLOR.rgb = mix(sprite.rgb, edge_color.rgb * intensity, edge);
	COLOR.a = sprite.a * keep;
}
