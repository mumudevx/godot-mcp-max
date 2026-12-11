@tool
extends RefCounted
## Starting points for create_shader, per shader type. Every template
## compiles (the shader tests check each one) and exposes its knobs as
## uniforms with hints and defaults.

const DEFAULT_TEMPLATE: String = "blank"

const SPATIAL: Dictionary[String, String] = {
	"blank": """shader_type spatial;

void vertex() {
}

void fragment() {
}
""",
	"unshaded": """shader_type spatial;
render_mode unshaded;

uniform vec4 color : source_color = vec4(1.0, 1.0, 1.0, 1.0);

void fragment() {
	ALBEDO = color.rgb;
}
""",
	"basic_lit": """shader_type spatial;

uniform vec4 albedo : source_color = vec4(1.0, 1.0, 1.0, 1.0);
uniform sampler2D albedo_texture : source_color, filter_linear_mipmap, repeat_enable;
uniform float roughness : hint_range(0.0, 1.0) = 0.5;
uniform float metallic : hint_range(0.0, 1.0) = 0.0;

void fragment() {
	vec4 texel = texture(albedo_texture, UV);
	ALBEDO = albedo.rgb * texel.rgb;
	ROUGHNESS = roughness;
	METALLIC = metallic;
}
""",
	"rim_light": """shader_type spatial;

uniform vec4 base_color : source_color = vec4(0.1, 0.1, 0.2, 1.0);
uniform vec4 rim_color : source_color = vec4(0.3, 0.7, 1.0, 1.0);
uniform float rim_power : hint_range(0.5, 8.0) = 3.0;
uniform float rim_strength : hint_range(0.0, 4.0) = 1.5;

void fragment() {
	float fresnel = pow(1.0 - clamp(dot(NORMAL, VIEW), 0.0, 1.0), rim_power);
	ALBEDO = base_color.rgb;
	EMISSION = rim_color.rgb * fresnel * rim_strength;
}
""",
	"dissolve": """shader_type spatial;

uniform vec4 albedo : source_color = vec4(1.0, 1.0, 1.0, 1.0);
uniform sampler2D noise_texture : hint_default_white;
uniform float progress : hint_range(0.0, 1.0) = 0.0;
uniform float edge_width : hint_range(0.0, 0.2) = 0.05;
uniform vec4 edge_color : source_color = vec4(1.0, 0.5, 0.0, 1.0);

void fragment() {
	float noise = texture(noise_texture, UV).r;
	if (noise < progress) {
		discard;
	}
	ALBEDO = albedo.rgb;
	EMISSION = edge_color.rgb * (1.0 - step(progress + edge_width, noise));
}
""",
	"vertex_wave": """shader_type spatial;

uniform vec4 albedo : source_color = vec4(0.2, 0.5, 0.9, 1.0);
uniform float amplitude = 0.2;
uniform float frequency = 2.0;
uniform float speed = 2.0;

void vertex() {
	VERTEX.y += sin(VERTEX.x * frequency + TIME * speed) * amplitude;
}

void fragment() {
	ALBEDO = albedo.rgb;
}
""",
}

const CANVAS_ITEM: Dictionary[String, String] = {
	"blank": """shader_type canvas_item;

void vertex() {
}

void fragment() {
}
""",
	"unshaded": """shader_type canvas_item;
render_mode unshaded;

uniform vec4 color : source_color = vec4(1.0, 1.0, 1.0, 1.0);

void fragment() {
	COLOR = texture(TEXTURE, UV) * color;
}
""",
	"basic_lit": """shader_type canvas_item;

uniform vec4 tint : source_color = vec4(1.0, 1.0, 1.0, 1.0);

void fragment() {
	COLOR = texture(TEXTURE, UV) * tint;
}
""",
	"outline": """shader_type canvas_item;

uniform vec4 outline_color : source_color = vec4(0.0, 0.0, 0.0, 1.0);
uniform float width : hint_range(0.0, 16.0) = 1.0;

void fragment() {
	vec4 base = texture(TEXTURE, UV);
	vec2 offset = TEXTURE_PIXEL_SIZE * width;
	float around = texture(TEXTURE, UV + vec2(offset.x, 0.0)).a;
	around += texture(TEXTURE, UV - vec2(offset.x, 0.0)).a;
	around += texture(TEXTURE, UV + vec2(0.0, offset.y)).a;
	around += texture(TEXTURE, UV - vec2(0.0, offset.y)).a;
	float edge = clamp(around, 0.0, 1.0) * (1.0 - base.a);
	COLOR = mix(base, outline_color, edge);
}
""",
	"flash": """shader_type canvas_item;

uniform vec4 flash_color : source_color = vec4(1.0, 1.0, 1.0, 1.0);
uniform float flash_amount : hint_range(0.0, 1.0) = 0.0;

void fragment() {
	vec4 texel = texture(TEXTURE, UV);
	COLOR = vec4(mix(texel.rgb, flash_color.rgb, flash_amount), texel.a);
}
""",
	"scroll": """shader_type canvas_item;

uniform vec2 scroll_speed = vec2(0.1, 0.0);

void fragment() {
	COLOR = texture(TEXTURE, fract(UV + TIME * scroll_speed));
}
""",
}

