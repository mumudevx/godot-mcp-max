/* @template
{
	"title": "Outline (inverted hull)",
	"category": "stylized",
	"for": "3d",
	"slot": "next_pass",
	"description": "An ink outline around a 3D object: the mesh drawn again, pushed out along its normals and showing only its back faces. Goes in the next pass of the object's own material, so it works with any surface shader.",
	"needs": [],
	"renderers": {"forward_plus": "yes", "mobile": "yes", "compatibility": "yes"},
	"works_with": ["MeshInstance3D", "CSGShape3D", "MultiMeshInstance3D"],
	"notes": ["Hard-edged meshes (a cube) show gaps at the corners: their normals are split. Smooth-shaded meshes outline cleanly.", "constant_width keeps the line about the same thickness on screen at any distance."]
}
*/
shader_type spatial;
render_mode unshaded, cull_front, shadows_disabled;

/** Colour of the line. */
uniform vec4 edge_color : source_color = vec4(0.05, 0.04, 0.06, 1.0);
/** Thickness of the line: metres, or with constant_width about a hundredth of the screen height per unit. */
uniform float edge_width : hint_range(0.0, 0.2) = 0.03;
/** Keep the line about the same thickness on screen at any distance. */
uniform bool constant_width = false;

void vertex() {
	float width = edge_width;
	if (constant_width) {
		vec4 view_position = MODELVIEW_MATRIX * vec4(VERTEX, 1.0);
		width *= -view_position.z * 0.1;
	}
	VERTEX += normalize(NORMAL) * width;
}

void fragment() {
	ALBEDO = edge_color.rgb;
}
