import fs from "node:fs";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { ToolSession } from "../helpers/project-tools.js";
import { bridgeState, playGame, RUNTIME_ALLOWED_ERRORS, startRuntimeSession } from "../helpers/runtime-tools.js";

// set_game_node_property for every kind of value the node tools test, and
// execute_game_script like execute_editor_script's tests.

interface SetResult {
  path: string;
  property: string;
  old_value: unknown;
  value: unknown;
  type: string;
}

interface ExecResult {
  returned: unknown;
  output: string[];
  errors: Array<{ line: number; message: string }>;
  warnings: unknown[];
  duration_ms: number;
  resumed_after_error?: boolean;
}

let session: ToolSession;

// The runtime error tests provoke these in the game.
const ALLOWED: RegExp[] = [
  ...RUNTIME_ALLOWED_ERRORS,
  /Invalid call\. Nonexistent function 'no_such_method'/,
  /Division by zero/,
];

beforeAll(async () => {
  session = await startRuntimeSession();
  expect((await session.fail("set_game_node_property", { path: ".", property: "x", value: 1 })).code).toBe("game_not_running");
  expect((await session.fail("execute_game_script", { code: "return 1" })).code).toBe("game_not_running");
  await playGame(session);
});

afterAll(async () => {
  if (session?.editor.running) await session.ok("stop_scene");
  await session?.stop(ALLOWED);
});

const set = (nodePath: string, property: string, value: unknown): Promise<SetResult> =>
  session.ok<SetResult>("set_game_node_property", { path: nodePath, property, value });

const read = async (nodePath: string, names: string[]): Promise<Record<string, unknown>> => {
  const result = await session.ok<{ properties: Record<string, { value: unknown }> }>("get_game_node_properties", { path: nodePath, names });
  return Object.fromEntries(Object.entries(result.properties).map(([k, v]) => [k, v.value]));
};

