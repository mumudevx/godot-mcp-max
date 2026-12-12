/* @template
{
	"title": "Soft additive particle",
	"category": "fx",
	"for": "3d",
	"description": "A material for glowing particles (sparks, embers, magic, flames): additive, facing the camera, coloured by the particle colour, and soft where it meets other surfaces instead of cut by a hard line.",
	"needs": ["depth texture", "a soft round texture (made for you)"],
	"renderers": {"forward_plus": "yes", "mobile": "yes", "compatibility": "yes"},
	"works_with": ["GPUParticles3D draw pass mesh", "CPUParticles3D mesh", "MeshInstance3D"],
	"textures": {"albedo_texture": {"type": "gradient", "fill": "radial", "from": [0.5, 0.5], "to": [1.0, 0.5], "colors": ["#ffffffff", "#ffffff70", "#ffffff00"], "offsets": [0.0, 0.3, 1.0]}},
	"notes": ["Give it to the quad of a particle system's draw pass (material of the mesh); particle colour and scale come through."]
}
*/
shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, shadows_disabled, fog_disabled;

uniform sampler2D depth_texture : hint_depth_texture, filter_nearest;
/** Colour multiplied with the particle colour. */
uniform vec4 tint : source_color = vec4(1.0, 0.75, 0.4, 1.0);
/** Brightness. */
uniform float intensity : hint_range(0.0, 16.0) = 2.0;
/** Shape of each particle (white where it is solid). */
uniform sampler2D albedo_texture : source_color, hint_default_white, filter_linear_mipmap, repeat_disable;
/** Distance in metres over which the particle fades into surfaces it touches. */
uniform float softness : hint_range(0.0, 4.0) = 0.4;
/** Turn the quad to face the camera, keeping the particle's size and spin. */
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
		MODELVIEW_NORMAL_MATRIX = mat3(MODELVIEW_MATRIX);
	}
}

void fragment() {
	vec4 shape = texture(albedo_texture, UV);
	float fade = 1.0;
	if (softness > 0.0) {
		float raw_depth = texture(depth_texture, SCREEN_UV).r;
#if CURRENT_RENDERER == RENDERER_COMPATIBILITY
		vec3 ndc = vec3(SCREEN_UV, raw_depth) * 2.0 - 1.0;
#else
		vec3 ndc = vec3(SCREEN_UV * 2.0 - 1.0, raw_depth);
#endif
		vec4 scene_view = INV_PROJECTION_MATRIX * vec4(ndc, 1.0);
		float scene_distance = -scene_view.z / scene_view.w;
		fade = clamp((scene_distance + VERTEX.z) / softness, 0.0, 1.0);
	}
	ALBEDO = shape.rgb * shape.a * COLOR.rgb * COLOR.a * tint.rgb * intensity * fade;
}
