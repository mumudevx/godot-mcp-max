/* @template
{
	"title": "Hologram",
	"category": "fx",
	"for": "3d",
	"description": "A see-through projected look: glowing scan lines that crawl up the object, bright edges and a faint flicker.",
	"needs": [],
	"renderers": {"forward_plus": "yes", "mobile": "yes", "compatibility": "yes"},
	"works_with": ["MeshInstance3D", "CSGShape3D", "MultiMeshInstance3D"]
}
*/
shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, cull_back, shadows_disabled, fog_disabled;

/** Colour of the hologram. */
uniform vec4 tint : source_color = vec4(0.25, 0.85, 1.0, 1.0);
/** Overall brightness. */
uniform float intensity : hint_range(0.0, 8.0) = 1.2;
/** Scan lines per metre. */
uniform float line_density : hint_range(1.0, 200.0) = 40.0;
/** Speed the lines crawl up, metres per second. */
uniform float speed : hint_range(-4.0, 4.0) = 0.3;
/** How bright the edges are compared with the face-on parts. */
uniform float edge_power : hint_range(0.5, 8.0) = 2.0;
/** Strength of the flicker (0 none). */
uniform float flicker : hint_range(0.0, 1.0) = 0.15;
/** Brightness of the faces between the lines. */
uniform float base_level : hint_range(0.0, 1.0) = 0.25;

varying vec3 world_position;

void vertex() {
	world_position = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	float lines = smoothstep(0.35, 0.5, abs(fract(world_position.y * line_density - TIME * speed * line_density) - 0.5));
	float band = smoothstep(0.0, 0.08, fract(world_position.y * 0.6 - TIME * 0.4)) * smoothstep(0.2, 0.1, fract(world_position.y * 0.6 - TIME * 0.4));
	float edge = pow(1.0 - clamp(dot(NORMAL, VIEW), 0.0, 1.0), edge_power);
	float flick = 1.0 - flicker * (0.5 + 0.5 * sin(TIME * 41.0) * sin(TIME * 13.0));
	float level = (base_level + (1.0 - lines) * 0.5 + edge * 1.5 + band * 0.6) * flick;
	ALBEDO = tint.rgb * level * intensity;
}
