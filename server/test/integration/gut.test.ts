import fs from "node:fs";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { assertNoEditorsLeft, createTestProject, removeTestProject } from "../helpers/godot.js";
import { expectNoRunsLeft, GUT_CACHE, gutAvailable, HeadlessSession, write } from "../helpers/headless-tools.js";

/**
 * run_gut_tests against the pinned GUT release (npm run fetch:gut puts it
 * in server/.cache/gut). GUT is not part of the repository: without the
 * cache these tests are skipped with a message saying how to get it.
 */

const HAVE_GUT = gutAvailable();
if (!HAVE_GUT) {
  process.stderr.write(`[gut.test] GUT is not in ${GUT_CACHE}: run "npm run fetch:gut" to run the GUT tests. Skipping them.\n`);
}

interface GutResult {
  exit_code: number | null;
  timed_out: boolean;
  command: string[];
  output: { stdout: string; stderr: string };
  errors: Array<{ severity: string; message: string; file?: string; line?: number }>;
  success: boolean;
  summary: { scripts: number; tests: number; passing: number; failing: number; pending: number; risky: number; asserts: number; asserts_passing?: number } | null;
  failures: Array<{ script: string; inner_class?: string; test: string; message: string; line?: number }>;
  pending: Array<{ script: string; test: string; message: string }>;
  risky: Array<{ script: string; test: string }>;
  junit_path: string | null;
}

const MATH = `extends GutTest

func test_adds() -> void:
	assert_eq(1 + 1, 2, "one plus one")

func test_fails() -> void:
	assert_eq(2 + 2, 5, "two plus two is five")

func test_pending() -> void:
	pending("not written yet")

func test_no_asserts() -> void:
	pass

class TestInner:
	extends GutTest

	func test_inner_pass() -> void:
		assert_true(true)
`;

const SUB = `extends GutTest

func test_sub_ok() -> void:
	assert_true(true, "sub works")
`;

describe.skipIf(!HAVE_GUT)("run_gut_tests", () => {
  let project: string;
  let session: HeadlessSession;

  beforeAll(async () => {
    project = await createTestProject({
      mutate: (dir) => {
        fs.cpSync(GUT_CACHE, path.join(dir, "addons", "gut"), { recursive: true });
        write(dir, "test/unit/test_math.gd", MATH);
        write(dir, "test/unit/sub/test_sub.gd", SUB);
        write(dir, "other_tests/test_other.gd", `extends GutTest\n\nfunc test_other() -> void:\n\tassert_eq("a", "a")\n`);
        write(dir, "gut_custom.json", JSON.stringify({ dirs: ["res://other_tests"], include_subdirs: true }));
      },
    });
    session = await HeadlessSession.start(project);
  });

  afterAll(async () => {
    await session?.close();
    if (project) {
      await expectNoRunsLeft(project);
      removeTestProject(project);
    }
    assertNoEditorsLeft();
  });

  it("runs res://test by default: passing, failing, pending and risky tests with the failure's line", async () => {
    const result = await session.ok<GutResult>("run_gut_tests");
    expect(result.exit_code).toBe(1);
    expect(result.success).toBe(false);
    expect(result.command).toEqual(expect.arrayContaining(["-s", "res://addons/gut/gut_cmdln.gd", "-gexit", "-gdir=res://test", "-ginclude_subdirs"]));
    expect(result.summary).toEqual({ scripts: 3, tests: 6, passing: 3, failing: 1, pending: 1, risky: 1, asserts: 4, asserts_passing: 3 });
    expect(result.failures).toEqual([
      { script: "res://test/unit/test_math.gd", test: "test_fails", message: expect.stringContaining("two plus two is five"), line: 7 },
    ]);
    expect(result.pending).toEqual([{ script: "res://test/unit/test_math.gd", test: "test_pending", message: "not written yet" }]);
    expect(result.risky).toEqual([{ script: "res://test/unit/test_math.gd", test: "test_no_asserts" }]);
    expect(result.junit_path).toBeNull();
  });

  it("one test by name in one file passes, and the JUnit report is kept where asked", async () => {
    const result = await session.ok<GutResult>("run_gut_tests", { file: "res://test/unit/test_math.gd", test: "test_adds", junit_path: "res://reports/junit.xml" });
    expect(result.exit_code).toBe(0);
    expect(result.success).toBe(true);
    expect(result.summary).toMatchObject({ tests: 1, passing: 1, failing: 0 });
    expect(result.junit_path).toBe("res://reports/junit.xml");
    expect(fs.readFileSync(path.join(project, "reports", "junit.xml"), "utf8")).toContain('testcase name="test_adds"');
  });

  it("inner_class runs only the inner test class; include_subdirs: false leaves subfolders out", async () => {
    const inner = await session.ok<GutResult>("run_gut_tests", { dir: "res://test/unit", inner_class: "TestInner" });
    expect(inner.summary).toMatchObject({ tests: 1, passing: 1, failing: 0 });
    expect(inner.success).toBe(true);
    const flat = await session.ok<GutResult>("run_gut_tests", { dir: "res://test", include_subdirs: false });
    expect(flat.summary).toMatchObject({ tests: 0 });
    const sub = await session.ok<GutResult>("run_gut_tests", { dirs: ["res://test/unit/sub"] });
    expect(sub.summary).toMatchObject({ tests: 1, passing: 1 });
  });

  it("config reads a .gutconfig.json", async () => {
    const result = await session.ok<GutResult>("run_gut_tests", { config: "res://gut_custom.json" });
    expect(result.command).toContain("-gconfig=res://gut_custom.json");
    expect(result.summary).toMatchObject({ tests: 1, passing: 1 });
    expect(result.success).toBe(true);
  });

  it("refuses missing folders and files; gut_not_installed without the addon", async () => {
    expect((await session.fail("run_gut_tests", { dir: "res://nope" })).code).toBe("not_found");
    expect((await session.fail("run_gut_tests", { file: "res://test/none.gd" })).code).toBe("not_found");
    const addon = path.join(project, "addons", "gut");
    fs.renameSync(addon, `${addon}_away`);
    try {
      const error = await session.fail("run_gut_tests");
      expect(error.code).toBe("gut_not_installed");
      expect(error.hint).toContain("https://github.com/bitwes/Gut");
    } finally {
      fs.renameSync(`${addon}_away`, addon);
    }
  });
});

if (!HAVE_GUT) {
  describe("run_gut_tests without the GUT cache", () => {
    it.skip(`needs GUT in ${GUT_CACHE}: run npm run fetch:gut`, () => {});
  });
}
