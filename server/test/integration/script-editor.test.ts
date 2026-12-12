import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";
import type { ToolSession } from "../helpers/project-tools.js";
import { expectNoDialogs, fixture, readBytes, readText, SCRIPT_FIXTURE_ERRORS, startScriptSession, tabs, writeText } from "../helpers/script-tools.js";
import { godotAtLeast } from "../helpers/godot-version.js";
import { describeSince } from "../helpers/version-gate.js";

interface OpenScripts {
  scripts: Array<{ path: string; current: boolean; unsaved: boolean | null }>;
}

const A = "res://tabs/a.gd";
const B = "res://tabs/b.gd";
const C = "res://tabs/c.gd";
const TEXT = (name: string): string => `extends Node\n## Script ${name}.\n\nvar value: int = 1\n`;

describeSince("4.7", "ScriptEditor.close_file and get_unsaved_files")("script editor tabs", () => {
  let session: ToolSession;

  const open = async (path: string): Promise<void> => {
    await session.ok("internal.open_script", { path });
  };

  const buffer = async (path: string): Promise<string | null | undefined> => (await tabs(session)).tabs.find((t) => t.path === path)?.text;

  /** Closes every open tab, dropping unsaved edits. */
  const closeAll = async (): Promise<void> => {
    for (const tab of (await session.ok<OpenScripts>("get_open_scripts")).scripts) {
      await session.ok("close_script", { path: tab.path, discard_unsaved: true });
    }
  };

  beforeAll(async () => {
    session = await startScriptSession();
  });

  beforeEach(async () => {
    await closeAll();
    for (const [path, name] of [[A, "A"], [B, "B"], [C, "C"]] as const) {
      await session.ok("create_script", { path, content: TEXT(name), overwrite: true });
    }
  });

  afterAll(async () => {
    await session?.stop(SCRIPT_FIXTURE_ERRORS);
  });

  it("lists open scripts in tab order with the current one and their unsaved state", async () => {
    expect(await session.ok("get_open_scripts")).toEqual({ scripts: [] });
    await open(A);
    await open(B);
    expect(await session.ok("get_open_scripts")).toEqual({
      scripts: [
        { path: A, current: false, unsaved: false },
        { path: B, current: true, unsaved: false },
      ],
    });
    const marked = await session.ok<{ unsaved: boolean }>("internal.mark_script_unsaved", { path: A });
    expect(marked.unsaved).toBe(true);
    expect(await session.ok("get_open_scripts")).toEqual({
      scripts: [
        { path: A, current: false, unsaved: true },
        { path: B, current: true, unsaved: false },
      ],
    });
    const read = await session.ok("read_script", { path: A });
    expect(read).toMatchObject({ content: TEXT("A"), open_in_editor: true, unsaved_in_editor: true });
    expect(await session.ok("read_script", { path: B })).toMatchObject({ open_in_editor: true, unsaved_in_editor: false });
    expect(await session.ok("read_script", { path: C })).toMatchObject({ open_in_editor: false, unsaved_in_editor: false });
  });

  it("shows an edit in the open tab at once, keeping the current tab, without a dialog", async () => {
    await open(A);
    await open(B);
    const result = await session.ok("edit_script", { path: A, replacements: [{ old_text: "value: int = 1", new_text: "value: int = 2" }] });
    expect(result).toMatchObject({ editor_buffer: "reloaded", valid: true });
    expect(await buffer(A)).toBe(readText(session, A));
    expect(await buffer(A)).toContain("value: int = 2");
    const open_ = await session.ok<OpenScripts>("get_open_scripts");
    expect(open_.scripts).toEqual([
      { path: A, current: false, unsaved: false },
      { path: B, current: true, unsaved: false },
    ]);
    // The current tab itself.
    const own = await session.ok("edit_script", { path: B, content: "extends Node\n## B again.\n" });
    expect(own).toMatchObject({ editor_buffer: "reloaded" });
    expect(await buffer(B)).toBe("extends Node\n## B again.\n");
    expect((await session.ok<OpenScripts>("get_open_scripts")).scripts.find((s) => s.current)?.path).toBe(B);
    await expectNoDialogs(session);
  });

  it("shows a broken edit in the open tab without logging errors", async () => {
    await open(A);
    const result = await session.ok("edit_script", { path: A, replacements: [{ old_text: "var value: int = 1", new_text: "var value: int = " }] });
    expect(result).toMatchObject({ editor_buffer: "reloaded", valid: false });
    expect(await buffer(A)).toBe(readText(session, A));
    const fixed = await session.ok("edit_script", { path: A, replacements: [{ old_text: "var value: int = ", new_text: "var value: int = 7" }] });
    expect(fixed).toMatchObject({ editor_buffer: "reloaded", valid: true });
    expect(await buffer(A)).toContain("var value: int = 7");
    await expectNoDialogs(session);
  });

  it("refuses to overwrite unsaved edits unless discard_unsaved", async () => {
    await open(A);
    await session.ok("internal.mark_script_unsaved", { path: A, append: "# typed in the editor\n" });
    const before = readBytes(session, A);
    const busy = await session.fail("edit_script", { path: A, replacements: [{ old_text: "value: int = 1", new_text: "value: int = 3" }] });
    expect(busy.code).toBe("editor_busy");
    expect(busy.hint).toMatch(/discard_unsaved/);
    expect(readBytes(session, A)).toEqual(before);
    expect(await buffer(A)).toContain("# typed in the editor");
    const overwrite = await session.fail("create_script", { path: A, overwrite: true });
    expect(overwrite.code).toBe("editor_busy");
    expect(readBytes(session, A)).toEqual(before);

    const result = await session.ok("edit_script", { path: A, discard_unsaved: true, replacements: [{ old_text: "value: int = 1", new_text: "value: int = 3" }] });
    expect(result).toMatchObject({ editor_buffer: "discarded" });
    expect(await buffer(A)).toBe(readText(session, A));
    expect(await buffer(A)).not.toContain("# typed in the editor");
    expect((await session.ok<OpenScripts>("get_open_scripts")).scripts).toEqual([{ path: A, current: true, unsaved: false }]);
    await expectNoDialogs(session);
  });

  it("discards unsaved edits for an edit that changes nothing on disk, and for create_script", async () => {
    await open(A);
    await session.ok("internal.mark_script_unsaved", { path: A });
    const same = await session.ok("edit_script", { path: A, discard_unsaved: true, content: TEXT("A") });
    expect(same).toMatchObject({ unchanged: true, editor_buffer: "discarded" });
    expect(await buffer(A)).toBe(TEXT("A"));
    await session.ok("internal.mark_script_unsaved", { path: A });
    const created = await session.ok("create_script", { path: A, overwrite: true, discard_unsaved: true, content: "extends Node2D\n" });
    expect(created).toMatchObject({ overwritten: true, editor_buffer: "discarded" });
    expect(await buffer(A)).toBe("extends Node2D\n");
    const plain = await session.ok("edit_script", { path: A, content: "extends Node2D\n" });
    expect(plain).toMatchObject({ unchanged: true, editor_buffer: "unchanged" });
  });

  it("closes tabs, refusing unsaved ones without discard_unsaved", async () => {
    await open(A);
    await open(B);
    expect(await session.ok("close_script", { path: B })).toEqual({ path: B, closed: true, discarded_unsaved: false });
    await session.ok("internal.mark_script_unsaved", { path: A });
    const busy = await session.fail("close_script", { path: A });
    expect(busy.code).toBe("editor_busy");
    expect(busy.hint).toMatch(/discard_unsaved/);
    expect((await session.ok<OpenScripts>("get_open_scripts")).scripts.map((s) => s.path)).toEqual([A]);
    expect(await session.ok("close_script", { path: A, discard_unsaved: true })).toEqual({ path: A, closed: true, discarded_unsaved: true });
    expect(readText(session, A)).toBe(TEXT("A"));
    expect(await session.ok("get_open_scripts")).toEqual({ scripts: [] });
    await expectNoDialogs(session);
  });

  it("refuses to close a script that is not open", async () => {
    await open(A);
    const err = await session.fail("close_script", { path: B });
    expect(err.code).toBe("not_found");
    expect(err.data).toMatchObject({ path: B, open: [A] });
    expect((await session.fail("close_script", { path: "tabs/c.gd" })).data).toMatchObject({ path: C });
    expect((await session.fail("close_script", {})).code).toBe("invalid_params");
    expect((await session.fail("close_script", { path: A, discard_unsaved: "yes" })).code).toBe("invalid_params");
  });

  it("reloads tabs whose files changed on disk and keeps unsaved ones, without a dialog", async () => {
    await open(A);
    await open(B);
    await open(C);
    await session.ok("internal.mark_script_unsaved", { path: B, append: "# mine\n" });
    writeText(session, A, TEXT("A2"));
    writeText(session, B, TEXT("B2"));
    const result = await session.ok("reload_open_scripts");
    expect(result).toEqual({ reloaded: [A, C], kept_unsaved: [B], changed: [A] });
    expect(await buffer(A)).toBe(TEXT("A2"));
    expect(await buffer(B)).toContain("# mine");
    expect(await buffer(C)).toBe(TEXT("C"));
    expect((await session.ok<OpenScripts>("get_open_scripts")).scripts).toEqual([
      { path: A, current: false, unsaved: false },
      { path: B, current: false, unsaved: true },
      { path: C, current: true, unsaved: false },
    ]);
    await expectNoDialogs(session);
    expect(await session.ok("reload_open_scripts")).toEqual({ reloaded: [A, C], kept_unsaved: [B], changed: [] });
  });

  it("reloads only the given open scripts", async () => {
    await open(A);
    await open(B);
    writeText(session, A, TEXT("A3"));
    writeText(session, B, TEXT("B3"));
    expect(await session.ok("reload_open_scripts", { paths: ["tabs/b.gd"] })).toEqual({ reloaded: [B], kept_unsaved: [], changed: [B] });
    expect(await buffer(A)).toBe(TEXT("A"));
    expect(await buffer(B)).toBe(TEXT("B3"));
    const err = await session.fail("reload_open_scripts", { paths: [C] });
    expect(err.code).toBe("not_found");
    expect((await session.fail("reload_open_scripts", { paths: "x" })).code).toBe("invalid_params");
  });

  it("reloads a tab whose file became broken on disk without logging errors", async () => {
    await open(A);
    writeText(session, A, "extends Node\nvar value: int = \n");
    expect(await session.ok("reload_open_scripts")).toEqual({ reloaded: [A], kept_unsaved: [], changed: [A] });
    expect(await buffer(A)).toBe("extends Node\nvar value: int = \n");
  });
});

describe.skipIf(godotAtLeast("4.7"))("script editor tabs before Godot 4.7", () => {
  let session: ToolSession;

  beforeAll(async () => {
    session = await startScriptSession();
  });

  afterAll(async () => {
    await session?.stop(SCRIPT_FIXTURE_ERRORS);
  });

  it("lists open scripts with unsaved null; close_script and reload_open_scripts are refused with the version they need", async () => {
    await session.ok("create_script", { path: A, content: TEXT("A"), overwrite: true });
    await session.ok("internal.open_script", { path: A });
    const listed = await session.ok<OpenScripts>("get_open_scripts");
    expect(listed.scripts.find((s) => s.path === A)).toEqual({ path: A, current: true, unsaved: null });
    for (const [method, params] of [["close_script", { path: A }], ["reload_open_scripts", {}]] as const) {
      const err = await session.fail(method, params);
      expect(err.code, method).toBe("unsupported_version");
      expect(err.data, method).toEqual({ needed: "4.7" });
    }
  });
});
