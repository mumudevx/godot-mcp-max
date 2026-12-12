/* @template
{
	"title": "Triplanar",
	"category": "surface",
	"for": "3d",
	"description": "Projects a texture from the three world axes and blends where they meet, so rocks, cliffs and level blocks need no UVs and never stretch.",
	"needs": ["a texture (a stone-like noise is made for you)"],
	"renderers": {"forward_plus": "yes", "mobile": "yes", "compatibility": "yes"},
	"works_with": ["MeshInstance3D", "CSGShape3D", "MultiMeshInstance3D"],
	"textures": {"albedo_texture": {"type": "noise", "noise": "cellular", "frequency": 0.03, "octaves": 3, "seamless": true}},
	"notes": ["The projection is in world space: moving the object slides the texture over it; set world_space false to keep it on the object."]
}
*/
shader_type spatial;

/** Colour where the texture is bright. */
uniform vec4 tint : source_color = vec4(0.72, 0.68, 0.62, 1.0);
/** Colour where the texture is dark. */
uniform vec4 tint_dark : source_color = vec4(0.32, 0.3, 0.29, 1.0);
/** The texture to project; its brightness mixes tint_dark and tint. */
uniform sampler2D albedo_texture : source_color, hint_default_white, filter_linear_mipmap_anisotropic, repeat_enable;
/** Texture repeats per metre. */
uniform float scale : hint_range(0.01, 10.0) = 0.5;
/** How sharp the change between the three projections is. */
uniform float blend_sharpness : hint_range(1.0, 32.0) = 6.0;
/** Roughness of the surface. */
uniform float roughness : hint_range(0.0, 1.0) = 0.85;
/** Project in world space (true) or in the object's own space (false). */
uniform bool world_space = true;

varying vec3 triplanar_position;
varying vec3 triplanar_normal;

void vertex() {
	if (world_space) {
		triplanar_position = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
		triplanar_normal = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
	} else {
		triplanar_position = VERTEX;
		triplanar_normal = NORMAL;
	}
}

void fragment() {
	vec3 weights = pow(abs(triplanar_normal), vec3(blend_sharpness));
	weights /= max(weights.x + weights.y + weights.z, 0.0001);
	vec3 p = triplanar_position * scale;
	float value = texture(albedo_texture, p.zy).r * weights.x
		+ texture(albedo_texture, p.xz).r * weights.y
		+ texture(albedo_texture, p.xy).r * weights.z;
	ALBEDO = mix(tint_dark.rgb, tint.rgb, value);
	ROUGHNESS = roughness;
}
