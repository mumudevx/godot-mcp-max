/* @template
{
	"title": "Shine 2D",
	"category": "canvas_2d",
	"for": "2d",
	"description": "A bright band that sweeps across a sprite now and then: coins, gems, pickups, buttons and logos that catch the light.",
	"needs": [],
	"renderers": {"forward_plus": "yes", "mobile": "yes", "compatibility": "yes"},
	"works_with": ["Sprite2D", "AnimatedSprite2D", "TextureRect", "Button", "any CanvasItem"],
	"notes": ["Set speed 0 and animate progress (0 to 1) to sweep on demand."]
}
*/
shader_type canvas_item;

// The node's colour (vertex colour and modulate). In fragment(), COLOR
// already holds the texture times this, so it is kept apart here.
varying vec4 vertex_color;

/** Colour of the shine. */
uniform vec4 shine_color : source_color = vec4(1.0, 1.0, 0.92, 1.0);
/** Brightness of the shine. */
uniform float intensity : hint_range(0.0, 4.0) = 0.9;
/** Width of the band as a share of the sprite. */
uniform float width : hint_range(0.01, 1.0) = 0.18;
/** Angle of the band in degrees (0 is vertical). */
uniform float angle : hint_range(-90.0, 90.0) = 25.0;
/** Sweeps per second (0: use progress). */
uniform float speed : hint_range(0.0, 4.0) = 0.5;
/** Share of each cycle the sweep takes; the rest is a pause. */
uniform float sweep_share : hint_range(0.05, 1.0) = 0.35;
/** Position of the band when speed is 0: 0 before the left edge, 1 past the right. */
uniform float progress : hint_range(0.0, 1.0) = 0.5;

void vertex() {
	vertex_color = COLOR;
}

void fragment() {
	vec4 sprite = texture(TEXTURE, UV) * vertex_color;
	float position = progress;
	if (speed > 0.0) {
		float cycle = fract(TIME * speed);
		position = clamp(cycle / sweep_share, 0.0, 1.0);
	}
	float slope = tan(radians(angle));
	float across = UV.x + (UV.y - 0.5) * slope;
	float centre = mix(-width - abs(slope) * 0.5, 1.0 + width + abs(slope) * 0.5, position);
	float band = 1.0 - smoothstep(0.0, width * 0.5, abs(across - centre));
	COLOR = vec4(sprite.rgb + shine_color.rgb * band * intensity * sprite.a, sprite.a);
}
