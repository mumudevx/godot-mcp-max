/* @template
{
	"title": "Outline 2D",
	"category": "canvas_2d",
	"for": "2d",
	"description": "An outline around a sprite's shape, drawn outside its pixels: for selection, highlighting what can be picked up, and a cartoon look.",
	"needs": [],
	"renderers": {"forward_plus": "yes", "mobile": "yes", "compatibility": "yes"},
	"works_with": ["Sprite2D", "AnimatedSprite2D", "TextureRect"],
	"notes": ["The quad grows by edge_width pixels on each side so the line has room; a sprite using a region or an atlas texture gets the line at the region's edges instead."]
}
*/
shader_type canvas_item;

// The node's colour (vertex colour and modulate). In fragment(), COLOR
// already holds the texture times this, so it is kept apart here.
varying vec4 vertex_color;

/** Colour of the line. */
uniform vec4 edge_color : source_color = vec4(1.0, 0.85, 0.2, 1.0);
/** Thickness of the line in texture pixels. */
uniform float edge_width : hint_range(0.0, 16.0) = 2.0;
/** Alpha above which a pixel counts as part of the shape. */
uniform float alpha_threshold : hint_range(0.0, 1.0) = 0.3;

void vertex() {
	vertex_color = COLOR;
	vec2 grow = (UV * 2.0 - 1.0) * edge_width;
	VERTEX += grow;
	UV = (UV - 0.5) * (1.0 + 2.0 * edge_width * TEXTURE_PIXEL_SIZE) + 0.5;
}

// 1 inside the texture, 0 in the margin the quad grew by.
float inside(vec2 uv) {
	return step(0.0, uv.x) * step(0.0, uv.y) * step(uv.x, 1.0) * step(uv.y, 1.0);
}

void fragment() {
	vec4 own = texture(TEXTURE, UV) * inside(UV);
	float around = 0.0;
	if (edge_width > 0.0) {
		vec2 step_size = TEXTURE_PIXEL_SIZE * edge_width;
		// Two rings of taps: the full width and half of it, so thin
		// parts of the shape are not missed.
		for (int i = 0; i < 16; i++) {
			float angle = float(i) / 16.0 * TAU;
			vec2 direction = vec2(cos(angle), sin(angle));
			vec2 far_uv = UV + direction * step_size;
			vec2 near_uv = UV + direction * step_size * 0.5;
			around = max(around, texture(TEXTURE, far_uv).a * inside(far_uv));
			around = max(around, texture(TEXTURE, near_uv).a * inside(near_uv));
		}
	}
	float line = step(alpha_threshold, around) * (1.0 - step(alpha_threshold, own.a));
	vec4 sprite = own * vertex_color;
	COLOR = mix(sprite, edge_color, line * edge_color.a);
	COLOR.a = max(sprite.a, line * edge_color.a);
}
