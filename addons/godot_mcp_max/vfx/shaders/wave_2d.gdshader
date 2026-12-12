/* @template
{
	"title": "Wave 2D",
	"category": "canvas_2d",
	"for": "2d",
	"description": "Makes a sprite ripple like a flag, a reflection in water or a heat shimmer: rows shift sideways in a moving wave.",
	"needs": [],
	"renderers": {"forward_plus": "yes", "mobile": "yes", "compatibility": "yes"},
	"works_with": ["Sprite2D", "AnimatedSprite2D", "TextureRect", "any CanvasItem"],
	"notes": ["Parts pushed past the sprite's edge are cut off; leave a transparent margin in the texture for large amplitudes."]
}
*/
shader_type canvas_item;

// The node's colour (vertex colour and modulate). In fragment(), COLOR
// already holds the texture times this, so it is kept apart here.
varying vec4 vertex_color;

/** How far the rows move, as a share of the sprite's width. */
uniform float amplitude : hint_range(0.0, 0.2) = 0.02;
/** Waves over the sprite's height. */
uniform float frequency : hint_range(0.0, 20.0) = 3.0;
/** Speed of the wave. */
uniform float speed : hint_range(0.0, 10.0) = 2.0;
/** Also wave up and down (0 only sideways). */
uniform float vertical : hint_range(0.0, 1.0) = 0.0;
/** Hold the top edge still (a flag on a pole is held on its left: use pin_left). */
uniform bool pin_top = false;
/** Hold the left edge still. */
uniform bool pin_left = false;

void vertex() {
	vertex_color = COLOR;
}

void fragment() {
	float hold = 1.0;
	if (pin_top) {
		hold *= UV.y;
	}
	if (pin_left) {
		hold *= UV.x;
	}
	vec2 offset = vec2(
		sin(UV.y * frequency * TAU + TIME * speed),
		sin(UV.x * frequency * TAU + TIME * speed * 1.3) * vertical
	) * amplitude * hold;
	vec2 uv = UV + offset;
	vec4 sprite = texture(TEXTURE, uv);
	if (uv.x < 0.0 || uv.y < 0.0 || uv.x > 1.0 || uv.y > 1.0) {
		sprite = vec4(0.0);
	}
	COLOR = sprite * vertex_color;
}
