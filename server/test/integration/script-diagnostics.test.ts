import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { godotAtLeast } from "../helpers/godot-version.js";
import { expectNoUnexpectedErrors, fetchLogs } from "../helpers/editor-logs.js";
import type { Endpoint } from "../../src/bridge/discovery.js";
import type { ToolSession } from "../helpers/project-tools.js";
import { fixture, readBytes, SCRIPT_FIXTURE_ERRORS, startScriptSession, waitForLanguageServer, writeText, type DiagnosticsResult } from "../helpers/script-tools.js";

interface LintResult extends DiagnosticsResult {
  path?: string;
  indentation: { style: string; size?: number; expected: { style: string; size?: number }; matches_project: boolean; lines: number[] };
}

interface DiagnosticsStatus {
  status: { state: string; port: number; reason: string; forced_backend: string };
}

type Expectation = { line: number; column?: number; message: RegExp; code?: string };

/**
 * Broken or warning-producing snippets with the diagnostics the editor's
 * language server reports for them under the default warning settings.
 */
const TABLE: Array<{ name: string; code: string; errors?: Expectation[]; warnings?: Expectation[] }> = [
  { name: "missing expression", code: "extends Node\nfunc f() -> void:\n\tvar x: int = \n", errors: [{ line: 3, column: 13, message: /Expected expression for variable initial value/ }] },
  { name: "missing return", code: "extends Node\nfunc f() -> int:\n\tpass\n", errors: [{ line: 2, column: 1, message: /Not all code paths return a value/ }] },
  { name: "value from void", code: "extends Node\nfunc f() -> void:\n\treturn 1\n", errors: [{ line: 3, column: 2, message: /void function cannot return a value/ }] },
  { name: "unknown function", code: "extends Node\nfunc f() -> void:\n\tundefined_name()\n", errors: [{ line: 3, column: 2, message: /Function "undefined_name\(\)" not found/ }] },
  {
    name: "type mismatch",
    code: 'extends Node\nvar a: int = "text"\n',
    errors: [
      { line: 2, column: 14, message: /Cannot assign a value of type "String" as "int"/ },
      { line: 2, column: 14, message: /Cannot assign a value of type String to variable "a"/ },
    ],
  },
  { name: "unknown base class", code: "extends NotAClass\n", errors: [{ line: 1, column: 9, message: /Could not find base class "NotAClass"/ }] },
  {
    name: "missing indented block",
    code: "extends Node\nfunc f() -> void:\nprint(1)\n",
    errors: [
      { line: 2, column: 18, message: /Expected indented block after function declaration/ },
      { line: 3, column: 1, message: /Unexpected identifier "print" in class body/ },
    ],
  },
  { name: "unterminated string", code: 'extends Node\nvar s: String = "abc\n', errors: [{ line: 2, column: 17, message: /Unterminated string/ }, { line: 2, column: 15, message: /Expected expression/ }] },
  { name: "unknown member (reported once)", code: "extends Node\nfunc f() -> void:\n\tvar v: Vector2 = Vector2.ZERO\n\tv.zz = 1\n", errors: [{ line: 4, column: 4, message: /Cannot find member "zz" in base "Vector2"/ }] },
  {
    name: "preload of a missing file",
    code: 'extends Node\nconst D := preload("res://missing/nothing.gd")\n',
    errors: [{ line: 2, column: 20, message: /Preload file "res:\/\/missing\/nothing.gd" does not exist/ }, { line: 2, column: 12, message: /Cannot infer the type of "D"/ }],
  },
  { name: "class_name of an engine class", code: "class_name Node2D\nextends Node\n", errors: [{ line: 1, column: 12, message: /Class "Node2D" hides a native class/ }] },
  { name: "class_name used by another script", code: "class_name ScriptFixtureHelper\nextends Node\n", errors: [{ line: 1, column: 12, message: /hides a global script class/ }] },
  { name: "indented class body", code: "extends Node\n\tvar a: int = 1\n", errors: [{ line: 2, column: 1, message: /Unexpected "Indent" in class body/ }, { line: 2, column: 16, message: /Expected end of file/ }] },
  { name: "unused variable", code: "extends Node\nfunc f() -> void:\n\tvar x: int = 1\n", warnings: [{ line: 3, column: 2, code: "unused_variable", message: /local variable "x" is declared but never used/ }] },
  { name: "unused parameter", code: "extends Node\nfunc f(p: int) -> void:\n\tpass\n", warnings: [{ line: 2, column: 8, code: "unused_parameter", message: /parameter "p" is never used/ }] },
  { name: "unreachable code", code: "extends Node\nfunc f() -> void:\n\treturn\n\tprint(1)\n", warnings: [{ line: 4, column: 2, code: "unreachable_code", message: /Unreachable code/ }] },
  {
    name: "shadowed variable",
    code: "extends Node\nvar a: int = 1\nfunc f() -> void:\n\tvar a: int = 2\n\tprint(a)\n",
    warnings: [{ line: 4, column: 6, code: "shadowed_variable", message: /shadowing an already-declared variable at line 2/ }],
  },
  { name: "standalone expression", code: "extends Node\nfunc f() -> void:\n\t1 + 1\n", warnings: [{ line: 3, column: 2, code: "standalone_expression", message: /Standalone expression/ }] },
  { name: "integer division", code: "extends Node\nfunc f() -> int:\n\treturn 5 / 2\n", warnings: [{ line: 3, column: 9, code: "integer_division", message: /Integer division/ }] },
  { name: "unused signal", code: "extends Node\nsignal s\nfunc f() -> void:\n\tpass\n", warnings: [{ line: 2, column: 8, code: "unused_signal", message: /signal "s" is declared but never explicitly used/ }] },
  {
    name: "narrowing conversion",
    code: "extends Node\nfunc f() -> void:\n\tvar x := 5\n\tx = 1.5\n",
    warnings: [
      { line: 3, column: 2, code: "unused_variable", message: /local variable "x"/ },
      { line: 4, column: 6, code: "narrowing_conversion", message: /Narrowing conversion/ },
    ],
  },
  { name: "valid code", code: "extends Node\n\n\nfunc f() -> int:\n\treturn 1\n" },
];

