import fs from "node:fs";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { Endpoint } from "../../src/bridge/discovery.js";
import { expectNoUnexpectedErrors } from "../helpers/editor-logs.js";
import { assertNoEditorsLeft, createTestProject, removeTestProject, runGodot, startEditor, type GodotEditor } from "../helpers/godot.js";
import { RawClient } from "../helpers/raw-client.js";
import { slowLimit } from "../helpers/slow.js";
import { godotAtLeast } from "../helpers/godot-version.js";

// A probe that writes what Godot's own JSON.stringify() and our json_safe.gd
// make of awkward values, one file per case.
const PROBE = `extends SceneTree

const JsonSafe := preload("res://addons/godot_mcp_max/core/json_safe.gd")


func _init() -> void:
	var controls: String = ""
	for c: int in range(1, 0x20):
		controls += char(c)
	controls += char(0x7f)
	var ansi: String = char(27) + "[31mred" + char(27) + "[0m"
	_write("engine_ansi", JSON.stringify(ansi))
	_write("engine_controls", JSON.stringify(controls))
	_write("engine_nonfinite", JSON.stringify([INF, -INF]))
	_write("safe_ansi", JsonSafe.encode(ansi))
	_write("safe_controls", JsonSafe.encode(controls))
	_write("safe_nonfinite", JsonSafe.encode([INF, -INF, NAN, 1.5, {"inf": INF}]))
	_write("safe_types", JsonSafe.encode({
		&"name": NodePath("a/b"), 3: PackedInt32Array([1, 2]), "f32": PackedFloat32Array([0.5, INF]),
		"vec": Vector2(1, 2), "null": null, "bool": true, "nested": [[{"x": "\\\\\\""}]],
	}))
	_write("nul_in_string", str(("a" + char(0) + "b").unicode_at(1)))
	_write("lone_surrogate_in_string", str(("a" + char(0xD800) + "b").unicode_at(1)))
	quit()


func _write(name: String, text: String) -> void:
	var file: FileAccess = FileAccess.open("res://probe_out/%s.txt" % name, FileAccess.WRITE)
	file.store_string(text)
	file.close()
`;

describe("Godot's JSON.stringify (characterisation; this is why json_safe.gd exists)", () => {
  let project: string;
  const out: Record<string, string> = {};

  beforeAll(async () => {
    project = await createTestProject();
    fs.mkdirSync(path.join(project, "probe_out"));
    fs.writeFileSync(path.join(project, "json_probe.gd"), PROBE);
    const result = await runGodot(["--headless", "--path", project, "--script", "res://json_probe.gd"], { projectDir: project });
    expect(result.code, result.output).toBe(0);
    for (const file of fs.readdirSync(path.join(project, "probe_out"))) {
      out[file.replace(/\.txt$/, "")] = fs.readFileSync(path.join(project, "probe_out", file), "utf8");
    }
  });

  afterAll(() => {
    if (project) removeTestProject(project);
  });

  it("emits raw ESC from ANSI sequences, which JSON.parse rejects", () => {
    expect(out.engine_ansi).toContain("\u001b");
    expect(() => JSON.parse(out.engine_ansi as string)).toThrow(SyntaxError);
  });

  it("leaves other control characters raw and writes U+000B as \\v, which is not JSON", () => {
    expect(out.engine_controls).toContain("\\v");
    expect(out.engine_controls).toContain("\u0001");
    expect(out.engine_controls).toContain("\u007f");
    expect(() => JSON.parse(out.engine_controls as string)).toThrow(SyntaxError);
  });

  it("writes infinities as 1e99999 (parses, but as Infinity), or as inf before Godot 4.6 (not JSON)", () => {
    expect(out.engine_nonfinite).toBe(godotAtLeast("4.6") ? "[1e99999,-1e99999]" : "[inf,-inf]");
  });

  it("cannot hold a lone surrogate in a String (it becomes U+FFFD); U+0000 too from Godot 4.6", () => {
    expect(out.nul_in_string).toBe(String(godotAtLeast("4.6") ? 0xfffd : 0));
    expect(out.lone_surrogate_in_string).toBe(String(0xfffd));
  });

  it("json_safe.encode produces valid JSON for the same input", () => {
    expect(JSON.parse(out.safe_ansi as string)).toBe("\u001b[31mred\u001b[0m");
    let controls = "";
    for (let c = 1; c < 0x20; c++) controls += String.fromCharCode(c);
    controls += "\u007f";
    expect(JSON.parse(out.safe_controls as string)).toBe(controls);
    expect(out.safe_controls).not.toMatch(/[\u0000-\u001f\u007f]/);
  });

  it("json_safe.encode turns non-finite floats into null and engine types into JSON types", () => {
    expect(JSON.parse(out.safe_nonfinite as string)).toEqual([null, null, null, 1.5, { inf: null }]);
    expect(JSON.parse(out.safe_types as string)).toEqual({
      name: "a/b",
      "3": [1, 2],
      f32: [0.5, null],
      vec: "Vector2(1, 2)",
      null: null,
      bool: true,
      nested: [[{ x: '\\"' }]],
    });
  });
});

