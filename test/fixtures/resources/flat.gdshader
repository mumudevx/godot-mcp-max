shader_type spatial;
render_mode unshaded;

uniform vec4 color : source_color = vec4(1.0, 0.0, 0.0, 1.0);
uniform float strength : hint_range(0.0, 1.0) = 1.0;

void fragment() {
	ALBEDO = color.rgb * strength;
}
