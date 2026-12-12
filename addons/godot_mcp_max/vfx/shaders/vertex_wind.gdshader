/* @template
{
	"title": "Vertex wind",
	"category": "surface",
	"for": "3d",
	"description": "Sways grass, bushes, flags and tree leaves in the wind: vertices bend more the higher they are, with gusts that travel across the world so neighbours do not move in step.",
	"needs": [],
	"renderers": {"forward_plus": "yes", "mobile": "yes", "compatibility": "yes"},
	"works_with": ["MeshInstance3D", "MultiMeshInstance3D"],
	"notes": ["height is the height of the mesh in its own units: vertices at the base (y = 0) stay put, vertices at height move fully.", "Set the node's extra cull margin to about strength so swaying tips are not culled."]
}
*/
shader_type spatial;
render_mode cull_disabled;

/** Colour at the base. */
uniform vec4 tint : source_color = vec4(0.18, 0.4, 0.12, 1.0);
/** Colour at the tips. */
uniform vec4 tip_tint : source_color = vec4(0.55, 0.78, 0.3, 1.0);
/** Texture (multiplied by the colour); its alpha cuts out leaves and blades. */
uniform sampler2D albedo_texture : source_color, hint_default_white, filter_linear_mipmap, repeat_enable;
/** How far the tips bend, in metres. */
uniform float strength : hint_range(0.0, 2.0) = 0.25;
/** Speed of the sway. */
uniform float speed : hint_range(0.0, 8.0) = 1.5;
/** Size of the gusts in metres (larger waves travel across the world). */
uniform float scale : hint_range(0.5, 50.0) = 6.0;
/** Height of the mesh: the vertical size that bends fully. */
uniform float height : hint_range(0.05, 20.0) = 1.0;
/** Direction the wind blows towards (x, z). */
uniform vec2 direction = vec2(1.0, 0.3);
/** Alpha below which the texture is cut out. */
uniform float alpha_cut : hint_range(0.0, 1.0) = 0.5;

varying float sway_height;

void vertex() {
	vec3 world = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	vec2 wind = normalize(direction + vec2(0.0001));
	float along = dot(world.xz, wind) / scale;
	float gust = sin(along * TAU - TIME * speed) * 0.6 + sin(along * 2.7 - TIME * speed * 1.7 + world.x * 0.3) * 0.4;
	float weight = clamp(VERTEX.y / height, 0.0, 1.0);
	sway_height = weight;
	weight *= weight;
	// Lean with the wind and sway around it; the model matrix turns the
	// world-space offset into the mesh's own axes.
	vec3 offset = vec3(wind.x, 0.0, wind.y) * (gust * 0.7 + 0.5) * strength * weight;
	VERTEX += (inverse(MODEL_MATRIX) * vec4(offset, 0.0)).xyz;
}

void fragment() {
	vec4 texel = texture(albedo_texture, UV);
	ALBEDO = mix(tint.rgb, tip_tint.rgb, sway_height) * texel.rgb;
	ALPHA = texel.a;
	ALPHA_SCISSOR_THRESHOLD = alpha_cut;
	ROUGHNESS = 0.8;
	BACKLIGHT = tip_tint.rgb * 0.3;
}
