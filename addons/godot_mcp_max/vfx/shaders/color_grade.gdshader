/* @template
{
	"title": "Colour grade",
	"category": "post",
	"for": "post",
	"description": "Grades the final image like a colourist: lift (shadows), gamma (mids) and gain (highlights) colours, exposure, contrast, saturation, warmth and a tint. Gives a game one consistent mood.",
	"needs": ["screen texture"],
	"renderers": {"forward_plus": "yes", "mobile": "yes", "compatibility": "yes"},
	"works_with": ["ColorRect (full screen, in a CanvasLayer)"],
	"post": {"method": "canvas_layer"},
	"notes": ["The defaults are a visible, gentle grade: warmer highlights, slightly cool shadows, a little more contrast and colour. Neutral values (black lift, white gamma and gain, 0 exposure and temperature, 1 contrast and saturation) leave the image unchanged; nudge one at a time from there."]
}
*/
shader_type canvas_item;

uniform sampler2D screen_texture : hint_screen_texture, filter_linear_mipmap;
/** Exposure in stops (+1 doubles the brightness). */
uniform float exposure : hint_range(-4.0, 4.0) = 0.0;
/** Contrast around mid grey. */
uniform float contrast : hint_range(0.0, 2.0) = 1.15;
/** Saturation (0 grey, 1 unchanged). */
uniform float saturation : hint_range(0.0, 2.0) = 1.2;
/** Warmth: positive warmer (orange), negative cooler (blue). */
uniform float temperature : hint_range(-1.0, 1.0) = 0.5;
/** Colour added to the shadows (black leaves them). */
uniform vec4 lift : source_color = vec4(0.0, 0.06, 0.12, 1.0);
/** Colour multiplier of the mid-tones as a gamma (white leaves them). */
uniform vec4 gamma : source_color = vec4(1.0, 1.0, 1.0, 1.0);
/** Colour multiplier of the highlights (white leaves them). */
uniform vec4 gain : source_color = vec4(1.06, 1.0, 0.9, 1.0);
/** Colour multiplied over everything (white leaves it). */
uniform vec4 tint : source_color = vec4(1.0, 1.0, 1.0, 1.0);
/** Strength of the whole grade (0 off, 1 full). */
uniform float amount : hint_range(0.0, 1.0) = 1.0;

void fragment() {
	vec3 original = textureLod(screen_texture, SCREEN_UV, 0.0).rgb;
	vec3 c = original * exp2(exposure);
	c *= vec3(1.0 + temperature * 0.1, 1.0, 1.0 - temperature * 0.1);
	// Lift, gamma, gain.
	c = gain.rgb * (c + lift.rgb * 0.5 * (1.0 - c));
	c = pow(max(c, vec3(0.0)), 1.0 / max(gamma.rgb, vec3(0.01)));
	c = (c - 0.5) * contrast + 0.5;
	float luminance = dot(c, vec3(0.2126, 0.7152, 0.0722));
	c = mix(vec3(luminance), c, saturation);
	c *= tint.rgb;
	COLOR = vec4(mix(original, max(c, vec3(0.0)), amount), 1.0);
}
