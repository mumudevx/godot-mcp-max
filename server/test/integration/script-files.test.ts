import fs from "node:fs";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { TRAVERSAL_PATHS, type ToolSession } from "../helpers/project-tools.js";
import {
  diskPath,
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

interface ScriptEntry {
  path: string;
  uid?: string;
  class_name?: string;
  extends: string;
  tool: boolean;
  lines: number;
}

interface ReadResult {
  path: string;
  content: string;
  start_line: number;
  end_line: number;
  total_lines: number;
  truncated: boolean;
  revision: string;
  open_in_editor: boolean;
  unsaved_in_editor: boolean | null;
}

interface CreateResult {
  path: string;
  uid: string;
  created: boolean;
  overwritten: boolean;
  class_name?: string;
  class_registered?: boolean;
  valid: boolean | null;
  errors: Diagnostic[];
  warnings: Diagnostic[];
  diagnostics: string;
  revision: string;
  editor_buffer: string;
}

describe("list_scripts", () => {
  let session: ToolSession;

  beforeAll(async () => {
    session = await startScriptSession();
  });

  afterAll(async () => {
    await session?.stop(SCRIPT_FIXTURE_ERRORS);
  });

  it("lists the scripts of a folder with their header facts, sorted by path", async () => {
    const result = await session.ok<{ scripts: ScriptEntry[]; total: number; truncated: boolean }>("list_scripts", { path: "res://script_fixture" });
    const paths = result.scripts.map((s) => s.path);
    expect(paths).toEqual([...paths].sort());
    expect(result.total).toBe(result.scripts.length);
    expect(result.truncated).toBe(false);
    const byPath = new Map(result.scripts.map((s) => [s.path, s]));
    expect(byPath.get(fixture("helper.gd"))).toMatchObject({ class_name: "ScriptFixtureHelper", extends: "Node", tool: false, lines: 26 });
    expect(byPath.get(fixture("helper.gd"))?.uid).toMatch(/^uid:\/\/[a-z0-9]+$/);
    expect(byPath.get(fixture("live_tool.gd"))).toMatchObject({ extends: "Node", tool: true });
    expect(byPath.get(fixture("dep.gd"))).toMatchObject({ extends: "RefCounted" });
    expect(byPath.get(fixture("sprite_only.gd"))).toMatchObject({ extends: "Sprite2D" });
    expect(byPath.get(fixture("big.gd"))?.lines).toBe(5000);
    expect(byPath.get(fixture("crlf.gd"))?.lines).toBe(4);
    expect(byPath.get(fixture("no_newline.gd"))?.lines).toBe(3);
    expect(byPath.get(fixture("dep.gd"))).not.toHaveProperty("class_name");
  });

  it("reads extends given as a path and class_name on the extends line", async () => {
    writeText(session, "res://listing/by_path.gd", 'extends "res://script_fixture/mover.gd"\n');
    writeText(session, "res://listing/same_line.gd", "@tool class_name SameLine extends Node2D\n");
    const result = await session.ok<{ scripts: ScriptEntry[] }>("list_scripts", { path: "res://listing" });
    expect(result.scripts).toEqual([
      expect.objectContaining({ path: "res://listing/by_path.gd", extends: "res://script_fixture/mover.gd", tool: false }),
      expect.objectContaining({ path: "res://listing/same_line.gd", extends: "Node2D", class_name: "SameLine", tool: true }),
    ]);
  });

  it("skips addons unless asked, and never lists the plugin's own folder", async () => {
    writeText(session, "res://addons/other/thing.gd", "extends Node\n");
    const all = await session.ok<{ scripts: ScriptEntry[] }>("list_scripts", { limit: 2000 });
    expect(all.scripts.some((s) => s.path.startsWith("res://addons/"))).toBe(false);
    expect(all.scripts.map((s) => s.path)).toContain("res://scripts/player.gd");
    const withAddons = await session.ok<{ scripts: ScriptEntry[] }>("list_scripts", { include_addons: true, limit: 2000 });
    expect(withAddons.scripts.map((s) => s.path)).toContain("res://addons/other/thing.gd");
    expect(withAddons.scripts.some((s) => s.path.startsWith("res://addons/godot_mcp_max/"))).toBe(false);
    const inside = await session.ok<{ scripts: ScriptEntry[] }>("list_scripts", { path: "res://addons/other" });
    expect(inside.scripts.map((s) => s.path)).toEqual(["res://addons/other/thing.gd"]);
    const plugin = await session.ok<{ scripts: ScriptEntry[] }>("list_scripts", { path: "res://addons/godot_mcp_max" });
    expect(plugin.scripts).toEqual([]);
  });

  it("truncates at the limit and reports the total", async () => {
    const result = await session.ok<{ scripts: ScriptEntry[]; total: number; truncated: boolean }>("list_scripts", { path: "res://script_fixture", limit: 2 });
    expect(result.scripts).toHaveLength(2);
    expect(result.truncated).toBe(true);
    expect(result.total).toBeGreaterThan(2);
  });

  it("refuses a missing folder, a file and bad input", async () => {
    expect((await session.fail("list_scripts", { path: "res://nope" })).code).toBe("not_found");
    expect((await session.fail("list_scripts", { path: fixture("helper.gd") })).code).toBe("invalid_params");
    expect((await session.fail("list_scripts", { limit: 0 })).code).toBe("invalid_params");
    expect((await session.fail("list_scripts", { limit: 2001 })).code).toBe("invalid_params");
    for (const bad of TRAVERSAL_PATHS) expect((await session.fail("list_scripts", { path: bad })).code, bad).toBe("invalid_params");
  });
});

describe("read_script", () => {
  let session: ToolSession;

  beforeAll(async () => {
    session = await startScriptSession();
  });

  afterAll(async () => {
    await session?.stop(SCRIPT_FIXTURE_ERRORS);
  });

  it("returns the file as it is on disk, with a revision of its bytes", async () => {
    const result = await session.ok<ReadResult>("read_script", { path: fixture("helper.gd") });
    const text = readText(session, fixture("helper.gd"));
    expect(result).toEqual({
      path: fixture("helper.gd"),
      content: text,
      start_line: 1,
      end_line: 26,
      total_lines: 26,
      truncated: false,
      revision: revisionOf(readBytes(session, fixture("helper.gd"))),
      open_in_editor: false,
      unsaved_in_editor: false,
    });
  });

  it("keeps CRLF line endings, a missing final newline and non-ASCII text", async () => {
    const crlf = await session.ok<ReadResult>("read_script", { path: fixture("crlf.gd") });
    expect(crlf.content).toBe("extends Node\r\n\r\nvar a: int = 1\r\nvar b: int = 2\r\n");
    const partial = await session.ok<ReadResult>("read_script", { path: fixture("crlf.gd"), start_line: 3, max_lines: 1 });
    expect(partial).toMatchObject({ content: "var a: int = 1\r\n", start_line: 3, end_line: 3, total_lines: 4, truncated: true });
    const noNewline = await session.ok<ReadResult>("read_script", { path: fixture("no_newline.gd") });
    expect(noNewline).toMatchObject({ content: "extends Node\n\nvar a: int = 1", total_lines: 3 });
    const unicode = await session.ok<ReadResult>("read_script", { path: fixture("unicode.gd") });
    expect(unicode.content).toBe(readText(session, fixture("unicode.gd")));
    expect(unicode.revision).toBe(revisionOf(readBytes(session, fixture("unicode.gd"))));
  });

  it("pages through a 5000-line file", async () => {
    const first = await session.ok<ReadResult>("read_script", { path: fixture("big.gd") });
    expect(first).toMatchObject({ start_line: 1, end_line: 500, total_lines: 5000, truncated: true });
    expect(first.content.split("\n")).toHaveLength(501);
    const whole = await session.ok<ReadResult>("read_script", { path: fixture("big.gd"), max_lines: 5000 });
    expect(whole).toMatchObject({ end_line: 5000, truncated: false });
    expect(whole.content).toBe(readText(session, fixture("big.gd")));
    const last = await session.ok<ReadResult>("read_script", { path: fixture("big.gd"), start_line: 4999, max_lines: 10 });
    expect(last).toMatchObject({ content: "var v4996: int = 4996\nvar v4997: int = 4997\n", start_line: 4999, end_line: 5000, truncated: false });
    expect(last.revision).toBe(first.revision);
  });

  it("reads an empty file", async () => {
    writeText(session, "res://reading/empty.gd", "");
    const result = await session.ok<ReadResult>("read_script", { path: "res://reading/empty.gd" });
    expect(result).toMatchObject({ content: "", total_lines: 0, start_line: 1, end_line: 0, truncated: false });
  });

  it("refuses missing files, other file kinds, a start past the end and bad input", async () => {
    const missing = await session.fail("read_script", { path: "res://script_fixture/helpr.gd" });
    expect(missing.code).toBe("not_found");
    expect(JSON.stringify(missing)).toContain("helper.gd");
    const cs = await session.fail("read_script", { path: "res://x.cs" });
    expect(cs.code).toBe("invalid_params");
    expect(`${cs.message} ${cs.hint}`).toMatch(/C#/);
    const shader = await session.fail("read_script", { path: "res://shaders/x.gdshader" });
    expect(shader.code).toBe("invalid_params");
    const scene = await session.fail("read_script", { path: fixture("holder.tscn") });
    expect(scene.code).toBe("invalid_params");
    expect(`${scene.message} ${scene.hint}`).toMatch(/get_scene_file_content/);
    expect((await session.fail("read_script", { path: fixture("helper.gd"), start_line: 27 })).code).toBe("invalid_params");
    expect((await session.fail("read_script", { path: fixture("helper.gd"), start_line: 0 })).code).toBe("invalid_params");
    expect((await session.fail("read_script", { path: fixture("helper.gd"), max_lines: 5001 })).code).toBe("invalid_params");
    expect((await session.fail("read_script", {})).code).toBe("invalid_params");
    for (const bad of TRAVERSAL_PATHS) expect((await session.fail("read_script", { path: `${bad}.gd` })).code, bad).toBe("invalid_params");
  });

  it("refuses a file that is not valid UTF-8", async () => {
    fs.mkdirSync(diskPath(session, "res://reading"), { recursive: true });
    fs.writeFileSync(diskPath(session, "res://reading/latin1.gd"), Buffer.from([0x65, 0x78, 0x74, 0xe9, 0x0a]));
    const err = await session.fail("read_script", { path: "res://reading/latin1.gd" });
    expect(err.code).toBe("invalid_params");
    expect(err.message).toMatch(/UTF-8/);
  });
});

describe("create_script", () => {
  let session: ToolSession;

  beforeAll(async () => {
    session = await startScriptSession();
    await waitForLanguageServer(session);
  });

  afterAll(async () => {
    await session?.stop([...SCRIPT_FIXTURE_ERRORS]);
  });

  it("writes a template script whose class_name add_node can use at once", async () => {
    const result = await session.ok<CreateResult>("create_script", {
      path: "res://created/deep/folder/spinner.gd",
      extends: "Node2D",
      class_name: "CreatedSpinner",
    });
    const text = readText(session, "res://created/deep/folder/spinner.gd");
    expect(text).toBe("class_name CreatedSpinner\nextends Node2D\n");
    expect(result).toMatchObject({
      path: "res://created/deep/folder/spinner.gd",
      created: true,
      overwritten: false,
      class_name: "CreatedSpinner",
      class_registered: true,
      valid: true,
      errors: [],
      warnings: [],
      diagnostics: "language_server",
      revision: revisionOf(text),
      editor_buffer: "not_open",
    });
    expect(result.uid).toMatch(/^uid:\/\//);
    expect(fs.readFileSync(`${diskPath(session, result.path)}.uid`, "utf8").trim()).toBe(result.uid);
    expect(await session.ok("uid_to_project_path", { uid: result.uid })).toMatchObject({ path: result.path });
    await session.ok("open_scene", { path: fixture("holder.tscn") });
    const added = await session.ok<{ type: string; script?: string }>("add_node", { parent: ".", type: "CreatedSpinner", name: "Spin" });
    expect(added).toMatchObject({ type: "Node2D", script: result.path });
    await session.ok("internal.close_scene", { scene: fixture("holder.tscn") });
  });

  it("defaults to extends Node", async () => {
    await session.ok("create_script", { path: "res://created/plain.gd" });
    expect(readText(session, "res://created/plain.gd")).toBe("extends Node\n");
  });

  it("writes given content as is and reports its diagnostics without refusing", async () => {
    const content = "extends Node\r\n\r\nfunc f() -> void:\r\n\tvar unused: int = 1\r\n\treturn 5\r\n";
    const result = await session.ok<CreateResult>("create_script", { path: "res://created/broken.gd", content });
    expect(readBytes(session, "res://created/broken.gd").toString("utf8")).toBe(content);
    expect(result.valid).toBe(false);
    expect(result.errors).toEqual([expect.objectContaining({ line: 5, column: 2, message: expect.stringMatching(/return/i) })]);
    expect(result.warnings).toEqual([expect.objectContaining({ line: 4, code: "unused_variable" })]);
    expect(result.uid).toMatch(/^uid:\/\//);
  });

  it("writes non-ASCII content and an empty file", async () => {
    const content = 'extends Node\n## Ünïcödé 🎮\nvar s: String = "日本"\n';
    await session.ok("create_script", { path: "res://created/unicode.gd", content });
    expect(readText(session, "res://created/unicode.gd")).toBe(content);
    const empty = await session.ok<CreateResult>("create_script", { path: "res://created/empty.gd", content: "" });
    expect(readText(session, "res://created/empty.gd")).toBe("");
    expect(empty.valid).toBe(true);
  });

  it("refuses an existing file unless overwrite, and then replaces it", async () => {
    const before = readBytes(session, fixture("dep.gd"));
    const exists = await session.fail("create_script", { path: fixture("dep.gd") });
    expect(exists.code).toBe("already_exists");
    expect(exists.hint).toMatch(/overwrite/);
    expect(readBytes(session, fixture("dep.gd"))).toEqual(before);
    const uid = fs.readFileSync(`${diskPath(session, fixture("dep.gd"))}.uid`, "utf8").trim();
    const result = await session.ok<CreateResult>("create_script", { path: fixture("dep.gd"), content: "extends RefCounted\n\nconst VALUE: int = 8\n", overwrite: true });
    expect(result).toMatchObject({ created: true, overwritten: true, uid });
    expect(readText(session, fixture("dep.gd"))).toBe("extends RefCounted\n\nconst VALUE: int = 8\n");
  });

  it("refuses class names that are taken, reserved or invalid, and unknown bases", async () => {
    const taken = await session.fail("create_script", { path: "res://created/dup.gd", class_name: "ScriptFixtureHelper" });
    expect(taken.code).toBe("already_exists");
    expect(taken.message).toContain("res://script_fixture/helper.gd");
    expect((await session.fail("create_script", { path: "res://created/eng.gd", class_name: "Node2D" })).code).toBe("invalid_params");
    expect((await session.fail("create_script", { path: "res://created/kw.gd", class_name: "func" })).code).toBe("invalid_params");
    expect((await session.fail("create_script", { path: "res://created/kw.gd", class_name: "PI" })).code).toBe("invalid_params");
    expect((await session.fail("create_script", { path: "res://created/kw.gd", class_name: "1abc" })).code).toBe("invalid_params");
    const base = await session.fail("create_script", { path: "res://created/base.gd", extends: "Nod2D" });
    expect(base.code).toBe("invalid_params");
    expect(JSON.stringify(base)).toContain("Node2D");
    for (const name of ["dup.gd", "eng.gd", "kw.gd", "base.gd"]) expect(fs.existsSync(diskPath(session, `res://created/${name}`))).toBe(false);
    const derived = await session.ok<CreateResult>("create_script", { path: "res://created/derived.gd", extends: "ScriptFixtureHelper" });
    expect(readText(session, "res://created/derived.gd")).toBe("extends ScriptFixtureHelper\n");
    expect(derived.valid).toBe(true);
  });

  it("refuses content together with a template, other file kinds and protected paths", async () => {
    expect((await session.fail("create_script", { path: "res://created/x.gd", content: "extends Node\n", extends: "Node" })).code).toBe("invalid_params");
    expect((await session.fail("create_script", { path: "res://created/x.cs" })).code).toBe("invalid_params");
    expect((await session.fail("create_script", { path: "res://created/x.gdshader" })).code).toBe("invalid_params");
    expect((await session.fail("create_script", { path: "res://created/x" })).code).toBe("invalid_params");
    expect((await session.fail("create_script", { path: "res://addons/godot_mcp_max/x.gd" })).code).toBe("invalid_params");
    expect((await session.fail("create_script", { path: "res://.godot/x.gd" })).code).toBe("invalid_params");
    for (const bad of TRAVERSAL_PATHS) expect((await session.fail("create_script", { path: `${bad}.gd` })).code, bad).toBe("invalid_params");
    expect(fs.existsSync(diskPath(session, "res://created/x.gd"))).toBe(false);
  });
});
