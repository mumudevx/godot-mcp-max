import fs from "node:fs";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { endpointPath, type Endpoint } from "../../src/bridge/discovery.js";
import { expectNoUnexpectedErrors } from "../helpers/editor-logs.js";
import { assertNoEditorsLeft, createTestProject, removeTestProject, startEditor, testHome, type GodotEditor } from "../helpers/godot.js";
import { addHeadlessFixture, expectNoRunsLeft, HeadlessSession, write } from "../helpers/headless-tools.js";

/**
 * The headless toolset: Godot started by the server itself. First with no
 * editor at all, then beside a headless editor on the same project, which
 * must keep its endpoint file, its connection and its open scene.
 */

interface Message {
  severity: string;
  message: string;
  file?: string;
  line?: number;
  function?: string;
}

interface RunResult {
  exit_code: number | null;
  signal?: string;
  timed_out: boolean;
  duration_ms: number;
  command: string[];
  output: { stdout: string; stderr: string; truncated: boolean };
  errors: Message[];
  warnings: number;
  godot: { path: string; version: string };
  editor: { connected: boolean; rescanned: boolean };
  files_changed?: string[];
}

interface SceneResult extends RunResult {
  frames_run: number;
  ended: string;
  captured?: {
    frames: Array<{ frame: number; values: Array<{ path: string; property: string; value?: unknown; error?: string }> }>;
    end?: { frame: number; values: Array<{ path: string; property: string; value?: unknown; error?: string }> };
  };
}

interface ScriptResult extends RunResult {
  success: boolean;
  result?: unknown;
  result_type?: string;
  prints: string[];
  compile_error?: boolean;
  load_failed?: boolean;
}

