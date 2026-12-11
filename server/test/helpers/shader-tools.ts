/** Result shapes and fixtures shared by the shader tests. */

export interface ShaderError {
  line: number;
  message: string;
  file?: string;
  include_line?: number;
}

export interface Uniform {
  name: string;
  type: string;
  value_type: string;
  hint?: string;
  group?: string;
  default: unknown;
  array_size?: number;
  instance?: boolean;
  global?: boolean;
  line: number;
  file?: string;
}

export interface CheckFields {
  shader_type: string | null;
  valid: boolean | null;
  checked: boolean;
  errors: ShaderError[];
  uniforms: Uniform[];
}

export interface ShaderParam extends Uniform {
  value: unknown;
  changed: boolean;
}

export interface ShaderParams {
  material: { class: string; path?: string; shader?: string | null; node?: string; target?: string };
  shader: string | null;
  params: ShaderParam[];
  game?: boolean;
}

export interface BrokenShader {
  name: string;
  code: string;
  line: number;
  message: string;
  file?: string;
}

/**
 * Broken shaders with the line and a fragment of the message the check
 * reports. Messages are the engine's (Godot 4.7.2), except where the check
 * reads the text itself (shader_type, preprocessor).
 */
export const BROKEN_SHADERS: BrokenShader[] = [
  { name: "missing semicolon", code: "shader_type spatial;\nvoid fragment() {\n\tALBEDO = vec3(1.0)\n}\n", line: 4, message: "Expected a ';'" },
  { name: "unknown identifier", code: "shader_type spatial;\nvoid fragment() {\n\tALBEDO = foo;\n}\n", line: 3, message: "Unknown identifier in expression: 'foo'" },
  { name: "vec3 to float", code: "shader_type spatial;\nvoid fragment() {\n\tfloat x = vec3(1.0);\n}\n", line: 3, message: "Invalid assignment of 'vec3' to 'float'" },
  { name: "float to int", code: "shader_type spatial;\nvoid fragment() {\n\tint i = 1.5;\n}\n", line: 3, message: "Invalid assignment of 'float' to 'int'" },
  { name: "fragment built-in in vertex", code: "shader_type spatial;\nvoid vertex() {\n\tALBEDO = vec3(1.0);\n}\n", line: 3, message: "'ALBEDO'" },
  { name: "spatial built-in in canvas_item", code: "shader_type canvas_item;\nvoid fragment() {\n\tALBEDO = vec3(1.0);\n}\n", line: 3, message: "'ALBEDO'" },
  { name: "wrong constructor arguments", code: "shader_type spatial;\nvoid fragment() {\n\tvec3 v = vec3(1.0, 2.0);\n}\n", line: 3, message: "Invalid arguments for the built-in function" },
  { name: "unknown render mode", code: "shader_type spatial;\nrender_mode foo_bar;\nvoid fragment() {\n}\n", line: 2, message: "Invalid render mode: 'foo_bar'" },
  { name: "redefinition", code: "shader_type spatial;\nuniform float a;\nuniform float a;\nvoid fragment() {\n}\n", line: 3, message: "Redefinition of 'a'" },
  { name: "colour hint on a float", code: "shader_type spatial;\nuniform float a : source_color;\nvoid fragment() {\n}\n", line: 2, message: "Source color hint" },
  { name: "return without value", code: "shader_type spatial;\nfloat f() {\n\treturn;\n}\nvoid fragment() {\n}\n", line: 3, message: "with an expression of type 'float'" },
  { name: "array uniform default", code: "shader_type spatial;\nuniform float arr[2] = {1.0, 2.0};\nvoid fragment() {\n}\n", line: 2, message: "default values to uniform arrays" },
  { name: "unknown global uniform", code: "shader_type spatial;\nglobal uniform vec4 nowhere;\nvoid fragment() {\n}\n", line: 2, message: "Global uniform 'nowhere' does not exist" },
  { name: "void operand", code: "shader_type spatial;\nvoid g() {\n}\nvoid fragment() {\n\tvec3 c = vec3(1.0);\n\tc = c * g();\n}\n", line: 6, message: "Invalid arguments to operator '*'" },
  { name: "missing include", code: "shader_type spatial;\n#include \"res://nope.gdshaderinc\"\nvoid fragment() {\n}\n", line: 2, message: "Shader include file does not exist" },
  { name: "unterminated #if", code: "shader_type spatial;\n#if 1\nvoid fragment() {\n}\n", line: 2, message: "#if without #endif" },
  { name: "no shader_type", code: "void fragment() {\n}\n", line: 1, message: "Expected 'shader_type'" },
  { name: "unknown shader_type", code: "shader_type nope;\nvoid fragment() {\n}\n", line: 1, message: "Invalid shader type 'nope'" },
];

/** A spatial shader with a uniform of every kind (needs the world_tint shader global). */
export const ALL_UNIFORMS = `shader_type spatial;

uniform float f_plain;
uniform float f_range : hint_range(0.0, 1.0, 0.1) = 0.5;
uniform int i_val = -3;
uniform int i_enum : hint_enum("One", "Two", "Three") = 1;
uniform uint u_val = 7u;
uniform bool b_val = true;
uniform vec2 v2 = vec2(1.0, 2.0);
uniform vec3 v3 = vec3(1.0, 2.0, 3.0);
uniform vec4 v4 = vec4(1.0, 2.0, 3.0, 4.0);
uniform vec3 c3 : source_color = vec3(1.0, 0.5, 0.0);
uniform vec4 c4 : source_color = vec4(0.0, 0.0, 1.0, 0.5);
uniform ivec2 iv2 = ivec2(1, 2);
uniform ivec3 iv3 = ivec3(1, 2, 3);
uniform ivec4 iv4 = ivec4(1, 2, 3, 4);
uniform uvec2 uv2 = uvec2(1u, 2u);
uniform bvec3 bv3 = bvec3(true, false, true);
uniform mat2 m2 = mat2(vec2(1.0, 0.0), vec2(0.0, 2.0));
uniform mat3 m3;
uniform mat4 m4;
uniform sampler2D tex : source_color, filter_nearest;
uniform sampler2D normal_tex : hint_normal;
uniform sampler2DArray tex_array;
uniform sampler3D tex_3d;
uniform samplerCube cube;
uniform sampler2D screen : hint_screen_texture;
group_uniforms Surface;
uniform float rough = 0.3;
group_uniforms Surface.Detail;
uniform float detail = 0.1;
group_uniforms;
uniform float floats[3];
uniform vec4 colors[2] : source_color;
instance uniform vec4 tint_instance : source_color = vec4(1.0, 1.0, 1.0, 1.0);
global uniform vec4 world_tint;

void fragment() {
	ALBEDO = vec3(f_plain) + tint_instance.rgb + world_tint.rgb;
}
`;

/** The shader global ALL_UNIFORMS needs, for project.godot. */
export const SHADER_GLOBALS = '\n[shader_globals]\n\nworld_tint={\n"type": "color",\n"value": Color(1, 1, 1, 1)\n}\n';
