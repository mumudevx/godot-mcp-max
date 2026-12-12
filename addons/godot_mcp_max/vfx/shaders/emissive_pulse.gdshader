/* @template
{
	"title": "Emissive pulse",
	"category": "surface",
	"for": "3d",
	"description": "A surface that glows and breathes: the emission rises and falls over time. For power cores, pickups, warning lights and runes.",
	"needs": [],
	"renderers": {"forward_plus": "yes", "mobile": "yes", "compatibility": "yes"},
	"works_with": ["MeshInstance3D", "CSGShape3D", "MultiMeshInstance3D"],
	"notes": ["Glow in the WorldEnvironment makes the light bleed around the object."]
}
*/
shader_type spatial;

/** Base colour of the surface. */
uniform vec4 tint : source_color = vec4(0.15, 0.15, 0.18, 1.0);
/** Colour of the glow. */
uniform vec4 emission_color : source_color = vec4(0.2, 0.8, 1.0, 1.0);
/** Brightness of the glow at its peak. */
uniform float intensity : hint_range(0.0, 16.0) = 3.0;
/** Pulses per second. */
uniform float speed : hint_range(0.0, 10.0) = 1.0;
/** Glow between pulses, as a share of the peak. */
uniform float min_level : hint_range(0.0, 1.0) = 0.15;
/** Shape of the pulse: 1 is a smooth wave, higher values give short flashes. */
uniform float sharpness : hint_range(1.0, 8.0) = 1.5;
/** Where the surface glows (white glows, black does not); everywhere when not set. */
uniform sampler2D emission_mask : hint_default_white, filter_linear_mipmap, repeat_enable;
/** Roughness of the surface. */
uniform float roughness : hint_range(0.0, 1.0) = 0.4;

void fragment() {
	float wave = 0.5 + 0.5 * sin(TIME * speed * TAU);
	float level = mix(min_level, 1.0, pow(wave, sharpness));
	float mask = texture(emission_mask, UV).r;
	ALBEDO = tint.rgb;
	ROUGHNESS = roughness;
	EMISSION = emission_color.rgb * intensity * level * mask;
}
