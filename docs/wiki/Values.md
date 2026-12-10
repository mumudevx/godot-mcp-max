# Values

How Godot values appear in tool results. Every tool that reports engine values (for example `get_project_settings`) and every response the editor plugin sends follows this encoding. The plugin implements it in `addons/godot_mcp_max/core/variant_codec.gd`.

This page describes the output side only. Tools that take Godot values as input (later milestones) will accept the same forms.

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
