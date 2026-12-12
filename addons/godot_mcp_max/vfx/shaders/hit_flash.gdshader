/* @template
{
	"title": "Hit flash",
	"category": "fx",
	"for": "3d",
	"description": "Flashes the object a solid colour when it takes damage: animate flash from 1 back to 0 over a tenth of a second.",
	"needs": [],
	"renderers": {"forward_plus": "yes", "mobile": "yes", "compatibility": "yes"},
	"works_with": ["MeshInstance3D", "CSGShape3D", "MultiMeshInstance3D"],
	"notes": ["Tween it from code: create_tween().tween_property(mesh, \"material_override:shader_parameter/flash\", 0.0, 0.12).from(1.0)"]
}
*/
shader_type spatial;

/** Colour of the surface. */
uniform vec4 tint : source_color = vec4(0.7, 0.3, 0.25, 1.0);
/** Texture of the surface (multiplied by tint). */
uniform sampler2D albedo_texture : source_color, hint_default_white, filter_linear_mipmap, repeat_enable;
/** Colour of the flash. */
uniform vec4 flash_color : source_color = vec4(1.0, 1.0, 1.0, 1.0);
/** Flash amount: 0 the normal surface, 1 the flash colour. */
uniform float flash : hint_range(0.0, 1.0) = 0.0;
/** Roughness of the surface. */
uniform float roughness : hint_range(0.0, 1.0) = 0.7;

void fragment() {
	vec3 base = texture(albedo_texture, UV).rgb * tint.rgb;
	// At full flash the surface takes no light and shows the flash colour
	// exactly, whatever the lighting.
	ALBEDO = base * (1.0 - flash);
	SPECULAR = 0.5 * (1.0 - flash);
	ROUGHNESS = mix(roughness, 1.0, flash);
	EMISSION = flash_color.rgb * flash;
}
