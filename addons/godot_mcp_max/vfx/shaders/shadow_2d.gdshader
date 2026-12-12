/* @template
{
	"title": "Shadow 2D",
	"category": "canvas_2d",
	"for": "2d",
	"description": "A soft drop shadow of the sprite's own shape behind it: lifts characters, items and UI icons off the background.",
	"needs": [],
	"renderers": {"forward_plus": "yes", "mobile": "yes", "compatibility": "yes"},
	"works_with": ["Sprite2D", "AnimatedSprite2D", "TextureRect"],
	"notes": ["The quad grows to make room for the shadow; a sprite using a region or an atlas texture gets the shadow cut at the region's edges."]
}
*/
shader_type canvas_item;

// The node's colour (vertex colour and modulate). In fragment(), COLOR
// already holds the texture times this, so it is kept apart here.
varying vec4 vertex_color;

/** Colour and opacity of the shadow. */
uniform vec4 shadow_color : source_color = vec4(0.0, 0.0, 0.0, 0.5);
/** Offset of the shadow in texture pixels (x right, y down). */
uniform vec2 offset = vec2(4.0, 6.0);
/** Blur of the shadow in texture pixels. */
uniform float softness : hint_range(0.0, 16.0) = 3.0;

void vertex() {
	vertex_color = COLOR;
	float margin = max(abs(offset.x), abs(offset.y)) + softness;
	VERTEX += (UV * 2.0 - 1.0) * margin;
	UV = (UV - 0.5) * (1.0 + 2.0 * margin * TEXTURE_PIXEL_SIZE) + 0.5;
}

// 1 inside the texture, 0 in the margin the quad grew by.
float inside(vec2 uv) {
	return step(0.0, uv.x) * step(0.0, uv.y) * step(uv.x, 1.0) * step(uv.y, 1.0);
}

void fragment() {
	vec4 own = texture(TEXTURE, UV) * inside(UV) * vertex_color;
	vec2 source = UV - offset * TEXTURE_PIXEL_SIZE;
	float shadow = 0.0;
	if (softness > 0.0) {
		float total = 0.0;
		for (int x = -2; x <= 2; x++) {
			for (int y = -2; y <= 2; y++) {
				float w = 1.0 / (1.0 + float(x * x + y * y));
				vec2 tap = source + vec2(float(x), float(y)) * TEXTURE_PIXEL_SIZE * softness * 0.5;
				shadow += texture(TEXTURE, tap).a * inside(tap) * w;
				total += w;
			}
		}
		shadow /= total;
	} else {
		shadow = texture(TEXTURE, source).a * inside(source);
	}
	float shadow_alpha = shadow * shadow_color.a;
	// The sprite over its shadow.
	float alpha = own.a + shadow_alpha * (1.0 - own.a);
	vec3 colour = (own.rgb * own.a + shadow_color.rgb * shadow_alpha * (1.0 - own.a)) / max(alpha, 0.0001);
	COLOR = vec4(colour, alpha);
}
