# Values

How Godot values appear in tool results, and how tools read Godot values you send.

- [Output](#encoding): every tool that reports engine values (for example `get_project_settings`) and every response the editor plugin sends follows this encoding. The plugin implements it in `addons/godot_mcp_max/core/variant_codec.gd`.
- [Input](#input): tools that take a Godot value (for example `set_project_setting`) read it with the value parser in `addons/godot_mcp_max/core/value_parser.gd`. Everything the output side writes as a constructor string, a plain string or an array is read back to the same value.

## Encoding

| Godot value | JSON | Example |
|---|---|---|
| `null` | `null` | `null` |
| `bool`, `int`, `String` | native | `true`, `-42`, `"text"` |
| `float` | number; `inf`, `-inf` and `nan` become `null` | `1.5` |
| `StringName`, `NodePath` | plain string | `"a_name"`, `"Parent/Child:position"` |
| `Array`, typed arrays | array, elements encoded recursively | `[1, "two", [3.5, null], {"k": false}]` |
| `PackedByteArray` up to 256 bytes | array of numbers | `[0, 1, 255]` |
| `PackedByteArray` over 256 bytes | `{"$bytes": <length>}` | `{"$bytes": 300}` |
| Other packed arrays | array, elements encoded like single values | `[0.5, null]` (PackedFloat32Array with an `inf`), `["Vector2(1, 2)"]` (PackedVector2Array) |
| `Dictionary`, typed dictionaries | object; keys that are not strings are written in their string form | `{"2": "int key", "Vector2(1, 2)": "vector key"}` |
| `Vector2`, `Vector2i`, `Vector3`, `Vector3i`, `Vector4`, `Vector4i`, `Rect2`, `Rect2i`, `Color`, `Quaternion`, `Basis`, `Transform2D`, `Transform3D`, `Plane`, `AABB`, `Projection` | the constructor string `var_to_str()` prints | `"Vector2(1, 2.5)"`, `"Color(1, 0, 0, 1)"`, `"Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0)"` |
| `Resource` saved in its own file | `{"$resource": "<res:// path>", "class": "<class>"}` | `{"$resource": "res://resources/materials/red.tres", "class": "StandardMaterial3D"}` |
| `Resource` without a path, or built into a scene or resource file | `{"$resource": null, "class": "<class>"}` | `{"$resource": null, "class": "BoxShape3D"}` |
| `Node` | `{"$node": <path>, "class": "<class>"}`; the path is relative to the edited scene root (`"."` for the root itself), absolute when the node is elsewhere in the tree, `null` when it is not in the tree | `{"$node": "CodecProbe", "class": "Node3D"}`, `{"$node": "/root/@EditorNode@19506/@Panel@14", "class": "Panel"}` |
| Other `Object` | `{"$object": "<class>"}`; a freed object is `null` | `{"$object": "RefCounted"}` |
| `Callable` | `{"$callable": "<method name>"}` | `{"$callable": "get_name"}`, `{"$callable": "<anonymous lambda>"}` |
| `Signal` | `{"$signal": "<signal name>"}` | `{"$signal": "ready"}` |
| `RID` | `{"$rid": <id>}` | `{"$rid": 0}` |

Rules:

- The properties of resources and objects are never included; only the reference is.
- Nesting is capped at 32 levels for values a tool reports. A container below that depth becomes `{"$truncated": "depth"}`. Whole responses use a looser cap of 128 levels.
- An array or dictionary that contains itself does not loop: where it repeats it becomes `{"$truncated": "cycle"}`. For example, `a = [1]; a.append(a)` encodes as `[1, {"$truncated": "cycle"}]`.
- Strings are always valid JSON: control characters are escaped. Godot strings cannot hold U+0000.

## Type names

Tools that return values of varying type report the Godot type name next to the value, as `type`:

| Value | `type` |
|---|---|
| `null` | `"Nil"` |
| built-in types | the Godot name: `"bool"`, `"int"`, `"float"`, `"String"`, `"Vector2i"`, `"Color"`, `"PackedStringArray"`, ... |
| typed arrays and dictionaries | `"Array[int]"`, `"Dictionary[String, int]"` |
| objects | the engine class: `"StandardMaterial3D"`, `"Node3D"`; `"Object"` for a freed object |

## Example

From `get_project_settings` on the test fixture:

```json
{
  "rendering/environment/defaults/default_clear_color": {
    "value": "Color(0.1, 0.2, 0.3, 1)",
    "type": "Color",
    "default": "Color(0.3, 0.3, 0.3, 1)",
    "changed": true
  }
}
```

## Input

A tool that takes a Godot value knows the type it needs (for a project setting, the setting's current type and its property hint) and reads the JSON value for that type. The rules are strict: a value of the wrong kind is refused with a message that says what to send instead, never silently converted.

The parser never evaluates text. It does not use `str_to_var`, `Expression` or anything else that can build objects or run code; constructor strings are read by a small tokenizer that accepts a type name from the list below and plain numbers, nothing else. The only objects it returns are resources loaded from files you name and new resources of classes you name with `$new`.

### Accepted forms

| Target type | Accepted | Refused |
|---|---|---|
| `bool` | `true`, `false`, the strings `"true"` and `"false"` (any case) | numbers, other strings |
| `int` | integral numbers (`3`, `3.0`), strings of digits with an optional sign (`"42"`, `"-9223372036854775808"`) | non-integral numbers, numbers beyond 2^53 (send them as a string, JSON numbers lose precision there), booleans |
| `int` with an enum hint | an option name, case-insensitive, with spaces, `_` and `-` treated alike (`"maximized"`, `"Exclusive Fullscreen"`, `"exclusive_fullscreen"`), or one of the option values (`2`, `"2"`) | other names and numbers; the message lists every option with its value |
| `int` with a flags hint | an array of flag names (`["fire", "earth"]`), or an integer made of the flag bits | unknown names, bits that are not flags |
| `float` | any finite number, numeric strings (`"1e3"`, `".5"`), `"inf"`, `"-inf"` (also `"inf_neg"`), `"nan"` | other strings, booleans |
| `String`, `StringName`, `NodePath` | a string | numbers and booleans (not stringified) |
| `String` with an enum hint | one of the options, matched like enum names; the option's own spelling is stored | other strings |
| `Vector2`, `Vector3`, `Vector4` and the `i` variants | constructor string (`"Vector2(1, 2)"`), array of numbers (`[1, 2]`), object with `x`, `y`, `z`, `w` (`{"x": 1, "y": 2}`); components may also be numeric strings | wrong component count, unknown or missing keys, a constructor of another type; non-integral components for `i` variants, and values outside 32 bits |
| `Color` | constructor string with 3 or 4 components (`"Color(1, 0, 0)"`), hex `"#rgb"`, `"#rgba"`, `"#rrggbb"`, `"#rrggbbaa"` (the `#` is optional for 6 and 8 digits), a Godot colour name, case-insensitive (`"red"`, `"cornflower_blue"`, `"Cornflower Blue"`), array of 3 or 4 numbers, object with `r`, `g`, `b` and optional `a` | 3 or 4 hex digits without `#`, other digit counts, unknown names |
| `Rect2`, `Rect2i` | constructor string, flat array of 4 numbers, `{"position": <Vector2>, "size": <Vector2>}` (each part in any vector form) | |
| `AABB` | constructor string, flat array of 6 numbers, `{"position": <Vector3>, "size": <Vector3>}` | |
| `Transform3D` | constructor string in the flat form `var_to_str` prints, flat array of 12 numbers, `{"basis": <Basis>, "origin": <Vector3>}` | |
| `Quaternion`, `Plane`, `Basis`, `Transform2D`, `Projection` | constructor string exactly as the output side prints it, or a flat array of 4, 4, 9, 6 or 16 numbers | objects |
| `Array` | a JSON array. Typed arrays (`Array[int]`, `Array[Vector2]`, `Array[Material]`, ...) parse each element with the element type | non-arrays; the message names the failing index |
| `PackedByteArray` | array of numbers from 0 to 255, or `{"$base64": "AP8="}` | |
| Other packed arrays | an array whose elements are read as `int` (32 or 64 bits), `float`, `String`, `Vector2`, `Vector3`, `Vector4` or `Color` | |
| `Dictionary` | a JSON object. Typed dictionaries parse each key (from its string form, so `"3"` for an `int` key and `"Vector2i(1, 2)"` for a `Vector2i` key) and each value with their types | non-objects |
| `Object` (a resource property) | `null` (clears), a `res://` or `uid://` path, `{"$resource": "res://..."}` (an optional `"class"` must match), or a new resource `{"$new": "<class>", "properties": {...}}` ([below](#new-resources)). The file must exist, load as a resource, and be of the class the property asks for | other schemes and relative paths, missing files, files that are not resources, resources of the wrong class, `{"$resource": null}`, every other object form; non-resource objects (nodes) cannot be set from JSON |
| Untyped (`Variant`) | JSON values as they are, except: whole numbers become `int`; a string that is a complete constructor of a type above becomes that type; a string starting with `#` that is a valid hex colour becomes a `Color`; `{"$string": "..."}` keeps a string literally; `{"$resource": ...}` loads a resource; `{"$base64": ...}` gives a `PackedByteArray`. Arrays and objects are read the same way, element by element | a broken constructor of a known type (`"Vector2(1, x)"`; send `{"$string": ...}` to store such text), the output-only forms `$node`, `$object`, `$callable`, `$signal`, `$rid`, `$bytes`, `$truncated` |

`Callable`, `Signal` and `RID` cannot be set from JSON.

Constructor strings are `TypeName(n, n, ...)` for the types above only, with optional spaces. Each argument is a plain number: an integer, a decimal, an exponent (`1e-30`, `3.4e+38`), `inf`, `-inf`, `inf_neg` or `nan`. Nested calls, names and anything else are refused. Strings longer than 4096 characters are never read as constructors, and values nested deeper than 64 levels are refused.

### New resources

`{"$new": "<Resource class>", "properties": {...}}` creates a new resource wherever a resource value is accepted: node properties (`update_property`, `add_node` properties, the visual tools), resource properties (`create_resource`, `edit_resource`), shader sampler parameters (`set_shader_param`, `assign_shader_material` params), elements of typed resource arrays, and the running game (`set_game_node_property`). In a scene or resource file it is saved as a built-in sub-resource.

```json
{"$new": "GradientTexture1D", "properties": {"width": 128, "gradient": {"$new": "Gradient", "properties": {"colors": ["red", "blue"]}}}}
```

- The class is an engine class that can be created, or a project `class_name` that extends `Resource`. It must fit the property: `{"$new": "StandardMaterial3D"}` for `mesh` is refused, and the message lists classes that fit. An unknown name gets close names (`BoxMsh`: `Did you mean BoxMesh, Mesh, RibbonTrailMesh?`, also in `data.suggestions`). Editor-only classes, nodes and other non-resource classes are refused.
- `properties` is optional. Its keys are property names of the new resource, read in order with these same rules (so `point_count` before `point_1/position` on a `Curve` works). An unknown property is refused with close names; `resource_path`, `resource_scene_unique_id` and `script` are not allowed there.
- New resources nest up to 4 levels (a `$new` inside the properties of a `$new` is level 2).
- Only `$new` and `properties` are allowed in the object. Nothing is created when any part fails.

The error of a wrong class, as `update_property` returns it:

```json
{
  "code": "invalid_params",
  "message": "The value for the property mesh is not a valid Object (Mesh).",
  "hint": "value.$new: expected Object (Mesh), got the string \"StandardMaterial3D\". A StandardMaterial3D is not a Mesh. Classes that fit: ArrayMesh, BoxMesh, CapsuleMesh, CylinderMesh, ImmediateMesh, Mesh, PlaneMesh, PointMesh. Example: \"res://materials/red.tres\", {\"$new\": \"BoxMesh\", \"properties\": {\"size\": [1, 2, 1]}} or null",
  "data": {"path": "value.$new", "expected": "Object (Mesh)", "suggestions": ["ArrayMesh", "BoxMesh", "CapsuleMesh", "CylinderMesh", "ImmediateMesh", "Mesh", "PlaneMesh", "PointMesh"]}
}
```

The parser still never evaluates text: `$new` creates an object of a class you name with `ClassDB.instantiate` (or the project class's script) and sets its properties through the same rules, nothing else.

### Errors

A value that does not fit is an `invalid_params` error. Its `hint` is the parser's message: the path to the failing part (`value`, `value[2]`, `value.x`, `value["key"]`), the type expected, what was received, and one accepted example. `data` holds `path` and `expected`. Real examples:

```text
value: expected bool, got the number 1. Numbers are not booleans. Example: true
value[1].x: expected float, got the string "a". The string is not a number. Example: 1.5
value: expected Vector2, got the string "Vector2(1)". Vector2 takes 2 numbers; got 1. Example: "Vector2(1, 2)" or [1, 2]
value: expected String, got the number 5. Numbers and booleans are not converted to text; send a JSON string. Example: "text"
value: expected int (enum: Windowed (0), Minimized (1), Maximized (2), Fullscreen (3), Exclusive Fullscreen (4)), got the string "Huge". Use one of the names or its number. Example: "Windowed"
```

The whole error as `set_project_setting` returns it:

```json
{
  "error": {
    "code": "invalid_params",
    "message": "The value for the setting display/window/size/viewport_width is not a valid int.",
    "hint": "value: expected int, got the string \"wide\". The string is not a whole number. Example: 3",
    "data": {
      "path": "value",
      "expected": "int"
    }
  }
}
```

### Round trip

For every type the output side writes as a constructor string, a plain string or an array, reading the output back with the same type gives the same value, including negative, zero, very large and very small components and `inf`/`nan` inside math types. The integration tests check this over a table of values sent through JSON text. Two output forms cannot be read back, by design: non-finite floats on their own or inside packed float arrays (written as `null`), and `PackedByteArray` values longer than 256 bytes (written as `{"$bytes": n}`). Integers beyond 2^53 travel as JSON numbers on the output side and lose precision; send them as strings.
