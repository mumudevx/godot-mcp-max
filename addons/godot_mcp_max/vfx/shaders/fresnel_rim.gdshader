/* @template
{
	"title": "Fresnel rim",
	"category": "stylized",
	"for": "3d",
	"description": "A glowing rim where the surface turns away from the camera: for ghosts, selected units, shields, magic items and to lift characters off a dark background.",
	"needs": [],
	"renderers": {"forward_plus": "yes", "mobile": "yes", "compatibility": "yes"},
	"works_with": ["MeshInstance3D", "CSGShape3D", "MultiMeshInstance3D"],
	"notes": ["body_alpha below 1 makes the inside see-through (a ghost); the rim stays."]
}
*/
shader_type spatial;
render_mode blend_mix, depth_draw_opaque;

/** Colour of the surface. */
uniform vec4 tint : source_color = vec4(0.2, 0.22, 0.3, 1.0);
/** Colour of the rim. */
uniform vec4 rim_color : source_color = vec4(0.3, 0.75, 1.0, 1.0);
/** Brightness of the rim. */
uniform float intensity : hint_range(0.0, 16.0) = 2.5;
/** How thin the rim is (higher is thinner). */
uniform float rim_power : hint_range(0.5, 16.0) = 3.0;
/** Opacity of the inside of the surface (the rim stays opaque). */
uniform float body_alpha : hint_range(0.0, 1.0) = 1.0;
/** Roughness of the surface. */
uniform float roughness : hint_range(0.0, 1.0) = 0.6;

void fragment() {
	float facing = clamp(dot(NORMAL, VIEW), 0.0, 1.0);
	float rim = pow(1.0 - facing, rim_power);
	ALBEDO = tint.rgb;
	ROUGHNESS = roughness;
	EMISSION = rim_color.rgb * rim * intensity;
	if (body_alpha < 1.0) {
		ALPHA = clamp(body_alpha + rim, 0.0, 1.0);
	}
}
