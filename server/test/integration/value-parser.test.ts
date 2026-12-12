import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { ToolSession, type ToolError } from "../helpers/project-tools.js";
import { slowLimit } from "../helpers/slow.js";

interface Parsed {
  value: unknown;
  type: string;
  text: string;
}

interface RoundTripCase {
  name: string;
  type: string;
  encoded: unknown;
  parsed_type?: string;
  equal: boolean;
  error?: string;
}

let session: ToolSession;

beforeAll(async () => {
  session = await ToolSession.start();
});

afterAll(async () => {
  await session?.stop();
});

type Extra = { hint?: string; hint_string?: string };

const parse = (value: unknown, type: string, extra: Extra = {}): Promise<Parsed> =>
  session.ok<Parsed>("internal.parse_value", { value, type, ...extra });

/** Parses and checks the encoded value and type name (and the var_to_str text when given). */
async function accepts(value: unknown, type: string, expected: unknown, typeName: string, extra: Extra = {}, text?: string): Promise<void> {
  const result = await parse(value, type, extra);
  expect(result.value, `${type} ${JSON.stringify(value)}`).toEqual(expected);
  expect(result.type, `${type} ${JSON.stringify(value)}`).toBe(typeName);
  if (text !== undefined) expect(result.text, `${type} ${JSON.stringify(value)}`).toBe(text);
}

/** Must be refused with invalid_params; returns the error. The parser's message is the hint. */
async function rejects(value: unknown, type: string, pattern: RegExp, extra: Extra = {}): Promise<ToolError> {
  const err = await session.fail("internal.parse_value", { value, type, ...extra });
  expect(err.code).toBe("invalid_params");
  expect(err.hint, `${type} ${JSON.stringify(value).slice(0, 100)}`).toMatch(pattern);
  expect(err.data).toHaveProperty("expected");
  expect(err.data).toHaveProperty("path");
  return err;
}

describe("value parser: error messages", () => {
  it("name the path, the expected type, what was received and one accepted example", async () => {
    const bool = await rejects(1, "bool", /./);
    expect(bool.hint).toBe("value: expected bool, got the number 1. Numbers are not booleans. Example: true");
    expect(bool.message).toBe("The value for value is not a valid bool.");
    expect(bool.data).toEqual({ path: "value", expected: "bool" });

    const nested = await rejects([[1, 2], { x: "a", y: 1 }], "PackedVector2Array", /./);
    expect(nested.hint).toBe("value[1].x: expected float, got the string \"a\". The string is not a number. Example: 1.5");
    expect(nested.data).toEqual({ path: "value[1].x", expected: "float" });

    const str = await rejects(5, "String", /./);
    expect(str.hint).toBe(
      "value: expected String, got the number 5. Numbers and booleans are not converted to text; send a JSON string. Example: \"text\"",
    );

    const vec = await rejects("Vector2(1)", "Vector2", /./);
    expect(vec.hint).toBe(
      "value: expected Vector2, got the string \"Vector2(1)\". Vector2 takes 2 numbers; got 1. Example: \"Vector2(1, 2)\" or [1, 2]",
    );
  });

  it("describe arrays, objects and long strings briefly", async () => {
    expect((await rejects([1, 2, 3], "bool", /./)).hint).toContain("got an array of 3 items.");
    expect((await rejects([1], "bool", /./)).hint).toContain("got an array of 1 item.");
    expect((await rejects({ a: 1, b: 2 }, "bool", /./)).hint).toContain("got an object with keys a, b.");
    expect((await rejects({}, "bool", /./)).hint).toContain("got an empty object.");
    expect((await rejects(null, "bool", /./)).hint).toContain("got null.");
    const long = await rejects("x".repeat(500), "bool", /./);
    expect(long.hint).toContain(`got the string "${"x".repeat(60)}...".`);
    expect((long.hint as string).length).toBeLessThan(200);
  });
});

