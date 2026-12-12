import fs from "node:fs";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { ToolSession } from "../helpers/project-tools.js";
import { addSceneFixture, SCENE_FIXTURE_ERRORS } from "../helpers/scene-tools.js";

interface ExecResult {
  returned: unknown;
  output: string[];
  errors: Array<{ line: number; message: string }>;
  warnings: unknown[];
  duration_ms: number;
}

let session: ToolSession;

// The runtime error test, the timeout test and the dialog test provoke these.
const ALLOWED: RegExp[] = [
  ...SCENE_FIXTURE_ERRORS,
  /Invalid call\. Nonexistent function 'no_such_method'/,
  /Division by zero/,
  /Cannot call method 'get_name' on a null value/,
];

beforeAll(async () => {
  session = await ToolSession.start(addSceneFixture);
  await session.ok("open_scene", { path: "res://main.tscn" });
});

afterAll(async () => {
  await session?.stop(ALLOWED);
});

const run = (code: string, extra: Record<string, unknown> = {}): Promise<ExecResult> =>
  session.ok<ExecResult>("execute_editor_script", { code, ...extra });

describe("execute_editor_script", () => {
  it("returns values through the output codec, one of each kind", async () => {
    const result = await run(
      [
        "var mat := StandardMaterial3D.new()",
        "return {",
        '\t"null": null, "bool": true, "int": -42, "float": 1.5, "string": "text",',
        '\t"string_name": &"a_name", "node_path": NodePath("A/B:position"),',
        '\t"array": [1, "two"], "packed": PackedInt32Array([1, -2]), "dict": {"k": false},',
        '\t"vector2": Vector2(1, 2.5), "vector3": Vector3(1, 2, 3), "color": Color(1, 0, 0, 1),',
        '\t"transform3d": Transform3D.IDENTITY, "resource": mat, "node": scene,',
        '\t"object": RefCounted.new(), "callable": Callable(scene, "get_name"),',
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
      vector3: "Vector3(1, 2, 3)",
      color: "Color(1, 0, 0, 1)",
      transform3d: "Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0)",
      resource: { $resource: null, class: "StandardMaterial3D" },
      node: { $node: ".", class: "Node3D" },
      object: { $object: "RefCounted" },
      callable: { $callable: "get_name" },
    });
    expect(result.errors).toEqual([]);
    expect(result.duration_ms).toBeGreaterThanOrEqual(0);
  });

  it("returns null without a return statement, and has tree and EditorInterface", async () => {
    const result = await run("var _x: int = 1");
    expect(result.returned).toBeNull();
    const info = await run("return [tree.root.get_class(), EditorInterface.get_edited_scene_root() == scene]");
    expect(info.returned).toEqual(["Window", true]);
  });

  it("captures print output in order", async () => {
    const result = await run('print("first")\nprint("second ", 2)\nprints("a", "b")\nreturn 1');
    expect(result.output).toEqual(["first", "second 2", "a b"]);
    expect(result.returned).toBe(1);
  });

  it("indents with spaces as well as tabs", async () => {
    const result = await run("var total := 0\nfor i in 3:\n    total += i\nreturn total");
    expect(result.returned).toBe(3);
  });

  it("a compile error is invalid_params with the line and column in the caller's code, and logs nothing", async () => {
    const before = await session.ok<{ next: number }>("get_output_log", { since: 0, limit: 1 });
    const error = await session.fail("execute_editor_script", { code: "var a := 1\nvar b: int = undefined_name\nreturn b" });
    expect(error.code).toBe("invalid_params");
    const errors = (error.data as { errors: Array<{ line: number; column?: number; message: string }> }).errors;
    expect(errors[0]).toMatchObject({ line: 2 });
    expect(errors[0]?.message).toMatch(/undefined_name/);
    expect(errors[0]?.column).toBeGreaterThan(0);
    const after = await session.ok<{ entries: Array<{ kind: string; text: string }> }>("get_output_log", {
      since: before.next,
      kinds: ["error"],
    });
    expect(after.entries).toEqual([]);
  });

  it("a runtime error stops the code, is listed with its line, and keeps earlier output", async () => {
    const result = await run('print("before")\nvar n: Node = null\nvar name := n.get_name()\nprint("after")\nreturn name');
    expect(result.output).toEqual(["before"]);
    expect(result.returned).toBeNull();
    expect(result.errors).toHaveLength(1);
    expect(result.errors[0]).toMatchObject({ line: 3 });
    expect(result.errors[0]?.message).toMatch(/null value/);
    // The editor still works.
    expect((await run("return 2")).returned).toBe(2);
  });

  it("awaits frames and timers", async () => {
    // A SceneTreeTimer counts the frames' process time, and the first frame
    // it counts began before it was created, so by the wall clock it can end
    // up to one frame early. The code reports the wall time it waited and
    // the longest frame meanwhile.
    const result = await run(
      [
        "await tree.process_frame",
        "var longest: Array = [tree.root.get_process_delta_time()]",
        "var track: Callable = func() -> void: longest[0] = maxf(longest[0], tree.root.get_process_delta_time())",
        "tree.process_frame.connect(track)",
        "var began: int = Time.get_ticks_usec()",
        "await tree.create_timer(0.1).timeout",
        "var waited: float = (Time.get_ticks_usec() - began) / 1000.0",
        "tree.process_frame.disconnect(track)",
        'return ["done", waited, longest[0] * 1000.0]',
      ].join("\n"),
    );
    const [done, waitedMs, longestFrameMs] = result.returned as [string, number, number];
    expect(done).toBe("done");
    expect(waitedMs + longestFrameMs + 1, `waited ${waitedMs} ms, longest frame ${longestFrameMs} ms`).toBeGreaterThanOrEqual(100);
    expect(result.duration_ms).toBeGreaterThanOrEqual(Math.floor(waitedMs));
  });

  it("times out with timeout, the output so far, and a note that the code may still run", async () => {
    const error = await session.fail("execute_editor_script", {
      code: 'print("started")\nawait tree.create_timer(30).timeout\nreturn 1',
      timeout_ms: 400,
    });
    expect(error.code).toBe("timeout");
    expect(error.message).toMatch(/still/i);
    expect((error.data as { output: string[] }).output).toEqual(["started"]);
    expect((await run("return 3")).returned).toBe(3);
  });

  it("can edit the scene, with or without the undo history", async () => {
    const result = await run(
      [
        "var undo := EditorInterface.get_editor_undo_redo()",
        "var node := Node3D.new()",
        'node.name = "FromScript"',
        'undo.create_action("Add FromScript")',
        "undo.add_do_method(scene, \"add_child\", node, true)",
        "undo.add_do_method(node, \"set_owner\", scene)",
        "undo.add_do_reference(node)",
        "undo.add_undo_method(scene, \"remove_child\", node)",
        "undo.commit_action()",
        "return scene.get_node(\"FromScript\")",
      ].join("\n"),
    );
    expect(result.returned).toEqual({ $node: "FromScript", class: "Node3D" });
    const tree = await session.ok<{ unsaved: boolean }>("get_scene_tree", {});
    expect(tree.unsaved).toBe(true);
    await session.ok("internal.undo", {});
    const after = await run('return scene.has_node("FromScript")');
    expect(after.returned).toBe(false);
  });

  it("refuses empty code and a timeout out of range", async () => {
    expect((await session.fail("execute_editor_script", { code: "" })).code).toBe("invalid_params");
    expect((await session.fail("execute_editor_script", { code: "return 1", timeout_ms: 0 })).code).toBe("invalid_params");
    expect((await session.fail("execute_editor_script", { code: "return 1", timeout_ms: 120_001 })).code).toBe("invalid_params");
  });

  it("leaves no snippet files behind after it finishes", async () => {
    await run("return 1");
    const dir = path.join(session.projectDir, ".godot", "mcp_max", "exec");
    const left = fs.existsSync(dir) ? fs.readdirSync(dir).filter((f) => f.endsWith(".gd")) : [];
    expect(left).toEqual([]);
  });
});
