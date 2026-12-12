/* @template
{
	"title": "Matcap",
	"category": "stylized",
	"for": "3d",
	"description": "Lit-sphere shading: the colour comes from a picture of a lit ball, looked up by the direction the surface faces on screen. Ignores scene lights; cheap, stable and stylish for sculpt previews, toys and UI 3D models.",
	"needs": ["a matcap picture (a soft clay-like one is made for you)"],
	"renderers": {"forward_plus": "yes", "mobile": "yes", "compatibility": "yes"},
	"works_with": ["MeshInstance3D", "CSGShape3D", "MultiMeshInstance3D"],
	"textures": {"matcap_texture": {"type": "matcap"}}
}
*/
shader_type spatial;
render_mode unshaded;

/** Colour multiplied over the matcap. */
uniform vec4 tint : source_color = vec4(0.95, 0.72, 0.6, 1.0);
/** Picture of a lit sphere (the centre faces the camera). */
uniform sampler2D matcap_texture : source_color, hint_default_white, filter_linear, repeat_disable;
/** Brightness factor. */
uniform float intensity : hint_range(0.0, 4.0) = 1.0;

void fragment() {
	// NORMAL is in view space: x right, y up.
	vec2 lookup = NORMAL.xy * vec2(0.5, -0.5) + 0.5;
	ALBEDO = texture(matcap_texture, lookup).rgb * tint.rgb * intensity;
}
