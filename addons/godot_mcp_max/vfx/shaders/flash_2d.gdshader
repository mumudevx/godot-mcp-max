/* @template
{
	"title": "Flash 2D",
	"category": "canvas_2d",
	"for": "2d",
	"description": "Flashes a sprite a solid colour, keeping its shape: the classic hit flash. Animate flash from 1 back to 0 over a tenth of a second.",
	"needs": [],
	"renderers": {"forward_plus": "yes", "mobile": "yes", "compatibility": "yes"},
	"works_with": ["Sprite2D", "AnimatedSprite2D", "TextureRect", "any CanvasItem"],
	"notes": ["Tween it from code: create_tween().tween_property(sprite, \"material:shader_parameter/flash\", 0.0, 0.12).from(1.0)"]
}
*/
shader_type canvas_item;

// The node's colour (vertex colour and modulate). In fragment(), COLOR
// already holds the texture times this, so it is kept apart here.
varying vec4 vertex_color;

/** Colour of the flash. */
uniform vec4 flash_color : source_color = vec4(1.0, 1.0, 1.0, 1.0);
/** Flash amount: 0 the normal sprite, 1 the flash colour. */
uniform float flash : hint_range(0.0, 1.0) = 0.0;

void vertex() {
	vertex_color = COLOR;
}

void fragment() {
	vec4 sprite = texture(TEXTURE, UV) * vertex_color;
	COLOR = vec4(mix(sprite.rgb, flash_color.rgb, flash), sprite.a);
}
