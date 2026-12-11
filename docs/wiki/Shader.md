# Shader

Tools for shader files and the shader materials of nodes: create, read and edit `.gdshader` files with a compile check, put a `ShaderMaterial` on a node, and read and set its uniforms in the editor or in the running game. All are in the `shader` toolset and need Godot 4.5 or newer.

| Tool | Status | Purpose |
|---|---|---|
| [`create_shader`](#create_shader) | stable | Write a new shader from text or a template, and check it. |
| [`read_shader`](#read_shader) | stable | Lines of a shader file, its includes, errors and uniforms. |
| [`edit_shader`](#edit_shader) | stable | Change a shader by replacements, line ranges or whole content; open scenes follow. |
| [`assign_shader_material`](#assign_shader_material) | stable | Give a node a `ShaderMaterial` with a shader; one undo step. |
| [`set_shader_param`](#set_shader_param) | stable | Set uniforms of a material in the editor (undoable) or in the running game. |
| [`get_shader_params`](#get_shader_params) | stable | The uniforms of a material with their current values. |

Paths follow the [path rules](Project.md#paths). The file tools take `.gdshader` files and `.gdshaderinc` includes; a `.shader` (Godot 3) or another file is refused. The material tools address nodes as the [node tools](Node.md) do (a `scene` parameter, paths relative to the scene root).

All examples are real results from a headless Godot 4.7.2 editor on the resource test fixture (`test/fixtures/resources/`, copied to `res://resource_fixture/`). Its `flat.gdshader`:

```glsl
shader_type spatial;
render_mode unshaded;

uniform vec4 color : source_color = vec4(1.0, 0.0, 0.0, 1.0);
uniform float strength : hint_range(0.0, 1.0) = 1.0;

void fragment() {
	ALBEDO = color.rgb * strength;
}
```

## The check

`create_shader`, `read_shader` and `edit_shader` compile the shader in the editor and return the same check fields:

| Field | Meaning |
|---|---|
| `valid` | Does it compile? `null` for a `.gdshaderinc`, which is not compiled on its own (it is checked through the shaders that include it). |
| `checked` | `false` when there was nothing to compile (an include). |
| `errors` | `[{"line", "message", "file"?, "include_line"?}]`. For an error inside an included file, `file` is that file, `line` the line in it, and `include_line` the `#include` line of the shader. |
| `shader_type` | `spatial`, `canvas_item`, `particles`, `sky`, `fog`, or `null` when there is none. |
| `uniforms` | `[{"name", "type", "value_type", "hint"?, "group"?, "default", "array_size"?, "instance"?, "global"?, "line", "file"?}]` in the order written, includes' uniforms included (`file` says where). |

The compile is the engine's own, synchronous, and works in a headless editor; the messages are the ones the shader editor shows (tested headless and windowed with the same 18 broken shaders: syntax errors, unknown identifiers, type mismatches, built-ins in the wrong function or shader type, bad render modes, redefinitions, wrong hints, uniform array defaults, unknown global uniforms, missing includes, unterminated `#if`). Two errors the engine does not report with a line are found from the text: a missing or unknown `shader_type`, and preprocessor errors.

`type` is the GLSL type (`vec4`, `sampler2D`, `uvec2`, ...), `value_type` the Godot type of the value you send and get back (`Color` for a `vec4` with `source_color`, else `Vector4`; `int` for `uint`; `Texture2D` for a `sampler2D`; `PackedFloat32Array` for a `float[4]` array). `hint` is the hint as written (`hint_range(0.0, 1.0)`, `source_color`, `hint_normal`, ...). `group` is the `group_uniforms` group (`Surface/Detail` for a subgroup). `default` is the default written in the shader, `null` when none is written: a headless editor cannot ask a renderer for the type's own default, so an unwritten default is not filled in (`get_shader_params` in a windowed editor gets it from the renderer). `instance: true` marks `instance uniform`, `global: true` marks `global uniform`.

A shader is written even when it does not compile, so it can be fixed with `edit_shader`.

## Shader types and targets

Each place a material goes takes one shader type:

| Target | Nodes | Shader type |
|---|---|---|
| `material_override`, `material_overlay` | `GeometryInstance3D` (`MeshInstance3D`, `CSGShape3D`, `GPUParticles3D`, ...) | `spatial` |
| `surface_<n>` | `MeshInstance3D` (surface override `n`) | `spatial` |
| `material` | `CanvasItem` (2D nodes, `Control`) | `canvas_item` |
| `material` | `FogVolume` | `fog` |
| `process_material` | `GPUParticles2D`, `GPUParticles3D` | `particles` |
| a property path such as `mesh:material` | a resource property that holds a material | depends on the owner |

A `sky` shader goes on a `Sky` resource (`environment:sky:sky_material` of a `WorldEnvironment`).

## `create_shader`

Writes a new shader file from `content`, or from a template: `shader_type` (default `spatial`) and `template` (default `blank`). Every template compiles.

| Shader type | Templates |
|---|---|
| `spatial` | `blank`, `unshaded` (a colour), `basic_lit` (colour, roughness, metallic, texture), `rim_light`, `dissolve` (noise texture and amount), `vertex_wave` |
| `canvas_item` | `blank`, `unshaded` (tint), `basic_lit`, `outline`, `flash` (hit flash), `scroll` (texture scrolling) |
| `particles` | `blank`, `basic` (spread and gravity), `orbit` |
| `sky` | `blank`, `gradient`, `sun_disk` |
| `fog` | `blank`, `uniform_density`, `height_falloff` |

A `.gdshaderinc` needs `content`. Parent folders are created.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `path` | string | | The file, `.gdshader` or `.gdshaderinc`. |
| `content` | string | | The whole text. Leave out to use a template. |
| `shader_type` | string | `spatial` | Template shader type. |
| `template` | string | `blank` | Template name. |
| `overwrite` | boolean | false | Replace an existing file. |

### Result

`{"path", "uid", "created", "overwritten", "template"?, "revision"}` plus the check fields.

### Example

`{"path": "res://fx/glow.gdshader", "template": "rim_light"}`:

```json
{
  "path": "res://fx/glow.gdshader",
  "uid": "uid://t1unrom0vxkr",
  "created": true,
  "overwritten": false,
  "revision": "9d262343266aab53",
  "shader_type": "spatial",
  "valid": true,
  "checked": true,
  "errors": [],
  "uniforms": [
    {"name": "base_color", "type": "vec4", "value_type": "Color", "hint": "source_color", "default": "Color(0.1, 0.1, 0.2, 1)", "line": 3},
    {"name": "rim_color", "type": "vec4", "value_type": "Color", "hint": "source_color", "default": "Color(0.3, 0.7, 1, 1)", "line": 4},
    {"name": "rim_power", "type": "float", "value_type": "float", "hint": "hint_range(0.5, 8.0)", "default": 3, "line": 5},
    {"name": "rim_strength", "type": "float", "value_type": "float", "hint": "hint_range(0.0, 4.0)", "default": 1.5, "line": 6}
  ],
  "template": "rim_light"
}
```

A shader with a missing `;` at the end of line 4 is written and reported: `"valid": false, "errors": [{"message": "Expected a ';'.", "line": 5}]` (the engine reports the line where it noticed). An error in an include: `{"file": "res://resource_fixture/bad.gdshaderinc", "line": 3, "include_line": 2, "message": "Unknown identifier in expression: 'undefined_thing'."}`.

### Errors

`already_exists` without `overwrite`; `invalid_params` for an unknown shader type or template (`data.templates` lists every template), a `.gdshaderinc` without `content`, a Godot 3 `.shader` or another extension, or a path that cannot be written.

## `read_shader`

Returns lines of a shader file as they are on disk, like [`read_script`](Script.md#read_script), with its includes and the check fields. `revision` is a hash of the whole file; pass it to `edit_shader` as `expected_revision`.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `path` | string | | The file. |
| `start_line` | integer | 1 | First line (1-based). |
| `max_lines` | integer 1 to 5000 | 500 | Most lines. |

### Result

`{"path", "content", "start_line", "end_line", "total_lines", "truncated", "revision", "includes": [{"include", "path", "line", "exists"}]}` plus the check fields.

### Example

`{"path": "res://resource_fixture/flat.gdshader"}`:

```json
{
  "path": "res://resource_fixture/flat.gdshader",
  "content": "shader_type spatial;\nrender_mode unshaded;\n\nuniform vec4 color : source_color = vec4(1.0, 0.0, 0.0, 1.0);\nuniform float strength : hint_range(0.0, 1.0) = 1.0;\n\nvoid fragment() {\n\tALBEDO = color.rgb * strength;\n}\n",
  "start_line": 1,
  "end_line": 9,
  "total_lines": 9,
  "truncated": false,
  "revision": "3706b3317b4f6e21",
  "includes": [],
  "shader_type": "spatial",
  "valid": true,
  "checked": true,
  "errors": [],
  "uniforms": [
    {"name": "color", "type": "vec4", "value_type": "Color", "hint": "source_color", "default": "Color(1, 0, 0, 1)", "line": 4},
    {"name": "strength", "type": "float", "value_type": "float", "hint": "hint_range(0.0, 1.0)", "default": 1, "line": 5}
  ]
}
```

An include (`common.gdshaderinc`) gives `"shader_type": null, "valid": null, "checked": false` and its uniforms.

### Errors

`not_found` with close paths; `invalid_params` for a file that is not a shader (a script or scene path gets a hint naming the right tool).

## `edit_shader`

Changes a shader with exactly one of `replacements`, `line_edits` or `content`, with the rules of [`edit_script`](Script.md#edit_script): all or nothing, nothing outside the replaced text changes, line endings and the final newline are kept, the write is atomic, and `expected_revision` refuses a file that changed since it was read.

A shader the editor has loaded (used by an open scene, or opened before) takes the new code when the call returns, so materials in open scenes show the new shader at once (`loaded_shader_updated: true`). The shader editor's tab, if the file is open there, is not updated by the call; the editor offers to reload it when it notices the file changed.

### Parameters

| Name | Type | Description |
|---|---|---|
| `path` | string | The file. |
| `replacements` | `[{"old_text", "new_text", "replace_all"?}]` | Exact text replacements, applied in order; each `old_text` must match once unless `replace_all`. |
| `line_edits` | `[{"start_line", "end_line", "text"}]` | Line range replacements; `end_line` = `start_line - 1` inserts. |
| `content` | string | The whole new text. |
| `expected_revision` | string | `revision` from `read_shader`. |

### Result

`{"path", "changes", "lines_before", "lines_after", "revision", "unchanged"?, "loaded_shader_updated"}` plus the check fields.

### Example

Renaming `rim_power` to an existing name in the shader above: `{"path": "res://fx/glow.gdshader", "replacements": [{"old_text": "uniform float rim_power", "new_text": "uniform float rim_strength"}]}` writes the file and reports `"changes": 1, "lines_before": 12, "lines_after": 12, "loaded_shader_updated": false, "valid": false, "errors": [{"message": "Redefinition of 'rim_strength'.", "line": 6}]`.

### Errors

`invalid_params` for no or several edit modes, text that is not found or found more than once, lines out of range, and an `expected_revision` that does not match (the current revision is in `data.current_revision`); `not_found`. Nothing is written when a call fails.

## `assign_shader_material`

Puts a new `ShaderMaterial` with the shader on a node of the edited scene, as one undo step in the scene's history. The material is built into the scene (saved with it). `params` sets uniform values as `set_shader_param` does, in the same step.

Default target: `material_override` for 3D geometry, `material` for 2D nodes and fog volumes, `process_material` for particles. A shader whose type does not fit the target is refused, and so is a node without that target (`data.targets` lists the ones it has).

With `share: true` the tool reuses a `ShaderMaterial` with the same shader already used in the scene, preferring one built into the scene (in tree order), then a material file; `shared: false` in the result when there is none and a new one was made.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `scene` | string | edited scene | Scene to work on. |
| `path` | string | | Node path (`.` is the root). |
| `shader` | string | | The `.gdshader`. |
| `target` | string | by node | See [Shader types and targets](#shader-types-and-targets). |
| `params` | object | | Uniform values, `{"color": "red"}`. |
| `share` | boolean | false | Reuse a material of the scene with this shader. |

### Result

`{"path", "target", "shader", "material": {"class", "path"?, "shader"}, "shared", "replaced", "params_set": [{"param", "old_value", "value", "type"}], "warnings", "scene", "unsaved", "undo_action"}`. `replaced` is the previous material (`{"class", "path"?, "shader"?}`) or null. `warnings` names values outside a uniform's `hint_range` (see [`set_shader_param`](#set_shader_param)).

### Example

`{"path": "Box", "shader": "res://resource_fixture/flat.gdshader", "params": {"color": "magenta", "strength": 0.5}}` in `shaded.tscn`:

```json
{
  "path": "Box",
  "target": "material_override",
  "shader": "res://resource_fixture/flat.gdshader",
  "material": {"class": "ShaderMaterial", "shader": "res://resource_fixture/flat.gdshader"},
  "shared": false,
  "replaced": null,
  "params_set": [
    {"param": "color", "old_value": null, "value": "Color(1, 0, 1, 1)", "type": "Color"},
    {"param": "strength", "old_value": null, "value": 0.5, "type": "float"}
  ],
  "warnings": [],
  "scene": "res://resource_fixture/shaded.tscn",
  "unsaved": true,
  "undo_action": "Assign flat.gdshader to Box"
}
```

### Errors

`invalid_params` for a shader of the wrong type:

```json
{
  "code": "invalid_params",
  "message": "material of Rect takes a canvas_item shader; res://resource_fixture/flat.gdshader is a spatial shader.",
  "hint": "Use a shader with shader_type canvas_item, or another target.",
  "data": {"target": "material", "expected_shader_type": "canvas_item", "shader_type": "spatial"}
}
```

Also `invalid_params` for a node without the target, an unknown target, a shader that does not compile, a target path through a resource saved in its own file (change it there), or a bad value; `not_found` for the node or an unknown uniform in `params`. Nothing changes when a call fails.

## `set_shader_param`

Sets one uniform (`param` + `value`) or several (`params`, all or nothing) of a `ShaderMaterial`. Address the material with `path` (a node) and optional `target` (default: the first `ShaderMaterial` on the node, including its mesh's surface materials), or with `resource` (a `ShaderMaterial` file).

Values are read for the uniform's type: colours (`"red"`, `"#ff0000"`, `[1, 0, 0]`) for `source_color` uniforms, `[x, y, z]` or `"Vector3(1, 2, 3)"` for vectors, numbers, booleans, a `res://` texture path or a new texture (`{"$new": "NoiseTexture2D", "properties": {...}}`, see [Values](Values.md#new-resources)) for samplers. `null` resets a uniform to the shader's default (`reset: true` in the change).

A number outside the uniform's `hint_range` is set as given (the engine does not clamp it either), and `warnings` in the result names the range: `"strength is 5, outside its hint_range(0, 1); the value was set as given (the engine does not clamp it)."`

Godot writes every uniform of a `ShaderMaterial` when it saves the file, set or not. A windowed editor writes the shader's defaults (`shader_parameter/amount = 0.5`); a headless editor, which has no renderer to ask, writes `shader_parameter/amount = null`. Both are harmless: on load a `null` parameter means the shader's default, and the windowed pixel tests check that such a file renders with the defaults. The tools do not rewrite these entries.

Undo: a material built into a scene is one step in that scene's history and marks the scene unsaved; a material in its own file is one step in the global history that saves the file (like [`edit_resource`](Resource.md#edit_resource)), and every open scene using it shows the change.

With `game: true` the value is set in the running game instead (any node path of the game, `instance` picks the game): not undoable, not saved, gone when the game stops; errors as the [runtime tools](Runtime.md).

Instance uniforms (`instance uniform`) are not material parameters: they are refused with a hint to set the node's `instance_shader_parameters/<name>` property with `update_property`. Global uniforms are refused with a hint to Project Settings > Shader Globals.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `scene` | string | edited scene | Scene to work on (not with `game`). |
| `path` | string | | Node with the material. |
| `target` | string | first ShaderMaterial | Where the material is on the node. |
| `resource` | string | | A `ShaderMaterial` file instead of a node. |
| `param` | string | | Uniform name. |
| `value` | any | | New value (`null` resets). Required with `param`. |
| `params` | object | | Several at once (up to 100). |
| `game` | boolean | false | Set it in the running game. |
| `instance` | integer 0 to 63 | 0 | With `game`: which running game. |

### Result

`{"material", "changes": [{"param", "old_value", "value", "type", "reset"?, "unchanged"?}], "warnings"}` plus `scene`, `unsaved`, `undo_action` (material in a scene), or `resource`, `saved`, `undo_action` (material file), or `game: true`.

### Example

`{"path": "Box", "param": "color", "value": "#00ff00"}` after the assign above:

```json
{
  "material": {"class": "ShaderMaterial", "shader": "res://resource_fixture/flat.gdshader", "node": "Box", "target": "material_override"},
  "changes": [{"param": "color", "old_value": "Color(1, 0, 1, 1)", "value": "Color(0, 1, 0, 1)", "type": "Color"}],
  "warnings": [],
  "scene": "res://resource_fixture/shaded.tscn",
  "unsaved": true,
  "undo_action": "Set color on Box"
}
```

### Errors

`not_found` for an unknown uniform, with close names and the material's uniforms:

```json
{
  "code": "not_found",
  "message": "The shader of Box has no uniform colour.",
  "hint": "Did you mean color?",
  "data": {"param": "colour", "suggestions": ["color"], "params": ["color", "strength"]}
}
```

Also `invalid_params` for `param` without `value`, a value of the wrong type, instance and global uniforms, a node without a `ShaderMaterial` (`data.targets` lists its targets), a shader that does not compile, or a material that is part of an imported asset (its changes would be lost on the next import); `not_found` for the node or file.

## `get_shader_params`

Lists the uniforms of a `ShaderMaterial` with their current values. Addressed as in `set_shader_param`; `game: true` reads them in the running game. Instance and global uniforms are not material parameters and are left out (`read_shader` lists them).

### Parameters

`scene`, `path`, `target`, `resource`, `game`, `instance` as in `set_shader_param`.

### Result

`{"material", "shader", "params": [{"name", "type", "value_type", "hint"?, "group"?, "default", "line", "value", "changed", "array_size"?, "file"?}], "game"?}`. `changed` is true when the material sets a value of its own. `default` is null when only a renderer knows it (a uniform without a written default, in a headless editor).

### Example

`{"resource": "res://resource_fixture/flat_material.tres"}`:

```json
{
  "material": {"class": "ShaderMaterial", "path": "res://resource_fixture/flat_material.tres", "shader": "res://resource_fixture/flat.gdshader"},
  "shader": "res://resource_fixture/flat.gdshader",
  "params": [
    {"name": "color", "type": "vec4", "value_type": "Color", "hint": "source_color", "default": "Color(1, 0, 0, 1)", "line": 4, "value": "Color(0, 0, 1, 1)", "changed": true},
    {"name": "strength", "type": "float", "value_type": "float", "hint": "hint_range(0.0, 1.0)", "default": 1, "line": 5, "value": 1, "changed": false}
  ]
}
```

### Errors

As `set_shader_param`, without the value errors.

## Tested with pixels

With `npm run test:windowed` the suite also runs these tools in a windowed editor and game and checks the pixels: a box with the flat shader is blue in the editor's 3D view, turns green after `set_shader_param` and darker after `strength` 0.5; in a running game it is blue and turns yellow after `set_shader_param` with `game: true`; `get_resource_preview` of the blue material is a blue sphere. A material file whose parameters are all saved as `null` draws a box in the shader's default red (`windowed/visual-pixels.test.ts`).
