/* @template
{
	"title": "Detail blend",
	"category": "surface",
	"for": "3d",
	"description": "A base colour or texture with a fine detail texture tiled over it that fades out with distance, so large surfaces look rich up close without visible tiling far away.",
	"needs": ["a detail texture (a fine noise is made for you)"],
	"renderers": {"forward_plus": "yes", "mobile": "yes", "compatibility": "yes"},
	"works_with": ["MeshInstance3D", "CSGShape3D", "MultiMeshInstance3D"],
	"textures": {"detail_texture": {"type": "noise", "noise": "simplex_smooth", "frequency": 0.06, "octaves": 5, "seamless": true}}
}
*/
shader_type spatial;

/** Base colour of the surface. */
uniform vec4 tint : source_color = vec4(0.42, 0.55, 0.3, 1.0);
/** Base texture (multiplied by tint); white when not set. */
uniform sampler2D albedo_texture : source_color, hint_default_white, filter_linear_mipmap, repeat_enable;
/** Fine texture laid over the base; mid grey leaves the base unchanged. */
uniform sampler2D detail_texture : hint_default_white, filter_linear_mipmap_anisotropic, repeat_enable;
/** Detail repeats per UV unit. */
uniform float detail_scale : hint_range(1.0, 64.0) = 12.0;
/** How much the detail darkens and brightens the base. */
uniform float detail_strength : hint_range(0.0, 1.0) = 0.6;
/** Distance in metres where the detail has faded out. */
uniform float detail_fade_distance : hint_range(1.0, 200.0) = 25.0;
/** Roughness of the surface. */
uniform float roughness : hint_range(0.0, 1.0) = 0.9;

void fragment() {
	vec3 base = texture(albedo_texture, UV).rgb * tint.rgb;
	float detail = texture(detail_texture, UV * detail_scale).r;
	float distance_to_camera = length(VERTEX);
	float fade = 1.0 - smoothstep(detail_fade_distance * 0.5, detail_fade_distance, distance_to_camera);
	// Overlay-style: 0.5 keeps the base, below darkens, above brightens.
	float amount = (detail - 0.5) * 2.0 * detail_strength * fade;
	ALBEDO = clamp(base * (1.0 + amount), vec3(0.0), vec3(1.0));
	ROUGHNESS = clamp(roughness - amount * 0.15, 0.0, 1.0);
}