describe("headless tools with no editor", () => {
  let project: string;
  let session: HeadlessSession;

  beforeAll(async () => {
    project = await createTestProject({
      mutate: (dir) => {
        addHeadlessFixture(dir);
        write(dir, "headless/env.gd", `extends SceneTree\n\nfunc _initialize() -> void:\n\tprint("env: ", OS.get_environment("M8_SECRET_VALUE"))\n\tquit()\n`);
        write(
          dir,
          "headless/env_scene.gd",
          `extends Node\n\nfunc _ready() -> void:\n\tprint("env: ", OS.get_environment("M8_SECRET_VALUE"))\n\tget_tree().quit()\n`,
        );
        write(
          dir,
          "headless/env_scene.tscn",
          `[gd_scene format=3]\n\n[ext_resource type="Script" path="res://headless/env_scene.gd" id="1"]\n\n[node name="Env" type="Node"]\nscript = ExtResource("1")\n`,
        );
      },
    });
    session = await HeadlessSession.start(project);
  });

  afterAll(async () => {
    await session?.close();
    if (project) {
      await expectNoRunsLeft(project);
      expect(fs.existsSync(path.join(project, ".godot", "mcp_max", "endpoint.json"))).toBe(false);
      removeTestProject(project);
    }
    assertNoEditorsLeft();
  });

  it("get_godot_executable finds Godot, reports its version and where templates are looked for", async () => {
    const exe = await session.ok<{
      path: string;
      version: string;
      version_parts: { major: number; minor: number; dotnet: boolean };
      source: string;
      dotnet: boolean;
      export_templates: { installed: boolean; path: string };
      candidates: unknown[];
      searched: string[];
    }>("get_godot_executable");
    expect(exe.version).toMatch(/^4\.\d+(\.\d+)?-\w+$/);
    expect(exe.version_parts.major).toBe(4);
    expect(exe.dotnet).toBe(false);
    expect(exe.source).toBe(process.env.GODOT_BIN ? "environment" : "path");
    // The tests' home folder has no templates.
    expect(exe.export_templates.installed).toBe(false);
    expect(exe.export_templates.path.startsWith(testHome())).toBe(true);
    expect(exe.searched[0]).toBe("--godot (not given)");
    const again = await session.ok<{ path: string }>("get_godot_executable", { refresh: true });
    expect(again.path).toBe(exe.path);
  });

  it("get_godot_executable: --godot wins, and a --godot that is not Godot is an error naming it", async () => {
    const exe = await session.ok<{ path: string }>("get_godot_executable");
    const named = await HeadlessSession.start(project, { argv: ["--godot", exe.path] });
    try {
      expect(await named.ok("get_godot_executable")).toMatchObject({ path: exe.path, source: "argument" });
    } finally {
      await named.close();
    }
    const wrong = await HeadlessSession.start(project, { argv: ["--godot", path.join(project, "no-such-godot")] });
    try {
      const error = await wrong.fail("get_godot_executable");
      expect(error.code).toBe("godot_not_found");
      expect(error.message).toContain("--godot names");
      expect(error.hint).toContain("--godot");
      const run = await wrong.fail("run_headless_scene", { frames: 1 });
      expect(run.code).toBe("godot_not_found");
    } finally {
      await wrong.close();
    }
  });

  it("run_headless_scene: a scene that quits by itself, with user args, a warning and properties captured at the end", async () => {
    const result = await session.ok<SceneResult>("run_headless_scene", {
      scene: "res://headless/quits.tscn",
      args: ["a", "b"],
      capture: {
        properties: [
          { path: ".", property: "position:x" },
          { path: "Child", property: "position" },
          { path: "/root/Game", property: "name" },
          { path: "Nope", property: "x" },
          { path: ".", property: "no_such_property" },
        ],
      },
    });
    expect(result.exit_code).toBe(7);
    expect(result.timed_out).toBe(false);
    expect(result.ended).toBe("quit");
    expect(result.frames_run).toBe(3);
    expect(result.output.stdout).toContain('quits: ready ["a", "b"]');
    expect(result.output.stdout).toContain("quits: done");
    expect(result.command).toEqual(expect.arrayContaining(["--headless", "--audio-driver", "Dummy", "--path", project, "-s", "res://addons/godot_mcp_max/headless/runner.gd", "--", "a", "b"]));
    expect(result.command).not.toContain("--editor");
    expect(result.warnings).toBe(1);
    expect(result.errors).toEqual([
      expect.objectContaining({ severity: "warning", message: "quits: a warning", file: "res://headless/quits.gd", line: 7, function: "_ready" }),
    ]);
    expect(result.captured?.end).toEqual({
      frame: 3,
      values: [
        { path: ".", property: "position:x", value: 30 },
        { path: "Child", property: "position", value: "Vector2(4, 5)" },
        { path: "/root/Game", property: "name", value: "Game" },
        { path: "Nope", property: "x", error: "No node at Nope." },
        { path: ".", property: "no_such_property", error: ". has no property no_such_property." },
      ],
    });
    expect(result.godot.version).toMatch(/^4\./);
    expect(result.editor).toEqual({ connected: false, rescanned: false });
  });

  it("run_headless_scene: frames stops a scene that never quits, and capture at frames reads values on those frames", async () => {
    const result = await session.ok<SceneResult>("run_headless_scene", {
      scene: "res://headless/forever.tscn",
      frames: 10,
      capture: { properties: [{ path: ".", property: "frames" }], at: [1, 5, 50] },
    });
    expect(result).toMatchObject({ exit_code: 0, timed_out: false, ended: "frames", frames_run: 10 });
    expect(result.captured?.frames).toEqual([
      { frame: 1, values: [{ path: ".", property: "frames", value: 1 }] },
      { frame: 5, values: [{ path: ".", property: "frames", value: 5 }] },
    ]);
    expect(result.captured?.end).toBeUndefined();
  });

  it("run_headless_scene: seconds counts game time, and fixed_fps runs frames without waiting", async () => {
    const result = await session.ok<SceneResult>("run_headless_scene", {
      scene: "res://headless/forever.tscn",
      seconds: 2,
      fixed_fps: 10,
      capture: { properties: [{ path: ".", property: "elapsed" }] },
    });
    expect(result.ended).toBe("seconds");
    expect(result.command).toEqual(expect.arrayContaining(["--fixed-fps", "10"]));
    expect([20, 21]).toContain(result.frames_run);
    expect(result.captured?.end?.values[0]?.value as number).toBeGreaterThanOrEqual(2);
    // Twenty frames at a fixed 10 fps take far less than two seconds.
    expect(result.duration_ms).toBeLessThan(10_000);
  });

  it("run_headless_scene: a scene that never quits times out, is stopped by pid and leaves no process", async () => {
    const result = await session.ok<SceneResult>("run_headless_scene", { scene: "res://headless/forever.tscn", timeout_ms: 2_000 });
    expect(result.timed_out).toBe(true);
    expect(result.ended).toBe("timeout");
    expect(result.exit_code).toBeNull();
    expect(result.signal).toBe("SIGTERM");
    expect(result.duration_ms).toBeGreaterThanOrEqual(2_000);
    expect(result.output.stdout).toContain("forever: ready");
    await expectNoRunsLeft(project, 1_000);
  });

  it("run_headless_scene: the main scene by default", async () => {
    const result = await session.ok<SceneResult>("run_headless_scene", { frames: 2, capture: { properties: [{ path: ".", property: "name" }] } });
    expect(result).toMatchObject({ exit_code: 0, ended: "frames", frames_run: 2 });
    expect(result.captured?.end?.values).toEqual([{ path: ".", property: "name", value: "Main" }]);
  });

  it("run_headless_scene: engine and script errors come back parsed with file and line", async () => {
    const result = await session.ok<SceneResult>("run_headless_scene", { scene: "res://headless/errors.tscn", frames: 2 });
    expect(result.exit_code).toBe(0);
    expect(result.errors).toEqual([
      expect.objectContaining({ severity: "error", message: "errors: pushed", file: "res://headless/errors.gd", line: 4, function: "_ready" }),
      expect.objectContaining({ severity: "error", file: "res://headless/errors.gd", line: 7, function: "_ready" }),
    ]);
    expect(result.errors[1]?.message).toMatch(/Nil|null/);
    expect(result.output.stderr).toContain("errors: pushed");
  });

  it("run_headless_scene: env values and credential-looking arguments are masked", async () => {
    const secret = "m8-very-secret-value";
    const result = await session.ok<SceneResult>("run_headless_scene", {
      scene: "res://headless/env_scene.tscn",
      env: { M8_SECRET_VALUE: secret },
      args: ["--password=hunter2", "--token", "abc123", "plain"],
    });
    expect(result.output.stdout).toContain("env: ***");
    expect(result.command).toEqual(expect.arrayContaining(["--password=***", "--token", "***", "plain"]));
    const text = JSON.stringify(result);
    expect(text).not.toContain(secret);
    expect(text).not.toContain("hunter2");
    expect(text).not.toContain("abc123");
  });

  it("run_headless_scene refuses bad scenes before starting anything", async () => {
    expect((await session.fail("run_headless_scene", { scene: "res://headless/nope.tscn" })).code).toBe("not_found");
    expect((await session.fail("run_headless_scene", { scene: "C:/x.tscn" })).code).toBe("invalid_params");
    expect((await session.fail("run_headless_scene", { scene: "res://../x.tscn" })).code).toBe("invalid_params");
  });

  it("run_headless_script: code returns an encoded value and its prints", async () => {
    const result = await session.ok<ScriptResult>("run_headless_script", {
      code: 'print("hello from code")\nvar v: Vector2 = Vector2(1, 2)\nreturn {"n": 3, "v": v, "game": tree.root.get_node("Game"), "autoloads": tree.root.get_child_count()}',
    });
    expect(result).toMatchObject({ exit_code: 0, success: true, timed_out: false, result_type: "Dictionary" });
    expect(result.result).toEqual({ n: 3, v: "Vector2(1, 2)", game: { $node: "/root/Game", class: "Node" }, autoloads: 2 });
    expect(result.prints).toEqual(["hello from code"]);
    expect(result.errors).toEqual([]);
  });

  it("run_headless_script: await and user args work; load_autoloads: false takes the autoloads out", async () => {
    const awaited = await session.ok<ScriptResult>("run_headless_script", { code: "await tree.process_frame\nreturn args", args: ["x", "y"] });
    expect(awaited.result).toEqual(["x", "y"]);
    const without = await session.ok<ScriptResult>("run_headless_script", { code: "return tree.root.get_child_count()", load_autoloads: false });
    expect(without.result).toBe(0);
  });

  it("run_headless_script: a compile error is a result with lines of the code and a non-zero exit code", async () => {
    const result = await session.ok<ScriptResult>("run_headless_script", { code: "var a: int = 1\nreturn missing_name + a" });
    expect(result.exit_code).toBe(1);
    expect(result.success).toBe(false);
    expect(result.compile_error).toBe(true);
    expect(result.result).toBeUndefined();
    expect(result.errors[0]).toMatchObject({ severity: "error", file: "<code>", line: 2 });
    expect(result.errors[0]?.message).toContain("missing_name");
  });

  it("run_headless_script: a run-time error is reported on its line of the code", async () => {
    const result = await session.ok<ScriptResult>("run_headless_script", { code: 'var n: Variant = null\nprint("before")\nreturn n.foo()' });
    expect(result.exit_code).toBe(0);
    expect(result.success).toBe(false);
    expect(result.result).toBeNull();
    expect(result.prints).toEqual(["before"]);
    expect(result.errors).toEqual([expect.objectContaining({ severity: "error", file: "<code>", line: 3, function: "<code>" })]);
  });

  it("run_headless_script: code that never returns times out and leaves no process", async () => {
    const result = await session.ok<ScriptResult>("run_headless_script", { code: "await tree.create_timer(600).timeout\nreturn 1", timeout_ms: 1_500 });
    expect(result.timed_out).toBe(true);
    expect(result.success).toBe(false);
    await expectNoRunsLeft(project, 1_000);
  });

  it("run_headless_script: a res:// SceneTree script runs as the main loop", async () => {
    const result = await session.ok<ScriptResult>("run_headless_script", { script: "res://headless/main_loop.gd", args: ["q"] });
    expect(result.exit_code).toBe(3);
    expect(result.prints).toEqual(['main loop: args ["q"]', "main loop: has Game true"]);
    expect(result.command).toEqual(expect.arrayContaining(["-s", "res://headless/main_loop.gd", "--", "q"]));
  });

  it("run_headless_script: a script that does not compile may exit with 0 in Godot, so success and load_failed say it", async () => {
    const result = await session.ok<ScriptResult>("run_headless_script", { script: "res://headless/broken_loop.gd" });
    // 0 on macOS; the Linux build of 4.7.2 exited with 1 in CI. Either way
    // success and load_failed carry the outcome.
    expect([0, 1]).toContain(result.exit_code);
    expect(result.success).toBe(false);
    expect(result.load_failed).toBe(true);
    expect(result.errors[0]).toMatchObject({ severity: "error", file: "res://headless/broken_loop.gd", line: 4 });
  });

  it("run_headless_script refuses bad input", async () => {
    expect((await session.fail("run_headless_script", {})).code).toBe("invalid_params");
    expect((await session.fail("run_headless_script", { code: "return 1", script: "res://headless/main_loop.gd" })).code).toBe("invalid_params");
    expect((await session.fail("run_headless_script", { script: "res://headless/main_loop.gd", load_autoloads: false })).code).toBe("invalid_params");
    expect((await session.fail("run_headless_script", { script: "res://headless/none.gd" })).code).toBe("not_found");
  });

  it("scene and code runs need the addon's runner script", async () => {
    const runner = path.join(project, "addons", "godot_mcp_max", "headless", "runner.gd");
    const moved = `${runner}.away`;
    fs.renameSync(runner, moved);
    try {
      expect((await session.fail("run_headless_scene", { frames: 1 })).code).toBe("addon_missing");
      expect((await session.fail("run_headless_script", { code: "return 1" })).code).toBe("addon_missing");
    } finally {
      fs.renameSync(moved, runner);
    }
  });
});

