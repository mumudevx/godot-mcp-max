import fs from "node:fs";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { ToolSession, TRAVERSAL_PATHS } from "../helpers/project-tools.js";

interface Autoload {
  name: string;
  path: string;
  singleton: boolean;
}

interface Validation {
  ok: boolean;
  error: number;
  error_name: string;
}

/** Scripts only this test needs. */
function writeScripts(dir: string): void {
  const scripts = path.join(dir, "scripts");
  fs.writeFileSync(path.join(scripts, "hud_state.gd"), "extends Node\n\nvar score: int = 3\n");
  fs.writeFileSync(path.join(scripts, "data_holder.gd"), "extends Resource\n\nvar value: int = 1\n");
  fs.writeFileSync(path.join(scripts, "named_class.gd"), "class_name FixtureNamedClass\nextends Node\n");
  fs.writeFileSync(path.join(scripts, "broken.gd"), "extends Node\n\nfunc broken(:\n");
}

// Validation of scripts that use a name which is not (or no longer) a
// singleton, and loading the deliberately broken script, log these.
const EXPECTED_ERRORS = [
  /Identifier "\w+" not declared in the current scope/,
  /Identifier not found: \w+/,
  /Parse Error: Expected parameter name/,
  /Failed to load script/,
];

let session: ToolSession;

beforeAll(async () => {
  session = await ToolSession.start(writeScripts);
});

afterAll(async () => {
  await session?.stop(EXPECTED_ERRORS);
});

const FIXTURE_AUTOLOADS: Autoload[] = [
  { name: "Game", path: "res://game.gd", singleton: true },
  { name: "Settings", path: "res://settings.gd", singleton: false },
];

const projectAutoloads = async (): Promise<Autoload[]> => (await session.ok<{ autoloads: Autoload[] }>("get_project_info")).autoloads;
const tab = async (): Promise<Autoload[]> => (await session.ok<{ found: boolean; rows: Autoload[] }>("internal.autoload_tab")).rows;

/** The [autoload] section of project.godot on disk, as name -> raw value. */
function fileAutoloads(): Record<string, string> {
  const out: Record<string, string> = {};
  let inSection = false;
  for (const line of session.projectFile().split("\n")) {
    const header = /^\[(.+)\]$/.exec(line);
    if (header) {
      inSection = header[1] === "autoload";
      continue;
    }
    const entry = /^(\w+)="(.*)"$/.exec(line);
    if (inSection && entry) out[entry[1] as string] = entry[2] as string;
  }
  return out;
}

/** Compiles a script that uses name as a global and reports whether it compiled. */
async function compilesWith(name: string): Promise<boolean> {
  const source = `extends Node\n\nfunc use_it() -> Node:\n\treturn ${name}\n`;
  return (await session.ok<Validation>("internal.validate_script", { source })).ok;
}

/** get_project_info, project.godot on disk and the Autoload tab all list exactly these autoloads. */
async function expectAutoloads(expected: Autoload[]): Promise<void> {
  expect(await projectAutoloads()).toEqual(expected);
  const file = fileAutoloads();
  expect(Object.keys(file)).toEqual(expected.map((a) => a.name));
  for (const a of expected) expect(file[a.name], a.name).toBe(`${a.singleton ? "*" : ""}${a.path}`);
  expect(await tab()).toEqual(expected);
}