describe("value parser: scalars", () => {
  it("bool takes true, false and the strings \"true\"/\"false\"; numbers are refused", async () => {
    await accepts(true, "bool", true, "bool");
    await accepts(false, "bool", false, "bool");
    await accepts("true", "bool", true, "bool");
    await accepts("false", "bool", false, "bool");
    await accepts(" TRUE ", "bool", true, "bool");
    await rejects(0, "bool", /^value: expected bool, got the number 0\. Numbers are not booleans\./);
    await rejects("yes", "bool", /got the string "yes"/);
    await rejects(null, "bool", /expected bool, got null/);
    await rejects([true], "bool", /got an array/);
  });

  it("int takes integral numbers and strings of integers; non-integral numbers are refused", async () => {
    await accepts(3, "int", 3, "int", {}, "3");
    await accepts(-7, "int", -7, "int");
    await accepts(9007199254740991, "int", 9007199254740991, "int");
    await accepts("42", "int", 42, "int");
    await accepts(" -12 ", "int", -12, "int");
    await accepts("+5", "int", 5, "int");
    await accepts("9223372036854775807", "int", 9223372036854775807, "int", {}, "9223372036854775807");
    await accepts("-9223372036854775808", "int", -9223372036854775808, "int", {}, "-9223372036854775808");
    await rejects(3.5, "int", /got the number 3\.5\. The number must be a whole number\. Example: 3$/);
    await rejects("3.5", "int", /The string is not a whole number/);
    await rejects("abc", "int", /The string is not a whole number/);
    await rejects("0x10", "int", /not a whole number/);
    await rejects("9223372036854775808", "int", /does not fit in a 64-bit integer/);
    await rejects("99999999999999999999", "int", /does not fit in a 64-bit integer/);
    await rejects(9007199254740992, "int", /beyond 2\^53 lose precision in JSON; pass them as a string/);
    await rejects(true, "int", /Booleans are not integers/);
    await rejects(null, "int", /expected int, got null/);
    await rejects([1], "int", /got an array/);
  });

  it("int with an enum hint takes a name (case-insensitive) or one of the values", async () => {
    const mode = { hint: "enum", hint_string: "Windowed,Minimized,Maximized,Fullscreen,Exclusive Fullscreen" };
    await accepts("Fullscreen", "int", 3, "int", mode);
    await accepts("fullscreen", "int", 3, "int", mode);
    await accepts("Exclusive Fullscreen", "int", 4, "int", mode);
    await accepts("exclusive_fullscreen", "int", 4, "int", mode);
    await accepts(2, "int", 2, "int", mode);
    await accepts("2", "int", 2, "int", mode);
    const err = await rejects("Huge", "int", /./, mode);
    expect(err.hint).toBe(
      'value: expected int (enum: Windowed (0), Minimized (1), Maximized (2), Fullscreen (3), Exclusive Fullscreen (4)), got the string "Huge". Use one of the names or its number. Example: "Windowed"',
    );
    await rejects(7, "int", /7 is not one of the enum values\. Example: "Windowed"/, mode);
    await rejects(1.5, "int", /whole number/, mode);
    const explicit = { hint: "enum", hint_string: "Low:10,Mid,High:50" };
    await accepts("mid", "int", 11, "int", explicit);
    await accepts(50, "int", 50, "int", explicit);
    await rejects(12, "int", /Low \(10\), Mid \(11\), High \(50\)/, explicit);
  });

  it("int with a flags hint takes an array of flag names or the integer", async () => {
    const flags = { hint: "flags", hint_string: "Fire,Water,Earth:8" };
    await accepts(["fire", "Earth"], "int", 9, "int", flags);
    await accepts(["Water", "water"], "int", 2, "int", flags);
    await accepts([], "int", 0, "int", flags);
    await accepts(11, "int", 11, "int", flags);
    await rejects(["air"], "int", /^value\[0\]: expected flag name \(one of: Fire \(1\), Water \(2\), Earth \(8\)\), got the string "air"\. Example: "Fire"$/, flags);
    await rejects([1], "int", /^value\[0\]: expected flag name/, flags);
    await rejects(4, "int", /4 sets bits that are not among the flags/, flags);
    await rejects(-1, "int", /sets bits that are not among the flags/, flags);
    await rejects("fire", "int", /expected int \(flags: .*Example: \["Fire"\] or 0/, flags);
  });

  it("float takes finite numbers, numeric strings, inf, -inf and nan", async () => {
    await accepts(1.5, "float", 1.5, "float", {}, "1.5");
    await accepts(2, "float", 2, "float", {}, "2.0");
    await accepts(-0.001, "float", -0.001, "float");
    await accepts("1e3", "float", 1000, "float", {}, "1000.0");
    await accepts(" 2.5 ", "float", 2.5, "float");
    await accepts(".5", "float", 0.5, "float");
    await accepts("inf", "float", null, "float", {}, "inf");
    // var_to_str writes negative infinity as inf_neg.
    await accepts("-inf", "float", null, "float", {}, "inf_neg");
    await accepts("inf_neg", "float", null, "float", {}, "inf_neg");
    await accepts("nan", "float", null, "float", {}, "nan");
    await accepts("INF", "float", null, "float", {}, "inf");
    await rejects("abc", "float", /got the string "abc"\. The string is not a number\. Example: 1\.5$/);
    await rejects("1,5", "float", /not a number/);
    await rejects("0x10", "float", /not a number/);
    await rejects("1e", "float", /not a number/);
    await rejects(true, "float", /Booleans are not numbers/);
    await rejects(null, "float", /expected float, got null/);
  });

  it("String, StringName and NodePath take strings only", async () => {
    await accepts("abc", "String", "abc", "String");
    await accepts("", "String", "", "String");
    await accepts("Vector2(1, 2)", "String", "Vector2(1, 2)", "String");
    await accepts("n", "StringName", "n", "StringName", {}, '&"n"');
    await accepts("A/B:c", "NodePath", "A/B:c", "NodePath", {}, 'NodePath("A/B:c")');
    await rejects(5, "String", /Numbers and booleans are not converted to text/);
    await rejects(false, "StringName", /expected StringName, got false/);
    await rejects(1, "NodePath", /expected NodePath, got the number 1/);
    await rejects(null, "String", /expected String, got null/);
    await rejects(["a"], "String", /got an array/);
  });

  it("String with an enum hint must be one of the options and returns its spelling", async () => {
    const stretch = { hint: "enum", hint_string: "disabled,canvas_items,viewport" };
    await accepts("Canvas_Items", "String", "canvas_items", "String", stretch);
    await accepts("canvas items", "String", "canvas_items", "String", stretch);
    await rejects("stretch", "String", /expected String \(one of: disabled, canvas_items, viewport\), got the string "stretch"\. Example: "disabled"/, stretch);
    await accepts("anything", "String", "anything", "String", { hint: "enum_suggestion", hint_string: "a,b" });
  });
});

describe("value parser: vectors", () => {
  it("Vector2 takes a constructor string, an array of numbers or {x, y}", async () => {
    await accepts("Vector2(1, 2)", "Vector2", "Vector2(1, 2)", "Vector2");
    await accepts("  Vector2( 1.5 ,-2e1 )  ", "Vector2", "Vector2(1.5, -20)", "Vector2");
    await accepts([1, 2.5], "Vector2", "Vector2(1, 2.5)", "Vector2");
    await accepts(["1", "-2"], "Vector2", "Vector2(1, -2)", "Vector2");
    await accepts({ x: 1, y: 2 }, "Vector2", "Vector2(1, 2)", "Vector2");
    await accepts("Vector2(inf, nan)", "Vector2", "Vector2(inf, nan)", "Vector2");
    await accepts("Vector2(-inf, inf_neg)", "Vector2", "Vector2(inf_neg, inf_neg)", "Vector2");
    await accepts([1e-30, 3.4e38], "Vector2", "Vector2(1e-30, 3.4e+38)", "Vector2");
  });

  it("Vector2 refuses wrong counts, wrong types, unknown keys and other constructors", async () => {
    await rejects("Vector2(1, 2, 3)", "Vector2", /Vector2 takes 2 numbers; got 3/);
    await rejects([1, 2, 3], "Vector2", /^value: expected Vector2, got an array of 3 items\. Vector2 takes 2 numbers; got 3\./);
    await rejects([], "Vector2", /takes 2 numbers; got 0/);
    await rejects({ x: 1 }, "Vector2", /The key "y" is missing; the keys are x, y/);
    await rejects({ x: 1, y: 2, z: 3 }, "Vector2", /Unknown key "z"; the keys are x, y/);
    await rejects("Vector3(1, 2, 3)", "Vector2", /The string constructs a Vector3, not a Vector2/);
    await rejects("Vector2(1, a)", "Vector2", /Argument 2 of Vector2 is "a", which is not a number/);
    await rejects("Vector2()", "Vector2", /takes 2 numbers; got 0/);
    await rejects("(1, 2)", "Vector2", /Constructor strings look like TypeName\(1, 2\)/);
    await rejects("Vector2(1, 2", "Vector2", /Constructor strings look like/);
    await rejects("vector2(1, 2)", "Vector2", /vector2 is not a type that can be written as a constructor string/);
    await rejects([1, "a"], "Vector2", /^value\[1\]: expected float, got the string "a"/);
    await rejects({ x: true, y: 1 }, "Vector2", /^value\.x: expected float, got true/);
    await rejects(5, "Vector2", /expected Vector2, got the number 5\. Example: "Vector2\(1, 2\)" or \[1, 2\]/);
    await rejects(null, "Vector2", /expected Vector2, got null/);
  });

  it("integer vectors require integral components that fit in 32 bits", async () => {
    await accepts("Vector2i(1, -2)", "Vector2i", "Vector2i(1, -2)", "Vector2i");
    await accepts([1920, 1080], "Vector2i", "Vector2i(1920, 1080)", "Vector2i");
    await accepts({ x: -1, y: 2 }, "Vector2i", "Vector2i(-1, 2)", "Vector2i");
    await accepts("Vector2i(-2147483648, 2147483647)", "Vector2i", "Vector2i(-2147483648, 2147483647)", "Vector2i");
    await rejects([1.5, 2], "Vector2i", /Vector2i needs whole numbers; component 1 is 1\.5/);
    await rejects("Vector2i(2147483648, 0)", "Vector2i", /Component 1 of Vector2i does not fit in a 32-bit integer/);
    await rejects("Vector2i(inf, 0)", "Vector2i", /needs whole numbers; component 1 is inf/);
    await rejects("Vector2(1, 2)", "Vector2i", /constructs a Vector2, not a Vector2i/);
  });

  it("Vector3, Vector3i, Vector4 and Vector4i take the same three forms", async () => {
    await accepts("Vector3(1, 2, 3)", "Vector3", "Vector3(1, 2, 3)", "Vector3");
    await accepts([1, 2, 3], "Vector3", "Vector3(1, 2, 3)", "Vector3");
    await accepts({ x: 1, y: 2, z: 3 }, "Vector3", "Vector3(1, 2, 3)", "Vector3");
    await accepts([1, 2, 3], "Vector3i", "Vector3i(1, 2, 3)", "Vector3i");
    await accepts({ x: 1, y: 2, z: -3 }, "Vector3i", "Vector3i(1, 2, -3)", "Vector3i");
    await accepts("Vector4(1, 2, 3, 4)", "Vector4", "Vector4(1, 2, 3, 4)", "Vector4");
    await accepts({ x: 1, y: 2, z: 3, w: 4 }, "Vector4", "Vector4(1, 2, 3, 4)", "Vector4");
    await accepts("Vector4i(1, 2, 3, 4)", "Vector4i", "Vector4i(1, 2, 3, 4)", "Vector4i");
    await accepts([1, 2, 3, 4], "Vector4i", "Vector4i(1, 2, 3, 4)", "Vector4i");
    await rejects([1, 2], "Vector3", /Vector3 takes 3 numbers; got 2/);
    await rejects({ x: 1, y: 2, z: 3 }, "Vector4", /The key "w" is missing/);
    await rejects([1, 2, 3, 4.5], "Vector4i", /component 4 is 4\.5/);
  });
});

describe("value parser: Color", () => {
  it("takes constructor strings with 3 or 4 components, hex, names, arrays and {r, g, b, a}", async () => {
    await accepts("Color(1, 0, 0)", "Color", "Color(1, 0, 0, 1)", "Color");
    await accepts("Color(1, 0, 0, 0.5)", "Color", "Color(1, 0, 0, 0.5)", "Color");
    await accepts("#f00", "Color", "Color(1, 0, 0, 1)", "Color");
    await accepts("#f008", "Color", "Color(1, 0, 0, 0.53333336)", "Color");
    await accepts("#ff8000", "Color", "Color(1, 0.5019608, 0, 1)", "Color");
    await accepts("ff8000", "Color", "Color(1, 0.5019608, 0, 1)", "Color");
    await accepts("#ff000080", "Color", "Color(1, 0, 0, 0.5019608)", "Color");
    await accepts("FF000080", "Color", "Color(1, 0, 0, 0.5019608)", "Color");
    await accepts("red", "Color", "Color(1, 0, 0, 1)", "Color");
    await accepts("RED", "Color", "Color(1, 0, 0, 1)", "Color");
    await accepts("cornflower_blue", "Color", "Color(0.39215687, 0.58431375, 0.92941177, 1)", "Color");
    await accepts("Cornflower Blue", "Color", "Color(0.39215687, 0.58431375, 0.92941177, 1)", "Color");
    await accepts([1, 0.5, 0], "Color", "Color(1, 0.5, 0, 1)", "Color");
    await accepts([1, 0.5, 0, 0.25], "Color", "Color(1, 0.5, 0, 0.25)", "Color");
    await accepts({ r: 1, g: 0, b: 0 }, "Color", "Color(1, 0, 0, 1)", "Color");
    await accepts({ r: 1, g: 0, b: 0, a: 0.5 }, "Color", "Color(1, 0, 0, 0.5)", "Color");
  });

  it("refuses malformed hex, unknown names and wrong counts", async () => {
    await rejects("f00", "Color", /Hex colours with 3 or 4 digits need a leading #, for example "#f00"/);
    await rejects("#12345", "Color", /Hex colours have 3, 4, 6 or 8 digits; got 5/);
    await rejects("notacolor", "Color", /not a hex colour, a constructor string or a Godot colour name\. Example: "#ff8000", "Color\(1, 0\.5, 0, 1\)" or "red"/);
    await rejects("Color(1, 0)", "Color", /Color takes 3 or 4 numbers; got 2/);
    await rejects("Color(1, 0, 0, 0, 0)", "Color", /Color takes 3 or 4 numbers; got 5/);
    await rejects([1, 0], "Color", /Color takes 3 or 4 numbers; got 2/);
    await rejects({ r: 1 }, "Color", /The key "g" is missing; the keys are r, g, b, a/);
    await rejects({ r: 1, g: 0, b: 0, x: 1 }, "Color", /Unknown key "x"/);
    await rejects("Vector2(1, 2)", "Color", /constructs a Vector2, not a Color/);
    await rejects(5, "Color", /expected Color, got the number 5/);
  });
});

describe("value parser: other math types", () => {
  it("Rect2 and Rect2i take the constructor, a flat array or {position, size}", async () => {
    await accepts("Rect2(0, 0, 10, 20)", "Rect2", "Rect2(0, 0, 10, 20)", "Rect2");
    await accepts([0, 0, 10, 20.5], "Rect2", "Rect2(0, 0, 10, 20.5)", "Rect2");
    await accepts({ position: [1, 2], size: "Vector2(3, 4)" }, "Rect2", "Rect2(1, 2, 3, 4)", "Rect2");
    await accepts({ position: { x: 1, y: 2 }, size: [3, 4] }, "Rect2i", "Rect2i(1, 2, 3, 4)", "Rect2i");
    await accepts("Rect2i(0, 0, 10, 20)", "Rect2i", "Rect2i(0, 0, 10, 20)", "Rect2i");
    await rejects({ position: [1, 2] }, "Rect2", /The key "size" is missing; the keys are position, size/);
    await rejects({ position: [1, 2], size: [3] }, "Rect2", /^value\.size: expected Vector2/);
    await rejects([1, 2, 3], "Rect2", /Rect2 takes 4 numbers as a flat array; got 3/);
    await rejects([0, 0, 1.5, 1], "Rect2i", /Rect2i needs whole numbers; component 3 is 1\.5/);
  });

  it("Quaternion, Plane, Basis, Transform2D and Projection take the constructor or a flat array", async () => {
    await accepts("Quaternion(0, 0, 0, 1)", "Quaternion", "Quaternion(0, 0, 0, 1)", "Quaternion");
    await accepts([0.1, 0.2, 0.3, 0.9], "Quaternion", "Quaternion(0.1, 0.2, 0.3, 0.9)", "Quaternion");
    await accepts("Plane(0, 1, 0, 2)", "Plane", "Plane(0, 1, 0, 2)", "Plane");
    await accepts([0, 1, 0, -2], "Plane", "Plane(0, 1, 0, -2)", "Plane");
    await accepts("Basis(1, 4, 7, 2, 5, 8, 3, 6, 9)", "Basis", "Basis(1, 4, 7, 2, 5, 8, 3, 6, 9)", "Basis");
    await accepts([1, 0, 0, 0, 1, 0, 0, 0, 1], "Basis", "Basis(1, 0, 0, 0, 1, 0, 0, 0, 1)", "Basis");
    await accepts("Transform2D(1, 2, 3, 4, 5, 6)", "Transform2D", "Transform2D(1, 2, 3, 4, 5, 6)", "Transform2D");
    await accepts([1, 0, 0, 1, 5, 6], "Transform2D", "Transform2D(1, 0, 0, 1, 5, 6)", "Transform2D");
    const projection = Array.from({ length: 16 }, (_, i) => i + 1);
    await accepts(projection, "Projection", `Projection(${projection.join(", ")})`, "Projection");
    await accepts(`Projection(${projection.join(", ")})`, "Projection", `Projection(${projection.join(", ")})`, "Projection");
    await rejects({ x: 0, y: 0, z: 0, w: 1 }, "Quaternion", /Send the constructor string or a flat array of 4 numbers\. Example: "Quaternion\(0, 0, 0, 1\)"/);
    await rejects([1, 0, 0, 0, 1, 0, 0, 0], "Basis", /Basis takes 9 numbers as a flat array; got 8/);
    await rejects(projection.slice(1), "Projection", /Projection takes 16 numbers as a flat array; got 15/);
  });

  it("AABB takes {position, size}; Transform3D takes {basis, origin}", async () => {
    await accepts("AABB(0, 0, 0, 1, 2, 3)", "AABB", "AABB(0, 0, 0, 1, 2, 3)", "AABB");
    await accepts([0, 0, 0, 1, 2, 3], "AABB", "AABB(0, 0, 0, 1, 2, 3)", "AABB");
    await accepts({ position: [1, 2, 3], size: { x: 4, y: 5, z: 6 } }, "AABB", "AABB(1, 2, 3, 4, 5, 6)", "AABB");
    const t = "Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 1, 2, 3)";
    await accepts(t, "Transform3D", t, "Transform3D");
    await accepts([1, 0, 0, 0, 1, 0, 0, 0, 1, 1, 2, 3], "Transform3D", t, "Transform3D");
    await accepts({ basis: "Basis(1, 0, 0, 0, 1, 0, 0, 0, 1)", origin: [1, 2, 3] }, "Transform3D", t, "Transform3D");
    await rejects({ basis: "Basis(1, 0, 0, 0, 1, 0, 0, 0, 1)" }, "Transform3D", /The key "origin" is missing/);
    await rejects({ origin: [1, 2, 3], basis: [1, 2] }, "Transform3D", /^value\.basis: expected Basis, got an array of 2 items\. Basis takes 9 numbers/);
    await rejects({ position: [1, 2, 3] }, "AABB", /The key "size" is missing/);
  });
});

describe("value parser: containers", () => {
  it("Array takes a JSON array; typed arrays parse each element and name the index", async () => {
    await accepts([1, "a", null, [true]], "Array", [1, "a", null, [true]], "Array");
    await accepts([1, 2], "Array", [1, 2], "Array[int]", { hint: "array_type", hint_string: "int" }, "Array[int]([1, 2])");
    await accepts(["Vector2(1, 2)", [3, 4]], "Array", ["Vector2(1, 2)", "Vector2(3, 4)"], "Array[Vector2]", { hint: "array_type", hint_string: "Vector2" });
    await accepts(["high", 0], "Array", [1, 0], "Array[int]", { hint: "array_type", hint_string: "2/2:Low,High" });
    await accepts(["res://resources/materials/red.tres"], "Array", [{ $resource: "res://resources/materials/red.tres", class: "StandardMaterial3D" }], "Array[Material]", {
      hint: "array_type",
      hint_string: "Material",
    });
    await rejects([1, "x"], "Array", /^value\[1\]: expected int, got the string "x"/, { hint: "array_type", hint_string: "int" });
    await rejects([1], "Array", /^value\[0\]: expected String, got the number 1/, { hint: "array_type", hint_string: "String" });
    await rejects([1], "Array", /Unknown element type "NoSuchType"/, { hint: "array_type", hint_string: "NoSuchType" });
    await rejects("x", "Array", /expected Array, got the string "x"\. Example: \[1, 2, 3\]/);
    await rejects({ a: 1 }, "Array", /expected Array, got an object/);
  });

  it("packed arrays take arrays of the right element kind; PackedByteArray also takes {$base64}", async () => {
    await accepts([0, 255], "PackedByteArray", [0, 255], "PackedByteArray");
    await accepts({ $base64: "AAEC/w==" }, "PackedByteArray", [0, 1, 2, 255], "PackedByteArray");
    await accepts({ $base64: "" }, "PackedByteArray", [], "PackedByteArray");
    await rejects([256], "PackedByteArray", /^value\[0\]: expected int from 0 to 255, got the number 256\. Example: 255$/);
    await rejects([-1], "PackedByteArray", /int from 0 to 255/);
    await rejects([1.5], "PackedByteArray", /^value\[0\]: expected int, got the number 1\.5/);
    await rejects({ $base64: "!!!!" }, "PackedByteArray", /^value\.\$base64: expected base64 text/);
    await rejects({ $base64: "AAE" }, "PackedByteArray", /padded with = to a multiple of 4/);
    await rejects({ $base64: 5 }, "PackedByteArray", /Bytes are an array of numbers from 0 to 255, or \{"\$base64": "\.\.\."\}/);
    await rejects({ $bytes: 3 }, "PackedByteArray", /Bytes are an array of numbers/);
    await accepts([1, -2], "PackedInt32Array", [1, -2], "PackedInt32Array");
    await rejects([2147483648], "PackedInt32Array", /int from -2147483648 to 2147483647/);
    await accepts(["9223372036854775807", -1], "PackedInt64Array", [9223372036854775807, -1], "PackedInt64Array", {}, "PackedInt64Array(9223372036854775807, -1)");
    await accepts([0.5, "inf", 2], "PackedFloat32Array", [0.5, null, 2], "PackedFloat32Array", {}, "PackedFloat32Array(0.5, inf, 2)");
    await accepts([0.1], "PackedFloat64Array", [0.1], "PackedFloat64Array");
    await accepts(["a", ""], "PackedStringArray", ["a", ""], "PackedStringArray");
    await rejects(["a", 1], "PackedStringArray", /^value\[1\]: expected String, got the number 1/);
    await accepts([[1, 2], "Vector2(3, 4)", { x: 5, y: 6 }], "PackedVector2Array", ["Vector2(1, 2)", "Vector2(3, 4)", "Vector2(5, 6)"], "PackedVector2Array");
    await accepts([[1, 2, 3]], "PackedVector3Array", ["Vector3(1, 2, 3)"], "PackedVector3Array");
    await accepts([[1, 2, 3, 4]], "PackedVector4Array", ["Vector4(1, 2, 3, 4)"], "PackedVector4Array");
    await accepts(["#ff0000", [0, 1, 0], "blue"], "PackedColorArray", ["Color(1, 0, 0, 1)", "Color(0, 1, 0, 1)", "Color(0, 0, 1, 1)"], "PackedColorArray");
    await rejects("a", "PackedStringArray", /expected PackedStringArray, got the string "a"\. Example: \["a", "b"\]/);
  });

  it("Dictionary takes a JSON object; typed dictionaries parse keys and values", async () => {
    await accepts({ a: 1, b: [1] }, "Dictionary", { a: 1, b: [1] }, "Dictionary");
    await accepts({ a: 1 }, "Dictionary", { a: 1 }, "Dictionary[String, int]", { hint: "dictionary_type", hint_string: "String;int" });
    await accepts({ "1": "a", "-2": "b" }, "Dictionary", { "1": "a", "-2": "b" }, "Dictionary[int, String]", { hint: "dictionary_type", hint_string: "int;String" });
    const vectorKeys = await parse({ "Vector2i(1, 2)": true }, "Dictionary", { hint: "dictionary_type", hint_string: "Vector2i;bool" });
    expect(vectorKeys).toMatchObject({ value: { "Vector2i(1, 2)": true }, type: "Dictionary[Vector2i, bool]" });
    expect(vectorKeys.text).toContain("Vector2i(1, 2): true");
    await rejects({ a: "x" }, "Dictionary", /^value\["a"\]: expected int, got the string "x"/, { hint: "dictionary_type", hint_string: "String;int" });
    await rejects({ x: "a" }, "Dictionary", /^value\["x"\] \(key\): expected int, got the string "x"/, { hint: "dictionary_type", hint_string: "int;String" });
    await rejects({ a: 1 }, "Dictionary", /is not "KeyType;ValueType"/, { hint: "dictionary_type", hint_string: "String" });
    await rejects([1], "Dictionary", /expected Dictionary, got an array of 1 item\. Example: \{"key": 1\}/);
  });
});

describe("value parser: resources (Object targets)", () => {
  const material = { hint: "resource_type", hint_string: "Material" };
  const red = { $resource: "res://resources/materials/red.tres", class: "StandardMaterial3D" };

  it("takes a res:// or uid:// path, {$resource: ...} or null", async () => {
    await accepts("res://resources/materials/red.tres", "Object", red, "StandardMaterial3D", material);
    await accepts("uid://e3mcpmaxred1", "Object", red, "StandardMaterial3D", material);
    await accepts({ $resource: "res://resources/materials/red.tres" }, "Object", red, "StandardMaterial3D", material);
    await accepts(red, "Object", red, "StandardMaterial3D", material);
    await accepts(null, "Object", null, "Nil", material);
    await accepts("res://resources/materials/red.tres", "Object", red, "StandardMaterial3D");
    await accepts("res://scripts/player.gd", "Object", { $resource: "res://scripts/player.gd", class: "GDScript" }, "GDScript", {
      hint: "resource_type",
      hint_string: "Script,Material",
    });
  });

  it("refuses missing files, wrong classes, other schemes and every other object form", async () => {
    await rejects("res://nope.tres", "Object", /There is no file at res:\/\/nope\.tres/, material);
    await rejects("uid://nosuchuid", "Object", /No file has the UID uid:\/\/nosuchuid/, material);
    await rejects("res://scripts/player.gd", "Object", /res:\/\/scripts\/player\.gd is a GDScript, which is not a Material/, material);
    await rejects("res://docs/notes.txt", "Object", /res:\/\/docs\/notes\.txt is not a resource Godot can load/, material);
    await rejects("res://../x.tres", "Object", /outside the project|leaves the project/, material);
    await rejects("user://x.tres", "Object", /Resource paths start with res:\/\/ or uid:\/\//, material);
    await rejects("resources/materials/red.tres", "Object", /Resource paths start with res:\/\/ or uid:\/\//, material);
    await rejects({ $resource: null, class: "BoxShape3D" }, "Object", /Resources without a file cannot be referenced/, material);
    await rejects({ $object: "Node" }, "Object", /Resources are a res:\/\/ or uid:\/\/ path/, material);
    await rejects({ $resource: "res://resources/materials/red.tres", class: "Texture2D" }, "Object", /is a StandardMaterial3D, not a Texture2D/, material);
    await rejects(5, "Object", /Reference a resource file by path, or create a resource with \{"\$new": "Class", "properties": \{\.\.\.\}\}\. Example: "res:\/\/materials\/red\.tres", \{"\$new": "BoxMesh"/, material);
    await rejects("res://main.tscn", "Object", /Only resources can be set from JSON; Node is not a Resource class/, { hint: "resource_type", hint_string: "Node" });
  });
});

describe("value parser: untyped targets", () => {
  it("keep JSON values; whole numbers become int", async () => {
    await accepts(null, "Variant", null, "Nil");
    await accepts(true, "Variant", true, "bool");
    await accepts(3, "Variant", 3, "int", {}, "3");
    await accepts(2.5, "Variant", 2.5, "float");
    await accepts("text", "Variant", "text", "String");
    await accepts("red", "Variant", "red", "String");
    await accepts("#zz", "Variant", "#zz", "String");
    await accepts("Vector2 is nice", "Variant", "Vector2 is nice", "String");
    await accepts("Object()", "Variant", "Object()", "String");
    await accepts({ a: [1, "b"] }, "Variant", { a: [1, "b"] }, "Dictionary");
  });

  it("turn complete constructor strings and # hex colours into their types", async () => {
    await accepts("Vector2(1, 2)", "Variant", "Vector2(1, 2)", "Vector2");
    await accepts("  Color(1, 0, 0, 1) ", "Variant", "Color(1, 0, 0, 1)", "Color");
    await accepts("#ff0000", "Variant", "Color(1, 0, 0, 1)", "Color");
    await accepts("Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 1, 2, 3)", "Variant", "Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 1, 2, 3)", "Transform3D");
    const nested = await parse([{ a: "Vector3(1, 2, 3)" }], "Variant");
    expect(nested.type).toBe("Array");
    expect(nested.text).toContain('"a": Vector3(1, 2, 3)');
  });

  it("$string forces a literal string, $resource loads, $base64 gives bytes; output-only forms are refused", async () => {
    await accepts({ $string: "Vector2(1, 2)" }, "Variant", "Vector2(1, 2)", "String");
    await accepts({ $resource: "res://resources/materials/red.tres" }, "Variant", { $resource: "res://resources/materials/red.tres", class: "StandardMaterial3D" }, "StandardMaterial3D");
    await accepts({ $base64: "AP8=" }, "Variant", [0, 255], "PackedByteArray");
    await rejects({ $string: 5 }, "Variant", /^value\.\$string: expected String, got the number 5/);
    for (const key of ["$node", "$object", "$callable", "$signal", "$rid", "$bytes", "$truncated"]) {
      await rejects({ [key]: "x" }, "Variant", new RegExp(`\\{"\\${key}": \\.\\.\\.\\} is an output form of the value encoding and cannot be used as input`));
    }
  });

  it("refuse a broken constructor of a known type and suggest $string", async () => {
    const err = await rejects("Vector2(1, x)", "Variant", /Argument 2 of Vector2 is "x", which is not a number/);
    expect(err.hint).toContain('To store the text as it is, send {"$string": "..."}.');
    await rejects("Vector2(1, 2, 3)", "Variant", /Vector2 takes 2 numbers; got 3/);
  });

  it("types that cannot come from JSON are refused", async () => {
    for (const type of ["Callable", "Signal", "RID"]) {
      await rejects("x", type, new RegExp(`values of type ${type} cannot be set from JSON`));
    }
  });
});

describe("value parser: round trip", () => {
  it("parse(encode(value), type) equals value for every row of the table, through JSON text", async () => {
    const { cases } = await session.ok<{ cases: RoundTripCase[] }>("internal.value_round_trip");
    expect(cases.length).toBeGreaterThanOrEqual(60);
    const failures = cases.filter((c) => !c.equal);
    expect(failures).toEqual([]);
    for (const c of cases) expect(c.parsed_type, c.name).toBe(c.type);
    // The table covers every type the output codec writes as a constructor string, a plain string or an array.
    const types = new Set(cases.map((c) => c.type.replace(/\[.*\]$/, "")));
    for (const t of [
      "bool", "int", "float", "String", "StringName", "NodePath", "Vector2", "Vector2i", "Vector3", "Vector3i", "Vector4",
      "Vector4i", "Rect2", "Rect2i", "Color", "Quaternion", "Plane", "AABB", "Basis", "Transform2D", "Transform3D",
      "Projection", "Array", "Dictionary", "PackedByteArray", "PackedInt32Array", "PackedInt64Array", "PackedFloat32Array",
      "PackedFloat64Array", "PackedStringArray", "PackedVector2Array", "PackedVector3Array", "PackedVector4Array",
      "PackedColorArray", "StandardMaterial3D",
    ]) {
      expect(types.has(t), t).toBe(true);
    }
    // Negatives, zero, large and tiny magnitudes and non-finite components are in the table.
    const encoded = JSON.stringify(cases.map((c) => c.encoded));
    for (const fragment of ["inf", "nan", "inf_neg", "-2147483648", "1e-30", "3.4e+38", "1e-45", "1.7976931348623157e+308", "1e-300"]) {
      expect(encoded, fragment).toContain(fragment);
    }
  });
});

describe("value parser: hostile input", () => {
  const attacks = [
    "Object()",
    "Resource.new()",
    'load("res://x")',
    'preload("res://game.gd")',
    "Vector2(1, OS.get_name())",
    "Vector2(1, 2) + Vector2(3, 4)",
    'Vector2(1, 2); OS.shell_open("https://example.com")',
    "Color(Color(1, 0, 0))",
    'Object(Node,"script":Resource("res://game.gd"))',
    'Resource("res://resources/materials/red.tres")',
    "Vector2(1e999999, 2)",
    'JavaScriptBridge.eval("1")',
    "Callable(OS, \"crash\")",
  ];

  it("strings that look like code never construct objects or run code", async () => {
    for (const attack of attacks) {
      // A String target keeps the text; nothing is evaluated.
      await accepts(attack, "String", attack, "String");
      // Untyped targets keep it as text or refuse it.
      const untyped = await session.raw("internal.parse_value", { value: attack, type: "Variant" });
      if (attack === "Vector2(1e999999, 2)") {
        // Only numbers: a valid constructor whose too-large number reads as inf.
        expect((untyped.result as Parsed).text).toBe("Vector2(inf, 2)");
      } else if (untyped.ok) {
        expect((untyped.result as Parsed).type, attack).toBe("String");
      } else {
        expect((untyped.error as ToolError).code, attack).toBe("invalid_params");
      }
      for (const type of ["Vector2", "Color", "Transform3D"]) {
        const typed = await session.raw("internal.parse_value", { value: attack, type });
        if (attack === "Vector2(1e999999, 2)" && type === "Vector2") {
          // A plain number too large for a double reads as inf, still just a number.
          expect((typed.result as Parsed).text).toBe("Vector2(inf, 2)");
          continue;
        }
        expect(typed.ok, `${type} ${attack}`).toBe(false);
        expect((typed.error as ToolError).code).toBe("invalid_params");
      }
      const object = await session.raw("internal.parse_value", { value: attack, type: "Object", hint: "resource_type", hint_string: "Resource" });
      expect(object.ok, `Object ${attack}`).toBe(false);
    }
    // The editor is unharmed.
    expect(await session.ok("get_project_info")).toMatchObject({ name: "MCP Max Fixture" });
  });

  it("very long strings stay strings or are refused quickly", async () => {
    const long = `Vector2(${"1,".repeat(300_000)}1)`;
    const started = Date.now();
    await accepts(long, "Variant", long, "String");
    await rejects(long, "Vector2", /too long to be a constructor \(4096 characters at most\)/);
    await rejects(long, "Color", /too long to be a constructor|not a hex colour/);
    const hex = `#${"f".repeat(1_000_000)}`;
    await accepts(hex, "Variant", hex, "String");
    await rejects(hex, "Color", /Hex colours have 3, 4, 6 or 8 digits/);
    expect(Date.now() - started).toBeLessThan(slowLimit(15_000));
  });

  it("deeply nested arrays are refused past 64 levels without crashing", async () => {
    const nest = (levels: number): unknown => {
      let v: unknown = 1;
      for (let i = 0; i < levels; i++) v = [v];
      return v;
    };
    const ok = await parse(nest(60), "Variant");
    expect(ok.type).toBe("Array");
    await rejects(nest(70), "Variant", /Values may be nested at most 64 levels deep/);
    await rejects(nest(70), "Array", /Values may be nested at most 64 levels deep/);
    // 5000 levels: refused by the engine's JSON reader (reply with id null) or by the parser.
    // The text is built by hand: JSON.stringify recurses once per level and
    // overflows Node's stack at this depth on Linux (seen in CI).
    const deepText = `${"[".repeat(5000)}1${"]".repeat(5000)}`;
    session.client.sendText(`{"id": "deep", "method": "internal.parse_value", "params": {"value": ${deepText}, "type": "Variant"}}`);
    const deep = await session.client.waitFor((m) => {
      const id = (m as { id?: unknown }).id;
      return id === "deep" || id === null;
    }, 30_000);
    expect(deep.ok).toBe(false);
    expect((deep.error as ToolError).code).toBe("invalid_params");
    expect(await session.ok("get_project_info")).toMatchObject({ name: "MCP Max Fixture" });
  });

  it("10 000-element arrays parse in reasonable time", async () => {
    const started = Date.now();
    const numbers = Array.from({ length: 10_000 }, (_, i) => i);
    const untyped = await parse(numbers, "Variant");
    expect(untyped.value).toEqual(numbers);
    const packed = await parse(numbers, "PackedInt32Array");
    expect(packed.value).toEqual(numbers);
    const vectors = Array.from({ length: 10_000 }, (_, i) => `Vector2(${i}, ${-i})`);
    const parsedVectors = await parse(vectors, "PackedVector2Array");
    expect((parsedVectors.value as string[]).length).toBe(10_000);
    expect((parsedVectors.value as string[])[9_999]).toBe("Vector2(9999, -9999)");
    const bad = [...numbers.slice(0, 9_999), "x"];
    await rejects(bad, "PackedInt32Array", /^value\[9999\]: expected int, got the string "x"/);
    expect(Date.now() - started).toBeLessThan(slowLimit(20_000));
  });
});
