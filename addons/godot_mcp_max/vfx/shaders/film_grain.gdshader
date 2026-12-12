/* @template
{
	"title": "Film grain",
	"category": "post",
	"for": "post",
	"description": "Fine moving noise over the image like film stock or a sensor in low light: hides banding in dark gradients and adds texture to horror and noir looks.",
	"needs": ["screen texture"],
	"renderers": {"forward_plus": "yes", "mobile": "yes", "compatibility": "yes"},
	"works_with": ["ColorRect (full screen, in a CanvasLayer)"],
	"post": {"method": "canvas_layer"}
}
*/
shader_type canvas_item;

uniform sampler2D screen_texture : hint_screen_texture, filter_linear_mipmap;
/** Strength of the grain. */
uniform float intensity : hint_range(0.0, 1.0) = 0.08;
/** Size of a grain in pixels. */
uniform float grain_size : hint_range(1.0, 8.0) = 1.5;
/** New grain patterns per second. */
uniform float speed : hint_range(0.0, 60.0) = 24.0;
/** 1 puts the grain mostly in the darks and mids, as film does; 0 evenly. */
uniform float shadow_bias : hint_range(0.0, 1.0) = 0.6;
/** Coloured grain (1) or grey grain (0). */
uniform float colored : hint_range(0.0, 1.0) = 0.0;

float hash(vec2 p) {
	p = fract(p * vec2(123.34, 456.21));
	p += dot(p, p + 45.32);
	return fract(p.x * p.y);
}

void fragment() {
	vec3 colour = textureLod(screen_texture, SCREEN_UV, 0.0).rgb;
	vec2 cell = floor(FRAGCOORD.xy / grain_size);
	float frame = floor(TIME * speed);
	float grey = hash(cell + frame * 1.37) - 0.5;
	vec3 noise = mix(vec3(grey), vec3(grey, hash(cell + frame * 2.11 + 7.0) - 0.5, hash(cell + frame * 3.07 + 13.0) - 0.5), colored);
	float luminance = dot(colour, vec3(0.299, 0.587, 0.114));
	float response = mix(1.0, 1.0 - smoothstep(0.2, 1.0, luminance) * 0.8, shadow_bias);
	COLOR = vec4(colour + noise * intensity * response, 1.0);
}