const PARTICLES: Dictionary[String, String] = {
	"blank": """shader_type particles;

void start() {
}

void process() {
}
""",
	"basic": """shader_type particles;

uniform vec3 direction = vec3(0.0, 1.0, 0.0);
uniform float spread : hint_range(0.0, 180.0) = 30.0;
uniform float initial_speed = 4.0;
uniform vec3 gravity = vec3(0.0, -9.8, 0.0);
uniform vec4 color : source_color = vec4(1.0, 1.0, 1.0, 1.0);

float hash(uint value) {
	uint x = value;
	x = ((x >> 16u) ^ x) * 73244475u;
	x = ((x >> 16u) ^ x) * 73244475u;
	x = (x >> 16u) ^ x;
	return float(x) / 4294967295.0;
}

void start() {
	if (RESTART_POSITION) {
		TRANSFORM = EMISSION_TRANSFORM;
	}
	if (RESTART_VELOCITY) {
		float tilt = (hash(NUMBER + RANDOM_SEED) * 2.0 - 1.0) * radians(spread);
		float turn = hash(NUMBER * 3u + RANDOM_SEED + 1u) * 6.28318;
		vec3 dir = normalize(direction);
		vec3 side = normalize(abs(dir.y) < 0.99 ? cross(dir, vec3(0.0, 1.0, 0.0)) : cross(dir, vec3(1.0, 0.0, 0.0)));
		vec3 up = cross(side, dir);
		vec3 velocity_dir = normalize(dir + (side * cos(turn) + up * sin(turn)) * tan(tilt));
		VELOCITY = velocity_dir * initial_speed;
	}
	COLOR = color;
}

void process() {
	VELOCITY += gravity * DELTA;
}
""",
	"orbit": """shader_type particles;

uniform float radius = 2.0;
uniform float angular_speed = 2.0;
uniform vec4 color : source_color = vec4(1.0, 1.0, 1.0, 1.0);

float hash(uint value) {
	uint x = value;
	x = ((x >> 16u) ^ x) * 73244475u;
	x = ((x >> 16u) ^ x) * 73244475u;
	x = (x >> 16u) ^ x;
	return float(x) / 4294967295.0;
}

void start() {
	if (RESTART_POSITION) {
		float angle = hash(NUMBER + RANDOM_SEED) * 6.28318;
		TRANSFORM = EMISSION_TRANSFORM;
		TRANSFORM[3].xyz += vec3(cos(angle), 0.0, sin(angle)) * radius;
	}
	COLOR = color;
}

void process() {
	vec3 offset = TRANSFORM[3].xyz - EMISSION_TRANSFORM[3].xyz;
	VELOCITY = vec3(-offset.z, 0.0, offset.x) * angular_speed;
}
""",
}

const SKY: Dictionary[String, String] = {
	"blank": """shader_type sky;

void sky() {
}
""",
	"gradient": """shader_type sky;

uniform vec4 top_color : source_color = vec4(0.25, 0.45, 0.85, 1.0);
uniform vec4 horizon_color : source_color = vec4(0.75, 0.85, 0.95, 1.0);
uniform vec4 bottom_color : source_color = vec4(0.2, 0.2, 0.25, 1.0);

void sky() {
	float height = EYEDIR.y;
	if (height > 0.0) {
		COLOR = mix(horizon_color.rgb, top_color.rgb, pow(height, 0.6));
	} else {
		COLOR = mix(horizon_color.rgb, bottom_color.rgb, pow(-height, 0.4));
	}
}
""",
	"sun_disk": """shader_type sky;

uniform vec4 top_color : source_color = vec4(0.25, 0.45, 0.85, 1.0);
uniform vec4 horizon_color : source_color = vec4(0.75, 0.85, 0.95, 1.0);
uniform vec4 sun_color : source_color = vec4(1.0, 0.9, 0.7, 1.0);
uniform float sun_size : hint_range(0.1, 10.0) = 2.0;

void sky() {
	float height = max(EYEDIR.y, 0.0);
	vec3 base = mix(horizon_color.rgb, top_color.rgb, pow(height, 0.6));
	float sun = 0.0;
	if (LIGHT0_ENABLED) {
		sun = smoothstep(cos(radians(sun_size)), cos(radians(sun_size * 0.8)), dot(EYEDIR, LIGHT0_DIRECTION));
		sun *= LIGHT0_ENERGY;
	}
	COLOR = base + sun_color.rgb * sun;
}
""",
}

const FOG: Dictionary[String, String] = {
	"blank": """shader_type fog;

void fog() {
}
""",
	"uniform_density": """shader_type fog;

uniform float density : hint_range(0.0, 1.0) = 0.5;
uniform vec4 albedo : source_color = vec4(1.0, 1.0, 1.0, 1.0);
uniform vec4 emission : source_color = vec4(0.0, 0.0, 0.0, 1.0);

void fog() {
	DENSITY = density;
	ALBEDO = albedo.rgb;
	EMISSION = emission.rgb;
}
""",
	"height_falloff": """shader_type fog;

uniform float density : hint_range(0.0, 1.0) = 0.5;
uniform float falloff : hint_range(0.1, 8.0) = 2.0;
uniform vec4 albedo : source_color = vec4(1.0, 1.0, 1.0, 1.0);

void fog() {
	DENSITY = density * pow(clamp(1.0 - UVW.y, 0.0, 1.0), falloff);
	ALBEDO = albedo.rgb;
}
""",
}


## Template name to code for a shader type ({} for an unknown type).
static func of_type(shader_type: String) -> Dictionary[String, String]:
	match shader_type:
		"spatial":
			return SPATIAL
		"canvas_item":
			return CANVAS_ITEM
		"particles":
			return PARTICLES
		"sky":
			return SKY
		"fog":
			return FOG
	var none: Dictionary[String, String] = {}
	return none


## Every shader type with its template names, for errors and docs.
static func catalogue() -> Dictionary:
	var out: Dictionary = {}
	for type: String in ["spatial", "canvas_item", "particles", "sky", "fog"]:
		out[type] = of_type(type).keys()
	return out