describe("headless tools beside a connected editor on the same project", () => {
  let editor: GodotEditor;
  let session: HeadlessSession;

  beforeAll(async () => {
    const project = await createTestProject({ mutate: addHeadlessFixture });
    editor = await startEditor({ projectDir: project, removeProjectOnStop: true });
    session = await HeadlessSession.start(project);
  });

  afterAll(async () => {
    await session?.close();
    if (editor) {
      try {
        if (editor.running && editor.endpoint) await expectNoUnexpectedErrors(editor.endpoint);
      } finally {
        const project = editor.projectDir;
        await expectNoRunsLeft(project).catch(() => {});
        await editor.stop();
      }
    }
    assertNoEditorsLeft();
  });

  it("runs leave the endpoint file, the editor connection and the open scene alone, and a run that wrote a file asks for a rescan", async () => {
    const file = endpointPath(editor.projectDir);
    const endpointBefore = fs.readFileSync(file, "utf8");
    const mtimeBefore = fs.statSync(file).mtimeMs;
    const endpoint = JSON.parse(endpointBefore) as Endpoint;
    expect(endpoint.executable).toBeTruthy();
    await session.ok("open_scene", { path: "res://headless/quits.tscn" });
    const treeBefore = await session.ok<Record<string, unknown>>("get_scene_tree");

    const wrote = await session.ok<SceneResult>("run_headless_scene", { scene: "res://headless/writes.tscn", frames: 5 });
    expect(wrote.exit_code).toBe(0);
    expect(fs.readFileSync(path.join(editor.projectDir, "headless", "written.txt"), "utf8")).toBe("written by a headless run");
    expect(wrote.files_changed).toEqual(["res://headless/written.txt"]);
    expect(wrote.editor).toEqual({ connected: true, rescanned: true });

    const code = await session.ok<ScriptResult>("run_headless_script", { code: "return 2 + 2" });
    expect(code.result).toBe(4);
    expect(code.editor).toEqual({ connected: true, rescanned: false });

    const scene = await session.ok<SceneResult>("run_headless_scene", { scene: "res://headless/quits.tscn" });
    expect(scene.exit_code).toBe(7);

    expect(fs.readFileSync(file, "utf8")).toBe(endpointBefore);
    expect(fs.statSync(file).mtimeMs).toBe(mtimeBefore);
    expect(editor.running).toBe(true);
    expect(await session.ok<Record<string, unknown>>("get_scene_tree")).toEqual(treeBefore);
    expect(await session.ok("get_project_info")).toMatchObject({ project_path: editor.projectDir });
    // The editor found the new file through the rescan.
    const found = await session.ok<{ matches: Array<{ path: string }> }>("search_files", { query: "written.txt" });
    expect(found.matches.map((f) => f.path)).toContain("res://headless/written.txt");
  });

  it("get_godot_executable takes the connected editor's executable when nothing more explicit is set", async () => {
    const result = await session.ok<{ path: string; source: string }>("get_godot_executable", { refresh: true });
    const endpoint = JSON.parse(fs.readFileSync(endpointPath(editor.projectDir), "utf8")) as Endpoint;
    if (process.env.GODOT_BIN || process.env.GODOT) {
      expect(result.source).toBe("environment");
    } else {
      expect(result).toEqual(expect.objectContaining({ source: "editor", path: endpoint.executable }));
    }
  });
});