describe("internal.echo round trips through the editor", () => {
  let editor: GodotEditor;
  let endpoint: Endpoint;
  let client: RawClient;
  let nextId = 1;

  beforeAll(async () => {
    editor = await startEditor();
    endpoint = editor.endpoint as Endpoint;
    client = await RawClient.authenticated(endpoint.port, endpoint.token);
  });

  afterAll(async () => {
    try {
      client?.close();
      // Sending U+0000 makes the engine log a Unicode parsing message.
      await expectNoUnexpectedErrors(endpoint, [/Unicode parsing error/]);
    } finally {
      await editor?.stop();
      assertNoEditorsLeft();
    }
  });

  async function echo(value: unknown): Promise<unknown> {
    const reply = await client.request(nextId++, "internal.echo", { value }, 30_000);
    expect(reply.ok, JSON.stringify(reply).slice(0, 500)).toBe(true);
    return (reply.result as { value: unknown }).value;
  }

  it("every code point from U+0001 to U+001F, and U+007F, alone and together", async () => {
    let all = "";
    for (let c = 1; c < 0x20; c++) {
      const ch = String.fromCharCode(c);
      all += ch;
      expect(await echo(`a${ch}b`)).toBe(`a${ch}b`);
    }
    expect(await echo("\u007f")).toBe("\u007f");
    expect(await echo(all + "\u007f")).toBe(all + "\u007f");
    expect(await echo("\u001b[31mred\u001b[0m")).toBe("\u001b[31mred\u001b[0m");
  });

  it("U+0000 comes back as U+FFFD (Godot strings cannot hold NUL), or as U+0000 before Godot 4.6", async () => {
    expect(await echo("a\u0000b")).toBe(godotAtLeast("4.6") ? "a\ufffdb" : "a\u0000b");
  });

  it("quotes, backslashes, slashes and emoji", async () => {
    const tricky = `"quoted" \\back\\slash\\ /slash/ \\"mixed\\" \\u0041 😀 👩‍💻 ünïcödé \u2028\u2029`;
    expect(await echo(tricky)).toBe(tricky);
  });

  it("an escaped surrogate pair; a lone surrogate is rejected as malformed JSON", async () => {
    client.sendText(`{"id":"pair","method":"internal.echo","params":{"value":"\\ud83d\\ude00"}}`);
    expect(await client.waitFor((m) => (m as { id?: unknown }).id === "pair")).toMatchObject({ ok: true, result: { value: "😀" } });
    client.messages.length = 0;
    client.sendText(`{"id":"lone","method":"internal.echo","params":{"value":"\\ud800"}}`);
    const reply = await client.waitFor((m) => (m as { id?: unknown }).id === null);
    expect(reply).toMatchObject({ ok: false, error: { code: "invalid_params" } });
    expect(String((reply.error as { message: string }).message)).toContain("surrogate");
  });

  it("a 1 MB string", async () => {
    const unit = 'abc\u001b[0m"\\😀\n\t\u0001xyz';
    const big = unit.repeat(Math.ceil((1 << 20) / unit.length)).slice(0, 1 << 20);
    expect(big.length).toBe(1 << 20);
    const started = Date.now();
    const back = (await echo(big)) as string;
    expect(back.length).toBe(big.length);
    expect(back === big).toBe(true);
    expect(Date.now() - started).toBeLessThan(slowLimit(10_000));
  });

  it("nested arrays and dictionaries with numbers, booleans and null", async () => {
    const value = {
      list: [1, 2.5, -3, 0, true, false, null, "s", [[], {}], [[["deep"]]]],
      map: { a: { b: { c: { d: [1, { e: "\u0007" }] } } }, "key with \u001b": 1 },
      big: 9007199254740991,
      small: -0.000123,
    };
    expect(await echo(value)).toEqual(value);
  });
});