describe("set_game_node_property", () => {
  it("sets built-in properties of every kind the parser reads, and reports old and new values", async () => {
    expect(await set("Enemies/Enemy1", "visible", false)).toEqual({ path: "/root/Main/Enemies/Enemy1", property: "visible", old_value: true, value: false, type: "bool" });
    expect(await set("Enemies/Enemy1", "z_index", 3)).toMatchObject({ old_value: 0, value: 3, type: "int" });
    expect(await set("Enemies/Enemy1", "rotation", 0.5)).toMatchObject({ value: 0.5, type: "float" });
    expect(await set("Enemies/Enemy1", "editor_description", "the enemy")).toMatchObject({ value: "the enemy", type: "String" });
    expect(await set("Enemies/Enemy1", "position", [7, 8])).toMatchObject({ old_value: "Vector2(100, 0)", value: "Vector2(7, 8)", type: "Vector2" });
    expect(await set("Enemies/Enemy1", "modulate", "#ff000080")).toMatchObject({ value: expect.stringMatching(/^Color\(1, 0, 0, 0\.50/), type: "Color" });
    expect(await set("Enemies/Enemy1", "region_enabled", true)).toMatchObject({ value: true });
    expect(await set("Enemies/Enemy1", "region_rect", "Rect2(1, 2, 3, 4)")).toMatchObject({ value: "Rect2(1, 2, 3, 4)", type: "Rect2" });
    expect(await set("Enemies/Enemy1", "texture_filter", "Nearest")).toMatchObject({ value: 1, type: "int" });
    expect(await set("Enemies/Enemy1", "offset", { x: 2, y: -2 })).toMatchObject({ value: "Vector2(2, -2)" });
    expect(await set("Enemies/Enemy1", "frame_coords", [0, 0])).toMatchObject({ value: "Vector2i(0, 0)", type: "Vector2i" });
    expect(await set("Enemies/Enemy1", "texture", "res://icon.svg")).toMatchObject({ value: { $resource: "res://icon.svg", class: "CompressedTexture2D" }, type: "CompressedTexture2D" });
    expect(await set("Enemies/Enemy1", "texture", null)).toMatchObject({ old_value: { $resource: "res://icon.svg" }, value: null, type: "Texture2D" });
    expect(await set("UI/Score", "text", "Score: 9")).toMatchObject({ value: "Score: 9" });
    expect(await set("UI/Score", "theme_type_variation", "Flat")).toMatchObject({ value: "Flat", type: "StringName" });
    expect(await set("UI/Score", "pivot_offset", [3, 4])).toMatchObject({ value: "Vector2(3, 4)" });
    expect(await set("World/Mesh", "custom_aabb", "AABB(0, 0, 0, 1, 2, 3)")).toMatchObject({ value: "AABB(0, 0, 0, 1, 2, 3)", type: "AABB" });
    // The values are live in the game.
    expect(await read("Enemies/Enemy1", ["visible", "position", "z_index"])).toEqual({ visible: false, position: "Vector2(7, 8)", z_index: 3 });
  });

  it("sets script variables: NodePaths, StringNames, vectors, arrays, dictionaries, enums, flags, packed arrays", async () => {
    expect(await set("Data", "target_path", "../Enemies")).toMatchObject({ old_value: "../Mover", value: "../Enemies", type: "NodePath" });
    expect(await set("Data", "tag", "boss")).toMatchObject({ value: "boss", type: "StringName" });
    expect(await set("Data", "cell", "Vector2i(5, 6)")).toMatchObject({ value: "Vector2i(5, 6)", type: "Vector2i" });
    expect(await set("Data", "point", { x: 4, y: 5, z: 6 })).toMatchObject({ value: "Vector3(4, 5, 6)", type: "Vector3" });
    expect(await set("Data", "tint", "blue")).toMatchObject({ value: "Color(0, 0, 1, 1)" });
    expect(await set("Data", "area", [1, 2, 3, 4])).toMatchObject({ value: "Rect2(1, 2, 3, 4)" });
    expect(await set("Data", "xform", "Transform2D(1, 0, 0, 1, 5, 6)")).toMatchObject({ value: "Transform2D(1, 0, 0, 1, 5, 6)", type: "Transform2D" });
    expect(await set("Data", "numbers", [4, 5])).toMatchObject({ value: [4, 5], type: "Array[int]" });
    expect(await set("Data", "settings", { level: 3, name: "x" })).toMatchObject({ value: { level: 3, name: "x" }, type: "Dictionary" });
    expect(await set("Data", "points", [[1, 1], [2, 2], [3, 3]])).toMatchObject({ value: ["Vector2(1, 1)", "Vector2(2, 2)", "Vector2(3, 3)"], type: "PackedVector2Array" });
    expect(await set("Data", "mode", "chase")).toMatchObject({ old_value: 0, value: 2, type: "int" });
    expect(await set("Data", "elements", ["Fire", "Earth"])).toMatchObject({ value: 5 });
    expect(await set("Data", "speed", "7.5")).toMatchObject({ value: 7.5, type: "float" });
    expect(await set("Data", "box", "AABB(1, 1, 1, 2, 2, 2)")).toMatchObject({ value: "AABB(1, 1, 1, 2, 2, 2)" });
    expect(await set("Data", "res", "res://resources/materials/red.tres")).toMatchObject({ value: { $resource: "res://resources/materials/red.tres" } });
    // Variables that are not exported can be set too.
    expect(await set("Data", "secret_counter", 12)).toMatchObject({ old_value: 11, value: 12, type: "int" });
    expect(await set("/root/RuntimeState", "score", 100)).toMatchObject({ path: "/root/RuntimeState", old_value: 42, value: 100 });
  });

  it("sets vector components, colour channels and properties of a resource the node holds", async () => {
    expect(await set("Mover", "position:y", 50)).toMatchObject({ property: "position:y", old_value: 20, value: 50, type: "float" });
    expect(await set("Enemies/Enemy2", "modulate:a", 0.25)).toMatchObject({ old_value: 1, value: 0.25, type: "float" });
    expect(await set("World/Mesh", "mesh:size", [2, 3, 4])).toMatchObject({ old_value: "Vector3(1, 1, 1)", value: "Vector3(2, 3, 4)", type: "Vector3" });
    expect(await read("Enemies/Enemy2", ["modulate"])).toEqual({ modulate: "Color(1, 1, 1, 0.25)" });
  });

  it("creates new resources from the $new value form, as the editor tools do", async () => {
    expect(await set("World/Mesh", "material_override", { $new: "StandardMaterial3D", properties: { albedo_color: "red" } })).toMatchObject({
      old_value: null,
      value: { $resource: null, class: "StandardMaterial3D" },
    });
    expect(await read("World/Mesh", ["material_override:albedo_color"])).toEqual({ "material_override:albedo_color": "Color(1, 0, 0, 1)" });
    const wrong = await session.fail("set_game_node_property", { path: "World/Mesh", property: "mesh", value: { $new: "StandardMaterial3D" } });
    expect(wrong.code).toBe("invalid_params");
    expect(wrong.hint).toContain("A StandardMaterial3D is not a Mesh");
  });

  it("runs script setters", async () => {
    await set("Main", "crowd_size", 5);
    const tree = await session.ok<{ total_nodes: number }>("get_game_scene_tree", { root: "Crowd" });
    expect(tree.total_nodes).toBe(6);
    await set(".", "crowd_size", 0);
  });

  it("refuses unknown, read-only and wrongly typed properties without changing anything", async () => {
    const unknown = await session.fail("set_game_node_property", { path: "Mover", property: "postion", value: [1, 2] });
    expect(unknown.code).toBe("not_found");
    expect(unknown.data?.suggestions).toContain("position");
    expect(unknown.hint).toMatch(/position/);
    const sub = await session.fail("set_game_node_property", { path: "Mover", property: "position:q", value: 1 });
    expect(sub.data?.suggestions).toEqual(["x", "y"]);
    expect((await session.fail("set_game_node_property", { path: "Data", property: "locked", value: 2 })).message).toMatch(/read-only/);
    expect((await session.fail("set_game_node_property", { path: "Mover", property: "position", value: "left" })).code).toBe("invalid_params");
    expect((await session.fail("set_game_node_property", { path: "Enemies/Enemy1", property: "texture_filter", value: "Blurry" })).code).toBe("invalid_params");
    expect((await session.fail("set_game_node_property", { path: "Data", property: "mode", value: "flee" })).code).toBe("invalid_params");
    expect((await session.fail("set_game_node_property", { path: "Enemies/Enemy1", property: "texture", value: "res://missing.png" })).code).toBe("invalid_params");
    expect((await session.fail("set_game_node_property", { path: "Data", property: "numbers", value: ["a"] })).code).toBe("invalid_params");
    expect((await session.fail("set_game_node_property", { path: "Mover", property: "visible" })).message).toMatch(/value is required/);
    expect((await session.fail("set_game_node_property", { path: "Nope", property: "visible", value: true })).code).toBe("not_found");
    expect((await session.fail("set_game_node_property", { path: "Mover", value: true })).code).toBe("invalid_params");
    expect(await read("Data", ["locked", "mode"])).toEqual({ locked: 1, mode: 2 });
  });
});

const run = (code: string, extra: Record<string, unknown> = {}): Promise<ExecResult> =>
  session.ok<ExecResult>("execute_game_script", { code, ...extra });

describe("execute_game_script", () => {
  it("returns values through the output codec, one of each kind", async () => {
    const result = await run(
      [
        "var mat := StandardMaterial3D.new()",
        "return {",
        '\t"null": null, "bool": true, "int": -42, "float": 1.5, "string": "text",',
        '\t"string_name": &"a_name", "node_path": NodePath("A/B:position"),',
        '\t"array": [1, "two"], "packed": PackedInt32Array([1, -2]), "dict": {"k": false},',
        '\t"vector2": Vector2(1, 2.5), "color": Color(1, 0, 0, 1),',
        '\t"resource": mat, "node": scene, "object": RefCounted.new(), "callable": Callable(scene, "get_name"),',
        "}",
      ].join("\n"),
    );
    expect(result.returned).toEqual({
      null: null,
      bool: true,
      int: -42,
      float: 1.5,
      string: "text",
      string_name: "a_name",
      node_path: "A/B:position",
      array: [1, "two"],
      packed: [1, -2],
      dict: { k: false },
      vector2: "Vector2(1, 2.5)",
      color: "Color(1, 0, 0, 1)",
      resource: { $resource: null, class: "StandardMaterial3D" },
      node: { $node: "/root/Main", class: "Node2D" },
      object: { $object: "RefCounted" },
      callable: { $callable: "get_name" },
    });
    expect(result.errors).toEqual([]);
    expect(result.resumed_after_error).toBeUndefined();
  });

  it("runs in the game: scene, tree, autoloads and script classes are there; no return gives null", async () => {
    expect((await run("var _x: int = 1")).returned).toBeNull();
    const info = await run("return [tree.current_scene == scene, scene.get_path(), RuntimeState.score >= 0, Engine.is_editor_hint(), FixtureRuntimeEnemy.new() is Sprite2D]");
    expect(info.returned).toEqual([true, "/root/Main", true, false, true]);
  });

  it("captures print output in order, and indents with spaces as well as tabs", async () => {
    const printed = await run('print("one")\nprint("two", 2)\nfor i in 2:\n\tprint("loop ", i)');
    expect(printed.output).toEqual(["one", "two2", "loop 0", "loop 1"]);
    const spaced = await run("var total := 0\nfor i in 3:\n    total += i\nreturn total");
    expect(spaced.returned).toBe(3);
  });

  it("a compile error is invalid_params with the line and column in the caller's code, and the game keeps running", async () => {
    const error = await session.fail("execute_game_script", { code: "var a := 1\nvar b := a +\nreturn b" });
    expect(error.code).toBe("invalid_params");
    expect(error.data?.errors).toEqual([expect.objectContaining({ line: 2, column: expect.any(Number) })]);
    const unknown = await session.fail("execute_game_script", { code: "return no_such_thing" });
    expect(unknown.data?.errors).toEqual([expect.objectContaining({ line: 1, message: expect.stringContaining("no_such_thing") })]);
    expect((await bridgeState(session)).sessions[0]?.breaked).toBe(false);
  });

  it("a runtime error stops the code, is listed with its line, keeps earlier output, and the game is resumed", async () => {
    const result = await run('print("before")\nvar d := {}\nvar n: Node = scene\nn.call("no_such_method")\nprint("after")\nreturn 1');
    expect(result.output).toEqual(["before"]);
    expect(result.returned).toBeNull();
    expect(result.errors).toEqual([{ line: 4, message: expect.stringContaining("no_such_method") }]);
    expect(result.resumed_after_error).toBe(true);
    expect((await bridgeState(session)).sessions[0]?.breaked).toBe(false);
    const zero = await run("var z := 0\nreturn 10 / z");
    expect(zero.errors).toEqual([{ line: 2, message: expect.stringContaining("Division by zero") }]);
    // The game still runs and answers.
    expect((await run("return scene.ticks > 0")).returned).toBe(true);
  });

  it("awaits frames and timers", async () => {
    // A SceneTreeTimer counts the frames' process time, and the first frame
    // it counts began before it was created: it can fire up to one frame
    // early by the wall clock (CI: 87 ms for 0.1 s). So the script reports
    // the wall time it waited and the longest frame meanwhile.
    const result = await run(
      [
        "var start: int = scene.ticks",
        "await tree.process_frame",
        "var longest: Array = [scene.get_process_delta_time()]",
        "var track: Callable = func() -> void: longest[0] = maxf(longest[0], scene.get_process_delta_time())",
        "tree.process_frame.connect(track)",
        "var began: int = Time.get_ticks_usec()",
        "await tree.create_timer(0.1).timeout",
        "var waited: float = (Time.get_ticks_usec() - began) / 1000.0",
        "tree.process_frame.disconnect(track)",
        "return [scene.ticks > start, waited, longest[0] * 1000.0]",
      ].join("\n"),
    );
    const [advanced, waitedMs, longestFrameMs] = result.returned as [boolean, number, number];
    expect(advanced).toBe(true);
    expect(waitedMs + longestFrameMs + 1, `waited ${waitedMs} ms, longest frame ${longestFrameMs} ms`).toBeGreaterThanOrEqual(100);
    expect(result.duration_ms).toBeGreaterThanOrEqual(Math.floor(waitedMs));
  });

  it("times out with timeout, the output so far, and a note that the code may still run", async () => {
    const error = await session.fail("execute_game_script", { code: 'print("waiting")\nawait tree.create_timer(5).timeout\nreturn 1', timeout_ms: 300 });
    expect(error.code).toBe("timeout");
    expect(error.message).toMatch(/still be running in the game/);
    expect(error.data).toMatchObject({ output: ["waiting"], errors: [] });
  });

  it("can change the running game", async () => {
    await run('var label: Label = scene.get_node("UI/Score")\nlabel.text = "changed by code"');
    expect(await read("UI/Score", ["text"])).toEqual({ text: "changed by code" });
  });

  it("refuses empty code and a timeout out of range", async () => {
    expect((await session.fail("execute_game_script", { code: "  " })).code).toBe("invalid_params");
    expect((await session.fail("execute_game_script", {})).code).toBe("invalid_params");
    expect((await session.fail("execute_game_script", { code: "return 1", timeout_ms: 0 })).code).toBe("invalid_params");
    expect((await session.fail("execute_game_script", { code: "return 1", timeout_ms: 120_001 })).code).toBe("invalid_params");
  });

  it("leaves no snippet files behind", () => {
    const dir = path.join(session.projectDir, ".godot", "mcp_max", "exec");
    const left = fs.existsSync(dir) ? fs.readdirSync(dir).filter((f) => f.startsWith("game_snippet")) : [];
    expect(left).toEqual([]);
  });
});