// The columns come from the engine's language server. Godot 4.5 and 4.6
// report some errors at another column (the start of the statement), so
// there the columns are only checked to be numbers.
const EXACT_COLUMNS = godotAtLeast("4.7");
const matching = (items: Expectation[]): unknown[] =>
  items.map((e) => ({
    line: e.line,
    ...(e.column !== undefined ? { column: EXACT_COLUMNS ? e.column : expect.any(Number) } : {}),
    ...(e.code ? { code: e.code } : {}),
    message: expect.stringMatching(e.message),
  }));

async function errorCount(session: ToolSession): Promise<number> {
  const entries = await fetchLogs(session.editor.endpoint as Endpoint);
  return entries.filter((e) => e.kind === "error").length;
}

describe("diagnostics through the editor's language server", () => {
  let session: ToolSession;

  beforeAll(async () => {
    session = await startScriptSession();
    await waitForLanguageServer(session);
  });

  afterAll(async () => {
    await session?.stop(SCRIPT_FIXTURE_ERRORS);
  });

  it("uses the editor's own language server on the port the editor was started with", async () => {
    await session.ok("lint_gdscript", { code: "extends Node\n" });
    const after = await session.ok<DiagnosticsStatus>("internal.diagnostics");
    expect(after.status).toMatchObject({ state: "ready", reason: "", forced_backend: "" });
    expect(session.editor.child.spawnargs).toEqual(expect.arrayContaining(["--lsp-port", String(after.status.port)]));
  });

  it(`reports the expected errors and warnings for ${TABLE.length} snippets, adding nothing to the editor log`, async () => {
    const errorsBefore = await errorCount(session);
    const panelBefore = (await session.ok<{ text: string }>("internal.output_panel")).text;
    for (const row of TABLE) {
      const result = await session.ok<LintResult>("lint_gdscript", { code: row.code });
      expect(result.diagnostics, row.name).toBe("language_server");
      expect(result.errors, row.name).toEqual(matching(row.errors ?? []));
      expect(result.warnings, row.name).toEqual(matching(row.warnings ?? []));
      expect(result.valid, row.name).toBe((row.errors ?? []).length === 0);
      expect(result).not.toHaveProperty("warnings_checked");
    }
    expect(await errorCount(session), "checking code adds no error to the editor's log").toBe(errorsBefore);
    const panelAfter = (await session.ok<{ text: string }>("internal.output_panel")).text;
    // The panel only gains the language server's own connection notice, once
    // per editor session.
    const added = panelAfter.slice(panelBefore.length).split("\n").filter((l) => l.trim() !== "");
    expect(added.filter((l) => l !== "[LSP] Connection Taken")).toEqual([]);
  });

  it("validates files on disk without warnings and without touching them", async () => {
    writeText(session, "res://checks/warn.gd", "extends Node\nfunc f() -> void:\n\tvar x: int = 1\n");
    writeText(session, "res://checks/bad.gd", "extends Node\nfunc f() -> void:\n\treturn 1\n");
    const bytes = readBytes(session, "res://checks/bad.gd");
    expect(await session.ok("validate_script", { path: "res://checks/warn.gd" })).toEqual({
      path: "res://checks/warn.gd",
      valid: true,
      errors: [],
      diagnostics: "language_server",
    });
    expect(await session.ok("validate_script", { path: "res://checks/bad.gd" })).toEqual({
      path: "res://checks/bad.gd",
      valid: false,
      errors: [{ line: 3, column: 2, message: "A void function cannot return a value." }],
      diagnostics: "language_server",
    });
    expect(readBytes(session, "res://checks/bad.gd")).toEqual(bytes);
    expect((await session.ok<DiagnosticsResult>("validate_script", { path: fixture("helper.gd") })).valid).toBe(true);
    expect((await session.ok<DiagnosticsResult>("validate_script", { path: fixture("uses_dep.gd") })).valid).toBe(true);
    expect((await session.ok<DiagnosticsResult>("validate_script", { path: "res://game.gd" })).valid).toBe(true);
  });

  it("lints a file with its warnings and indentation", async () => {
    const result = await session.ok<LintResult>("lint_gdscript", { path: "res://checks/warn.gd" });
    expect(result).toMatchObject({ path: "res://checks/warn.gd", valid: true, errors: [], warnings: [expect.objectContaining({ line: 3, code: "unused_variable" })] });
    expect(result.indentation).toEqual({ style: "tabs", expected: { style: "tabs" }, matches_project: true, lines: [] });
  });

  it("reports indentation style against the editor's indent setting", async () => {
    const spaces = await session.ok<LintResult>("lint_gdscript", { path: fixture("spaces.gd") });
    expect(spaces.indentation).toEqual({ style: "spaces", size: 4, expected: { style: "tabs" }, matches_project: false, lines: [5, 6] });
    const mixed = await session.ok<LintResult>("lint_gdscript", { code: "extends Node\nfunc f() -> void:\n\tvar a: int = 1\n    print(a)\n" });
    expect(mixed.indentation).toMatchObject({ style: "mixed", matches_project: false, lines: [4] });
    const none = await session.ok<LintResult>("lint_gdscript", { code: "extends Node\n" });
    expect(none.indentation).toMatchObject({ style: "none", matches_project: true, lines: [] });
  });

  it("resolves relative preloads and class names against base_path", async () => {
    const code = 'extends Node\nconst D := preload("dep.gd")\n\n\nfunc f() -> int:\n\treturn D.VALUE\n';
    const without = await session.ok<LintResult>("lint_gdscript", { code });
    expect(without.errors[0]).toMatchObject({ line: 2, message: expect.stringContaining('"res://dep.gd" does not exist') });
    expect((await session.ok<LintResult>("lint_gdscript", { code, base_path: "res://script_fixture" })).valid).toBe(true);
    expect((await session.ok<LintResult>("lint_gdscript", { code, base_path: "res://script_fixture/new_one.gd" })).valid).toBe(true);
    // The script itself is the same file: no "hides a global script class".
    const own = await session.ok<LintResult>("lint_gdscript", { code: "class_name ScriptFixtureHelper\nextends Node\n", base_path: fixture("helper.gd") });
    expect(own.valid).toBe(true);
    expect(await session.ok("read_script", { path: fixture("helper.gd") })).toMatchObject({ revision: expect.any(String) });
  });

  it("follows the project's warning settings", async () => {
    const code = "extends Node\nfunc f() -> void:\n\tvar x: int = 1\n";
    await session.ok("set_project_setting", { name: "debug/gdscript/warnings/unused_variable", value: 2 });
    const asError = await session.ok<LintResult>("lint_gdscript", { code });
    expect(asError.valid).toBe(false);
    expect(asError.errors).toEqual([{ line: 3, column: 2, message: expect.stringMatching(/local variable "x".*\(Warning treated as error\.\)/) }]);
    await session.ok("set_project_setting", { name: "debug/gdscript/warnings/unused_variable", value: 0 });
    const ignored = await session.ok<LintResult>("lint_gdscript", { code });
    expect(ignored).toMatchObject({ valid: true, errors: [], warnings: [] });
    await session.ok("set_project_setting", { name: "debug/gdscript/warnings/unused_variable", reset: true });
    expect((await session.ok<LintResult>("lint_gdscript", { code })).warnings).toHaveLength(1);
  });

  it("refuses bad input", async () => {
    expect((await session.fail("lint_gdscript", {})).code).toBe("invalid_params");
    expect((await session.fail("lint_gdscript", { path: fixture("helper.gd"), code: "extends Node\n" })).code).toBe("invalid_params");
    expect((await session.fail("lint_gdscript", { path: fixture("helper.gd"), base_path: "res://" })).code).toBe("invalid_params");
    expect((await session.fail("lint_gdscript", { path: "res://checks/missing.gd" })).code).toBe("not_found");
    expect((await session.fail("lint_gdscript", { code: "x", base_path: "res://../x" })).code).toBe("invalid_params");
    expect((await session.fail("validate_script", { path: "res://checks/missing.gd" })).code).toBe("not_found");
    expect((await session.fail("validate_script", { path: "res://x.cs" })).code).toBe("invalid_params");
    expect((await session.fail("validate_script", {})).code).toBe("invalid_params");
  });

  it("falls back to a compile check when told to, with errors only", async () => {
    await session.ok("internal.diagnostics", { backend: "compile" });
    try {
      const errorsBefore = await errorCount(session);
      for (const row of TABLE.filter((r) => r.errors)) {
        const result = await session.ok<LintResult>("lint_gdscript", { code: row.code });
        expect(result, row.name).toMatchObject({ diagnostics: "compile", warnings_checked: false, warnings: [], valid: false });
        expect(result.errors[0], row.name).toEqual({ line: row.errors?.[0]?.line, message: expect.stringMatching(row.errors?.[0]?.message ?? /./) });
      }
      const valid = await session.ok<LintResult>("lint_gdscript", { code: "extends Node\nfunc f() -> void:\n\tvar x: int = 1\n" });
      expect(valid).toMatchObject({ valid: true, errors: [], warnings: [], diagnostics: "compile", warnings_checked: false });
      const file = await session.ok<DiagnosticsResult>("validate_script", { path: "res://checks/bad.gd" });
      expect(file).toEqual({ path: "res://checks/bad.gd", valid: false, errors: [{ line: 3, message: "A void function cannot return a value." }], diagnostics: "compile" });
      // The compile errors are kept out of the log the tools read. The
      // engine still prints them to the Output panel.
      expect(await errorCount(session)).toBe(errorsBefore);
    } finally {
      await session.ok("internal.diagnostics", { backend: "" });
    }
    expect((await session.ok<LintResult>("lint_gdscript", { code: "extends Node\n" })).diagnostics).toBe("language_server");
  });
});

