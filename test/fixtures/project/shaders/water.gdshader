shader_type spatial;

uniform vec4 water_color : source_color = vec4(0.0, 0.3, 0.8, 1.0);

void fragment() {
	ALBEDO = water_color.rgb;
}
