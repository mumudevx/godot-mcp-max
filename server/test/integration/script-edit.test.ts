import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { TRAVERSAL_PATHS, type ToolSession } from "../helpers/project-tools.js";
import {
  fixture,
  readBytes,
  readText,
  revisionOf,
  SCRIPT_FIXTURE_ERRORS,
  startScriptSession,
  waitForLanguageServer,
  writeText,
  type Diagnostic,
} from "../helpers/script-tools.js";

interface EditResult {
  path: string;
  changes: number;
  lines_before: number;
  lines_after: number;
  valid: boolean | null;
  errors: Diagnostic[];
  warnings: Diagnostic[];
  diagnostics: string;
  revision: string;
  editor_buffer: string;
  unchanged?: boolean;
}

interface ScriptState {
  cached: boolean;
  source?: string;
  global_classes: string[];
  nodes: Array<{ path: string; value?: string; call_result?: string }>;
}

describe("edit_script", () => {
  let session: ToolSession;
  let counter = 0;

  /** A fresh script with the given text, so every test edits its own file. */
  const scratch = (text: string): string => {
    counter += 1;
    const path = `res://editing/file_${counter}.gd`;
    writeText(session, path, text);
    return path;
  };

  /** Calls edit_script, expecting it to fail, and checks the file did not change. */
  const refused = async (params: Record<string, unknown>): Promise<{ code: string; message: string; hint?: string; data?: Record<string, unknown> }> => {
    const target = String(params.path);
    const before = readBytes(session, target);
    const err = await session.fail("edit_script", params);
    expect(readBytes(session, target), `a failed edit leaves ${target} byte-identical`).toEqual(before);
    return err;
  };

  const BASE = "extends Node\n\nvar speed: int = 1\nvar health: int = 10\n\n\nfunc tick() -> void:\n\tspeed += 1\n\thealth -= 1\n";

  beforeAll(async () => {
    session = await startScriptSession();
    await waitForLanguageServer(session);
  });

  afterAll(async () => {
    await session?.stop(SCRIPT_FIXTURE_ERRORS);
  });

  it("replaces exact text and leaves every other byte alone", async () => {
    const path = scratch(BASE);
    const result = await session.ok<EditResult>("edit_script", {
      path,
      replacements: [{ old_text: "var speed: int = 1", new_text: "var speed: int = 2" }],
    });
    const expected = BASE.replace("var speed: int = 1", "var speed: int = 2");
    expect(readText(session, path)).toBe(expected);
    expect(result).toEqual({
      path,
      changes: 1,
      lines_before: 9,
      lines_after: 9,
      valid: true,
      errors: [],
      warnings: [],
      diagnostics: "language_server",
      revision: revisionOf(expected),
      editor_buffer: "not_open",
    });
  });

  it("applies replacements in order, each on the result of the one before, and replace_all", async () => {
    const path = scratch(BASE);
    const result = await session.ok<EditResult>("edit_script", {
      path,
      replacements: [
        { old_text: "speed", new_text: "velocity", replace_all: true },
        { old_text: "var velocity: int = 1\n", new_text: "var velocity: int = 1\nvar armor: int = 0\n" },
      ],
    });
    expect(result.changes).toBe(3);
    expect(readText(session, path)).toBe(
      "extends Node\n\nvar velocity: int = 1\nvar armor: int = 0\nvar health: int = 10\n\n\nfunc tick() -> void:\n\tvelocity += 1\n\thealth -= 1\n",
    );
    expect(result).toMatchObject({ lines_before: 9, lines_after: 10 });
  });

  it("refuses a replacement that matches nowhere or several times, naming the entry", async () => {
    const path = scratch(BASE);
    const none = await refused({ path, replacements: [{ old_text: "health", new_text: "hp", replace_all: true }, { old_text: "var sped: int = 1", new_text: "x" }] });
    expect(none.code).toBe("invalid_params");
    expect(none.message).toContain("replacements[1]");
    expect(none.data).toMatchObject({ entry: 1, matches: 0, closest_line: 3, closest_text: "var speed: int = 1" });
    const several = await refused({ path, replacements: [{ old_text: "speed", new_text: "velocity" }] });
    expect(several.message).toContain("replacements[0]");
    expect(several.data).toMatchObject({ entry: 0, matches: 2, lines: [3, 8] });
    expect(several.hint).toMatch(/replace_all/);
    const indent = await refused({ path, replacements: [{ old_text: "    speed += 1", new_text: "\tspeed += 2" }] });
    expect(indent.data).toMatchObject({ closest_line: 8 });
  });

  it("replaces, inserts and deletes line ranges of the file before the call", async () => {
    const path = scratch("a\nb\nc\nd\ne\n");
    const result = await session.ok<EditResult>("edit_script", {
      path,
      line_edits: [
        { start_line: 4, end_line: 5, text: "" },
        { start_line: 1, end_line: 0, text: "extends Node\n## top" },
        { start_line: 2, end_line: 2, text: "B1\nB2\n" },
        { start_line: 6, end_line: 5, text: "tail" },
      ],
    });
    expect(readText(session, path)).toBe("extends Node\n## top\na\nB1\nB2\nc\ntail\n");
    expect(result).toMatchObject({ changes: 4, lines_before: 5, lines_after: 7 });
  });

  it("refuses overlapping or out-of-range line edits", async () => {
    const path = scratch("a\nb\nc\n");
    const overlap = await refused({ path, line_edits: [{ start_line: 1, end_line: 2, text: "x" }, { start_line: 2, end_line: 3, text: "y" }] });
    expect(overlap.code).toBe("invalid_params");
    expect(overlap.data).toMatchObject({ entries: [0, 1] });
    expect((await refused({ path, line_edits: [{ start_line: 2, end_line: 1, text: "x" }, { start_line: 2, end_line: 1, text: "y" }] })).code).toBe("invalid_params");
    expect((await refused({ path, line_edits: [{ start_line: 2, end_line: 3, text: "x" }, { start_line: 3, end_line: 2, text: "y" }] })).code).toBe("invalid_params");
    expect((await refused({ path, line_edits: [{ start_line: 0, end_line: 1, text: "x" }] })).code).toBe("invalid_params");
    expect((await refused({ path, line_edits: [{ start_line: 5, end_line: 4, text: "x" }] })).code).toBe("invalid_params");
    expect((await refused({ path, line_edits: [{ start_line: 2, end_line: 4, text: "x" }] })).code).toBe("invalid_params");
    expect((await refused({ path, line_edits: [{ start_line: 3, end_line: 1, text: "x" }] })).code).toBe("invalid_params");
    // An insert right before a replaced range is fine, and an insert at the end.
    await session.ok("edit_script", { path, line_edits: [{ start_line: 2, end_line: 1, text: "ins" }, { start_line: 2, end_line: 2, text: "B" }, { start_line: 4, end_line: 3, text: "end" }] });
    expect(readText(session, path)).toBe("a\nins\nB\nc\nend\n");
  });

  it("replaces the whole content", async () => {
    const path = scratch(BASE);
    const result = await session.ok<EditResult>("edit_script", { path, content: "extends Node2D\n" });
    expect(readText(session, path)).toBe("extends Node2D\n");
    expect(result).toMatchObject({ changes: 1, lines_before: 9, lines_after: 1, valid: true });
  });

  it("keeps CRLF line endings in every mode", async () => {
    const original = readBytes(session, fixture("crlf.gd")).toString("utf8");
    const path = scratch(original);
    await session.ok("edit_script", { path, replacements: [{ old_text: "var a: int = 1\nvar b", new_text: "var a: int = 5\nvar extra: int = 0\nvar b" }] });
    expect(readText(session, path)).toBe("extends Node\r\n\r\nvar a: int = 5\r\nvar extra: int = 0\r\nvar b: int = 2\r\n");
    await session.ok("edit_script", { path, line_edits: [{ start_line: 5, end_line: 5, text: "var b: int = 3\nvar c: int = 4" }] });
    expect(readText(session, path)).toBe("extends Node\r\n\r\nvar a: int = 5\r\nvar extra: int = 0\r\nvar b: int = 3\r\nvar c: int = 4\r\n");
    await session.ok("edit_script", { path, content: "extends Node\n\nvar z: int = 1\n" });
    expect(readText(session, path)).toBe("extends Node\r\n\r\nvar z: int = 1\r\n");
  });

  it("keeps a missing final newline, spaces indentation and non-ASCII text", async () => {
    const noNewline = scratch("extends Node\n\nvar a: int = 1");
    await session.ok("edit_script", { path: noNewline, replacements: [{ old_text: "= 1", new_text: "= 2" }] });
    expect(readText(session, noNewline)).toBe("extends Node\n\nvar a: int = 2");
    await session.ok("edit_script", { path: noNewline, line_edits: [{ start_line: 4, end_line: 3, text: "var b: int = 3\n" }] });
    expect(readText(session, noNewline)).toBe("extends Node\n\nvar a: int = 2\nvar b: int = 3");
    await session.ok("edit_script", { path: noNewline, content: "extends Node\n" });
    expect(readText(session, noNewline)).toBe("extends Node");

    const spaces = scratch(readText(session, fixture("spaces.gd")));
    await session.ok("edit_script", { path: spaces, replacements: [{ old_text: "    return x", new_text: "    x += 1\n    return x" }] });
    expect(readText(session, spaces)).toBe("extends Node\n\n\nfunc f() -> int:\n    var x: int = 1\n    x += 1\n    return x\n");

    const unicode = scratch(readText(session, fixture("unicode.gd")));
    const result = await session.ok<EditResult>("edit_script", { path: unicode, replacements: [{ old_text: "çağrı ⚔", new_text: "Straße 🎮" }] });
    const expected = 'extends Node\n## Grüße, 日本語 and emoji 🎮.\n\nvar label: String = "Straße 🎮"\n';
    expect(readText(session, unicode)).toBe(expected);
    expect(result.revision).toBe(revisionOf(expected));
  });

  it("keeps a UTF-8 byte order mark", async () => {
    const path = scratch("﻿extends Node\nvar a: int = 1\n");
    expect(readBytes(session, path).subarray(0, 3)).toEqual(Buffer.from([0xef, 0xbb, 0xbf]));
    await session.ok("edit_script", { path, replacements: [{ old_text: "= 1", new_text: "= 2" }] });
    expect(readBytes(session, path)).toEqual(Buffer.from("﻿extends Node\nvar a: int = 2\n", "utf8"));
  });

  it("edits one line of a 5000-line file without touching the rest", async () => {
    const original = readBytes(session, fixture("big.gd"));
    const path = scratch(original.toString("utf8"));
    const result = await session.ok<EditResult>("edit_script", { path, line_edits: [{ start_line: 4000, end_line: 4000, text: "var v3997: int = -1" }] });
    const after = readBytes(session, path);
    const lines = original.toString("utf8").split("\n");
    lines[3999] = "var v3997: int = -1";
    expect(after.toString("utf8")).toBe(lines.join("\n"));
    expect(result).toMatchObject({ lines_before: 5000, lines_after: 5000, valid: true });
    const head = original.indexOf("var v3997");
    expect(after.subarray(0, head)).toEqual(original.subarray(0, head));
    const tailStart = original.indexOf("var v3998");
    expect(after.subarray(after.length - (original.length - tailStart))).toEqual(original.subarray(tailStart));
  });

  it("checks expected_revision", async () => {
    const path = scratch(BASE);
    const read = await session.ok<{ revision: string }>("read_script", { path });
    writeText(session, path, BASE.replace("10", "11"));
    const err = await refused({ path, expected_revision: read.revision, replacements: [{ old_text: "speed: int = 1", new_text: "speed: int = 3" }] });
    expect(err.code).toBe("invalid_params");
    expect(err.data).toEqual({ current_revision: revisionOf(BASE.replace("10", "11")), expected_revision: read.revision });
    const ok = await session.ok<EditResult>("edit_script", {
      path,
      expected_revision: revisionOf(BASE.replace("10", "11")),
      replacements: [{ old_text: "speed: int = 1", new_text: "speed: int = 3" }],
    });
    expect(ok.changes).toBe(1);
  });

  it("reports an edit that changes nothing without writing", async () => {
    const path = scratch(BASE);
    const result = await session.ok<EditResult>("edit_script", { path, replacements: [{ old_text: "speed: int = 1", new_text: "speed: int = 1" }] });
    expect(result).toMatchObject({ unchanged: true, changes: 1, revision: revisionOf(BASE), editor_buffer: "not_open", valid: true });
    expect(readText(session, path)).toBe(BASE);
  });

  it("writes an edit that breaks the script and reports the error", async () => {
    const path = scratch(BASE);
    const result = await session.ok<EditResult>("edit_script", { path, replacements: [{ old_text: "\thealth -= 1\n", new_text: "\thealth -= \n" }] });
    expect(readText(session, path)).toBe(BASE.replace("\thealth -= 1\n", "\thealth -= \n"));
    expect(result.valid).toBe(false);
    expect(result.errors[0]).toMatchObject({ line: 9 });
  });

  it("refuses bad input and leaves the file alone", async () => {
    const path = scratch(BASE);
    expect((await refused({ path })).code).toBe("invalid_params");
    expect((await refused({ path, content: "x", replacements: [{ old_text: "a", new_text: "b" }] })).code).toBe("invalid_params");
    expect((await refused({ path, replacements: [] })).code).toBe("invalid_params");
    expect((await refused({ path, replacements: [{ old_text: "", new_text: "b" }] })).code).toBe("invalid_params");
    expect((await refused({ path, replacements: [{ old_text: "a" }] })).code).toBe("invalid_params");
    expect((await refused({ path, replacements: [{ old_text: "speed", new_text: "b", replace_all: "yes" }] })).code).toBe("invalid_params");
    expect((await refused({ path, line_edits: [{ start_line: 1, text: "x" }] })).code).toBe("invalid_params");
    expect((await refused({ path, line_edits: [{ start_line: 1.5, end_line: 1, text: "x" }] })).code).toBe("invalid_params");
    expect((await refused({ path, line_edits: [{ start_line: 1, end_line: 1 }] })).code).toBe("invalid_params");
    expect((await refused({ path, content: 5 })).code).toBe("invalid_params");
    expect((await session.fail("edit_script", { path: "res://editing/missing.gd", content: "x" })).code).toBe("not_found");
    expect((await session.fail("edit_script", { path: "res://editing/x.cs", content: "x" })).code).toBe("invalid_params");
    expect((await session.fail("edit_script", { path: "res://addons/godot_mcp_max/plugin.gd", content: "x" })).code).toBe("invalid_params");
    for (const bad of TRAVERSAL_PATHS) expect((await session.fail("edit_script", { path: `${bad}.gd`, content: "x" })).code, bad).toBe("invalid_params");
  });

  it("serializes concurrent edits of one file", async () => {
    const path = scratch("extends Node\nvar a: int = 0\nvar b: int = 0\n");
    const [first, second] = await Promise.all([
      session.raw("edit_script", { path, replacements: [{ old_text: "var a: int = 0", new_text: "var a: int = 1" }] }),
      session.raw("edit_script", { path, replacements: [{ old_text: "var b: int = 0", new_text: "var b: int = 2" }] }),
    ]);
    expect(first.ok && second.ok).toBe(true);
    expect(readText(session, path)).toBe("extends Node\nvar a: int = 1\nvar b: int = 2\n");

    // Both based on the same revision: exactly one wins, the other sees the change.
    const revision = revisionOf(readBytes(session, path));
    const racers = await Promise.all(
      [3, 4, 5].map((n) =>
        session.raw("edit_script", { path, expected_revision: revision, replacements: [{ old_text: "var a: int = 1", new_text: `var a: int = ${n}` }] }),
      ),
    );
    expect(racers.filter((r) => r.ok)).toHaveLength(1);
    const winner = racers.findIndex((r) => r.ok);
    expect(readText(session, path)).toBe(`extends Node\nvar a: int = ${winner + 3}\nvar b: int = 2\n`);
    for (const loser of racers.filter((r) => !r.ok)) {
      expect((loser.error as { code: string }).code).toBe("invalid_params");
      expect((loser.error as { data: { current_revision: string } }).data.current_revision).toBe(revisionOf(readBytes(session, path)));
    }
  });

  it("reloads a @tool script with a live instance in the open scene and keeps its values", async () => {
    await session.ok("open_scene", { path: fixture("live.tscn") });
    const before = await session.ok<ScriptState>("internal.script_state", { path: fixture("live_tool.gd"), property: "counter", call: "answer" });
    expect(before.nodes).toEqual([{ path: ".", value: "5", call_result: "1" }]);
    await session.ok("edit_script", { path: fixture("live_tool.gd"), replacements: [{ old_text: "return 1", new_text: "return 2" }] });
    const after = await session.ok<ScriptState>("internal.script_state", { path: fixture("live_tool.gd"), property: "counter", call: "answer" });
    expect(after.source).toBe(readText(session, fixture("live_tool.gd")));
    expect(after.nodes).toEqual([{ path: ".", value: "5", call_result: "2" }]);
    // A broken edit is written, but the loaded script is not recompiled: the
    // live instance keeps the last version that compiled, and nothing is
    // logged.
    const broken = await session.ok<EditResult>("edit_script", { path: fixture("live_tool.gd"), replacements: [{ old_text: "return 2", new_text: "return" }] });
    expect(broken.valid).toBe(false);
    expect(readText(session, fixture("live_tool.gd"))).toContain("\treturn\n");
    const kept = await session.ok<ScriptState>("internal.script_state", { path: fixture("live_tool.gd"), property: "counter", call: "answer" });
    expect(kept.nodes).toEqual([{ path: ".", value: "5", call_result: "2" }]);
    await session.ok("edit_script", { path: fixture("live_tool.gd"), replacements: [{ old_text: "\treturn\n", new_text: "\treturn 3\n" }] });
    const fixed = await session.ok<ScriptState>("internal.script_state", { path: fixture("live_tool.gd"), property: "counter", call: "answer" });
    expect(fixed.nodes).toEqual([{ path: ".", value: "5", call_result: "3" }]);
    await session.ok("internal.close_scene", { scene: fixture("live.tscn") });
  });

  it("edits an autoload script", async () => {
    const result = await session.ok<EditResult>("edit_script", {
      path: "res://game.gd",
      replacements: [{ old_text: "## Autoload used by the fixture to test autoload reporting.\n", new_text: "## Autoload used by the fixture to test autoload reporting.\n\nvar score: int = 0\n" }],
    });
    expect(result).toMatchObject({ valid: true, changes: 1 });
    expect(readText(session, "res://game.gd")).toContain("var score: int = 0\n");
    const settings = await session.ok<{ autoloads: Array<{ name: string; path: string }> }>("get_project_info");
    expect(JSON.stringify(settings)).toContain("res://game.gd");
  });

  it("registers a class_name that an edit adds or renames", async () => {
    const path = scratch("extends Node\n");
    await session.ok("edit_script", { path, line_edits: [{ start_line: 1, end_line: 0, text: "class_name EditedClassA" }] });
    let state = await session.ok<ScriptState>("internal.script_state", { path });
    expect(state.global_classes).toEqual(["EditedClassA"]);
    await session.ok("edit_script", { path, replacements: [{ old_text: "EditedClassA", new_text: "EditedClassB" }] });
    state = await session.ok<ScriptState>("internal.script_state", { path });
    expect(state.global_classes).toEqual(["EditedClassB"]);
    const ref = await session.ok<{ class: string; kind: string }>("get_class_reference", { class: "EditedClassB" });
    expect(ref).toMatchObject({ class: "EditedClassB", kind: "script" });
  });

  it("edits a script with an inner class", async () => {
    const path = scratch(readText(session, fixture("helper.gd")).replace("ScriptFixtureHelper", "InnerHolder").replaceAll("ScriptFixtureHelper", "InnerHolder"));
    const result = await session.ok<EditResult>("edit_script", { path, replacements: [{ old_text: "\tvar depth: int = 1\n", new_text: "\tvar depth: int = 2\n\n\tfunc deeper() -> int:\n\t\treturn depth + 1\n" }] });
    expect(result).toMatchObject({ valid: true, errors: [] });
  });
});