describe("add_autoload", () => {
  it("adds a script singleton last, and the editor is consistent without a restart", async () => {
    expect(await compilesWith("HudState")).toBe(false);
    const result = await session.ok("add_autoload", { name: "HudState", path: "res://scripts/hud_state.gd" });
    expect(result).toEqual({ name: "HudState", path: "res://scripts/hud_state.gd", singleton: true, order: 2, replaced: false });
    await expectAutoloads([...FIXTURE_AUTOLOADS, { name: "HudState", path: "res://scripts/hud_state.gd", singleton: true }]);
    expect(await compilesWith("HudState")).toBe(true);
    const typed = "extends Node\n\nfunc score() -> int:\n\treturn HudState.score\n";
    expect((await session.ok<Validation>("internal.validate_script", { source: typed })).ok).toBe(true);
  });

  it("adds a non-singleton autoload, which scripts cannot use by name", async () => {
    const result = await session.ok("add_autoload", { name: "HudPlain", path: "scripts/hud_state.gd", singleton: false });
    expect(result).toEqual({ name: "HudPlain", path: "res://scripts/hud_state.gd", singleton: false, order: 3, replaced: false });
    expect(await compilesWith("HudPlain")).toBe(false);
  });

  it("adds a scene autoload", async () => {
    expect(await compilesWith("MainScene")).toBe(false);
    const result = await session.ok("add_autoload", { name: "MainScene", path: "res://main.tscn" });
    expect(result).toEqual({ name: "MainScene", path: "res://main.tscn", singleton: true, order: 4, replaced: false });
    expect(await compilesWith("MainScene")).toBe(true);
  });

  it("keeps the order of several additions everywhere", async () => {
    await expectAutoloads([
      ...FIXTURE_AUTOLOADS,
      { name: "HudState", path: "res://scripts/hud_state.gd", singleton: true },
      { name: "HudPlain", path: "res://scripts/hud_state.gd", singleton: false },
      { name: "MainScene", path: "res://main.tscn", singleton: true },
    ]);
  });

  it("an existing name is already_exists unless replace is true; replace keeps the position", async () => {
    const dup = await session.fail("add_autoload", { name: "HudState", path: "res://game.gd" });
    expect(dup.code).toBe("already_exists");
    expect(dup.message).toBe("An autoload named HudState already exists (res://scripts/hud_state.gd).");
    expect(dup.hint).toMatch(/Pass replace: true/);
    expect(dup.data).toEqual({ name: "HudState", path: "res://scripts/hud_state.gd", singleton: true });
    expect((await session.fail("add_autoload", { name: "Game", path: "res://game.gd" })).code).toBe("already_exists");

    const replaced = await session.ok("add_autoload", { name: "HudState", path: "res://game.gd", singleton: false, replace: true });
    expect(replaced).toEqual({ name: "HudState", path: "res://game.gd", singleton: false, order: 2, replaced: true });
    expect(await compilesWith("HudState")).toBe(false);
    expect(fileAutoloads().HudState).toBe("res://game.gd");
    expect((await tab())[2]).toEqual({ name: "HudState", path: "res://game.gd", singleton: false });

    const back = await session.ok("add_autoload", { name: "HudState", path: "res://scripts/hud_state.gd", replace: true });
    expect(back).toEqual({ name: "HudState", path: "res://scripts/hud_state.gd", singleton: true, order: 2, replaced: true });
    expect(await compilesWith("HudState")).toBe(true);
    // replace on a new name simply adds it.
    expect(await session.ok("add_autoload", { name: "Extra", path: "res://settings.gd", singleton: false, replace: true })).toEqual({
      name: "Extra",
      path: "res://settings.gd",
      singleton: false,
      order: 5,
      replaced: false,
    });
  });

  it("refuses names that are not identifiers or clash with classes, types, constants and keywords", async () => {
    const before = session.projectFile();
    const cases: Array<[string, RegExp]> = [
      ["1Bad", /not a valid identifier/],
      ["Has Space", /not a valid identifier/],
      ["Bad-Name", /not a valid identifier/],
      ["Node", /the name of an engine class/],
      ["Sprite2D", /the name of an engine class/],
      ["Input", /the name of an engine class/],
      ["FixtureNamedClass", /the name of a global script class \(res:\/\/scripts\/named_class\.gd\)/],
      ["Vector2", /the name of a built-in type/],
      ["int", /the name of a built-in type/],
      ["Variant", /the name of a built-in type/],
      ["KEY_A", /the name of a global constant/],
      ["OK", /the name of a global constant/],
      ["PI", /a GDScript keyword or built-in constant/],
      ["func", /a GDScript keyword or built-in constant/],
    ];
    for (const [name, pattern] of cases) {
      const err = await session.fail("add_autoload", { name, path: "res://scripts/hud_state.gd" });
      expect(err.code, name).toBe("invalid_params");
      expect(err.message, name).toMatch(pattern);
      expect(err.message, name).toContain(`${name} cannot be an autoload name:`);
      expect(err.hint, name).toMatch(/^Choose another name, for example \w+\.$/);
    }
    expect(session.projectFile()).toBe(before);
  });

  it("refuses missing files, other file kinds, scripts that do not extend Node and paths outside res://", async () => {
    const before = session.projectFile();
    const missing = await session.fail("add_autoload", { name: "Missing", path: "res://scripts/nope.gd" });
    expect(missing.code).toBe("not_found");
    expect(missing.data?.path).toBe("res://scripts/nope.gd");
    const resource = await session.fail("add_autoload", { name: "Holder", path: "res://scripts/data_holder.gd" });
    expect(resource.code).toBe("invalid_params");
    expect(resource.message).toBe("res://scripts/data_holder.gd extends Resource, which is not a Node; Godot can only autoload nodes.");
    for (const p of ["res://docs/notes.txt", "res://resources/materials/red.tres", "res://scripts"]) {
      const err = await session.fail("add_autoload", { name: "Other", path: p });
      expect(err.code, p).toBe("invalid_params");
      expect(err.message, p).toContain("autoloads are scripts (.gd, .cs) or scenes (.tscn, .scn)");
    }
    const broken = await session.fail("add_autoload", { name: "Broken", path: "res://scripts/broken.gd" });
    expect(broken.code).toBe("invalid_params");
    expect(broken.hint).toMatch(/Fix the script's errors first/);
    for (const p of TRAVERSAL_PATHS) {
      expect((await session.fail("add_autoload", { name: "Outside", path: p })).code, p).toBe("invalid_params");
    }
    for (const params of [{}, { name: "X" }, { path: "res://game.gd" }, { name: "X", path: "res://game.gd", singleton: "yes" }, { name: "X", path: "res://game.gd", replace: 1 }]) {
      expect((await session.fail("add_autoload", params)).code, JSON.stringify(params)).toBe("invalid_params");
    }
    expect(session.projectFile()).toBe(before);
  });
});

describe("remove_autoload", () => {
  it("removes an autoload everywhere and returns what it was", async () => {
    expect(await session.ok("remove_autoload", { name: "HudPlain" })).toEqual({
      name: "HudPlain",
      path: "res://scripts/hud_state.gd",
      singleton: false,
      removed: true,
    });
    expect(await session.ok("remove_autoload", { name: "Extra" })).toMatchObject({ name: "Extra", removed: true });
    expect(await compilesWith("MainScene")).toBe(true);
    expect(await session.ok("remove_autoload", { name: "MainScene" })).toEqual({ name: "MainScene", path: "res://main.tscn", singleton: true, removed: true });
    expect(await compilesWith("MainScene")).toBe(false);
    await expectAutoloads([...FIXTURE_AUTOLOADS, { name: "HudState", path: "res://scripts/hud_state.gd", singleton: true }]);
    // Neither autoload tool deletes files.
    expect(fs.existsSync(path.join(session.projectDir, "main.tscn"))).toBe(true);
    expect(fs.existsSync(path.join(session.projectDir, "scripts", "hud_state.gd"))).toBe(true);
  });

  it("a missing name is not_found with the existing names in data", async () => {
    const err = await session.fail("remove_autoload", { name: "Nope" });
    expect(err).toEqual({
      code: "not_found",
      message: "There is no autoload named Nope.",
      hint: "Existing autoloads: Game, Settings, HudState.",
      data: { name: "Nope", autoloads: ["Game", "Settings", "HudState"] },
    });
    expect((await session.fail("remove_autoload", {})).code).toBe("invalid_params");
    expect((await session.fail("remove_autoload", { name: 5 })).code).toBe("invalid_params");
  });

  it("can remove an autoload from the fixture and add one with the same name again", async () => {
    expect(await session.ok("remove_autoload", { name: "Settings" })).toEqual({ name: "Settings", path: "res://settings.gd", singleton: false, removed: true });
    expect(await session.ok("add_autoload", { name: "Settings", path: "res://settings.gd", singleton: false })).toMatchObject({ order: 2, replaced: false });
    await expectAutoloads([
      { name: "Game", path: "res://game.gd", singleton: true },
      { name: "HudState", path: "res://scripts/hud_state.gd", singleton: true },
      { name: "Settings", path: "res://settings.gd", singleton: false },
    ]);
  });
});

describe("autoloads in a fresh editor", () => {
  it("are read back from project.godot after a restart", async () => {
    const expected: Autoload[] = [
      { name: "Game", path: "res://game.gd", singleton: true },
      { name: "HudState", path: "res://scripts/hud_state.gd", singleton: true },
      { name: "Settings", path: "res://settings.gd", singleton: false },
    ];
    await session.restart(EXPECTED_ERRORS);
    expect(await projectAutoloads()).toEqual(expected);
    expect(await compilesWith("HudState")).toBe(true);
    expect(await compilesWith("MainScene")).toBe(false);
    expect(await compilesWith("HudPlain")).toBe(false);
    // The Autoload tab fills its list when the Project Settings dialog opens.
    await session.ok("internal.settings_dialog", { name: "application/config/name", open: true, close: true });
    expect(await tab()).toEqual(expected);
  });
});
