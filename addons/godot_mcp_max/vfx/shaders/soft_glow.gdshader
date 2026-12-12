/* @template
{
	"title": "Soft glow",
	"category": "fx",
	"for": "3d",
	"description": "A soft round glow that always faces the camera: the bright heart of an orb, a muzzle flash, a lamp halo or a lens bloom without post-processing.",
	"needs": [],
	"renderers": {"forward_plus": "yes", "mobile": "yes", "compatibility": "yes"},
	"works_with": ["MeshInstance3D (a QuadMesh)"]
}
*/
shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, shadows_disabled, fog_disabled;

/** Colour of the glow. */
uniform vec4 tint : source_color = vec4(1.0, 0.8, 0.5, 1.0);
/** Brightness at the centre. */
uniform float intensity : hint_range(0.0, 16.0) = 2.0;
/** How fast the glow falls off from the centre (higher is tighter). */
uniform float falloff : hint_range(0.5, 8.0) = 2.5;
/** Size of the white-hot centre (0 none). */
uniform float core_size : hint_range(0.0, 0.5) = 0.08;
/** Turn the quad to face the camera. */
uniform bool billboard = true;

void vertex() {
	if (billboard) {
		mat4 facing = mat4(INV_VIEW_MATRIX[0], INV_VIEW_MATRIX[1], INV_VIEW_MATRIX[2], MODEL_MATRIX[3]);
		facing = facing * mat4(
			vec4(length(MODEL_MATRIX[0].xyz), 0.0, 0.0, 0.0),
			vec4(0.0, length(MODEL_MATRIX[1].xyz), 0.0, 0.0),
			vec4(0.0, 0.0, length(MODEL_MATRIX[2].xyz), 0.0),
			vec4(0.0, 0.0, 0.0, 1.0));
		MODELVIEW_MATRIX = VIEW_MATRIX * facing;
	}
}

void fragment() {
	float radius = length(UV - 0.5) * 2.0;
	float glow = pow(clamp(1.0 - radius, 0.0, 1.0), falloff);
	float core = core_size > 0.0 ? 1.0 - smoothstep(core_size * 0.5, core_size, radius) : 0.0;
	ALBEDO = (tint.rgb * glow + vec3(core)) * intensity;
}
