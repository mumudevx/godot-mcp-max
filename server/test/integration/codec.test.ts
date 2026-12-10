import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { Endpoint } from "../../src/bridge/discovery.js";
import { expectNoUnexpectedErrors } from "../helpers/editor-logs.js";
import { assertNoEditorsLeft, startEditor, type GodotEditor } from "../helpers/godot.js";
import { RawClient } from "../helpers/raw-client.js";

interface Sample {
  value: unknown;
  type: string;
  via_json_safe: unknown;
}

let editor: GodotEditor;
let samples: Record<string, Sample>;

beforeAll(async () => {
  editor = await startEditor();
  const endpoint = editor.endpoint as Endpoint;
  const client = await RawClient.authenticated(endpoint.port, endpoint.token);
  try {
    const reply = await client.request(1, "internal.codec_samples");
    expect(reply.ok, JSON.stringify(reply).slice(0, 500)).toBe(true);
    samples = (reply.result as { samples: Record<string, Sample> }).samples;
  } finally {
    client.close();
  }
});

afterAll(async () => {
  try {
    if (editor?.endpoint && editor.running) await expectNoUnexpectedErrors(editor.endpoint);
  } finally {
    await editor?.stop();
    assertNoEditorsLeft();
  }
});

/** Asserts the encoded value and type name, and that json_safe writes the same thing. */
function expectSample(name: string, value: unknown, type: string): void {
  const sample = samples[name];
  expect(sample, `sample ${name}`).toBeDefined();
  expect(sample?.value, name).toEqual(value);
  expect(sample?.type, name).toBe(type);
  expect(sample?.via_json_safe, `${name} through json_safe`).toEqual(value);
}

function nested(levels: number, leaf: unknown): unknown {
  let out: unknown = leaf;
  for (let i = 0; i < levels; i++) out = [out];
  return out;
}

