/* @template
{
	"title": "Palette swap 2D",
	"category": "canvas_2d",
	"for": "2d",
	"description": "Replaces up to four colours of a sprite with others: team colours, enemy variants, damage states and seasonal skins from one texture.",
	"needs": [],
	"renderers": {"forward_plus": "yes", "mobile": "yes", "compatibility": "yes"},
	"works_with": ["Sprite2D", "AnimatedSprite2D", "TextureRect", "any CanvasItem"],
	"notes": ["Works best on pixel art and flat colours; tolerance takes in near colours (anti-aliased edges, compression)."]
}
*/
shader_type canvas_item;

// The node's colour (vertex colour and modulate). In fragment(), COLOR
// already holds the texture times this, so it is kept apart here.
varying vec4 vertex_color;

/** First colour to replace. */
uniform vec4 from_color_1 : source_color = vec4(1.0, 0.0, 0.0, 1.0);
/** What the first colour becomes. */
uniform vec4 to_color_1 : source_color = vec4(0.0, 0.4, 1.0, 1.0);
/** Second colour to replace. */
uniform vec4 from_color_2 : source_color = vec4(0.0, 1.0, 0.0, 1.0);
/** What the second colour becomes. */
uniform vec4 to_color_2 : source_color = vec4(0.0, 1.0, 0.0, 1.0);
/** Third colour to replace. */
uniform vec4 from_color_3 : source_color = vec4(0.0, 0.0, 1.0, 1.0);
/** What the third colour becomes. */
uniform vec4 to_color_3 : source_color = vec4(0.0, 0.0, 1.0, 1.0);
/** Fourth colour to replace. */
uniform vec4 from_color_4 : source_color = vec4(1.0, 1.0, 0.0, 1.0);
/** What the fourth colour becomes. */
uniform vec4 to_color_4 : source_color = vec4(1.0, 1.0, 0.0, 1.0);
/** How far a colour may be from a source colour and still be replaced. */
uniform float tolerance : hint_range(0.0, 1.0) = 0.1;
/** Keep the shading: a darker pixel of a source colour becomes a darker target colour. */
uniform bool keep_shading = true;

// How far colour is from a source colour (0 is a match) and, with
// keep_shading, the brightness of colour relative to it.
vec2 distance_to(vec3 colour, vec3 from_colour) {
	if (!keep_shading) {
		return vec2(length(colour - from_colour), 1.0);
	}
	// Compare hue and saturation: scale the source to the pixel's
	// brightness first.
	float source_bright = max(max(from_colour.r, from_colour.g), from_colour.b);
	float bright = max(max(colour.r, colour.g), colour.b);
	float ratio = source_bright > 0.0 ? bright / source_bright : 1.0;
	return vec2(length(colour - from_colour * ratio), ratio);
}

void vertex() {
	vertex_color = COLOR;
}

void fragment() {
	vec4 sprite = texture(TEXTURE, UV);
	vec3 colour = sprite.rgb;
	vec2 m1 = distance_to(sprite.rgb, from_color_1.rgb);
	vec2 m2 = distance_to(sprite.rgb, from_color_2.rgb);
	vec2 m3 = distance_to(sprite.rgb, from_color_3.rgb);
	vec2 m4 = distance_to(sprite.rgb, from_color_4.rgb);
	if (m1.x <= tolerance) {
		colour = to_color_1.rgb * m1.y;
	} else if (m2.x <= tolerance) {
		colour = to_color_2.rgb * m2.y;
	} else if (m3.x <= tolerance) {
		colour = to_color_3.rgb * m3.y;
	} else if (m4.x <= tolerance) {
		colour = to_color_4.rgb * m4.y;
	}
	COLOR = vec4(colour, sprite.a) * vertex_color;
}
