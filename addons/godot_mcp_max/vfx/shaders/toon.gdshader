/* @template
{
	"title": "Toon",
	"category": "stylized",
	"for": "3d",
	"description": "Cel shading: light in a few hard bands, a rim light on the silhouette and a small hard specular highlight.",
	"needs": [],
	"renderers": {"forward_plus": "yes", "mobile": "yes", "compatibility": "yes"},
	"works_with": ["MeshInstance3D", "CSGShape3D", "MultiMeshInstance3D"],
	"notes": ["Pair it with the outline template (slot next_pass) for an inked look."]
}
*/
shader_type spatial;
render_mode diffuse_toon, specular_toon;

/** Base colour of the surface. */
uniform vec4 tint : source_color = vec4(0.85, 0.45, 0.3, 1.0);
/** Colour mixed into the shadowed side, so shadows are not just darker. */
uniform vec4 shadow_tint : source_color = vec4(0.35, 0.3, 0.55, 1.0);
/** Number of light bands. */
uniform float bands : hint_range(1.0, 6.0, 1.0) = 3.0;
/** Softness of the edges between bands (0 is a hard step). */
uniform float band_softness : hint_range(0.0, 0.5) = 0.04;
/** Colour of the rim light on the silhouette. */
uniform vec4 rim_color : source_color = vec4(1.0, 0.95, 0.85, 1.0);
/** Width of the rim (0 turns it off). */
uniform float rim_width : hint_range(0.0, 1.0) = 0.25;
/** Size of the specular highlight (0 turns it off). */
uniform float specular_size : hint_range(0.0, 1.0) = 0.3;
/** Strength of the specular highlight. */
uniform float specular_strength : hint_range(0.0, 2.0) = 0.6;

void fragment() {
	ALBEDO = tint.rgb;
	ROUGHNESS = 1.0;
	SPECULAR = 0.0;
}

// Light level in bands: 0 for the darkest band, 1 for the brightest.
float banded(float x) {
	float scaled = clamp(x, 0.0, 0.9999) * bands;
	float band = floor(scaled);
	float blend = band_softness > 0.0 ? smoothstep(1.0 - band_softness * 2.0, 1.0, fract(scaled)) : 0.0;
	return clamp((band + blend) / max(bands - 1.0, 1.0), 0.0, 1.0);
}

void light() {
	float facing = dot(NORMAL, LIGHT) * 0.5 + 0.5;
	float level = banded(facing * ATTENUATION);
	// DIFFUSE_LIGHT is multiplied by ALBEDO afterwards.
	DIFFUSE_LIGHT += mix(shadow_tint.rgb, vec3(1.0), level) * LIGHT_COLOR / PI;
	// A hard specular highlight.
	if (specular_size > 0.0) {
		vec3 half_vector = normalize(LIGHT + VIEW);
		float spec = pow(max(dot(NORMAL, half_vector), 0.0), mix(400.0, 16.0, specular_size));
		SPECULAR_LIGHT += step(0.5, spec) * specular_strength * LIGHT_COLOR * ATTENUATION / PI;
	}
	// A rim on the lit side of the silhouette.
	if (rim_width > 0.0) {
		float rim = 1.0 - max(dot(NORMAL, VIEW), 0.0);
		float mask = smoothstep(1.0 - rim_width, 1.0 - rim_width + 0.04, rim) * smoothstep(0.35, 0.6, facing);
		// Added as specular so the rim keeps its own colour.
		SPECULAR_LIGHT += mask * rim_color.rgb * LIGHT_COLOR / PI;
	}
}
