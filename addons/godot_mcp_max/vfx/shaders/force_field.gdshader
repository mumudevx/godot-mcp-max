/* @template
{
	"title": "Force field",
	"category": "fx",
	"for": "3d",
	"description": "An energy shield for a sphere or dome: a bright rim, a slowly moving pattern, and a glowing line where it cuts into the ground and other objects.",
	"needs": ["depth texture", "a noise texture (made for you)"],
	"renderers": {"forward_plus": "yes", "mobile": "yes", "compatibility": "yes"},
	"renderer_notes": "Works on all three; the intersection glow reads the depth buffer, which Compatibility gives in another range (the shader handles both).",
	"works_with": ["MeshInstance3D"],
	"textures": {"noise_texture": {"type": "noise", "noise": "cellular", "frequency": 0.04, "octaves": 1, "seamless": true}}
}
*/
shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, shadows_disabled, fog_disabled;

uniform sampler2D depth_texture : hint_depth_texture, filter_nearest;
/** Colour of the shield. */
uniform vec4 tint : source_color = vec4(0.3, 0.7, 1.0, 1.0);
/** Overall brightness. */
uniform float intensity : hint_range(0.0, 8.0) = 1.5;
/** How thin the rim is (higher is thinner). */
uniform float rim_power : hint_range(0.5, 10.0) = 3.0;
/** Width of the glowing line where the shield meets other surfaces, in metres. */
uniform float edge_width : hint_range(0.0, 2.0) = 0.25;
/** Repeats of the pattern over the surface. */
uniform float pattern_scale : hint_range(0.1, 10.0) = 2.0;
/** Speed of the pattern. */
uniform float speed : hint_range(0.0, 2.0) = 0.15;
/** Brightness of the pattern on the face-on parts. */
uniform float pattern_strength : hint_range(0.0, 1.0) = 0.35;
/** Cell pattern (cellular noise works well). */
uniform sampler2D noise_texture : hint_default_white, filter_linear_mipmap, repeat_enable;

void fragment() {
	float facing = abs(dot(NORMAL, VIEW));
	float rim = pow(1.0 - facing, rim_power);
	// Scene depth at this pixel, as a distance along the view axis.
	float raw_depth = texture(depth_texture, SCREEN_UV).r;
#if CURRENT_RENDERER == RENDERER_COMPATIBILITY
	vec3 ndc = vec3(SCREEN_UV, raw_depth) * 2.0 - 1.0;
#else
	vec3 ndc = vec3(SCREEN_UV * 2.0 - 1.0, raw_depth);
#endif
	vec4 scene_view = INV_PROJECTION_MATRIX * vec4(ndc, 1.0);
	float scene_distance = -scene_view.z / scene_view.w;
	float gap = scene_distance - (-VERTEX.z);
	float contact = edge_width > 0.0 ? 1.0 - smoothstep(0.0, edge_width, gap) : 0.0;
	vec2 flow = vec2(TIME * speed, TIME * speed * 0.6);
	float cells = texture(noise_texture, UV * pattern_scale + flow).r;
	float pattern = smoothstep(0.55, 0.95, cells) * pattern_strength;
	float level = rim + contact * 1.5 + pattern * (0.3 + rim);
	ALBEDO = tint.rgb * level * intensity;
}
