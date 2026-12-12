/* @template
{
	"title": "Edge outline",
	"category": "post",
	"for": "post",
	"description": "Ink lines on the edges of everything in 3D: silhouettes from depth jumps and, on Forward+, creases from changes in surface direction. A full-screen comic or technical-drawing look.",
	"needs": ["depth texture", "normal-roughness texture (Forward+ only, used when there)"],
	"renderers": {"forward_plus": "yes", "mobile": "partial", "compatibility": "partial"},
	"renderer_notes": "Forward+ draws silhouettes and creases; Mobile and Compatibility have no normal buffer, so only silhouettes (depth edges) are drawn.",
	"works_with": ["MeshInstance3D with a 2 x 2 QuadMesh in front of the camera (add_post_process makes it)"],
	"post": {"method": "screen_quad"},
	"notes": ["The quad covers the screen of whichever camera looks at it, including the editor's 3D view, and does not affect 2D."]
}
*/
shader_type spatial;
render_mode unshaded, depth_draw_never, depth_test_disabled, cull_disabled, shadows_disabled, fog_disabled;

uniform sampler2D depth_texture : hint_depth_texture, filter_nearest;
uniform sampler2D screen_texture : hint_screen_texture, filter_linear_mipmap;
#if CURRENT_RENDERER == RENDERER_FORWARD_PLUS
uniform sampler2D normal_roughness_texture : hint_normal_roughness_texture, filter_nearest;
#endif
/** Colour of the lines. */
uniform vec4 edge_color : source_color = vec4(0.05, 0.05, 0.07, 1.0);
/** Thickness of the lines in pixels. */
uniform float edge_width : hint_range(0.5, 4.0) = 2.0;
/** Depth jump (relative to the distance) that makes a silhouette line. */
uniform float depth_threshold : hint_range(0.001, 1.0) = 0.04;
/** Change of surface direction that makes a crease line (Forward+). */
uniform float normal_threshold : hint_range(0.01, 2.0) = 0.4;
/** Distance in metres beyond which lines fade out. */
uniform float fade_distance : hint_range(1.0, 1000.0) = 80.0;

void vertex() {
	POSITION = vec4(VERTEX.xy, 1.0, 1.0);
}

float linear_depth(vec2 uv, mat4 inverse_projection) {
	float raw_depth = texture(depth_texture, uv).r;
#if CURRENT_RENDERER == RENDERER_COMPATIBILITY
	vec3 ndc = vec3(uv, raw_depth) * 2.0 - 1.0;
#else
	vec3 ndc = vec3(uv * 2.0 - 1.0, raw_depth);
#endif
	vec4 view = inverse_projection * vec4(ndc, 1.0);
	return -view.z / view.w;
}

void fragment() {
	vec2 texel = edge_width / VIEWPORT_SIZE;
	float centre = linear_depth(SCREEN_UV, INV_PROJECTION_MATRIX);
	float left = linear_depth(SCREEN_UV - vec2(texel.x, 0.0), INV_PROJECTION_MATRIX);
	float right = linear_depth(SCREEN_UV + vec2(texel.x, 0.0), INV_PROJECTION_MATRIX);
	float up = linear_depth(SCREEN_UV - vec2(0.0, texel.y), INV_PROJECTION_MATRIX);
	float down = linear_depth(SCREEN_UV + vec2(0.0, texel.y), INV_PROJECTION_MATRIX);
	float nearest = min(min(left, right), min(up, down));
	float farthest = max(max(left, right), max(up, down));
	float jump = max(farthest - centre, centre - nearest) / max(centre, 0.001);
	float edge = smoothstep(depth_threshold, depth_threshold * 1.5, jump);
#if CURRENT_RENDERER == RENDERER_FORWARD_PLUS
	vec3 n = texture(normal_roughness_texture, SCREEN_UV).xyz * 2.0 - 1.0;
	vec3 nl = texture(normal_roughness_texture, SCREEN_UV - vec2(texel.x, 0.0)).xyz * 2.0 - 1.0;
	vec3 nr = texture(normal_roughness_texture, SCREEN_UV + vec2(texel.x, 0.0)).xyz * 2.0 - 1.0;
	vec3 nu = texture(normal_roughness_texture, SCREEN_UV - vec2(0.0, texel.y)).xyz * 2.0 - 1.0;
	vec3 nd = texture(normal_roughness_texture, SCREEN_UV + vec2(0.0, texel.y)).xyz * 2.0 - 1.0;
	float bend = length(nl - n) + length(nr - n) + length(nu - n) + length(nd - n);
	edge = max(edge, smoothstep(normal_threshold, normal_threshold * 1.5, bend));
#endif
	edge *= 1.0 - smoothstep(fade_distance * 0.7, fade_distance, centre);
	vec3 scene = textureLod(screen_texture, SCREEN_UV, 0.0).rgb;
	ALBEDO = mix(scene, edge_color.rgb, edge * edge_color.a);
}