describe("value encoding (output side), one case per row of the table", () => {
  it("null, bool, int, float and String stay native; non-finite floats become null", () => {
    expectSample("null", null, "Nil");
    expectSample("bool", true, "bool");
    expectSample("int", -42, "int");
    expectSample("float", 1.5, "float");
    expectSample("float_inf", null, "float");
    expectSample("float_nan", null, "float");
    expectSample("string", 'text "quoted"', "String");
  });

  it("StringName and NodePath become plain strings", () => {
    expectSample("string_name", "a_name", "StringName");
    expectSample("node_path", "Parent/Child:position", "NodePath");
  });

  it("Array, typed arrays and packed arrays become arrays, elements encoded recursively", () => {
    expectSample("array", [1, "two", [3.5, null], { k: false }], "Array");
    expectSample("typed_array", [1, 2, 3], "Array[int]");
    expectSample("packed_byte_array", [0, 1, 255], "PackedByteArray");
    expectSample("packed_int32_array", [1, -2], "PackedInt32Array");
    expectSample("packed_int64_array", [9007199254740991], "PackedInt64Array");
    expectSample("packed_float32_array", [0.5, null], "PackedFloat32Array");
    expectSample("packed_float64_array", [0.25], "PackedFloat64Array");
    expectSample("packed_string_array", ["a", "b"], "PackedStringArray");
    expectSample("packed_vector2_array", ["Vector2(1, 2)"], "PackedVector2Array");
    expectSample("packed_vector3_array", ["Vector3(1, 2, 3)"], "PackedVector3Array");
    expectSample("packed_vector4_array", ["Vector4(1, 2, 3, 4)"], "PackedVector4Array");
    expectSample("packed_color_array", ["Color(1, 0, 0, 1)"], "PackedColorArray");
  });

  it("a PackedByteArray longer than 256 bytes becomes {$bytes: length}; 256 bytes stay inline", () => {
    expectSample("packed_byte_array_large", { $bytes: 300 }, "PackedByteArray");
    expectSample("packed_byte_array_limit", new Array(256).fill(0), "PackedByteArray");
  });

  it("Dictionary becomes an object; non-string keys are written in their string form", () => {
    expectSample("dictionary", { s: 1, "2": "int key", sn: [true], "Vector2(1, 2)": "vector key", nested: { x: null } }, "Dictionary");
    expectSample("typed_dictionary", { a: 1 }, "Dictionary[String, int]");
  });

  it("math types become the constructor string var_to_str prints", () => {
    expectSample("vector2", "Vector2(1, 2.5)", "Vector2");
    expectSample("vector2i", "Vector2i(1, 2)", "Vector2i");
    expectSample("vector3", "Vector3(1, 2, 3)", "Vector3");
    expectSample("vector3i", "Vector3i(1, 2, 3)", "Vector3i");
    expectSample("vector4", "Vector4(1, 2, 3, 4)", "Vector4");
    expectSample("vector4i", "Vector4i(1, 2, 3, 4)", "Vector4i");
    expectSample("rect2", "Rect2(0, 0, 10, 20)", "Rect2");
    expectSample("rect2i", "Rect2i(0, 0, 10, 20)", "Rect2i");
    expectSample("color", "Color(1, 0, 0, 1)", "Color");
    expectSample("quaternion", "Quaternion(0, 0, 0, 1)", "Quaternion");
    expectSample("basis", "Basis(1, 0, 0, 0, 1, 0, 0, 0, 1)", "Basis");
    expectSample("transform2d", "Transform2D(1, 0, 0, 1, 0, 0)", "Transform2D");
    expectSample("transform3d", "Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0)", "Transform3D");
    expectSample("plane", "Plane(0, 1, 0, 2)", "Plane");
    expectSample("aabb", "AABB(0, 0, 0, 1, 2, 3)", "AABB");
    expectSample("projection", "Projection(1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1)", "Projection");
  });

  it("a Resource with a file path becomes {$resource: path, class}", () => {
    expectSample("resource_with_path", { $resource: "res://resources/materials/red.tres", class: "StandardMaterial3D" }, "StandardMaterial3D");
  });

  it("a Resource without a path, or built into another file, becomes {$resource: null, class}", () => {
    expectSample("resource_without_path", { $resource: null, class: "BoxShape3D" }, "BoxShape3D");
    expectSample("resource_builtin", { $resource: null, class: "BoxShape3D" }, "BoxShape3D");
  });

  it("a Node becomes {$node: path relative to the edited scene root, or absolute, or null outside the tree, class}", () => {
    expectSample("has_edited_scene", true, "bool");
    expectSample("node_scene_root", { $node: ".", class: "Node3D" }, "Node3D");
    expectSample("node_in_scene", { $node: "CodecProbe", class: "Node3D" }, "Node3D");
    const outside = samples.node_outside_scene as Sample;
    expect(outside.type).toBe("Panel");
    expect(outside.value).toEqual({ $node: expect.stringMatching(/^\/root\/.+/), class: "Panel" });
    expect(outside.via_json_safe).toEqual(outside.value);
    expectSample("node_detached", { $node: null, class: "Node" }, "Node");
  });

  it("another Object becomes {$object: class}; a freed one becomes null", () => {
    expectSample("object", { $object: "RefCounted" }, "RefCounted");
    expectSample("object_freed", null, "Object");
  });

  it("Callable, Signal and RID become {$callable}, {$signal} and {$rid}", () => {
    expectSample("callable", { $callable: "get_name" }, "Callable");
    expectSample("callable_lambda", { $callable: "<anonymous lambda>" }, "Callable");
    expectSample("signal", { $signal: "ready" }, "Signal");
    expectSample("rid_empty", { $rid: 0 }, "RID");
    const rid = samples.rid as Sample;
    expect(rid.type).toBe("RID");
    expect((rid.value as { $rid: number }).$rid).toBeGreaterThan(0);
    expect(Number.isInteger((rid.value as { $rid: number }).$rid)).toBe(true);
  });
});

describe("value encoding limits", () => {
  it("nesting is capped at 32 levels with {$truncated: depth}", () => {
    const sample = samples.deep_array as Sample;
    // The sample is 41 arrays deep (40 nested in the outer one).
    expect(sample.value).toEqual(nested(32, { $truncated: "depth" }));
    expect(sample.type).toBe("Array");
    // Whole messages have a looser cap of 128 levels, so json_safe keeps it all.
    expect(sample.via_json_safe).toEqual(nested(40, []));
  });

  it("cyclic arrays and dictionaries do not hang; the repeat becomes {$truncated: cycle}", () => {
    expectSample("cyclic_array", [1, { $truncated: "cycle" }], "Array");
    expectSample("cyclic_dictionary", { a: 1, self: { $truncated: "cycle" } }, "Dictionary");
  });
});