describe("diagnostics when another editor holds the language server port", () => {
  let first: ToolSession;
  let second: ToolSession;

  beforeAll(async () => {
    first = await startScriptSession();
    // The first editor must hold its language server before the second one
    // starts.
    await waitForLanguageServer(first);
    const port = (await first.ok<DiagnosticsStatus>("internal.diagnostics")).status.port;
    second = await startScriptSession({ lspPort: port });
  });

  afterAll(async () => {
    // ToolSession.stop checks that no editor of this worker is left, so the
    // second editor is stopped by hand while the first still runs.
    try {
      if (second) {
        second.client.close();
        await expectNoUnexpectedErrors(second.editor.endpoint as Endpoint, SCRIPT_FIXTURE_ERRORS);
      }
    } finally {
      await second?.editor.stop();
      await first?.stop(SCRIPT_FIXTURE_ERRORS);
    }
  });

  it("does not use the other editor's server and compiles instead", async () => {
    const result = await second.ok<LintResult>("lint_gdscript", { path: "res://script_fixture/helper.gd" });
    expect(result, JSON.stringify(result)).toMatchObject({ valid: true, diagnostics: "compile", warnings_checked: false });
    expect(result.fallback_reason).toMatch(/another/i);
    const status = await second.ok<DiagnosticsStatus>("internal.diagnostics");
    expect(status.status.state).toBe("unavailable");
    const broken = await second.ok<LintResult>("lint_gdscript", { code: "extends Node\nfunc f() -> void:\n\treturn 1\n" });
    expect(broken).toMatchObject({ valid: false, diagnostics: "compile", errors: [{ line: 3, message: "A void function cannot return a value." }] });
  });
});
